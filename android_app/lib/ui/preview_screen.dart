import 'dart:async';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:grpc/grpc.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../generated/remote_tester.pbgrpc.dart';
import '../i18n.dart';
import '../native/webview_tools.dart';
import '../net/agent_client.dart';
import '../net/friendly_errors.dart';
import '../settings/agent_settings.dart';

/// Podgląd aplikacji web uruchomionej na komputerze/serwerze — strona w WebView
/// z paskiem jak w przeglądarce (wstecz, dalej, odśwież, przeciągnięcie w dół),
/// log serwera i zgłaszanie problemów (ze zrzutem ekranu) do agenta AI.
///
/// Bezpieczeństwo: adres z tokenem przychodzi wyłącznie z uwierzytelnionego RPC.
/// Bez `tailscale serve` host podaje stronę z własnym certyfikatem z parowania —
/// akceptujemy go WYŁĄCZNIE po zgodnym odcisku SHA-256 (jak kanał gRPC). Wiadomości
/// ze strony (kanał `RtPreview`) są niezaufane: rozumiemy tylko gest odświeżenia.
class PreviewScreen extends StatefulWidget {
  const PreviewScreen({super.key, required this.client, required this.project});

  final AgentClient client;
  final Project project;

  @override
  State<PreviewScreen> createState() => _PreviewScreenState();
}

class _PreviewScreenState extends State<PreviewScreen> {
  final _log = <String>[];
  final _console = <String>[];
  final _logScroll = ScrollController();
  StreamSubscription<PreviewEvent>? _sub;
  PreviewState _state = PreviewState.PREVIEW_STARTING;
  String _message = '';
  String? _url;
  bool _pinnedTls = false;
  String? _pinnedFingerprint;
  bool _disconnected = false;
  bool _showLog = false;

  /// Port strony, z którym WebView nie mógł się połączyć (zwykle brak portu podglądu w regułach
  /// dostępu Tailscale); null, gdy strona się wczytała.
  int? _unreachablePort;

  /// Kompilacja nie powiodła się (albo aplikacja nie startuje) — serwer czeka na poprawkę.
  bool _buildFailed = false;

  /// Serwer aplikacji restartuje się (zmiany od agenta) — komunikat na pasku.
  String? _serverBusy;

  /// Kolejne automatyczne próby po zerwaniu połączenia (np. zmiana Wi-Fi ↔ LTE).
  int _reconnects = 0;
  Timer? _reconnectTimer;
  static const _maxReconnects = 6;
  int _progress = 100;
  WebViewController? _web;

  /// Adres bieżącej strony (bez tokenu) i stan przycisków wstecz/dalej.
  Uri? _page;
  bool _canBack = false;
  bool _canForward = false;

  /// Gest „przeciągnij w dół, żeby odświeżyć”: przesunięcie w dp (0 = brak gestu).
  double _pull = 0;
  bool _pullRefreshing = false;
  static const _pullTrigger = 72.0;

  /// Widok strony: telefon (390 px — szerokość testów w projektach) albo komputer (1280 px).
  bool _desktop = false;
  static const _phoneWidth = 390;
  static const _desktopWidth = 1280;
  static const _desktopAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36';
  int get _viewportWidth => _desktop ? _desktopWidth : _phoneWidth;

  /// Szerokość układu strony: nadpisuje `<meta name="viewport">` (WebView dopasowuje skalę).
  String get _viewportScript => '''
(function(w){ var m=document.querySelector('meta[name=viewport]');
 if(!m){ m=document.createElement('meta'); m.name='viewport'; (document.head||document.documentElement).appendChild(m); }
 var c='width='+w; if (m.getAttribute('content')!==c) m.setAttribute('content', c); })($_viewportWidth);''';

  /// Przeciągnięcie w dół na górze strony (także w przewijanym kontenerze) → wiadomość do
  /// aplikacji. Gest strony, która sama obsługuje dotyk (preventDefault), jest pomijany.
  /// Odległość w dp (niezależnie od widoku telefonu / komputera).
  static const _pullScript = '''
(function(){ if (window.__rtPull || !window.RtPreview) return; window.__rtPull = true;
 var startY = null, pulling = false, dist = 0, last = 0;
 function atTop(el){ for (; el && el.nodeType === 1 && el !== document.body && el !== document.documentElement; el = el.parentElement) { if (el.scrollTop > 0) return false; }
   return (window.scrollY || document.documentElement.scrollTop || 0) <= 0; }
 function dp(px){ var w = window.innerWidth || 1; return px * Math.min(1, (screen.width || w) / w); }
 window.addEventListener('touchstart', function(e){ pulling = false; dist = 0; startY = (e.touches.length === 1 && atTop(e.target)) ? e.touches[0].clientY : null; }, {passive: true, capture: true});
 window.addEventListener('touchmove', function(e){ if (startY === null) return;
   var dy = dp(e.touches[0].clientY - startY);
   if (!pulling && (e.defaultPrevented || dy < 0)) { startY = null; return; }
   pulling = true; dist = Math.max(0, dy); var now = Date.now();
   if (now - last > 24) { last = now; RtPreview.postMessage('pull:' + Math.round(dist)); } }, {passive: true});
 function end(cancel){ if (pulling) RtPreview.postMessage((cancel ? 'pull:' : 'release:') + (cancel ? 0 : Math.round(dist))); startY = null; pulling = false; dist = 0; }
 window.addEventListener('touchend', function(){ end(false); }, {passive: true});
 window.addEventListener('touchcancel', function(){ end(true); }, {passive: true});
})();''';

  Future<void> _setDesktop(bool desktop) async {
    final web = _web;
    setState(() => _desktop = desktop);
    if (web == null) return;
    await web.setUserAgent(desktop ? _desktopAgent : null);
    await web.reload();
  }

  @override
  void initState() {
    super.initState();
    PinnedCertificate.load().then((c) => _pinnedFingerprint = c?.fingerprintSha256Hex);
    _connect();
  }

  @override
  void dispose() {
    _reconnectTimer?.cancel();
    _sub?.cancel();
    _logScroll.dispose();
    super.dispose();
  }

  void _connect({bool manual = true}) {
    _reconnectTimer?.cancel();
    _sub?.cancel();
    if (manual) _reconnects = 0;
    setState(() {
      _disconnected = false;
      // Host po połączeniu powtarza stan i ostatnie linie logu — bez dublowania i bez starego błędu.
      _message = '';
      _log.clear();
      if (_state != PreviewState.PREVIEW_RUNNING) _state = PreviewState.PREVIEW_STARTING;
    });
    _sub = widget.client.startPreview(PreviewRequest(projectId: widget.project.projectId)).listen(
      (e) {
        _reconnects = 0;
        _onEvent(e);
      },
      onError: (Object e) {
        if (!mounted) return;
        final own = e is GrpcError &&
            const {StatusCode.failedPrecondition, StatusCode.permissionDenied, StatusCode.notFound}.contains(e.code);
        if (own) {
          setState(() {
            _state = PreviewState.PREVIEW_FAILED;
            _message = e.message ?? '';
          });
          return;
        }
        // Zerwane połączenie (np. zmiana sieci) nie zatrzymuje podglądu na komputerze — łączymy ponownie.
        _lostConnection(friendlyErrorMessage(e));
      },
      onDone: () {
        if (mounted && !_terminal) _lostConnection(null);
      },
    );
  }

  void _lostConnection(String? reason) {
    if (!mounted) return;
    if (_reconnects < _maxReconnects) {
      _reconnects++;
      setState(() => _disconnected = true);
      _reconnectTimer?.cancel();
      _reconnectTimer = Timer(Duration(seconds: 2 * _reconnects), () {
        if (mounted) _connect(manual: false);
      });
      return;
    }
    setState(() {
      if (_state == PreviewState.PREVIEW_RUNNING) {
        _disconnected = true;
      } else {
        _state = PreviewState.PREVIEW_FAILED;
        _message = reason ?? tr('Utracono połączenie z komputerem.');
      }
    });
  }

  /// Zatrzymuje podgląd na komputerze i uruchamia go od nowa (pełna kompilacja).
  Future<void> _restart() async {
    try {
      await widget.client.stopPreview(PreviewRequest(projectId: widget.project.projectId));
    } on Object {
      // Już zatrzymany — i tak uruchamiamy od nowa.
    }
    if (!mounted) return;
    setState(() {
      _state = PreviewState.PREVIEW_STARTING;
      _buildFailed = false;
      _showLog = false;
      _url = null;
    });
    _connect();
  }

  bool get _terminal => _state == PreviewState.PREVIEW_STOPPED || _state == PreviewState.PREVIEW_FAILED;

  void _onEvent(PreviewEvent e) {
    if (!mounted) return;
    setState(() {
      if (e.logLine.isNotEmpty) {
        _log.add(e.logLine);
        if (_log.length > 500) _log.removeRange(0, _log.length - 500);
      }
      if (e.state != PreviewState.PREVIEW_STATE_UNSPECIFIED) {
        _state = e.state;
        _buildFailed = e.buildFailed;
        _serverBusy = null;
      } else if (e.message.isNotEmpty && _state == PreviewState.PREVIEW_RUNNING && !e.reload) {
        // Komunikat bez zmiany stanu = serwer właśnie się restartuje (zmiany od agenta).
        _serverBusy = e.message;
      }
      if (e.reload) _serverBusy = null;
      if (e.message.isNotEmpty) _message = e.message;
      if (e.state == PreviewState.PREVIEW_RUNNING && e.url.isNotEmpty && e.url != _url) {
        _url = e.url;
        _pinnedTls = e.pinnedTls;
        _openPage(e.url);
      }
    });
    if (e.reload) _web?.reload();
    if (e.logLine.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_logScroll.hasClients) _logScroll.jumpTo(_logScroll.position.maxScrollExtent);
      });
    }
  }

  void _openPage(String url) {
    final controller = _web ??
        WebViewController(onPermissionRequest: (request) => unawaited(_onPermissionRequest(request)));
    if (_web == null) {
      controller
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setOnConsoleMessage((m) => _addConsole('[${m.level.name}] ${m.message}'))
        ..addJavaScriptChannel('RtPreview', onMessageReceived: (m) => _onPageMessage(m.message))
        ..setNavigationDelegate(NavigationDelegate(
          onProgress: (p) {
            if (mounted) setState(() => _progress = p);
          },
          onPageStarted: (_) {
            if (mounted && _unreachablePort != null) setState(() => _unreachablePort = null);
            controller.runJavaScript(_viewportScript).catchError((_) {});
          },
          onPageFinished: (_) {
            controller.runJavaScript('$_viewportScript\n$_errorHook\n$_pullScript').catchError((_) {});
            if (mounted && _pullRefreshing) setState(() => _pullRefreshing = false);
            unawaited(_updateNavigation());
          },
          onUrlChange: (_) => unawaited(_updateNavigation()),
          onHttpError: (e) => _addConsole('[http] ${e.response?.statusCode ?? '?'} ${_withoutToken(e.request?.uri.toString() ?? '')}'),
          onWebResourceError: (e) {
            _addConsole('[sieć] ${e.description} ${_withoutToken(e.url ?? '')}');
            final blocked = e.errorType == WebResourceErrorType.connect || e.errorType == WebResourceErrorType.timeout;
            if (mounted && blocked && e.isForMainFrame != false) {
              setState(() => _unreachablePort = Uri.tryParse(e.url ?? _url ?? '')?.port);
            }
          },
          onSslAuthError: _onSslError,
        ));
      final platform = controller.platform;
      if (platform is AndroidWebViewController) {
        // Bez tego Android ignoruje szerokość z <meta viewport> (widok 390 px / 1280 px).
        platform.setUseWideViewPort(true);
        platform.setGeolocationPermissionsPromptCallbacks(onShowPrompt: _onGeolocation);
      }
      _web = controller;
    }
    controller.loadRequest(Uri.parse(url));
  }

  Future<void> _updateNavigation() async {
    final web = _web;
    if (web == null) return;
    final current = await web.currentUrl();
    final back = await web.canGoBack();
    final forward = await web.canGoForward();
    if (!mounted) return;
    setState(() {
      _page = current == null ? _page : Uri.tryParse(_withoutToken(current));
      _canBack = back;
      _canForward = forward;
    });
  }

  /// Wiadomość ze strony (niezaufana): tylko `pull:<dp>` i `release:<dp>`.
  void _onPageMessage(String message) {
    final match = RegExp(r'^(pull|release):(\d{1,5})$').firstMatch(message);
    if (match == null || !mounted || _pullRefreshing) return;
    final distance = double.parse(match.group(2)!);
    if (match.group(1) == 'pull') {
      setState(() => _pull = distance);
      return;
    }
    if (distance >= _pullTrigger) {
      HapticFeedback.lightImpact();
      setState(() {
        _pull = 0;
        _pullRefreshing = true;
      });
      _reloadPage();
      // Strona bez zdarzenia „wczytana” (np. błąd sieci) — wskaźnik i tak znika.
      Timer(const Duration(seconds: 8), () {
        if (mounted && _pullRefreshing) setState(() => _pullRefreshing = false);
      });
    } else {
      setState(() => _pull = 0);
    }
  }

  void _reloadPage() {
    setState(() => _unreachablePort = null);
    _web?.reload();
  }

  /// Błędy wczytywania zasobów (obrazki, skrypty) i nieobsłużone obietnice → konsola.
  static const _errorHook = '''
(function(){ if (window.__rtHook) return; window.__rtHook = true;
 window.addEventListener('error', function(e){ var t=e.target; if (t && t !== window && (t.src||t.href)) console.error('Nie wczytano: '+(t.src||t.href)); }, true);
 window.addEventListener('unhandledrejection', function(e){ console.error('Unhandled rejection: '+(e.reason && (e.reason.stack||e.reason.message) || e.reason)); });
})();''';

  Future<void> _onSslError(SslAuthError error) async {
    final der = error.certificate?.data;
    final expected = _pinnedFingerprint ?? (await PinnedCertificate.load())?.fingerprintSha256Hex;
    if (_pinnedTls && der != null && expected != null && sha256.convert(der).toString() == expected) {
      await error.proceed();
    } else {
      await error.cancel();
      _addConsole('[tls] ${tr('Certyfikat strony nie zgadza się z certyfikatem komputera z parowania — połączenie przerwane.')}');
    }
  }

  /// Strona prosi o lokalizację: najpierw pytamy użytkownika (z adresem strony), dopiero
  /// potem — jeśli trzeba — Androida. Zgoda tylko na czas tej strony.
  Future<GeolocationPermissionsResponse> _onGeolocation(GeolocationPermissionsRequestParams params) async {
    final allow = await _ask(
      icon: Icons.location_on_outlined,
      title: tr('Lokalizacja dla strony'),
      text: tr('Strona {0} chce poznać lokalizację telefonu. Zgoda dotyczy tylko tej strony w podglądzie i wygasa po jej zamknięciu.', [params.origin]),
    );
    final granted = allow && await WebViewTools.requestLocation();
    return GeolocationPermissionsResponse(allow: granted, retain: false);
  }

  /// Kamera dla strony (np. skaner kodów w testowanej aplikacji); mikrofonu nie udostępniamy.
  Future<void> _onPermissionRequest(WebViewPermissionRequest request) async {
    if (request.types.isEmpty || !request.types.every((t) => t == WebViewPermissionResourceType.camera)) {
      await request.deny();
      return;
    }
    final allow = await _ask(
      icon: Icons.photo_camera_outlined,
      title: tr('Kamera dla strony'),
      text: tr('Strona w podglądzie chce użyć aparatu. Zgoda dotyczy tylko tej strony i tego podglądu.'),
    );
    allow ? await request.grant() : await request.deny();
  }

  Future<bool> _ask({required IconData icon, required String title, required String text}) async {
    if (!mounted) return false;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            icon: Icon(icon),
            title: Text(title),
            content: Text(text),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Nie pozwalaj'))),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('Pozwól'))),
            ],
          ),
        ) ??
        false;
  }

  void _addConsole(String line) {
    _console.add(line);
    if (_console.length > 200) _console.removeRange(0, _console.length - 200);
  }

  static String _withoutToken(String url) => url.replaceAll(RegExp(r'[?&]rt_preview_token=[0-9a-f]*'), '');

  Future<void> _stop() async {
    try {
      await widget.client.stopPreview(PreviewRequest(projectId: widget.project.projectId));
    } on Object catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyErrorMessage(e))));
      return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  /// Bieżąca strona w Chrome (karta w aplikacji): passkey, Contact Picker i pełne API
  /// przeglądarki. Token w adresie zamienia się tam w ciasteczko sesji podglądu.
  Future<void> _openInChrome() async {
    final url = _url;
    if (url == null) return;
    final base = Uri.parse(url);
    final token = base.queryParameters['rt_preview_token'];
    final page = _page;
    final target = page != null && page.host == base.host && page.port == base.port && token != null
        ? page.replace(queryParameters: {...page.queryParameters, 'rt_preview_token': token})
        : base;
    if (!await launchUrl(target, mode: LaunchMode.inAppBrowserView)) {
      await launchUrl(target, mode: LaunchMode.externalApplication);
    }
  }

  Future<void> _copyAddress() async {
    final page = _page ?? (_url == null ? null : Uri.tryParse(_withoutToken(_url!)));
    if (page == null) return;
    await Clipboard.setData(ClipboardData(text: page.toString()));
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Adres skopiowany (bez tokenu — działa tylko po otwarciu z RemoteAppTestera).'))));
  }

  /// Informacje o połączeniu (kłódka przy adresie).
  void _showSiteInfo() {
    final page = _page ?? (_url == null ? null : Uri.tryParse(_withoutToken(_url!)));
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(page?.toString() ?? '', style: Theme.of(context).textTheme.bodyMedium),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(_pinnedTls ? Icons.lock_person_outlined : Icons.lock_outline, color: _pinnedTls ? null : Colors.green),
                title: Text(_pinnedTls ? tr('Szyfrowane certyfikatem komputera') : tr('HTTPS z certyfikatem Tailscale')),
                subtitle: Text(_pinnedTls
                    ? tr('Certyfikat sprawdzony odciskiem z parowania. Passkey, „Otwórz w Chrome” i część API przeglądarki wymagają HTTPS Tailscale — na komputerze: rt dr pokaże, czego brakuje.')
                    : tr('Zwykły HTTPS pod nazwą MagicDNS, tylko w Twojej sieci Tailscale. Działają passkey (w Chrome), geolokalizacja i ciasteczka Secure.')),
              ),
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton.icon(onPressed: () => {Navigator.pop(context), _copyAddress()}, icon: const Icon(Icons.copy), label: Text(tr('Kopiuj adres'))),
                  if (!_pinnedTls)
                    FilledButton.tonalIcon(
                        onPressed: () => {Navigator.pop(context), _openInChrome()}, icon: const Icon(Icons.open_in_browser), label: Text(tr('Otwórz w Chrome'))),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _report() async {
    final web = _web;
    // Zrzut przed oknem zgłoszenia — dokładnie to, co widział testujący.
    Uint8List? shot;
    if (web != null && !_showLog) {
      final platform = web.platform;
      if (platform is AndroidWebViewController) shot = await WebViewTools.screenshot(platform.webViewIdentifier);
    }
    if (!mounted) return;
    final note = TextEditingController();
    var attach = shot != null;
    final send = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: Text(tr('Zgłoś problem')),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('Opis trafi do pliku .remoteapptester-feedback.md w projekcie — razem z adresem strony i ostatnimi komunikatami konsoli ({0}). Agent AI może go przeczytać.', ['${_console.length}'])),
              const SizedBox(height: 12),
              TextField(
                controller: note,
                autofocus: true,
                minLines: 3,
                maxLines: 6,
                decoration: InputDecoration(border: const OutlineInputBorder(), hintText: tr('Co jest nie tak? Co powinno się stać?')),
              ),
              if (shot != null) ...[
                const SizedBox(height: 8),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: attach,
                  onChanged: (v) => setDialog(() => attach = v ?? false),
                  title: Text(tr('Dołącz zrzut ekranu')),
                  secondary: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: Image.memory(shot, width: 40, height: 64, fit: BoxFit.cover, alignment: Alignment.topCenter),
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Anuluj'))),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('Wyślij'))),
          ],
        ),
      ),
    );
    if (send != true || !mounted) return;
    var height = MediaQuery.sizeOf(context).height.round();
    var page = '';
    var agent = '';
    if (web != null) {
      page = _withoutToken(await web.currentUrl() ?? '');
      try {
        agent = '${await web.runJavaScriptReturningResult('navigator.userAgent')}'.replaceAll('"', '');
        height = int.tryParse('${await web.runJavaScriptReturningResult('window.innerHeight')}') ?? height;
      } on Object {
        // strona mogła zablokować skrypt
      }
    }
    try {
      final ack = await widget.client.reportPreviewIssue(PreviewIssue(
        projectId: widget.project.projectId,
        note: note.text,
        pageUrl: page,
        console: _console.length > 100 ? _console.sublist(_console.length - 100) : _console,
        userAgent: '${_desktop ? tr('widok komputera') : tr('widok telefonu')}; $agent',
        viewportWidth: _viewportWidth,
        viewportHeight: height,
        screenshot: attach && shot != null ? shot : null,
      ));
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ack.success ? tr('Zgłoszenie zapisane w projekcie.') : ack.message)));
    } on Object catch (e) {
      final text = e is GrpcError && e.code == StatusCode.failedPrecondition ? (e.message ?? '') : friendlyErrorMessage(e);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  /// Adres w pasku: host bez nazwy sieci Tailscale i ścieżka (jak w przeglądarce).
  String get _addressText {
    final page = _page ?? (_url == null ? null : Uri.tryParse(_withoutToken(_url!)));
    if (page == null) return widget.project.previewKind;
    final host = page.host.split('.').first;
    final path = page.path.isEmpty ? '/' : page.path;
    return '$host$path${page.hasQuery ? '?${page.query}' : ''}';
  }

  @override
  Widget build(BuildContext context) {
    final running = _state == PreviewState.PREVIEW_RUNNING && _web != null;
    final showPage = running && !_showLog;
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final web = _web;
        if (_showLog && running) {
          setState(() => _showLog = false);
        } else if (showPage && web != null && await web.canGoBack()) {
          await web.goBack();
        } else if (context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(tooltip: tr('Zamknij podgląd'), icon: const Icon(Icons.close), onPressed: () => Navigator.of(context).pop()),
          titleSpacing: 0,
          title: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: running ? _showSiteInfo : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(widget.project.displayName, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleSmall),
                  Row(
                    children: [
                      Icon(
                        running ? (_pinnedTls ? Icons.lock_person_outlined : Icons.lock_outline) : Icons.hourglass_empty,
                        size: 13,
                        color: running && !_pinnedTls ? Colors.green : scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          running ? _addressText : tr('Uruchamiam podgląd ({0})…', [widget.project.previewKind]),
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            if (running)
              IconButton(tooltip: tr('Zgłoś problem agentowi AI'), icon: const Icon(Icons.bug_report_outlined), onPressed: _report),
            PopupMenuButton<String>(
              tooltip: tr('Więcej'),
              onSelected: (v) => switch (v) {
                'chrome' => _openInChrome(),
                'copy' => _copyAddress(),
                'view' => _setDesktop(!_desktop),
                'log' => setState(() => _showLog = !_showLog),
                'stop' => _stop(),
                'restart' => _restart(),
                _ => null,
              },
              itemBuilder: (_) => [
                if (running)
                  _menuItem('view', _desktop ? Icons.smartphone : Icons.desktop_windows_outlined,
                      _desktop ? tr('Widok telefonu ({0} px)', ['$_phoneWidth']) : tr('Widok komputera ({0} px)', ['$_desktopWidth'])),
                if (running && !_pinnedTls) _menuItem('chrome', Icons.open_in_browser, tr('Otwórz w Chrome'), tr('passkey, kontakty, pełna przeglądarka')),
                if (running) _menuItem('copy', Icons.copy, tr('Kopiuj adres')),
                if (running) _menuItem('log', _showLog ? Icons.web : Icons.terminal, _showLog ? tr('Pokaż stronę') : tr('Log serwera')),
                if (running) const PopupMenuDivider(),
                if (!_terminal) _menuItem('restart', Icons.restart_alt, tr('Uruchom serwer od nowa'), tr('pełna kompilacja, jak po zmianach agenta')),
                if (!_terminal) _menuItem('stop', Icons.stop_circle_outlined, tr('Zatrzymaj podgląd'), tr('wyłącza serwer strony na komputerze')),
              ],
            ),
          ],
          bottom: showPage && (_progress < 100 || _serverBusy != null)
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(3),
                  child: LinearProgressIndicator(value: _serverBusy != null ? null : _progress / 100),
                )
              : null,
        ),
        body: Column(
          children: [
            if (_disconnected)
              MaterialBanner(
                content: Text(_reconnectTimer?.isActive ?? false
                    ? tr('Połączenie przerwane — łączę ponownie…')
                    : tr('Utracono połączenie z komputerem — strona może być nieaktualna.')),
                actions: [TextButton(onPressed: _connect, child: Text(tr('Połącz ponownie')))],
              ),
            if (showPage && _serverBusy != null)
              _Strip(icon: Icons.autorenew, text: _serverBusy!, color: scheme.secondaryContainer),
            if (showPage && _buildFailed)
              _Strip(
                icon: Icons.error_outline,
                text: _message.isEmpty ? tr('Błąd kompilacji — strona może być nieaktualna.') : _message,
                color: scheme.errorContainer,
                action: TextButton(onPressed: () => setState(() => _showLog = true), child: Text(tr('Pokaż błędy'))),
              ),
            if (showPage && _unreachablePort != null)
              MaterialBanner(
                leading: const Icon(Icons.lock_clock_outlined),
                content: Text(tr('Telefon nie może otworzyć strony na porcie {0}.\nJeśli w Tailscale masz własne reguły dostępu (ACL), dopisz porty podglądu stron (domyślnie tcp:47100-47109). Gotowy JSON: „rt acl” na serwerze albo Telefony → Generuj JSON dla Tailscale na komputerze.', ['$_unreachablePort'])),
                actions: [TextButton(onPressed: _reloadPage, child: Text(tr('Odśwież')))],
              ),
            Expanded(
              child: showPage
                  ? Stack(
                      children: [
                        Positioned.fill(child: WebViewWidget(controller: _web!)),
                        _PullIndicator(pull: _pull, trigger: _pullTrigger, refreshing: _pullRefreshing),
                      ],
                    )
                  : _StatusView(
                      state: _state,
                      message: _message,
                      kind: widget.project.previewKind,
                      log: _log,
                      scroll: _logScroll,
                      buildFailed: _buildFailed && !_terminal,
                      onRetry: _terminal ? _connect : null,
                      onRestart: _buildFailed && !_terminal ? _restart : null,
                      onBackToPage: running ? () => setState(() => _showLog = false) : null,
                    ),
            ),
          ],
        ),
        bottomNavigationBar: running
            ? _BrowserBar(
                canBack: showPage && _canBack,
                canForward: showPage && _canForward,
                loading: showPage && _progress < 100,
                desktop: _desktop,
                showLog: _showLog,
                logAlert: _buildFailed,
                onBack: () => _web?.goBack(),
                onForward: () => _web?.goForward(),
                onReload: _reloadPage,
                onStopLoading: () => _web?.runJavaScript('window.stop()').catchError((_) {}),
                onToggleView: () => _setDesktop(!_desktop),
                onToggleLog: () => setState(() => _showLog = !_showLog),
              )
            : null,
      ),
    );
  }

  PopupMenuItem<String> _menuItem(String value, IconData icon, String title, [String? subtitle]) => PopupMenuItem(
        value: value,
        child: ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(icon),
          title: Text(title),
          subtitle: subtitle == null ? null : Text(subtitle),
        ),
      );
}

/// Dolny pasek jak w przeglądarce: wstecz, dalej, odśwież (zatrzymaj w trakcie wczytywania),
/// widok telefonu/komputera i log serwera (czerwona kropka przy błędzie kompilacji).
class _BrowserBar extends StatelessWidget {
  const _BrowserBar({
    required this.canBack,
    required this.canForward,
    required this.loading,
    required this.desktop,
    required this.showLog,
    required this.logAlert,
    required this.onBack,
    required this.onForward,
    required this.onReload,
    required this.onStopLoading,
    required this.onToggleView,
    required this.onToggleLog,
  });

  final bool canBack;
  final bool canForward;
  final bool loading;
  final bool desktop;
  final bool showLog;
  final bool logAlert;
  final VoidCallback onBack;
  final VoidCallback onForward;
  final VoidCallback onReload;
  final VoidCallback onStopLoading;
  final VoidCallback onToggleView;
  final VoidCallback onToggleLog;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return BottomAppBar(
      height: 56,
      padding: EdgeInsets.zero,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: [
          IconButton(tooltip: tr('Wstecz'), icon: const Icon(Icons.arrow_back), onPressed: canBack ? onBack : null),
          IconButton(tooltip: tr('Naprzód'), icon: const Icon(Icons.arrow_forward), onPressed: canForward ? onForward : null),
          IconButton(
            tooltip: loading ? tr('Zatrzymaj wczytywanie') : tr('Odśwież stronę'),
            icon: Icon(loading ? Icons.close : Icons.refresh),
            onPressed: showLog ? null : (loading ? onStopLoading : onReload),
          ),
          IconButton(
            tooltip: desktop ? tr('Widok telefonu') : tr('Widok komputera'),
            icon: Icon(desktop ? Icons.smartphone : Icons.desktop_windows_outlined),
            onPressed: showLog ? null : onToggleView,
          ),
          IconButton(
            tooltip: showLog ? tr('Pokaż stronę') : tr('Log serwera'),
            isSelected: showLog,
            icon: Badge(
              isLabelVisible: logAlert,
              backgroundColor: scheme.error,
              smallSize: 8,
              child: Icon(showLog ? Icons.web : Icons.terminal),
            ),
            onPressed: onToggleLog,
          ),
        ],
      ),
    );
  }
}

/// Kółko „przeciągnij, żeby odświeżyć” nad stroną (rysowane przez aplikację, gest ze strony).
class _PullIndicator extends StatelessWidget {
  const _PullIndicator({required this.pull, required this.trigger, required this.refreshing});

  final double pull;
  final double trigger;
  final bool refreshing;

  @override
  Widget build(BuildContext context) {
    final visible = refreshing || pull > 4;
    final progress = refreshing ? 1.0 : (pull / trigger).clamp(0.0, 1.0);
    final offset = refreshing ? 24.0 : (pull * 0.6).clamp(0.0, 90.0) - 16;
    final scheme = Theme.of(context).colorScheme;
    return IgnorePointer(
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 150),
        opacity: visible ? 1 : 0,
        child: Align(
          alignment: Alignment.topCenter,
          child: Transform.translate(
            offset: Offset(0, offset),
            child: Material(
              elevation: 3,
              shape: const CircleBorder(),
              color: scheme.surfaceContainerHighest,
              child: SizedBox(
                width: 40,
                height: 40,
                child: Padding(
                  padding: const EdgeInsets.all(9),
                  child: refreshing
                      ? const CircularProgressIndicator(strokeWidth: 2.5)
                      : Transform.rotate(
                          angle: progress * 3.14,
                          child: Icon(Icons.refresh, size: 22, color: progress >= 1 ? scheme.primary : scheme.onSurfaceVariant),
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Wąski pasek z komunikatem nad stroną (restart serwera, błąd kompilacji).
class _Strip extends StatelessWidget {
  const _Strip({required this.icon, required this.text, required this.color, this.action});

  final IconData icon;
  final String text;
  final Color color;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Material(
        color: color,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
          child: Row(
            children: [
              Icon(icon, size: 18),
              const SizedBox(width: 8),
              Expanded(child: Text(text, maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall)),
              ?action,
            ],
          ),
        ),
      );
}

class _StatusView extends StatelessWidget {
  const _StatusView({
    required this.state,
    required this.message,
    required this.kind,
    required this.log,
    required this.scroll,
    this.buildFailed = false,
    this.onRetry,
    this.onRestart,
    this.onBackToPage,
  });

  final PreviewState state;
  final String message;
  final String kind;
  final List<String> log;
  final ScrollController scroll;
  final VoidCallback? onRetry;
  final bool buildFailed;
  final VoidCallback? onRestart;
  final VoidCallback? onBackToPage;

  static final _errorLine = RegExp(r'(:\s*error\s+[A-Z]{1,6}\d{2,5})|❌|Build FAILED|Unhandled exception', caseSensitive: false);

  @override
  Widget build(BuildContext context) {
    final failed = state == PreviewState.PREVIEW_FAILED || buildFailed;
    final starting = state == PreviewState.PREVIEW_STARTING && !buildFailed;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (starting) const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5)),
              if (failed) Icon(Icons.error_outline, color: scheme.error),
              if (state == PreviewState.PREVIEW_STOPPED) const Icon(Icons.stop_circle_outlined),
              if (state == PreviewState.PREVIEW_RUNNING && !failed) const Icon(Icons.check_circle_outline, color: Colors.green),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  message.isNotEmpty
                      ? message
                      : starting
                          ? tr('Uruchamiam podgląd ({0})…', [kind])
                          : '',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ],
          ),
          if (starting)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(tr('Pierwsze uruchomienie może potrwać kilka minut (pobieranie zależności, kompilacja).'),
                  style: Theme.of(context).textTheme.bodySmall),
            ),
          if (buildFailed)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                tr('Błędy są w logu poniżej (na czerwono). Popraw kod albo poproś agenta AI — serwer przebuduje stronę sam po zapisaniu pliku; agent dostaje te same błędy przez rt sg --build --wait.'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          const SizedBox(height: 12),
          Expanded(
            child: Container(
              decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(8)),
              padding: const EdgeInsets.all(8),
              child: log.isEmpty
                  ? const SizedBox.shrink()
                  : ListView.builder(
                      controller: scroll,
                      itemCount: log.length,
                      itemBuilder: (_, i) => SelectableText(
                        log[i],
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11,
                          color: _errorLine.hasMatch(log[i]) ? Colors.redAccent : Colors.white70,
                        ),
                      ),
                    ),
            ),
          ),
          if (onRetry != null) ...[
            const SizedBox(height: 12),
            FilledButton.icon(onPressed: onRetry, icon: const Icon(Icons.play_arrow), label: Text(tr('Uruchom ponownie'))),
          ],
          if (onRestart != null) ...[
            const SizedBox(height: 12),
            FilledButton.tonalIcon(onPressed: onRestart, icon: const Icon(Icons.restart_alt), label: Text(tr('Uruchom serwer od nowa'))),
          ],
          if (onBackToPage != null) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(onPressed: onBackToPage, icon: const Icon(Icons.web), label: Text(tr('Pokaż stronę'))),
          ],
        ],
      ),
    );
  }
}
