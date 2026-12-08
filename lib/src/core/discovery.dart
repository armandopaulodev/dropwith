import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'models.dart';

const kDiscoveryGroup = '239.255.77.77';
const kDefaultPort = 48321;

class Announcement {
  const Announcement(this.info, this.address, {this.bye = false});

  final DeviceInfo info;
  final InternetAddress address;
  final bool bye;
}

/// Descoberta na rede local por UDP multicast.
///
/// Cada dispositivo anuncia-se periodicamente no grupo [kDiscoveryGroup] e
/// responde directamente a quem acabou de chegar. As mensagens nao sao
/// autenticadas: servem so para encontrar dispositivos. A confianca vem do
/// emparelhamento e do certificado fixado.
class Discovery {
  Discovery({
    required this.self,
    this.port = kDefaultPort,
    this.interval = const Duration(seconds: 3),
  });

  /// Devolve a informacao actual deste dispositivo (o nome pode mudar).
  final DeviceInfo Function() self;
  final int port;
  final Duration interval;

  final _events = StreamController<Announcement>.broadcast();
  final _group = InternetAddress(kDiscoveryGroup);
  RawDatagramSocket? _listener;
  final List<RawDatagramSocket> _senders = [];
  Timer? _timer;
  final Set<String> _greeted = {};

  Stream<Announcement> get events => _events.stream;
  bool get running => _listener != null;

  Future<void> start() async {
    if (_listener != null) return;
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      port,
      reuseAddress: true,
      reusePort: !Platform.isWindows,
    );
    socket.multicastLoopback = true;
    socket.multicastHops = 1;
    _listener = socket;
    await _bindInterfaces();
    socket.listen(_onEvent, onError: (_) {});
    _timer = Timer.periodic(interval, (_) => _tick());
    announce();
  }

  int _ticks = 0;

  void _tick() {
    announce();
    // As interfaces mudam (Wi-Fi liga/desliga): volta a associar de vez em
    // quando.
    if (++_ticks % 10 == 0) _bindInterfaces();
  }

  Future<void> _bindInterfaces() async {
    final listener = _listener;
    if (listener == null) return;
    List<NetworkInterface> interfaces;
    try {
      interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: true,
      );
    } on SocketException {
      return;
    }
    for (final sender in _senders) {
      sender.close();
    }
    _senders.clear();
    for (final interface in interfaces) {
      try {
        listener.joinMulticast(_group, interface);
      } on OSError {
        // Ja associado, ou a interface nao suporta multicast.
      } on SocketException {
        // Idem.
      }
      // Um socket de envio por interface, para o anuncio sair por todas e nao
      // so pela rota por omissao.
      for (final address in interface.addresses) {
        try {
          final sender = await RawDatagramSocket.bind(address, 0);
          sender.multicastHops = 1;
          sender.multicastLoopback = true;
          try {
            sender.setRawOption(
              RawSocketOption(
                RawSocketOption.levelIPv4,
                RawSocketOption.IPv4MulticastInterface,
                address.rawAddress,
              ),
            );
          } on OSError {
            // Sem a opcao, o sistema escolhe a interface pela rota.
          } on SocketException {
            // Idem.
          }
          _senders.add(sender);
        } on SocketException {
          // Interface sem endereco utilizavel.
        }
      }
    }
  }

  List<int> _packet(String type) =>
      utf8.encode(jsonEncode({'v': 1, 't': type, ...self().toJson()}));

  void announce() => _multicast(_packet('announce'));

  void _multicast(List<int> packet) {
    final targets = _senders.isEmpty ? [?_listener] : _senders;
    for (final socket in targets) {
      try {
        socket.send(packet, _group, port);
      } on SocketException {
        // Interface em baixo: o proximo ciclo volta a tentar.
      } on OSError {
        // Idem.
      }
    }
  }

  void _onEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final listener = _listener;
    if (listener == null) return;
    Datagram? datagram;
    while ((datagram = listener.receive()) != null) {
      _onDatagram(datagram!);
    }
  }

  void _onDatagram(Datagram datagram) {
    if (datagram.data.length > 2048) return;
    Object? json;
    try {
      json = jsonDecode(utf8.decode(datagram.data));
    } on FormatException {
      return;
    }
    if (json is! Map || json['v'] != 1) return;
    final info = DeviceInfo.fromJson(json);
    if (info == null || info.id == self().id) return;
    final type = json['t'];
    if (type == 'bye') {
      _greeted.remove(info.id);
      _events.add(Announcement(info, datagram.address, bye: true));
      return;
    }
    if (type != 'announce' && type != 'here') return;
    _events.add(Announcement(info, datagram.address));
    // Responde directamente a quem aparece pela primeira vez, para que nos
    // veja ja e nao so no proximo anuncio periodico.
    if (type == 'announce' && _greeted.add(info.id)) {
      try {
        _listener?.send(_packet('here'), datagram.address, port);
      } on SocketException {
        // Sem rota de volta: o anuncio periodico trata disso.
      } on OSError {
        // Idem.
      }
    }
  }

  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    if (_listener != null) _multicast(_packet('bye'));
    for (final sender in _senders) {
      sender.close();
    }
    _senders.clear();
    _listener?.close();
    _listener = null;
    _greeted.clear();
  }

  Future<void> dispose() async {
    await stop();
    await _events.close();
  }
}
