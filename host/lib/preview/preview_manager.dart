import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../build/log_redactor.dart';
import '../build/operation_log.dart';
import '../generated/remote_tester.pb.dart';
import '../i18n.dart';
import '../net/tailscale_policy.dart';
import '../project/templates.dart';
import '../server/kill_switch.dart';
import '../store/project_store.dart';
import 'preview_env.dart';
import 'preview_proxy.dart';
import 'preview_recipe.dart';

/// Plik zgłoszeń z podglądu w folderze projektu — pisze RemoteAppTester, czyta agent AI.
const previewFeedbackFileName = '.remoteapptester-feedback.md';

/// Folder zrzutów ekranu dołączonych do zgłoszeń (obok [previewFeedbackFileName]).
const previewFeedbackDirName = '.remoteapptester-feedback';

/// Największy przyjmowany zrzut ekranu i liczba przechowywanych zrzutów.
const maxPreviewScreenshotBytes = 6 * 1024 * 1024;
const _keptScreenshots = 30;

/// Ustawienia podglądu z `host-config.yaml`.
class PreviewSettings {
  const PreviewSettings({
    this.firstPort = 47100,
    this.portCount = 10,
    this.tailscaleServe = true,
    this.idleTimeout = const Duration(minutes: 30),
    this.startTimeout = const Duration(minutes: 5),
    this.maxAutoRestarts = 2,
  });

  /// Porty w sieci Tailscale: [firstPort] … [firstPort] + [portCount] - 1 (jeden na podgląd).
  final int firstPort;
  final int portCount;

  /// Najpierw `tailscale serve` (zwykły certyfikat HTTPS *.ts.net); bez niego — proxy
  /// hosta na adresie Tailscale z certyfikatem z parowania (telefon sprawdza odcisk).
  final bool tailscaleServe;
  final Duration idleTimeout;
  final Duration startTimeout;

  /// Ile razy z rzędu RemoteAppTester sam uruchamia serwer ponownie, gdy aplikacja
  /// zakończy działanie bez błędów kompilacji (np. `dotnet watch` po restarcie).
  final int maxAutoRestarts;

  /// Zakres portów do reguły ACL Tailscale, np. `47100-47109`.
  String get portRange => portCount == 1 ? '$firstPort' : '$firstPort-${firstPort + portCount - 1}';
}

/// Komenda podglądu projektu: wpisana na komputerze albo z receptury hosta.
PreviewRecipe? previewRecipeFor(ProjectRecord project) {
  final custom = project.previewCommand?.trim();
  final detected = detectPreviewRecipe(project.directory);
  if (custom != null && custom.isNotEmpty) {
    return PreviewRecipe(kind: detected?.kind ?? tr('Własna komenda'), command: custom);
  }
  return detected;
}

/// Aplikacja web bez instalki APK (np. ASP.NET, Node, PHP): RemoteAppTester pokazuje
/// ją na telefonie w podglądzie, zamiast budować i instalować. Projekt z własnymi
/// komendami budowania APK (np. opakowanie TWA) zostaje projektem do instalacji.
bool isWebApp(ProjectRecord project, {PreviewRecipe? recipe}) =>
    project.kind == ProjectKind.OTHER &&
    isPlaceholderBuild(project.profiles) &&
    (recipe ?? (project.directory.existsSync() ? previewRecipeFor(project) : null)) != null;

/// Uruchomione w tym hoście podglądy aplikacji web (najwyżej jeden na projekt).
class PreviewManager {
  PreviewManager({
    required this.store,
    required this.killSwitch,
    required this.operationLog,
    required this.tailscaleAddress,
    this.settings = const PreviewSettings(),
    this.tls,
    this.env,
    this.portsFile,
    Directory? scriptDir,
  }) : scriptDir = scriptDir ?? Directory.systemTemp {
    _idle = Timer.periodic(const Duration(minutes: 1), (_) => _stopIdle());
    killSwitch.addListener(_onKillSwitch);
    _loadPorts();
  }

  final ProjectStore store;
  final KillSwitch killSwitch;
  final OperationLog operationLog;

  /// Adres hosta w sieci Tailscale (`null` = jeszcze brak połączenia).
  final InternetAddress? Function() tailscaleAddress;
  final PreviewSettings settings;

  /// Certyfikat hosta (ten sam co serwer dla telefonów) — dla proxy bez `tailscale serve`.
  final SecurityContext? tls;

  /// Zmienne środowiska podglądów spoza repozytorium (`rt env`).
  final PreviewEnvStore? env;

  /// Zapamiętane porty projektów (stały adres podglądu = stały origin dla passkey i ciasteczek).
  final File? portsFile;
  final Directory scriptDir;
  final _sessions = <String, _Session>{};
  final _ports = <String, int>{};
  late final Timer _idle;

  bool isRunning(String projectId) {
    final s = _sessions[projectId];
    return s != null && !s.finished;
  }

  /// Telefony (device_id), które mają teraz otwarty podgląd projektu.
  List<String> viewers(String projectId) {
    final s = _sessions[projectId];
    if (s == null || s.finished) return const [];
    return s.viewers.keys.toList()..sort();
  }

  /// Publiczny adres podglądu bez tokenu (np. `https://host.tailnet.ts.net:47100`).
  String? publicUrl(String projectId) {
    final s = _sessions[projectId];
    return s == null || s.finished ? null : s.publicUrl;
  }

  /// Uruchamia podgląd (albo dołącza do trwającego) i zwraca jego zdarzenia: najpierw
  /// stan i ostatnie linie logu, potem bieżące — aż do zakończenia podglądu albo
  /// anulowania strumienia (to drugie podglądu nie zatrzymuje).
  Stream<PreviewEvent> watch(ProjectRecord project, {required String requester}) {
    final s = _ensureSession(project, requester: requester);
    late final StreamController<PreviewEvent> controller;
    StreamSubscription<PreviewEvent>? sub;
    controller = StreamController<PreviewEvent>(
      onListen: () {
        s.viewers.update(requester, (v) => v + 1, ifAbsent: () => 1);
        s.touch();
        sub = s.events.stream.listen((e) {
          controller.add(e);
          if (_terminal(e.state)) controller.close();
        });
        for (final line in s.log) {
          controller.add(PreviewEvent(logLine: line));
        }
        controller.add(s.snapshot());
        if (s.finished) controller.close();
      },
      onCancel: () async {
        final left = (s.viewers[requester] ?? 1) - 1;
        left <= 0 ? s.viewers.remove(requester) : s.viewers[requester] = left;
        s.touch();
        await sub?.cancel();
      },
    );
    return controller.stream;
  }

  /// Trwający podgląd projektu albo nowy (rzuca [StateError] z czytelnym powodem).
  _Session _ensureSession(ProjectRecord project, {required String requester}) {
    final existing = _sessions[project.id];
    if (existing != null && !existing.finished) return existing;
    if (killSwitch.isPaused) throw StateError(tr('Komputer aktualnie nie przyjmuje nowych zleceń (wstrzymany).'));
    final recipe = previewRecipeFor(project);
    if (recipe == null) throw StateError(tr('Nie rozpoznano aplikacji web w tym projekcie — wpisz komendę podglądu na komputerze.'));
    final port = _freePublicPort(project.id);
    if (port == null) throw StateError(tr('Działa już maksymalna liczba podglądów — zatrzymaj któryś.'));
    final session = _Session(project, recipe, port)..onAppExited = _onAppExited;
    _sessions[project.id] = session;
    operationLog.record(deviceId: requester, event: 'preview_started', details: {'project_id': project.id, 'kind': recipe.kind});
    unawaited(_run(session));
    return session;
  }

  /// Kompilacja podglądu projektu nie powiodła się (serwer czeka na zmianę pliku).
  bool buildFailed(String projectId) {
    final s = _sessions[projectId];
    return s != null && !s.finished && s.buildFailed;
  }

  /// Agent AI skończył zmiany w aplikacji web (`rt sg --build`): uruchamia podgląd
  /// (albo restartuje działający) i czeka, aż strona odpowie albo kompilacja się nie
  /// powiedzie. Wynik trafia do `.remoteapptester-status.json` — agent widzi błędy
  /// kompilacji bez dostępu do RemoteAppTestera.
  ///
  /// Gdy aplikacja kończy działanie bez błędów kompilacji (np. `dotnet watch` po restarcie
  /// czeka na zmianę pliku), RemoteAppTester sam uruchamia ją ponownie
  /// ([PreviewSettings.maxAutoRestarts] razy) — „failed” tylko przy prawdziwym błędzie.
  Future<PreviewOutcome> refreshForAgent(ProjectRecord project, {Duration? timeout}) async {
    final _Session s;
    try {
      final existing = _sessions[project.id];
      final wasActive = existing != null && !existing.finished;
      s = _ensureSession(project, requester: 'agent');
      s.autoRestarts = 0;
      s.appExited = false;
      if (wasActive) unawaited(reload(project.id, force: true));
    } on StateError catch (e) {
      return PreviewOutcome(ok: false, message: e.message);
    }
    s.touch();
    final deadline = DateTime.now().add(timeout ?? settings.startTimeout + const Duration(minutes: 1));
    // Restart zaczyna się asynchronicznie — chwila, zanim stan „działa” coś znaczy.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    while (true) {
      if (s.finished) {
        return PreviewOutcome(
          ok: false,
          message: s.lastMessage.isEmpty ? tr('Podgląd zakończył działanie.') : s.lastMessage,
          logTail: s.tail(),
        );
      }
      if (!s.restarting && s.buildFailed) {
        return PreviewOutcome(
          ok: false,
          message: s.errors.isEmpty
              ? tr('Kompilacja nie powiodła się — szczegóły w log_tail. Popraw kod i wyślij sygnał ponownie.')
              : tr('Kompilacja nie powiodła się ({0} błędów) — popraw kod i wyślij sygnał ponownie.', [s.errors.length]),
          logTail: s.errors.isEmpty ? s.tail() : List.of(s.errors),
        );
      }
      if (!s.restarting && s.appExited) {
        return PreviewOutcome(ok: false, message: s.lastMessage, logTail: s.tail());
      }
      if (s.state == PreviewState.PREVIEW_RUNNING && !s.restarting) {
        return PreviewOutcome(
          ok: true,
          message: tr('Strona działa ({0}) — podgląd na telefonie jest aktualny.', [s.recipe.kind]),
          devices: s.viewers.keys.toList()..sort(),
          publicUrl: s.publicUrl,
          https: !s.pinnedTls,
        );
      }
      if (DateTime.now().isAfter(deadline)) {
        return PreviewOutcome(ok: false, message: tr('Strona nie odpowiedziała w wyznaczonym czasie.'), logTail: s.tail());
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }

  /// Zatrzymuje podgląd projektu. `false`, gdy żaden nie działał.
  Future<bool> stop(String projectId, {String reason = ''}) async {
    final s = _sessions[projectId];
    if (s == null || s.finished) return false;
    await _shutdown(s, PreviewState.PREVIEW_STOPPED, reason.isEmpty ? tr('Podgląd zatrzymany.') : reason);
    return true;
  }

  /// Zmiany w projekcie (sygnał agenta, `rt sg`/`rt push`): restart serwera aplikacji —
  /// hot reload (np. Blazor Server) działa tylko częściowo, więc nie polegamy na nim — a gdy
  /// nowy serwer odpowiada, telefon odświeża stronę. Strona statyczna: samo odświeżenie.
  ///
  /// Podgląd, którego kompilacja się nie powiodła (albo [force]), też jest restartowany:
  /// pętla startu w [_run] czeka na nowy port i sama wystawi stronę.
  Future<void> reload(String projectId, {bool force = false, String? reason}) async {
    final s = _sessions[projectId];
    if (s == null || s.finished || s.restarting) return;
    final running = s.state == PreviewState.PREVIEW_RUNNING;
    if (!running && !s.buildFailed && !s.appExited && !force) return;
    if (!running && s.recipe.isStatic) return;
    if (!s.recipe.isStatic) {
      s.restarting = true;
      try {
        s.emit(PreviewEvent(message: reason ?? tr('Zmiany w projekcie — restart serwera…')));
        s.generation++; // stary proces kończy się celowo — to nie jest awaria
        final old = s.process;
        if (old != null) {
          await _killTree(old);
          await old.exitCode.timeout(const Duration(seconds: 10), onTimeout: () => -1);
        }
        if (s.finished) return;
        await _startServer(s);
        if (running) await _waitForServer(s);
      } on Object catch (e) {
        if (!s.finished) await _shutdown(s, PreviewState.PREVIEW_FAILED, e is StateError ? e.message : describePreviewError(e));
        return;
      } finally {
        s.restarting = false;
      }
    }
    if (!s.finished && s.state == PreviewState.PREVIEW_RUNNING) {
      s.emit(PreviewEvent(state: s.state, reload: true, message: tr('Zmiany w projekcie — odświeżam.')));
    }
  }

  /// Zmienne z pliku env projektu się zmieniły (`rt env`): restart serwera z nowymi wartościami.
  Future<void> restartWithEnv(ProjectRecord project) =>
      reload(project.id, force: true, reason: tr('Zmienne środowiska zmienione — restart serwera…'));

  /// Aplikacja zakończyła działanie bez błędów kompilacji (proces serwera albo `dotnet watch`
  /// „Waiting for a file to change”): restart, a po [PreviewSettings.maxAutoRestarts]
  /// nieudanych próbach — błąd z końcówką logu (np. wyjątek przy starcie).
  void _onAppExited(_Session s, {int? exitCode}) {
    if (s.finished || s.restarting) return;
    final now = DateTime.now();
    if (s.lastAutoRestart != null && now.difference(s.lastAutoRestart!) > const Duration(minutes: 3)) s.autoRestarts = 0;
    if (s.autoRestarts < settings.maxAutoRestarts) {
      s.autoRestarts++;
      s.lastAutoRestart = now;
      s.line(tr('RemoteAppTester: aplikacja zakończyła działanie bez błędów kompilacji — uruchamiam ją ponownie ({0}/{1}).',
          [s.autoRestarts, settings.maxAutoRestarts]));
      unawaited(reload(s.projectId, force: true, reason: tr('Aplikacja zakończyła działanie — uruchamiam ponownie…')));
      return;
    }
    final crashed = s.tail(80).any((l) => RegExp(r'Unhandled exception|Exception:|\bat\s+\S+\(', caseSensitive: false).hasMatch(l));
    final message = crashed
        ? tr('Aplikacja przerywa start (wyjątek) — szczegóły w log_tail. Popraw kod i wyślij sygnał ponownie.')
        : tr('Aplikacja kończy działanie zaraz po starcie, bez błędów kompilacji — szczegóły w log_tail.');
    if (exitCode != null) {
      // Sam proces serwera się zakończył — nie ma kto czekać na poprawkę.
      unawaited(_shutdown(s, PreviewState.PREVIEW_FAILED, '$message ${tr('(kod {0})', [exitCode])}'));
      return;
    }
    // `dotnet watch` żyje i czeka na zmianę pliku — po poprawce sam spróbuje ponownie.
    s.appExited = true;
    s.emit(s.snapshot(message: message));
  }

  /// Uruchamia serwer aplikacji na nowym porcie; jego nieoczekiwane zakończenie = restart
  /// albo FAILED ([_onAppExited]).
  Future<int> _startServer(_Session s) async {
    final port = await freeLocalPort();
    s.appPort = port;
    s.proxy?.targetPort = port;
    // Za każdym startem świeży plik env (mógł się zmienić: `rt env`, edycja ręczna).
    s.loadEnv(env?.read(s.projectId) ?? const {});
    if (s.buildFailed || s.appExited) {
      s.clearBuildFailure();
      s.appExited = false;
      s.emit(s.snapshot(message: tr('Zmiana w kodzie — kompiluję ponownie…')));
    }
    final generation = s.generation;
    final command = s.recipe.command.replaceAll(previewPortPlaceholder, '$port');
    s.line('> $command');
    unawaited(_spawn(s, command, keep: true, port: port, generation: generation).then((code) {
      if (!s.finished && generation == s.generation && !s.restarting) _onAppExited(s, exitCode: code);
    }));
    return port;
  }

  /// Czeka, aż serwer odpowie na bieżącym porcie sesji (restart zmienia port). Gdy
  /// kompilacja się nie powiodła, serwer (np. `dotnet watch`) czeka na poprawkę w
  /// kodzie — wtedy limit czasu liczy się od nowa (zatrzyma go dopiero bezczynność).
  Future<void> _waitForServer(_Session s) async {
    var deadline = DateTime.now().add(settings.startTimeout);
    while (!await previewServerResponds(s.appPort ?? 0)) {
      if (s.finished) return;
      if (s.buildFailed || s.appExited) deadline = DateTime.now().add(settings.startTimeout);
      if (DateTime.now().isAfter(deadline)) {
        throw StateError(tr('Serwer nie odpowiedział w ciągu {0} min.', [settings.startTimeout.inMinutes]));
      }
      await Future<void>.delayed(const Duration(milliseconds: 700));
    }
  }

  /// Dopisuje zgłoszenie z telefonu do [previewFeedbackFileName] (najnowsze na górze);
  /// zrzut ekranu (PNG/JPEG) trafia do [previewFeedbackDirName] z odnośnikiem we wpisie.
  File reportIssue(ProjectRecord project, PreviewIssue issue, {required String deviceName, DateTime? now}) {
    final file = File(p.join(project.directory.path, previewFeedbackFileName));
    if (FileSystemEntity.typeSync(file.path, followLinks: false) == FileSystemEntityType.link) {
      throw StateError(tr('Plik zgłoszeń w projekcie jest dowiązaniem — pomijam.'));
    }
    String clean(String s, int max) {
      final t = s.replaceAll(RegExp(r'[\x00-\x08\x0B-\x1F\x7F]'), '').trim();
      return t.length > max ? '${t.substring(0, max)}…' : t;
    }

    final session = _sessions[project.id];
    String redact(String line) => session == null ? redactSecrets(line) : session.redact(line);
    final time = now ?? DateTime.now();
    final screenshot = issue.hasScreenshot() ? _saveScreenshot(project.directory, Uint8List.fromList(issue.screenshot), time) : null;
    final url = clean(issue.pageUrl.replaceAll(RegExp('[?&]$previewTokenParam=[0-9a-f]*'), ''), 500);
    final console = [for (final line in issue.console.take(100)) clean(redact(line), 500)];
    final stamp = time.toIso8601String().substring(0, 19).replaceFirst('T', ' ');
    final entry = StringBuffer()
      ..writeln('## $stamp — ${clean(deviceName, 80)}')
      ..writeln()
      ..writeln(clean(issue.note, 4000).isEmpty ? '_(bez opisu)_' : clean(issue.note, 4000))
      ..writeln()
      ..writeln('- Strona: `${url.isEmpty ? '/' : url}`')
      ..writeln('- Ekran: ${issue.viewportWidth}×${issue.viewportHeight}, ${clean(issue.userAgent, 300)}');
    if (screenshot != null) {
      entry
        ..writeln('- Zrzut ekranu: [$screenshot]($screenshot)')
        ..writeln()
        ..writeln('![Zrzut ekranu]($screenshot)');
    }
    if (console.isNotEmpty) {
      entry
        ..writeln()
        ..writeln('Konsola strony (ostatnie komunikaty):')
        ..writeln()
        ..writeln('```')
        ..writeln(console.join('\n').replaceAll('```', "'''"))
        ..writeln('```');
    }
    // Log serwera: w aplikacjach serwerowych (np. Blazor Server) tam są prawdziwe błędy.
    final serverLog = session == null ? const <String>[] : session.log.skip(session.log.length > 80 ? session.log.length - 80 : 0).toList();
    if (serverLog.isNotEmpty) {
      entry
        ..writeln()
        ..writeln('Log serwera (ostatnie ${serverLog.length} linii):')
        ..writeln()
        ..writeln('```')
        ..writeln([for (final l in serverLog) clean(l, 500)].join('\n').replaceAll('```', "'''"))
        ..writeln('```');
    }
    entry.writeln();

    const header = '# Zgłoszenia z podglądu na telefonie (RemoteAppTester)\n\n'
        'Najnowsze na górze. Po poprawce możesz usunąć obsłużone wpisy. Zrzuty ekranu są w folderze '
        '`$previewFeedbackDirName/`. RemoteAppTester wyklucza te pliki z gita (`.git/info/exclude`).\n\n';
    const oldHeader = '# Zgłoszenia z podglądu na telefonie (RemoteAppTester)\n\n'
        'Najnowsze na górze. Po poprawce możesz usunąć obsłużone wpisy. Dodaj ten plik do `.gitignore`.\n\n';
    var previous = '';
    if (file.existsSync()) {
      previous = file.readAsStringSync();
      for (final h in const [header, oldHeader]) {
        if (previous.startsWith(h)) previous = previous.substring(h.length);
      }
    }
    var body = '$entry$previous';
    // Najwyżej ~200 KB — najstarsze wpisy odpadają.
    while (body.length > 200 * 1024) {
      final cut = body.lastIndexOf('\n## ');
      if (cut <= 0) break;
      body = body.substring(0, cut + 1);
    }
    file.writeAsStringSync('$header$body');
    return file;
  }

  /// Zapisuje zrzut ekranu (tylko PNG/JPEG, najwyżej [maxPreviewScreenshotBytes]) i zwraca
  /// ścieżkę względną; `null`, gdy dane nie są obrazem. Najstarsze zrzuty ponad
  /// [_keptScreenshots] są usuwane.
  String? _saveScreenshot(Directory projectDir, Uint8List bytes, DateTime time) {
    if (bytes.isEmpty || bytes.length > maxPreviewScreenshotBytes) return null;
    final png = bytes.length > 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47;
    final jpeg = bytes.length > 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF;
    if (!png && !jpeg) return null;
    final dir = Directory(p.join(projectDir.path, previewFeedbackDirName));
    final type = FileSystemEntity.typeSync(dir.path, followLinks: false);
    if (type == FileSystemEntityType.link || type == FileSystemEntityType.file) {
      throw StateError(tr('Folder zrzutów ekranu w projekcie jest dowiązaniem albo plikiem — pomijam.'));
    }
    dir.createSync();
    String two(int v) => v.toString().padLeft(2, '0');
    final base = '${time.year}-${two(time.month)}-${two(time.day)}_${two(time.hour)}-${two(time.minute)}-${two(time.second)}';
    var name = '$base.${png ? 'png' : 'jpg'}';
    for (var i = 2; File(p.join(dir.path, name)).existsSync(); i++) {
      name = '$base-$i.${png ? 'png' : 'jpg'}';
    }
    File(p.join(dir.path, name)).writeAsBytesSync(bytes, flush: true);
    final shots = dir.listSync(followLinks: false).whereType<File>().where((f) => RegExp(r'\.(png|jpg)$').hasMatch(f.path)).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final old in shots.take(shots.length > _keptScreenshots ? shots.length - _keptScreenshots : 0)) {
      try {
        old.deleteSync();
      } on FileSystemException {
        // zajęty — zostanie do następnego zgłoszenia
      }
    }
    return '$previewFeedbackDirName/$name';
  }

  Future<void> close() async {
    _idle.cancel();
    killSwitch.removeListener(_onKillSwitch);
    await Future.wait([
      for (final s in _sessions.values.where((s) => !s.finished))
        _shutdown(s, PreviewState.PREVIEW_STOPPED, tr('RemoteAppTester kończy pracę.')),
    ]);
  }

  // ------------------------------------------------------------------ przebieg

  Future<void> _run(_Session s) async {
    try {
      s.emit(PreviewEvent(state: PreviewState.PREVIEW_STARTING, message: tr('Uruchamiam podgląd ({0})…', [s.recipe.kind])));
      s.loadEnv(env?.read(s.projectId) ?? const {});
      Directory? staticRoot;
      if (s.recipe.isStatic) {
        staticRoot = Directory(p.normalize(p.join(s.dir.path, s.recipe.staticFolder)));
        if (!p.isWithin(s.dir.path, staticRoot.path) && !p.equals(s.dir.path, staticRoot.path)) {
          throw StateError(tr('Folder strony musi leżeć w folderze projektu.'));
        }
        if (!staticRoot.existsSync()) throw StateError(tr('Brak folderu strony: {0}', [s.recipe.staticFolder]));
      }
      // Najpierw adres publiczny — aplikacja dostaje go w RAT_PUBLIC_URL (origin passkey, linki).
      await _expose(s, staticRoot);
      if (s.finished) return;

      final prepare = s.recipe.prepare;
      final unless = s.recipe.prepareUnless;
      if (prepare != null && (unless == null || !FileSystemEntity.isDirectorySync(p.join(s.dir.path, unless)))) {
        s.line('> $prepare');
        final code = await _spawn(s, prepare, keep: false);
        if (s.finished) return;
        if (code != 0) throw StateError(tr('Przygotowanie zakończone kodem {0}.', [code]));
      }
      if (staticRoot != null) {
        s.line(tr('Strona statyczna z folderu „{0}”.', [s.recipe.staticFolder]));
      } else {
        await _startServer(s);
        await _waitForServer(s);
      }
      if (s.finished) return;
      s.state = PreviewState.PREVIEW_RUNNING;
      s.emit(s.snapshot(message: tr('Podgląd gotowy.')));
    } on Object catch (e) {
      if (!s.finished) await _shutdown(s, PreviewState.PREVIEW_FAILED, e is StateError ? e.message : describePreviewError(e));
    }
  }

  /// Proxy z tokenem + udostępnienie w Tailscale. Najpierw `tailscale serve` (HTTPS
  /// z certyfikatem *.ts.net pod nazwą MagicDNS — passkey, geolokalizacja, ciasteczka
  /// Secure), w razie niepowodzenia proxy na adresie Tailscale z certyfikatem hosta.
  Future<void> _expose(_Session s, Directory? staticRoot) async {
    if (settings.tailscaleServe) {
      final local = await PreviewProxy.start(
        address: InternetAddress.loopbackIPv4,
        port: 0,
        token: s.token,
        targetPort: s.appPort,
        staticRoot: staticRoot,
        onActivity: s.touch,
      );
      s.proxy = local;
      final served = await _tailscaleServe(s, local.port);
      if (served != null) {
        s.servedPort = s.publicPort;
        s.publicUrl = 'https://$served:${s.publicPort}';
        s.url = '${s.publicUrl}/?$previewTokenParam=${s.token}';
        s.pinnedTls = false;
        s.line(tr('Podgląd HTTPS: {0} (certyfikat Tailscale, nazwa MagicDNS).', [s.publicUrl!]));
        return;
      }
      await local.close();
      s.proxy = null;
    }
    final address = tailscaleAddress();
    if (address == null) throw StateError(tr('Brak połączenia z Tailscale.'));
    if (tls == null) throw StateError(tr('Brak certyfikatu hosta dla podglądu.'));
    s.proxy = await PreviewProxy.start(
      address: address,
      port: s.publicPort,
      token: s.token,
      targetPort: s.appPort,
      staticRoot: staticRoot,
      tls: tls,
      onActivity: s.touch,
    );
    s.publicUrl = 'https://${address.address}:${s.publicPort}';
    s.url = '${s.publicUrl}/?$previewTokenParam=${s.token}';
    s.pinnedTls = true;
  }

  /// `tailscale serve --bg --https=<port> http://127.0.0.1:<proxy>`; zwraca nazwę
  /// MagicDNS hosta albo `null`, gdy się nie da (HTTPS wyłączone w sieci, brak uprawnień).
  /// Wtedy w logu podglądu jest powód i co zrobić.
  Future<String?> _tailscaleServe(_Session s, int localPort) async {
    final cli = tailscaleCli();
    try {
      final dns = await _magicDnsName(cli);
      if (dns == null) {
        s.line(tr('HTTPS niedostępne: brak nazwy MagicDNS (włącz MagicDNS w panelu Tailscale) — używam certyfikatu hosta.'));
        return null;
      }
      final process = await Process.start(cli, ['serve', '--bg', '--yes', '--https=${s.publicPort}', 'http://127.0.0.1:$localPort']);
      final output = StringBuffer();
      final out = process.stdout.transform(previewLines).listen(output.writeln);
      final err = process.stderr.transform(previewLines).listen(output.writeln);
      unawaited(process.stdin.close());
      final code = await process.exitCode.timeout(const Duration(seconds: 20), onTimeout: () {
        process.kill();
        return -1;
      });
      await out.cancel();
      await err.cancel();
      if (code == 0) return dns;
      final hint = output.toString().trim();
      // Starsze wersje Tailscale nie znają --yes.
      if (hint.contains('--yes') || hint.contains('flag provided but not defined')) {
        final retry = await Process.run(cli, ['serve', '--bg', '--https=${s.publicPort}', 'http://127.0.0.1:$localPort'])
            .timeout(const Duration(seconds: 20));
        if (retry.exitCode == 0) return dns;
      }
      s.line(tr('HTTPS niedostępne — używam certyfikatu hosta (passkey i część funkcji przeglądarki nie zadziała). {0}', [tailscaleServeHint(hint)]));
      return null;
    } on Object {
      s.line(tr('HTTPS niedostępne: nie udało się uruchomić „tailscale serve” — używam certyfikatu hosta.'));
      return null;
    }
  }

  static Future<String?> _magicDnsName(String cli) async {
    final result = await Process.run(cli, ['status', '--json'], stdoutEncoding: utf8).timeout(const Duration(seconds: 10));
    if (result.exitCode != 0) return null;
    final self = (jsonDecode(result.stdout as String) as Map<String, Object?>)['Self'] as Map<String, Object?>?;
    final dns = (self?['DNSName'] as String? ?? '').replaceFirst(RegExp(r'\.$'), '');
    return dns.contains('.') ? dns : null;
  }

  /// Uruchamia komendę powłoki w folderze projektu. [keep] = serwer (proces zostaje
  /// w sesji, żeby dało się go zatrzymać razem z procesami potomnymi). Linie logu są
  /// oznaczone [generation] — linie starego serwera (po restarcie) nie zmieniają stanu.
  Future<int> _spawn(_Session s, String command, {required bool keep, int? port, int? generation}) async {
    final public = Uri.tryParse(s.publicUrl ?? '');
    final env = <String, String>{
      // Plik env projektu (`rt env`) — najpierw, żeby nie nadpisał zmiennych poniżej.
      ...s.env,
      'BROWSER': 'none',
      'DOTNET_WATCH_SUPPRESS_LAUNCH_BROWSER': '1',
      'DOTNET_CLI_TELEMETRY_OPTOUT': '1',
      'CI': 'false',
      if (port != null) ...{'PORT': '$port', 'HOST': '127.0.0.1', 'HOSTNAME': '127.0.0.1'},
      if (!Platform.environment.containsKey('ASPNETCORE_ENVIRONMENT') && !s.env.containsKey('ASPNETCORE_ENVIRONMENT'))
        'ASPNETCORE_ENVIRONMENT': 'Development',
      // ASP.NET: schemat https z nagłówka X-Forwarded-Proto proxy (127.0.0.1) — poprawne
      // przekierowania i ciasteczka Secure.
      if (!s.env.containsKey('ASPNETCORE_FORWARDEDHEADERS_ENABLED')) 'ASPNETCORE_FORWARDEDHEADERS_ENABLED': 'true',
      if (public != null && public.hasAuthority) ...{
        'RAT_PUBLIC_URL': s.publicUrl!,
        'RAT_PUBLIC_ORIGIN': s.publicUrl!,
        'RAT_PUBLIC_HOST': public.host,
        'RAT_PUBLIC_PORT': '${public.port}',
        'RAT_PUBLIC_HTTPS_TRUSTED': s.pinnedTls ? 'false' : 'true',
      },
    };
    final gen = generation ?? s.generation;
    final Process process;
    File? script;
    if (Platform.isWindows) {
      scriptDir.createSync(recursive: true);
      script = File(p.join(scriptDir.path, 'preview-${DateTime.now().microsecondsSinceEpoch}.cmd'));
      script.writeAsStringSync('@echo off\r\nchcp 65001 >nul\r\ncall $command\r\nexit /b %ERRORLEVEL%\r\n');
      process = await Process.start('cmd.exe', ['/d', '/c', script.path], workingDirectory: s.dir.path, environment: env);
    } else {
      // Własna grupa procesów — zatrzymanie zabija też procesy potomne (dotnet, node).
      try {
        process = await Process.start('setsid', ['bash', '-c', command], workingDirectory: s.dir.path, environment: env);
      } on ProcessException {
        final plain = await Process.start('bash', ['-c', command], workingDirectory: s.dir.path, environment: env);
        return _follow(s, plain, keep, null, gen);
      }
    }
    return _follow(s, process, keep, script, gen);
  }

  Future<int> _follow(_Session s, Process process, bool keep, File? script, int generation) async {
    if (keep) s.process = process;
    void line(String text) => s.line(text, generation: generation);
    final out = process.stdout.transform(previewLines).listen(line);
    final err = process.stderr.transform(previewLines).listen(line);
    if (!keep) unawaited(process.stdin.close());
    s.running.add(process);
    final code = await process.exitCode;
    s.running.remove(process);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await out.cancel();
    await err.cancel();
    try {
      script?.deleteSync();
    } on FileSystemException {
      // plik tymczasowy
    }
    return code;
  }

  Future<void> _shutdown(_Session s, PreviewState state, String message) async {
    if (s.finished) return;
    // Najpierw komunikat, potem „zakończony” — agent czekający na wynik nie może
    // zobaczyć zakończenia z poprzednim komunikatem (np. „kompiluję ponownie…”).
    s.lastMessage = message;
    s.finished = true;
    s.state = state;
    s.url = null;
    for (final process in s.running.toList()) {
      await _killTree(process);
    }
    final served = s.servedPort;
    if (served != null) {
      try {
        await Process.run(tailscaleCli(), ['serve', '--https=$served', 'off']).timeout(const Duration(seconds: 10));
      } on Object {
        // tailscale niedostępny — wpis i tak wskazuje już nieaktywny port.
      }
    }
    await s.proxy?.close();
    s.proxy = null;
    operationLog.record(deviceId: 'host', event: 'preview_stopped', details: {'project_id': s.projectId, 'state': state.name});
    s.emit(PreviewEvent(state: state, message: message));
    await s.events.close();
  }

  static Future<void> _killTree(Process process) async {
    try {
      if (Platform.isWindows) {
        await Process.run('taskkill', ['/PID', '${process.pid}', '/T', '/F']);
      } else {
        final group = await Process.run('kill', ['-TERM', '--', '-${process.pid}']);
        if (group.exitCode != 0) process.kill(ProcessSignal.sigterm);
        final exited = await process.exitCode.timeout(const Duration(seconds: 5), onTimeout: () => -1);
        if (exited == -1) {
          await Process.run('kill', ['-KILL', '--', '-${process.pid}']);
          process.kill(ProcessSignal.sigkill);
        }
      }
    } on Object {
      process.kill();
    }
  }

  /// Port podglądu projektu: ten sam co poprzednio (stały adres = ten sam origin dla
  /// passkey, ciasteczek i zakładek), a dla nowego projektu — pierwszy niezajęty przez inne.
  int? _freePublicPort(String projectId) {
    final used = {for (final s in _sessions.values) if (!s.finished) s.publicPort};
    bool inRange(int port) => port >= settings.firstPort && port < settings.firstPort + settings.portCount;
    final remembered = _ports[projectId];
    if (remembered != null && inRange(remembered) && !used.contains(remembered)) return remembered;
    final reserved = {for (final e in _ports.entries) if (e.key != projectId) e.value};
    int? pick(bool Function(int) ok) {
      for (var i = 0; i < settings.portCount; i++) {
        final port = settings.firstPort + i;
        if (!used.contains(port) && ok(port)) return port;
      }
      return null;
    }

    final port = pick((port) => !reserved.contains(port)) ?? pick((_) => true);
    if (port != null) {
      _ports[projectId] = port;
      _savePorts();
    }
    return port;
  }

  void _loadPorts() {
    final file = portsFile;
    if (file == null || !file.existsSync()) return;
    try {
      final doc = jsonDecode(file.readAsStringSync());
      if (doc is Map) {
        for (final e in doc.entries) {
          if (e.key is String && e.value is int) _ports[e.key as String] = e.value as int;
        }
      }
    } on Object {
      // uszkodzony plik — porty zostaną przydzielone od nowa
    }
  }

  void _savePorts() {
    final file = portsFile;
    if (file == null) return;
    try {
      file.parent.createSync(recursive: true);
      // Tylko istniejące projekty.
      final known = {for (final project in store.projects()) project.id};
      _ports.removeWhere((id, _) => !known.contains(id));
      file.writeAsStringSync(jsonEncode(_ports));
    } on Object {
      // brak zapisu = port wybrany tylko na czas działania
    }
  }

  void _stopIdle() {
    final now = DateTime.now();
    for (final s in _sessions.values.toList()) {
      if (!s.finished && s.viewers.isEmpty && now.difference(s.lastActivity) > settings.idleTimeout) {
        unawaited(_shutdown(s, PreviewState.PREVIEW_STOPPED, tr('Podgląd zatrzymany po {0} min bezczynności.', [settings.idleTimeout.inMinutes])));
      }
    }
  }

  void _onKillSwitch() {
    if (!killSwitch.isPaused) return;
    for (final s in _sessions.values.where((s) => !s.finished).toList()) {
      unawaited(_shutdown(s, PreviewState.PREVIEW_STOPPED, tr('RemoteAppTester wstrzymany — podgląd zatrzymany.')));
    }
  }

  static bool _terminal(PreviewState state) => state == PreviewState.PREVIEW_STOPPED || state == PreviewState.PREVIEW_FAILED;
}

/// Wskazówka po nieudanym `tailscale serve` (co włączyć i gdzie).
String tailscaleServeHint(String output) {
  final link = RegExp(r'https://login\.tailscale\.com/\S+').firstMatch(output)?.group(0);
  final lower = output.toLowerCase();
  if (link != null || lower.contains('not enabled') || lower.contains('https certificates')) {
    return tr('Włącz HTTPS w panelu Tailscale (DNS → HTTPS Certificates){0}.', [link == null ? '' : ': $link']);
  }
  if (lower.contains('access denied') || lower.contains('permission') || lower.contains('operator')) {
    return Platform.isWindows
        ? tr('Brak uprawnień do „tailscale serve” — uruchom RemoteAppTester z konta, które zalogowało Tailscale.')
        : tr('Brak uprawnień do „tailscale serve” — raz wykonaj: sudo tailscale set --operator=remoteapptester');
  }
  return output.length > 300 ? '${output.substring(0, 300)}…' : output;
}

class _Session {
  _Session(ProjectRecord project, this.recipe, this.publicPort)
      : projectId = project.id,
        dir = project.directory;

  final String projectId;
  final Directory dir;
  final PreviewRecipe recipe;
  final int publicPort;
  final String token = randomPreviewToken();
  final events = StreamController<PreviewEvent>.broadcast();
  final log = <String>[];
  final running = <Process>{};
  PreviewState state = PreviewState.PREVIEW_STARTING;
  String? url;

  /// Adres bez tokenu (origin strony na telefonie).
  String? publicUrl;
  bool pinnedTls = false;
  bool finished = false;
  bool restarting = false;

  /// Kompilacja nie powiodła się, serwer czeka na zmianę pliku (np. `dotnet watch`).
  bool buildFailed = false;

  /// Aplikacja kończy działanie bez błędów kompilacji, a automatyczne restarty się wyczerpały.
  bool appExited = false;
  int autoRestarts = 0;
  DateTime? lastAutoRestart;
  void Function(_Session s, {int? exitCode})? onAppExited;

  /// Zmienne z pliku env projektu i ich wartości do ukrycia w logu.
  Map<String, String> env = const {};
  List<String> _secrets = const [];

  /// Telefony z otwartym podglądem: device_id → liczba strumieni.
  final viewers = <String, int>{};

  /// Linie błędów kompilacji z bieżącej próby (bez powtórzeń, najwyżej [_maxErrors]).
  final errors = <String>[];
  static const _maxErrors = 30;

  /// Ostatni komunikat dla człowieka (np. przyczyna zatrzymania).
  String lastMessage = '';

  /// Numer kolejnego uruchomienia serwera (restart po zmianach agenta).
  int generation = 0;
  int? appPort;
  int? servedPort;
  Process? process;
  PreviewProxy? proxy;
  DateTime lastActivity = DateTime.now();

  void touch() => lastActivity = DateTime.now();

  void loadEnv(Map<String, String> vars) {
    env = Map.unmodifiable(vars);
    // Krótkie wartości (np. „1”, „true”) zamazałyby log — ukrywamy od 4 znaków.
    _secrets = vars.values.where((v) => v.trim().length >= 4).toList()..sort((a, b) => b.length.compareTo(a.length));
  }

  /// Linia bez sekretów: wzorce ([redactSecrets]) i wartości z pliku env projektu.
  String redact(String raw) {
    var text = redactSecrets(raw);
    for (final secret in _secrets) {
      if (text.contains(secret)) text = text.replaceAll(secret, '***');
    }
    return text;
  }

  /// Linia logu serwera. [generation] = uruchomienie, z którego pochodzi: linie starszego
  /// (zatrzymywanego przy restarcie) serwera trafiają do logu, ale nie zmieniają stanu.
  void line(String raw, {int? generation}) {
    final text = redact(raw);
    log.add(text);
    if (log.length > 200) log.removeRange(0, log.length - 200);
    emit(PreviewEvent(logLine: text));
    if (restarting || (generation != null && generation != this.generation)) return;
    _detectBuild(text);
  }

  /// Rozpoznaje w logu serwera nieudaną kompilację, zakończenie aplikacji i kolejną próbę.
  void _detectBuild(String text) {
    switch (classifyPreviewBuildLine(text)) {
      case PreviewBuildLine.error:
        if (!errors.contains(text) && errors.length < _maxErrors) errors.add(text);
      case PreviewBuildLine.failed:
        _markBuildFailed();
      case PreviewBuildLine.waiting:
        // `dotnet watch` czeka na zmianę pliku: po błędach kompilacji — błąd; bez nich
        // aplikacja po prostu się zakończyła (np. restart) — RemoteAppTester ją wznowi.
        if (errors.isNotEmpty) {
          _markBuildFailed();
        } else if (!buildFailed) {
          onAppExited?.call(this);
        }
      case PreviewBuildLine.building:
        appExited = false;
        if (!buildFailed) {
          errors.clear();
          return;
        }
        clearBuildFailure();
        emit(snapshot(message: tr('Zmiana w kodzie — kompiluję ponownie…')));
      case PreviewBuildLine.other:
        break;
    }
  }

  void _markBuildFailed() {
    if (buildFailed) return;
    buildFailed = true;
    emit(snapshot(
      message: errors.isEmpty
          ? tr('Kompilacja nie powiodła się. Popraw kod — podgląd przebuduje się sam po zapisaniu pliku.')
          : tr('Kompilacja nie powiodła się ({0} błędów). Popraw kod — podgląd przebuduje się sam po zapisaniu pliku.', [errors.length]),
    ));
  }

  void clearBuildFailure() {
    buildFailed = false;
    errors.clear();
  }

  /// Ostatnie linie logu (dla agenta, gdy coś poszło nie tak).
  List<String> tail([int count = 40]) => log.skip(log.length > count ? log.length - count : 0).toList();

  void emit(PreviewEvent e) {
    if (e.state != PreviewState.PREVIEW_STATE_UNSPECIFIED) state = e.state;
    if (e.message.isNotEmpty) lastMessage = e.message;
    if (!events.isClosed) events.add(e);
  }

  PreviewEvent snapshot({String message = ''}) => PreviewEvent(
        state: state,
        url: state == PreviewState.PREVIEW_RUNNING ? url : null,
        pinnedTls: pinnedTls,
        message: message,
        buildFailed: buildFailed || appExited,
      );
}

/// Wynik odświeżenia podglądu na prośbę agenta AI.
class PreviewOutcome {
  const PreviewOutcome({
    required this.ok,
    required this.message,
    this.logTail = const [],
    this.devices = const [],
    this.publicUrl,
    this.https = false,
  });
  final bool ok;
  final String message;
  final List<String> logTail;

  /// Telefony (device_id) z otwartym podglądem — dostały „odśwież”.
  final List<String> devices;

  /// Adres strony bez tokenu (origin na telefonie).
  final String? publicUrl;

  /// `true` = zaufany certyfikat HTTPS Tailscale (*.ts.net), `false` = certyfikat hosta.
  final bool https;
}

/// Rodzaj linii logu serwera podglądu z punktu widzenia kompilacji.
enum PreviewBuildLine { error, failed, waiting, building, other }

final _errorLine = RegExp(r':\s*error\s+[A-Z]{1,6}\d{2,5}\s*:');
final _failedLine = RegExp(r'Build FAILED|Failed to compile|Compilation failed', caseSensitive: false);
final _waitingLine = RegExp(r'Waiting for a file to change', caseSensitive: false);
final _buildingLine = RegExp(r'dotnet watch\b.*\bBuilding\b|\bFile changed\b|\bRestarting\b', caseSensitive: false);

/// Klasyfikuje linię logu (`dotnet watch`, Vite, Next.js, Angular…) — bez stanu.
PreviewBuildLine classifyPreviewBuildLine(String line) {
  if (_waitingLine.hasMatch(line)) return PreviewBuildLine.waiting;
  if (_failedLine.hasMatch(line)) return PreviewBuildLine.failed;
  if (_errorLine.hasMatch(line)) return PreviewBuildLine.error;
  if (_buildingLine.hasMatch(line)) return PreviewBuildLine.building;
  return PreviewBuildLine.other;
}
