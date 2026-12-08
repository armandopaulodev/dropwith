import 'dart:io';

import 'package:dropwith/src/background.dart';
import 'package:dropwith/src/core/models.dart';
import 'package:dropwith/src/core/node.dart';
import 'package:dropwith/src/core/store.dart';
import 'package:dropwith/src/platform_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> until(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('condicao nao cumprida a tempo\n${StackTrace.current}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// O coordenador de segundo plano com dois dispositivos reais em loopback e
/// as funcoes nativas do Android substituidas por um registo.
void main() {
  late Directory root;
  late DropNode phone;
  late DropNode pc;
  late BackgroundCoordinator coordinator;
  late List<String> log;
  late List<SharedFile> inbox;
  var foreground = false;

  Future<DropNode> makeNode(String name) async {
    final node = DropNode(
      store: Store(File('${root.path}/$name/state.json')),
      saveDir: Directory('${root.path}/$name/in')..createSync(recursive: true),
      preferredPort: 0,
      enableDiscovery: false,
      defaultName: name,
      platform: 'test',
    );
    await node.start();
    return node;
  }

  setUp(() async {
    root = Directory.systemTemp.createTempSync('dropwith_bg_');
    phone = await makeNode('Telemovel');
    pc = await makeNode('PC');
    log = [];
    inbox = [];
    foreground = false;
    coordinator = BackgroundCoordinator(
      phone,
      notifyOffer:
          ({required id, required tid, required title, required text}) async =>
              log.add('offer:$title|$text'),
      notifyInfo:
          ({
            required id,
            required title,
            required text,
            urgent = false,
            open = const [],
          }) async => log.add('info:$title|$text'),
      notifyProgress:
          ({
            required id,
            required title,
            required text,
            required percent,
          }) async {},
      cancelNotification: (id) async => log.add('cancel'),
      setBusy: (busy) async => log.add('busy:$busy'),
      takeShared: () async {
        final taken = [...inbox];
        inbox.clear();
        return taken;
      },
      isForeground: () => foreground,
    );
    phone.addListener(coordinator.sync);
    final outgoing = await pc.startPairing('127.0.0.1', phone.port);
    await until(() => phone.pendingPairs.isNotEmpty);
    expect(log.single, startsWith('info:PC quer emparelhar'));
    await phone.acceptPair(phone.pendingPairs.single);
    expect(await pc.confirmPairing(outgoing), isTrue);
    expect(log.last, 'cancel');
    log.clear();
  });

  tearDown(() async {
    coordinator.dispose();
    await phone.stop();
    await pc.stop();
    root.deleteSync(recursive: true);
  });

  File makeFile(String name, int size) =>
      File('${root.path}/$name')..writeAsBytesSync(List.filled(size, 7));

  test('em segundo plano a oferta aceita-se pela notificacao', () async {
    final sent = pc.sendFiles(phone.identity.id, [
      SendItem(makeFile('foto.jpg', 2048), 'foto.jpg'),
    ]);
    await until(() => log.isNotEmpty);
    expect(log.single, 'offer:PC quer enviar|foto.jpg · 2.0 KB');

    coordinator.answerOffer(sent.tid, true);
    await until(() => !sent.active);
    expect(sent.state, TransferState.done);
    await until(() => log.any((l) => l.startsWith('info:Recebido de PC')));
    expect(log, contains('cancel'));
    expect(log.where((l) => l.startsWith('busy:')), [
      'busy:true',
      'busy:false',
    ]);
    expect(File('${phone.saveDir.path}/foto.jpg').lengthSync(), 2048);
  });

  test(
    'recusar pela notificacao e nada de avisos com a janela a frente',
    () async {
      final declined = pc.sendFiles(phone.identity.id, [
        SendItem(makeFile('a.txt', 10), 'a.txt'),
      ]);
      await until(() => log.isNotEmpty);
      coordinator.answerOffer(declined.tid, false);
      await until(() => !declined.active);
      expect(declined.state, TransferState.declined);

      foreground = true;
      log.clear();
      final sent = pc.sendFiles(phone.identity.id, [
        SendItem(makeFile('b.txt', 10), 'b.txt'),
      ]);
      await until(() => phone.pendingOffers.isNotEmpty);
      phone.acceptOffer(phone.pendingOffers.single);
      await until(() => !sent.active);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(log.where((l) => !l.startsWith('busy:')), isEmpty);
    },
  );

  test('a notificacao some quando a janela volta a frente', () async {
    final sent = pc.sendFiles(phone.identity.id, [
      SendItem(makeFile('c.txt', 10), 'c.txt'),
    ]);
    await until(() => log.isNotEmpty);
    foreground = true;
    coordinator.sync();
    expect(log.last, 'cancel');
    expect(phone.pendingOffers, hasLength(1), reason: 'continua por responder');
    pc.cancelTransfer(sent);
  });

  test('ficheiros partilhados sao enviados e as copias apagadas', () async {
    final batch = Directory('${root.path}/shared/1')
      ..createSync(recursive: true);
    final copy = File('${batch.path}/0/doc.pdf')..createSync(recursive: true);
    copy.writeAsBytesSync(List.filled(500, 1));
    inbox.add((path: copy.path, name: 'doc.pdf', batch: batch.path));
    await coordinator.loadShared();
    expect(coordinator.shared.value!.items.single.name, 'doc.pdf');

    final sent = coordinator.sendShared(pc.identity.id);
    expect(coordinator.shared.value, isNull);
    await until(() => pc.pendingOffers.isNotEmpty);
    pc.acceptOffer(pc.pendingOffers.single);
    await until(() => !sent.active);
    expect(sent.state, TransferState.done);
    expect(File('${pc.saveDir.path}/doc.pdf').lengthSync(), 500);
    await until(() => !batch.existsSync());

    // Desistir tambem apaga as copias; uma partilha ilegivel fica sem ficheiros.
    final other = Directory('${root.path}/shared/2')
      ..createSync(recursive: true);
    inbox.add((path: '', name: '', batch: other.path));
    await coordinator.loadShared();
    expect(coordinator.shared.value!.items, isEmpty);
    coordinator.discardShared();
    await until(() => !other.existsSync());
  });
}
