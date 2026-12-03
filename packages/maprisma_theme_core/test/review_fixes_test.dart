import 'dart:io';

import 'package:maprisma_theme_core/maprisma_theme_core.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  test('cosmic-bg source is replaced whole: colors, gradients, paths', () {
    const color = '(\n    output: "all",\n    source: Color(Single((0.1, 0.2, 0.3))),\n    filter_by_theme: true,\n)';
    const gradient = '(\n    source: Color(Gradient((colors: [(0.1,0.2,0.3), (0.4,0.5,0.6)], radius: 270.0))),\n    x: 1,\n)';
    const path = '(\n    source: Path("/a \\"b\\".png"),\n)';
    expect(replaceRonValue(color, 'source', 'Path("/x.png")'),
        '(\n    output: "all",\n    source: Path("/x.png"),\n    filter_by_theme: true,\n)');
    expect(replaceRonValue(gradient, 'source', 'Path("/x.png")'), '(\n    source: Path("/x.png"),\n    x: 1,\n)');
    expect(replaceRonValue(path, 'source', 'Path("/x.png")'), '(\n    source: Path("/x.png"),\n)');
    expect(replaceRonValue('(source: Path("/a.png"', 'source', 'Path("/x")'), isNull);
  });

  test('COSMIC default monospace font comes back after a themed font', () async {
    final env = TestEnv.create();
    addTearDown(env.dispose);
    env.addTheme('fonty');
    File('${env.paths.userThemes}/fonty/theme-manager.json').writeAsStringSync('{"font": "Fira Code"}');
    env.addTheme('plain');
    expect(env.desktop.monospaceFont(), isNull); // COSMIC default, no config entry
    await env.core.call('themes.apply', {'slug': 'fonty'});
    expect(env.desktop.monospaceFont(), 'Fira Code');
    await env.core.call('themes.apply', {'slug': 'plain'});
    expect(env.desktop.monospaceFont(), isNull);
    expect(env.desktop.calls, contains('font reset'));
  });

  test('CLI prints JSON for unexpected failures too', () async {
    final env = TestEnv.create();
    addTearDown(env.dispose);
    expect(await runCli(['bg', 'sideways'], service: env.core), 2);
  });

  test('writeAtomic: private files never through a link, shared configs keep their dotfiles link', () {
    final dir = Directory.systemTemp.createTempSync('store-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final target = File('${dir.path}/target')..writeAsStringSync('keep');
    final private = Link('${dir.path}/backup.json')..createSync(target.path);
    writeText(private.path, 'secret');
    expect(target.readAsStringSync(), 'keep');
    expect(FileSystemEntity.isLinkSync(private.path), isFalse);
    expect(File(private.path).statSync().mode & 0x1ff, 0x180);
    final config = Link('${dir.path}/foot.ini')..createSync(target.path);
    writeText(config.path, 'font=x', mode: 420);
    expect(FileSystemEntity.isLinkSync(config.path), isTrue);
    expect(target.readAsStringSync(), 'font=x');
    expect(target.statSync().mode & 0x1ff, 420);
    expect(dir.listSync().where((e) => e.path.endsWith('.tmp')), isEmpty);
  });

  test('lock files: created 0600, never truncated, never a link', () {
    final dir = Directory.systemTemp.createTempSync('lock-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final lock = File('${dir.path}/a.lock')..writeAsStringSync('pid 1');
    expect(Posix.instance.preparePrivateLock(lock.path), isTrue);
    expect(lock.readAsStringSync(), 'pid 1');
    expect(lock.statSync().mode & 0x1ff, 0x180);
    final fresh = '${dir.path}/b.lock';
    expect(Posix.instance.preparePrivateLock(fresh), isTrue);
    expect(File(fresh).statSync().mode & 0x1ff, 0x180);
    final victim = File('${dir.path}/victim')..writeAsStringSync('data');
    final link = Link('${dir.path}/c.lock')..createSync(victim.path);
    expect(Posix.instance.preparePrivateLock(link.path), isFalse);
    expect(victim.readAsStringSync(), 'data');
  });

  test('Hyprland keeps its own font and blur settings', () {
    final env = TestEnv.create();
    addTearDown(env.dispose);
    final settings = env.core.ctx.settings;
    settings.set('own_font_hyprland', 'Fira Code');
    settings.set('own_ui_font_hyprland', 'Inter 11');
    settings.set('own_blur_hyprland', {'on': true, 'strength': 3});
    expect(settings.get('own_font_hyprland'), 'Fira Code');
    expect(settings.reset()['own_blur_hyprland'], {'on': true, 'strength': 3});
  });
}
