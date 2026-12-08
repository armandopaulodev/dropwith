import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'identity.dart';

/// Emparelhamento por comparacao de codigo curto (como o Bluetooth).
///
/// O iniciador compromete-se com o seu nonce antes de ver o do outro lado, e
/// so depois o revela. O codigo de 6 digitos depende dos dois nonces e das
/// duas impressoes digitais de certificado. Um intermediario teria de
/// adivinhar o codigo a primeira (1 em 1 milhao), porque nao pode escolher os
/// seus valores depois de conhecer os dos outros. Se os codigos coincidem nos
/// dois ecras, o canal TLS e directo e os nonces so sao conhecidos pelos dois
/// dispositivos, pelo que servem para derivar o segredo partilhado.
String newNonce() => randomHex(32);

String commitmentOf(String nonce) =>
    sha256Hex(utf8.encode('dropwith-commit|$nonce'));

String _transcript({
  required String responderFp,
  required String initiatorFp,
  required String responderNonce,
  required String initiatorNonce,
}) => '$responderFp|$initiatorFp|$responderNonce|$initiatorNonce';

/// Codigo de 6 digitos mostrado nos dois dispositivos.
String shortCode({
  required String responderFp,
  required String initiatorFp,
  required String responderNonce,
  required String initiatorNonce,
}) {
  final digest = sha256.convert(
    utf8.encode(
      'dropwith-sas|${_transcript(responderFp: responderFp, initiatorFp: initiatorFp, responderNonce: responderNonce, initiatorNonce: initiatorNonce)}',
    ),
  );
  final b = digest.bytes;
  final value = ((b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]) % 1000000;
  return value.toString().padLeft(6, '0');
}

/// Segredo partilhado que autentica os pedidos entre os dois dispositivos.
String sharedToken({
  required String responderFp,
  required String initiatorFp,
  required String responderNonce,
  required String initiatorNonce,
}) {
  final hmac = Hmac(sha256, utf8.encode('$responderNonce|$initiatorNonce'));
  return hmac
      .convert(
        utf8.encode(
          'dropwith-token|${_transcript(responderFp: responderFp, initiatorFp: initiatorFp, responderNonce: responderNonce, initiatorNonce: initiatorNonce)}',
        ),
      )
      .toString();
}

/// Comparacao em tempo constante, para nao revelar o segredo pelo tempo.
bool constantTimeEquals(String a, String b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return diff == 0;
}
