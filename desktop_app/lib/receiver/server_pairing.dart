import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:remotetester_host/security/secret_store.dart';

/// Parowanie tego komputera (tryb odbioru) z serwerem RemoteAppTester, np. na VPS:
/// adres, device-id, sekret podpisujący żądania i odcisk certyfikatu TLS serwera.
///
/// Całość w jednym pliku chronionym DPAPI (konto Windows), jak sekrety hosta —
/// odcisk certyfikatu to podstawa zaufania do kanału, więc nie leży jawnym tekstem.
class ServerPairing {
  ServerPairing({
    required this.host,
    required this.port,
    required this.deviceId,
    required this.secret,
    required this.certFingerprint,
    required this.deviceName,
    this.rotatedAt,
  });

  final String host;
  final int port;
  final String deviceId;
  String secret;

  /// SHA-256 (hex) certyfikatu serwera z linku parowania.
  final String certFingerprint;

  /// Nazwa tego komputera na serwerze (`rt p "nazwa"`).
  final String deviceName;

  /// Kiedy ten komputer ostatnio wymienił sekret (kod z linku jest jednorazowy).
  DateTime? rotatedAt;

  static File get _file => File('receiver/server.bin');

  static ServerPairing? load() {
    final file = _file;
    if (!file.existsSync()) return null;
    try {
      final json = jsonDecode(utf8.decode(SecretStore.forPlatform().read(file))) as Map<String, dynamic>;
      final rotated = json['rotated_at'] as int?;
      return ServerPairing(
        host: json['host'] as String,
        port: json['port'] as int,
        deviceId: json['device_id'] as String,
        secret: json['secret'] as String,
        certFingerprint: json['cert_fp'] as String,
        deviceName: json['name'] as String? ?? '',
        rotatedAt: rotated == null ? null : DateTime.fromMillisecondsSinceEpoch(rotated),
      );
    } on Object {
      return null;
    }
  }

  void save() {
    final json = {
      'host': host,
      'port': port,
      'device_id': deviceId,
      'secret': secret,
      'cert_fp': certFingerprint,
      'name': deviceName,
      if (rotatedAt != null) 'rotated_at': rotatedAt!.millisecondsSinceEpoch,
    };
    SecretStore.forPlatform().write(_file, Uint8List.fromList(utf8.encode(jsonEncode(json))));
  }

  static void clear() {
    final file = _file;
    if (file.existsSync()) file.deleteSync();
  }

  String get address => '$host:$port';
}

/// Link parowania z `rt p` na serwerze (ten sam format co kod QR dla telefonu):
/// `remoteapptester://pair?host=…&port=…&device_id=…&secret=…&cert_fp=…&name=…`.
/// `null`, gdy tekst nie jest poprawnym linkiem (w tym bez odcisku certyfikatu —
/// bez niego nie da się sprawdzić, że łączymy się z właściwym serwerem).
ServerPairing? parsePairingLink(String text) {
  final Uri uri;
  try {
    uri = Uri.parse(text.trim());
  } on FormatException {
    return null;
  }
  if (uri.scheme != 'remoteapptester' || uri.host != 'pair') return null;
  final q = uri.queryParameters;
  final host = q['host'];
  final port = int.tryParse(q['port'] ?? '');
  final deviceId = q['device_id'];
  final secret = q['secret'];
  final fp = q['cert_fp']?.toLowerCase();
  if (host == null || host.isEmpty || port == null || port <= 0 || port > 65535) return null;
  if (deviceId == null || deviceId.isEmpty || secret == null || secret.isEmpty) return null;
  if (fp == null || !RegExp(r'^[0-9a-f]{64}$').hasMatch(fp)) return null;
  return ServerPairing(host: host, port: port, deviceId: deviceId, secret: secret, certFingerprint: fp, deviceName: q['name'] ?? '');
}
