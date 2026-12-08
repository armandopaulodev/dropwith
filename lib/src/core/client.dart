import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'identity.dart';

class PeerHttpException implements Exception {
  PeerHttpException(this.status, this.code, [this.body = const {}]);

  final int status;
  final String code;
  final Map<String, dynamic> body;

  @override
  String toString() => 'PeerHttpException($status, $code)';
}

/// Cliente HTTPS para outro dispositivo.
///
/// Nenhuma autoridade de certificacao e aceite: todos os certificados passam
/// por [_checkCertificate], que so aceita a impressao digital fixada em [pin].
/// Sem [pin] (primeiro contacto, antes de emparelhar) aceita o certificado e
/// regista-o em [seenFingerprint].
class PeerClient {
  PeerClient(this.host, this.port, {this.pin, this.selfId, this.token})
    : _http = HttpClient(context: SecurityContext(withTrustedRoots: false)) {
    _http.connectionTimeout = const Duration(seconds: 8);
    _http.badCertificateCallback = _checkCertificate;
  }

  final String host;
  final int port;
  String? pin;
  String? selfId;
  String? token;
  final HttpClient _http;

  /// Impressao digital do certificado apresentado pelo outro lado.
  String? seenFingerprint;

  bool _checkCertificate(X509Certificate cert, String host, int port) {
    final fingerprint = sha256Hex(cert.der);
    seenFingerprint = fingerprint;
    return pin == null || pin == fingerprint;
  }

  Uri _uri(String path, Map<String, String>? query) => Uri(
    scheme: 'https',
    host: host,
    port: port,
    path: path,
    queryParameters: query,
  );

  void _addHeaders(HttpClientRequest request) {
    if (selfId != null) request.headers.set('x-dw-id', selfId!);
    if (token != null) request.headers.set('x-dw-auth', token!);
  }

  Future<Map<String, dynamic>> _decode(HttpClientResponse response) async {
    final text = await utf8.decoder.bind(response).join();
    Map<String, dynamic> body = const {};
    try {
      final json = jsonDecode(text);
      if (json is Map<String, dynamic>) body = json;
    } on FormatException {
      // Corpo invalido: tratado abaixo pelo codigo de estado.
    }
    if (response.statusCode != 200) {
      final code = body['error'];
      throw PeerHttpException(
        response.statusCode,
        code is String ? code : 'http_${response.statusCode}',
        body,
      );
    }
    return body;
  }

  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, String>? query,
    Duration timeout = const Duration(seconds: 15),
  }) => _send('GET', path, query: query, timeout: timeout);

  Future<Map<String, dynamic>> post(
    String path, {
    Map<String, String>? query,
    Object? body,
    Duration timeout = const Duration(seconds: 15),
  }) => _send(
    'POST',
    path,
    query: query,
    body: body ?? const {},
    timeout: timeout,
  );

  Future<Map<String, dynamic>> _send(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    required Duration timeout,
  }) {
    Future<Map<String, dynamic>> run() async {
      final request = await _http.openUrl(method, _uri(path, query));
      _addHeaders(request);
      if (body != null) {
        final bytes = utf8.encode(jsonEncode(body));
        request.headers.contentType = ContentType.json;
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      return _decode(await request.close());
    }

    return run().timeout(timeout);
  }

  /// Envia [length] bytes de [data] como corpo de um PUT. [onRequest] recebe
  /// o pedido para que quem chama o possa abortar (cancelamento).
  Future<Map<String, dynamic>> put(
    String path, {
    required Map<String, String> query,
    required Stream<List<int>> data,
    required int length,
    void Function(HttpClientRequest request)? onRequest,
  }) async {
    final request = await _http.openUrl('PUT', _uri(path, query));
    _addHeaders(request);
    request.headers.contentType = ContentType.binary;
    request.contentLength = length;
    request.bufferOutput = false;
    onRequest?.call(request);
    await request.addStream(data);
    return _decode(await request.close());
  }

  void close() => _http.close(force: true);
}
