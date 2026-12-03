import 'proposals.dart';
import 'i18n.dart';
import 'dart:convert';
import 'dart:io';

import 'apps.dart';
import 'colors.dart';
import 'context.dart';
import 'desktop.dart';
import 'images.dart';
import 'looks.dart';
import 'posix.dart';
import 'store.dart';
import 'themes.dart';

/// The wallpaper last chosen per theme (Omarchy's theme-backgrounds state). Read while every
/// theme card is listed: bounded, never waiting on a FIFO, a regular file checked on the opened
/// descriptor (Posix.readRegular). A dotfiles link to it is read and written alike (writeAtomic
/// keeps links), so a pin never replaces the other themes' choices.
Map<String, String> chosenWallpapers(Ctx ctx) {
  final bytes = Posix.instance.readRegular('${ctx.paths.state}/theme-backgrounds.json', 256 * 1024);
  if (bytes == null) return {};
  Object? data;
  try {
    data = jsonDecode(utf8.decode(bytes, allowMalformed: true));
  } on FormatException {
    return {};
  }
  if (data is! Map) return {};
  return {
    for (final e in data.entries)
      if (e.key is String && e.value is String) e.key as String: e.value as String,
  };
}

void rememberWallpaper(Ctx ctx, String slug, String name) {
  final m = chosenWallpapers(ctx)..[slug] = name;
  writeJson('${ctx.paths.state}/theme-backgrounds.json', m);
}

bool _sameFile(String a, String b) {
  if (a == b) return true;
  try {
    return File(a).resolveSymbolicLinksSync() == File(b).resolveSymbolicLinksSync();
  } on FileSystemException {
    return false;
  }
}

/// The visible wallpapers cycled on a theme card's 3D flip: rotated so the
/// active desktop wallpaper comes first when [isCurrent], or the theme's
/// remembered wallpaper comes first otherwise.
List<String> flipWallpapers(
  Ctx ctx,
  ThemeInfo theme, {
  required bool isCurrent,
  Map<String, Set<String>>? hidden,
  Map<String, String>? chosen,
  String? currentBg,
}) {
  var visible = [
    for (final w in listBackgrounds(ctx.paths, theme, hidden: hidden))
      if (!w.hidden && cachedImageSizeProblem(w.path) == null) w.path,
  ];
  if (visible.isEmpty) return const [];
  if (isCurrent) {
    final bg = currentBg ?? ctx.desktop.wallpaper() ?? ctx.current.wallpaper;
    if (bg != null) {
      // The very file the desktop shows (a file of the same name in another theme is not it).
      final index = visible.indexWhere((p) => p == bg || _sameFile(p, bg));
      if (index > 0) visible = [...visible.sublist(index), ...visible.sublist(0, index)];
    }
  } else {
    final remembered = (chosen ?? chosenWallpapers(ctx))[theme.slug];
    if (remembered != null && remembered.isNotEmpty) {
      final index = visible.indexWhere((p) => baseName(p) == remembered);
      if (index > 0) visible = [...visible.sublist(index), ...visible.sublist(0, index)];
    }
  }
  if (visible.length == 1 && theme.preview != null && _sameFile(theme.preview!, visible.first)) {
    return const [];
  }
  return visible;
}

/// The wallpaper a theme starts with: the one chosen last, else the first visible.
WallpaperInfo? startWallpaper(Ctx ctx, ThemeInfo theme) {
  final visible = visibleBackgrounds(ctx.paths, theme);
  if (visible.isEmpty) return null;
  final name = chosenWallpapers(ctx)[theme.slug];
  return visible.firstWhere((w) => w.name == name, orElse: () => visible.first);
}

/// The colors object for a theme (its cosmic.ron's colors when it is native
/// and has no colors.toml of its own).
Future<Map<String, String>> themeColors(Ctx ctx, ThemeInfo theme) async {
  var resolved = theme.colors;
  if (!isHex(resolved['background']) && theme.cosmicNative) {
    final fromRon = await ctx.desktop.ronColors('${theme.dir}/cosmic.ron');
    if (fromRon != null) resolved = resolveColors(fromRon);
  }
  return resolved;
}

/// Applies a theme everywhere (docs/plan.md, "Apply theme"): the desktop's
/// own theme, the wallpaper, icons, font, the desktop's terminal and the app
/// templates; whatever the desktop backend cannot do is left out
/// (docs/multi-desktop.md), so on a desktop without a backend only the app
/// templates change. A COSMIC RON theme is applied as its colors where the
/// desktop cannot take RON files.
/// [wallpaper]: a file to show instead of the theme's start wallpaper; one that fails
/// [wallpaperProblem] is refused before anything changes (the backend checks it again right
/// before the desktop gets it).
Future<Map<String, dynamic>> applyTheme(Ctx ctx, String slug, {String? wallpaper, bool remember = true}) async {
  final theme = ctx.theme(slug);
  if (wallpaper != null) {
    final problem = wallpaperProblem(wallpaper);
    if (problem != null) throw RouteError('bad_image', problem);
  }
  // A look's text colour in place of the theme's foreground (theme files stay as they are).
  final textColor = lookTextColor(ctx, theme);
  var resolved = await themeColors(ctx, theme);
  if (textColor != null) resolved = {...resolved, 'foreground': textColor};
  if (!isHex(resolved['background']) || !isHex(resolved['foreground'])) {
    throw RouteError('bad_theme', tr("the theme has no usable colors"));
  }
  checkAskAiBoundary();
  final object = colorsObject(resolved);
  final desktop = ctx.desktop;
  final done = <String>[];
  if (desktop.caps.contains(Cap.appearance)) {
    final ok = theme.kdeNative && desktop.caps.contains(Cap.kdeScheme)
        ? await desktop.applyKdeScheme('${theme.dir}/kde.colors', foreground: textColor)
        // a COSMIC RON theme with a text colour goes as its colours (the RON has no single text colour)
        : theme.cosmicNative && desktop.caps.contains(Cap.ron) && textColor == null
        ? await desktop.applyRon('${theme.dir}/cosmic.ron')
        : await desktop.applyColors(object);
    if (!ok) {
      throw RouteError(
        'apply_failed',
        desktop.id == 'cosmic'
            ? 'COSMIC did not take the theme (is maprisma-theme-helper installed?)'
            : trf("{0} did not take the theme", [desktop.name]),
      );
    }
    done.add(desktop.id);
    markDesktopApplied(ctx, desktop.id, slug);
  }
  final wp = wallpaper ?? startWallpaper(ctx, theme)?.path;
  if (wp != null && File(wp).existsSync() && await ctx.desktop.setWallpaper(wp)) {
    done.add('wallpaper');
    ctx.current.save(slug: slug, wallpaper: wp);
  } else {
    ctx.current.save(slug: slug, clearWallpaper: true);
  }
  final icons = theme.iconTheme;
  if (icons != null && await ctx.desktop.setIconTheme(icons)) done.add('icons');
  for (final key in await applyLook(ctx, theme)) {
    done.add(key == 'mono_font' ? 'font' : key);
  }
  if (await ctx.desktop.setTerminal(object, theme.name)) done.add('terminal');
  done.addAll(await applyAppTemplates(ctx, theme, resolved));
  markTextColorApplied(ctx, slug, textColor);

  if (remember) {
    ctx.lists.markUsed(slug, at: ctx.clock());
    final hidden = ctx.lists.hidden;
    if (hidden.remove(slug)) ctx.lists.hidden = hidden; // applying unhides
  }
  return {'applied': slug, 'done': done};
}

// --- each desktop keeps up with the theme ---------------------------------------------------

String _desktopAppliedFile(Ctx ctx) => '${ctx.paths.state}/desktop-applied.json';

/// The theme [desktopId]'s own colours last got ({desktop id: slug}). A theme applied on Hyprland
/// leaves KDE's colour scheme (and COSMIC's theme) as they were: the Rust Maprisma apps there read
/// it, so they would show the theme before.
void markDesktopApplied(Ctx ctx, String desktopId, String slug) {
  final m = readJsonMap(_desktopAppliedFile(ctx));
  if (m[desktopId] == slug) return;
  m[desktopId] = slug;
  writeJson(_desktopAppliedFile(ctx), m);
}

/// The current theme when this desktop's own colours don't have it yet (it was applied on another
/// desktop, or before this desktop was recorded); null when they do or nothing can be applied.
String? desktopBehind(Ctx ctx) {
  final desktop = ctx.desktop;
  if (!desktop.caps.contains(Cap.appearance)) return null;
  final slug = ctx.current.slug;
  if (slug.isEmpty || findTheme(ctx.paths, slug) == null) return null;
  return readJsonMap(_desktopAppliedFile(ctx))[desktop.id] == slug ? null : slug;
}

/// Brings this desktop up to the current theme ([desktopBehind]), with the wallpaper in use;
/// nothing else changes (no recent-list entry). {'caught_up': slug or null}.
Future<Map<String, dynamic>> catchUpDesktop(Ctx ctx) async {
  final slug = desktopBehind(ctx);
  if (slug == null) return {'caught_up': null};
  final wp = ctx.current.wallpaper;
  final r = await applyTheme(ctx, slug, wallpaper: usableWallpaper(wp), remember: false);
  return {'caught_up': slug, 'done': r['done']};
}

/// [path] when it is a file the desktop may get as its wallpaper ([wallpaperProblem]), else null:
/// for applying a theme again with the wallpaper in use, which may no longer pass.
String? usableWallpaper(String? path) => path != null && File(path).existsSync() && wallpaperProblem(path) == null ? path : null;

/// Sets the background of the theme in use (and remembers it for the theme).
Future<bool> setBackground(Ctx ctx, String path, {bool remember = true}) async {
  checkAskAiBoundary();
  if (!await ctx.desktop.setWallpaper(path)) return false;
  final slug = ctx.current.slug;
  ctx.current.save(wallpaper: path);
  if (remember && slug.isNotEmpty) rememberWallpaper(ctx, slug, baseName(path));
  return true;
}


/// The current theme's wallpaper the desktop shows, from its flip list: the same file, never a file of
/// the same name elsewhere. Null when the desktop shows a picture that is not one of them.
String? pinnedOfCurrent(Ctx ctx, List<String> wallpapers, {String? currentBg}) {
  final bg = currentBg ?? ctx.desktop.wallpaper() ?? ctx.current.wallpaper;
  if (bg == null || wallpapers.isEmpty) return null;
  for (final p in wallpapers) {
    if (p == bg || _sameFile(p, bg)) return p;
  }
  return null;
}

/// imageSizeProblem, remembered per file (path, size, modification time) for the lists that are read
/// again and again (every themes.list): each picture's header is inspected once, not on every reload.
/// At most _maxSizeChecks are remembered; then the oldest go.
final _sizeChecks = <String, (int, int, String?)>{};
const _maxSizeChecks = 8192;

String? cachedImageSizeProblem(String path) {
  final FileStat st;
  try {
    st = FileStat.statSync(path);
  } on FileSystemException {
    return imageSizeProblem(path, wallpaper: true);
  }
  final key = (st.size, st.modified.microsecondsSinceEpoch);
  final known = _sizeChecks[path];
  if (known != null && known.$1 == key.$1 && known.$2 == key.$2) return known.$3;
  final problem = imageSizeProblem(path, wallpaper: true);
  _sizeChecks.remove(path);
  _sizeChecks[path] = (key.$1, key.$2, problem);
  while (_sizeChecks.length > _maxSizeChecks) {
    _sizeChecks.remove(_sizeChecks.keys.first);
  }
  return problem;
}
