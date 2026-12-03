/// Backup export and restore of Maprisma Theme's preferences and lists (the
/// plugin's theme_backup.py), and the health card (theme_health.py on COSMIC:
/// the helper, the applet and the shortcut file instead of Omarchy's pickers).
library;

import 'i18n.dart';

import 'dart:convert';
import 'dart:io';

import 'auto.dart';
import 'context.dart';
import 'desktop.dart';
import 'posix.dart';
import 'settings.dart';
import 'shortcuts.dart';
import 'store.dart';
import 'themes.dart';
import 'looks.dart' show checkLook;

const maxBackup = 4 * 1024 * 1024;
const backupFormat = 'maprisma-theme-backup';

/// The plugin's format is read too (a Theme Manager backup restores here).
const pluginBackupFormat = 'theme-manager-backup';

/// The files a backup holds, with the JSON type each must have.
const backupFiles = <String, Type>{
  'settings.json': Map,
  'hidden.json': List,
  'hidden-wallpapers.json': Map,
  'favorites.json': List,
  'recent.json': Map,
  'workspace-wallpapers.json': Map,
  'workspace-themes.json': Map,
  'presets.json': List,
  'shortcuts.json': Map,
  'workspaces.json': Map, // workspace presets and App Presets (presets module)
  'looks.json': Map, // fonts and blur per theme (docs/theme-looks.md)
};

String _two(int n) => '$n'.padLeft(2, '0');

String defaultExportName(DateTime now) => 'maprisma-theme-backup-${now.year}-${_two(now.month)}-${_two(now.day)}.json';

bool _isType(Object? v, Type t) => t == Map ? v is Map : v is List;

/// The bytes of one of our files: a regular file of ours, at most [limit].
/// Null when missing; throws FormatException when unsafe or too large.
List<int>? _readPrivate(String path, {int limit = maxBackup}) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return null;
  if (type != FileSystemEntityType.file || Posix.instance.ownerOf(path, follow: false) != Posix.instance.uid) {
    throw FormatException(trf("unsafe backup input: {0}", [baseName(path)]));
  }
  final bytes = Posix.instance.readRegular(path, limit, follow: false);
  if (bytes == null) throw FormatException(trf("backup input too large: {0}", [baseName(path)]));
  return bytes;
}

/// The state as a backup. With [broken], a damaged file does not stop it:
/// its raw bytes go there instead (kept for a restore's rollback).
Map<String, dynamic> collectBackup(Ctx ctx, {Map<String, List<int>>? broken}) {
  final files = <String, dynamic>{};
  for (final MapEntry(key: name, value: type) in backupFiles.entries) {
    final path = ctx.paths.file(name);
    List<int>? data;
    try {
      data = _readPrivate(path);
    } on FormatException {
      if (broken == null) rethrow;
      continue;
    }
    if (data == null) continue;
    try {
      final value = jsonDecode(utf8.decode(data));
      if (!_isType(value, type)) throw FormatException(trf('invalid {0}', [name]));
      files[name] = value;
    } on FormatException {
      if (broken == null) rethrow;
      broken[name] = data;
    }
  }
  return {'format': backupFormat, 'version': 1, 'files': files};
}

bool _slug(Object? v) => v is String && slugRe.hasMatch(v);

Map<String, dynamic> _validateSettings(Map value) {
  final out = <String, dynamic>{};
  for (final e in value.entries) {
    final key = '${e.key}';
    // the plugin's Omarchy-only keys (sync_omarchy, position) are dropped
    if (!defaultSettings.containsKey(key)) {
      if (key == 'screenshot_folder' && (e.value == null || Settings.check('screenshot_dir', e.value))) {
        out['screenshot_dir'] = e.value;
      }
      continue;
    }
    if (key == 'size') {
      if (Settings.check(key, e.value)) out[key] = e.value;
      continue; // a plugin popup size may not fit: dropped, not refused
    }
    if (key == 'ask_ai_helper') {
      if (Settings.check(key, e.value)) out[key] = e.value;
      continue;
    }
    if (key == 'schedule' && e.value is Map) {
      final plan = e.value as Map;
      for (final k in ['day', 'night']) {
        final d = plan[k];
        if (d != null && (d is! String || (d.isNotEmpty && !_slug(d)))) throw FormatException(tr("invalid settings"));
      }
    }
    if (!Settings.check(key, e.value)) throw FormatException(tr("invalid settings"));
    out[key] = key == 'preview_flip_delay' && e.value is num ? normalizeFlipDelay(e.value as num) : e.value;
  }
  return out;
}

Object? _validateValue(Ctx ctx, String name, Object? value) {
  if (!_isType(value, backupFiles[name]!)) throw FormatException(trf('invalid {0}', [name]));
  switch (name) {
    case 'settings.json':
      return _validateSettings(value as Map);
    case 'looks.json':
      final m = value as Map;
      if (m.entries.any((e) => !_slug(e.key) || checkLook(e.value) == null)) throw FormatException(tr("invalid looks"));
      return {for (final e in m.entries) e.key: checkLook(e.value)};
    case 'hidden.json':
      final list = value as List;
      if (list.any((s) => !_slug(s))) throw FormatException(tr("invalid hidden themes"));
      return [
        for (final s in list)
          if (s != ctx.current.slug) s,
      ];
    case 'hidden-wallpapers.json':
      final m = value as Map;
      for (final e in m.entries) {
        if (!_slug(e.key) ||
            e.value is! List ||
            (e.value as List).any((w) => !validWallpaperName(w) || !imageExts.contains(extOf(w as String)))) {
          throw FormatException(tr("invalid hidden wallpapers"));
        }
      }
      return value;
    case 'favorites.json':
      final list = value as List;
      if (list.length > maxFavoritesAuto || list.any((s) => !_slug(s))) throw FormatException(tr("invalid favorites"));
      return value;
    case 'recent.json':
      final m = value as Map;
      if (m.length > maxRecent || m.entries.any((e) => !_slug(e.key) || e.value is! num || !(e.value as num).isFinite)) {
        throw FormatException(tr("invalid recent themes"));
      }
      return value;
    case 'workspace-wallpapers.json':
      for (final e in (value as Map).entries) {
        if (!_slug(e.key) || e.value is! Map) throw FormatException(tr("invalid workspace wallpapers"));
        for (final a in (e.value as Map).entries) {
          final ws = int.tryParse('${a.key}');
          if (ws == null || ws < 1 || ws > maxWorkspace || !validWallpaperName(a.value)) {
            throw FormatException(tr("invalid workspace wallpapers"));
          }
        }
      }
      return value;
    case 'workspace-themes.json':
      for (final e in (value as Map).entries) {
        final ws = int.tryParse('${e.key}');
        if (ws == null || ws < 1 || ws > maxWorkspace || !_slug(e.value)) throw FormatException(tr("invalid workspace themes"));
      }
      return value;
    case 'shortcuts.json':
      final raw = value as Map;
      final cleaned = ThemeShortcuts.cleanShortcuts(raw);
      if (cleaned.length != raw.length) throw FormatException(tr("invalid shortcuts"));
      return {
        for (final e in cleaned.entries)
          e.key: {'mods': e.value['mods'], 'key': e.value['key'], if (e.value['replaces'] != null) 'replaces': e.value['replaces']},
      };
    case 'presets.json':
      final list = value as List;
      final names = [
        for (final p in list)
          if (p is Map && p['name'] is String) (p['name'] as String).toLowerCase(),
      ];
      if (list.length > 200 || names.length != list.length || names.toSet().length != names.length) {
        throw FormatException(tr("invalid presets"));
      }
      return _withoutCommands(list);
    case 'workspaces.json':
      return _withoutCommands(value);
  }
  return value;
}

/// Saved terminal commands of App Presets are dropped (those apps start from
/// their launcher), as the plugin's restore does.
Object? _withoutCommands(Object? v) {
  if (v is Map) {
    return {
      for (final e in v.entries)
        if (e.key != 'command' && e.key != 'commandline' && e.key != 'cmdline') '${e.key}': _withoutCommands(e.value),
    };
  }
  if (v is List) return [for (final x in v) _withoutCommands(x)];
  return v;
}

String _encode(Object? value) => '${const JsonEncoder.withIndent('  ').convert(value)}\n';

/// Writes a backup to [path] (0600).
void exportBackup(Ctx ctx, String path) {
  final payload = _encode(collectBackup(ctx));
  if (utf8.encode(payload).length > maxBackup) throw RouteError('too_large', tr("backup is too large"));
  writeText(path, payload, followLink: false); // never through a link someone left there
}

/// The checked files of the backup at [path].
Map<String, dynamic> previewBackup(Ctx ctx, String path) {
  final List<int>? data;
  try {
    data = _readPrivate(path);
  } on FormatException catch (e) {
    throw RouteError('bad_backup', e.message);
  }
  if (data == null) throw RouteError('not_found', path);
  try {
    final payload = jsonDecode(utf8.decode(data));
    if (payload is! Map || (payload['format'] != backupFormat && payload['format'] != pluginBackupFormat) || payload['version'] != 1) {
      throw FormatException(tr("unsupported backup format"));
    }
    final files = payload['files'];
    if (files is! Map || files.keys.any((k) => !backupFiles.containsKey(k))) throw FormatException(tr("invalid backup files"));
    final checked = {for (final e in files.entries) e.key as String: _validateValue(ctx, e.key as String, e.value)};
    for (final e in checked.entries) {
      final limit = e.key == 'presets.json'
          ? 1024 * 1024
          : e.key == 'workspaces.json'
          ? 512 * 1024
          : maxBackup;
      if (utf8.encode(_encode(e.value)).length > limit) throw FormatException(trf("backup file too large: {0}", [e.key]));
    }
    return checked;
  } on FormatException catch (e) {
    throw RouteError('bad_backup', e.message);
  }
}

/// A new rollback file in ~/.config/maprisma-theme/backups/.
String safetyCopyPath(Ctx ctx, DateTime now) {
  final folder = ctx.paths.backups;
  final dir = Directory(folder);
  if (!dir.existsSync()) {
    dir.createSync(recursive: true);
    chmodPath(folder, 448);
  }
  final stat = FileStat.statSync(folder);
  if (FileSystemEntity.isLinkSync(folder) ||
      stat.type != FileSystemEntityType.directory ||
      Posix.instance.ownerOf(folder) != Posix.instance.uid ||
      stat.mode & 0x12 != 0) {
    throw RouteError('unsafe', tr("unsafe backup folder"));
  }
  final stem =
      'maprisma-theme.before-restore-${now.year}-${_two(now.month)}-${_two(now.day)}-'
      '${_two(now.hour)}-${_two(now.minute)}-${_two(now.second)}';
  var path = '$folder/$stem.json';
  for (var n = 2; FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound; n++) {
    path = '$folder/$stem-$n.json';
  }
  return path;
}

/// Replaces the state with a backup's, after saving a rollback copy; on a
/// failure the previous files come back. Returns the rollback copy's path.
String restoreBackup(Ctx ctx, String path) {
  final files = previewBackup(ctx, path);
  final broken = <String, List<int>>{};
  final prior = collectBackup(ctx, broken: broken)['files'] as Map<String, dynamic>;
  final safety = safetyCopyPath(ctx, ctx.clock());
  final payload = utf8.encode(_encode({'format': backupFormat, 'version': 1, 'files': prior}));
  if (!Posix.instance.writeNewPrivate(safety, payload)) throw RouteError('failed', trf("could not write {0}", [safety]));
  final shortcuts = ThemeShortcuts(ctx);
  final shortcutChanged = files.containsKey('shortcuts.json') || prior.containsKey('shortcuts.json');
  void put(Map<String, dynamic> source, Map<String, List<int>> raw) {
    for (final name in backupFiles.keys) {
      final target = ctx.paths.file(name);
      if (source.containsKey(name)) {
        writeJson(target, source[name]);
      } else if (raw.containsKey(name)) {
        writeAtomic(target, raw[name]!);
      } else if (File(target).existsSync()) {
        File(target).deleteSync();
      }
    }
    if (shortcutChanged && shortcuts.available) {
      shortcuts.save(ThemeShortcuts.cleanShortcuts(source['shortcuts.json'] ?? const {}));
      if (!source.containsKey('shortcuts.json') && File(shortcuts.stateFile).existsSync()) File(shortcuts.stateFile).deleteSync();
    }
  }

  try {
    put(files, const {});
  } on Object catch (original) {
    try {
      put(prior, broken);
    } on Object catch (rollback) {
      throw RouteError('failed', trf("restore failed: {0}; rollback failed: {1}", [original, rollback]));
    }
    if (original is RouteError) rethrow;
    throw RouteError('failed', trf("restore failed: {0}", [original]));
  }
  ctx.automationChanged();
  return safety;
}

// --- health -------------------------------------------------------------------------

/// Is the helper there, is the applet installed and in a panel, and is the
/// shortcut file in order? (The backend answers `helper` and `applet`.)
Future<Map<String, dynamic>> health(Ctx ctx) async {
  final desktop = await ctx.desktop.health(ctx.paths, ctx.environment);
  final shortcuts = ThemeShortcuts(ctx);
  final state = shortcuts.load();
  final installed = {for (final t in ctx.themes()) t.slug};
  final expected = state.keys.where((t) => themeOfTarget(t) == null || installed.contains(themeOfTarget(t))).length;
  final check = shortcuts.binder?.check(expected) ?? {'ok': true, 'written': 0, 'note': ''};
  final core = findProgram(ctx.paths, ctx.environment, 'maprisma-theme-core') ?? appImageOf(ctx.environment);
  return {
    'helper': desktop['helper'] ?? {'ok': false, 'path': null},
    'core': {'ok': core != null, 'path': core},
    'applet': desktop['applet'] ?? {'ok': false, 'path': null, 'in_panel': false},
    'shortcuts': {
      'ok': check['ok'],
      'available': shortcuts.available,
      'keys': state.length,
      'written': check['written'],
      'note': check['note'],
    },
  };
}

/// Writes the shortcut file again from shortcuts.json and automation.json.
Future<Map<String, dynamic>> repairHealth(Ctx ctx) async {
  final shortcuts = ThemeShortcuts(ctx);
  if (shortcuts.available) shortcuts.save(shortcuts.load());
  ctx.automationChanged();
  return health(ctx);
}
