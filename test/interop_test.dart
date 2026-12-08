// Compatibilidade entre as duas implementacoes do protocolo: a app Flutter
// (Android) e o desktop .NET em desktop/. Um dispositivo Dart real fala com um
// dispositivo .NET real (desktop/Dropwith.Peer) neste computador.
//
// Precisa do SDK .NET; sem ele os testes sao ignorados.
@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dropwith/src/core/models.dart';
import 'package:dropwith/src/core/node.dart';
import 'package:dropwith/src/core/store.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> until(bool Function() condition, {int seconds = 20}) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('condicao nao cumprida a tempo\n${StackTrace.current}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// O dispositivo .NET, comandado por stdin e observado por stdout.
class DotnetPeer {
  DotnetPeer(this._process) {
    _process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          final json = jsonDecode(line);
          if (json is Map<String, dynamic>) events.add(json);
        });
    _process.stderr.transform(utf8.decoder).listen(stderrText.write);
  }

  final Process _process;
  final events = <Map<String, dynamic>>[];
  final stderrText = StringBuffer();

  void command(String line) => _process.stdin.writeln(line);

  Future<Map<String, dynamic>> event(
    String name, {
    bool Function(Map<String, dynamic>)? where,
  }) async {
    bool matches(Map<String, dynamic> e) =>
        e['event'] == name && (where == null || where(e));
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (!events.any(matches)) {
      if (DateTime.now().isAfter(deadline)) {
        fail(
          'sem evento "$name" do .NET\neventos: $events\nstderr: $stderrText',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    return events.firstWhere(matches);
  }

  Future<void> stop() async {
    command('quit');
    await _process.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        _process.kill();
        return -1;
      },
    );
  }
}

void main() {
  final project = '${Directory.current.path}/desktop/Dropwith.Peer';
  final dll = '$project/bin/Debug/net10.0/Dropwith.Peer.dll';
  String? skip;

  late Directory root;
  final nodes = <DropNode>[];
  final peers = <DotnetPeer>[];

  setUpAll(() async {
    try {
      final build = await Process.run('dotnet', [
        'build',
        project,
        '-nologo',
        '-v',
        'q',
      ]);
      if (build.exitCode != 0) {
        fail('dotnet build falhou:\n${build.stdout}\n${build.stderr}');
      }
    } on ProcessException {
      skip = 'SDK .NET nao encontrado';
    }
  });

  setUp(() {
    root = Directory.systemTemp.createTempSync('dropwith_interop_');
  });

  tearDown(() async {
    for (final peer in peers) {
      await peer.stop();
    }
    peers.clear();
    for (final node in nodes) {
      await node.stop();
    }
    nodes.clear();
    root.deleteSync(recursive: true);
  });

  Future<DropNode> dartNode({int? discoveryPort}) async {
    final dir = Directory('${root.path}/dart')..createSync(recursive: true);
    final node = DropNode(
      store: Store(File('${dir.path}/state.json')),
      saveDir: Directory('${dir.path}/recebidos')..createSync(),
      preferredPort: 0,
      enableDiscovery: discoveryPort != null,
      discoveryPort: discoveryPort ?? DropNode.defaultPort,
      defaultName: 'Telemóvel Dart',
      platform: 'android',
    );
    await node.start();
    nodes.add(node);
    return node;
  }

  Future<DotnetPeer> dotnetPeer({int? discoveryPort}) async {
    final process = await Process.start('dotnet', [
      dll,
      '--data',
      '${root.path}/dotnet',
      '--save',
      '${root.path}/dotnet/recebidos',
      if (discoveryPort != null) ...['--discovery-port', '$discoveryPort'],
    ]);
    final peer = DotnetPeer(process);
    peers.add(peer);
    return peer;
  }

  File makeFile(String name, int size, {int seed = 1}) {
    final random = Random(seed);
    final file = File('${root.path}/origem/$name')..createSync(recursive: true);
    file.writeAsBytesSync(List.generate(size, (_) => random.nextInt(256)));
    return file;
  }

  test(
    'Dart emparelha com .NET e os ficheiros passam nos dois sentidos',
    () async {
      if (skip != null) return markTestSkipped(skip!);
      final dart = await dartNode();
      final dotnet = await dotnetPeer();
      final started = await dotnet.event('started');
      final port = started['port'] as int;

      final outgoing = await dart.startPairing('127.0.0.1', port);
      expect(outgoing.device.id, started['id']);
      expect(outgoing.device.fingerprint, started['fp']);
      final request = await dotnet.event('pair-request');
      expect(request['code'], outgoing.code, reason: 'codigo de 6 digitos');
      expect(await dart.confirmPairing(outgoing), isTrue);

      // Dart -> .NET: ficheiro grande, vazio, com acentos e dentro de pasta.
      final big = makeFile('grande.bin', 8 * 1024 * 1024 + 123);
      final accented = makeFile('relatório ção.txt', 3000, seed: 2);
      final empty = makeFile('vazio.txt', 0);
      final nested = makeFile('fotos/2026/praia.jpg', 70000, seed: 3);
      final sent = dart.sendFiles(started['id'] as String, [
        SendItem(big, 'grande.bin'),
        SendItem(accented, 'relatório ção.txt'),
        SendItem(empty, 'vazio.txt'),
        SendItem(nested, 'fotos/2026/praia.jpg'),
      ]);
      await until(() => !sent.active, seconds: 60);
      expect(sent.state, TransferState.done, reason: '${sent.error}');
      final received = await dotnet.event(
        'transfer',
        where: (e) => e['tid'] == sent.tid,
      );
      expect(received['state'], 'done');
      final saveDir = '${root.path}/dotnet/recebidos';
      expect(
        File('$saveDir/grande.bin').readAsBytesSync(),
        big.readAsBytesSync(),
      );
      expect(
        File('$saveDir/relatório ção.txt').readAsBytesSync(),
        accented.readAsBytesSync(),
      );
      expect(File('$saveDir/vazio.txt').lengthSync(), 0);
      expect(
        File('$saveDir/fotos/2026/praia.jpg').readAsBytesSync(),
        nested.readAsBytesSync(),
      );

      // .NET -> Dart.
      final back = makeFile('volta/de volta.bin', 5 * 1024 * 1024 + 7, seed: 4);
      makeFile('volta/sub/nota.txt', 10, seed: 5);
      dotnet.command('send ${dart.identity.id} ${root.path}/origem/volta');
      await until(() => dart.pendingOffers.isNotEmpty);
      final offer = dart.pendingOffers.single;
      expect(offer.transfer.files.map((f) => f.name), [
        'volta/de volta.bin',
        'volta/sub/nota.txt',
      ]);
      dart.acceptOffer(offer);
      await until(() => !offer.transfer.active, seconds: 60);
      expect(offer.transfer.state, TransferState.done);
      final dotnetSide = await dotnet.event(
        'transfer',
        where: (e) => e['outgoing'] == true,
      );
      expect(dotnetSide['state'], 'done', reason: '${dotnetSide['error']}');
      expect(
        File('${dart.saveDir.path}/volta/de volta.bin').readAsBytesSync(),
        back.readAsBytesSync(),
      );
      expect(File('${dart.saveDir.path}/volta/sub/nota.txt').lengthSync(), 10);
    },
  );

  test('.NET emparelha com Dart e envia depois de aceite', () async {
    if (skip != null) return markTestSkipped(skip!);
    final dart = await dartNode();
    final dotnet = await dotnetPeer();
    final started = await dotnet.event('started');

    dotnet.command('pair 127.0.0.1 ${dart.port}');
    await until(() => dart.pendingPairs.isNotEmpty);
    final incoming = dart.pendingPairs.single;
    final code = await dotnet.event('pair-code');
    expect(incoming.code, code['code'], reason: 'codigo de 6 digitos');
    expect(incoming.device.id, started['id']);
    await dart.acceptPair(incoming);
    final paired = await dotnet.event('paired');
    expect(paired['ok'], isTrue);

    final file = makeFile('doc.pdf', 200000);
    final sent = dart.sendFiles(started['id'] as String, [
      SendItem(file, 'doc.pdf'),
    ]);
    await until(() => !sent.active, seconds: 30);
    expect(sent.state, TransferState.done, reason: '${sent.error}');
    expect(
      File('${root.path}/dotnet/recebidos/doc.pdf').readAsBytesSync(),
      file.readAsBytesSync(),
    );
  });

  test('um dispositivo nao emparelhado e recusado pelo .NET', () async {
    if (skip != null) return markTestSkipped(skip!);
    final dart = await dartNode();
    final dotnet = await dotnetPeer();
    final started = await dotnet.event('started');
    // Emparelhado so do lado Dart, com um segredo que o .NET nao conhece.
    dart.store.trusted[started['id'] as String] = TrustedPeer(
      id: started['id'] as String,
      name: 'x',
      platform: 'macos',
      fingerprint: started['fp'] as String,
      token: 'a' * 64,
      host: '127.0.0.1',
      port: started['port'] as int,
    );
    final sent = dart.sendFiles(started['id'] as String, [
      SendItem(makeFile('a.txt', 10), 'a.txt'),
    ]);
    await until(() => !sent.active);
    expect(sent.state, TransferState.failed);
    expect(sent.error, 'unauthorized');
  });

  test('os dois descobrem-se por multicast', () async {
    if (skip != null) return markTestSkipped(skip!);
    const discoveryPort = 48977;
    final dart = await dartNode(discoveryPort: discoveryPort);
    final dotnet = await dotnetPeer(discoveryPort: discoveryPort);
    final started = await dotnet.event('started');
    expect(started['discoveryError'], isNull);

    await until(() => dart.peers.any((p) => p.id == started['id']));
    final seen = dart.peers.firstWhere((p) => p.id == started['id']);
    expect(seen.name, 'Peer .NET');
    expect(seen.port, started['port']);
    final peer = await dotnet.event(
      'peer',
      where: (e) => e['id'] == dart.identity.id,
    );
    expect(peer['name'], 'Telemóvel Dart');
    expect(peer['port'], dart.port);
  });
}
