import 'dart:io';

import 'colors.dart';
import 'desktop.dart';
import 'images.dart';
import 'paths.dart';
import 'shortcuts.dart';

/// GNOME desktop backend using `gsettings` for wallpaper, fonts, icon theme,
/// color scheme (dark/light), and GNOME accent color.
final class GnomeDesktop extends DesktopBase {
  GnomeDesktop(super.paths, super.environment, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final Map<String, (String?, DateTime)> _fontCache = {};

  static const _interfaceSchema = 'org.gnome.desktop.interface';
  static const _backgroundSchema = 'org.gnome.desktop.background';

  static const _accentPalette = <String, (int, int, int)>{
    'blue': (0x35, 0x84, 0xe4),
    'teal': (0x21, 0x90, 0xa4),
    'green': (0x3a, 0x94, 0x4a),
    'yellow': (0xc8, 0x88, 0x00),
    'orange': (0xed, 0x5b, 0x00),
    'red': (0xe6, 0x2d, 0x42),
    'pink': (0xd5, 0x61, 0x99),
    'purple': (0x91, 0x41, 0xac),
    'slate': (0x6f, 0x83, 0x96),
  };

  @override
  String get id => 'gnome';

  @override
  String get name => 'GNOME';

  @override
  String? get terminalName => 'Console';

  bool get _hasGsettings => findProgram(paths, environment, 'gsettings') != null;

  @override
  Set<Cap> get caps => _hasGsettings
      ? const {Cap.appearance, Cap.wallpaper, Cap.fonts, Cap.uiFont, Cap.icons}
      : const {};

  (String, List<String>) _boundedCmd(String program, List<String> args) {
    final t = findProgram(paths, environment, 'timeout');
    return t == null ? (program, args) : (t, ['-k', '2', '3', program, ...args]);
  }

  String? _gsettingsGet(String schema, String key) {
    final g = findProgram(paths, environment, 'gsettings');
    if (g == null) return null;
    final (exe, args) = _boundedCmd(g, ['get', schema, key]);
    try {
      final res = Process.runSync(exe, args, environment: environment);
      if (res.exitCode != 0) return null;
      var s = res.stdout.toString().trim();
      if (s.length >= 2 && s.startsWith("'") && s.endsWith("'")) {
        s = s.substring(1, s.length - 1).replaceAll(r"\'", "'");
      }
      return s;
    } on ProcessException {
      return null;
    }
  }

  Future<bool> _gsettingsSet(String schema, String key, String? value) async {
    final g = findProgram(paths, environment, 'gsettings');
    if (g == null) return false;
    final (exe, args) = _boundedCmd(
      g,
      value == null ? ['reset', schema, key] : ['set', schema, key, value],
    );
    try {
      final res = await Process.run(exe, args, environment: environment);
      return res.exitCode == 0;
    } on ProcessException {
      return false;
    }
  }

  static (String, String) _pangoSplit(String font) {
    final m = RegExp(r'^(.+?)(\s+\d+(?:\.\d+)?)$').firstMatch(font.trim());
    return m == null ? (font.trim(), '') : (m.group(1)!.trim(), m.group(2)!);
  }

  static final _hexRe = RegExp(r'^#[0-9a-fA-F]{6}$');

  static String? nearestGnomeAccent(String? hex) {
    if (hex == null || !_hexRe.hasMatch(hex)) return null;
    final rgb = rgbOf(hex);
    var bestName = 'blue';
    var bestDist = 1 << 30;
    for (final e in _accentPalette.entries) {
      final (r, g, b) = e.value;
      final dr = rgb.$1 - r;
      final dg = rgb.$2 - g;
      final db = rgb.$3 - b;
      final d = dr * dr + dg * dg + db * db;
      if (d < bestDist) {
        bestDist = d;
        bestName = e.key;
      }
    }
    return bestName;
  }

  @override
  Future<bool> applyColors(Map<String, String> colors) async {
    if (!_hasGsettings) return false;
    final bg = colors['background'] ?? colors['base'] ?? '';
    final dark = _hexRe.hasMatch(bg) ? luminance(bg) < 0.5 : (colors['mode'] != 'light');
    final ok = await _gsettingsSet(_interfaceSchema, 'color-scheme', dark ? 'prefer-dark' : 'prefer-light');
    final accent = nearestGnomeAccent(colors['accent']);
    if (accent != null) {
      // Accent color requires GNOME 47+; ignore failure on older releases.
      await _gsettingsSet(_interfaceSchema, 'accent-color', accent);
    }
    return ok;
  }

  @override
  Future<bool> applyRon(String path) async => false;

  @override
  Future<bool> applyKdeScheme(String path, {String? foreground}) async => false;

  @override
  Future<Map<String, dynamic>?> current() async {
    if (!_hasGsettings) return null;
    final scheme = _gsettingsGet(_interfaceSchema, 'color-scheme') ?? '';
    final dark = scheme == 'prefer-dark';
    return {
      'colors': <String, String>{},
      'is_dark': dark,
    };
  }

  @override
  Future<bool> setWallpaper(String path) async {
    if (!_hasGsettings || !path.startsWith('/') || wallpaperProblem(path) != null) return false;
    final uri = Uri.file(path).toString();
    final a = await _gsettingsSet(_backgroundSchema, 'picture-uri', uri);
    final b = await _gsettingsSet(_backgroundSchema, 'picture-uri-dark', uri);
    return a || b;
  }

  @override
  String? wallpaper() {
    final scheme = _gsettingsGet(_interfaceSchema, 'color-scheme');
    final key = scheme == 'prefer-dark' ? 'picture-uri-dark' : 'picture-uri';
    final raw = _gsettingsGet(_backgroundSchema, key) ?? _gsettingsGet(_backgroundSchema, 'picture-uri');
    if (raw == null || raw.isEmpty) return null;
    if (raw.startsWith('file://')) {
      try {
        return Uri.parse(raw).toFilePath();
      } catch (_) {
        return null;
      }
    }
    return raw.startsWith('/') ? raw : null;
  }

  @override
  Future<Object?> snapshotBackground() async {
    if (!_hasGsettings) return null;
    return {
      'picture-uri': _gsettingsGet(_backgroundSchema, 'picture-uri'),
      'picture-uri-dark': _gsettingsGet(_backgroundSchema, 'picture-uri-dark'),
    };
  }

  @override
  Future<bool> restoreBackground(Object? snapshot) async {
    if (!_hasGsettings || snapshot is! Map) return false;
    var ok = true;
    for (final key in ['picture-uri', 'picture-uri-dark']) {
      if (snapshot.containsKey(key)) {
        final v = snapshot[key];
        ok = await _gsettingsSet(_backgroundSchema, key, v is String && v.isNotEmpty ? v : null) && ok;
      }
    }
    return ok;
  }

  @override
  Future<bool> setTerminal(Map<String, String> colors, String name) async => false;

  String? _readFont(String key) {
    final now = _clock();
    final cached = _fontCache[key];
    if (cached != null && now.difference(cached.$2) < const Duration(seconds: 30)) {
      return cached.$1;
    }
    final v = _gsettingsGet(_interfaceSchema, key);
    final family = (v == null || v.isEmpty) ? null : _pangoSplit(v).$1;
    final res = (family == null || family.isEmpty) ? null : family;
    _fontCache[key] = (res, now);
    return res;
  }

  Future<bool> _writeFont(String key, String family) async {
    final cur = _gsettingsGet(_interfaceSchema, key);
    final size = cur == null || cur.isEmpty ? ' 11' : _pangoSplit(cur).$2;
    final val = size.isEmpty ? '$family 11' : '$family$size';
    final ok = await _gsettingsSet(_interfaceSchema, key, val);
    if (ok) _fontCache.remove(key);
    return ok;
  }

  Future<bool> _resetFont(String key) async {
    final ok = await _gsettingsSet(_interfaceSchema, key, null);
    if (ok) _fontCache.remove(key);
    return ok;
  }

  @override
  String? monospaceFont() => _readFont('monospace-font-name');

  @override
  Future<bool> setMonospaceFont(String family) => _writeFont('monospace-font-name', family);

  @override
  Future<bool> resetMonospaceFont() => _resetFont('monospace-font-name');

  @override
  String? interfaceFont() => _readFont('font-name');

  @override
  Future<bool> setInterfaceFont(String family) => _writeFont('font-name', family);

  @override
  Future<bool> resetInterfaceFont() => _resetFont('font-name');

  @override
  String? iconTheme() => _gsettingsGet(_interfaceSchema, 'icon-theme');

  @override
  Future<bool> setIconTheme(String name) => _gsettingsSet(_interfaceSchema, 'icon-theme', name);

  @override
  Future<Map<String, dynamic>?> wm(List<String> args, {Duration timeout = const Duration(seconds: 5)}) async =>
      wmNotAvailable(name);

  @override
  Stream<Map<String, dynamic>>? watch() => null;

  @override
  ShortcutBinder? shortcutBinder(Paths paths) => null;

  @override
  Future<Map<String, dynamic>> health(Paths paths, Map<String, String> environment) async => const {};
}
