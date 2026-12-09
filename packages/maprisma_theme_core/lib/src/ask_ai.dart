/// Ask AI's generic runner & helper discovery for Maprisma Theme, backed by `maprisma_core_kit`.
library;

import 'package:maprisma_core_kit/ai.dart' as kit;

import 'i18n.dart';

export 'package:maprisma_core_kit/ai.dart'
    show
        AskError,
        Helper,
        LocalModel,
        askTimeout,
        canSearchWeb,
        catalogEnv,
        codexOff,
        folderSize,
        helperEnv,
        jailArgv,
        localHelperId,
        localHosts,
        localJson,
        localKey,
        localModelOf,
        localState,
        maxAnswerBytes,
        ollamaPort,
        portIsTrusted,
        realBinary,
        removeWork,
        unchunk,
        withWebTools,
        workMax;

List<kit.Helper> get helpers => kit.askHelpers(appName: 'Maprisma Theme', fmt: trf);

List<kit.Helper> helpersFrom(kit.HelpersCatalog catalog) =>
    kit.askHelpersFrom(catalog, appName: 'Maprisma Theme', fmt: trf);

kit.Helper? helperFor(String id) => kit.askHelperFor(id, helpers: helpers);

String helperDestination(String name, kit.LocalModel? server) => server == null
    ? name
    : trf('{0} through the model server “{1}” at {2}', [
        name,
        server.provider,
        '${server.host.contains(':') ? '[${server.host}]' : server.host}:${server.port}',
      ]);

String forwardWarning(String helperName) => trf(
  '{0} may pass your question on to other services (for example a cloud model); Maprisma Theme cannot check this.',
  [helperName],
);

String serverDownMessage(kit.LocalModel m) {
  if (m.port == kit.ollamaPort || m.provider.toLowerCase().contains('ollama')) return tr('Ollama is not running');
  return trf('your model server ({0}) is not running', [m.provider]);
}

/// Theme's [kit.AskRunner] preserving Theme's provider-named server-down wording.
final class AskRunner extends kit.AskRunner {
  AskRunner({required super.home, required super.environment})
    : super(tempPrefix: 'maprisma-theme-ask-', appName: 'Maprisma Theme', fmt: trf);

  @override
  Future<void> ensureLocalServer(kit.LocalModel m) async {
    if (kit.localHosts.contains(m.host) && await kit.portOpen(m.host, m.port)) {
      if ((trustPort ?? kit.portIsTrusted)(m.port) != true) {
        throw kit.AskError(trf('port {0} is not your model server: not used', [m.port]));
      }
      return;
    }
    throw kit.HelperUnavailable(m.provider, message: serverDownMessage(m));
  }
}

Future<List<Map<String, dynamic>>> helperStates(String home, Map<String, String> environment) async {
  final states = await kit.discoverAskHelpers(
    home: home,
    environment: environment,
    appName: 'Maprisma Theme',
    fmt: trf,
    orderAutomatically: false,
  );
  return [
    for (final s in states)
      () {
        final id = s['id'] as String;
        final name = s['name'] as String;
        final server = kit.localModelOf(id, home);
        final modelServer = server != null;
        final note = s['note'] as String? ?? '';
        final bwrapMissing = note.contains('bubblewrap (bwrap)');
        return {
          ...s,
          'local': false,
          'model_server': modelServer,
          'server': server,
          'destination': helperDestination(name, server),
          'note': bwrapMissing ? note : (modelServer ? forwardWarning(name) : note),
        };
      }(),
  ];
}
