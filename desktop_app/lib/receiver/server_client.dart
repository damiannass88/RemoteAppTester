import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:grpc/grpc.dart';
import 'package:protobuf/protobuf.dart';
import 'package:remotetester_host/generated/remote_tester.pbgrpc.dart';
import 'package:remotetester_host/pairing/hmac_auth.dart';

import 'server_pairing.dart';

/// Serwer przedstawił się innym certyfikatem niż przy parowaniu.
class CertificateMismatchException implements Exception {
  CertificateMismatchException(this.expected, this.actual);
  final String expected;
  final String actual;
  @override
  String toString() => 'CertificateMismatchException: $expected != $actual';
}

/// Klient serwera RemoteAppTester w trybie odbioru — ten sam kanał co telefon
/// (android_app/lib/net/agent_client.dart): TLS z certyfikatem przypiętym przy
/// parowaniu i HMAC z nonce/znacznikiem czasu na każdym żądaniu. Wszystkie RPC
/// idą przez metody tej klasy, więc nie da się wysłać żądania bez podpisu.
class ServerClient {
  ServerClient._(this._channel, this._client, this.pairing);

  final ClientChannel _channel;
  final HostAgentClient _client;
  final ServerPairing pairing;

  /// Ostatni odrzucony certyfikat (do jednoznacznego komunikatu w UI).
  CertificateMismatchException? pinningFailure;

  static ServerClient open(ServerPairing pairing) {
    late final ServerClient self;
    final channel = ClientChannel(
      pairing.host,
      port: pairing.port,
      options: ChannelOptions(
        keepAlive: const ClientKeepAliveOptions(
          pingInterval: Duration(seconds: 25),
          timeout: Duration(seconds: 10),
          permitWithoutCalls: true,
        ),
        connectionTimeout: const Duration(seconds: 15),
        credentials: ChannelCredentials.secure(
          // Certyfikat serwera jest samopodpisany — przyjmujemy go WYŁĄCZNIE, gdy
          // odcisk zgadza się z tym z linku parowania.
          onBadCertificate: (X509Certificate cert, String host) {
            final actual = sha256.convert(cert.der).toString();
            if (actual == pairing.certFingerprint) return true;
            self.pinningFailure = CertificateMismatchException(pairing.certFingerprint, actual);
            return false;
          },
        ),
      ),
    );
    final client = HostAgentClient(channel, options: CallOptions(metadata: {'device-id': pairing.deviceId}));
    return self = ServerClient._(channel, client, pairing);
  }

  CallOptions _auth(String method, GeneratedMessage request, {Duration? timeout}) {
    final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
    final nonce = generateNonceHex();
    return CallOptions(
      timeout: timeout,
      metadata: {
        authTimestampMetadataKey: timestamp,
        authNonceMetadataKey: nonce,
        authHmacMetadataKey: computeRequestHmac(
          pairingSecret: pairing.secret,
          method: method,
          payload: request.writeToBuffer(),
          timestampUnixMs: timestamp,
          nonceHex: nonce,
        ),
      },
    );
  }

  static const _short = Duration(seconds: 20);

  /// Co ile wymieniamy sekret (i od razu po parowaniu — kod z linku jest jednorazowy).
  static const secretRotationInterval = Duration(days: 30);

  /// Wymiana sekretu, gdy czas. Nowy zapisujemy przed użyciem; serwer przełącza się
  /// przy pierwszym żądaniu nim podpisanym, więc zerwane połączenie niczego nie psuje.
  Future<void> rotateSecretIfDue() async {
    final last = pairing.rotatedAt;
    if (last != null && DateTime.now().difference(last) < secretRotationInterval) return;
    final request = Empty();
    final rotation = await _client.rotateSecret(request, options: _auth('RotateSecret', request, timeout: _short));
    pairing
      ..secret = rotation.newSecret
      ..rotatedAt = DateTime.now()
      ..save();
    await ping();
  }

  Future<Pong> ping() {
    final request = Empty();
    return _client.ping(request, options: _auth('Ping', request, timeout: _short));
  }

  Future<ProjectList> listProjects() {
    final request = Empty();
    return _client.listProjects(request, options: _auth('ListProjects', request, timeout: _short));
  }

  ResponseStream<BuildEvent> startBuild(BuildRequest request) => _client.startBuild(request, options: _auth('StartBuild', request));

  ResponseStream<BuildEvent> getBuildStatus(BuildId request) =>
      _client.getBuildStatus(request, options: _auth('GetBuildStatus', request));

  ResponseStream<Chunk> downloadArtifact(ArtifactRequest request) =>
      _client.downloadArtifact(request, options: _auth('DownloadArtifact', request));

  Future<Ack> cancelBuild(BuildId request) => _client.cancelBuild(request, options: _auth('CancelBuild', request, timeout: _short));

  Future<Project> updateProjectOptions(ProjectOptionsUpdate request) =>
      _client.updateProjectOptions(request, options: _auth('UpdateProjectOptions', request, timeout: _short));

  ResponseStream<DeliveryEvent> watchDeliveries() {
    final request = Empty();
    return _client.watchDeliveries(request, options: _auth('WatchDeliveries', request));
  }

  Future<Ack> ackDelivery(BuildId request) => _client.ackDelivery(request, options: _auth('AckDelivery', request, timeout: _short));

  ResponseStream<PreviewEvent> startPreview(PreviewRequest request) =>
      _client.startPreview(request, options: _auth('StartPreview', request));

  Future<Ack> stopPreview(PreviewRequest request) => _client.stopPreview(request, options: _auth('StopPreview', request, timeout: _short));

  Future<Ack> reportPreviewIssue(PreviewIssue request) =>
      _client.reportPreviewIssue(request, options: _auth('ReportPreviewIssue', request, timeout: const Duration(seconds: 60)));

  /// Zamyka kanał od razu, także z otwartymi strumieniami (dostawy, podgląd).
  Future<void> close() => _channel.terminate();
}
