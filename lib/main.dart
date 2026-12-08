import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'src/core/node.dart';
import 'src/core/store.dart';
import 'src/platform_bridge.dart';
import 'src/ui/home_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const DropwithApp());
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
  const DropwithApp({super.key});

  @override
  State<DropwithApp> createState() => _DropwithAppState();
}

class _DropwithAppState extends State<DropwithApp> {
  late Future<DropNode> _node = startNode();

  @override
  void dispose() {
    _node.then((node) => node.dispose()).ignore();
    super.dispose();
  }

  ThemeData _theme(Brightness brightness) => ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: const Color(0xFF0F766E),
      brightness: brightness,
    ),
    useMaterial3: true,
  );

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Dropwith',
      debugShowCheckedModeBanner: false,
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      home: FutureBuilder<DropNode>(
        future: _node,
        builder: (context, snapshot) {
          final node = snapshot.data;
          if (node != null) return HomePage(node: node);
          if (snapshot.hasError) {
            return Scaffold(
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        'Não foi possível iniciar o Dropwith neste dispositivo.',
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
                        onPressed: () => setState(() => _node = startNode()),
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
