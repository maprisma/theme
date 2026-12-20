import 'dart:io';

import 'package:maprisma_theme_core/maprisma_theme_core.dart';
import 'package:maprisma_theme_core/src/desktop_gnome.dart';
import 'package:maprisma_theme_core/src/desktops.dart';
import 'package:maprisma_theme_core/src/looks.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;
  late Paths paths;
  setUp(() {
    root = Directory.systemTemp.createTempSync('maprisma-theme-gnome-');
    paths = Paths.fromEnvironment({'HOME': '${root.path}/home'}, share: '${root.path}/share');
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('selectDesktop picks GnomeDesktop for ubuntu:GNOME and MAPRISMA_THEME_DESKTOP=gnome', () {
    final d1 = selectDesktop(paths, {'XDG_CURRENT_DESKTOP': 'ubuntu:GNOME'});
    expect(d1, isA<GnomeDesktop>());
    expect(d1.id, 'gnome');
    expect(d1.name, 'GNOME');
    expect(FontRole.mono.ownKey(d1), 'own_font_gnome');
    expect(FontRole.ui.ownKey(d1), 'own_ui_font_gnome');
    expect(ownBlurKey(d1), 'own_blur_gnome');

    final d2 = selectDesktop(paths, {'MAPRISMA_THEME_DESKTOP': 'gnome', 'XDG_CURRENT_DESKTOP': 'COSMIC'});
    expect(d2, isA<GnomeDesktop>());
  });

  test('nearestGnomeAccent maps hex colors to GNOME accent names', () {
    expect(GnomeDesktop.nearestGnomeAccent('#3584e4'), 'blue');
    expect(GnomeDesktop.nearestGnomeAccent('#e62d42'), 'red');
    expect(GnomeDesktop.nearestGnomeAccent('#3a944a'), 'green');
    expect(GnomeDesktop.nearestGnomeAccent('not-hex'), isNull);
  });

  test('GnomeDesktop reads, validates wallpapers, caches fonts, and writes via gsettings', () async {
    final bin = Directory('${paths.home}/.local/bin')..createSync(recursive: true);
    final log = File('${paths.home}/gsettings.log');
    final fake = File('${bin.path}/gsettings')
      ..writeAsStringSync('''#!/bin/sh
echo "\$@" >> "${log.path}"
if [ "\$1" = "get" ] && [ "\$2" = "org.gnome.desktop.interface" ] && [ "\$3" = "color-scheme" ]; then
  echo "'prefer-dark'"
elif [ "\$1" = "get" ] && [ "\$2" = "org.gnome.desktop.background" ] && [ "\$3" = "picture-uri-dark" ]; then
  echo "'file:///tmp/wall.png'"
elif [ "\$1" = "get" ] && [ "\$2" = "org.gnome.desktop.interface" ] && [ "\$3" = "font-name" ]; then
  echo "'Adwaita Sans 11'"
fi
''');
    Process.runSync('chmod', ['+x', fake.path]);

    // Valid 1x1 PNG
    final wall = File('${root.path}/new wall.png')
      ..writeAsBytesSync(const [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
      ]);
    final badText = File('${root.path}/not-an-image.png')..writeAsStringSync('hello');

    var now = DateTime(2026, 12, 20, 20, 0);
    // Intentionally omit /usr/bin so `timeout` is not on PATH; gsettings still runs directly.
    final gnome = GnomeDesktop(paths, {'PATH': '${bin.path}:/bin', 'HOME': paths.home}, clock: () => now);
    expect(gnome.caps, containsAll([Cap.appearance, Cap.wallpaper, Cap.fonts, Cap.uiFont, Cap.icons]));
    expect(gnome.wallpaper(), '/tmp/wall.png');

    // Font read is cached for 30 s.
    expect(gnome.interfaceFont(), 'Adwaita Sans');
    expect(gnome.interfaceFont(), 'Adwaita Sans');
    now = now.add(const Duration(seconds: 31));
    expect(gnome.interfaceFont(), 'Adwaita Sans');

    // Wallpaper validation rejects relative paths and non-images.
    expect(await gnome.setWallpaper('relative.png'), isFalse);
    expect(await gnome.setWallpaper(badText.path), isFalse);
    expect(await gnome.setWallpaper(wall.path), isTrue);
    expect(await gnome.applyColors({'background': '#1e1e2e', 'accent': '#3584e4'}), isTrue);

    final calls = log.readAsStringSync();
    expect(calls, contains('set org.gnome.desktop.background picture-uri ${Uri.file(wall.path)}'));
    expect(calls, contains('set org.gnome.desktop.interface color-scheme prefer-dark'));
    expect(calls, contains('set org.gnome.desktop.interface accent-color blue'));
    expect('get org.gnome.desktop.interface font-name'.allMatches(calls).length, 2);
  });
}
