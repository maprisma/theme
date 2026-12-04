import 'dart:convert';
import 'dart:io';

import 'package:maprisma_theme_core/maprisma_theme_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support.dart';

void main() {
  late Directory dir;
  late String file;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('maprisma-theme-shared-ai-');
    file = p.join(dir.path, 'config/maprisma-ai/settings.json');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  void put(String text) => File(file)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);

  test('the file sits in XDG_CONFIG_HOME (else ~/.config)/maprisma-ai', () {
    final home = p.join(dir.path, 'home');
    expect(Paths.fromEnvironment({'HOME': home}, share: dir.path).sharedAiSettings,
        '$home/.config/maprisma-ai/settings.json');
    expect(Paths.fromEnvironment({'HOME': home, 'XDG_CONFIG_HOME': '/x/cfg'}, share: dir.path).sharedAiSettings,
        '/x/cfg/maprisma-ai/settings.json');
    expect(Paths.fromEnvironment({'HOME': home, 'XDG_CONFIG_HOME': 'relative'}, share: dir.path).sharedAiSettings,
        '$home/.config/maprisma-ai/settings.json');
  });

  test('read: missing file is null; broken file or values are auto; ids pass', () {
    expect(readSharedHelper(file), isNull);
    for (final (text, want) in [
      ('not json', 'auto'),
      ('[1,2]', 'auto'),
      ('{}', 'auto'),
      ('{"helper": 7}', 'auto'),
      ('{"helper": ""}', 'auto'),
      ('{"helper": "-rf"}', 'auto'),
      ('{"helper": "has space"}', 'auto'),
      ('{"helper": "${'a' * 261}"}', 'auto'),
      ('{"helper": "auto"}', 'auto'),
      ('{"helper": "claude"}', 'claude'),
      ('{"helper": "pi:ollama/qwen3:8b"}', 'pi:ollama/qwen3:8b'),
      ('{"helper": "x@y+z.1-2_3"}', 'x@y+z.1-2_3'),
      ('{"helper": "${'a' * 260}"}', 'a' * 260),
    ]) {
      put(text);
      expect(readSharedHelper(file), want, reason: text);
    }
  });

  test('migration: the old own choice counts only while the shared file is absent', () {
    expect(effectiveSharedHelper(file, 'codex'), 'codex');
    expect(effectiveSharedHelper(file, null), 'auto');
    expect(effectiveSharedHelper(file, 'bad id!'), 'auto');
    expect(File(file).existsSync(), isFalse, reason: 'reading never writes the shared file');
    put('{"helper": "auto"}');
    expect(effectiveSharedHelper(file, 'codex'), 'auto');
    put('{"helper": "nope nope"}');
    expect(effectiveSharedHelper(file, 'codex'), 'auto', reason: 'a present file wins, even broken');
  });

  test('write: atomic, private, keeps unknown keys, refuses bad values', () {
    writeSharedHelper(file, 'gemini');
    expect(jsonDecode(File(file).readAsStringSync()), {'helper': 'gemini'});
    expect(File(file).statSync().mode & 511, 384);
    expect(Directory(p.dirname(file)).statSync().mode & 511, 448);
    put('{"helper": "x", "model": {"a": 1}, "other": [1]}');
    Process.runSync('chmod', ['755', p.dirname(file)]);
    writeSharedHelper(file, 'auto');
    expect(jsonDecode(File(file).readAsStringSync()), {'helper': 'auto', 'model': {'a': 1}, 'other': [1]});
    expect(Directory(p.dirname(file)).statSync().mode & 511, 448);
    expect(Directory(p.dirname(file)).listSync().map((e) => p.basename(e.path)), unorderedEquals(['settings.json', 'settings.lock']),
        reason: 'no temporary file left');
    for (final bad in ['', 'a b', '-x', '../x', 'a' * 261]) {
      expect(() => writeSharedHelper(file, bad), throwsArgumentError, reason: bad);
    }
    expect(readSharedHelper(file), 'auto');
  });

  test('resolve (maprisma-kit 0.3.3): a chosen helper only while ready; auto local first, Ollama next, agents last', () {
    expect(resolveSharedHelper('auto', ['a', 'b']), 'a', reason: 'agents only: the list order');
    expect(resolveSharedHelper('', ['a', 'b']), 'a');
    expect(resolveSharedHelper('b', ['a', 'b']), 'b');
    expect(resolveSharedHelper('gone', ['a', 'b']), isNull);
    expect(resolveSharedHelper('ollama:qwen', ['claude', 'codex']), isNull, reason: 'a chosen model that is down: no cloud agent');
    expect(resolveSharedHelper('llama:m', ['ollama:y', 'claude']), isNull, reason: 'a chosen llama-server model that is down: not Ollama');
    expect(resolveSharedHelper('auto', ['claude', 'ollama:y', 'lmstudio:x']), 'lmstudio:x');
    expect(resolveSharedHelper('auto', ['claude', 'ollama:y']), 'ollama:y', reason: 'Ollama after llama-server / LM Studio, before agents');
    expect(resolveSharedHelper('auto', ['pi:ollama/qwen3', 'claude']), 'pi:ollama/qwen3', reason: 'pi on a model server is an agent');
    expect(resolveSharedHelper('auto', []), isNull);
    expect(resolveSharedHelper('b', []), isNull);
    expect(isLocalServerHelperId('llama:m'), isTrue);
    expect(isLocalServerHelperId('lmstudio:m'), isTrue);
    expect(isLocalServerHelperId('ollama:m'), isFalse, reason: 'Ollama can forward to a cloud model');
    expect(isOllamaServerHelperId('ollama:m'), isTrue);
    expect(isLocalServerHelperId('pi'), isFalse);
    expect(isLocalServerHelperId('pi:llama/gemma-3'), isFalse, reason: 'an AI agent is never local');
    expect(orderSharedHelperIds(['claude', 'ollama:y', 'pi', 'llama:m']), ['llama:m', 'ollama:y', 'claude', 'pi']);
  });

  group('routes', () {
    late TestEnv env;
    late String shared;
    setUp(() {
      env = TestEnv.create();
      shared = env.paths.sharedAiSettings;
      expect(shared, startsWith(env.root.path), reason: 'never the real config');
      for (final c in ['copilot', 'cursor-agent']) {
        final f = File('${env.paths.home}/.local/bin/$c')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('#!/bin/sh\n');
        Process.runSync('chmod', ['755', f.path]);
      }
    });
    tearDown(() => env.dispose());

    Future<List<String>> readyIds() async {
      final h = await env.core.call('ask.helpers');
      return [for (final x in (h['helpers'] as List).cast<Map>()) if (x['signed_in'] == true) x['id'] as String];
    }

    test('ask.helpers follows the shared file; a chosen helper that is not ready is not available', () async {
      final ready = await readyIds();
      expect(ready, containsAll(['cursor-agent', 'copilot']));
      var h = await env.core.call('ask.helpers');
      expect((h['choice'], h['chosen']), ('auto', ready.first));

      await env.core.call('settings.set', {'key': 'ask_ai_helper', 'value': 'copilot'});
      h = await env.core.call('ask.helpers');
      expect((h['choice'], h['chosen']), ('copilot', 'copilot'), reason: 'old own choice while no shared file');
      expect(File(shared).existsSync(), isFalse);

      File(shared)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('{"helper": "cursor-agent"}');
      h = await env.core.call('ask.helpers');
      expect((h['choice'], h['chosen']), ('cursor-agent', 'cursor-agent'), reason: 'read again on every call');

      File(shared).writeAsStringSync('{"helper": "grok"}');
      h = await env.core.call('ask.helpers');
      expect((h['choice'], h['chosen']), ('grok', null), reason: 'not installed: no other helper');
      expect(h['unavailable'], 'Grok is not available');
      await env.core.call('settings.set', {'key': 'ask_ai', 'value': true});
      await expectLater(
        env.core.call('ask.run', {'helper': ready.first, 'request': 'a calm dark theme'}),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'not_ready').having((e) => e.message, 'message', 'Grok is not available')),
      );
      env.addTheme('nord');
      await expectLater(
        env.core.call('ask.wallpapers', {'helper': ready.first, 'request': 'forest', 'slug': 'nord'}),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'not_ready')),
      );

      File(shared).writeAsStringSync('{"helper": "auto"}');
      h = await env.core.call('ask.helpers');
      expect((h['choice'], h['chosen'], h['unavailable']), ('auto', ready.first, null));
    });

    test('ask.choose writes the shared file (keeping its other keys), not the own settings', () async {
      File(shared)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('{"helper": "auto", "manager": true}');
      await env.core.call('ask.choose', {'helper': 'copilot'});
      expect(jsonDecode(File(shared).readAsStringSync()), {'helper': 'copilot', 'manager': true});
      expect((await env.core.call('ask.helpers'))['chosen'], 'copilot');
      expect(env.core.ctx.settings.get('ask_ai_helper'), isNull);
      await env.core.call('ask.choose', {'helper': 'auto'});
      expect(jsonDecode(File(shared).readAsStringSync())['helper'], 'auto');
      await expectLater(env.core.call('ask.choose', {'helper': 'bad id'}), throwsA(anything));
      await expectLater(env.core.call('ask.choose', {}), throwsA(anything));
      expect(jsonDecode(File(shared).readAsStringSync())['helper'], 'auto');
    });
  });
}
