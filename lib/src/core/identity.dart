import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:basic_utils/basic_utils.dart'
    show CryptoUtils, ECPrivateKey, ECPublicKey, X509Utils;
import 'package:crypto/crypto.dart';

/// Identidade permanente de um dispositivo: um id aleatorio e um certificado
/// TLS auto-assinado. A impressao digital (SHA-256 do certificado em DER) e o
/// que os outros dispositivos fixam depois do emparelhamento.
class Identity {
  Identity({required this.id, required this.certPem, required this.keyPem})
    : fingerprint = fingerprintOfPem(certPem);

  final String id;
  final String certPem;
  final String keyPem;
  final String fingerprint;

  Map<String, dynamic> toJson() => {'id': id, 'cert': certPem, 'key': keyPem};

  static Identity? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final cert = json['cert'];
    final key = json['key'];
    if (id is! String || cert is! String || key is! String) return null;
    try {
      return Identity(id: id, certPem: cert, keyPem: key);
    } on FormatException {
      return null;
    }
  }

  /// Gera chave e certificado noutro isolate para nao bloquear a interface.
  static Future<Identity> generate() => Isolate.run(_generate);

  static Identity _generate() {
    final pair = CryptoUtils.generateEcKeyPair();
    final privateKey = pair.privateKey as ECPrivateKey;
    final publicKey = pair.publicKey as ECPublicKey;
    final csr = X509Utils.generateEccCsrPem(
      {'CN': 'dropwith'},
      privateKey,
      publicKey,
    );
    final cert = X509Utils.generateSelfSignedCertificate(privateKey, csr, 3650);
    return Identity(
      id: randomHex(16),
      certPem: cert,
      keyPem: CryptoUtils.encodeEcPrivateKeyToPem(privateKey),
    );
  }
}

String randomHex(int bytes) {
  final random = Random.secure();
  final out = StringBuffer();
  for (var i = 0; i < bytes; i++) {
    out.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return out.toString();
}

String sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

String fingerprintOfPem(String pem) {
  final body = pem
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty && !line.startsWith('-----'))
      .join();
  return sha256Hex(base64.decode(body));
}
