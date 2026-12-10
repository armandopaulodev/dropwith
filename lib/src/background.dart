import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'core/models.dart';
import 'core/node.dart';
import 'platform_bridge.dart';
import 'ui/format.dart';

/// Ficheiros vindos do menu "Partilhar", a espera de destino.
class SharedBatch {
  SharedBatch(this.items, this.folders);

  final List<SendItem> items;

  /// Pastas da cache com as copias, a apagar quando ja nao forem precisas.
  final Set<String> folders;
}

/// Liga o dispositivo ao Android quando a janela nao esta a frente:
/// notificacoes para pedidos e ficheiros recebidos, processador acordado
/// durante transferencias, e a entrada de ficheiros pelo menu "Partilhar".
///
/// As funcoes nativas entram pelo construtor para os testes as substituirem.
class BackgroundCoordinator {
  BackgroundCoordinator(
    this.node, {
    this.notifyOffer = PlatformBridge.notifyOffer,
    this.notifyInfo = PlatformBridge.notifyInfo,
    this.notifyProgress = PlatformBridge.notifyProgress,
    this.cancelNotification = PlatformBridge.cancelNotification,
    this.setBusy = PlatformBridge.setBusy,
    this.takeShared = PlatformBridge.takeShared,
    bool Function()? isForeground,
  }) : _isForeground = isForeground ?? _appResumed;

  final DropNode node;
  final Future<void> Function({
    required int id,
    required String tid,
    required String title,
    required String text,
  })
  notifyOffer;
  final Future<void> Function({
    required int id,
    required String title,
    required String text,
    bool urgent,
    List<String> open,
  })
  notifyInfo;
  final Future<void> Function({
    required int id,
    required String title,
    required String text,
    required int percent,
  })
  notifyProgress;
  final Future<void> Function(int id) cancelNotification;
  final Future<void> Function(bool busy) setBusy;
  final Future<List<SharedFile>> Function() takeShared;
  final bool Function() _isForeground;

  /// Ficheiros partilhados por outra app, para o ecra perguntar o destino.
  final ValueNotifier<SharedBatch?> shared = ValueNotifier(null);

  /// Se a app continua a receber com a janela fechada.
  final ValueNotifier<bool> background = ValueNotifier(false);

  /// Pedidos (ofertas e emparelhamentos) com notificacao visivel.
  final Map<Object, int> _requests = {};
  final Set<String> _reported = {};

  /// Transferencias com barra de progresso nas notificacoes.
  final Map<String, ({int id, int percent, DateTime at})> _progress = {};
  final Map<String, Set<String>> _sharedTransfers = {};
  AppLifecycleListener? _lifecycle;
  Timer? _busyRenewal;
  bool _busy = false;
  int _nextId = 100;

  static bool _appResumed() =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  Future<void> start() async {
    PlatformBridge.setHandler(_onNativeCall);
    node.addListener(sync);
    _lifecycle = AppLifecycleListener(onStateChange: (_) => sync());
    background.value = await PlatformBridge.getBackground();
    if (background.value) {
      await PlatformBridge.applyBackground();
      await PlatformBridge.requestNotifications();
    }
    // Transferencias anteriores ao arranque nao sao novidade.
    for (final transfer in node.transfers) {
      if (!transfer.active) _reported.add(transfer.tid);
    }
    sync();
    await loadShared();
  }

  void dispose() {
    node.removeListener(sync);
    _lifecycle?.dispose();
    _busyRenewal?.cancel();
  }

  Future<void> setBackground(bool enabled) async {
    background.value = enabled;
    await PlatformBridge.setBackground(enabled);
    if (enabled) await PlatformBridge.requestNotifications();
  }

  Future<Object?> _onNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'offerAction':
        final args = call.arguments;
        if (args is Map) answerOffer('${args['tid']}', args['accept'] == true);
      case 'shared':
        await loadShared();
      case 'quit':
        await node.stop();
    }
    return null;
  }

  /// Resposta dada num botao da notificacao.
  void answerOffer(String tid, bool accept) {
    for (final offer in node.pendingOffers) {
      if (offer.transfer.tid != tid) continue;
      if (accept) {
        node.acceptOffer(offer);
      } else {
        node.declineOffer(offer);
      }
    }
  }

  Future<void> loadShared() async {
    final files = await takeShared();
    if (files.isEmpty) return;
    final previous = shared.value;
    shared.value = SharedBatch(
      [
        ...?previous?.items,
        for (final file in files)
          if (file.path.isNotEmpty) SendItem(File(file.path), file.name),
      ],
      {...?previous?.folders, for (final file in files) file.batch},
    );
  }

  /// O utilizador escolheu o destino dos ficheiros partilhados.
  Transfer sendShared(String peerId) {
    final batch = shared.value!;
    shared.value = null;
    try {
      final transfer = node.sendFiles(peerId, batch.items);
      _sharedTransfers[transfer.tid] = batch.folders;
      return transfer;
    } catch (_) {
      _deleteFolders(batch.folders);
      rethrow;
    }
  }

  /// Copias temporarias de um envio, a apagar quando ele terminar.
  void deleteAfter(Transfer transfer, Set<String> folders) {
    if (folders.isEmpty) return;
    if (!transfer.active) {
      _deleteFolders(folders);
      return;
    }
    _sharedTransfers[transfer.tid] = {
      ...?_sharedTransfers[transfer.tid],
      ...folders,
    };
  }

  /// Apaga copias temporarias que afinal nao foram enviadas.
  void discard(Set<String> folders) => _deleteFolders(folders);

  void discardShared() {
    final batch = shared.value;
    shared.value = null;
    if (batch != null) _deleteFolders(batch.folders);
  }

  static void _deleteFolders(Iterable<String> folders) {
    for (final folder in folders) {
      if (folder.isEmpty) continue;
      Directory(folder).delete(recursive: true).ignore();
    }
  }

  /// Poe as notificacoes e o estado do sistema de acordo com o dispositivo.
  void sync() {
    final foreground = _isForeground();
    final transfers = node.transfers;

    final busy = transfers.any((t) => t.state == TransferState.transferring);
    if (busy != _busy) {
      _busy = busy;
      setBusy(busy);
      _busyRenewal?.cancel();
      // O lock nativo tem um limite de seguranca; renova-se enquanto durar.
      _busyRenewal = busy
          ? Timer.periodic(const Duration(minutes: 20), (_) => setBusy(true))
          : null;
    }

    final pending = <Object>{...node.pendingOffers, ...node.pendingPairs};
    // Respondido, expirado, ou a janela voltou a frente (onde ha um dialogo).
    _requests.removeWhere((request, id) {
      final gone = foreground || !pending.contains(request);
      if (gone) cancelNotification(id);
      return gone;
    });
    if (!foreground) {
      for (final offer in node.pendingOffers) {
        if (_requests.containsKey(offer)) continue;
        final transfer = offer.transfer;
        notifyOffer(
          id: _requests[offer] = _nextId++,
          tid: transfer.tid,
          title: '${transfer.peerName} quer enviar',
          text: filesSummary(transfer),
        );
      }
      for (final pair in node.pendingPairs) {
        if (_requests.containsKey(pair)) continue;
        notifyInfo(
          id: _requests[pair] = _nextId++,
          title: '${pair.device.name} quer emparelhar',
          text: 'Toque para abrir o DropWith e comparar o código.',
          urgent: true,
        );
      }
    }

    // Barra de progresso do sistema enquanto a janela nao esta a frente.
    final now = DateTime.now();
    for (final transfer in transfers) {
      final shown = _progress[transfer.tid];
      if (foreground || transfer.state != TransferState.transferring) {
        if (shown != null) {
          cancelNotification(shown.id);
          _progress.remove(transfer.tid);
        }
        continue;
      }
      final percent = transfer.total == 0
          ? 0
          : (100 * transfer.bytesDone / transfer.total).floor();
      // O Android limita a frequencia de actualizacoes de uma notificacao.
      if (shown != null &&
          (shown.percent == percent ||
              now.difference(shown.at) < const Duration(milliseconds: 400))) {
        continue;
      }
      final id = shown?.id ?? _nextId++;
      _progress[transfer.tid] = (id: id, percent: percent, at: now);
      notifyProgress(
        id: id,
        title: transfer.outgoing
            ? 'A enviar para ${transfer.peerName}'
            : 'A receber de ${transfer.peerName}',
        text: '${filesSummary(transfer)} · $percent%',
        percent: percent,
      );
    }

    for (final transfer in transfers) {
      if (transfer.active || !_reported.add(transfer.tid)) continue;
      final folders = _sharedTransfers.remove(transfer.tid);
      if (folders != null) _deleteFolders(folders);
      if (foreground || transfer.outgoing) continue;
      if (transfer.state == TransferState.done) {
        notifyInfo(
          id: _nextId++,
          title: 'Recebido de ${transfer.peerName}',
          text: transfer.files.length == 1
              ? '${filesSummary(transfer)} · Toque para abrir'
              : '${filesSummary(transfer)} · Toque para ver em Downloads/Dropwith',
          open: transfer.saved,
        );
      } else if (transfer.state == TransferState.failed) {
        notifyInfo(
          id: _nextId++,
          title: 'Falhou a receção de ${transfer.peerName}',
          text: errorText(transfer.error),
        );
      }
    }
  }
}
