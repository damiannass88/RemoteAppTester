import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:remotetester_host/config/host_config.dart';
import 'package:remotetester_host/security/secret_store.dart';
import 'package:remotetester_host/server/host_runtime.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'app_controller.dart';
import 'app_mode.dart';
import 'i18n.dart';
import 'receiver/receiver_controller.dart';
import 'receiver/ui/receiver_home.dart';
import 'ui/home_page.dart';
import 'ui/mode_choice_page.dart';
import 'ui/settings_page.dart';

/// Aplikacja okienkowa RemoteAppTester (Windows) w jednym z dwóch trybów:
/// - **host** — zarządzanie projektami, równoległe buildy w tle i serwer dla
///   telefonów-pilotów, w jednym procesie;
/// - **odbiór** — ten komputer łączy się z serwerem RemoteAppTester (np. na VPS)
///   jak telefon i otwiera testowane aplikacje (strony w przeglądarce, instalki APK).
/// Zamknięcie okna chowa ją do zasobnika; praca trwa dalej.
Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final startMinimized = args.contains('--minimized');
  // Uruchomienie po przełączeniu trybu: poprzednia kopia właśnie się zamyka.
  final switched = args.contains('--switched');

  // Katalog danych (konfiguracja, zaszyfrowana baza, logi) — wspólny z `rt`.
  final home = Directory(defaultHostHome())..createSync(recursive: true);
  Directory.current = home;
  UiSettings.load();
  ReceiverPrefs.load();

  await windowManager.ensureInitialized();
  await migrateLegacyAutostart();
  switchAppModeHandler = switchAppMode;

  var mode = loadAppMode();
  // Instalacja sprzed wyboru trybu (jest konfiguracja hosta) pracuje dalej jak dotąd.
  if (mode == null && File(hostConfigPath).existsSync()) saveAppMode(mode = AppMode.host);
  if (mode == null) {
    if (await _ReceiverInstance.showExisting()) exit(0);
    await _prepareWindow(show: true);
    final chosen = Completer<AppMode>();
    runApp(_Shell(home: () => ModeChoicePage(onChosen: chosen.complete)));
    saveAppMode(mode = await chosen.future);
  }
  if (mode == AppMode.receiver) {
    await _startReceiver(startMinimized: startMinimized, switched: switched);
  } else {
    await _startHost(home, startMinimized: startMinimized);
  }
}

Future<void> _startHost(Directory home, {required bool startMinimized}) async {
  HostRuntime runtime;
  try {
    HostRuntime.ensureConfig();
    // Druga kopia aplikacji: poproś działającą o pokazanie okna i zakończ.
    if (await _showRunningInstance()) exit(0);
    runtime = await HostRuntime.start(onShow: _showWindow);
  } on Object catch (e) {
    await _showWindow();
    runApp(_StartupError(error: e.toString(), home: home.path));
    return;
  }

  final controller = AppController(runtime);
  await _prepareWindow(show: !startMinimized);
  _shutdown = () async {
    await trayManager.destroy();
    await controller.runtime.shutdown();
  };
  await _setupTray([
    (key: 'pause', label: () => controller.paused ? tr('Wznów przyjmowanie buildów') : tr('Wstrzymaj nowe buildy'), action: controller.togglePause),
  ]);
  runApp(_Shell(home: () => HomePage(controller: controller)));
}

Future<void> _startReceiver({required bool startMinimized, required bool switched}) async {
  // Druga kopia: pokaż okno działającej i zakończ.
  if (await _ReceiverInstance.showExisting()) exit(0);
  final instance = await _ReceiverInstance.bind(waitForPrevious: switched);
  final controller = ReceiverController();
  await _prepareWindow(show: !startMinimized);
  _shutdown = () async {
    await trayManager.destroy();
    controller.dispose();
    await instance?.close();
  };
  await _setupTray([
    (key: 'reconnect', label: () => tr('Połącz ponownie z serwerem'), action: () => controller.connect()),
  ]);
  runApp(_Shell(home: () => ReceiverHomePage(controller: controller)));
}

bool _windowPrepared = false;

Future<void> _prepareWindow({required bool show}) async {
  if (_windowPrepared) {
    if (show) await _showWindow();
    return;
  }
  _windowPrepared = true;
  await windowManager.waitUntilReadyToShow(
    const WindowOptions(
      title: 'RemoteAppTester',
      size: Size(1280, 820),
      minimumSize: Size(960, 620),
      center: true,
    ),
    () async {
      await windowManager.setPreventClose(true);
      if (show) await _showWindow();
    },
  );
}

/// Zatrzymanie bieżącego trybu (zasobnik, serwer albo połączenie z serwerem).
Future<void> Function() _shutdown = () async {};

Future<void> _showWindow() async {
  await windowManager.show();
  await windowManager.focus();
}

/// Czy działa już inna kopia (port lokalnego kanału zajęty) — jeśli tak,
/// prosi ją przez uwierzytelniony kanał 127.0.0.1 o pokazanie okna.
Future<bool> _showRunningInstance() async {
  final tokenFile = File(controlTokenPath);
  if (!tokenFile.existsSync()) return false;
  try {
    final config = HostConfig.load(hostConfigPath);
    final token = utf8.decode(SecretStore.forPlatform().read(tokenFile));
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      final request = await client.post('127.0.0.1', resolveControlPort(config), '/v1/show');
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final response = await request.close();
      await response.drain<void>();
      return response.statusCode == 200;
    } finally {
      client.close(force: true);
    }
  } on Object {
    return false;
  }
}

typedef _TrayItem = ({String key, String Function() label, void Function() action});

Future<void> _setupTray(List<_TrayItem> extra) async {
  await trayManager.setIcon('assets/tray_icon.ico');
  await trayManager.setToolTip('RemoteAppTester');
  Future<void> rebuildMenu() => trayManager.setContextMenu(Menu(items: [
        MenuItem(key: 'show', label: tr('Pokaż RemoteAppTester')),
        for (final item in extra) MenuItem(key: item.key, label: item.label()),
        MenuItem.separator(),
        MenuItem(key: 'quit', label: tr('Zakończ RemoteAppTester')),
      ]));
  await rebuildMenu();
  UiSettings.language.addListener(rebuildMenu);
  trayManager.addListener(_TrayHandler(extra, rebuildMenu));
}

class _TrayHandler with TrayListener {
  _TrayHandler(this.extra, this.rebuildMenu);
  final List<_TrayItem> extra;
  final Future<void> Function() rebuildMenu;

  @override
  void onTrayIconMouseDown() => _showWindow();

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  Future<void> onTrayMenuItemClick(MenuItem menuItem) async {
    switch (menuItem.key) {
      case 'show':
        await _showWindow();
      case 'quit':
        await quitApp();
      default:
        for (final item in extra.where((i) => i.key == menuItem.key)) {
          item.action();
        }
        await rebuildMenu();
    }
  }
}

/// Pełne zamknięcie: zatrzymanie buildów, serwera i bazy (albo połączenia z serwerem), potem okna.
Future<void> quitApp() async {
  await _shutdown();
  await windowManager.setPreventClose(false);
  await windowManager.destroy();
  exit(0);
}

/// Zmiana trybu pracy: zapis wyboru, zamknięcie bieżącego trybu i ponowne
/// uruchomienie aplikacji (nowa kopia czeka, aż ta zwolni swoje zasoby).
Future<void> switchAppMode(AppMode mode) async {
  saveAppMode(mode);
  await _shutdown();
  await Process.start(Platform.resolvedExecutable, ['--switched'], mode: ProcessStartMode.detached);
  await windowManager.setPreventClose(false);
  await windowManager.destroy();
  exit(0);
}

/// Jedna kopia aplikacji w trybie odbioru (bez serwera hosta nie ma jego lokalnego
/// kanału): gniazdo na pętli zwrotnej, przez które druga kopia prosi o pokazanie okna.
class _ReceiverInstance {
  static const port = 47058;
  static const _ask = 'RemoteAppTester-show';
  static const _ok = 'RemoteAppTester-ok';

  static Future<bool> showExisting() async {
    try {
      final socket = await Socket.connect(InternetAddress.loopbackIPv4, port, timeout: const Duration(seconds: 1));
      socket.write('$_ask\n');
      await socket.flush();
      final reply = await utf8.decoder.bind(socket).join().timeout(const Duration(seconds: 2));
      socket.destroy();
      return reply.trim() == _ok;
    } on Object {
      return false;
    }
  }

  /// `null`, gdy port zajęty przez inny program — wtedy działamy bez tej ochrony.
  static Future<ServerSocket?> bind({required bool waitForPrevious}) async {
    for (var i = 0; i < (waitForPrevious ? 20 : 1); i++) {
      try {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
        server.listen((socket) {
          utf8.decoder.bind(socket).transform(const LineSplitter()).first.then((line) async {
            if (line.trim() == _ask) {
              socket.write('$_ok\n');
              await _showWindow();
            }
            await socket.flush();
            socket.destroy();
          }, onError: (_) => socket.destroy());
        }, onError: (_) {});
        return server;
      } on SocketException {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
    return null;
  }
}

/// Okno aplikacji (motyw, język, schowanie do zasobnika zamiast zamknięcia).
class _Shell extends StatefulWidget {
  const _Shell({required this.home});
  final Widget Function() home;

  @override
  State<_Shell> createState() => _ShellState();
}

class _ShellState extends State<_Shell> with WindowListener {
  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  /// Krzyżyk = schowaj do zasobnika (buildy, telefony i połączenie z serwerem działają dalej).
  @override
  void onWindowClose() => windowManager.hide();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([UiSettings.themeMode, UiSettings.language]),
      builder: (context, _) => MaterialApp(
        title: 'RemoteAppTester',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: UiSettings.themeMode.value,
        locale: UiSettings.locale,
        supportedLocales: [for (final code in supportedLanguageCodes) Locale(code)],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        // Zmiana języka przebudowuje cały interfejs (teksty z tr()).
        builder: (context, child) => KeyedSubtree(key: ValueKey(UiSettings.code), child: child!),
        home: widget.home(),
      ),
    );
  }
}

class _StartupError extends StatelessWidget {
  const _StartupError({required this.error, required this.home});
  final String error;
  final String home;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('RemoteAppTester nie mógł wystartować'), style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
              const SizedBox(height: 16),
              SelectableText(error),
              const SizedBox(height: 16),
              Text(tr('Katalog danych: {0}', [home])),
              const SizedBox(height: 24),
              FilledButton(onPressed: () => exit(1), child: Text(tr('Zamknij'))),
            ],
          ),
        ),
      ),
    );
  }
}
