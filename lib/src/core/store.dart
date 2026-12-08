import 'dart:convert';
import 'dart:io';

import 'identity.dart';
import 'models.dart';

/// Estado persistente: identidade, nome do dispositivo e emparelhados.
/// Um unico ficheiro JSON na pasta de dados da aplicacao.
class Store {
  Store(this.file);

  final File file;
  Identity? identity;
  String? name;
  final Map<String, TrustedPeer> trusted = {};

  Future<void> load() async {
    if (!await file.exists()) return;
    Object? json;
    try {
      json = jsonDecode(await file.readAsString());
    } on FormatException {
      return;
    }
    if (json is! Map) return;
    identity = Identity.fromJson(json['identity']);
    final storedName = json['name'];
    if (storedName is String && storedName.trim().isNotEmpty) {
      name = cleanName(storedName);
    }
    final list = json['trusted'];
    if (list is List) {
      for (final item in list) {
        final peer = TrustedPeer.fromJson(item);
        if (peer != null) trusted[peer.id] = peer;
      }
    }
  }

  Future<void> save() async {
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
      jsonEncode({
        'identity': identity?.toJson(),
        'name': name,
        'trusted': trusted.values.map((p) => p.toJson()).toList(),
      }),
      flush: true,
    );
    await tmp.rename(file.path);
  }
}
