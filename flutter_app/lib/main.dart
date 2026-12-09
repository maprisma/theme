import 'package:flutter/material.dart';
import 'package:maprisma_core_kit/files.dart' show privateFilesMessageFormatter;
import 'package:maprisma_ui/errors.dart' show installMaprismaErrorHandlers;
import 'package:maprisma_ui/voice.dart' show VoiceInput;
import 'package:maprisma_ui/window.dart';

import 'app.dart';
import 'backend.dart';
import 'i18n.dart';
import 'window.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  installMaprismaErrorHandlers(appId: 'maprisma-theme');
  privateFilesMessageFormatter = trf;
  VoiceInput.formatMessage = trf;
  final backend = await Backend.start();
  // Rule 5a: the window opens at the size the user left it (the runner keeps it on the screen).
  try {
    final settings = (await backend.call('settings.get'))['settings'];
    final size = settings is Map ? parseWindowSize(settings['size']) : null;
    if (size != null) AppWindow.instance.resize(size.$1, size.$2).ignore();
  } on Object {
    // the default size
  }
  runApp(MaprismaThemeApp(call: backend.call, windowStyle: true, startUpdater: true));
}
