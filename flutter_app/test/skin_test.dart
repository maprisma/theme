import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_theme/app.dart';
import 'package:maprisma_theme/skin.dart';
import 'package:maprisma_theme/theme.dart';
import 'package:maprisma_ui/window_style.dart';
import 'package:maprisma_theme_core/maprisma_theme_core.dart';

/// ThemeData properties as text (`#hash` ids cut), for themes built twice:
/// appTheme's slider theme holds a fresh knob shape on every build.
Map<String, String> themeText(ThemeData t) => {
  for (final p in t.copyWith(extensions: const []).toDiagnosticsNode().getProperties())
    p.name!: '${p.value}'.replaceAll(RegExp(r'#[0-9a-f]{5}'), ''),
};

List<Color> lookColors(ThemeData t) {
  final l = t.extension<Look>()!;
  return [l.bg, l.fg, l.accent, l.muted, l.dim, l.selection, l.selectionFg, l.red];
}

void main() {
  // Adapter tests: palette, ids and the panel recipe are the kit's
  // (maprisma_ui 0.7.0, tested there against this app's old skin.dart); here
  // only Maprisma Theme's own choices are pinned: its tweaks, its desktop
  // colours, labels via tr and its accent swatch.
  group('kit App Skins with the Theme tweaks', () {
    const colors = {'background': '#eff1f5', 'foreground': '#4c4f69', 'accent': '#1e66f5'};
    final bases = {
      'light': appTheme(Brightness.light, colors, 10),
      'dark square': appTheme(Brightness.dark, const {'background': '#101010', 'foreground': '#eeeeee', 'accent': '#3366ff'}, 0),
      'plain': appTheme(Brightness.light, const {}, 20),
      // No Corners and no Look: radius 12, control min(12, 8), red from the scheme.
      'bare': ThemeData(useMaterial3: true),
    };

    test('applySkinToTheme is the kit applySkin with the Theme tweaks', () {
      for (final entry in bases.entries) {
        final base = entry.value;
        final prev = base.extension<Look>();
        for (final radius in const <double?>[null, 6]) {
          for (final id in appSkins.skip(1)) {
            final kit = applySkin(
              base,
              id,
              radius: radius ?? base.extension<Corners>()?.radius ?? 12,
              controlRadius: base.extension<Corners>()?.control,
              tweaks: SkinTweaks(
                recipe: SkinRecipe.panel,
                inputs: SkinInputs.untouched,
                hoverFocus: true,
                snackBarOnSelection: true,
                onLook: (c) => Look(
                  bg: c.background,
                  fg: c.foreground,
                  accent: c.accent,
                  muted: c.muted,
                  dim: c.dim,
                  selection: c.selection,
                  selectionFg: c.selectionForeground,
                  red: prev?.red ?? c.error,
                ),
              ),
            );
            final app = applySkinToTheme(base, id, radius: radius);
            final reason = '${entry.key} $id r=$radius';
            expect(app.copyWith(extensions: const []) == kit.copyWith(extensions: const []), isTrue, reason: reason);
            expect(app.extension<AppSkin>(), kit.extension<AppSkin>(), reason: reason);
            expect(lookColors(app), lookColors(kit), reason: reason);
            expect(app.extensions.keys.toSet(), kit.extensions.keys.toSet(), reason: reason);
          }
        }
      }
    });

    test('appTheme merges the skin desktop colours with selection mix 0.28', () {
      // red/green/orange/yellow are no skin colours: merged, they stay the desktop's.
      const desktop = {...colors, 'red': '#c01c28', 'green': '#26a269', 'orange': '#e66100', 'yellow': '#c88d00'};
      for (final id in appSkins.skip(1)) {
        final merged = {...desktop, ...skinStyle(id)!.desktopColors(selectionMix: 0.28)};
        final app = appTheme(Brightness.light, desktop, 10, skin: id);
        final expected = applySkinToTheme(appTheme(Brightness.light, merged, 10), id);
        expect(themeText(app), themeText(expected), reason: id);
        expect(lookColors(app), lookColors(expected), reason: id);
        expect(app.colorScheme.error, const Color(0xffc01c28), reason: id);
        expect(app.extension<Look>()!.red, const Color(0xffc01c28), reason: id);
        final marks = app.extension<MarkColors>()!;
        expect([marks.running, marks.update, marks.fresh], const [Color(0xff26a269), Color(0xffe66100), Color(0xffc88d00)], reason: id);
      }
    });

    test('skin labels come from the app catalog', () {
      addTearDown(() => languageSetting = 'auto');
      languageSetting = 'de';
      expect(skinLabel('cozy', tr), 'Gemütlich');
      expect(skinLabel('native', tr), 'Nativ');
      expect(skinLabel('zen', tr), 'Zen');
      expect(skinLabel(followSkin, tr), tr('Follow Maprisma'));
    });

    test('normalizeAppSkin defaults to follow and normalizes known skins', () {
      expect(normalizeAppSkin(null), followSkin);
      expect(normalizeAppSkin(''), followSkin);
      expect(normalizeAppSkin('  '), followSkin);
      expect(normalizeAppSkin('follow'), followSkin);
      expect(normalizeAppSkin(' FOLLOW '), followSkin);
      expect(normalizeAppSkin('Cozy'), 'cozy');
      expect(normalizeAppSkin('native'), 'native');
      expect(normalizeAppSkin('unknown-skin'), 'native');
    });

    test('resolveAppSkin resolves follow against globalSkin and keeps explicit skins', () {
      expect(resolveAppSkin(null, globalSkin: 'cozy'), 'cozy');
      expect(resolveAppSkin('follow', globalSkin: 'terminal'), 'terminal');
      expect(resolveAppSkin('follow', globalSkin: 'unknown'), 'native');
      expect(resolveAppSkin('synthwave', globalSkin: 'cozy'), 'synthwave');
      expect(resolveAppSkin('native', globalSkin: 'cozy'), 'native');

      final temp = Directory.systemTemp.createTempSync('maprisma-global-skin-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final env = {'XDG_CONFIG_HOME': temp.path};
      expect(resolveAppSkin(null, env: env), 'native');
    });
  });

  group('applySkinToTheme and withWindowAlpha composition', () {
    test('native returns base theme untouched', () {
      final base = appTheme(Brightness.light, {'background': '#eff1f5', 'foreground': '#4c4f69', 'accent': '#1e66f5'}, 12);
      final themed = applySkinToTheme(base, 'native');
      expect(identical(themed, base), isTrue);
      expect(themed.colorScheme.surface, const Color(0xffeff1f5));
      expect(themed.extension<AppSkin>(), isNull);
    });

    test('non-native skin overrides palette, Look extension, card border, and composes with withWindowAlpha', () {
      final base = appTheme(Brightness.light, {'background': '#eff1f5', 'foreground': '#4c4f69', 'accent': '#1e66f5'}, 10);
      final terminal = skinStyle('terminal')!;
      final themed = applySkinToTheme(base, 'terminal', radius: 10);

      expect(themed.brightness, Brightness.dark);
      expect(themed.colorScheme.surface, terminal.windowBg);
      expect(themed.colorScheme.onSurface, terminal.foreground);
      expect(themed.colorScheme.primary, terminal.accent);
      expect(themed.colorScheme.outlineVariant, terminal.borderTint.withValues(alpha: 0.42));
      expect(themed.extension<Look>()?.bg, terminal.windowBg);
      expect(themed.extension<Look>()?.accent, terminal.accent);
      expect(themed.extension<AppSkin>()?.skin, 'terminal');

      final shape = themed.cardTheme.shape! as RoundedRectangleBorder;
      expect(shape.side.color, terminal.borderTint.withValues(alpha: 0.48));
      expect(shape.side.width, terminal.borderWidth);
      expect(themed.cardTheme.color!.a, closeTo(1.0, 0.001));

      final glassy = withWindowAlpha(themed, glassyAlpha);
      expect(glassy.scaffoldBackgroundColor.a, closeTo(glassyAlpha, 0.001));
      expect(glassy.cardTheme.color!.a, closeTo((1 + glassyAlpha) / 2, 0.001));
      expect(glassy.colorScheme.surfaceContainer.a, closeTo((1 + glassyAlpha) / 2, 0.001));
      expect(glassy.colorScheme.primary, terminal.accent);
    });
  });

  group('Settings page App skin control', () {
    late Directory root;
    late CoreService core;
    setUp(() {
      root = Directory.systemTemp.createTempSync('maprisma-skin-');
      final env = {'HOME': '${root.path}/home', 'XDG_RUNTIME_DIR': '${root.path}/run', 'PATH': '/usr/bin'};
      final paths = Paths.fromEnvironment(env, share: '${root.path}/share');
      Directory(paths.systemThemes).createSync(recursive: true);
      Directory(paths.templates).createSync(recursive: true);
      core = CoreService(environment: env, paths: paths, desktop: FakeDesktop(id: 'hyprland', name: 'Hyprland', terminalName: null));
    });
    tearDown(() => root.deleteSync(recursive: true));

    testWidgets('selecting a skin updates theme live and persists via settings.set', (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final look = <String, dynamic>{
        'desktop': 'hyprland',
        'colors': {'background': '#eff1f5', 'accent': '#1e66f5', 'foreground': '#4c4f69'},
        'is_dark': false,
        'corner_radius': 12,
      };
      Future<Map<String, dynamic>> call(String method, [Map<String, dynamic> params = const {}]) async =>
          method == 'desktop.look' ? look : core.call(method, params);

      ThemeData currentTheme() => tester.widget<MaterialApp>(find.byType(MaterialApp)).theme!;
      Future<void> until(bool Function() done) async {
        for (var i = 0; i < 50 && !done(); i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await tester.pump();
        }
      }

      await tester.pumpWidget(MaprismaThemeApp(call: call));
      await until(() => find.byType(MaterialApp).evaluate().isNotEmpty && currentTheme().colorScheme.surface == const Color(0xffeff1f5));
      expect(currentTheme().colorScheme.surface, const Color(0xffeff1f5));

      await tester.tap(find.byIcon(Icons.settings_outlined));
      await tester.pumpAndSettle();
      await until(() => find.byKey(const ValueKey('settings-skin')).evaluate().isNotEmpty);

      await tester.tap(find.byKey(const ValueKey('settings-skin')));
      await tester.pumpAndSettle();
      for (final label in ['Follow Maprisma', 'Native', 'Synthwave', 'Cozy', 'Terminal', 'Disco', 'Zen']) {
        expect(find.text(label), findsWidgets);
      }
      // Each non-native skin has its accent as the swatch dot.
      for (final id in appSkins.skip(1)) {
        expect(
          find.byWidgetPredicate((w) => w is Container && w.decoration == BoxDecoration(color: skinStyle(id)!.accent, shape: BoxShape.circle)),
          findsWidgets,
          reason: id,
        );
      }

      await tester.tap(find.text('Cozy').last);
      await tester.pumpAndSettle();
      await until(() => currentTheme().colorScheme.surface == const Color(0xff21150e));

      expect(currentTheme().colorScheme.surface, const Color(0xff21150e));
      expect(currentTheme().colorScheme.primary, const Color(0xfff09a36));
      expect((await core.call('settings.get'))['settings']['skin'], 'cozy');

      await tester.tap(find.byKey(const ValueKey('settings-skin')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Native').last);
      await tester.pumpAndSettle();
      await until(() => currentTheme().colorScheme.surface == const Color(0xffeff1f5));

      expect(currentTheme().colorScheme.surface, const Color(0xffeff1f5));
      expect((await core.call('settings.get'))['settings']['skin'], 'native');

      await tester.tap(find.byKey(const ValueKey('settings-skin')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Follow Maprisma').last);
      await tester.pumpAndSettle();
      String? savedSkin;
      await until(() {
        unawaited(core.call('settings.get').then((r) => savedSkin = r['settings']['skin'] as String?));
        return savedSkin == followSkin;
      });
      expect(savedSkin, followSkin);

      final globalSkinFinder = find.byKey(const ValueKey('settings-global-skin'));
      expect(globalSkinFinder, findsOneWidget);
      await tester.tap(globalSkinFinder);
      await tester.pumpAndSettle();
      for (final label in ['Native', 'Synthwave', 'Cozy', 'Terminal', 'Disco', 'Zen']) {
        expect(find.text(label), findsWidgets);
      }
      // Close the open dropdown without modifying the host's windows.json.
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();

      await tester.pumpWidget(const SizedBox());
    });
  });
}
