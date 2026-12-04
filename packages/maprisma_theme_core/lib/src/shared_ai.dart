/// The AI helper chosen for every Maprisma app (Maprisma Settings → AI):
/// `${XDG_CONFIG_HOME:-$HOME/.config}/maprisma-ai/settings.json`.
library;

import 'dart:convert';

import 'package:maprisma_core_kit/ai.dart' as kit;
import 'package:maprisma_core_kit/ai.dart' show sharedHelperAuto, validSharedHelperId;
import 'package:maprisma_core_kit/files.dart' show readOwnFile;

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

const _maxSharedBytes = 65536;
const _maxSharedDepth = 64;

bool _unwritable(Object? v, int depth) {
  if (v is double) return !v.isFinite;
  if (v is! Map && v is! List) return false;
  if (depth > _maxSharedDepth) return true;
  final children = v is Map ? v.values : v as List;
  for (final c in children) {
    if (_unwritable(c, depth + 1)) return true;
  }
  return false;
}

({bool missing, Map<String, dynamic>? data}) _readSharedEntry(String path) {
  final found = readOwnFile(path, maxBytes: _maxSharedBytes);
  if (found.missing) return (missing: true, data: null);
  final bytes = found.bytes;
  if (bytes == null) return (missing: false, data: null);
  try {
    final value = jsonDecode(utf8.decode(bytes));
    return (missing: false, data: value is Map<String, dynamic> && !_unwritable(value, 1) ? value : null);
  } on FormatException {
    return (missing: false, data: null);
  }
}

/// The shared choice: "auto" or a helper id; null only when the file does not exist (`ENOENT`)
/// — then the app's own old choice may count. Any path lookup error (`EACCES`, `ENOTDIR`,
/// `ELOOP`, …), refused file (a link, another owner, writable by others, …), unreadable/corrupt
/// JSON or invalid helper id is [sharedHelperUnreadable] (fail closed, single atomic open).
String? readSharedHelper(String path) {
  final found = _readSharedEntry(path);
  if (found.missing) return null;
  final data = found.data;
  if (data == null) return sharedHelperUnreadable;
  final v = data['helper'];
  if (v == null || v == sharedHelperAuto) return sharedHelperAuto;
  return validSharedHelperId(v) ? v as String : sharedHelperUnreadable;
}

/// The shared choice, else [legacy] (the app's old own one) when the file is absent and it is
/// valid, else "auto". [sharedHelperUnreadable] when the file exists or cannot be looked up/read.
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

/// Reads `settings.json` via a single atomic `readOwnFile`: returns `{}` only on `ENOENT`,
/// `null` when refused/unreadable/corrupt (including `EACCES`, `ENOTDIR`, `ELOOP`), or the
/// decoded JSON object.
Map<String, dynamic>? readSharedObjectPath(String path) => kit.readSharedObject(path);

Map<String, dynamic>? readSharedObject(Paths paths) => readSharedObjectPath(paths.sharedAiSettings);

bool sharedFileBroken(Paths paths) => readSharedObject(paths) == null;
