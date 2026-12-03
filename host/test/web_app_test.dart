import 'dart:convert';
import 'dart:io';

import 'package:remotetester_host/build/operation_log.dart';
import 'package:remotetester_host/cli/remotetester_cli.dart';
import 'package:remotetester_host/preview/preview_manager.dart';
import 'package:remotetester_host/project/agent_guide.dart';
import 'package:remotetester_host/security/tls_identity.dart';
import 'package:remotetester_host/server/kill_switch.dart';
import 'package:remotetester_host/server/signal_watcher.dart';
import 'package:test/test.dart';

import 'support.dart';

/// „Serwer” udający `dotnet watch` po nieudanej kompilacji: błędy i czekanie na zmianę pliku.
const _failingWatch = r'''
import 'dart:io';
Future<void> main(List<String> args) async {
  print('dotnet watch 🔨 Building /p/App.csproj ...');
  print('dotnet watch ❌ /p/Pages/Card.razor(60,74): error RZ2005: The section directive must appear at the start of the line. [/p/App.csproj]');
  print('dotnet watch ❌ /p/Pages/Card.razor(60,81): error RZ1011: The section directives value(s) must be separated by whitespace. [/p/App.csproj]');
  print('dotnet watch ❌ /p/Pages/Card.razor(60,74): error RZ2005: The section directive must appear at the start of the line. [/p/App.csproj]');
  print('dotnet watch ⏳ Waiting for a file to change before restarting ...');
  await Future<void>.delayed(const Duration(minutes: 5));
}
''';

const _okServer = r'''
import 'dart:io';
Future<void> main(List<String> args) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, int.parse(args.first));
  print('listening');
  await for (final req in server) {
    req.response.write('ok');
    await req.response.close();
  }
}
''';

/// Folder aplikacji ASP.NET (bez receptury APK).
Directory _aspNetFolder(Directory home, String name) {
  final dir = Directory('${home.path}/projects/$name/src/Web')..createSync(recursive: true);
  File('${dir.path}/Web.csproj').writeAsStringSync('<Project Sdk="Microsoft.NET.Sdk.Web"></Project>');
  return dir.parent.parent;
}

void main() {
  group('build log lines', () {
    test('dotnet watch failure, errors and a new attempt are recognised', () {
      expect(classifyPreviewBuildLine('dotnet watch ⏳ Waiting for a file to change before restarting ...'), PreviewBuildLine.waiting);
      expect(classifyPreviewBuildLine('Build FAILED.'), PreviewBuildLine.failed);
      expect(classifyPreviewBuildLine('dotnet watch ❌ /p/X.razor(60,73): error RZ9979: Code blocks'), PreviewBuildLine.error);
      expect(classifyPreviewBuildLine('/p/Program.cs(3,1): error CS1002: ; expected [/p/App.csproj]'), PreviewBuildLine.error);
      expect(classifyPreviewBuildLine('dotnet watch 🔨 Building /p/App.csproj ...'), PreviewBuildLine.building);
      expect(classifyPreviewBuildLine('dotnet watch 🔥 Hot reload enabled.'), PreviewBuildLine.other);
      expect(classifyPreviewBuildLine('info: Microsoft.Hosting.Lifetime[14] Now listening on: http://127.0.0.1:5000'), PreviewBuildLine.other);
    });
  });

  group('web projects', () {
    late TestHost host;
    setUp(() => host = TestHost());
    tearDown(() => host.dispose());

    test('an ASP.NET folder is a web app with a web guide for agents', () {
      final record = host.store.add(_aspNetFolder(host.home, 'shop'));
      expect(isWebApp(record), isTrue);
      final guide = agentGuideFile(record.directory).readAsStringSync();
      expect(guide, contains('aplikacja web „shop” (ASP.NET)'));
      expect(guide, contains('rt sg -m "co zmieniono" --build --wait --json'));
      expect(guide, contains('nie uruchamiaj `rt a`'));
      expect(File('${record.path}/CLAUDE.md').readAsStringSync(), contains('aplikacja web (ASP.NET)'));
    });

    test('real APK commands keep the project installable', () {
      final record = host.store.add(_aspNetFolder(host.home, 'twa'));
      host.store.saveProfiles(record.id, [fakeProfile()]);
      expect(isWebApp(host.store.byId(record.id)!), isFalse);
    });

    test('a missing REMOTEAPPTESTER.md is restored', () {
      final record = host.store.add(_aspNetFolder(host.home, 'gone'));
      agentGuideFile(record.directory).deleteSync();
      final watcher = SignalWatcher(store: host.store, engine: host.engine, killSwitch: KillSwitch(), operationLog: host.operationLog);
      addTearDown(watcher.close);
      watcher.restoreMissingGuides();
      expect(agentGuideFile(record.directory).existsSync(), isTrue);
    });

    test('an agent outside the assigned folder is pointed to it', () {
      final root = Directory('${host.home.path}/srv')..createSync();
      final assigned = Directory('${root.path}/iKolejka')..createSync();
      File('${assigned.path}/$agentGuideFileName').writeAsStringSync('x');
      final text = notAProjectText('/home/agent/repos/iKolejka', projectsRoot: root.path);
      expect(text, contains('Ten projekt jest w RemoteAppTester w folderze'));
      expect(text, contains('iKolejka"'));
      expect(text, contains('rt sg'));
    });
  });

  group('agent refresh', () {
    late TestHost host;
    late PreviewManager manager;

    setUp(() {
      host = TestHost();
      final tls = TlsIdentity.loadOrGenerate(
        certFile: File('${host.home.path}/config/tls_cert.pem'),
        keyFile: File('${host.home.path}/config/tls_key.pem'),
      );
      manager = PreviewManager(
        store: host.store,
        killSwitch: KillSwitch(),
        operationLog: OperationLog(File('${host.home.path}/logs/preview.log')),
        tailscaleAddress: () => InternetAddress.loopbackIPv4,
        settings: const PreviewSettings(firstPort: 47180, portCount: 2, tailscaleServe: false),
        tls: SecurityContext()
          ..useCertificateChainBytes(utf8.encode(tls.certificatePem))
          ..usePrivateKeyBytes(utf8.encode(tls.privateKeyPem)),
        scriptDir: Directory('${host.home.path}/tmp'),
      );
    });
    tearDown(() async {
      await manager.close();
      await host.dispose();
    });

    test('a compile failure is reported to the agent with the errors, without waiting for a timeout', () async {
      final project = host.addProject('broken-web');
      File('${project.path}/watch.dart').writeAsStringSync(_failingWatch);
      project.previewCommand = '"${Platform.resolvedExecutable}" watch.dart {port}';
      host.store.saveOptions(project);
      final outcome = await manager.refreshForAgent(host.store.byId(project.id)!).timeout(const Duration(seconds: 60));
      expect(outcome.ok, isFalse);
      expect(outcome.message, contains('2'));
      expect(outcome.logTail, hasLength(2));
      expect(outcome.logTail.first, contains('error RZ2005'));
      expect(manager.buildFailed(project.id), isTrue);
      expect(manager.isRunning(project.id), isTrue, reason: 'serwer czeka na poprawkę, nie jest zatrzymany');
    });

    test('a working site is reported as done, and a second signal restarts it', () async {
      final project = host.addProject('ok-web');
      File('${project.path}/server.dart').writeAsStringSync(_okServer);
      project.previewCommand = '"${Platform.resolvedExecutable}" server.dart {port}';
      host.store.saveOptions(project);
      final first = await manager.refreshForAgent(host.store.byId(project.id)!).timeout(const Duration(seconds: 60));
      expect(first.ok, isTrue, reason: first.message);
      final second = await manager.refreshForAgent(host.store.byId(project.id)!).timeout(const Duration(seconds: 60));
      expect(second.ok, isTrue, reason: second.message);
    });
  });

}
