import 'dart:io';

import 'models.dart';

String baseName(String path) {
  final trimmed = path.replaceAll(RegExp(r'[\\/]+$'), '');
  final cut = trimmed.lastIndexOf(RegExp(r'[\\/]'));
  return cut < 0 ? trimmed : trimmed.substring(cut + 1);
}

/// Converte caminhos escolhidos ou arrastados em ficheiros a enviar. Uma
/// pasta e percorrida por inteiro e os ficheiros mantem o caminho relativo
/// (comecando pelo nome da pasta), para o destino recriar a estrutura.
Future<List<SendItem>> collectSendItems(Iterable<String> paths) async {
  final items = <SendItem>[];
  for (final path in paths) {
    final type = await FileSystemEntity.type(path);
    if (type == FileSystemEntityType.file) {
      items.add(SendItem(File(path), baseName(path)));
    } else if (type == FileSystemEntityType.directory) {
      final root = Directory(
        path,
      ).absolute.path.replaceAll(RegExp(r'[\\/]+$'), '');
      final rootName = baseName(root);
      final found = <SendItem>[];
      await for (final entity in Directory(
        root,
      ).list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final relative = entity.path
            .substring(root.length)
            .split(RegExp(r'[\\/]+'))
            .where((part) => part.isNotEmpty)
            .join('/');
        found.add(SendItem(entity, '$rootName/$relative'));
      }
      found.sort((a, b) => a.name.compareTo(b.name));
      items.addAll(found);
    }
  }
  return items;
}
