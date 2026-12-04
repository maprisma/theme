import 'i18n.dart';
import 'dart:convert';

import 'apply.dart';
import 'auto.dart';
import 'context.dart';
import 'images.dart';
import 'themes.dart';
import 'presets.dart';
import 'launchers.dart';
import 'workspace_state.dart';

Map<String, Handler> presetRoutes(Ctx ctx) {
  tilingAutomationHook = tilingAutomation;
  final undo = PresetUndo();
  int workspace(Map<String, dynamic> p) =>
      intParam(p, 'workspace', min: 1, max: 10);
  String modeParam(Map<String, dynamic> p, String key) {
    final mode = str(p, key);
    if (!workspaceModeNames.contains(mode)) throw RouteError('bad_params', key);
    return mode;
  }

  String presetParam(Map<String, dynamic> p, String key) {
    final preset = p[key];
    if (preset is! String || !presetNames.contains(preset)) throw RouteError('bad_params', key);
    return preset;
  }

  Future<Map<String, dynamic>> change(
    void Function(Map<String, dynamic>) edit, {
    bool locked = false,
  }) async {
    final receipt = await undo.capture(ctx);
    void write() {
      final s = loadWorkspaces(ctx);
      edit(s);
      // One step back for workspaces.undo, also from another process (the CLI).
      snapshotWorkspaces(ctx);
      saveWorkspaces(ctx, s);
    }

    // App Preset edits run under the automation lock (GUI, applet and CLI
    // calls), as presets.apply/undo do: apppresets.autostart compares the
    // shown apps and approves them under it.
    if (locked) {
      await autoLocked(ctx, () async => write());
    } else {
      write();
    }
    return {'receipt': receipt};
  }

  /// workspaces.json as a UI shows it: each App Preset with
  /// `autostartApproved` (on only with a matching approved copy).
  Map<String, dynamic> shownWorkspaces() {
    final s = loadWorkspaces(ctx);
    s['workspaceLayouts'] = layoutsWithApproval(ctx, s['workspaceLayouts'] as Map);
    return s;
  }

  return {
    'workspaces.get': (_) async => {
      'state': shownWorkspaces(),
      'desktop': await ctx.desktop.wm(['workspaces']),
    },
    'workspaces.set': (p) => change((s) {
      for (final k in ['active', 'autoMoveOnRestore']) {
        if (p.containsKey(k)) s[k] = boolParam(p, k);
      }
      if (p.containsKey('maxWindows')) {
        s['maxWindows'] = intParam(p, 'maxWindows', min: 1, max: 4);
      }
      if (p.containsKey('workspace')) {
        final ws = '${workspace(p)}';
        if (p.containsKey('limit')) {
          if (p['limit'] == null) {
            (s['workspaceCaps'] as Map).remove(ws);
          } else {
            s['workspaceCaps'][ws] = intParam(p, 'limit', min: 1, max: 4);
          }
        }
        final presets = s['workspacePresets'] as Map, modes = s['workspaceModes'] as Map;
        if (p.containsKey('mode')) {
          // COSMIC/KDE: a preset that no longer matches the layout goes.
          if (p['mode'] == null) {
            modes.remove(ws);
            presets.remove(ws);
          } else {
            final mode = modeParam(p, 'mode');
            modes[ws] = mode;
            if (presets[ws] is String && modeForPreset(presets[ws] as String) != mode) presets.remove(ws);
          }
        }
        if (p.containsKey('preset')) {
          // Hyprland: the preset, and the layout it stands for (COSMIC/KDE stay in step).
          if (p['preset'] == null) {
            final old = presets.remove(ws);
            // Without a mode of its own in the call, a v1 layout (mode only) goes too,
            // else it would keep standing in for the preset just cleared.
            if (!p.containsKey('mode') || (old is String && modes[ws] == modeForPreset(old))) modes.remove(ws);
          } else {
            final preset = presetParam(p, 'preset');
            presets[ws] = preset;
            modes[ws] = modeForPreset(preset);
          }
        }
        if (p.containsKey('split')) {
          final splits = s['workspaceSplits'] as Map;
          if (p['split'] == null) {
            splits.remove(ws);
          } else {
            splits[ws] = splitParam(p['split'], effectivePreset(s, int.parse(ws)));
          }
        }
      } else {
        if (p.containsKey('defaultMode') || p.containsKey('defaultPreset')) {
          // All Workspaces: the layout (and preset) for workspaces of this limit.
          final limit = '${intParam(p, 'defaultLimit', min: 1, max: 4)}';
          final presets = s['defaultPresets'] as Map, modes = s['defaultModes'] as Map;
          if (p.containsKey('defaultMode')) {
            if (p['defaultMode'] == null) {
              modes.remove(limit);
              presets.remove(limit);
            } else {
              final mode = modeParam(p, 'defaultMode');
              modes[limit] = mode;
              if (presets[limit] is String && modeForPreset(presets[limit] as String) != mode) presets.remove(limit);
            }
          }
          if (p.containsKey('defaultPreset')) {
            if (p['defaultPreset'] == null) {
              final old = presets.remove(limit);
              if (!p.containsKey('defaultMode') || (old is String && modes[limit] == modeForPreset(old))) modes.remove(limit);
            } else {
              final preset = presetParam(p, 'defaultPreset');
              presets[limit] = preset;
              modes[limit] = modeForPreset(preset);
            }
          }
        }
        if (p.containsKey('split')) {
          // No workspace: the default split.
          if (p['split'] == null) {
            s.remove('defaultSplit');
          } else {
            s['defaultSplit'] = splitParam(p['split'], effectivePreset(s, 0));
          }
        }
      }
    }),

    /// All Workspaces' bulk actions. reset_all: every workspace back to the
    /// default limit and layout; remove_all: every workspace Native (COSMIC's
    /// own tiling, no limit of its own). App Presets stay.
    'workspaces.bulk': (p) {
      final action = str(p, 'action');
      if (!['reset_all', 'remove_all'].contains(action)) {
        throw RouteError('bad_params', 'action');
      }
      return change((s) {
        for (final key in ['workspaceCaps', 'workspaceModes', 'workspacePresets', 'workspaceSplits']) {
          (s[key] as Map).clear();
        }
        if (action == 'remove_all') {
          for (var ws = 1; ws <= 10; ws++) {
            s['workspaceModes']['$ws'] = 'default';
            s['workspacePresets']['$ws'] = 'none';
          }
        }
      });
    },

    /// Every workspace (0 = All Workspaces) as it looks: the theme it shows
    /// (its own or the current one) with the colours the pictures use, the
    /// wallpaper (only a file whose header is sane) and its limit and layout.
    'workspaces.looks': (_) async {
      final s = loadWorkspaces(ctx);
      final current = ctx.current.slug;
      final themesOn = workspaceThemesEnabled(ctx);
      final wallsOn = workspaceWallpapersEnabled(ctx);
      final assigned = loadWorkspaceThemes(ctx);
      final walls = loadWorkspaceMap(ctx);
      final colors = <String, Map<String, String>>{};
      final out = <String, dynamic>{};
      for (var ws = 0; ws <= 10; ws++) {
        final own = ws > 0 ? assigned[ws] : null;
        final slug = themesOn && own != null ? own : current;
        final theme = slug.isEmpty ? null : findTheme(ctx.paths, slug);
        final ownWall = ws > 0 && theme != null
            ? (walls[theme.slug] ?? const <int, String>{})[ws]
            : null;
        String? wallpaper;
        if (theme != null && wallsOn && ownWall != null) {
          wallpaper = wallpaperNamed(ctx, theme, ownWall);
        }
        if (wallpaper == null && theme != null && slug == current) {
          wallpaper = currentBackground(ctx);
        }
        if (wallpaper != null && cachedWallpaperProblem(wallpaper) != null) {
          wallpaper = null;
        }
        var preview = theme?.preview;
        if (preview != null && cachedWallpaperProblem(preview) != null) {
          preview = null;
        }
        if (theme != null && !colors.containsKey(theme.slug)) {
          final all = await themeColors(ctx, theme);
          colors[theme.slug] = {
            for (final k in ['background', 'foreground', 'accent'])
              if (all[k] != null) k: all[k]!,
          };
        }
        out['$ws'] = {
          'theme': theme?.slug,
          'name': theme == null ? null : plainText(theme.name, 40),
          'own_theme': own,
          'own_wallpaper': ownWall,
          'colors': theme == null ? const {} : colors[theme.slug],
          'wallpaper': wallpaper,
          'preview': preview,
          'limit': effectiveLimit(s, ws),
          'mode': effectiveMode(s, ws),
          'own_limit': ws > 0 && (s['workspaceCaps'] as Map).containsKey('$ws'),
          'own_mode': ws > 0 && (s['workspaceModes'] as Map).containsKey('$ws'),
          'preset': effectivePreset(s, ws),
          'own_preset': ws > 0 && (s['workspacePresets'] as Map).containsKey('$ws'),
          'split': effectiveSplit(s, ws),
          'own_split': ws > 0 && (s['workspaceSplits'] as Map).containsKey('$ws'),
        };
      }
      int? active;
      try {
        active = await activeWorkspace(ctx);
      } on Object {
        active = null;
      }
      return {
        'workspaces': out,
        'current': current,
        'workspace_themes': themesOn,
        'workspace_wallpapers': wallsOn,
        'active_workspace': active,
      };
    },

    /// A workspace's own theme and/or wallpaper (null: none of its own).
    /// The wallpaper belongs to the theme the workspace shows.
    'workspaces.set_look': (p) async {
      final ws = workspace(p);
      final hasTheme = p.containsKey('theme');
      final hasWall = p.containsKey('wallpaper');
      if (!hasTheme && !hasWall) {
        throw RouteError('bad_params', tr("theme or wallpaper"));
      }
      final slug = hasTheme && p['theme'] != null
          ? ctx.theme(str(p, 'theme')).slug
          : null;
      final name = hasWall && p['wallpaper'] != null
          ? str(p, 'wallpaper')
          : null;
      if (name != null && !validWallpaperName(name)) {
        throw RouteError('bad_params', 'wallpaper');
      }
      final receipt = await undo.capture(ctx);
      undo.captureAssignments(ctx, receipt);
      await autoLocked(ctx, () async {
        if (hasTheme) {
          setWorkspaceTheme(ctx, ws, slug);
          if (slug != null) ctx.settings.set('workspace_themes', true);
        }
        if (hasWall) {
          final shown = workspaceThemesEnabled(ctx)
              ? loadWorkspaceThemes(ctx)[ws] ?? ctx.current.slug
              : ctx.current.slug;
          final theme = ctx.theme(shown);
          if (name != null && wallpaperNamed(ctx, theme, name) == null) {
            throw RouteError('not_found', tr("Wallpaper missing"));
          }
          setWorkspaceWallpaper(ctx, theme.slug, ws, name);
          if (name != null) ctx.settings.set('workspace_wallpapers', true);
        }
        ctx.automationChanged();
        if (await activeWorkspace(ctx) == ws) await applyWorkspace(ctx, ws);
      });
      return {'receipt': receipt, 'appearance': true};
    },
    'workspaces.reset': (_) => change((s) {
      s.clear();
    }),
    /// workspaces.json back as it was before the last workspaces/App Presets
    /// change (kept on disk: works across `maprisma-theme-core call`s too).
    'workspaces.undo': (_) async {
      final before = loadWorkspaces(ctx);
      if (!undoWorkspaces(ctx)) throw RouteError('not_found', tr("Undo expired"));
      await applyTilingAfterUndo(ctx, before);
      return {'undone': true, 'state': loadWorkspaces(ctx)};
    },
    /// Gaps of tiled windows and the active window's frame width (KDE:
    /// Maprisma Tiling script; wm `tile-style`).
    'tiling.style': (_) async => _wmOrThrow(await ctx.desktop.wm(['tile-style'])),
    /// {top, right, bottom, left, between, border, radius}: any subset; returns
    /// {done, previous} (previous: the values before, for Undo).
    'tiling.style.set': (p) async => _wmOrThrow(await ctx.desktop.wm(['set-tile-style', jsonEncode(p)])),
    /// {workspace, window}: whether switching workspaces and opening a window
    /// animate (KDE: KWin effects; wm `animations`).
    'animations.get': (_) async => _wmOrThrow(await ctx.desktop.wm(['animations'])),
    /// {workspace?, window?}: bools; returns the new state and {previous}.
    'animations.set': (p) async => _wmOrThrow(await ctx.desktop.wm(['set-animations', jsonEncode(p)])),
    'workspaces.apply': (_) async {
      final receipt = await undo.capture(ctx);
      await undo.captureDesktop(ctx, receipt);
      await applyTiling(ctx);
      return {'applied': true, 'receipt': receipt};
    },
    'apppresets.launchers': (_) async => {
      'launchers': [
        for (final l in (scanLaunchers(
          ctx,
        )..sort((a, b) => a.name.compareTo(b.name))))
          {'desktop_id': l.id, 'name': l.name, 'icon': l.icon},
      ],
    },
    'apppresets.add': (p) async {
      final ws = workspace(p);
      final id = str(p, 'desktop_id');
      if (!scanLaunchers(ctx).any((l) => l.id == id)) {
        throw RouteError('not_found', tr("Installed launcher not found"));
      }
      return change((s) {
        final layout = s['workspaceLayouts']['$ws'] ??= {
          'apps': <String>[],
          'autostart': false,
        };
        final apps = layout['apps'] as List;
        if (apps.length >= 64) throw RouteError('limit', tr("Too many apps"));
        apps.add(id);
      }, locked: true);
    },
    'apppresets.list': (_) async {
      final s = shownWorkspaces();
      return {'layouts': s['workspaceLayouts'], 'autoMoveOnRestore': s['autoMoveOnRestore']};
    },
    'apppresets.save': (p) async {
      final ws = workspace(p);
      final windows = await desktopWindows(ctx);
      final apps = windows
          .where((w) => w['workspace'] == ws)
          .map((w) => w['app_id'])
          .whereType<String>()
          .toList();
      return change((s) {
        s['workspaceLayouts']['$ws'] = {'apps': apps, 'autostart': false};
      }, locked: true);
    },
    'apppresets.remove': (p) => change((s) {
      final ws = '${workspace(p)}';
      final layout = s['workspaceLayouts'][ws];
      if (p.containsKey('index') && layout is Map) {
        final apps = layout['apps'] as List;
        apps.removeAt(intParam(p, 'index', min: 0, max: apps.length - 1));
      } else {
        (s['workspaceLayouts'] as Map).remove(ws);
      }
    }, locked: true),
    'apppresets.remove_all': (_) => change((s) {
      (s['workspaceLayouts'] as Map).clear();
    }, locked: true),
    /// {workspace, enabled, apps}: `apps` is the App Preset the user was
    /// shown (required to turn autostart on). Under the automation lock the
    /// saved apps must still be exactly those, else nothing is approved
    /// (`stale_layout`: reload and show them again).
    'apppresets.autostart': (p) async {
      final ws = workspace(p);
      final enabled = boolParam(p, 'enabled');
      final shown = p['apps'];
      if (enabled && (shown is! List || shown.any((a) => a is! String))) {
        throw RouteError('bad_params', 'apps');
      }
      final receipt = await undo.capture(ctx);
      await autoLocked(ctx, () async {
        final s = loadWorkspaces(ctx);
        final layout = s['workspaceLayouts']['$ws'];
        if (layout is! Map) throw RouteError('not_found', tr("Save apps first"));
        final apps = (layout['apps'] as List).cast<String>();
        if (enabled) {
          if (apps.isEmpty) throw RouteError('not_found', tr("Save apps first"));
          if (jsonEncode(apps) != jsonEncode(shown)) {
            throw RouteError(
              'stale_layout',
              trf("Saved apps for Workspace {0} changed. Review them again before enabling autostart.", [ws]),
            );
          }
        }
        layout['autostart'] = enabled;
        snapshotWorkspaces(ctx);
        saveWorkspaces(ctx, s);
        if (enabled) approveAutostartLayout(ctx, ws, apps);
      });
      return {'receipt': receipt};
    },
    'apppresets.restore': (p) async {
      final receipt = await undo.capture(ctx);
      final result = await restoreApps(
        ctx,
        workspace(p),
        action: optStr(p, 'action') ?? 'ask',
      );
      undo.attach(receipt, result);
      return {
        ...result,
        if (result['status'] != 'conflict') 'receipt': receipt,
      };
    },
    'presets.list': (_) async => {'presets': loadPresets(ctx)},
    'presets.save': (p) async {
      final name = presetName(p['name']);
      final theme = ctx.theme(ctx.current.slug);
      final receipt = await undo.capture(ctx);
      final list = loadPresets(ctx);
      list.removeWhere(
        (v) => (v['name'] as String).toLowerCase() == name.toLowerCase(),
      );
      final wallpaper = ctx.current.wallpaper;
      final entry = <String, dynamic>{
        'name': name,
        'theme': theme.slug,
        'wallpaper': wallpaper?.split('/').last,
        'font': ctx.desktop.monospaceFont(),
      };
      if (boolParam(p, 'includeWorkspaces', fallback: false)) {
        entry['workspaces'] = loadWorkspaces(ctx);
      }
      list.add(entry);
      savePresetList(ctx, list);
      return {'receipt': receipt};
    },
    'presets.delete': (p) async {
      final name = str(p, 'name');
      namedPreset(ctx, name);
      final receipt = await undo.capture(ctx);
      final list = loadPresets(ctx)..removeWhere((v) => v['name'] == name);
      savePresetList(ctx, list);
      return {'receipt': receipt};
    },
    // one appearance change at a time, as themes.apply and looks.set
    'presets.apply': (p) async => autoLocked(ctx, () async {
      final receipt = await undo.capture(ctx);
      final preset = namedPreset(ctx, str(p, 'name'));
      if (preset['workspaces'] != null) await undo.captureDesktop(ctx, receipt);
      final result = await applySavedPreset(
        ctx,
        preset,
        confirmed: boolParam(p, 'confirmed', fallback: false),
      );
      undo.attach(receipt, result);
      return {...result, 'receipt': receipt, 'appearance': true};
    }),
    'presets.assign': (p) async {
      final preset = namedPreset(ctx, str(p, 'name'));
      final slug = preset['theme'] as String;
      ctx.theme(slug);
      final part = optStr(p, 'part') ?? 'both';
      if (!['theme', 'wallpaper', 'both'].contains(part)) {
        throw RouteError('bad_params', 'part');
      }
      final raw = p['workspaces'];
      if (raw is! List || raw.any((w) => w is! int || w < 1 || w > 10)) {
        throw RouteError('bad_params', 'workspaces');
      }
      if (part != 'theme') presetWallpaper(ctx, preset);
      final receipt = await undo.capture(ctx);
      undo.captureAssignments(ctx, receipt);
      for (final ws in raw.cast<int>()) {
        if (part != 'wallpaper') setWorkspaceTheme(ctx, ws, slug);
        if (part != 'theme') {
          setWorkspaceWallpaper(ctx, slug, ws, preset['wallpaper'] as String?);
        }
      }
      if (part != 'wallpaper') ctx.settings.set('workspace_themes', true);
      if (part != 'theme') ctx.settings.set('workspace_wallpapers', true);
      ctx.automationChanged();
      await autoLocked(ctx, () async {
        final workspaces =
            (await helper(ctx, ['workspaces']))['workspaces'] as List? ?? [];
        for (final w in workspaces.whereType<Map>()) {
          if (w['active'] == true) await applyWorkspace(ctx, w['index'] as int);
        }
      });
      return {'assigned': true, 'receipt': receipt, 'appearance': true};
    },
    'presets.undo': (p) async => autoLocked(ctx, () async {
      await undo.restore(
        ctx,
        str(p, 'receipt'),
        appearance: boolParam(p, 'appearance', fallback: false),
      );
      return {'undone': true};
    }),
    'presets.autostart': (_) => autostartPresets(ctx),
  };
}

/// A split share from a request: a finite number, clamped to 0.20–0.80
/// (Columns: 0.20–0.60).
double splitParam(Object? value, String preset) {
  final split = value is num && value.isFinite ? cleanSplit(value, max: preset == 'columns' ? columnsSplitMax : splitMax) : null;
  if (split == null) throw RouteError('bad_params', 'split');
  return split;
}

Map<String, dynamic> _wmOrThrow(Map<String, dynamic>? r) {
  if (r == null) throw RouteError('unavailable', tr("the desktop did not answer"));
  final e = r['error'];
  if (e != null) throw RouteError('$e', '${r['message'] ?? e}');
  return r;
}
