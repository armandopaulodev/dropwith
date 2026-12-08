import 'package:flutter/widgets.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/models.dart';

String formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value >= 100 ? value.round() : value.toStringAsFixed(1)} ${units[unit]}';
}

String filesSummary(Transfer transfer) {
  final count = transfer.files.length;
  final label = count == 1 ? transfer.files.single.name : '$count ficheiros';
  return '$label · ${formatSize(transfer.total)}';
}

IconData platformIcon(String platform) => switch (platform) {
  'android' || 'ios' => LucideIcons.smartphone,
  'macos' || 'windows' => LucideIcons.laptop,
  _ => LucideIcons.monitor,
};

String platformLabel(String platform) => switch (platform) {
  'android' => 'Android',
  'ios' => 'iOS',
  'macos' => 'Mac',
  'windows' => 'Windows',
  'linux' => 'Linux',
  _ => 'Dispositivo',
};

/// Texto para o utilizador a partir do codigo de erro de uma transferencia
/// ou de uma excepcao do nucleo.
String errorText(String? code) => switch (code) {
  'unauthorized' =>
    'O outro dispositivo já não reconhece este. Emparelhe novamente.',
  'connection' || 'timeout' || 'offline' =>
    'Não foi possível ligar ao dispositivo. Confirme que está na mesma rede e com a app aberta.',
  'bad_certificate' =>
    'O dispositivo que respondeu não é o emparelhado. Emparelhe novamente se o reinstalou.',
  'hash_mismatch' => 'O ficheiro chegou corrompido. Envie novamente.',
  'storage' => 'O dispositivo de destino não conseguiu guardar os ficheiros.',
  'file_read' => 'Não foi possível ler um dos ficheiros.',
  'busy' =>
    'O dispositivo tem demasiados pedidos pendentes. Tente daqui a pouco.',
  'self' => 'Esse endereço é deste dispositivo.',
  'bad_device' ||
  'bad_reply' => 'A resposta não veio de um dispositivo DropWith.',
  _ => 'A transferência falhou.',
};
