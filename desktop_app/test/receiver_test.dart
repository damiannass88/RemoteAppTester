import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';
import 'package:remotetester_host/build/artifact_registry.dart';
import 'package:remotetester_host/build/build_engine.dart';
import 'package:remotetester_host/build/command_runner.dart';
import 'package:remotetester_host/build/operation_log.dart';
import 'package:remotetester_host/generated/remote_tester.pbgrpc.dart';
import 'package:remotetester_host/pairing/device_registry.dart';
import 'package:remotetester_host/pairing/nonce_store.dart';
import 'package:remotetester_host/pairing/pairing_uri.dart';
import 'package:remotetester_host/pairing/rate_limiter.dart';
import 'package:remotetester_host/project/build_profile.dart';
import 'package:remotetester_host/security/tls_identity.dart';
import 'package:remotetester_host/server/delivery_hub.dart';
import 'package:remotetester_host/server/host_agent_service.dart';
import 'package:remotetester_host/server/kill_switch.dart';
import 'package:remotetester_host/store/project_store.dart';
import 'package:flutter/material.dart';
import 'package:remotetester_desktop/app_mode.dart';
import 'package:remotetester_desktop/i18n.dart';
import 'package:remotetester_desktop/receiver/ui/receiver_home.dart';
import 'package:remotetester_desktop/ui/mode_choice_page.dart';
import 'package:remotetester_desktop/ui/tailscale_policy_dialog.dart';
import 'package:remotetester_host/net/tailscale_policy.dart';
import 'package:remotetester_desktop/receiver/adb.dart';
import 'package:remotetester_desktop/receiver/preview_tunnel.dart';
import 'package:remotetester_desktop/receiver/receiver_controller.dart';
import 'package:remotetester_desktop/receiver/server_client.dart';
import 'package:remotetester_desktop/receiver/server_pairing.dart';
import 'package:remotetester_desktop/sound_player.dart';

/// Serwer RemoteAppTester w procesie testu (jak na VPS): baza, silnik buildów, gRPC po TLS.
class _Server {
  _Server._(this.home, this.store, this.devices, this.engine, this.deliveries, this.tls, this.grpc);

  final Directory home;
  final ProjectStore store;
  final DeviceRegistry devices;
  final BuildEngine engine;
  final DeliveryHub deliveries;
  final TlsIdentity tls;
  final Server grpc;
  int get port => grpc.port!;

  static Future<_Server> start() async {
    final home = Directory.systemTemp.createTempSync('rt_receiver_srv_');
    final store = ProjectStore.open(home: home.path);
    final devices = DeviceRegistry(File('${home.path}/config/paired_devices.json'));
    final log = OperationLog(File('${home.path}/logs/operations.log'));
    final artifacts = ArtifactRegistry();
    final engine = BuildEngine(
      runner: CommandRunner(scriptDir: Directory('${home.path}/tmp')),
      artifacts: artifacts,
      operationLog: log,
      dataDir: home,
      store: store,
    );
    final deliveries = DeliveryHub(finished: engine.onFinished, devices: devices);
    final tls = TlsIdentity.loadOrGenerate(certFile: File('${home.path}/tls/cert.pem'), keyFile: File('${home.path}/tls/key.bin'));
    final service = HostAgentService(
      store: store,
      engine: engine,
      deliveries: deliveries,
      devices: devices,
      operationLog: log,
      artifacts: artifacts,
      rateLimiter: RateLimiter(maxRequestsPerMinutePerDevice: 1000),
      nonceStore: NonceStore(),
      killSwitch: KillSwitch(),
    );
    final grpc = Server.create(services: [service]);
    await grpc.serve(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      security: ServerTlsCredentials(certificate: utf8.encode(tls.certificatePem), privateKey: utf8.encode(tls.privateKeyPem)),
    );
    return _Server._(home, store, devices, engine, deliveries, tls, grpc);
  }

  ProjectRecord addProject(String name) {
    final dir = Directory('${home.path}/projects/$name')..createSync(recursive: true);
    File('${dir.path}/pubspec.yaml').writeAsStringSync('name: $name\nflutter:\n');
    final record = store.add(dir);
    store.saveProfiles(record.id, [BuildProfile(name: 'Debug', steps: const [BuildStep('Zbuduj', 'echo apk> out.apk')], artifact: 'out.apk')]);
    final fresh = store.byId(record.id)!..phoneTrigger = true;
    store.saveOptions(fresh);
    return store.byId(record.id)!;
  }

  String pairingLink(String name, {String? fingerprint}) => buildPairingUri(
        host: '127.0.0.1',
        port: port,
        device: devices.register(name),
        certFingerprintSha256Hex: fingerprint ?? tls.fingerprintSha256Hex,
      );

  Future<void> close() async {
    await grpc.shutdown();
    await deliveries.close();
    await engine.close();
    store.close();
    for (var i = 0; i < 50 && home.existsSync(); i++) {
      try {
        home.deleteSync(recursive: true);
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  }
}

Future<void> _until(bool Function() condition, {Duration timeout = const Duration(seconds: 30)}) async {
  final end = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('warunek niespełniony');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

/// Żądanie HTTP przez gołe gniazdo (HttpClient w testach widżetów jest atrapą).
Future<String> _get(int port, String path) async {
  final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
  socket.write('GET $path HTTP/1.1\r\nHost: localhost:$port\r\nConnection: close\r\n\r\n');
  await socket.flush();
  final reply = await utf8.decoder.bind(socket).join().timeout(const Duration(seconds: 20));
  socket.destroy();
  return reply;
}

void main() {
  late Directory data;
  late Directory previousCwd;

  setUpAll(() {
    previousCwd = Directory.current;
    data = Directory.systemTemp.createTempSync('rt_receiver_data_');
    // Tryb odbioru zapisuje parowanie i instalki względem katalogu danych (bieżącego).
    Directory.current = data;
    SoundPlayer.enabled.value = false;
    // Test nie może instalować niczego na prawdziwym urządzeniu adb tego komputera.
    ReceiverPrefs.installWithAdb.value = false;
    ReceiverPrefs.openWebOnAgentChange.value = false;
  });

  tearDownAll(() {
    Directory.current = previousCwd;
    try {
      data.deleteSync(recursive: true);
    } on FileSystemException {
      // Pliki mogą być jeszcze otwarte — katalog tymczasowy.
    }
  });

  group('link parowania', () {
    const fp = 'ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12ab12';

    test('poprawny link z rt p', () {
      final p = parsePairingLink(' remoteapptester://pair?host=100.64.0.5&port=47051&device_id=d1&secret=s3cr3t&cert_fp=$fp&name=Windows \n')!;
      expect(p.host, '100.64.0.5');
      expect(p.port, 47051);
      expect(p.deviceId, 'd1');
      expect(p.secret, 's3cr3t');
      expect(p.certFingerprint, fp);
      expect(p.deviceName, 'Windows');
    });

    test('bez odcisku certyfikatu, z innym schematem albo złym portem — odrzucony', () {
      expect(parsePairingLink('remoteapptester://pair?host=h&port=1&device_id=d&secret=s'), isNull);
      expect(parsePairingLink('remoteapptester://pair?host=h&port=1&device_id=d&secret=s&cert_fp=xyz'), isNull);
      expect(parsePairingLink('https://pair?host=h&port=1&device_id=d&secret=s&cert_fp=$fp'), isNull);
      expect(parsePairingLink('remoteapptester://pair?host=h&port=99999&device_id=d&secret=s&cert_fp=$fp'), isNull);
      expect(parsePairingLink('to nie link'), isNull);
    });
  });

  test('adb devices -l: tylko gotowe urządzenia', () {
    final devices = parseAdbDevices('List of devices attached\n'
        'emulator-5554          device product:sdk_gphone64 model:sdk_gphone64_x86_64 device:emu64x transport_id:1\n'
        'R5CT1234ABC            unauthorized usb:1-1 transport_id:2\n'
        '0123456789             device usb:1-2 product:husky model:Pixel_8_Pro device:husky transport_id:3\n');
    expect(devices.map((d) => d.serial), ['emulator-5554', '0123456789']);
    expect(devices.first.isEmulator, isTrue);
    expect(devices.last.label, 'Pixel 8 Pro (0123456789)');
  });

  group('połączenie z serwerem', () {
    late _Server server;

    setUp(() async => server = await _Server.start());
    tearDown(() async {
      ServerPairing.clear();
      await server.close();
    });

    test('parowanie wymienia jednorazowy kod na własny sekret, zapisany zaszyfrowany', () async {
      final link = server.pairingLink('Windows');
      final pairing = parsePairingLink(link)!;
      final client = ServerClient.open(pairing);
      await client.rotateSecretIfDue();
      await client.close();

      final saved = ServerPairing.load()!;
      expect(saved.secret, isNot(parsePairingLink(link)!.secret));
      expect(saved.rotatedAt, isNotNull);
      // Plik nie zawiera sekretu jawnym tekstem (DPAPI).
      expect(utf8.decode(File('receiver/server.bin').readAsBytesSync(), allowMalformed: true).contains(saved.secret), isFalse);

      // Stary kod z linku już nie działa.
      final reused = ServerClient.open(parsePairingLink(link)!);
      await expectLater(reused.ping(), throwsA(isA<GrpcError>().having((e) => e.code, 'code', StatusCode.unauthenticated)));
      await reused.close();
    });

    test('inny certyfikat niż z parowania — połączenie odrzucone', () async {
      final pairing = parsePairingLink(server.pairingLink('Windows', fingerprint: 'f' * 64))!;
      final client = ServerClient.open(pairing);
      await expectLater(client.ping(), throwsA(isA<GrpcError>()));
      expect(client.pinningFailure, isNotNull);
      expect(client.pinningFailure!.actual, server.tls.fingerprintSha256Hex);
      // Komunikat o zmianie certyfikatu zamiast ogólnego „brak połączenia”.
      expect(describeError(GrpcError.unavailable(), client), isNot(describeError(GrpcError.unavailable())));
      await client.close();
    });

    test('tryb odbioru: projekty, build z tego komputera i pobrana instalka z sumą SHA-256', () async {
      final project = server.addProject('apka');
      final c = ReceiverController();
      addTearDown(c.dispose);
      expect(c.state, ServerState.unpaired);

      await c.pair(parsePairingLink(server.pairingLink('Windows'))!);
      printOnFailure('stan: ${c.state} ${c.stateDetail}');
      await _until(() => c.state == ServerState.connected && c.projects.isNotEmpty);
      expect(c.projects.single.displayName, 'apka');
      expect(c.projects.single.phoneTriggerAllowed, isTrue);
      await _until(() => c.deliveriesConnected);

      await c.startBuild(c.projects.single);
      try {
        await _until(() => c.artifacts[project.id]?.stage == ArtifactStage.downloaded, timeout: const Duration(seconds: 60));
      } on TimeoutException {
        fail('build: ${c.builds[project.id]?.phase} ${c.builds[project.id]?.log.join('\n')}\n'
            'instalka:${c.artifacts[project.id]?.stage} ${c.artifacts[project.id]?.message}');
      }
      final file = c.artifacts[project.id]!.file!;
      expect(file.readAsStringSync().trim(), 'apk');
      expect(c.builds[project.id]!.phase, BuildPhase.DONE);
      expect(c.builds[project.id]!.log, isNotEmpty);

      // Dostawy: ten komputer może zamówić nowe wersje projektu.
      await c.setDeliverHere(c.projects.single, true);
      expect(server.store.byId(project.id)!.deliversTo(c.pairing!.deviceId), isTrue);

      await c.unpair();
      expect(c.state, ServerState.unpaired);
      expect(ServerPairing.load(), isNull);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('ekrany trybu odbioru: parowanie, aplikacje z serwera, ustawienia', (tester) async {
      UiSettings.language.value = AppLanguage.pl;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 1000);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final c = (await tester.runAsync(() async => ReceiverController()))!;

      await tester.pumpWidget(MaterialApp(home: ReceiverHomePage(controller: c)));
      expect(find.text('Połącz ten komputer z serwerem RemoteAppTester'), findsOneWidget);
      expect(find.textContaining('rt p "'), findsOneWidget);
      // Reguły dostępu są przed linkiem parowania — bez nich połączenie się nie uda.
      expect(tester.getTopLeft(find.text('2. Reguły dostępu Tailscale')).dy,
          lessThan(tester.getTopLeft(find.text('3. Link parowania na serwerze')).dy));
      expect(find.text('Generuj JSON dla Tailscale'), findsOneWidget);

      server.addProject('apka');
      await tester.runAsync(() async {
        await c.pair(parsePairingLink(server.pairingLink('Windows'))!);
        await _until(() => c.projects.isNotEmpty && c.state == ServerState.connected);
      });
      await tester.pump();
      expect(find.text('apka'), findsWidgets);
      expect(find.text('Zbuduj i pobierz'), findsOneWidget);
      expect(find.text('Wysyłaj nowe wersje na ten komputer'), findsOneWidget);
      expect(find.textContaining('Połączono z serwerem 127.0.0.1'), findsOneWidget);

      await tester.tap(find.text('Ustawienia'));
      await tester.pump();
      expect(find.text('Tryb pracy'), findsOneWidget);
      expect(find.text('Przełącz na: Ten komputer buduje aplikacje'), findsOneWidget);
      expect(find.text('Otwieraj stronę, gdy agent AI zgłosi zmiany'), findsOneWidget);
      expect(find.text('Generuj JSON dla Tailscale'), findsOneWidget);

      await tester.runAsync(() async {
        await c.unpair();
        c.dispose();
        // Odczyty procesów z initState (tailscale status, autostart) — niech się zakończą.
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });

    test('wykorzystany link — czytelny błąd, parowanie niezapisane', () async {
      final link = server.pairingLink('Windows');
      final first = ServerClient.open(parsePairingLink(link)!);
      await first.rotateSecretIfDue();
      await first.close();
      ServerPairing.clear();

      final c = ReceiverController();
      addTearDown(c.dispose);
      await expectLater(c.pair(parsePairingLink(link)!), throwsA(isA<StateError>().having((e) => e.message, 'message', contains('rt p'))));
      expect(c.pairing, isNull);
      expect(ServerPairing.load(), isNull);
    });
  });

  testWidgets('pierwsze uruchomienie: wybór trybu', (tester) async {
    UiSettings.language.value = AppLanguage.pl;
    AppMode? chosen;
    await tester.pumpWidget(MaterialApp(home: ModeChoicePage(onChosen: (m) => chosen = m)));
    expect(find.text('Ten komputer buduje aplikacje'), findsOneWidget);
    await tester.tap(find.text('Odbiór z serwera (VPS)'));
    expect(chosen, AppMode.receiver);
  });

  group('reguły dostępu Tailscale', () {
    // Sieć widziana z komputera „dell”: VPS, drugi komputer i telefon.
    final tailnet = parseTailscaleStatus('''
{
  "Self": {"HostName": "DELL", "DNSName": "dell.tail2ff74a.ts.net.", "OS": "windows", "TailscaleIPs": ["100.81.17.106"], "Online": true},
  "Peer": {
    "a": {"DNSName": "xiaomi-15-ultra.tail2ff74a.ts.net.", "OS": "android", "TailscaleIPs": ["100.111.210.37"], "Online": true},
    "b": {"DNSName": "agents-vps.tail2ff74a.ts.net.", "OS": "linux", "TailscaleIPs": ["100.80.58.28"], "Online": true},
    "c": {"DNSName": "laptop.tail2ff74a.ts.net.", "OS": "windows", "TailscaleIPs": ["100.64.0.9"], "Online": false}
  }
}''');

    Future<List<Object?>> grants(WidgetTester tester) async {
      await tester.pump();
      final json = tester.widget<SelectableText>(find.byType(SelectableText).last).data!;
      return (jsonDecode(json) as Map)['grants'] as List<Object?>;
    }

    Future<void> open(WidgetTester tester, Widget dialog) async {
      UiSettings.language.value = AppLanguage.pl;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 1600);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: dialog)));
      await tester.pump();
    }

    testWidgets('tryb odbioru: ten komputer → serwer z parowania, osobna reguła', (tester) async {
      await open(
        tester,
        TailscalePolicyDialog(
          receiverMode: true,
          serverHint: '100.80.58.28',
          port: 47051,
          previewPorts: '47100-47109',
          loadTailnet: () async => tailnet,
        ),
      );
      expect(find.text('Komputery w trybie odbioru (łączą się jak telefon)'), findsOneWidget);
      expect(find.text('dell (ten komputer)'), findsOneWidget);
      const ip = ['tcp:47051', 'tcp:47100-47109'];
      expect(await grants(tester), [
        {'src': ['xiaomi-15-ultra'], 'dst': ['agents-vps'], 'ip': ip},
        {'src': ['dell'], 'dst': ['agents-vps'], 'ip': ip},
      ]);
    });

    testWidgets('tryb odbioru bez wskazanego serwera: prośba o wybór, nic nie otwiera', (tester) async {
      await open(
        tester,
        TailscalePolicyDialog(receiverMode: true, port: 47051, previewPorts: '47100-47109', loadTailnet: () async => tailnet),
      );
      expect(find.text('Zaznacz serwer, z którym łączy się ten komputer.'), findsOneWidget);
      expect(await grants(tester), isEmpty);
    });

    testWidgets('tryb serwera: zaznaczony komputer w trybie odbioru dostaje dostęp do tego komputera', (tester) async {
      await open(
        tester,
        TailscalePolicyDialog(port: 47051, previewPorts: '47100-47109', loadTailnet: () async => tailnet),
      );
      expect((await grants(tester)).length, 1);
      // Druga lista komputerów to „w trybie odbioru”.
      await tester.tap(find.widgetWithText(CheckboxListTile, 'laptop').last);
      const ip = ['tcp:47051', 'tcp:47100-47109'];
      expect(await grants(tester), [
        {'src': ['xiaomi-15-ultra'], 'dst': ['dell'], 'ip': ip},
        {'src': ['laptop'], 'dst': ['dell'], 'ip': ip},
      ]);
    });
  });

  group('tunel podglądu', () {
    late SecureServerSocket site;
    late TlsIdentity tls;
    late Directory dir;

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('rt_tunnel_');
      tls = TlsIdentity.loadOrGenerate(certFile: File('${dir.path}/cert.pem'), keyFile: File('${dir.path}/key.bin'));
      site = await SecureServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
        SecurityContext()
          ..useCertificateChainBytes(utf8.encode(tls.certificatePem))
          ..usePrivateKeyBytes(utf8.encode(tls.privateKeyPem)),
      );
      // Najprostszy serwer HTTP: odpowiada ścieżką żądania.
      site.listen(onError: (_) {}, (socket) {
        utf8.decoder.bind(socket).first.then((request) {
          final path = request.split(' ')[1];
          socket.write('HTTP/1.1 200 OK\r\nContent-Length: ${path.length}\r\nConnection: close\r\n\r\n$path');
          socket.close();
        });
      });
    });

    tearDown(() async {
      await site.close();
      dir.deleteSync(recursive: true);
    });

    test('przeglądarka → localhost → TLS z certyfikatem z parowania', () async {
      final tunnel = await PreviewTunnel.start(remoteHost: '127.0.0.1', remotePort: site.port, fingerprint: tls.fingerprintSha256Hex);
      addTearDown(tunnel.close);
      final url = tunnel.localUrl('https://100.64.0.5:${site.port}/strona?rt_preview_token=abc');
      expect(url, 'http://localhost:${tunnel.port}/strona?rt_preview_token=abc');

      expect(await _get(tunnel.port, '/strona?rt_preview_token=abc'), endsWith('\r\n\r\n/strona?rt_preview_token=abc'));
    });

    test('inny certyfikat — tunel nie przepuszcza', () async {
      final tunnel = await PreviewTunnel.start(remoteHost: '127.0.0.1', remotePort: site.port, fingerprint: '0' * 64);
      addTearDown(tunnel.close);
      // Tunel zamyka połączenie bez odpowiedzi.
      expect(await _get(tunnel.port, '/'), isEmpty);
      expect(tunnel.rejectedFingerprint, tls.fingerprintSha256Hex);
    });
  });
}
