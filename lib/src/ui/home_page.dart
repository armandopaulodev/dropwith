import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../core/files.dart';
import '../core/models.dart';
import '../core/node.dart';
import '../platform_bridge.dart';
import 'dialogs.dart';
import 'format.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.node});

  final DropNode node;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  DropNode get node => widget.node;

  /// So um dialogo de cada vez: os pedidos que chegam esperam pela sua vez.
  bool _dialogOpen = false;
  final Set<Object> _presented = {};
  List<String> _addresses = const [];

  @override
  void initState() {
    super.initState();
    node.addListener(_presentRequests);
    _loadAddresses();
    WidgetsBinding.instance.addPostFrameCallback((_) => _presentRequests());
  }

  @override
  void dispose() {
    node.removeListener(_presentRequests);
    super.dispose();
  }

  Future<void> _loadAddresses() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );
      final list = [
        for (final interface in interfaces)
          for (final address in interface.addresses)
            if (!address.isLinkLocal) address.address,
      ];
      if (mounted) setState(() => _addresses = list);
    } on SocketException {
      // Sem rede: a lista fica vazia.
    }
  }

  Future<T?> _present<T>(
    WidgetBuilder builder, {
    bool dismissible = true,
  }) async {
    _dialogOpen = true;
    try {
      return await showDialog<T>(
        context: context,
        barrierDismissible: dismissible,
        builder: builder,
      );
    } finally {
      _dialogOpen = false;
      if (mounted) _presentRequests();
    }
  }

  /// Mostra o proximo pedido de emparelhamento ou oferta ainda por tratar.
  void _presentRequests() {
    if (!mounted || _dialogOpen) return;
    for (final pair in node.pendingPairs) {
      if (_presented.add(pair)) {
        _present<void>(
          (_) => IncomingPairDialog(node: node, pair: pair),
          dismissible: false,
        );
        return;
      }
    }
    for (final offer in node.pendingOffers) {
      if (_presented.add(offer)) {
        _present<void>(
          (_) => IncomingOfferDialog(node: node, offer: offer),
          dismissible: false,
        );
        return;
      }
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _rename() async {
    final name = await _present<String>(
      (_) => RenameDialog(current: node.name),
    );
    if (name != null) await node.setName(name);
  }

  Future<void> _addByAddress() async {
    await _loadAddresses();
    if (!mounted) return;
    final target = await _present<({String host, int port})>(
      (_) => AddressDialog(ownAddresses: _addresses),
    );
    if (target == null) return;
    try {
      final id = await node.addByAddress(target.host, target.port);
      final peer = node.peers.firstWhere((p) => p.id == id);
      if (!peer.trusted) await _pair(peer);
    } on NodeException catch (e) {
      _toast(errorText(e.code));
    } on Exception {
      _toast(
        'Nenhum dispositivo Dropwith respondeu em ${target.host}:${target.port}.',
      );
    }
  }

  Future<void> _pair(PeerView peer) async {
    final host = peer.host;
    final port = peer.port;
    if (host == null || port == null) return;
    final done = await _present<bool>(
      (_) => OutgoingPairDialog(
        node: node,
        host: host,
        port: port,
        name: peer.name,
      ),
      dismissible: false,
    );
    if (done == true) _toast('Emparelhado com ${peer.name}.');
  }

  void _send(PeerView peer, List<SendItem> items) {
    if (items.isEmpty) return;
    try {
      node.sendFiles(peer.id, items);
    } on NodeException catch (e) {
      _toast(errorText(e.code));
    } on FileSystemException {
      _toast(errorText('file_read'));
    }
  }

  Future<void> _pickAndSend(PeerView peer) async {
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty) return;
    final items = <SendItem>[];
    Directory? outbox;
    try {
      for (final file in picked) {
        final path = file.path;
        if (path != null) {
          items.add(SendItem(File(path), file.name));
          continue;
        }
        // O Android pode devolver so um URI de conteudo. Para poder retomar
        // um envio e preciso um ficheiro normal: copia para a cache.
        if (outbox == null) {
          _toast('A preparar os ficheiros…');
          outbox = await newOutboxDirectory();
        }
        final copy = File(
          '${outbox.path}/${items.length}_${sanitizeRelativePath(file.name).replaceAll('/', '_')}',
        );
        await file.readAsByteStream().cast<List<int>>().pipe(copy.openWrite());
        items.add(SendItem(copy, file.name));
      }
    } on Exception {
      _toast(errorText('file_read'));
      return;
    }
    _send(peer, items);
  }

  Future<void> _pickFolderAndSend(PeerView peer) async {
    final uri = await FilePicker.pickDirectory();
    if (uri == null || uri.scheme != 'file') return;
    final items = await collectSendItems([uri.toFilePath()]);
    if (items.isEmpty) {
      _toast('A pasta está vazia.');
      return;
    }
    _send(peer, items);
  }

  Future<void> _dropped(PeerView peer, DropDoneDetails details) async {
    final items = await collectSendItems(details.files.map((f) => f.path));
    _send(peer, items);
  }

  Future<void> _forget(PeerView peer) async {
    final ok = await _present<bool>(
      (context) => AlertDialog(
        scrollable: true,
        title: Text('Esquecer ${peer.name}?'),
        content: const Text(
          'Deixa de poder enviar e receber ficheiros deste dispositivo até '
          'emparelhar novamente.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Esquecer'),
          ),
        ],
      ),
    );
    if (ok == true) await node.forget(peer.id);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Dropwith'),
        actions: [
          IconButton(
            tooltip: 'Adicionar por endereço',
            icon: const Icon(Icons.add_link),
            onPressed: _addByAddress,
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: node,
        builder: (context, _) {
          final peers = node.peers;
          final transfers = node.transfers;
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                children: [
                  _SelfCard(
                    node: node,
                    addresses: _addresses,
                    onRename: _rename,
                  ),
                  if (node.discoveryError != null)
                    const _Notice(
                      'A procura automática não está disponível nesta rede. '
                      'Use "Adicionar por endereço".',
                    ),
                  const _SectionTitle('Dispositivos'),
                  if (peers.isEmpty)
                    const _Notice(
                      'Abra o Dropwith noutro dispositivo ligado à mesma rede '
                      'e ele aparece aqui. Se não aparecer, use "Adicionar por '
                      'endereço" no canto superior.',
                    ),
                  for (final peer in peers)
                    _PeerTile(
                      key: ValueKey(peer.id),
                      peer: peer,
                      onPair: () => _pair(peer),
                      onSend: () => _pickAndSend(peer),
                      onSendFolder: PlatformBridge.isDesktop
                          ? () => _pickFolderAndSend(peer)
                          : null,
                      onForget: () => _forget(peer),
                      onDrop: (details) => _dropped(peer, details),
                    ),
                  if (transfers.isNotEmpty) ...[
                    _SectionTitle(
                      'Transferências',
                      action: transfers.any((t) => !t.active)
                          ? TextButton(
                              onPressed: node.clearFinished,
                              child: const Text('Limpar concluídas'),
                            )
                          : null,
                    ),
                    for (final transfer in transfers)
                      _TransferCard(
                        key: ValueKey(transfer.tid),
                        transfer: transfer,
                        onCancel: () => node.cancelTransfer(transfer),
                      ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Pasta temporaria para copias de ficheiros a enviar (so no Android).
Future<Directory> newOutboxDirectory() async {
  final tmp = await getTemporaryDirectory();
  return Directory(
    '${tmp.path}/outbox/${DateTime.now().microsecondsSinceEpoch}',
  ).create(recursive: true);
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title, {this.action});

  final String title;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 24, bottom: 4),
    child: Row(
      children: [
        Expanded(
          child: Text(title, style: Theme.of(context).textTheme.titleMedium),
        ),
        ?action,
      ],
    ),
  );
}

class _Notice extends StatelessWidget {
  const _Notice(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Text(
        text,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _SelfCard extends StatelessWidget {
  const _SelfCard({
    required this.node,
    required this.addresses,
    required this.onRename,
  });

  final DropNode node;
  final List<String> addresses;
  final VoidCallback onRename;

  @override
  Widget build(BuildContext context) {
    final where = addresses.isEmpty
        ? 'Sem ligação de rede'
        : addresses
              .map(
                (a) =>
                    node.port == DropNode.defaultPort ? a : '$a:${node.port}',
              )
              .join(' · ');
    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        leading: Icon(platformIcon(node.platform)),
        title: Text(node.name, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text('Este dispositivo · $where'),
        trailing: IconButton(
          tooltip: 'Mudar o nome',
          icon: const Icon(Icons.edit_outlined),
          onPressed: onRename,
        ),
      ),
    );
  }
}

class _PeerTile extends StatefulWidget {
  const _PeerTile({
    super.key,
    required this.peer,
    required this.onPair,
    required this.onSend,
    required this.onSendFolder,
    required this.onForget,
    required this.onDrop,
  });

  final PeerView peer;
  final VoidCallback onPair;
  final VoidCallback onSend;
  final VoidCallback? onSendFolder;
  final VoidCallback onForget;
  final void Function(DropDoneDetails details) onDrop;

  @override
  State<_PeerTile> createState() => _PeerTileState();
}

class _PeerTileState extends State<_PeerTile> {
  bool _hovering = false;

  String get _status {
    final peer = widget.peer;
    if (peer.fingerprintMismatch) {
      return 'Atenção: identidade diferente da emparelhada';
    }
    if (!peer.trusted) return 'Não emparelhado';
    return peer.online
        ? 'Emparelhado · disponível'
        : 'Emparelhado · fora da rede';
  }

  @override
  Widget build(BuildContext context) {
    final peer = widget.peer;
    final theme = Theme.of(context);
    final canSend = peer.trusted && peer.online && !peer.fingerprintMismatch;
    final tile = Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      color: _hovering ? theme.colorScheme.primaryContainer : null,
      child: ListTile(
        leading: Icon(
          platformIcon(peer.platform),
          color: peer.online ? theme.colorScheme.primary : theme.disabledColor,
        ),
        // Nomes compridos nao podem empurrar os botoes nem esticar o cartao.
        title: Text(peer.name, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          _hovering ? 'Largue para enviar' : _status,
          style: peer.fingerprintMismatch
              ? TextStyle(color: theme.colorScheme.error)
              : null,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (peer.trusted)
              FilledButton.tonal(
                onPressed: canSend ? widget.onSend : null,
                child: const Text('Enviar'),
              )
            else
              OutlinedButton(
                onPressed: peer.online ? widget.onPair : null,
                child: const Text('Emparelhar'),
              ),
            if (peer.trusted)
              PopupMenuButton<VoidCallback>(
                tooltip: 'Mais opções',
                onSelected: (action) => action(),
                itemBuilder: (_) => [
                  if (widget.onSendFolder != null)
                    PopupMenuItem(
                      enabled: canSend,
                      value: widget.onSendFolder,
                      child: const Text('Enviar uma pasta'),
                    ),
                  if (peer.online)
                    PopupMenuItem(
                      value: widget.onPair,
                      child: const Text('Emparelhar novamente'),
                    ),
                  PopupMenuItem(
                    value: widget.onForget,
                    child: const Text('Esquecer'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
    if (!PlatformBridge.isDesktop) return tile;
    return DropTarget(
      enable: canSend,
      onDragEntered: (_) => setState(() => _hovering = true),
      onDragExited: (_) => setState(() => _hovering = false),
      onDragDone: (details) {
        setState(() => _hovering = false);
        widget.onDrop(details);
      },
      child: tile,
    );
  }
}

class _TransferCard extends StatelessWidget {
  const _TransferCard({
    super.key,
    required this.transfer,
    required this.onCancel,
  });

  final Transfer transfer;
  final VoidCallback onCancel;

  String get _title => transfer.outgoing
      ? 'Para ${transfer.peerName}'
      : 'De ${transfer.peerName}';

  String get _status => switch (transfer.state) {
    TransferState.waiting =>
      transfer.outgoing
          ? 'À espera que ${transfer.peerName} aceite…'
          : 'À espera da sua resposta…',
    TransferState.transferring =>
      '${formatSize(transfer.bytesDone)} de ${formatSize(transfer.total)}',
    TransferState.done =>
      transfer.outgoing ? 'Enviado' : 'Recebido em ${_savedWhere()}',
    TransferState.declined =>
      transfer.outgoing ? '${transfer.peerName} recusou.' : 'Recusado',
    TransferState.cancelled => 'Cancelado',
    TransferState.failed => errorText(transfer.error),
  };

  /// Pasta onde ficaram os ficheiros recebidos.
  String _savedWhere() {
    if (transfer.saved.isEmpty) return 'Downloads';
    final first = transfer.saved.first;
    final cut = first.lastIndexOf(RegExp(r'[\\/]'));
    return cut > 0 ? first.substring(0, cut) : first;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final failed = transfer.state == TransferState.failed;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Row(
          children: [
            Icon(
              transfer.outgoing ? Icons.north_east : Icons.south_west,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_title, style: theme.textTheme.titleSmall),
                  Text(
                    filesSummary(transfer),
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                  if (transfer.active) ...[
                    const SizedBox(height: 8),
                    LinearProgressIndicator(
                      value: transfer.state == TransferState.waiting
                          ? null
                          : transfer.progress,
                    ),
                  ],
                  const SizedBox(height: 4),
                  Text(
                    _status,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: failed ? theme.colorScheme.error : null,
                    ),
                  ),
                ],
              ),
            ),
            if (transfer.active)
              IconButton(
                tooltip: 'Cancelar',
                icon: const Icon(Icons.close),
                onPressed: onCancel,
              )
            else
              const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }
}
