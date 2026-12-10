import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'client.dart';
import 'discovery.dart';
import 'identity.dart';
import 'models.dart';
import 'pairing.dart';
import 'store.dart';

/// Chamado depois de um ficheiro recebido ficar no destino. Pode move-lo para
/// outro sitio (no Android, para a pasta Downloads publica) e devolver a
/// descricao do local final.
typedef SavedHook = Future<String?> Function(File file, String relativeName);

enum PairStatus { started, awaitingUser, accepted, rejected }

/// Pedido de emparelhamento recebido de outro dispositivo.
class IncomingPair {
  IncomingPair._(this.device, this.address, this._commit, this._nonce);

  final DeviceInfo device;
  final InternetAddress address;
  final String _commit;
  final String _nonce;
  final DateTime created = DateTime.now();
  PairStatus status = PairStatus.started;

  /// Codigo de 6 digitos a comparar com o outro ecra.
  String? code;
  String? _token;
}

/// Emparelhamento iniciado por este dispositivo.
class OutgoingPair {
  OutgoingPair._(this.device, this.host, this.code, this._token, this._client);

  final DeviceInfo device;
  final String host;
  final String code;
  final String _token;
  final PeerClient _client;
  bool _cancelled = false;
}

/// Oferta de ficheiros recebida, a espera de aceitar ou recusar.
class IncomingOffer {
  IncomingOffer._(this.transfer);

  final Transfer transfer;
  final Completer<bool> _decision = Completer<bool>();
}

class NodeException implements Exception {
  NodeException(this.code);

  final String code;

  @override
  String toString() => 'NodeException($code)';
}

class _Fail implements Exception {
  _Fail(this.status, this.code, [this.extra = const {}]);

  final int status;
  final String code;
  final Map<String, dynamic> extra;
}

class _Cancelled implements Exception {}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

class _IncomingFile {
  _IncomingFile(this.meta, this.part) {
    _hasher = sha256.startChunkedConversion(_digest);
  }

  final FileMeta meta;
  final File part;
  final _DigestSink _digest = _DigestSink();
  late final ByteConversionSink _hasher;
  int received = 0;
  bool busy = false;

  void hash(List<int> chunk) => _hasher.add(chunk);

  String finishHash() {
    _hasher.close();
    return _digest.value.toString();
  }
}

class _Incoming {
  _Incoming(this.transfer, this.peer, this.dir);

  final Transfer transfer;
  final TrustedPeer peer;
  final Directory dir;
  final Map<String, _IncomingFile> files = {};
  bool cancelled = false;
}

class _Outgoing {
  _Outgoing(this.transfer, this.peer, this.items);

  final Transfer transfer;
  final TrustedPeer peer;
  final List<SendItem> items;
  bool cancelled = false;
  HttpClientRequest? request;
  PeerClient? client;
}

/// Um dispositivo Dropwith: anuncia-se na rede, escuta pedidos HTTPS e envia
/// ficheiros a dispositivos emparelhados. Todos os dispositivos sao iguais
/// (cada um e cliente e servidor), por isso serve Android e desktop.
class DropNode extends ChangeNotifier {
  DropNode({
    required this.store,
    required this.saveDir,
    this.onSaved,
    this.preferredPort = kDefaultPort,
    this.discoveryPort = kDefaultPort,
    this.enableDiscovery = true,
    String? defaultName,
    String? platform,
  }) : _defaultName = defaultName,
       platform = platform ?? Platform.operatingSystem;

  static const defaultPort = kDefaultPort;
  static const offerTimeout = Duration(seconds: 120);
  static const peerExpiry = Duration(seconds: 10);
  static const _stale = Duration(minutes: 2);
  static const _tmpName = '.dropwith-tmp';
  static final _tidPattern = RegExp(r'^[a-z0-9]{8,40}$');
  static final _hex64 = RegExp(r'^[a-f0-9]{64}$');

  final Store store;
  final Directory saveDir;
  final SavedHook? onSaved;
  final int preferredPort;
  final int discoveryPort;
  final bool enableDiscovery;
  final String platform;
  final String? _defaultName;

  late Identity identity;
  String name = 'Dispositivo';
  int port = 0;
  bool started = false;

  /// Motivo pelo qual a descoberta automatica nao arrancou, se for o caso.
  String? discoveryError;

  final List<Transfer> transfers = [];
  final Map<String, SeenPeer> _seen = {};
  final Map<String, IncomingPair> _pairs = {};
  final Map<String, IncomingOffer> _offers = {};
  final Map<String, _Incoming> _incoming = {};
  final Map<String, _Outgoing> _outgoing = {};

  HttpServer? _server;
  Discovery? _discovery;
  StreamSubscription<Announcement>? _discoverySub;
  Timer? _janitor;
  Timer? _notifyTimer;
  bool _disposed = false;

  DeviceInfo get info => DeviceInfo(
    id: identity.id,
    name: name,
    platform: platform,
    port: port,
    fingerprint: identity.fingerprint,
  );

  List<IncomingPair> get pendingPairs =>
      _pairs.values.where((p) => p.status == PairStatus.awaitingUser).toList();

  List<IncomingOffer> get pendingOffers =>
      _offers.values.where((o) => !o._decision.isCompleted).toList();

  List<PeerView> get peers {
    final ids = {...store.trusted.keys, ..._seen.keys};
    final list = <PeerView>[];
    for (final id in ids) {
      final trusted = store.trusted[id];
      final seen = _seen[id];
      final mismatch =
          trusted != null &&
          seen != null &&
          seen.info.fingerprint != trusted.fingerprint;
      final live = mismatch ? null : seen;
      list.add(
        PeerView(
          id: id,
          name: live?.info.name ?? trusted?.name ?? seen!.info.name,
          platform:
              live?.info.platform ?? trusted?.platform ?? seen!.info.platform,
          online: seen != null,
          trusted: trusted != null,
          fingerprintMismatch: mismatch,
          host: live?.address.address ?? trusted?.host,
          port: live?.info.port ?? trusted?.port,
          autoAccept: trusted?.autoAccept ?? false,
        ),
      );
    }
    list.sort((a, b) {
      if (a.online != b.online) return a.online ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return list;
  }

  // --------------------------------------------------------------- arranque

  Future<void> start() async {
    if (started) return;
    await store.load();
    if (store.identity == null) {
      store.identity = await Identity.generate();
      await store.save();
    }
    identity = store.identity!;
    if (store.name == null) {
      // Guarda o nome inicial para que nao mude entre arranques.
      store.name = cleanName(_defaultName ?? Platform.localHostname);
      await store.save();
    }
    name = store.name!;

    await _deleteQuietly(Directory(_join(saveDir.path, [_tmpName])));

    final context = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(identity.certPem))
      ..usePrivateKeyBytes(utf8.encode(identity.keyPem));
    HttpServer server;
    try {
      server = await HttpServer.bindSecure(
        InternetAddress.anyIPv4,
        preferredPort,
        context,
      );
    } on SocketException {
      // Porta ocupada: usa uma livre. A porta real vai no anuncio.
      server = await HttpServer.bindSecure(InternetAddress.anyIPv4, 0, context);
    }
    _server = server;
    port = server.port;
    server.listen(_handle, onError: (_) {});

    if (enableDiscovery) {
      final discovery = Discovery(self: () => info, port: discoveryPort);
      try {
        await discovery.start();
        _discovery = discovery;
        _discoverySub = discovery.events.listen(_onAnnouncement);
      } on SocketException catch (e) {
        discoveryError = e.message;
      }
    }

    _janitor = Timer.periodic(const Duration(seconds: 3), (_) => _cleanup());
    started = true;
    notifyListeners();
  }

  Future<void> stop() async {
    _janitor?.cancel();
    _janitor = null;
    await _discoverySub?.cancel();
    _discoverySub = null;
    await _discovery?.dispose();
    _discovery = null;
    await _server?.close(force: true);
    _server = null;
    for (final out in _outgoing.values) {
      out.cancelled = true;
      out.client?.close();
    }
    for (final offer in _offers.values) {
      if (!offer._decision.isCompleted) offer._decision.complete(false);
    }
    started = false;
  }

  @override
  void dispose() {
    _disposed = true;
    _notifyTimer?.cancel();
    stop();
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Junta varias alteracoes rapidas (progresso) numa so notificacao.
  void _notifySoon() {
    if (_disposed) return;
    _notifyTimer ??= Timer(const Duration(milliseconds: 120), () {
      _notifyTimer = null;
      _notify();
    });
  }

  Future<void> setName(String value) async {
    name = cleanName(value);
    store.name = name;
    await store.save();
    _discovery?.announce();
    _notify();
  }

  /// Tira da lista as transferencias que ja terminaram.
  void clearFinished() {
    transfers.removeWhere((t) => !t.active);
    _notify();
  }

  /// Aceitar sem perguntar os ficheiros de um dispositivo emparelhado.
  Future<void> setAutoAccept(String peerId, bool enabled) async {
    final peer = store.trusted[peerId];
    if (peer == null || peer.autoAccept == enabled) return;
    peer.autoAccept = enabled;
    await store.save();
    _notify();
  }

  Future<void> forget(String peerId) async {
    if (store.trusted.remove(peerId) == null) return;
    await store.save();
    _notify();
  }

  // ------------------------------------------------------------ descoberta

  void _onAnnouncement(Announcement event) {
    final id = event.info.id;
    if (event.bye) {
      final seen = _seen[id];
      if (seen != null && !seen.manual) {
        _seen.remove(id);
        _notify();
      }
      return;
    }
    final known = _seen[id];
    final changed =
        known == null ||
        known.info.name != event.info.name ||
        known.info.port != event.info.port ||
        known.info.fingerprint != event.info.fingerprint ||
        known.address != event.address;
    if (known == null) {
      _seen[id] = SeenPeer(
        info: event.info,
        address: event.address,
        lastSeen: DateTime.now(),
      );
    } else {
      known
        ..info = event.info
        ..address = event.address
        ..lastSeen = DateTime.now();
    }
    if (!changed) return;
    final trusted = store.trusted[id];
    if (trusted != null && trusted.fingerprint == event.info.fingerprint) {
      trusted
        ..name = event.info.name
        ..platform = event.info.platform
        ..host = event.address.address
        ..port = event.info.port;
      store.save();
    }
    _notify();
  }

  /// Adiciona um dispositivo pelo endereco, para redes onde o multicast esta
  /// bloqueado. Devolve o id do dispositivo encontrado.
  Future<String> addByAddress(String host, int port) async {
    final client = PeerClient(host, port);
    try {
      final device = DeviceInfo.fromJson(await client.get('/info'));
      if (device == null || device.fingerprint != client.seenFingerprint) {
        throw NodeException('bad_device');
      }
      if (device.id == identity.id) throw NodeException('self');
      final address =
          InternetAddress.tryParse(host) ??
          (await InternetAddress.lookup(host)).first;
      _seen[device.id] = SeenPeer(
        info: device,
        address: address,
        lastSeen: DateTime.now(),
        manual: true,
      );
      _notify();
      return device.id;
    } finally {
      client.close();
    }
  }

  void _cleanup() {
    final now = DateTime.now();
    var changed = false;
    _seen.removeWhere((_, peer) {
      final gone = !peer.manual && now.difference(peer.lastSeen) > peerExpiry;
      changed |= gone;
      return gone;
    });
    _pairs.removeWhere((_, pair) {
      final gone = now.difference(pair.created) > _stale;
      changed |= gone && pair.status == PairStatus.awaitingUser;
      return gone;
    });
    for (final incoming in _incoming.values.toList()) {
      if (now.difference(incoming.transfer.lastActivity) > _stale) {
        _failIncoming(incoming, 'timeout');
        changed = true;
      }
    }
    if (changed) _notify();
  }

  // --------------------------------------------------------- emparelhamento

  /// Inicia o emparelhamento com o dispositivo em [host]:[port]. O resultado
  /// traz o codigo a comparar; depois chama-se [confirmPairing].
  Future<OutgoingPair> startPairing(String host, int port) async {
    final client = PeerClient(host, port);
    try {
      final nonce = newNonce();
      final reply = await client.post(
        '/pair/start',
        body: {'device': info.toJson(), 'commit': commitmentOf(nonce)},
      );
      final device = DeviceInfo.fromJson(reply['device']);
      final theirNonce = reply['nonce'];
      final seen = client.seenFingerprint;
      if (device == null ||
          theirNonce is! String ||
          !_hex64.hasMatch(theirNonce) ||
          seen == null) {
        throw NodeException('bad_reply');
      }
      // Conta o certificado visto na ligacao, nao o que o JSON afirma.
      if (device.fingerprint != seen) throw NodeException('bad_device');
      client.pin = seen;
      await client.post(
        '/pair/reveal',
        body: {'id': identity.id, 'nonce': nonce},
      );
      final token = sharedToken(
        responderFp: seen,
        initiatorFp: identity.fingerprint,
        responderNonce: theirNonce,
        initiatorNonce: nonce,
      );
      client
        ..selfId = identity.id
        ..token = token;
      return OutgoingPair._(
        device,
        host,
        shortCode(
          responderFp: seen,
          initiatorFp: identity.fingerprint,
          responderNonce: theirNonce,
          initiatorNonce: nonce,
        ),
        token,
        client,
      );
    } catch (_) {
      client.close();
      rethrow;
    }
  }

  /// O utilizador confirmou que o codigo coincide. Espera que o outro lado
  /// confirme tambem e guarda o dispositivo. Devolve false se foi recusado.
  Future<bool> confirmPairing(OutgoingPair pair) async {
    final deadline = DateTime.now().add(_stale);
    try {
      while (!pair._cancelled && DateTime.now().isBefore(deadline)) {
        final reply = await pair._client.get(
          '/pair/status',
          query: {'id': identity.id},
        );
        final status = reply['status'];
        if (status == PairStatus.accepted.name) {
          store.trusted[pair.device.id] = TrustedPeer(
            id: pair.device.id,
            name: pair.device.name,
            platform: pair.device.platform,
            fingerprint: pair.device.fingerprint,
            token: pair._token,
            host: pair.host,
            port: pair.device.port,
          );
          await store.save();
          _notify();
          return true;
        }
        if (status == PairStatus.rejected.name) return false;
        await Future<void>.delayed(const Duration(milliseconds: 700));
      }
      return false;
    } on PeerHttpException {
      return false;
    } finally {
      pair._client.close();
    }
  }

  Future<void> cancelPairing(OutgoingPair pair) async {
    pair._cancelled = true;
    try {
      await pair._client.post(
        '/pair/cancel',
        body: {'id': identity.id},
        timeout: const Duration(seconds: 4),
      );
    } on Exception {
      // O outro lado expira o pedido sozinho.
    } finally {
      pair._client.close();
    }
  }

  Future<void> acceptPair(IncomingPair pair) async {
    if (pair.status != PairStatus.awaitingUser) return;
    pair.status = PairStatus.accepted;
    store.trusted[pair.device.id] = TrustedPeer(
      id: pair.device.id,
      name: pair.device.name,
      platform: pair.device.platform,
      fingerprint: pair.device.fingerprint,
      token: pair._token!,
      host: pair.address.address,
      port: pair.device.port,
    );
    await store.save();
    _notify();
  }

  void rejectPair(IncomingPair pair) {
    if (pair.status != PairStatus.awaitingUser) return;
    pair.status = PairStatus.rejected;
    _notify();
  }

  // ------------------------------------------------------------------ envio

  /// Oferece [items] ao dispositivo emparelhado [peerId] e, se aceitar, envia.
  Transfer sendFiles(String peerId, List<SendItem> items) {
    final peer = store.trusted[peerId];
    if (peer == null) throw NodeException('not_paired');
    if (items.isEmpty) throw NodeException('no_files');
    final files = <FileMeta>[
      for (var i = 0; i < items.length; i++)
        FileMeta(
          id: 'f$i',
          name: sanitizeRelativePath(items[i].name),
          size: items[i].source.size,
        ),
    ];
    final transfer = Transfer(
      tid: randomHex(8),
      peerId: peerId,
      peerName: peer.name,
      outgoing: true,
      files: files,
    );
    final out = _Outgoing(transfer, peer, items);
    _outgoing[transfer.tid] = out;
    transfers.insert(0, transfer);
    _notify();
    unawaited(_runSend(out));
    return transfer;
  }

  ({String host, int port}) _endpoint(TrustedPeer peer) {
    final seen = _seen[peer.id];
    if (seen != null && seen.info.fingerprint == peer.fingerprint) {
      return (host: seen.address.address, port: seen.info.port);
    }
    final host = peer.host;
    final port = peer.port;
    if (host == null || port == null) throw NodeException('offline');
    return (host: host, port: port);
  }

  PeerClient _clientFor(TrustedPeer peer) {
    final endpoint = _endpoint(peer);
    return PeerClient(
      endpoint.host,
      endpoint.port,
      pin: peer.fingerprint,
      selfId: identity.id,
      token: peer.token,
    );
  }

  Future<void> _runSend(_Outgoing out) async {
    final transfer = out.transfer;
    PeerClient? client;
    try {
      client = _clientFor(out.peer);
      out.client = client;
      final reply = await client.post(
        '/offer',
        body: {
          'tid': transfer.tid,
          'files': transfer.files.map((f) => f.toJson()).toList(),
        },
        timeout: offerTimeout + const Duration(seconds: 10),
      );
      if (out.cancelled) throw _Cancelled();
      if (reply['accepted'] != true) {
        transfer.state = TransferState.declined;
        return;
      }
      transfer.state = TransferState.transferring;
      _notify();
      final hashes = <String, String>{};
      var base = 0;
      for (var i = 0; i < transfer.files.length; i++) {
        final meta = transfer.files[i];
        hashes[meta.id] = await _sendOne(
          out,
          client,
          meta,
          out.items[i].source,
          base,
        );
        base += meta.size;
      }
      if (out.cancelled) throw _Cancelled();
      await client.post(
        '/finish',
        body: {'tid': transfer.tid, 'hashes': hashes},
        // O destino pode demorar a mover ficheiros grandes para a pasta
        // final (no Android e uma copia).
        timeout: const Duration(minutes: 10),
      );
      transfer.bytesDone = transfer.total;
      transfer.state = TransferState.done;
    } on _Cancelled {
      transfer.state = TransferState.cancelled;
    } catch (e) {
      if (out.cancelled) {
        transfer.state = TransferState.cancelled;
      } else {
        transfer.state = TransferState.failed;
        transfer.error = _errorCode(e);
      }
    } finally {
      client?.close();
      _outgoing.remove(transfer.tid);
      _notify();
    }
  }

  static String _errorCode(Object error) {
    if (error is PeerHttpException) return error.code;
    if (error is NodeException) return error.code;
    if (error is TimeoutException) return 'timeout';
    if (error is HandshakeException) return 'bad_certificate';
    if (error is SocketException || error is HttpException) return 'connection';
    if (error is FileSystemException) return 'file_read';
    return 'other';
  }

  /// Envia um ficheiro, retomando do ponto onde o destino ficou se a ligacao
  /// cair. Devolve o SHA-256 do ficheiro.
  Future<String> _sendOne(
    _Outgoing out,
    PeerClient client,
    FileMeta meta,
    SendSource file,
    int base,
  ) async {
    final transfer = out.transfer;
    final query = {'tid': transfer.tid, 'fid': meta.id};
    var offset = 0;
    var attempt = 0;
    final digest = _DigestSink();
    final hasher = sha256.startChunkedConversion(digest);
    // O hash so e calculado durante o envio se nao houver retomas; com
    // retomas ha bytes repetidos, e o ficheiro e lido outra vez no fim.
    var clean = true;
    while (true) {
      if (out.cancelled) throw _Cancelled();
      transfer.bytesDone = base + offset;
      try {
        final length = meta.size - offset;
        final source = length <= 0
            ? const Stream<List<int>>.empty()
            : file.openRead(offset, meta.size);
        await client.put(
          '/file',
          query: {...query, 'offset': '$offset'},
          length: length < 0 ? 0 : length,
          onRequest: (request) => out.request = request,
          data: source.map((chunk) {
            if (clean) hasher.add(chunk);
            transfer.bytesDone += chunk.length;
            transfer.lastActivity = DateTime.now();
            _notifySoon();
            return chunk;
          }),
        );
        out.request = null;
        if (clean) {
          hasher.close();
          return digest.value.toString();
        }
        return (await sha256.bind(file.openRead(0, meta.size)).first)
            .toString();
      } on FileSystemException {
        rethrow;
      } catch (e) {
        out.request = null;
        if (out.cancelled) throw _Cancelled();
        if (e is PeerHttpException) {
          if (e.code == 'cancelled') throw _Cancelled();
          if (e.code != 'offset' && e.code != 'busy') rethrow;
        }
        if (++attempt > 4) rethrow;
        clean = false;
        await Future<void>.delayed(Duration(seconds: attempt));
        if (out.cancelled) throw _Cancelled();
        try {
          final progress = await client.get('/progress', query: query);
          final received = progress['received'];
          if (received is int && received >= 0 && received <= meta.size) {
            offset = received;
          }
        } on PeerHttpException catch (pe) {
          if (pe.code == 'cancelled') throw _Cancelled();
          rethrow;
        } on Exception {
          // Ainda sem ligacao: a proxima tentativa volta a perguntar.
        }
      }
    }
  }

  // ----------------------------------------------------- accoes do recetor

  void acceptOffer(IncomingOffer offer) {
    if (!offer._decision.isCompleted) offer._decision.complete(true);
  }

  void declineOffer(IncomingOffer offer) {
    if (!offer._decision.isCompleted) offer._decision.complete(false);
  }

  /// Cancela uma transferencia em curso (enviada ou recebida) e avisa o outro
  /// dispositivo.
  void cancelTransfer(Transfer transfer) {
    if (!transfer.active) return;
    final out = _outgoing[transfer.tid];
    final offer = _offers[transfer.tid];
    final incoming = _incoming[transfer.tid];
    TrustedPeer? peer;
    if (out != null) {
      out.cancelled = true;
      out.request?.abort();
      peer = out.peer;
      // Quem faz o POST /cancel abaixo e um cliente novo; este fecha-se para
      // desbloquear um /offer ainda a espera de resposta.
      out.client?.close();
    } else if (offer != null && !offer._decision.isCompleted) {
      offer._decision.complete(false);
      return;
    } else if (incoming != null) {
      peer = incoming.peer;
      _endIncoming(incoming, TransferState.cancelled);
    }
    transfer.state = TransferState.cancelled;
    _notify();
    if (peer != null) unawaited(_tellCancel(peer, transfer.tid));
  }

  Future<void> _tellCancel(TrustedPeer peer, String tid) async {
    PeerClient? client;
    try {
      client = _clientFor(peer);
      await client.post(
        '/cancel',
        body: {'tid': tid},
        timeout: const Duration(seconds: 5),
      );
    } on Exception {
      // O outro lado da pela falta quando a ligacao cair.
    } finally {
      client?.close();
    }
  }

  void _endIncoming(_Incoming incoming, TransferState state, [String? error]) {
    incoming.cancelled = true;
    incoming.transfer
      ..state = state
      ..error = error;
    _incoming.remove(incoming.transfer.tid);
    // Um PUT ainda a escrever liberta o ficheiro pouco depois; no Windows nao
    // se apaga um ficheiro aberto, por isso a limpeza espera um momento.
    Timer(const Duration(seconds: 2), () => _deleteQuietly(incoming.dir));
  }

  void _failIncoming(_Incoming incoming, String error) =>
      _endIncoming(incoming, TransferState.failed, error);

  // --------------------------------------------------------------- servidor

  Future<void> _handle(HttpRequest request) async {
    try {
      final result = await _route(request);
      await _reply(request, 200, result);
    } on _Fail catch (e) {
      await _reply(request, e.status, {'error': e.code, ...e.extra});
    } catch (_) {
      await _reply(request, 500, {'error': 'internal'});
    }
  }

  Future<void> _reply(
    HttpRequest request,
    int status,
    Map<String, dynamic> body,
  ) async {
    try {
      final response = request.response;
      response.statusCode = status;
      response.headers.contentType = ContentType.json;
      // Depois de um erro pode haver corpo por ler: nao reutilizar a ligacao.
      if (status != 200) response.persistentConnection = false;
      response.write(jsonEncode(body));
      await response.close();
    } on Exception {
      // O cliente ja desligou.
    }
  }

  Future<Map<String, dynamic>> _route(HttpRequest request) {
    final route = '${request.method} ${request.uri.path}';
    switch (route) {
      case 'GET /info':
        return Future.value(info.toJson());
      case 'POST /pair/start':
        return _onPairStart(request);
      case 'POST /pair/reveal':
        return _onPairReveal(request);
      case 'GET /pair/status':
        return Future.sync(() => _onPairStatus(request));
      case 'POST /pair/cancel':
        return _onPairCancel(request);
      case 'POST /offer':
        return _onOffer(request);
      case 'PUT /file':
        return _onFile(request);
      case 'GET /progress':
        return Future.sync(() => _onProgress(request));
      case 'POST /finish':
        return _onFinish(request);
      case 'POST /cancel':
        return _onCancel(request);
      default:
        throw _Fail(404, 'not_found');
    }
  }

  Future<Map<String, dynamic>> _readJson(HttpRequest request) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in request) {
      bytes.add(chunk);
      if (bytes.length > 1 << 20) throw _Fail(413, 'too_large');
    }
    try {
      final json = jsonDecode(utf8.decode(bytes.takeBytes()));
      if (json is Map<String, dynamic>) return json;
    } on FormatException {
      // Tratado abaixo.
    }
    throw _Fail(400, 'bad_json');
  }

  /// Identifica o dispositivo emparelhado que fez o pedido.
  TrustedPeer _authenticate(HttpRequest request) {
    final id = request.headers.value('x-dw-id');
    final token = request.headers.value('x-dw-auth');
    final peer = id == null ? null : store.trusted[id];
    if (peer == null ||
        token == null ||
        !constantTimeEquals(peer.token, token)) {
      throw _Fail(401, 'unauthorized');
    }
    return peer;
  }

  Future<Map<String, dynamic>> _onPairStart(HttpRequest request) async {
    final body = await _readJson(request);
    final device = DeviceInfo.fromJson(body['device']);
    final commit = body['commit'];
    if (device == null || commit is! String || !_hex64.hasMatch(commit)) {
      throw _Fail(400, 'bad_request');
    }
    if (device.id == identity.id) throw _Fail(400, 'self');
    final waiting = _pairs.values
        .where(
          (p) => p.status != PairStatus.accepted && p.device.id != device.id,
        )
        .length;
    if (waiting >= 3) throw _Fail(429, 'busy');
    final pair = IncomingPair._(
      device,
      request.connectionInfo!.remoteAddress,
      commit,
      newNonce(),
    );
    _pairs[device.id] = pair;
    _notify();
    return {'device': info.toJson(), 'nonce': pair._nonce};
  }

  Future<Map<String, dynamic>> _onPairReveal(HttpRequest request) async {
    final body = await _readJson(request);
    final id = body['id'];
    final nonce = body['nonce'];
    final pair = id is String ? _pairs[id] : null;
    if (pair == null || pair.status != PairStatus.started || nonce is! String) {
      throw _Fail(404, 'no_pairing');
    }
    if (commitmentOf(nonce) != pair._commit) {
      _pairs.remove(id);
      throw _Fail(403, 'bad_commit');
    }
    pair.code = shortCode(
      responderFp: identity.fingerprint,
      initiatorFp: pair.device.fingerprint,
      responderNonce: pair._nonce,
      initiatorNonce: nonce,
    );
    pair._token = sharedToken(
      responderFp: identity.fingerprint,
      initiatorFp: pair.device.fingerprint,
      responderNonce: pair._nonce,
      initiatorNonce: nonce,
    );
    pair.status = PairStatus.awaitingUser;
    _notify();
    return {'ok': true};
  }

  IncomingPair _pairOf(HttpRequest request, Object? id) {
    final pair = id is String ? _pairs[id] : null;
    final token = request.headers.value('x-dw-auth');
    final expected = pair?._token;
    if (pair == null ||
        expected == null ||
        token == null ||
        !constantTimeEquals(expected, token)) {
      throw _Fail(404, 'no_pairing');
    }
    return pair;
  }

  Map<String, dynamic> _onPairStatus(HttpRequest request) {
    final pair = _pairOf(request, request.uri.queryParameters['id']);
    return {'status': pair.status.name};
  }

  Future<Map<String, dynamic>> _onPairCancel(HttpRequest request) async {
    final body = await _readJson(request);
    final pair = _pairOf(request, body['id']);
    final wasAccepted = pair.status == PairStatus.accepted;
    pair.status = PairStatus.rejected;
    if (wasAccepted && store.trusted[pair.device.id]?.token == pair._token) {
      store.trusted.remove(pair.device.id);
      await store.save();
    }
    _notify();
    return {'ok': true};
  }

  Future<Map<String, dynamic>> _onOffer(HttpRequest request) async {
    final peer = _authenticate(request);
    final body = await _readJson(request);
    final tid = body['tid'];
    final rawFiles = body['files'];
    if (tid is! String ||
        !_tidPattern.hasMatch(tid) ||
        rawFiles is! List ||
        rawFiles.isEmpty ||
        rawFiles.length > 5000) {
      throw _Fail(400, 'bad_request');
    }
    if (transfers.any((t) => t.tid == tid)) throw _Fail(409, 'duplicate');
    if (pendingOffers.length >= 5) throw _Fail(429, 'busy');
    final files = <FileMeta>[];
    final ids = <String>{};
    for (final raw in rawFiles) {
      final meta = FileMeta.fromJson(raw);
      if (meta == null || !ids.add(meta.id)) throw _Fail(400, 'bad_request');
      files.add(
        FileMeta(
          id: meta.id,
          name: sanitizeRelativePath(meta.name),
          size: meta.size,
        ),
      );
    }
    final transfer = Transfer(
      tid: tid,
      peerId: peer.id,
      peerName: peer.name,
      outgoing: false,
      files: files,
    );
    final offer = IncomingOffer._(transfer);
    _offers[tid] = offer;
    transfers.insert(0, transfer);
    // Aceite a partida: nunca chega a ser um pedido pendente.
    if (peer.autoAccept) offer._decision.complete(true);
    _notify();

    final accepted = await offer._decision.future.timeout(
      offerTimeout,
      onTimeout: () => false,
    );
    if (!offer._decision.isCompleted) offer._decision.complete(false);
    _offers.remove(tid);
    if (transfer.state == TransferState.cancelled) {
      _notify();
      return {'accepted': false};
    }
    if (!accepted) {
      transfer.state = TransferState.declined;
      _notify();
      return {'accepted': false};
    }
    final dir = Directory(_join(saveDir.path, [_tmpName, tid]));
    await dir.create(recursive: true);
    final incoming = _Incoming(transfer, peer, dir);
    for (final meta in files) {
      incoming.files[meta.id] = _IncomingFile(
        meta,
        File(_join(dir.path, ['${incoming.files.length}.part'])),
      );
    }
    _incoming[tid] = incoming;
    transfer
      ..state = TransferState.transferring
      ..lastActivity = DateTime.now();
    _notify();
    return {'accepted': true};
  }

  _Incoming _incomingOf(HttpRequest request, Object? tid) {
    final peer = _authenticate(request);
    final incoming = tid is String ? _incoming[tid] : null;
    if (incoming == null || incoming.peer.id != peer.id) {
      final known = transfers.where((t) => t.tid == tid && t.peerId == peer.id);
      if (known.isNotEmpty && known.first.state == TransferState.cancelled) {
        throw _Fail(409, 'cancelled');
      }
      throw _Fail(404, 'no_transfer');
    }
    return incoming;
  }

  Future<Map<String, dynamic>> _onFile(HttpRequest request) async {
    final query = request.uri.queryParameters;
    final incoming = _incomingOf(request, query['tid']);
    final file = incoming.files[query['fid']];
    final offset = int.tryParse(query['offset'] ?? '');
    if (file == null || offset == null) throw _Fail(400, 'bad_request');
    if (file.busy) throw _Fail(409, 'busy');
    if (offset != file.received) {
      throw _Fail(409, 'offset', {'received': file.received});
    }
    file.busy = true;
    final transfer = incoming.transfer;
    RandomAccessFile? output;
    try {
      output = await file.part.open(mode: FileMode.append);
      await for (final chunk in request) {
        if (incoming.cancelled) throw _Fail(409, 'cancelled');
        if (file.received + chunk.length > file.meta.size) {
          _failIncoming(incoming, 'too_much');
          _notify();
          throw _Fail(413, 'too_much');
        }
        // Escrever antes de ler mais: o disco trava a rede, nao a memoria.
        await output.writeFrom(chunk);
        file.hash(chunk);
        file.received += chunk.length;
        transfer.bytesDone += chunk.length;
        transfer.lastActivity = DateTime.now();
        _notifySoon();
      }
    } on FileSystemException {
      _failIncoming(incoming, 'storage');
      _notify();
      throw _Fail(507, 'storage');
    } finally {
      try {
        await output?.close();
      } on FileSystemException {
        // Nada a fazer.
      }
      file.busy = false;
    }
    if (incoming.cancelled) throw _Fail(409, 'cancelled');
    return {'received': file.received};
  }

  Map<String, dynamic> _onProgress(HttpRequest request) {
    final query = request.uri.queryParameters;
    final incoming = _incomingOf(request, query['tid']);
    final file = incoming.files[query['fid']];
    if (file == null) throw _Fail(400, 'bad_request');
    incoming.transfer.lastActivity = DateTime.now();
    return {'received': file.received};
  }

  Future<Map<String, dynamic>> _onFinish(HttpRequest request) async {
    // O corpo so pode ser lido uma vez, por isso autentica-se primeiro.
    _authenticate(request);
    final body = await _readJson(request);
    final incoming = _incomingOf(request, body['tid']);
    final hashes = body['hashes'];
    if (hashes is! Map) throw _Fail(400, 'bad_request');
    final transfer = incoming.transfer;
    for (final file in incoming.files.values) {
      if (file.busy || file.received != file.meta.size) {
        throw _Fail(409, 'incomplete');
      }
    }
    for (final file in incoming.files.values) {
      if (file.finishHash() != hashes[file.meta.id]) {
        _failIncoming(incoming, 'hash_mismatch');
        _notify();
        throw _Fail(422, 'hash_mismatch');
      }
    }
    try {
      for (final file in incoming.files.values) {
        // Ficheiros vazios nunca chegaram a ser criados pelo PUT.
        if (!await file.part.exists()) await file.part.create(recursive: true);
        final target = await _uniqueTarget(file.meta.name);
        await target.parent.create(recursive: true);
        final saved = await file.part.rename(target.path);
        String? location;
        try {
          location = await onSaved?.call(saved, file.meta.name);
        } on Exception {
          // Fica no destino local.
        }
        transfer.saved.add(location ?? saved.path);
      }
    } on FileSystemException {
      _failIncoming(incoming, 'storage');
      _notify();
      throw _Fail(507, 'storage');
    }
    transfer.bytesDone = transfer.total;
    _endIncoming(incoming, TransferState.done);
    _notify();
    return {'ok': true};
  }

  Future<Map<String, dynamic>> _onCancel(HttpRequest request) async {
    final peer = _authenticate(request);
    final body = await _readJson(request);
    final tid = body['tid'];
    if (tid is! String) throw _Fail(400, 'bad_request');
    final out = _outgoing[tid];
    final offer = _offers[tid];
    final incoming = _incoming[tid];
    if (out != null && out.peer.id == peer.id) {
      out.cancelled = true;
      out.request?.abort();
      out.client?.close();
      out.transfer.state = TransferState.cancelled;
    } else if (offer != null && offer.transfer.peerId == peer.id) {
      offer.transfer.state = TransferState.cancelled;
      if (!offer._decision.isCompleted) offer._decision.complete(false);
    } else if (incoming != null && incoming.peer.id == peer.id) {
      _endIncoming(incoming, TransferState.cancelled);
    }
    _notify();
    return {'ok': true};
  }

  // ---------------------------------------------------------------- ficheiros

  static String _join(String base, List<String> parts) =>
      [base, ...parts].join(Platform.pathSeparator);

  /// Destino final que nao substitui nada: "nome (1).ext" se ja existir.
  Future<File> _uniqueTarget(String relativeName) async {
    final parts = relativeName.split('/');
    final fileName = parts.removeLast();
    final dir = _join(saveDir.path, parts);
    final dot = fileName.lastIndexOf('.');
    final stem = dot > 0 ? fileName.substring(0, dot) : fileName;
    final ext = dot > 0 ? fileName.substring(dot) : '';
    var candidate = File(_join(dir, [fileName]));
    for (var n = 1; await candidate.exists(); n++) {
      candidate = File(_join(dir, ['$stem ($n)$ext']));
    }
    return candidate;
  }

  static Future<void> _deleteQuietly(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // Fica para a limpeza do proximo arranque.
    }
  }
}
