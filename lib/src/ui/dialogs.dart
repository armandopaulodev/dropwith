import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/discovery.dart';
import '../core/models.dart';
import '../core/node.dart';
import 'format.dart';

/// Codigo de emparelhamento em destaque, em dois grupos de tres digitos.
class _CodeView extends StatelessWidget {
  const _CodeView(this.code);

  final String code;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      alignment: Alignment.center,
      child: Text(
        '${code.substring(0, 3)} ${code.substring(3)}',
        style: theme.textTheme.displaySmall?.copyWith(
          fontFeatures: const [FontFeature.tabularFigures()],
          letterSpacing: 4,
        ),
      ),
    );
  }
}

const _compareNote =
    'Confirme apenas se o mesmo código aparece no outro dispositivo. '
    'Dispositivos emparelhados podem enviar-lhe ficheiros.';

/// Outro dispositivo pediu para emparelhar com este.
class IncomingPairDialog extends StatefulWidget {
  const IncomingPairDialog({super.key, required this.node, required this.pair});

  final DropNode node;
  final IncomingPair pair;

  @override
  State<IncomingPairDialog> createState() => _IncomingPairDialogState();
}

class _IncomingPairDialogState extends State<IncomingPairDialog> {
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    widget.node.addListener(_check);
  }

  @override
  void dispose() {
    widget.node.removeListener(_check);
    super.dispose();
  }

  /// Fecha sozinho se o pedido expirou ou foi cancelado no outro lado.
  void _check() {
    if (_closed || !mounted) return;
    if (!widget.node.pendingPairs.contains(widget.pair)) _close();
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final pair = widget.pair;
    return AlertDialog(
      scrollable: true,
      title: Text('${pair.device.name} quer emparelhar'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${platformLabel(pair.device.platform)} · ${pair.address.address}',
          ),
          const SizedBox(height: 16),
          _CodeView(pair.code ?? '000000'),
          const SizedBox(height: 16),
          const Text(_compareNote),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            widget.node.rejectPair(pair);
            _close();
          },
          child: const Text('Não coincide'),
        ),
        FilledButton(
          onPressed: () async {
            await widget.node.acceptPair(pair);
            if (mounted) _close();
          },
          child: const Text('Os códigos coincidem'),
        ),
      ],
    );
  }
}

enum _PairStep { connecting, compare, waiting, failed }

/// Emparelhamento iniciado neste dispositivo. Devolve true se ficou feito.
class OutgoingPairDialog extends StatefulWidget {
  const OutgoingPairDialog({
    super.key,
    required this.node,
    required this.host,
    required this.port,
    required this.name,
  });

  final DropNode node;
  final String host;
  final int port;
  final String name;

  @override
  State<OutgoingPairDialog> createState() => _OutgoingPairDialogState();
}

class _OutgoingPairDialogState extends State<OutgoingPairDialog> {
  _PairStep _step = _PairStep.connecting;
  OutgoingPair? _pair;
  String _failure = '';

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final pair = await widget.node.startPairing(widget.host, widget.port);
      if (!mounted) {
        widget.node.cancelPairing(pair);
        return;
      }
      setState(() {
        _pair = pair;
        _step = _PairStep.compare;
      });
    } on Exception {
      if (!mounted) return;
      setState(() {
        _step = _PairStep.failed;
        _failure =
            'Não foi possível ligar a ${widget.name}. Confirme que está na '
            'mesma rede e com o DropWith aberto.';
      });
    }
  }

  Future<void> _confirm() async {
    setState(() => _step = _PairStep.waiting);
    final ok = await widget.node.confirmPairing(_pair!);
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _step = _PairStep.failed;
        _failure = 'O emparelhamento não foi confirmado em ${widget.name}.';
      });
    }
  }

  void _cancel() {
    final pair = _pair;
    if (pair != null && _step != _PairStep.failed) {
      widget.node.cancelPairing(pair);
    }
    Navigator.of(context).pop(false);
  }

  @override
  Widget build(BuildContext context) {
    final Widget content = switch (_step) {
      _PairStep.connecting => const _Busy('A ligar…'),
      _PairStep.compare => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _CodeView(_pair!.code),
          const SizedBox(height: 16),
          const Text(_compareNote),
        ],
      ),
      _PairStep.waiting => _Busy('Confirme também em ${widget.name}…'),
      _PairStep.failed => Text(_failure),
    };
    return PopScope(
      canPop: false,
      child: AlertDialog(
        scrollable: true,
        title: Text('Emparelhar com ${widget.name}'),
        content: content,
        actions: [
          TextButton(
            onPressed: _cancel,
            child: Text(_step == _PairStep.failed ? 'Fechar' : 'Cancelar'),
          ),
          if (_step == _PairStep.compare)
            FilledButton(
              onPressed: _confirm,
              child: const Text('Os códigos coincidem'),
            ),
        ],
      ),
    );
  }
}

class _Busy extends StatelessWidget {
  const _Busy(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      const SizedBox.square(
        dimension: 20,
        child: CircularProgressIndicator(strokeWidth: 2.5),
      ),
      const SizedBox(width: 16),
      Expanded(child: Text(label)),
    ],
  );
}

/// Um dispositivo emparelhado quer enviar ficheiros.
class IncomingOfferDialog extends StatefulWidget {
  const IncomingOfferDialog({
    super.key,
    required this.node,
    required this.offer,
  });

  final DropNode node;
  final IncomingOffer offer;

  @override
  State<IncomingOfferDialog> createState() => _IncomingOfferDialogState();
}

class _IncomingOfferDialogState extends State<IncomingOfferDialog> {
  bool _closed = false;
  bool _always = false;

  @override
  void initState() {
    super.initState();
    widget.node.addListener(_check);
  }

  @override
  void dispose() {
    widget.node.removeListener(_check);
    super.dispose();
  }

  void _check() {
    if (_closed || !mounted) return;
    if (!widget.node.pendingOffers.contains(widget.offer)) _close();
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final transfer = widget.offer.transfer;
    final shown = transfer.files.take(6).toList();
    final hidden = transfer.files.length - shown.length;
    final muted = Theme.of(context).textTheme.bodySmall;
    return AlertDialog(
      scrollable: true,
      title: Text('${transfer.peerName} quer enviar ficheiros'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${transfer.files.length == 1 ? '1 ficheiro' : '${transfer.files.length} ficheiros'}'
            ' · ${formatSize(transfer.total)}',
          ),
          const SizedBox(height: 12),
          for (final file in shown)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(file.name, overflow: TextOverflow.ellipsis),
                  ),
                  const SizedBox(width: 12),
                  Text(formatSize(file.size), style: muted),
                ],
              ),
            ),
          if (hidden > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('e mais $hidden', style: muted),
            ),
          const SizedBox(height: 8),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            dense: true,
            value: _always,
            onChanged: (value) => setState(() => _always = value ?? false),
            title: const Text('Aceitar automaticamente deste dispositivo'),
            subtitle: Text(
              'Os próximos envios de ${transfer.peerName} entram sem '
              'perguntar. Pode desligar no menu do dispositivo.',
              style: muted,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            widget.node.declineOffer(widget.offer);
            _close();
          },
          child: const Text('Recusar'),
        ),
        FilledButton(
          onPressed: () {
            if (_always) {
              widget.node.setAutoAccept(widget.offer.transfer.peerId, true);
            }
            widget.node.acceptOffer(widget.offer);
            _close();
          },
          child: const Text('Aceitar'),
        ),
      ],
    );
  }
}

/// Pede um endereco "ip" ou "ip:porta". Devolve (host, porta) ou null.
class AddressDialog extends StatefulWidget {
  const AddressDialog({super.key, required this.ownAddresses});

  /// Enderecos deste dispositivo, para o utilizador os ditar ao outro lado.
  final List<String> ownAddresses;

  @override
  State<AddressDialog> createState() => _AddressDialogState();
}

class _AddressDialogState extends State<AddressDialog> {
  final _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final parsed = parseAddress(_controller.text);
    if (parsed == null) {
      setState(() => _error = 'Escreva um endereço como 192.168.1.20');
      return;
    }
    Navigator.of(context).pop(parsed);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('Adicionar por endereço'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Use quando o dispositivo não aparece sozinho na lista. O endereço '
            'está no separador Definições do DropWith do outro dispositivo.',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: 'Endereço do outro dispositivo',
              hintText: '192.168.1.20',
              errorText: _error,
              border: const OutlineInputBorder(),
            ),
            onSubmitted: (_) => _submit(),
          ),
          if (widget.ownAddresses.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              'Este dispositivo: ${widget.ownAddresses.join(', ')}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Procurar')),
      ],
    );
  }
}

/// Aceita "host" ou "host:porta"; sem porta usa a porta por omissao.
({String host, int port})? parseAddress(String input) {
  final text = input.trim();
  final match = RegExp(r'^([A-Za-z0-9.\-]+)(?::(\d{1,5}))?$').firstMatch(text);
  if (match == null) return null;
  final port = match.group(2) == null
      ? kDefaultPort
      : int.parse(match.group(2)!);
  if (port < 1 || port > 65535) return null;
  return (host: match.group(1)!, port: port);
}

/// Pede um novo nome para este dispositivo. Devolve o nome ou null.
class RenameDialog extends StatefulWidget {
  const RenameDialog({super.key, required this.current});

  final String current;

  @override
  State<RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<RenameDialog> {
  late final _controller = TextEditingController(text: widget.current);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _controller.text.trim();
    Navigator.of(context).pop(name.isEmpty ? null : name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('Nome deste dispositivo'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: 40,
        inputFormatters: [LengthLimitingTextInputFormatter(40)],
        decoration: const InputDecoration(
          helperText: 'É assim que os outros dispositivos o veem.',
          border: OutlineInputBorder(),
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Guardar')),
      ],
    );
  }
}

/// Escolha do dispositivo que recebe os ficheiros vindos do menu "Partilhar".
/// Devolve o id do dispositivo, ou null se for cancelado.
class ShareTargetDialog extends StatelessWidget {
  const ShareTargetDialog({super.key, required this.node, required this.items});

  final DropNode node;
  final List<SendItem> items;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final what = items.length == 1
        ? items.single.name
        : '${items.length} ficheiros';
    return AlertDialog(
      scrollable: true,
      title: const Text('Enviar para…'),
      contentPadding: const EdgeInsets.fromLTRB(0, 12, 0, 0),
      content: ListenableBuilder(
        listenable: node,
        builder: (context, _) {
          final peers = node.peers.where((p) => p.trusted).toList();
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  what,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              if (peers.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                  child: Text(
                    'Ainda não há dispositivos emparelhados. Emparelhe um '
                    'dispositivo no DropWith e tente de novo.',
                  ),
                ),
              for (final peer in peers)
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                  enabled: peer.online && !peer.fingerprintMismatch,
                  leading: Icon(platformIcon(peer.platform)),
                  title: Text(
                    peer.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    peer.fingerprintMismatch
                        ? 'Identidade diferente da emparelhada'
                        : peer.online
                        ? 'Disponível'
                        : 'Fora da rede',
                  ),
                  onTap: () => Navigator.of(context).pop(peer.id),
                ),
            ],
          );
        },
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
      ],
    );
  }
}
