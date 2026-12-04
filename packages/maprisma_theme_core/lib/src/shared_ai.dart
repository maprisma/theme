/// The AI helper chosen for every Maprisma app (Maprisma Settings → AI):
/// `${XDG_CONFIG_HOME:-$HOME/.config}/maprisma-ai/settings.json`.
library;

import 'dart:io';

import 'package:maprisma_core_kit/ai.dart' as kit;
import 'package:maprisma_core_kit/ai.dart' show sharedHelperAuto, validSharedHelperId;

import 'i18n.dart';
import 'paths.dart';

// The helper order and pick of every Maprisma app (maprisma-kit 0.3.3): only llama-server /
// LM Studio ids (`llama:` / `lmstudio:`) are local, Ollama (`ollama:`) is a tier of its own and
// never local, AI agents (pi and Hermes too, whatever model they run on) come last and are never
// local; a chosen helper that is not ready resolves to null, never another one.
export 'package:maprisma_core_kit/ai.dart'
    show
        automaticSharedOrder,
        isLocalServerHelperId,
        isOllamaServerHelperId,
        orderSharedHelperIds,
        resolveSharedHelper,
        sharedAiSettingsFile,
        sharedHelperAuto,
        sharedHelperTier,
        validSharedHelperId,
        writeSharedHelper;

const sharedAiDir = 'maprisma-ai';

/// Whether [choice] names one helper (not automatic).
bool isChosenHelper(String choice) => choice.isNotEmpty && choice != sharedHelperAuto;

/// Stands for a shared choice that cannot be read: never a helper id ([validSharedHelperId]
/// refuses it), never "auto", so nothing is asked until the file reads cleanly.
const sharedHelperUnreadable = '?unreadable';

/// The shared choice: "auto" or a helper id; null when the file does not exist (not even as a
/// link) — then the app's own old choice may count. A file that exists but is refused (a link,
/// another owner, writable by others, …), unreadable, corrupt or holds an unknown helper is
/// [sharedHelperUnreadable] (maprisma-kit's readSharedHelperStrict: fail closed, never "auto").
String? readSharedHelper(String path) {
  if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound) return null;
  return kit.readSharedHelperStrict(path) ?? sharedHelperUnreadable;
}

/// The shared choice, else [legacy] (the app's old own one) when the file is absent and it is
/// valid, else "auto". [sharedHelperUnreadable] when the file exists but cannot be read.
String effectiveSharedHelper(String path, Object? legacy) =>
    readSharedHelper(path) ?? (validSharedHelperId(legacy) ? legacy as String : sharedHelperAuto);

/// The warning shown with every Ask (always, whatever hint is switched off): Maprisma Theme
/// cannot see where a helper sends the question.
String forwardWarning(String helperName) => trf(
  "{0} may pass your question on to other services (for example a cloud model); Maprisma Theme cannot check this.",
  [helperName],
);

/// "Sends to `destination`. `warning`": what the Ask page and the wallpaper search show next to
/// Ask, for a helper state of `ask.helpers` (its `destination`: the helper and, on a model
/// server, that server's address).
String askDestinationText(Map helper) {
  final name = '${helper['name'] ?? helper['id']}';
  return '${trf("Sends to {0}.", [helper['destination'] ?? name])} ${forwardWarning(name)}';
}

Map<String, dynamic>? readSharedObjectPath(String path) {
  if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound) return null;
  return kit.readSharedObject(path);
}

Map<String, dynamic>? readSharedObject(Paths paths) => readSharedObjectPath(paths.sharedAiSettings);

bool sharedFileBroken(Paths paths) =>
    FileSystemEntity.typeSync(paths.sharedAiSettings, followLinks: false) != FileSystemEntityType.notFound &&
    readSharedObject(paths) == null;
