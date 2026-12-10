import 'dart:io';

import 'package:flutter/services.dart';

/// Ficheiro que chegou pelo menu "Partilhar" do Android, ja copiado para a
/// cache. [batch] e a pasta da copia, a apagar depois do envio.
typedef SharedFile = ({String path, String name, String batch});

/// Funcoes nativas do Android (ver android/.../DropwithEngine.kt). Nas outras
/// plataformas nao fazem nada.
abstract final class PlatformBridge {
  static const _channel = MethodChannel('dropwith/platform');

  static bool get isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  /// Chamadas do lado nativo: botoes das notificacoes, partilhas, "Sair".
  static void setHandler(Future<Object?> Function(MethodCall call) handler) {
    if (!Platform.isAndroid) return;
    _channel.setMethodCallHandler(handler);
  }

  static Future<T?> _call<T>(String method, [Object? arguments]) async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Permite receber os anuncios multicast. Sem o lock a descoberta pode
  /// falhar; adicionar por endereco funciona na mesma.
  static Future<void> acquireMulticastLock() => _call('acquireMulticastLock');

  static Future<String?> deviceName() => _call<String>('deviceName');

  /// Move um ficheiro recebido para Downloads/Dropwith. Devolve a descricao
  /// do local, ou null se o ficheiro ficou onde estava.
  static Future<String?> saveToDownloads(File file, String relativeName) async {
    if (!Platform.isAndroid) return null;
    return _channel.invokeMethod<String>('saveToDownloads', {
      'path': file.path,
      'name': relativeName,
    });
  }

  /// Se a app continua a receber com a janela fechada.
  static Future<bool> getBackground() async =>
      await _call<bool>('getBackground') ?? false;

  static Future<void> setBackground(bool enabled) =>
      _call('setBackground', {'enabled': enabled});

  /// Liga o servico de segundo plano se a preferencia o pedir.
  static Future<void> applyBackground() => _call('applyBackground');

  static Future<void> requestNotifications() => _call('requestNotifications');

  /// Mantem o processador acordado enquanto ha transferencias em curso.
  static Future<void> setBusy(bool busy) => _call('setBusy', {'busy': busy});

  /// Notificacao de oferta com os botoes Aceitar e Recusar.
  static Future<void> notifyOffer({
    required int id,
    required String tid,
    required String title,
    required String text,
  }) => _call('notifyOffer', {
    'id': id,
    'tid': tid,
    'title': title,
    'text': text,
  });

  static Future<void> notifyInfo({
    required int id,
    required String title,
    required String text,
    bool urgent = false,
    List<String> open = const [],
  }) => _call('notifyInfo', {
    'id': id,
    'title': title,
    'text': text,
    'urgent': urgent,
    'open': open,
  });

  /// Barra de progresso do sistema para uma transferencia em segundo plano.
  static Future<void> notifyProgress({
    required int id,
    required String title,
    required String text,
    required int percent,
  }) => _call('notifyProgress', {
    'id': id,
    'title': title,
    'text': text,
    'percent': percent,
  });

  /// Abre um ficheiro recebido (ou a pasta, se forem varios) nas apps do
  /// sistema. [paths] sao os locais devolvidos por [saveToDownloads].
  static Future<bool> openReceived(List<String> paths) async =>
      await _call<bool>('openReceived', {'paths': paths}) ?? false;

  static Future<bool> openNotificationSettings() async =>
      await _call<bool>('openNotificationSettings') ?? false;

  static Future<void> cancelNotification(int id) =>
      _call('cancelNotification', {'id': id});

  /// Ficheiros partilhados por outras apps que ainda nao foram entregues.
  static Future<List<SharedFile>> takeShared() async {
    final raw = await _call<List<Object?>>('takeShared') ?? const [];
    return [
      for (final item in raw)
        if (item is Map)
          (
            path: '${item['path'] ?? ''}',
            name: '${item['name'] ?? ''}',
            batch: '${item['batch'] ?? ''}',
          ),
    ];
  }

  /// Copia a pasta escolhida no selector do sistema ([tree], um URI de
  /// conteudo) para dentro de [dest], com as subpastas. Devolve o caminho da
  /// copia, ou null se a pasta nao pode ser lida.
  static Future<String?> copyFolder(Uri tree, Directory dest) =>
      _call<String>('copyFolder', {'uri': '$tree', 'dest': dest.path});

  /// Abre uma ligacao no navegador. Falso se nao foi possivel.
  static Future<bool> openUrl(String url) async =>
      await _call<bool>('openUrl', {'url': url}) ?? false;
}
