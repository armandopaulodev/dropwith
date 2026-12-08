import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'src/background.dart';
import 'src/core/node.dart';
import 'src/core/store.dart';
import 'src/platform_bridge.dart';
import 'src/ui/home_page.dart';
import 'src/ui/theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // O dispositivo arranca aqui e nao num widget: no Android o motor pode ser
  // iniciado pelo servico de segundo plano, sem janela nenhuma.
  runApp(DropwithApp(initial: startApp()));
}

/// O que a app tem a correr: o dispositivo e, no Android, a ligacao as
/// notificacoes e ao menu "Partilhar".
typedef AppRuntime = ({DropNode node, BackgroundCoordinator? background});

Future<AppRuntime> startApp() async {
  final node = await startNode();
  BackgroundCoordinator? background;
  if (Platform.isAndroid) {
    background = BackgroundCoordinator(node);
    await background.start();
  }
  return (node: node, background: background);
}

/// Cria e arranca o dispositivo com as pastas certas para cada plataforma.
Future<DropNode> startNode() async {
  final support = await getApplicationSupportDirectory();
  final sep = Platform.pathSeparator;
  Directory saveDir;
  SavedHook? onSaved;
  String? defaultName;

  if (Platform.isAndroid) {
    await PlatformBridge.acquireMulticastLock();
    defaultName = await PlatformBridge.deviceName();
    // Os ficheiros chegam a pasta da app e sao depois movidos para
    // Downloads/Dropwith pelo codigo nativo (ver MainActivity.kt).
    final base =
        await getExternalStorageDirectory() ??
        await getApplicationDocumentsDirectory();
    saveDir = Directory('${base.path}${sep}Dropwith');
    onSaved = PlatformBridge.saveToDownloads;
    // Copias temporarias de envios anteriores.
    final outbox = Directory('${(await getTemporaryDirectory()).path}/outbox');
    if (await outbox.exists()) await outbox.delete(recursive: true);
  } else {
    final base =
        await getDownloadsDirectory() ??
        await getApplicationDocumentsDirectory();
    saveDir = Directory('${base.path}${sep}Dropwith');
  }
  await saveDir.create(recursive: true);

  final node = DropNode(
    store: Store(File('${support.path}${sep}state.json')),
    saveDir: saveDir,
    onSaved: onSaved,
    defaultName: defaultName,
  );
  await node.start();
  return node;
}

class DropwithApp extends StatefulWidget {
  const DropwithApp({super.key, required this.initial});

  final Future<AppRuntime> initial;

  @override
  State<DropwithApp> createState() => _DropwithAppState();
}

class _DropwithAppState extends State<DropwithApp> {
  late Future<AppRuntime> _runtime = widget.initial;

  @override
  void dispose() {
    _runtime.then((runtime) {
      runtime.background?.dispose();
      runtime.node.dispose();
    }).ignore();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'DropWith',
      debugShowCheckedModeBanner: false,
      theme: dropwithTheme(Brightness.light),
      darkTheme: dropwithTheme(Brightness.dark),
      home: FutureBuilder<AppRuntime>(
        future: _runtime,
        builder: (context, snapshot) {
          final runtime = snapshot.data;
          if (runtime != null) {
            return HomePage(node: runtime.node, background: runtime.background);
          }
          if (snapshot.hasError) {
            return Scaffold(
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        'Não foi possível iniciar o DropWith neste dispositivo.',
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '${snapshot.error}',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: () => setState(() => _runtime = startApp()),
                        child: const Text('Tentar novamente'),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        },
      ),
    );
  }
}
