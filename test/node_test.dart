import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:dropwith/src/core/client.dart';
import 'package:dropwith/src/core/identity.dart';
import 'package:dropwith/src/core/models.dart';
import 'package:dropwith/src/core/node.dart';
import 'package:dropwith/src/core/store.dart';
import 'package:flutter_test/flutter_test.dart';

/// Espera ate [condition] ser verdadeira, ou falha ao fim de [seconds].
Future<void> until(bool Function() condition, {int seconds = 10}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('condicao nao cumprida a tempo\n${StackTrace.current}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  late Directory root;
  final nodes = <DropNode>[];

  Future<DropNode> makeNode(String name) async {
    final dir = Directory('${root.path}/$name')..createSync(recursive: true);
    final node = DropNode(
      store: Store(File('${dir.path}/state.json')),
      saveDir: Directory('${dir.path}/recebidos')..createSync(),
      preferredPort: 0,
      enableDiscovery: false,
      defaultName: name,
      platform: 'test',
    );
    await node.start();
    nodes.add(node);
    return node;
  }

  /// Emparelha [a] (iniciador) com [b], confirmando nos dois lados.
  Future<void> pair(DropNode a, DropNode b) async {
    final outgoing = await a.startPairing('127.0.0.1', b.port);
    await until(() => b.pendingPairs.isNotEmpty);
    final incoming = b.pendingPairs.single;
    expect(incoming.code, outgoing.code);
    await b.acceptPair(incoming);
    expect(await a.confirmPairing(outgoing), isTrue);
  }

  File makeFile(String name, int size, {int seed = 1}) {
    final random = Random(seed);
    final file = File('${root.path}/origem/$name')..createSync(recursive: true);
    file.writeAsBytesSync(List.generate(size, (_) => random.nextInt(256)));
    return file;
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('dropwith_test_');
  });

  tearDown(() async {
    for (final node in nodes) {
      await node.stop();
    }
    nodes.clear();
    root.deleteSync(recursive: true);
  });

  test('a identidade gera um certificado que o servidor TLS aceita', () async {
    final a = await makeNode('a');
    final client = PeerClient('127.0.0.1', a.port);
    final info = DeviceInfo.fromJson(await client.get('/info'));
    client.close();
    expect(info!.id, a.identity.id);
    expect(client.seenFingerprint, a.identity.fingerprint);
  });

  test('um certificado diferente do fixado e recusado', () async {
    final a = await makeNode('a');
    final client = PeerClient('127.0.0.1', a.port, pin: 'f' * 64);
    await expectLater(client.get('/info'), throwsA(isA<HandshakeException>()));
    client.close();
  });

  test('emparelhar mostra o mesmo codigo e guarda o mesmo segredo', () async {
    final a = await makeNode('a');
    final b = await makeNode('b');
    await pair(a, b);
    final aSide = a.store.trusted[b.identity.id]!;
    final bSide = b.store.trusted[a.identity.id]!;
    expect(aSide.token, bSide.token);
    expect(aSide.fingerprint, b.identity.fingerprint);
    expect(bSide.fingerprint, a.identity.fingerprint);
    expect(aSide.name, 'b');
  });

  test('recusar o emparelhamento nao guarda nada', () async {
    final a = await makeNode('a');
    final b = await makeNode('b');
    final outgoing = await a.startPairing('127.0.0.1', b.port);
    await until(() => b.pendingPairs.isNotEmpty);
    b.rejectPair(b.pendingPairs.single);
    expect(await a.confirmPairing(outgoing), isFalse);
    expect(a.store.trusted, isEmpty);
    expect(b.store.trusted, isEmpty);
  });

  test('pedidos sem emparelhamento sao rejeitados', () async {
    final a = await makeNode('a');
    final client = PeerClient(
      '127.0.0.1',
      a.port,
      selfId: randomHex(16),
      token: randomHex(32),
    );
    await expectLater(
      client.post('/offer', body: {'tid': 'abcdefgh', 'files': []}),
      throwsA(isA<PeerHttpException>().having((e) => e.status, 'status', 401)),
    );
    client.close();
  });

  test('envia varios ficheiros nos dois sentidos, com pastas', () async {
    final a = await makeNode('a');
    final b = await makeNode('b');
    await pair(a, b);

    final big = makeFile('grande.bin', 3 * 1024 * 1024 + 123);
    final small = makeFile('nota.txt', 10, seed: 2);
    final empty = makeFile('vazio.dat', 0);
    final sent = a.sendFiles(b.identity.id, [
      SendItem(big, 'grande.bin'),
      SendItem(small, 'pasta/sub/nota.txt'),
      SendItem(empty, 'vazio.dat'),
    ]);
    await until(() => b.pendingOffers.isNotEmpty);
    final offer = b.pendingOffers.single;
    expect(offer.transfer.files.length, 3);
    b.acceptOffer(offer);
    await until(() {
      if (sent.state == TransferState.failed) {
        fail('falhou: ${sent.error} / ${b.transfers.single.error}');
      }
      return sent.state == TransferState.done;
    });

    final received = b.transfers.single;
    expect(received.state, TransferState.done);
    expect(received.bytesDone, received.total);
    final dir = b.saveDir.path;
    expect(File('$dir/grande.bin').readAsBytesSync(), big.readAsBytesSync());
    expect(
      File('$dir/pasta/sub/nota.txt').readAsBytesSync(),
      small.readAsBytesSync(),
    );
    expect(File('$dir/vazio.dat').lengthSync(), 0);
    await until(
      () => !Directory('$dir/.dropwith-tmp/${sent.tid}').existsSync(),
    );

    // Sentido contrario, com o mesmo emparelhamento.
    final back = b.sendFiles(a.identity.id, [SendItem(small, 'nota.txt')]);
    await until(() => a.pendingOffers.isNotEmpty);
    a.acceptOffer(a.pendingOffers.single);
    await until(() => back.state == TransferState.done);
    expect(
      File('${a.saveDir.path}/nota.txt').readAsBytesSync(),
      small.readAsBytesSync(),
    );
  });

  test('nao substitui ficheiros existentes', () async {
    final a = await makeNode('a');
    final b = await makeNode('b');
    await pair(a, b);
    final file = makeFile('foto.jpg', 500);
    for (var i = 0; i < 2; i++) {
      final sent = a.sendFiles(b.identity.id, [SendItem(file, 'foto.jpg')]);
      await until(() => b.pendingOffers.isNotEmpty);
      b.acceptOffer(b.pendingOffers.single);
      await until(() => sent.state == TransferState.done);
    }
    expect(File('${b.saveDir.path}/foto.jpg').existsSync(), isTrue);
    expect(File('${b.saveDir.path}/foto (1).jpg').existsSync(), isTrue);
  });

  test('nomes perigosos ficam dentro da pasta de destino', () async {
    final a = await makeNode('a');
    final b = await makeNode('b');
    await pair(a, b);
    final file = makeFile('x.txt', 20);
    // Fala directamente com o servidor, como faria um emissor malicioso.
    final peer = a.store.trusted[b.identity.id]!;
    final client = PeerClient(
      '127.0.0.1',
      b.port,
      pin: peer.fingerprint,
      selfId: a.identity.id,
      token: peer.token,
    );
    final offer = client.post(
      '/offer',
      body: {
        'tid': 'evilevil',
        'files': [
          {'id': 'f0', 'name': '../../fora.txt', 'size': 20},
        ],
      },
      timeout: const Duration(seconds: 20),
    );
    await until(() => b.pendingOffers.isNotEmpty);
    expect(b.pendingOffers.single.transfer.files.single.name, 'fora.txt');
    b.acceptOffer(b.pendingOffers.single);
    expect((await offer)['accepted'], isTrue);
    await client.put(
      '/file',
      query: {'tid': 'evilevil', 'fid': 'f0', 'offset': '0'},
      data: file.openRead(),
      length: 20,
    );
    await client.post(
      '/finish',
      body: {
        'tid': 'evilevil',
        'hashes': {'f0': sha256Hex(file.readAsBytesSync())},
      },
    );
    client.close();
    expect(File('${b.saveDir.path}/fora.txt').existsSync(), isTrue);
    expect(File('${root.path}/fora.txt').existsSync(), isFalse);
    expect(File('${root.path}/b/fora.txt').existsSync(), isFalse);
  });

  test('retoma a partir do ponto recebido e rejeita hash errado', () async {
    final a = await makeNode('a');
    final b = await makeNode('b');
    await pair(a, b);
    final file = makeFile('retoma.bin', 4000);
    final bytes = file.readAsBytesSync();
    final peer = a.store.trusted[b.identity.id]!;
    PeerClient client() => PeerClient(
      '127.0.0.1',
      b.port,
      pin: peer.fingerprint,
      selfId: a.identity.id,
      token: peer.token,
    );

    Future<PeerClient> offer(String tid) async {
      final c = client();
      final reply = c.post(
        '/offer',
        body: {
          'tid': tid,
          'files': [
            {'id': 'f0', 'name': 'retoma.bin', 'size': 4000},
          ],
        },
        timeout: const Duration(seconds: 20),
      );
      await until(() => b.pendingOffers.isNotEmpty);
      b.acceptOffer(b.pendingOffers.single);
      expect((await reply)['accepted'], isTrue);
      return c;
    }

    // Primeira metade, depois a ligacao "cai".
    final first = await offer('resume01');
    await first.put(
      '/file',
      query: {'tid': 'resume01', 'fid': 'f0', 'offset': '0'},
      data: Stream.value(bytes.sublist(0, 1500)),
      length: 1500,
    );
    first.close();

    final second = client();
    final query = {'tid': 'resume01', 'fid': 'f0'};
    expect((await second.get('/progress', query: query))['received'], 1500);
    // Um offset errado e recusado e diz onde o recetor esta.
    await expectLater(
      second.put(
        '/file',
        query: {...query, 'offset': '0'},
        data: Stream.value(bytes),
        length: 4000,
      ),
      throwsA(
        isA<PeerHttpException>()
            .having((e) => e.code, 'code', 'offset')
            .having((e) => e.body['received'], 'received', 1500),
      ),
    );
    second.close();
    final third = client();
    await third.put(
      '/file',
      query: {...query, 'offset': '1500'},
      data: Stream.value(bytes.sublist(1500)),
      length: 2500,
    );
    await third.post(
      '/finish',
      body: {
        'tid': 'resume01',
        'hashes': {'f0': sha256Hex(bytes)},
      },
    );
    third.close();
    expect(File('${b.saveDir.path}/retoma.bin').readAsBytesSync(), bytes);

    // Hash errado: a transferencia falha e nada fica no destino.
    final bad = await offer('badhash1');
    await bad.put(
      '/file',
      query: {'tid': 'badhash1', 'fid': 'f0', 'offset': '0'},
      data: Stream.value(bytes),
      length: 4000,
    );
    await expectLater(
      bad.post(
        '/finish',
        body: {
          'tid': 'badhash1',
          'hashes': {'f0': '0' * 64},
        },
      ),
      throwsA(
        isA<PeerHttpException>().having((e) => e.code, 'code', 'hash_mismatch'),
      ),
    );
    bad.close();
    expect(b.transfers.first.state, TransferState.failed);
    expect(File('${b.saveDir.path}/retoma (1).bin').existsSync(), isFalse);
  });

  test('recusar a oferta nao transfere nada', () async {
    final a = await makeNode('a');
    final b = await makeNode('b');
    await pair(a, b);
    final sent = a.sendFiles(b.identity.id, [
      SendItem(makeFile('n.txt', 50), 'n.txt'),
    ]);
    await until(() => b.pendingOffers.isNotEmpty);
    b.declineOffer(b.pendingOffers.single);
    await until(() => sent.state == TransferState.declined);
    expect(b.transfers.single.state, TransferState.declined);
    expect(File('${b.saveDir.path}/n.txt').existsSync(), isFalse);
  });

  test('aceitar automaticamente vale so para quem o ligou', () async {
    final a = await makeNode('a');
    final b = await makeNode('b');
    await pair(a, b);
    await b.setAutoAccept(a.identity.id, true);
    expect(b.peers.single.autoAccept, isTrue);
    expect(a.peers.single.autoAccept, isFalse);

    // a -> b: entra sem nunca ficar pendente.
    var asked = false;
    b.addListener(() => asked = asked || b.pendingOffers.isNotEmpty);
    final sent = a.sendFiles(b.identity.id, [
      SendItem(makeFile('auto.txt', 500), 'auto.txt'),
    ]);
    await until(() => !sent.active);
    expect(sent.state, TransferState.done);
    expect(asked, isFalse);
    expect(File('${b.saveDir.path}/auto.txt').lengthSync(), 500);

    // b -> a: a nao ligou nada, continua a perguntar.
    final back = b.sendFiles(a.identity.id, [
      SendItem(makeFile('volta.txt', 50), 'volta.txt'),
    ]);
    await until(() => a.pendingOffers.isNotEmpty);
    a.declineOffer(a.pendingOffers.single);
    await until(() => back.state == TransferState.declined);

    // Desligado, volta a perguntar; esquecer apaga a escolha.
    await b.setAutoAccept(a.identity.id, false);
    final again = a.sendFiles(b.identity.id, [
      SendItem(makeFile('n2.txt', 50), 'n2.txt'),
    ]);
    await until(() => b.pendingOffers.isNotEmpty);
    b.declineOffer(b.pendingOffers.single);
    await until(() => !again.active);
    await b.setAutoAccept(a.identity.id, true);
    expect(b.store.trusted[a.identity.id]!.toJson()['auto'], isTrue);
    await b.forget(a.identity.id);
    await pair(a, b);
    expect(b.peers.single.autoAccept, isFalse);
  });

  test('o emissor cancela enquanto espera pela resposta', () async {
    final a = await makeNode('a');
    final b = await makeNode('b');
    await pair(a, b);
    final sent = a.sendFiles(b.identity.id, [
      SendItem(makeFile('n.txt', 50), 'n.txt'),
    ]);
    await until(() => b.pendingOffers.isNotEmpty);
    a.cancelTransfer(sent);
    expect(sent.state, TransferState.cancelled);
    await until(() => b.transfers.single.state == TransferState.cancelled);
    expect(b.pendingOffers, isEmpty);
  });

  test('o recetor cancela a meio e o emissor fica a saber', () async {
    final a = await makeNode('a');
    final b = await makeNode('b');
    await pair(a, b);
    final sent = a.sendFiles(b.identity.id, [
      SendItem(makeFile('enorme.bin', 40 * 1024 * 1024), 'enorme.bin'),
    ]);
    await until(() => b.pendingOffers.isNotEmpty);
    final offer = b.pendingOffers.single;
    b.acceptOffer(offer);
    await until(() => offer.transfer.bytesDone > 0);
    b.cancelTransfer(offer.transfer);
    await until(() => sent.state == TransferState.cancelled);
    expect(offer.transfer.state, TransferState.cancelled);
    expect(File('${b.saveDir.path}/enorme.bin').existsSync(), isFalse);
    await until(
      () => !Directory(
        '${b.saveDir.path}/.dropwith-tmp/${sent.tid}',
      ).existsSync(),
    );
  });

  test('esquecer um dispositivo impede novos envios dele', () async {
    final a = await makeNode('a');
    final b = await makeNode('b');
    await pair(a, b);
    await b.forget(a.identity.id);
    final sent = a.sendFiles(b.identity.id, [
      SendItem(makeFile('n.txt', 50), 'n.txt'),
    ]);
    await until(() => sent.state == TransferState.failed);
    expect(sent.error, 'unauthorized');
  });

  test('a identidade e os emparelhados sobrevivem a um reinicio', () async {
    final a = await makeNode('a');
    final b = await makeNode('b');
    await pair(a, b);
    final fingerprint = a.identity.fingerprint;
    await a.stop();
    final again = DropNode(
      store: Store(File('${root.path}/a/state.json')),
      saveDir: a.saveDir,
      preferredPort: 0,
      enableDiscovery: false,
      platform: 'test',
    );
    await again.start();
    nodes.add(again);
    expect(again.identity.fingerprint, fingerprint);
    expect(again.name, 'a');
    expect(again.store.trusted.keys, [b.identity.id]);
  });

  test('adicionar por endereco encontra o dispositivo', () async {
    final a = await makeNode('a');
    final b = await makeNode('b');
    final id = await a.addByAddress('127.0.0.1', b.port);
    expect(id, b.identity.id);
    final view = a.peers.single;
    expect(view.name, 'b');
    expect(view.online, isTrue);
    expect(view.trusted, isFalse);
  });

  test('sanitizeRelativePath', () {
    expect(sanitizeRelativePath('a/b/c.txt'), 'a/b/c.txt');
    expect(sanitizeRelativePath(r'..\..\windows\x.dll'), 'windows/x.dll');
    expect(sanitizeRelativePath('/etc/passwd'), 'etc/passwd');
    expect(sanitizeRelativePath('C:/x.txt'), 'C_/x.txt');
    expect(sanitizeRelativePath('con.txt'), '_con.txt');
    expect(sanitizeRelativePath('a?b*.txt. '), 'a_b_.txt');
    expect(sanitizeRelativePath('../..'), 'ficheiro');
  });

  test('envia de uma origem que nao e um ficheiro local', () async {
    final a = await makeNode('a');
    final b = await makeNode('b');
    await pair(a, b);
    await b.setAutoAccept(a.identity.id, true);
    final random = Random(7);
    final bytes = List<int>.generate(
      700 * 1024 + 17,
      (_) => random.nextInt(256),
    );
    final sent = a.sendFiles(b.identity.id, [
      SendItem.from(_MemorySource(bytes), 'Fotos/2026/praia.jpg'),
      SendItem.from(_MemorySource(const []), 'Fotos/vazio.txt'),
    ]);
    expect(sent.total, bytes.length);
    await until(() => !sent.active);
    expect(sent.state, TransferState.done);
    expect(
      File('${b.saveDir.path}/Fotos/2026/praia.jpg').readAsBytesSync(),
      bytes,
    );
    expect(File('${b.saveDir.path}/Fotos/vazio.txt').lengthSync(), 0);
  });

  test('uma origem que falha a meio falha o envio', () async {
    final a = await makeNode('a');
    final b = await makeNode('b');
    await pair(a, b);
    await b.setAutoAccept(a.identity.id, true);
    final sent = a.sendFiles(b.identity.id, [
      SendItem.from(_MemorySource(List.filled(5000, 1), failAt: 2000), 'x.bin'),
    ]);
    await until(() => !sent.active);
    expect(sent.state, TransferState.failed);
    expect(sent.error, 'file_read');
  });
}

/// Origem em memoria, entregue aos bocados como a leitura nativa do Android.
class _MemorySource implements SendSource {
  const _MemorySource(this.bytes, {this.failAt});

  final List<int> bytes;
  final int? failAt;

  @override
  int get size => bytes.length;

  @override
  Stream<List<int>> openRead(int start, int end) async* {
    for (var at = start; at < end; at += 1000) {
      if (failAt != null && at >= failAt!) {
        throw const FileSystemException('unexpected end of file');
      }
      yield bytes.sublist(at, min(at + 1000, end));
    }
  }
}
