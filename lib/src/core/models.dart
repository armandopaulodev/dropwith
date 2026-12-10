import 'dart:io';

/// O que um dispositivo anuncia sobre si proprio (na rede e em GET /info).
class DeviceInfo {
  const DeviceInfo({
    required this.id,
    required this.name,
    required this.platform,
    required this.port,
    required this.fingerprint,
  });

  final String id;
  final String name;
  final String platform;
  final int port;
  final String fingerprint;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'platform': platform,
    'port': port,
    'fp': fingerprint,
  };

  static final _hex32 = RegExp(r'^[a-f0-9]{32}$');
  static final _hex64 = RegExp(r'^[a-f0-9]{64}$');

  static DeviceInfo? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final name = json['name'];
    final platform = json['platform'];
    final port = json['port'];
    final fp = json['fp'];
    if (id is! String || !_hex32.hasMatch(id)) return null;
    if (fp is! String || !_hex64.hasMatch(fp)) return null;
    if (port is! int || port < 1 || port > 65535) return null;
    return DeviceInfo(
      id: id,
      name: cleanName(name is String ? name : ''),
      platform: platform is String && platform.length <= 20
          ? platform
          : 'other',
      port: port,
      fingerprint: fp,
    );
  }
}

String cleanName(String raw) {
  final name = raw.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ').trim();
  if (name.isEmpty) return 'Dispositivo';
  return name.length > 40 ? name.substring(0, 40) : name;
}

/// Dispositivo emparelhado, guardado em disco.
class TrustedPeer {
  TrustedPeer({
    required this.id,
    required this.name,
    required this.platform,
    required this.fingerprint,
    required this.token,
    this.host,
    this.port,
    this.autoAccept = false,
  });

  final String id;
  String name;
  String platform;
  final String fingerprint;

  /// Os ficheiros deste dispositivo sao aceites sem perguntar. Decisao so
  /// deste lado; nao e comunicada ao outro dispositivo.
  bool autoAccept;

  /// Segredo partilhado, derivado no emparelhamento. Autentica os pedidos.
  final String token;
  String? host;
  int? port;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'platform': platform,
    'fp': fingerprint,
    'token': token,
    'host': host,
    'port': port,
    'auto': autoAccept,
  };

  static TrustedPeer? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final fp = json['fp'];
    final token = json['token'];
    if (id is! String || fp is! String || token is! String) return null;
    return TrustedPeer(
      id: id,
      name: cleanName(json['name'] is String ? json['name'] as String : ''),
      platform: json['platform'] is String
          ? json['platform'] as String
          : 'other',
      fingerprint: fp,
      token: token,
      host: json['host'] is String ? json['host'] as String : null,
      port: json['port'] is int ? json['port'] as int : null,
      autoAccept: json['auto'] == true,
    );
  }
}

/// Dispositivo visto na rede (ou adicionado por endereco) nesta sessao.
class SeenPeer {
  SeenPeer({
    required this.info,
    required this.address,
    required this.lastSeen,
    this.manual = false,
  });

  DeviceInfo info;
  InternetAddress address;
  DateTime lastSeen;

  /// Adicionado manualmente por endereco: nao expira com o tempo.
  bool manual;
}

/// Vista combinada para a interface: visto na rede e/ou emparelhado.
class PeerView {
  const PeerView({
    required this.id,
    required this.name,
    required this.platform,
    required this.online,
    required this.trusted,
    required this.fingerprintMismatch,
    this.host,
    this.port,
    this.autoAccept = false,
  });

  final String id;
  final String name;
  final String platform;
  final bool online;
  final bool trusted;

  /// Um dispositivo anuncia o id de um emparelhado mas com outro certificado.
  final bool fingerprintMismatch;
  final String? host;
  final int? port;

  /// Emparelhado e com "aceitar automaticamente" ligado neste dispositivo.
  final bool autoAccept;
}

class FileMeta {
  const FileMeta({required this.id, required this.name, required this.size});

  final String id;

  /// Caminho relativo com '/' como separador (permite enviar pastas).
  final String name;
  final int size;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'size': size};

  static FileMeta? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final name = json['name'];
    final size = json['size'];
    if (id is! String || id.isEmpty || id.length > 40) return null;
    if (name is! String || name.isEmpty || name.length > 2000) return null;
    if (size is! int || size < 0) return null;
    return FileMeta(id: id, name: name, size: size);
  }
}

/// De onde vem os bytes de um ficheiro a enviar. O tamanho tem de ser
/// conhecido a partida e a leitura tem de poder comecar a meio (retoma).
abstract interface class SendSource {
  int get size;

  /// Bytes de [start] (inclusive) a [end] (exclusive).
  Stream<List<int>> openRead(int start, int end);
}

/// Ficheiro normal do sistema de ficheiros.
class FileSource implements SendSource {
  const FileSource(this.file);

  final File file;

  @override
  int get size => file.lengthSync();

  @override
  Stream<List<int>> openRead(int start, int end) => file.openRead(start, end);
}

/// Ficheiro a enviar, com o nome (caminho relativo) a mostrar ao destino.
class SendItem {
  SendItem(File file, this.name) : source = FileSource(file);

  const SendItem.from(this.source, this.name);

  final SendSource source;
  final String name;

  /// O ficheiro local, se a origem for um.
  File? get file => switch (source) {
    FileSource(:final file) => file,
    _ => null,
  };
}

enum TransferState { waiting, transferring, done, declined, cancelled, failed }

class Transfer {
  Transfer({
    required this.tid,
    required this.peerId,
    required this.peerName,
    required this.outgoing,
    required this.files,
  }) : total = files.fold(0, (sum, f) => sum + f.size);

  final String tid;
  final String peerId;
  final String peerName;
  final bool outgoing;
  final List<FileMeta> files;
  final int total;

  TransferState state = TransferState.waiting;
  int bytesDone = 0;
  String? error;
  DateTime lastActivity = DateTime.now();

  /// Onde ficaram os ficheiros recebidos (caminho ou descricao do local).
  final List<String> saved = [];

  bool get active =>
      state == TransferState.waiting || state == TransferState.transferring;

  double get progress {
    if (state == TransferState.done) return 1;
    if (total == 0) return 0;
    return (bytesDone / total).clamp(0, 1).toDouble();
  }
}

/// Limpa um caminho relativo recebido de outro dispositivo: sem '..', sem
/// caracteres ou nomes que o Windows recusa, sem separadores iniciais.
String sanitizeRelativePath(String raw) {
  final parts = raw
      .split(RegExp(r'[\\/]+'))
      .map(_sanitizeSegment)
      .where((s) => s.isNotEmpty)
      .toList();
  return parts.isEmpty ? 'ficheiro' : parts.join('/');
}

final _reservedWindows = RegExp(
  r'^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\..*)?$',
  caseSensitive: false,
);

String _sanitizeSegment(String segment) {
  var s = segment.replaceAll(RegExp(r'[<>:"|?*\x00-\x1f\x7f]'), '_').trim();
  s = s.replaceAll(RegExp(r'[. ]+$'), '');
  if (s.isEmpty) return '';
  if (_reservedWindows.hasMatch(s)) s = '_$s';
  if (s.length > 200) {
    final dot = s.lastIndexOf('.');
    final ext = dot > 0 && s.length - dot <= 12 ? s.substring(dot) : '';
    s = s.substring(0, 200 - ext.length) + ext;
  }
  return s;
}
