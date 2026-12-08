import 'dart:io';

import 'package:dropwith/src/core/node.dart';
import 'package:dropwith/src/core/store.dart';
import 'package:flutter_test/flutter_test.dart';

/// Dois dispositivos no mesmo computador devem ver-se pelo anuncio multicast.
/// Usa uma porta de descoberta propria para nao falar com instalacoes reais.
void main() {
  test('dois dispositivos encontram-se na rede e veem as saidas', () async {
    final root = Directory.systemTemp.createTempSync('dropwith_disc_');
    Future<DropNode> make(String name) async {
      final node = DropNode(
        store: Store(File('${root.path}/$name/state.json')),
        saveDir: Directory('${root.path}/$name/in')
          ..createSync(recursive: true),
        preferredPort: 0,
        discoveryPort: 48999,
        defaultName: name,
        platform: 'test',
      );
      await node.start();
      return node;
    }

    final a = await make('a');
    final b = await make('b');
    addTearDown(() async {
      await a.stop();
      await b.stop();
      root.deleteSync(recursive: true);
    });
    expect(a.discoveryError, isNull);

    Future<void> until(bool Function() ok) async {
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (!ok()) {
        if (DateTime.now().isAfter(deadline)) fail('nao se encontraram');
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }

    await until(() => a.peers.isNotEmpty && b.peers.isNotEmpty);
    expect(a.peers.single.id, b.identity.id);
    expect(a.peers.single.name, 'b');
    expect(a.peers.single.port, b.port);
    expect(b.peers.single.id, a.identity.id);

    await b.setName('Portatil da Ana');
    await until(() => a.peers.single.name == 'Portatil da Ana');

    await b.stop();
    await until(() => a.peers.isEmpty);
  });
}
