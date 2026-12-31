import 'dart:io';
import 'package:path_provider/path_provider.dart';

/// Pasta dos dados do app. Com o emulador do Firebase (testes) é outra: senão
/// o teste no PC lia e gravava as músicas de verdade.
Future<Directory> pastaDados() async {
  final d = await getApplicationDocumentsDirectory();
  if (!const bool.hasEnvironment('ARION_EMU')) return d;
  return Directory('${d.path}/arion_teste').create(recursive: true);
}
