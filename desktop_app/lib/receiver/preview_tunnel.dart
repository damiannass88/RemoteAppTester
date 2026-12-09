import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// Lokalny tunel do podglądu strony z certyfikatem serwera z parowania (bez HTTPS
/// Tailscale). Zwykła przeglądarka nie zna tego certyfikatu i pokazałaby ostrzeżenie,
/// więc przeglądarka łączy się z `http://localhost:<port>`, a tunel przekazuje bajty
/// do serwera po TLS, przyjmując WYŁĄCZNIE certyfikat o odcisku z parowania — jak
/// WebView na telefonie. Słucha tylko na pętli zwrotnej (127.0.0.1 i ::1).
///
/// `localhost` to dla przeglądarek bezpieczny kontekst, więc działa ciasteczko sesji
/// podglądu (Secure) i API wymagające HTTPS.
class PreviewTunnel {
  PreviewTunnel._(this._servers, this.port, this.remoteHost, this.remotePort, this.fingerprint);

  final List<ServerSocket> _servers;
  final int port;
  final String remoteHost;
  final int remotePort;
  final String fingerprint;
  final Set<Socket> _open = {};

  /// Ostatni odrzucony certyfikat (inny niż z parowania).
  String? rejectedFingerprint;

  static Future<PreviewTunnel> start({required String remoteHost, required int remotePort, required String fingerprint}) async {
    final v4 = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final servers = [v4];
    try {
      // `localhost` bywa rozwiązywany najpierw na ::1 — ten sam port na IPv6, jeśli się da.
      servers.add(await ServerSocket.bind(InternetAddress.loopbackIPv6, v4.port, v6Only: true));
    } on SocketException {
      // Bez IPv6 przeglądarka i tak spróbuje 127.0.0.1.
    }
    final tunnel = PreviewTunnel._(servers, v4.port, remoteHost, remotePort, fingerprint);
    for (final s in servers) {
      s.listen(tunnel._accept, onError: (_) {});
    }
    return tunnel;
  }

  /// Adres strony w tunelu: ścieżka i zapytanie (z tokenem) z adresu podglądu.
  String localUrl(String remoteUrl) {
    final u = Uri.parse(remoteUrl);
    return Uri(scheme: 'http', host: 'localhost', port: port, path: u.path.isEmpty ? '/' : u.path, query: u.hasQuery ? u.query : null)
        .toString();
  }

  Future<void> _accept(Socket local) async {
    _open.add(local);
    SecureSocket? remote;
    try {
      remote = await SecureSocket.connect(
        remoteHost,
        remotePort,
        timeout: const Duration(seconds: 15),
        onBadCertificate: (cert) {
          final actual = sha256.convert(cert.der).toString();
          if (actual == fingerprint) return true;
          rejectedFingerprint = actual;
          return false;
        },
      );
    } on Object {
      _open.remove(local);
      local.destroy();
      return;
    }
    _open.add(remote);
    void closeBoth() {
      _open
        ..remove(local)
        ..remove(remote);
      local.destroy();
      remote!.destroy();
    }

    void Function(List<int>) pipeTo(Socket target) => (data) {
          try {
            target.add(data);
          } on Object {
            closeBoth();
          }
        };

    local.listen(pipeTo(remote), onDone: closeBoth, onError: (_) => closeBoth(), cancelOnError: true);
    remote.listen(pipeTo(local), onDone: closeBoth, onError: (_) => closeBoth(), cancelOnError: true);
  }

  Future<void> close() async {
    for (final s in _servers) {
      await s.close();
    }
    for (final s in _open.toList()) {
      s.destroy();
    }
    _open.clear();
  }
}
