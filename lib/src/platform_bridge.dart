import 'dart:io';

import 'package:flutter/services.dart';

/// Funcoes nativas do Android (ver MainActivity.kt). Nas outras plataformas
/// nao fazem nada.
abstract final class PlatformBridge {
  static const _channel = MethodChannel('dropwith/platform');

  static bool get isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  /// Permite receber os anuncios multicast enquanto a app esta aberta.
  static Future<void> acquireMulticastLock() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('acquireMulticastLock');
    } on PlatformException {
      // Sem o lock a descoberta pode falhar; adicionar por endereco funciona.
    }
  }

  static Future<String?> deviceName() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('deviceName');
    } on PlatformException {
      return null;
    }
  }

  /// Move um ficheiro recebido para Downloads/Dropwith. Devolve a descricao
  /// do local, ou null se o ficheiro ficou onde estava.
  static Future<String?> saveToDownloads(File file, String relativeName) async {
    if (!Platform.isAndroid) return null;
    return _channel.invokeMethod<String>('saveToDownloads', {
      'path': file.path,
      'name': relativeName,
    });
  }
}
