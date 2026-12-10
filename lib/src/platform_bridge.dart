import 'dart:io';

import 'package:flutter/services.dart';

import 'core/models.dart';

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

  /// Ficheiros de uma pasta escolhida no selector do sistema ([tree], um
  /// URI de conteudo), com as subpastas. Sao lidos directamente da origem
  /// durante o envio. Null se a pasta nao pode ser lida.
  static Future<List<SendItem>?> listFolder(Uri tree) async {
    final raw = await _call<List<Object?>>('listFolder', {'uri': '$tree'});
    if (raw == null) return null;
    final items = [
      for (final entry in raw)
        if (entry case {
          'uri': final String uri,
          'name': final String name,
          'size': final int size,
        })
          SendItem.from(ContentSource(uri, size), name),
    ];
    items.sort((a, b) => a.name.compareTo(b.name));
    return items;
  }

  /// Abre uma ligacao no navegador. Falso se nao foi possivel.
  static Future<bool> openUrl(String url) async =>
      await _call<bool>('openUrl', {'url': url}) ?? false;
}

/// Ficheiro do Android acessivel so por URI de conteudo. Os bytes sao pedidos
/// ao lado nativo aos bocados, a medida que o envio avanca.
class ContentSource implements SendSource {
  const ContentSource(this.uri, this.size);

  static const _channel = MethodChannel('dropwith/platform');
  static const _chunk = 1 << 20;

  final String uri;

  @override
  final int size;

  @override
  Stream<List<int>> openRead(int start, int end) async* {
    int? handle;
    try {
      handle = await _channel.invokeMethod<int>('sourceOpen', {
        'uri': uri,
        'offset': start,
      });
      if (handle == null) throw FileSystemException('open failed', uri);
      var left = end - start;
      while (left > 0) {
        final bytes = await _channel.invokeMethod<Uint8List>('sourceRead', {
          'handle': handle,
          'count': left < _chunk ? left : _chunk,
        });
        // O ficheiro encolheu desde que foi listado.
        if (bytes == null || bytes.isEmpty) {
          throw FileSystemException('unexpected end of file', uri);
        }
        left -= bytes.length;
        yield bytes;
      }
    } on PlatformException catch (e) {
      throw FileSystemException(e.message ?? 'read failed', uri);
    } on MissingPluginException {
      throw FileSystemException('read failed', uri);
    } finally {
      if (handle != null) {
        _channel.invokeMethod<void>('sourceClose', {'handle': handle}).ignore();
      }
    }
  }
}
