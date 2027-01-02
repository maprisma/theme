import 'dart:io';

import 'package:maprisma_theme_core/maprisma_theme_core.dart';
import 'package:maprisma_theme_core/src/desktop_cosmic.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  late TestEnv env;
  late CosmicDesktop desktop;
  late String first, second, shared, dark, light, mode;

  setUp(() {
    env = TestEnv.create();
    desktop = CosmicDesktop(env.paths, const {});
    final theme = env.addTheme('test', wallpapers: ['a.png', 'b.png']);
    File('$theme/preview.png').writeAsBytesSync(tinyPng);
    first = '$theme/backgrounds/a.png';
    second = '$theme/backgrounds/b.png';
    final cosmic = env.paths.cosmicConfig;
    shared = '$cosmic/com.system76.CosmicBackground/v1';
    dark = '$cosmic/com.system76.CosmicBackground.Dark/v1';
    light = '$cosmic/com.system76.CosmicBackground.Light/v1';
    mode = '$cosmic/com.system76.CosmicTheme.Mode/v1/is_dark';
  });
  tearDown(() => env.dispose());

  String entry(String path) => '(output: "all", source: Path("$path"), transition_duration: 500, scaling_mode: Fit,)';

  test('shared cosmic-bg config still works without mode directories', () async {
    expect(await desktop.setWallpaper(first), isTrue);
    expect(ronField(File('$shared/all').readAsStringSync(), 'source'), first);
    expect(desktop.wallpaper(), first);
    expect(Directory(dark).existsSync(), isFalse);
    expect(Directory(light).existsSync(), isFalse);
  });

  test('read and write only the active mode, including immediately after a mode switch', () async {
    writeText('$shared/all', entry('/stale.png'));
    writeText('$dark/all', entry('/dark.png'));
    writeText('$light/all', entry('/light.png'));
    writeText('$dark/same-on-all', 'false');
    writeText(mode, 'true');
    expect(desktop.wallpaper(), '/dark.png');
    expect(await desktop.setWallpaper(first), isTrue);
    expect(File('$dark/all').readAsStringSync(), entry(first));
    expect(File('$dark/same-on-all').readAsStringSync(), 'true');
    expect(File('$light/all').readAsStringSync(), entry('/light.png'));
    writeText(mode, 'false\n');
    expect(desktop.wallpaper(), '/light.png');
    expect(await desktop.setWallpaper(second), isTrue);
    expect(File('$light/all').readAsStringSync(), entry(second));
    expect(File('$dark/all').readAsStringSync(), entry(first));
    expect(File('$shared/all').readAsStringSync(), entry('/stale.png'));
  });

  test('preview restores its original mode even if COSMIC switches modes', () async {
    writeText('$dark/all', entry('/dark.png'));
    writeText('$dark/same-on-all', 'false');
    writeText('$light/all', entry('/light.png'));
    final snapshot = await desktop.snapshotBackground();
    expect(await desktop.setWallpaper(first), isTrue);
    expect(File('$dark/all').readAsStringSync(), entry(first));
    writeText(mode, 'false');
    expect(await desktop.restoreBackground(snapshot), isTrue);
    expect(File('$dark/all').readAsStringSync(), entry('/dark.png'));
    expect(File('$dark/same-on-all').readAsStringSync(), 'false');
    expect(desktop.wallpaper(), '/light.png');
  });

  test('Settings can apply a recorded wallpaper when COSMIC still shows another one', () async {
    final core = CoreService(environment: env.core.ctx.environment, paths: env.paths, desktop: desktop);
    core.ctx.current.save(slug: 'test', wallpaper: first);
    writeText('$shared/all', entry(first));
    writeText('$dark/all', entry(second));
    Future<Map> card() async => ((await core.call('themes.brief'))['themes'] as List).single as Map;
    expect((await card())['pinned_wallpaper'], second);
    final result = await core.call('wallpapers.set', {'slug': 'test', 'path': first});
    expect(result['set'], isTrue);
    expect(File('$dark/all').readAsStringSync(), entry(first));
    expect((await card())['pinned_wallpaper'], first);
  });
}
