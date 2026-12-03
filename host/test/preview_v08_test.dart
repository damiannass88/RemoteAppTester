import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:remotetester_host/build/operation_log.dart';
import 'package:remotetester_host/cli/remotetester_cli.dart';
import 'package:remotetester_host/generated/remote_tester.pb.dart';
import 'package:remotetester_host/preview/preview_env.dart';
import 'package:remotetester_host/preview/preview_manager.dart';
import 'package:remotetester_host/project/agent_signal.dart';
import 'package:remotetester_host/project/git_exclude.dart';
import 'package:remotetester_host/security/tls_identity.dart';
import 'package:remotetester_host/server/kill_switch.dart';
import 'package:remotetester_host/server/signal_watcher.dart';
import 'package:test/test.dart';

import 'support.dart';

/// Udaje `dotnet watch`: pierwsze uruchomienie — aplikacja kończy się bez błędów kompilacji
/// i „czeka na zmianę pliku” (fałszywe „Compilation failed (0 errors)” w 0.7.0), kolejne — działa.
const _exitsOnceThenServes = r'''
import 'dart:io';
Future<void> main(List<String> args) async {
  final marker = File('runs.txt');
  final runs = marker.existsSync() ? int.parse(marker.readAsStringSync()) : 0;
  marker.writeAsStringSync('${runs + 1}');
  if (runs == 0) {
    print('dotnet watch 🔥 Hot reload of changes succeeded.');
    print('info: Microsoft.Hosting.Lifetime[0] Application is shutting down...');
    print('dotnet watch ⌚ Exited');
    print('dotnet watch ⏳ Waiting for a file to change before restarting ...');
    await Future<void>.delayed(const Duration(minutes: 5));
    return;
  }
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, int.parse(args.first));
  await for (final req in server) {
    req.response.write('ok');
    await req.response.close();
  }
}
''';

/// Aplikacja, która zawsze kończy się zaraz po starcie (wyjątek przy starcie).
const _alwaysCrashes = r'''
Future<void> main(List<String> args) async {
  print('Unhandled exception. System.InvalidOperationException: brak EK_DB_HOST');
  print('dotnet watch ❌ Exited with error code 134');
  print('dotnet watch ⏳ Waiting for a file to change before restarting ...');
  await Future<void>.delayed(const Duration(minutes: 5));
}
''';

/// Serwer wypisujący zmienne z pliku env i adres publiczny.
const _envServer = r'''
import 'dart:io';
Future<void> main(List<String> args) async {
  print('value=${Platform.environment['MY_SECRET']}');
  print('public=${Platform.environment['RAT_PUBLIC_URL']}');
  print('host=${Platform.environment['RAT_PUBLIC_HOST']}');
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, int.parse(args.first));
  await for (final req in server) {
    req.response.write('ok');
    await req.response.close();
  }
}
''';

void main() {
  group('env file', () {
    test('values round-trip, special characters are quoted', () {
      final vars = {'EK_DB_HOST': 'db.local', 'EK_DB_PASSWORD': 'p@ss word "x"\nline', 'EMPTY': ''};
      expect(parseEnvFile(renderEnvFile(vars)), vars);
      expect(parseEnvFile("export A='lit \$x'\n# c\nB=1"), {'A': r'lit $x', 'B': '1'});
    });

    test('process-changing and RemoteAppTester names are refused', () {
      for (final name in ['PATH', 'LD_PRELOAD', 'DYLD_INSERT_LIBRARIES', 'BASH_ENV', 'RAT_PUBLIC_URL', 'PORT', '1ABC', 'A-B']) {
        expect(previewEnvNameProblem(name), isNotNull, reason: name);
      }
      expect(previewEnvNameProblem('EK_PASSKEY_DOMAIN'), isNull);
    });

    test('the store keeps values outside the project, readable only by the owner', () {
      final dir = Directory.systemTemp.createTempSync('rt_env_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final store = PreviewEnvStore(Directory('${dir.path}/preview-env'));
      expect(store.update('p1', set: {'B': '2', 'A': '1'}), ['A', 'B']);
      expect(store.update('p1', unset: ['B']), ['A']);
      expect(store.read('p1'), {'A': '1'});
      expect(() => store.update('p1', set: {'LD_PRELOAD': 'x'}), throwsFormatException);
      if (!Platform.isWindows) {
        final mode = Process.runSync('stat', ['-c', '%a', store.fileFor('p1').path]).stdout.toString().trim();
        expect(mode, '600');
      }
    });

    test('a request from the project folder is consumed and replaced by names only', () {
      final dir = Directory.systemTemp.createTempSync('rt_env_req_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = writePreviewEnvRequest(dir, const PreviewEnvRequest(request: 'r1', set: {'K': 'tajne-123'}, unset: ['OLD']));
      file.setLastModifiedSync(DateTime.now().subtract(const Duration(seconds: 5)));
      final request = consumePreviewEnvRequest(dir)!;
      expect(request.request, 'r1');
      expect(request.set, {'K': 'tajne-123'});
      expect(request.unset, ['OLD']);
      expect(file.existsSync(), isFalse, reason: 'wartości nie zostają w folderze projektu');
      writePreviewEnvTemplate(dir, names: ['K'], lastRequest: 'r1', result: 'ok');
      expect(consumePreviewEnvRequest(dir), isNull, reason: 'wzór to nie prośba');
      final template = readPreviewEnvTemplate(dir)!;
      expect(template.names, ['K']);
      expect((template.lastRequest, template.result), ('r1', 'ok'));
      expect(file.readAsStringSync(), isNot(contains('tajne')));
    });
  });

  group('git exclude', () {
    test('RemoteAppTester files are excluded locally, once, without touching .gitignore', () {
      final dir = Directory.systemTemp.createTempSync('rt_git_');
      addTearDown(() => dir.deleteSync(recursive: true));
      Directory('${dir.path}/.git/info').createSync(recursive: true);
      File('${dir.path}/.git/info/exclude').writeAsStringSync('# git ls-files --others --exclude-from=.git/info/exclude\n*.log');
      expect(ensureGitExclude(dir), isTrue);
      expect(ensureGitExclude(dir), isFalse);
      final text = File('${dir.path}/.git/info/exclude').readAsStringSync();
      expect(text, contains('*.log\n'));
      expect(text, contains('.remoteapptester-*'));
      expect(text, contains('REMOTEAPPTESTER.md'));
      expect(File('${dir.path}/.gitignore').existsSync(), isFalse);
    });

    test('a worktree uses the exclude file of the main repository', () {
      final dir = Directory.systemTemp.createTempSync('rt_git_wt_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final main = Directory('${dir.path}/main/.git/worktrees/wt')..createSync(recursive: true);
      File('${main.path}/commondir').writeAsStringSync('../..\n');
      final wt = Directory('${dir.path}/wt')..createSync();
      File('${wt.path}/.git').writeAsStringSync('gitdir: ${main.path}\n');
      expect(ensureGitExclude(wt), isTrue);
      expect(File('${dir.path}/main/.git/info/exclude').readAsStringSync(), contains('.remoteapptester-*'));
    });

    test('a folder that is not a repository is left alone', () {
      final dir = Directory.systemTemp.createTempSync('rt_git_none_');
      addTearDown(() => dir.deleteSync(recursive: true));
      expect(ensureGitExclude(dir), isFalse);
    });
  });

  group('preview', () {
    late TestHost host;
    late PreviewManager manager;
    late PreviewEnvStore env;

    PreviewManager build({int firstPort = 47160, int portCount = 3}) {
      final tls = TlsIdentity.loadOrGenerate(
        certFile: File('${host.home.path}/config/tls_cert.pem'),
        keyFile: File('${host.home.path}/config/tls_key.pem'),
      );
      return PreviewManager(
        store: host.store,
        killSwitch: KillSwitch(),
        operationLog: OperationLog(File('${host.home.path}/logs/preview.log')),
        tailscaleAddress: () => InternetAddress.loopbackIPv4,
        settings: PreviewSettings(firstPort: firstPort, portCount: portCount, tailscaleServe: false),
        tls: SecurityContext()
          ..useCertificateChainBytes(utf8.encode(tls.certificatePem))
          ..usePrivateKeyBytes(utf8.encode(tls.privateKeyPem)),
        scriptDir: Directory('${host.home.path}/tmp'),
        env: env,
        portsFile: File('${host.home.path}/config/preview_ports.json'),
      );
    }

    setUp(() {
      host = TestHost();
      env = PreviewEnvStore(Directory('${host.home.path}/preview-env'));
      manager = build();
    });
    tearDown(() async {
      await manager.close();
      await host.dispose();
    });

    test('an app that exits without compile errors is restarted, not reported as failed', () async {
      final project = host.addProject('watch-exit');
      File('${project.path}/watch.dart').writeAsStringSync(_exitsOnceThenServes);
      project.previewCommand = '"${Platform.resolvedExecutable}" watch.dart {port}';
      host.store.saveOptions(project);
      final outcome = await manager.refreshForAgent(host.store.byId(project.id)!).timeout(const Duration(seconds: 90));
      expect(outcome.ok, isTrue, reason: '${outcome.message}\n${outcome.logTail.join('\n')}');
      expect(outcome.devices, isEmpty);
      expect(outcome.publicUrl, startsWith('https://127.0.0.1:'));
      expect(File('${project.path}/runs.txt').readAsStringSync(), '2');
    }, timeout: const Timeout(Duration(seconds: 120)));

    test('an app that keeps crashing at start is a real failure with the exception in log_tail', () async {
      final project = host.addProject('crash');
      File('${project.path}/watch.dart').writeAsStringSync(_alwaysCrashes);
      project.previewCommand = '"${Platform.resolvedExecutable}" watch.dart {port}';
      host.store.saveOptions(project);
      final outcome = await manager.refreshForAgent(host.store.byId(project.id)!).timeout(const Duration(seconds: 90));
      expect(outcome.ok, isFalse);
      expect(outcome.message, isNot(contains('0')), reason: 'bez „0 błędów”');
      expect(outcome.logTail.join('\n'), contains('Unhandled exception'));
    }, timeout: const Timeout(Duration(seconds: 120)));

    test('env values and the public address reach the app; values never reach the log', () async {
      final project = host.addProject('env-web');
      File('${project.path}/server.dart').writeAsStringSync(_envServer);
      project.previewCommand = '"${Platform.resolvedExecutable}" server.dart {port}';
      host.store.saveOptions(project);
      env.update(project.id, set: {'MY_SECRET': 'bardzo-tajne-haslo'});
      final events = <PreviewEvent>[];
      final running = Completer<void>();
      final sub = manager.watch(host.store.byId(project.id)!, requester: 'phone-1').listen((e) {
        events.add(e);
        if (e.state == PreviewState.PREVIEW_RUNNING && !running.isCompleted) running.complete();
      });
      addTearDown(sub.cancel);
      await running.future.timeout(const Duration(seconds: 60));
      final log = events.map((e) => e.logLine).join('\n');
      expect(log, contains('value=***'));
      expect(log, isNot(contains('bardzo-tajne-haslo')));
      expect(log, contains('public=https://127.0.0.1:${manager.publicUrl(project.id)!.split(':').last}'));
      expect(log, contains('host=127.0.0.1'));
      expect(manager.viewers(project.id), ['phone-1']);
    }, timeout: const Timeout(Duration(seconds: 90)));

    test('each project keeps its preview port', () async {
      final a = host.addProject('a');
      final b = host.addProject('b');
      for (final project in [a, b]) {
        File('${project.path}/server.dart').writeAsStringSync(_envServer);
        project.previewCommand = '"${Platform.resolvedExecutable}" server.dart {port}';
        host.store.saveOptions(project);
      }
      expect((await manager.refreshForAgent(host.store.byId(a.id)!)).ok, isTrue);
      final portA = manager.publicUrl(a.id);
      await manager.stop(a.id);
      expect((await manager.refreshForAgent(host.store.byId(b.id)!)).ok, isTrue);
      expect(manager.publicUrl(b.id), isNot(portA), reason: 'port projektu A jest zarezerwowany');
      await manager.close();
      manager = build(); // po restarcie RemoteAppTestera
      expect((await manager.refreshForAgent(host.store.byId(a.id)!)).ok, isTrue);
      expect(manager.publicUrl(a.id), portA);
    }, timeout: const Timeout(Duration(seconds: 120)));

    test('a screenshot is saved next to the feedback file and linked; non-images are ignored', () {
      final project = host.addProject('shot');
      final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3]);
      manager.reportIssue(project, PreviewIssue(note: 'z obrazkiem', screenshot: png), deviceName: 'Pixel', now: DateTime(2026, 12, 3, 10, 15, 2));
      final shot = File('${project.path}/$previewFeedbackDirName/2026-12-03_10-15-02.png');
      expect(shot.readAsBytesSync(), png);
      final text = File('${project.path}/$previewFeedbackFileName').readAsStringSync();
      expect(text, contains('($previewFeedbackDirName/2026-12-03_10-15-02.png)'));
      manager.reportIssue(project, PreviewIssue(note: 'zły', screenshot: utf8.encode('<script>')), deviceName: 'Pixel');
      expect(Directory('${project.path}/$previewFeedbackDirName').listSync(), hasLength(1));
    });
  });

  group('agent', () {
    late TestHost host;
    late SignalWatcher watcher;
    late PreviewEnvStore env;

    setUp(() {
      host = TestHost();
      env = PreviewEnvStore(Directory('${host.home.path}/preview-env'));
      watcher = SignalWatcher(
        store: host.store,
        engine: host.engine,
        killSwitch: KillSwitch(),
        operationLog: host.operationLog,
        env: env,
        interval: const Duration(milliseconds: 200),
        settle: Duration.zero,
      );
    });
    tearDown(() async {
      watcher.close();
      await host.dispose();
    });

    test('rt env set stores the value outside the project and lists only names', () async {
      final project = host.addProject('apka');
      final previous = Directory.current;
      addTearDown(() => Directory.current = previous);
      expect(await runCli(['--cwd', project.path, 'env', 'set', 'EK_DB_PASSWORD=sekret-42', 'EK_DB_HOST=db']), 0);
      expect(env.read(project.id), {'EK_DB_PASSWORD': 'sekret-42', 'EK_DB_HOST': 'db'});
      final inFolder = File('${project.path}/$previewEnvRequestFileName').readAsStringSync();
      expect(inFolder, contains('EK_DB_PASSWORD'));
      expect(inFolder, isNot(contains('sekret-42')));
      expect(await runCli(['--cwd', project.path, 'env', 'unset', 'EK_DB_HOST']), 0);
      expect(env.read(project.id).keys, ['EK_DB_PASSWORD']);
      expect(await runCli(['--cwd', project.path, 'env', 'set', 'LD_PRELOAD=/tmp/x.so']), 64);
      expect(File('${host.home.path}/logs/operations.log').readAsStringSync(), isNot(contains('sekret-42')));
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('a web preview that is done ends with 0 even when no phone has it open; build/push keep code 4', () async {
      final project = host.addProject('web');
      final previous = Directory.current;
      addTearDown(() => Directory.current = previous);
      // RemoteAppTester (udawany): odbiera sygnał i zapisuje wynik podglądu bez telefonów.
      Future<int> answer(String action) async {
        final cli = runCli(['--cwd', project.path, 'sg', '--build', '--wait', '--json', '--timeout', '30']);
        String? request;
        while (request == null) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          request = RegExp(r'request: "([0-9a-f]+)"').firstMatch(agentSignalFile(project.directory).readAsStringSync())?.group(1);
        }
        writeAgentStatus(project.directory, {'request': request, 'action': action, 'state': 'done', 'message': 'ok', 'devices': <Object>[]});
        return cli;
      }

      watcher.close(); // bez prawdziwego odbiorcy sygnałów
      expect(await answer('preview'), 0);
      expect(await answer('build'), 4);
    }, timeout: const Timeout(Duration(seconds: 60)));
  });
}
