/// The AI helper chosen for every Maprisma app (Maprisma Settings → AI):
/// `${XDG_CONFIG_HOME:-$HOME/.config}/maprisma-ai/settings.json`.
library;

import 'dart:io';

import 'package:maprisma_core_kit/ai.dart' as kit;
import 'package:maprisma_core_kit/ai.dart' show sharedHelperAuto, validSharedHelperId;

import 'paths.dart';

export 'package:maprisma_core_kit/ai.dart'
    show sharedAiSettingsFile, sharedHelperAuto, validSharedHelperId, writeSharedHelper;

const sharedAiDir = 'maprisma-ai';

/// Whether [id] is a local model server talked to over loopback (llama-server, Ollama, LM Studio:
/// `llama:` / `ollama:` / `lmstudio:`), as maprisma-kit 0.3.2 has it. An agent is never local.
bool isLocalServerHelperId(String id) =>
    id.startsWith('llama:') || id.startsWith('ollama:') || id.startsWith('lmstudio:');

/// The helper to use for [choice] among the [ready] ids (catalog order), the rule of maprisma-kit
/// 0.3.2 (the pinned kit's own one falls back to another ready helper): a chosen helper only while
/// it is ready, else null (the app says it is not available), never another one, so a chosen
/// local model that is down never hands the question to a cloud agent. "auto" (or empty): the
/// first ready local model server, else the first ready helper; null when none is ready.
String? resolveSharedHelper(String choice, List<String> ready) {
  if (choice.isNotEmpty && choice != sharedHelperAuto) return ready.contains(choice) ? choice : null;
  return ready.where(isLocalServerHelperId).firstOrNull ?? ready.firstOrNull;
}

/// Whether [choice] names one helper (not automatic).
bool isChosenHelper(String choice) => choice.isNotEmpty && choice != sharedHelperAuto;

/// The shared choice: "auto" or a helper id; null when the file does not exist (or is no
/// regular file) — then the app's own old choice may count.
String? readSharedHelper(String path) {
  if (FileSystemEntity.typeSync(path) != FileSystemEntityType.file) return null;
  return kit.readSharedHelper(path);
}

/// The shared choice, else [legacy] (the app's old own one) when the file is absent and it is
/// valid, else "auto".
String effectiveSharedHelper(String path, Object? legacy) =>
    readSharedHelper(path) ?? (validSharedHelperId(legacy) ? legacy as String : sharedHelperAuto);

Map<String, dynamic>? readSharedObjectPath(String path) {
  if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound) return null;
  return kit.readSharedObject(path);
}

Map<String, dynamic>? readSharedObject(Paths paths) => readSharedObjectPath(paths.sharedAiSettings);

bool sharedFileBroken(Paths paths) =>
    FileSystemEntity.typeSync(paths.sharedAiSettings, followLinks: false) != FileSystemEntityType.notFound &&
    readSharedObject(paths) == null;
