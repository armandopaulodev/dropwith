import 'dart:io';

import 'package:dropwith/src/core/discovery.dart';
import 'package:dropwith/src/core/files.dart';
import 'package:dropwith/src/ui/dialogs.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('collectSendItems mantem a estrutura das pastas', () async {
    final root = Directory.systemTemp.createTempSync('dropwith_files_');
    addTearDown(() => root.deleteSync(recursive: true));
    File('${root.path}/solto.txt').writeAsStringSync('a');
    File('${root.path}/Projeto/a.txt').createSync(recursive: true);
    File('${root.path}/Projeto/docs/b.txt').createSync(recursive: true);
    Directory('${root.path}/Projeto/vazia').createSync();

    final items = await collectSendItems([
      '${root.path}/solto.txt',
      '${root.path}/Projeto/',
      '${root.path}/nao-existe',
    ]);
    expect(items.map((i) => i.name), [
      'solto.txt',
      'Projeto/a.txt',
      'Projeto/docs/b.txt',
    ]);
    expect(items.every((i) => i.file!.existsSync()), isTrue);
  });

  test('parseAddress', () {
    expect(parseAddress(' 192.168.1.20 '), (
      host: '192.168.1.20',
      port: kDefaultPort,
    ));
    expect(parseAddress('192.168.1.20:5000'), (
      host: '192.168.1.20',
      port: 5000,
    ));
    expect(parseAddress('pc-ana.local'), (
      host: 'pc-ana.local',
      port: kDefaultPort,
    ));
    expect(parseAddress('192.168.1.20:70000'), isNull);
    expect(parseAddress('http://x'), isNull);
    expect(parseAddress(''), isNull);
  });
}
