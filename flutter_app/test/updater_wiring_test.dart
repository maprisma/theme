import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_core_kit/net.dart';
import 'package:maprisma_theme/app.dart';
import 'package:maprisma_ui/update.dart';

final class _FakeFetcher implements Fetcher {
  _FakeFetcher(this.replies);
  final Map<String, Reply> replies;

  @override
  Future<Reply> get(
    String url, {
    Map<String, String> headers = const {},
    int maxBytes = 8 << 20,
    String? etag,
  }) async => replies[url] ?? Reply(404, '');
}

void main() {
  testWidgets('UpdateHeaderButton opens Settings on Updates section with UpdateSettingsSection', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final tmp = Directory.systemTemp.createTempSync('theme-updater-test-');
    addTearDown(() => tmp.deleteSync(recursive: true));

    final updater = Updater(
      UpdateApp(
        id: 'theme',
        repo: 'maprisma/theme',
        assetPrefix: 'Maprisma-Theme',
        version: '0.8.9',
      ),
      fetcher: _FakeFetcher({
        defaultReleasesUrl: Reply(
          200,
          jsonEncode({
            'ok': true,
            'repos': {
              'maprisma/theme': {
                'version': 'v0.9.0',
                'releaseUrl': 'https://github.com/maprisma/theme/releases/tag/v0.9.0',
              },
            },
          }),
        ),
        defaultCompatFeedUrl: Reply(200, jsonEncode({'schema': 1, 'advisories': []})),
      }),
      paths: UpdatePaths(configFile: '${tmp.path}/updates.json', cacheDir: '${tmp.path}/cache'),
      environment: const {'XDG_CURRENT_DESKTOP': 'COSMIC'},
      runCommand: (_, {timeout = const Duration(seconds: 2), maxBytes = 256 * 1024, okCodes = const {0}}) async => null,
    );
    addTearDown(updater.dispose);

    Future<Map<String, dynamic>> call(String method, [Map<String, dynamic> params = const {}]) async => switch (method) {
      'desktop.info' => {
        'id': 'cosmic',
        'name': 'COSMIC',
        'terminal': 'COSMIC Terminal',
        'caps': ['appearance', 'wallpaper', 'shortcuts', 'panel', 'workspaces'],
      },
      'desktop.look' => {'colors': {}, 'fonts': {}, 'is_dark': true},
      'settings.get' => {'settings': {'language': 'en'}},
      'themes.list' => {'themes': []},
      'apps.list' => {'apps': []},
      'auto.schedule' => {'schedule': {}},
      'shortcuts.list' => {'available': true, 'globals': [], 'themes': []},
      'ask.helpers' => {'helpers': []},
      'health.get' => {},
      _ => {},
    };

    await tester.pumpWidget(MaprismaThemeApp(call: call, updater: updater));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('maprisma-update-header-button')), findsNothing);

    await tester.runAsync(() => updater.checkNow(force: true));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('maprisma-update-header-button')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('maprisma-update-header-button')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('maprisma-update-menu-settings')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('maprisma-update-settings-section')), findsOneWidget);
    expect(find.textContaining('0.8.9'), findsOneWidget);
  });
}
