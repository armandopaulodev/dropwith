import 'dart:io';

import 'package:dropwith/src/core/models.dart';
import 'package:dropwith/src/core/node.dart';
import 'package:dropwith/src/core/store.dart';
import 'package:dropwith/src/ui/home_page.dart';
import 'package:dropwith/src/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Teste de fumo do ecra principal com dois dispositivos reais em loopback,
/// num ecra do tamanho de um telemovel.
void main() {
  testWidgets('lista, emparelhamento, oferta e transferencia', (tester) async {
    // O flutter_test bloqueia pedidos HTTP; aqui sao precisos os reais.
    HttpOverrides.global = null;
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late Directory root;
    late DropNode a;
    late DropNode b;
    Future<DropNode> make(String name) async {
      final node = DropNode(
        store: Store(File('${root.path}/$name/state.json')),
        saveDir: Directory('${root.path}/$name/in')
          ..createSync(recursive: true),
        preferredPort: 0,
        enableDiscovery: false,
        defaultName: name,
        platform: name == 'Telemovel' ? 'android' : 'windows',
      );
      await node.start();
      return node;
    }

    /// Deixa a rede real avancar e redesenha, ate [ok] ou falhar.
    Future<void> settle(bool Function() ok) async {
      for (var i = 0; i < 200 && !ok(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 200));
      }
      if (!ok()) {
        fail(
          'a: ${a.transfers.map((t) => '${t.state.name}/${t.error}/${t.bytesDone}').toList()} '
          'b: ${b.transfers.map((t) => '${t.state.name}/${t.error}/${t.bytesDone}').toList()} '
          'ofertas: ${a.pendingOffers.length}',
        );
      }
      await tester.pump(const Duration(milliseconds: 400));
    }

    await tester.runAsync(() async {
      root = Directory.systemTemp.createTempSync('dropwith_ui_');
      a = await make('Telemovel');
      b = await make('Portatil da Ana com um nome bastante comprido');
    });
    addTearDown(() async {
      await a.stop();
      await b.stop();
      root.deleteSync(recursive: true);
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: dropwithTheme(Brightness.dark),
        home: HomePage(node: a),
      ),
    );
    await tester.pump();
    expect(find.textContaining('· Telemovel'), findsOneWidget);
    expect(
      find.textContaining('Abra o DropWith noutro dispositivo'),
      findsOneWidget,
    );

    // Um dispositivo por emparelhar aparece com o botao certo.
    await tester.runAsync(() => a.addByAddress('127.0.0.1', b.port));
    await tester.pump();
    expect(find.text('Windows · Por emparelhar'), findsOneWidget);
    expect(find.text('Emparelhar'), findsOneWidget);

    // O outro lado inicia o emparelhamento: o pedido abre sozinho.
    late OutgoingPair outgoing;
    await tester.runAsync(
      () async => outgoing = await b.startPairing('127.0.0.1', a.port),
    );
    await settle(() => find.text('Os códigos coincidem').evaluate().isNotEmpty);
    final code = outgoing.code;
    expect(
      find.text('${code.substring(0, 3)} ${code.substring(3)}'),
      findsOneWidget,
    );
    final confirmed = tester.runAsync(() => b.confirmPairing(outgoing));
    await tester.tap(find.text('Os códigos coincidem'));
    await settle(() => a.store.trusted.isNotEmpty);
    expect(await confirmed, isTrue);
    await settle(
      () => find.text('Emparelhado · Disponível').evaluate().isNotEmpty,
    );
    expect(find.text('Enviar'), findsOneWidget);

    // Uma oferta recebida abre o dialogo; aceitar leva a "Recebido".
    final file = File('${root.path}/relatorio.pdf')
      ..writeAsBytesSync(List.filled(5000, 7));
    late Transfer sent;
    await tester.runAsync(() async {
      sent = b.sendFiles(a.identity.id, [SendItem(file, 'relatorio.pdf')]);
    });
    await settle(() => find.text('Aceitar').evaluate().isNotEmpty);
    expect(find.textContaining('quer enviar ficheiros'), findsOneWidget);
    await tester.tap(find.text('Aceitar'));
    await settle(() => sent.state == TransferState.done);
    await settle(
      () => find.textContaining('Recebido de Portatil').evaluate().isNotEmpty,
    );
    // Terminada, sai de "Em curso" e fica no separador Transferencias.
    await tester.tap(find.text('Transferências'));
    await settle(
      () => find
          .textContaining('Transferência concluída · Recebido de')
          .evaluate()
          .isNotEmpty,
    );
    expect(find.text('Limpar concluídas'), findsOneWidget);
    expect(File('${a.saveDir.path}/relatorio.pdf').lengthSync(), 5000);
    await tester.tap(find.text('Definições'));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Nome deste dispositivo'), findsOneWidget);
    expect(find.text('Powered by Aptrue'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
