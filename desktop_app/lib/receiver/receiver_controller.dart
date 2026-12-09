import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fixnum/fixnum.dart' as fixnum;
import 'package:flutter/foundation.dart';
import 'package:grpc/grpc.dart';
import 'package:remotetester_host/generated/remote_tester.pbgrpc.dart';
import 'package:remotetester_host/sound/tones.dart';

import '../app_mode.dart';
import '../i18n.dart';
import '../sound_player.dart';
import 'adb.dart';
import 'preview_tunnel.dart';
import 'server_client.dart';
import 'server_pairing.dart';

enum ServerState { unpaired, connecting, connected, offline, unauthorized, certificateChanged }

/// Podgląd strony z serwera otwarty na tym komputerze.
class PreviewSession {
  PreviewSession(this.projectId, this.projectName);
  final String projectId;
  final String projectName;
  PreviewState state = PreviewState.PREVIEW_STARTING;
  String message = '';
  bool buildFailed = false;
  bool pinnedTls = false;

  /// Adres podglądu z tokenem (od serwera) i adres otwierany w przeglądarce
  /// (ten sam albo przez lokalny tunel).
  String? remoteUrl;
  String? browserUrl;

  /// Strona zmieniła się od otwarcia (sygnał „odśwież” z serwera).
  DateTime? changedAt;
  final List<String> log = [];
  StreamSubscription<PreviewEvent>? _sub;
  PreviewTunnel? _tunnel;
  Timer? _retry;
  bool _closed = false;
  DateTime? _lastOpened;

  bool get running => state == PreviewState.PREVIEW_RUNNING && browserUrl != null;

  /// Adres strony bez tokenu (do zgłoszenia problemu).
  String get pageUrl {
    final u = Uri.tryParse(remoteUrl ?? '');
    if (u == null) return '';
    final query = Map.of(u.queryParameters)..remove('rt_preview_token');
    return u.replace(queryParameters: query.isEmpty ? null : query).toString().replaceAll(RegExp(r'\?$'), '');
  }
}

/// Build uruchomiony albo obserwowany z tego komputera.
class BuildSession {
  BuildSession(this.projectId, this.buildId);
  final String projectId;
  String buildId;
  BuildPhase phase = BuildPhase.QUEUED;
  int progress = 0;
  int queuePosition = 0;
  final List<String> log = [];
  StreamSubscription<BuildEvent>? _sub;

  bool get finished => phase == BuildPhase.DONE || phase == BuildPhase.FAILED || phase == BuildPhase.CANCELLED;
}

enum ArtifactStage { downloading, downloaded, installing, installed, failed }

/// Instalka APK pobrana z serwera na ten komputer.
class ArtifactStatus {
  ArtifactStatus(this.projectId, this.projectName, this.buildId);
  final String projectId;
  final String projectName;
  final String buildId;
  ArtifactStage stage = ArtifactStage.downloading;
  int bytes = 0;
  int total = 0;
  File? file;
  String? message;

  bool get busy => stage == ArtifactStage.downloading || stage == ArtifactStage.installing;
}

/// Tryb odbioru: ten komputer łączy się z serwerem RemoteAppTester (np. na VPS) jak
/// telefon — widzi projekty, otwiera strony aplikacji web w przeglądarce, odbiera
/// nowe wersje aplikacji Android (instalka + `adb install`), zleca buildy.
class ReceiverController extends ChangeNotifier {
  ReceiverController() {
    pairing = ServerPairing.load();
    adb = Adb.find();
    unawaited(refreshAdbDevices());
    if (pairing != null) unawaited(connect());
  }

  ServerPairing? pairing;
  ServerClient? _client;
  ServerState state = ServerState.unpaired;
  String? stateDetail;
  String hostVersion = '';
  DateTime? lastContact;

  List<Project> projects = [];
  String? selectedId;
  Project? get selected => projects.where((p) => p.projectId == selectedId).firstOrNull;

  final Map<String, PreviewSession> previews = {};
  final Map<String, BuildSession> builds = {};
  final Map<String, ArtifactStatus> artifacts = {};

  bool deliveriesConnected = false;

  Adb? adb;
  List<AdbDevice> adbDevices = const [];

  Timer? _poll;
  int _generation = 0;
  bool _disposed = false;

  /// Stan projektów z poprzedniego odczytu — do wykrycia nowych zmian od agenta AI.
  final Map<String, (bool, int)> _agentSeen = {};
  bool _baseline = false;

  // ---------------------------------------------------------------- połączenie

  Future<void> connect() async {
    final p = pairing;
    if (p == null) return;
    final generation = ++_generation;
    await _closeClient();
    _client = ServerClient.open(p);
    _setState(ServerState.connecting);
    try {
      await _client!.rotateSecretIfDue();
    } on Object catch (e) {
      // Chwilowy brak sieci — spróbujemy przy kolejnym połączeniu; brak uprawnień zgłosi odczyt projektów.
      if (e is GrpcError && e.code == StatusCode.unauthenticated) {
        _handleError(e);
        return;
      }
    }
    if (generation != _generation) return;
    await _refresh();
    _poll = Timer.periodic(const Duration(seconds: 5), (_) => unawaited(_refresh()));
    unawaited(_deliveryLoop(generation));
  }

  /// Nowe parowanie z linku z `rt p` na serwerze. Od razu wymienia jednorazowy kod
  /// na własny sekret — dopiero udana wymiana zapisuje parowanie.
  Future<void> pair(ServerPairing candidate) async {
    final client = ServerClient.open(candidate);
    try {
      await client.rotateSecretIfDue();
    } on Object catch (e) {
      throw StateError(describeError(e, client));
    } finally {
      await client.close();
    }
    await _closeClient();
    pairing = candidate;
    projects = [];
    _agentSeen.clear();
    _baseline = false;
    await connect();
  }

  Future<void> unpair() async {
    _generation++;
    await _closeClient();
    ServerPairing.clear();
    pairing = null;
    projects = [];
    _agentSeen.clear();
    _baseline = false;
    _setState(ServerState.unpaired);
  }

  Future<void> _closeClient() async {
    _poll?.cancel();
    _poll = null;
    for (final id in previews.keys.toList()) {
      await closePreview(id);
    }
    for (final b in builds.values) {
      await b._sub?.cancel();
    }
    builds.clear();
    // Strumień dostaw kończymy od razu — inaczej zamknięcie kanału czekałoby na limit ciszy.
    final ended = _deliveryEnded;
    if (ended != null && !ended.isCompleted) ended.complete();
    final c = _client;
    _client = null;
    deliveriesConnected = false;
    if (c != null) await c.close();
  }

  Future<void> _refresh() async {
    final client = _client;
    if (client == null) return;
    try {
      final list = await client.listProjects();
      if (client != _client) return;
      projects = list.projects.toList()..sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
      if (selectedId == null || !projects.any((p) => p.projectId == selectedId)) selectedId = projects.firstOrNull?.projectId;
      lastContact = DateTime.now();
      if (hostVersion.isEmpty || state != ServerState.connected) {
        try {
          hostVersion = (await client.ping()).hostVersion;
        } on Object {
          // Wersja to tylko informacja.
        }
      }
      _setState(ServerState.connected);
      _detectAgentChanges();
    } on Object catch (e) {
      if (client == _client) _handleError(e);
    }
  }

  void _handleError(Object e) {
    final client = _client;
    final fatal = client?.pinningFailure != null || (e is GrpcError && e.code == StatusCode.unauthenticated);
    if (fatal) {
      // Ponawianie nic nie da (a serwer blokuje adres po kilku nieudanych próbach) —
      // czekamy na ponowne parowanie albo „Połącz ponownie”.
      _generation++;
      _poll?.cancel();
      _poll = null;
    }
    if (client?.pinningFailure != null) {
      _setState(ServerState.certificateChanged, describeError(e, client));
    } else if (fatal) {
      _setState(ServerState.unauthorized, describeError(e, client));
    } else {
      _setState(ServerState.offline, describeError(e, client));
    }
  }

  void _setState(ServerState value, [String? detail]) {
    state = value;
    stateDetail = detail;
    notifyListeners();
  }

  void select(String projectId) {
    selectedId = projectId;
    notifyListeners();
  }

  /// Nowe zmiany od agenta AI (sygnał `rt sg`): projekt web → otwórz stronę, jeśli
  /// ustawienie na to pozwala. Pierwszy odczyt po połączeniu to tylko punkt odniesienia.
  void _detectAgentChanges() {
    for (final p in projects) {
      final now = (p.changesPending, p.agentNoteUnixMs.toInt());
      final before = _agentSeen[p.projectId];
      _agentSeen[p.projectId] = now;
      if (!_baseline || before == null) continue;
      final newSignal = (now.$1 && !before.$1) || now.$2 > before.$2;
      if (!newSignal) continue;
      SoundPlayer.play(SoundEvent.newVersion);
      if (p.webApp && p.previewAvailable && ReceiverPrefs.openWebOnAgentChange.value && previews[p.projectId] == null) {
        unawaited(openPreview(p));
      }
    }
    _baseline = true;
  }

  // ---------------------------------------------------------------- podgląd stron

  /// Uruchamia podgląd na serwerze i otwiera stronę w domyślnej przeglądarce. Strumień
  /// zostaje otwarty: ten komputer widnieje jako oglądający (agent widzi go w `rt st`)
  /// i dostaje sygnał „odśwież”.
  Future<void> openPreview(Project project) async {
    final existing = previews[project.projectId];
    if (existing != null) {
      if (existing.running) await _launch(existing);
      return;
    }
    final session = PreviewSession(project.projectId, project.displayName);
    previews[project.projectId] = session;
    notifyListeners();
    _subscribePreview(session);
  }

  void _subscribePreview(PreviewSession s) {
    final client = _client;
    if (client == null || s._closed) return;
    s._sub = client.startPreview(PreviewRequest(projectId: s.projectId)).listen(
      (e) => unawaited(_onPreviewEvent(s, e)),
      onError: (Object e) {
        if (s._closed) return;
        s.message = describeError(e, client);
        _addLog(s.log, '[RemoteAppTester] ${s.message}');
        notifyListeners();
        // Zerwane połączenie: podgląd na serwerze działa dalej — wracamy do strumienia.
        s._retry = Timer(const Duration(seconds: 5), () => _subscribePreview(s));
      },
      cancelOnError: true,
    );
  }

  Future<void> _onPreviewEvent(PreviewSession s, PreviewEvent e) async {
    if (s._closed) return;
    if (e.logLine.isNotEmpty) _addLog(s.log, e.logLine);
    if (e.state != PreviewState.PREVIEW_STATE_UNSPECIFIED) s.state = e.state;
    if (e.message.isNotEmpty) s.message = e.message;
    s.buildFailed = e.buildFailed;
    if (e.state == PreviewState.PREVIEW_RUNNING && e.url.isNotEmpty && e.url != s.remoteUrl) {
      s.remoteUrl = e.url;
      s.pinnedTls = e.pinnedTls;
      try {
        s.browserUrl = await _browserUrlFor(s, e.url, e.pinnedTls);
        await _launch(s);
      } on Object catch (err) {
        s.message = err.toString();
      }
    }
    if (e.reload && s.running) {
      s.changedAt = DateTime.now();
      SoundPlayer.play(SoundEvent.newVersion);
      final last = s._lastOpened;
      if (ReceiverPrefs.reopenOnReload.value && (last == null || DateTime.now().difference(last) > const Duration(seconds: 15))) {
        await _launch(s);
      }
    }
    notifyListeners();
  }

  /// Strona z certyfikatem Tailscale otwiera się wprost; z certyfikatem serwera
  /// z parowania — przez lokalny tunel, który ten certyfikat sprawdza.
  Future<String> _browserUrlFor(PreviewSession s, String url, bool pinned) async {
    if (!pinned) {
      await s._tunnel?.close();
      s._tunnel = null;
      return url;
    }
    final u = Uri.parse(url);
    final tunnel = s._tunnel;
    if (tunnel == null || tunnel.remoteHost != u.host || tunnel.remotePort != u.port) {
      await tunnel?.close();
      s._tunnel = await PreviewTunnel.start(remoteHost: u.host, remotePort: u.port, fingerprint: pairing!.certFingerprint);
    }
    return s._tunnel!.localUrl(url);
  }

  Future<void> _launch(PreviewSession s) async {
    final url = s.browserUrl;
    if (url == null) return;
    s._lastOpened = DateTime.now();
    s.changedAt = null;
    await openInBrowser(url);
    notifyListeners();
  }

  /// Otwiera stronę jeszcze raz (nowa karta) — np. po zmianach, gdy stara karta wygasła.
  Future<void> reopenPreview(String projectId) async {
    final s = previews[projectId];
    if (s != null) await _launch(s);
  }

  /// Ten komputer przestaje oglądać stronę (serwer wyłączy ją sam po bezczynności).
  Future<void> closePreview(String projectId) async {
    final s = previews.remove(projectId);
    if (s == null) return;
    s._closed = true;
    s._retry?.cancel();
    await s._sub?.cancel();
    await s._tunnel?.close();
    notifyListeners();
  }

  /// Wyłącza serwer strony na serwerze RemoteAppTester.
  Future<void> stopPreview(String projectId) async {
    await closePreview(projectId);
    try {
      await _client?.stopPreview(PreviewRequest(projectId: projectId));
    } on Object {
      // Serwer i tak wyłączy nieoglądaną stronę po bezczynności.
    }
    await _refresh();
  }

  /// Zgłoszenie problemu ze strony do agenta AI (plik w folderze projektu na serwerze).
  Future<void> reportIssue(String projectId, String note, {List<int>? screenshot}) async {
    final s = previews[projectId];
    await _client!.reportPreviewIssue(PreviewIssue(
      projectId: projectId,
      note: note,
      pageUrl: s?.pageUrl ?? '',
      userAgent: 'RemoteAppTester for Windows',
      screenshot: screenshot,
    ));
  }

  // ---------------------------------------------------------------- buildy

  Future<void> startBuild(Project project, {String? profile}) async {
    final client = _client;
    if (client == null) return;
    final old = builds.remove(project.projectId);
    await old?._sub?.cancel();
    final session = BuildSession(project.projectId, '');
    builds[project.projectId] = session;
    _follow(session, client.startBuild(BuildRequest(projectId: project.projectId, profile: profile ?? '')), project, download: true);
  }

  /// Log builda zleconego gdzie indziej (agent AI, telefon, terminal).
  Future<void> watchBuild(Project project) async {
    final client = _client;
    if (client == null || project.activeBuildId.isEmpty) return;
    final old = builds.remove(project.projectId);
    await old?._sub?.cancel();
    final session = BuildSession(project.projectId, project.activeBuildId);
    builds[project.projectId] = session;
    _follow(session, client.getBuildStatus(BuildId(buildId: project.activeBuildId)), project, download: false);
  }

  void _follow(BuildSession s, Stream<BuildEvent> events, Project project, {required bool download}) {
    s._sub = events.listen(
      (e) {
        if (e.buildId.isNotEmpty) s.buildId = e.buildId;
        if (e.phase != BuildPhase.BUILD_PHASE_UNSPECIFIED) s.phase = e.phase;
        s.progress = e.progressPercent;
        s.queuePosition = e.queuePosition;
        if (e.logLine.isNotEmpty) _addLog(s.log, e.logLine);
        if (e.phase == BuildPhase.DONE) {
          SoundPlayer.play(SoundEvent.buildDone);
          if (download && !project.webApp) {
            unawaited(fetchBuild(project.projectId, project.displayName, s.buildId, install: true));
          }
        }
        if (e.phase == BuildPhase.FAILED) SoundPlayer.play(SoundEvent.buildFailed);
        _scheduleNotify();
      },
      onError: (Object e) {
        _addLog(s.log, '[RemoteAppTester] ${describeError(e, _client)}');
        if (!s.finished) s.phase = BuildPhase.FAILED;
        notifyListeners();
      },
      onDone: () => unawaited(_refresh()),
      cancelOnError: true,
    );
    notifyListeners();
  }

  Future<void> cancelBuild(String projectId) async {
    final s = builds[projectId];
    if (s == null || s.buildId.isEmpty) return;
    try {
      await _client?.cancelBuild(BuildId(buildId: s.buildId));
    } on Object catch (e) {
      _addLog(s.log, '[RemoteAppTester] ${describeError(e, _client)}');
      notifyListeners();
    }
  }

  Timer? _notifyTimer;

  /// Log na żywo odświeżamy najwyżej ~10 razy na sekundę.
  void _scheduleNotify() {
    if (_notifyTimer?.isActive ?? false) return;
    _notifyTimer = Timer(const Duration(milliseconds: 100), notifyListeners);
  }

  static void _addLog(List<String> log, String line) {
    log.add(line);
    if (log.length > 2000) log.removeRange(0, log.length - 2000);
  }

  // ---------------------------------------------------------------- opcje projektu

  /// Czy serwer ma wysyłać nowe wersje tego projektu na ten komputer.
  Future<void> setDeliverHere(Project project, bool value) async {
    final updated = await _client!.updateProjectOptions(ProjectOptionsUpdate(projectId: project.projectId, deliverToThisPhone: value));
    final i = projects.indexWhere((p) => p.projectId == updated.projectId);
    if (i >= 0) projects[i] = updated;
    notifyListeners();
  }

  // ---------------------------------------------------------------- instalki

  /// Stały strumień dostaw — jak na telefonie: zaległa wersja po połączeniu, potem
  /// nowe na bieżąco, heartbeat co ~20 s; cisza > 70 s = połączenie martwe.
  Completer<void>? _deliveryEnded;

  Future<void> _deliveryLoop(int generation) async {
    const backoff = [1, 2, 5, 10, 20, 30];
    var attempt = 0;
    while (generation == _generation && !_disposed) {
      final client = _client;
      if (client == null) return;
      final ended = _deliveryEnded = Completer<void>();
      Timer? silence;
      void arm() {
        silence?.cancel();
        silence = Timer(const Duration(seconds: 70), () => ended.isCompleted ? null : ended.complete());
      }

      StreamSubscription<DeliveryEvent>? sub;
      try {
        sub = client.watchDeliveries().listen(
          (event) {
            attempt = 0;
            arm();
            if (!deliveriesConnected) {
              deliveriesConnected = true;
              notifyListeners();
            }
            if (event.hasDelivery()) unawaited(_onDelivery(event.delivery));
          },
          onError: (Object _) => ended.isCompleted ? null : ended.complete(),
          onDone: () => ended.isCompleted ? null : ended.complete(),
          cancelOnError: true,
        );
        arm();
        await ended.future;
      } on Object {
        // Jak każde inne zerwanie.
      }
      silence?.cancel();
      await sub?.cancel();
      if (deliveriesConnected) {
        deliveriesConnected = false;
        notifyListeners();
      }
      if (generation != _generation || _disposed) return;
      await Future<void>.delayed(Duration(seconds: backoff[attempt.clamp(0, backoff.length - 1)]));
      attempt++;
    }
  }

  Future<void> _onDelivery(Delivery d) async {
    final current = artifacts[d.projectId];
    if (current != null && current.buildId == d.buildId) return;
    if (_handled().contains(d.buildId)) {
      unawaited(_ack(d.buildId));
      return;
    }
    SoundPlayer.play(SoundEvent.newVersion);
    await fetchBuild(d.projectId, d.projectName, d.buildId, install: d.install == InstallMode.AUTO);
  }

  /// Pobiera instalkę builda (SHA-256 jak na telefonie) i — gdy [install] i jest
  /// urządzenie adb — instaluje ją. Potwierdza dostawę serwerowi.
  Future<void> fetchBuild(String projectId, String projectName, String buildId, {required bool install}) async {
    final client = _client;
    if (client == null) return;
    final current = artifacts[projectId];
    if (current != null && current.buildId == buildId && current.busy) return;
    final status = artifacts[projectId] = ArtifactStatus(projectId, projectName, buildId);
    notifyListeners();
    try {
      status.file = await _download(client, status);
      status.stage = ArtifactStage.downloaded;
      _markHandled(buildId);
      notifyListeners();
      if (install && ReceiverPrefs.installWithAdb.value) await installWithAdb(projectId, quiet: true);
    } on Object catch (e) {
      status
        ..stage = ArtifactStage.failed
        ..message = describeError(e, client);
      notifyListeners();
    }
  }

  Future<File> _download(ServerClient client, ArtifactStatus status) async {
    final safe = status.projectName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final dir = Directory('receiver/apk/$safe')..createSync(recursive: true);
    final file = File('${dir.path}/$safe-${status.buildId}.apk');
    final part = File('${file.path}.part');
    if (file.existsSync()) return file.absolute;
    var offset = part.existsSync() ? part.lengthSync() : 0;
    String? sha;
    for (var attempt = 0; attempt < 2; attempt++) {
      final sink = part.openWrite(mode: offset > 0 ? FileMode.append : FileMode.write);
      var received = offset;
      try {
        await for (final chunk in client.downloadArtifact(ArtifactRequest(buildId: status.buildId, resumeFromByteOffset: fixnum.Int64(offset)))) {
          sink.add(chunk.data);
          received += chunk.data.length;
          status.bytes = received;
          if (chunk.totalSize > 0) status.total = chunk.totalSize.toInt();
          if (chunk.isLast) sha = chunk.sha256FullFile;
          _scheduleNotify();
        }
        break;
      } on GrpcError catch (e) {
        // Częściowy plik dłuższy niż instalka na serwerze — od zera, raz.
        if (e.code != StatusCode.invalidArgument || attempt > 0) rethrow;
        await sink.close();
        part.deleteSync();
        offset = 0;
        continue;
      } finally {
        await sink.close();
      }
    }
    if (sha == null || sha.isEmpty) throw StateError(tr('Serwer nie podał sumy kontrolnej instalki.'));
    final actual = (await sha256.bind(part.openRead()).single).toString();
    if (actual != sha) {
      part.deleteSync();
      throw StateError(tr('Instalka uszkodzona w drodze (suma SHA-256 się nie zgadza) — pobierz ją ponownie.'));
    }
    part.renameSync(file.path);
    _pruneOld(dir, keep: 3);
    return file.absolute;
  }

  static void _pruneOld(Directory dir, {required int keep}) {
    final apks = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.apk')).toList()
      ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    for (final f in apks.skip(keep)) {
      try {
        f.deleteSync();
      } on FileSystemException {
        // Plik w użyciu — następnym razem.
      }
    }
  }

  Future<void> refreshAdbDevices() async {
    adb ??= Adb.find();
    try {
      adbDevices = await adb?.devices() ?? const [];
    } on Object {
      adbDevices = const [];
    }
    notifyListeners();
  }

  AdbDevice? get adbTarget {
    final chosen = ReceiverPrefs.adbSerial.value;
    return adbDevices.where((d) => d.serial == chosen).firstOrNull ?? adbDevices.firstOrNull;
  }

  /// `adb install` pobranej instalki. [quiet]: bez urządzenia to nie błąd (instalka czeka w folderze).
  Future<void> installWithAdb(String projectId, {bool quiet = false}) async {
    final status = artifacts[projectId];
    final file = status?.file;
    if (status == null || file == null) return;
    await refreshAdbDevices();
    final target = adbTarget;
    if (adb == null || target == null) {
      if (!quiet) {
        status.message = adb == null
            ? tr('Nie znaleziono adb (Android SDK Platform-Tools).')
            : tr('Brak urządzenia: uruchom emulator Androida albo podłącz telefon kablem z debugowaniem USB.');
      }
      notifyListeners();
      return;
    }
    status
      ..stage = ArtifactStage.installing
      ..message = null;
    notifyListeners();
    try {
      await adb!.install(target.serial, file);
      status
        ..stage = ArtifactStage.installed
        ..message = tr('Zainstalowano na: {0}', [target.label]);
      SoundPlayer.play(SoundEvent.installed);
    } on Object catch (e) {
      status
        ..stage = ArtifactStage.failed
        ..message = tr('adb nie zainstalował aplikacji: {0}', [e]);
    }
    notifyListeners();
  }

  File get _handledFile => File('receiver/handled.json');

  List<String> _handled() {
    try {
      return (jsonDecode(_handledFile.readAsStringSync()) as List).cast<String>();
    } on Object {
      return const [];
    }
  }

  void _markHandled(String buildId) {
    final list = [..._handled().where((b) => b != buildId), buildId];
    try {
      _handledFile
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(jsonEncode(list.length > 50 ? list.sublist(list.length - 50) : list));
    } on FileSystemException {
      // Najwyżej serwer zaproponuje tę wersję jeszcze raz.
    }
    unawaited(_ack(buildId));
  }

  Future<void> _ack(String buildId) async {
    try {
      await _client?.ackDelivery(BuildId(buildId: buildId));
    } on Object {
      // Bez potwierdzenia serwer wyśle dostawę ponownie, a lista obsłużonych ją pominie.
    }
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _notifyTimer?.cancel();
    unawaited(_closeClient());
    super.dispose();
  }
}

/// Otwiera adres w domyślnej przeglądarce Windows.
Future<void> openInBrowser(String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https')) return;
  await Process.start('rundll32', ['url.dll,FileProtocolHandler', uri.toString()], mode: ProcessStartMode.detached);
}

/// Błąd połączenia po ludzku.
String describeError(Object error, [ServerClient? client]) {
  if (client?.pinningFailure != null) {
    return tr('Serwer przedstawił się innym certyfikatem niż przy parowaniu, więc połączenie przerwano. Jeśli RemoteAppTester był na serwerze instalowany od nowa, sparuj ten komputer ponownie.');
  }
  if (error is GrpcError) {
    switch (error.code) {
      case StatusCode.unavailable || StatusCode.deadlineExceeded:
        return tr('Brak połączenia z serwerem. Sprawdź, czy Tailscale jest włączony na tym komputerze, czy serwer działa (sudo rt dr) i czy reguły dostępu Tailscale wpuszczają ten komputer na port {0}.',
            [client?.pairing.port ?? '']);
      case StatusCode.unauthenticated:
        return tr('Serwer nie rozpoznaje tego komputera: parowanie odwołane albo kod z linku już wykorzystany lub przeterminowany. Wygeneruj nowy link na serwerze (sudo rt p "Windows").');
      case StatusCode.resourceExhausted:
        return tr('Zbyt wiele żądań naraz — spróbuj za minutę.');
      case StatusCode.permissionDenied:
        return error.message ?? tr('Brak dostępu do tej operacji.');
      case StatusCode.unimplemented:
        return tr('Serwer ma starszą wersję RemoteAppTester bez tej funkcji — zaktualizuj go.');
      default:
        return error.message ?? error.codeName;
    }
  }
  return error.toString();
}
