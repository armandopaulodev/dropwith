import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:path_provider/path_provider.dart';

import '../background.dart';
import '../core/files.dart';
import '../core/models.dart';
import '../core/node.dart';
import '../platform_bridge.dart';
import 'dialogs.dart';
import 'format.dart';
import 'theme.dart';
import 'widgets.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.node, this.background});

  final DropNode node;

  /// So no Android: segundo plano e ficheiros do menu "Partilhar".
  final BackgroundCoordinator? background;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  DropNode get node => widget.node;

  /// So um dialogo de cada vez: os pedidos que chegam esperam pela sua vez.
  bool _dialogOpen = false;
  final Set<Object> _presented = {};
  List<String> _addresses = const [];

  /// Ate a primeira leitura da rede nao se afirma que nao ha ligacao.
  bool _addressesLoaded = false;
  Timer? _addressTimer;
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    node.addListener(_presentRequests);
    // O que ja terminou antes de o ecra abrir nao e novidade.
    _announced.addAll(node.transfers.where((t) => !t.active).map((t) => t.tid));
    node.addListener(_announceReceived);
    widget.background?.shared.addListener(_presentRequests);
    _loadAddresses();
    // A rede muda (Wi-Fi ligado/desligado): o estado mostrado acompanha.
    _addressTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _loadAddresses(),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _presentRequests());
  }

  @override
  void dispose() {
    node.removeListener(_presentRequests);
    node.removeListener(_announceReceived);
    widget.background?.shared.removeListener(_presentRequests);
    _addressTimer?.cancel();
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
      if (!mounted) return;
      if (_addressesLoaded && list.join() == _addresses.join()) return;
      setState(() {
        _addresses = list;
        _addressesLoaded = true;
      });
    } on SocketException {
      // Sem rede: a lista fica vazia.
      if (mounted) {
        setState(() {
          _addresses = const [];
          _addressesLoaded = true;
        });
      }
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
    if (widget.background?.shared.value != null) _presentShared();
  }

  /// Ficheiros vindos do menu "Partilhar": pergunta para quem enviar.
  Future<void> _presentShared() async {
    final background = widget.background!;
    final batch = background.shared.value!;
    if (batch.items.isEmpty) {
      background.discardShared();
      _toast('Não foi possível ler os ficheiros partilhados.');
      return;
    }
    final peerId = await _present<String>(
      (_) => ShareTargetDialog(node: node, items: batch.items),
    );
    if (peerId == null) {
      background.discardShared();
      return;
    }
    try {
      background.sendShared(peerId);
    } on NodeException catch (e) {
      _toast(errorText(e.code));
    } on FileSystemException {
      _toast(errorText('file_read'));
    }
  }

  final Set<String> _announced = {};

  /// Aviso dentro da app quando um ficheiro acaba de chegar (com a app em
  /// segundo plano, o aviso e a notificacao do sistema).
  void _announceReceived() {
    for (final transfer in node.transfers) {
      if (transfer.outgoing || transfer.active) continue;
      if (!_announced.add(transfer.tid)) continue;
      if (transfer.state == TransferState.done) {
        final canOpen = Platform.isAndroid && transfer.saved.isNotEmpty;
        _toast(
          'Recebido de ${transfer.peerName} · ${filesSummary(transfer)}',
          action: canOpen
              ? SnackBarAction(
                  label: transfer.files.length == 1 ? 'Abrir' : 'Abrir pasta',
                  onPressed: () => _openReceived(transfer),
                )
              : null,
        );
      } else if (transfer.state == TransferState.failed) {
        _toast(
          'Falhou a receção de ${transfer.peerName} · '
          '${errorText(transfer.error)}',
        );
      }
    }
  }

  void _toast(String message, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          action: action,
          duration: Duration(seconds: action == null ? 4 : 6),
        ),
      );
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
        'Nenhum dispositivo DropWith respondeu em ${target.host}:${target.port}.',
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
    final copies = _outboxFolders(items);
    try {
      final transfer = node.sendFiles(peer.id, items);
      widget.background?.deleteAfter(transfer, copies);
    } on NodeException catch (e) {
      widget.background?.discard(copies);
      _toast(errorText(e.code));
    } on FileSystemException {
      widget.background?.discard(copies);
      _toast(errorText('file_read'));
    }
  }

  /// Pastas da cache com copias feitas para este envio (so no Android).
  static Set<String> _outboxFolders(List<SendItem> items) {
    final pattern = RegExp(r'^.*/outbox/\d+(?=/)');
    return {
      for (final item in items)
        if (item.file case final file?) ?pattern.stringMatch(file.path),
    };
  }

  Future<void> _pickAndSend(PeerView peer) async {
    final items = await _pickItems();
    if (items != null) _send(peer, items);
  }

  /// "Enviar ficheiros" sem dispositivo indicado: escolhe-se depois, ou vai
  /// para o unico disponivel.
  Future<void> _pickThenChoose({bool folder = false}) async {
    final items = folder ? await _pickFolderItems() : await _pickItems();
    if (items == null || items.isEmpty || !mounted) return;
    final sendable = node.peers.where(_canSend).toList();
    var target = sendable.length == 1 ? sendable.single : null;
    if (target == null) {
      final id = await _present<String>(
        (_) => ShareTargetDialog(node: node, items: items),
      );
      target = node.peers.where((p) => p.id == id).firstOrNull;
    }
    if (target != null) {
      _send(target, items);
      if (mounted) setState(() => _tab = 0);
    } else {
      widget.background?.discard(_outboxFolders(items));
    }
  }

  /// "Enviar ficheiros": ficheiros soltos ou uma pasta inteira.
  Future<void> _chooseWhatToSend() async {
    final folder = await showModalBottomSheet<bool>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(LucideIcons.file),
              title: const Text('Ficheiros'),
              subtitle: const Text('Um ou vários ficheiros'),
              onTap: () => Navigator.of(context).pop(false),
            ),
            ListTile(
              leading: const Icon(LucideIcons.folder),
              title: const Text('Uma pasta'),
              subtitle: const Text('A pasta inteira, com tudo o que contém'),
              onTap: () => Navigator.of(context).pop(true),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (folder == null || !mounted) return;
    await _pickThenChoose(folder: folder);
  }

  static bool _canSend(PeerView peer) =>
      peer.trusted && peer.online && !peer.fingerprintMismatch;

  Future<List<SendItem>?> _pickItems() async {
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty) return null;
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
      return null;
    }
    return items;
  }

  /// Onde ficam os ficheiros recebidos, em texto para o utilizador.
  String get _saveWhere =>
      Platform.isAndroid ? 'Downloads/Dropwith' : node.saveDir.path;

  List<String> get _shownAddresses => [
    for (final a in _addresses)
      node.port == DropNode.defaultPort ? a : '$a:${node.port}',
  ];

  Future<void> _showReceive() async {
    await _loadAddresses();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      builder: (_) => _ReceiveSheet(
        name: node.name,
        addresses: _shownAddresses,
        saveWhere: _saveWhere,
      ),
    );
  }

  /// Escolhe uma pasta e devolve todos os ficheiros que ela contem, com o
  /// caminho relativo (comecando pelo nome da pasta). Null se foi cancelado
  /// ou nao ha nada para enviar.
  Future<List<SendItem>?> _pickFolderItems() async {
    final uri = await FilePicker.pickDirectory();
    if (uri == null || !mounted) return null;
    final List<SendItem>? items;
    if (uri.scheme == 'file') {
      items = await collectSendItems([uri.toFilePath()]);
    } else if (Platform.isAndroid) {
      // O Android so da um URI de conteudo: os ficheiros sao listados agora
      // e lidos directamente da pasta durante o envio.
      items = await _whileBusy(
        'A ler a pasta…',
        () => PlatformBridge.listFolder(uri),
      );
      if (items == null) {
        _toast(errorText('file_read'));
        return null;
      }
    } else {
      return null;
    }
    if (items.isEmpty) {
      _toast('A pasta está vazia.');
      return null;
    }
    return items;
  }

  /// Mostra um aviso que nao se pode fechar enquanto [work] decorre.
  Future<T> _whileBusy<T>(String message, Future<T> Function() work) async {
    final navigator = Navigator.of(context, rootNavigator: true);
    final dialog = _present<void>(
      (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              const SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(width: 16),
              Expanded(child: Text(message)),
            ],
          ),
        ),
      ),
      dismissible: false,
    );
    try {
      return await work();
    } finally {
      navigator.pop();
      await dialog;
    }
  }

  Future<void> _pickFolderAndSend(PeerView peer) async {
    final items = await _pickFolderItems();
    if (items != null) _send(peer, items);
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

  Widget _peerTile(PeerView peer) => _PeerTile(
    key: ValueKey(peer.id),
    peer: peer,
    onPair: () => _pair(peer),
    onSend: () => _pickAndSend(peer),
    onSendFolder: () => _pickFolderAndSend(peer),
    onForget: () => _forget(peer),
    onAutoAccept: () => node.setAutoAccept(peer.id, !peer.autoAccept),
    onDrop: (details) => _dropped(peer, details),
  );

  Widget _transferCard(Transfer transfer) => _TransferCard(
    key: ValueKey(transfer.tid),
    transfer: transfer,
    onCancel: () => node.cancelTransfer(transfer),
    onOpen:
        Platform.isAndroid &&
            !transfer.outgoing &&
            transfer.state == TransferState.done &&
            transfer.saved.isNotEmpty
        ? () => _openReceived(transfer)
        : null,
  );

  /// Abre o ficheiro recebido (ou a pasta, se forem varios).
  Future<void> _openReceived(Transfer transfer) async {
    final opened = await PlatformBridge.openReceived(transfer.saved);
    if (!opened) _toast('Os ficheiros estão em $_saveWhere.');
  }

  List<Widget> _home(BuildContext context) {
    final c = context.dw;
    final peers = node.peers;
    final active = node.transfers.where((t) => t.active).toList();
    final online = !_addressesLoaded || _addresses.isNotEmpty;
    final searching = online && node.discoveryError == null;
    return [
      Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.asset(
              'assets/icon-192.png',
              width: 40,
              height: 40,
              // Nos testes de widgets o recurso pode nao existir.
              errorBuilder: (_, _, _) => const SizedBox(width: 40, height: 40),
            ),
          ),
          const SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Wordmark(),
              Text(
                'DEVICE TO DEVICE',
                style: TextStyle(
                  fontSize: 9.5,
                  letterSpacing: 1.2,
                  color: c.dim,
                ),
              ),
            ],
          ),
        ],
      ),
      const SizedBox(height: 24),
      Text(
        'Drop. Connect. Transfer.',
        style: Theme.of(context).textTheme.headlineSmall,
      ),
      const SizedBox(height: 6),
      StatusLine(
        online ? 'Pronto a transferir · ${node.name}' : 'Sem ligação à rede',
        color: online ? c.success : c.warning,
      ),
      const SizedBox(height: 20),
      IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _ActionCard(
                icon: LucideIcons.send,
                label: 'Enviar ficheiros',
                primary: true,
                onTap: _chooseWhatToSend,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _ActionCard(
                icon: LucideIcons.download,
                label: 'Receber ficheiros',
                onTap: _showReceive,
              ),
            ),
          ],
        ),
      ),
      _SectionTitle(
        'Dispositivos',
        action: TextButton.icon(
          onPressed: _addByAddress,
          icon: const Icon(LucideIcons.plus, size: 16),
          label: const Text('Por endereço'),
        ),
      ),
      if (peers.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 8),
          child: Column(
            children: [
              DiscoveryPulse(active: searching, icon: LucideIcons.radioTower),
              Text(
                searching
                    ? 'À procura de dispositivos…'
                    : 'Nenhum dispositivo encontrado',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 4),
              Text(
                searching
                    ? 'Abra o DropWith noutro dispositivo ligado à mesma rede '
                          'e ele aparece aqui.'
                    : online
                    ? 'A procura automática não está disponível nesta rede. '
                          'Use "Por endereço".'
                    : 'Ligue este dispositivo ao Wi-Fi para encontrar outros.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        )
      else if (node.discoveryError != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: StatusLine(
            'A procura automática não está disponível nesta rede. '
            'Use "Por endereço".',
            color: c.warning,
          ),
        ),
      for (final peer in peers) _peerTile(peer),
      if (active.isNotEmpty) ...[
        const _SectionTitle('Em curso'),
        for (final transfer in active) _transferCard(transfer),
      ],
      const PoweredBy(),
    ];
  }

  List<Widget> _transfersPage(BuildContext context) {
    final transfers = node.transfers;
    return [
      Row(
        children: [
          Expanded(
            child: Text(
              'Transferências',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
          ),
          if (transfers.any((t) => !t.active))
            TextButton(
              onPressed: node.clearFinished,
              child: const Text('Limpar concluídas'),
            ),
        ],
      ),
      const SizedBox(height: 16),
      if (transfers.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 64),
          child: Column(
            children: [
              Icon(
                LucideIcons.arrowLeftRight,
                size: 34,
                color: context.dw.disabled,
              ),
              const SizedBox(height: 12),
              Text(
                'Ainda sem transferências',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 4),
              Text(
                'O que enviar e receber nesta sessão aparece aqui.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      for (final transfer in transfers) _transferCard(transfer),
    ];
  }

  List<Widget> _settingsPage(BuildContext context) {
    final addresses = _shownAddresses;
    return [
      Text('Definições', style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 16),
      Card(
        child: Column(
          children: [
            _SettingRow(
              icon: platformIcon(node.platform),
              label: 'Nome deste dispositivo',
              value: node.name,
              trailing: IconButton(
                tooltip: 'Mudar o nome',
                icon: const Icon(LucideIcons.pencil, size: 18),
                onPressed: _rename,
              ),
            ),
            const Divider(indent: 16, endIndent: 16),
            _SettingRow(
              icon: addresses.isEmpty ? LucideIcons.wifiOff : LucideIcons.wifi,
              label: 'Endereço na rede',
              value: addresses.isEmpty
                  ? 'Sem ligação à rede'
                  : addresses.join('\n'),
            ),
            const Divider(indent: 16, endIndent: 16),
            _SettingRow(
              icon: LucideIcons.folder,
              label: 'Os ficheiros recebidos ficam em',
              value: _saveWhere,
            ),
          ],
        ),
      ),
      if (widget.background case final background?) ...[
        const SizedBox(height: 12),
        Card(
          child: ValueListenableBuilder<bool>(
            valueListenable: background.background,
            builder: (context, enabled, _) => SwitchListTile(
              contentPadding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
              value: enabled,
              onChanged: background.setBackground,
              title: const Text(
                'Receber em segundo plano',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                'Continua a receber com a app fechada, com uma notificação '
                'permanente.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            contentPadding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
            onTap: PlatformBridge.openNotificationSettings,
            title: const Text(
              'Notificações',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              'Som e avisos por cima do ecrã para pedidos e ficheiros '
              'recebidos. Nalguns telemóveis é preciso ligar as '
              '"notificações flutuantes".',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            trailing: Icon(
              LucideIcons.chevronRight,
              size: 18,
              color: context.dw.dim,
            ),
          ),
        ),
      ],
      const SizedBox(height: 24),
      Text(
        'Your files, everywhere.',
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodySmall,
      ),
      const PoweredBy(),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ListenableBuilder(
          listenable: node,
          builder: (context, _) {
            final children = switch (_tab) {
              0 => _home(context),
              1 => _transfersPage(context),
              _ => _settingsPage(context),
            };
            return AnimatedSwitcher(
              duration: context.motion(DwMotion.normal),
              switchInCurve: Curves.easeOut,
              switchOutCurve: Curves.easeIn,
              child: Center(
                key: ValueKey(_tab),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                    children: children,
                  ),
                ),
              ),
            );
          },
        ),
      ),
      bottomNavigationBar: ListenableBuilder(
        listenable: node,
        builder: (context, _) {
          final active = node.transfers.where((t) => t.active).length;
          return NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (tab) {
              setState(() => _tab = tab);
              if (tab == 2) _loadAddresses();
            },
            destinations: [
              const NavigationDestination(
                icon: Icon(LucideIcons.house),
                label: 'Início',
              ),
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: active > 0,
                  label: Text('$active'),
                  backgroundColor: context.dw.primary,
                  textColor: context.dw.onPrimary,
                  child: const Icon(LucideIcons.arrowLeftRight),
                ),
                label: 'Transferências',
              ),
              const NavigationDestination(
                icon: Icon(LucideIcons.settings2),
                label: 'Definições',
              ),
            ],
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
    padding: const EdgeInsets.only(top: 24, bottom: 8),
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

/// Uma das duas accoes principais do ecra inicial.
class _ActionCard extends StatelessWidget {
  const _ActionCard({
    required this.icon,
    required this.label,
    required this.onTap,
    this.primary = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final c = context.dw;
    final foreground = primary ? c.onPrimary : c.text;
    return Material(
      color: primary ? c.primary : c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DwRadius.large),
        side: primary ? BorderSide.none : BorderSide(color: c.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 24, color: primary ? c.onPrimary : c.accent),
              const SizedBox(height: 18),
              Text(
                label,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: foreground,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.icon,
    required this.label,
    required this.value,
    this.trailing,
  });

  final IconData icon;
  final String label;
  final String value;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
    child: Row(
      children: [
        IconBadge(icon),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 2),
              Text(
                value,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  fontFeatures: tabular,
                ),
              ),
            ],
          ),
        ),
        trailing ?? const SizedBox(width: 8),
      ],
    ),
  );
}

/// "Receber ficheiros": este dispositivo recebe sozinho enquanto esta
/// visivel; aqui mostra-se como os outros o encontram.
class _ReceiveSheet extends StatelessWidget {
  const _ReceiveSheet({
    required this.name,
    required this.addresses,
    required this.saveWhere,
  });

  final String name;
  final List<String> addresses;
  final String saveWhere;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final online = addresses.isNotEmpty;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DiscoveryPulse(
              active: online,
              icon: LucideIcons.download,
              size: 112,
            ),
            Text(
              online ? 'Pronto a receber' : 'Sem ligação à rede',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              online
                  ? 'No outro dispositivo, escolha "$name" e envie. '
                        'O pedido aparece aqui para aceitar.'
                  : 'Ligue este dispositivo ao Wi-Fi para poder receber.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
            if (online) ...[
              const SizedBox(height: 16),
              Text(
                addresses.join('  ·  '),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontFeatures: tabular,
                ),
              ),
            ],
            const SizedBox(height: 16),
            Text(
              'Os ficheiros ficam em $saveWhere',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ],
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
    required this.onAutoAccept,
    required this.onDrop,
  });

  final PeerView peer;
  final VoidCallback onAutoAccept;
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

  @override
  Widget build(BuildContext context) {
    final peer = widget.peer;
    final c = context.dw;
    final canSend = peer.trusted && peer.online && !peer.fingerprintMismatch;
    final auto = peer.autoAccept ? ' · Aceita automaticamente' : '';
    final (status, dot) = switch (peer) {
      _ when _hovering => ('Largue para transferir', c.accent),
      PeerView(fingerprintMismatch: true) => (
        'Identidade diferente da emparelhada',
        c.error,
      ),
      PeerView(trusted: true, online: true) => (
        'Emparelhado · Disponível$auto',
        c.success,
      ),
      PeerView(trusted: true) => (
        'Emparelhado · Fora da rede$auto',
        c.disabled,
      ),
      _ => ('${platformLabel(peer.platform)} · Por emparelhar', c.accent),
    };
    final tile = AnimatedContainer(
      duration: context.motion(DwMotion.fast),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
      decoration: BoxDecoration(
        color: _hovering ? c.accentSoft : c.surface,
        borderRadius: BorderRadius.circular(DwRadius.medium),
        border: Border.all(color: _hovering ? c.accent : c.border),
      ),
      child: Row(
        children: [
          IconBadge(
            platformIcon(peer.platform),
            color: peer.online ? c.accent : c.disabled,
            background: peer.online ? c.accentSoft : c.ghost,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Nomes compridos nao podem empurrar os botoes.
                Text(
                  peer.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 3),
                StatusLine(
                  status,
                  color: dot,
                  textColor: peer.fingerprintMismatch ? c.error : null,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (peer.trusted)
            FilledButton(
              onPressed: canSend ? widget.onSend : null,
              child: const Text('Enviar'),
            )
          else
            FilledButton(
              onPressed: peer.online ? widget.onPair : null,
              child: const Text('Emparelhar'),
            ),
          if (peer.trusted)
            PopupMenuButton<VoidCallback>(
              tooltip: 'Mais opções',
              icon: Icon(LucideIcons.ellipsisVertical, size: 18, color: c.dim),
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
                CheckedPopupMenuItem(
                  checked: peer.autoAccept,
                  value: widget.onAutoAccept,
                  child: const Text('Aceitar automaticamente'),
                ),
                PopupMenuItem(
                  value: widget.onForget,
                  child: const Text('Esquecer'),
                ),
              ],
            )
          else
            const SizedBox(width: 8),
        ],
      ),
    );
    if (!PlatformBridge.isDesktop) return Appear(child: tile);
    return Appear(
      child: DropTarget(
        enable: canSend,
        onDragEntered: (_) => setState(() => _hovering = true),
        onDragExited: (_) => setState(() => _hovering = false),
        onDragDone: (details) {
          setState(() => _hovering = false);
          widget.onDrop(details);
        },
        child: tile,
      ),
    );
  }
}

class _TransferCard extends StatefulWidget {
  const _TransferCard({
    super.key,
    required this.transfer,
    required this.onCancel,
    this.onOpen,
  });

  final Transfer transfer;
  final VoidCallback onCancel;

  /// Recebida e guardada: abrir o ficheiro ou a pasta.
  final VoidCallback? onOpen;

  @override
  State<_TransferCard> createState() => _TransferCardState();
}

class _TransferCardState extends State<_TransferCard> {
  // Velocidade medida a partir dos bytes realmente transferidos.
  final _clock = Stopwatch()..start();
  int _sampleBytes = 0;
  double _sampleSeconds = 0;
  double _speed = 0;

  Transfer get transfer => widget.transfer;

  void _measure(int bytes) {
    final now = _clock.elapsedMicroseconds / 1e6;
    final elapsed = now - _sampleSeconds;
    if (elapsed < 0.5) return;
    final current = (bytes - _sampleBytes) / elapsed;
    // Media movel para o valor nao saltar a cada actualizacao.
    _speed = _speed <= 0 ? current : _speed * 0.6 + current * 0.4;
    _sampleBytes = bytes;
    _sampleSeconds = now;
  }

  String get _status {
    final peer = transfer.peerName;
    final out = transfer.outgoing;
    switch (transfer.state) {
      case TransferState.waiting:
        return out
            ? 'À espera de $peer…'
            : 'De $peer · À espera da sua resposta';
      case TransferState.transferring:
        final done = transfer.bytesDone;
        _measure(done);
        final percent = transfer.total == 0
            ? 0
            : (100 * done / transfer.total).floor();
        final speed = _speed > 0 ? ' · ${formatSize(_speed.round())}/s' : '';
        return '${out ? 'A enviar para $peer…' : 'A receber de $peer…'} '
            '${formatSize(done)} de ${formatSize(transfer.total)} · '
            '$percent%$speed';
      case TransferState.done:
        return 'Transferência concluída · '
            '${out ? 'Enviado para $peer' : 'Recebido de $peer'}';
      case TransferState.declined:
        return out ? 'Recusada por $peer' : 'De $peer · Recusada';
      case TransferState.cancelled:
        return 'Transferência cancelada · ${out ? 'Para $peer' : 'De $peer'}';
      case TransferState.failed:
        return 'Transferência falhou · ${errorText(transfer.error)}';
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.dw;
    final (icon, color) = switch (transfer.state) {
      TransferState.done => (LucideIcons.circleCheck, c.success),
      TransferState.failed => (LucideIcons.circleX, c.error),
      TransferState.declined ||
      TransferState.cancelled => (LucideIcons.x, c.disabled),
      _ => (
        transfer.outgoing ? LucideIcons.upload : LucideIcons.download,
        c.accent,
      ),
    };
    return Appear(
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(DwRadius.medium),
          border: Border.all(color: c.border),
        ),
        child: Column(
          children: [
            Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: transfer.active ? c.accentSoft : c.ghost,
                    borderRadius: BorderRadius.circular(DwRadius.medium),
                  ),
                  // O icone de estado troca a crescer (o visto no fim).
                  child: AnimatedSwitcher(
                    duration: context.motion(DwMotion.slow),
                    switchInCurve: Curves.easeOutBack,
                    transitionBuilder: (child, animation) => ScaleTransition(
                      scale: animation,
                      child: FadeTransition(opacity: animation, child: child),
                    ),
                    child: Icon(
                      icon,
                      key: ValueKey(icon),
                      size: 20,
                      color: color,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        filesSummary(transfer),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _status,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontFeatures: tabular,
                          color: transfer.state == TransferState.failed
                              ? c.error
                              : c.dim,
                        ),
                      ),
                    ],
                  ),
                ),
                if (transfer.active)
                  IconButton(
                    tooltip: 'Cancelar',
                    icon: Icon(LucideIcons.x, size: 18, color: c.dim),
                    onPressed: widget.onCancel,
                  )
                else if (widget.onOpen != null)
                  TextButton(
                    onPressed: widget.onOpen,
                    child: Text(
                      transfer.files.length == 1 ? 'Abrir' : 'Abrir pasta',
                    ),
                  )
                else
                  const SizedBox(width: 8),
              ],
            ),
            if (transfer.active)
              Padding(
                padding: const EdgeInsets.only(top: 10, right: 8),
                child: transfer.state == TransferState.waiting
                    ? const LinearProgressIndicator()
                    : TweenAnimationBuilder<double>(
                        tween: Tween(end: transfer.progress),
                        duration: context.motion(DwMotion.normal),
                        builder: (_, value, _) =>
                            LinearProgressIndicator(value: value),
                      ),
              ),
          ],
        ),
      ),
    );
  }
}
