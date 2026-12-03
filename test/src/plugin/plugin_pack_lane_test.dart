import 'package:agent_resource/src/pack/pack_models.dart';
import 'package:agent_resource/src/pack/pack_requests.dart';
import 'package:agent_resource/src/plugin/plugin_pack_lane.dart';
import 'package:agent_resource/src/plugin/portable_plugin_compatibility.dart'
    show PortablePluginLane;
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  PackLifecycleRequest request({
    String? pack = 'owner/repo',
    List<String> only = const ['plugins/alpha'],
    List<String> targets = const ['codex'],
    String? target,
    List<PackResourceType> resourceTypes = const [],
    bool clientInstall = false,
    bool ackClientsStopped = false,
    String? release,
    String? bump,
    bool includePrerelease = false,
    String? cwd,
    String? projectRoot,
    String? home,
    String? geminiDir,
    String? stateDir,
    String? configPath,
  }) => PackLifecycleRequest(
    operation: PackOperation.install,
    resourceType: PackResourceType.plugin,
    resourceTypes: resourceTypes,
    processWorkingDirectory: '/',
    pack: pack,
    only: only,
    targets: targets,
    target: target,
    clientInstall: clientInstall,
    ackClientsStopped: ackClientsStopped,
    release: release,
    bump: bump,
    includePrerelease: includePrerelease,
    cwd: cwd,
    projectRoot: projectRoot,
    home: home,
    geminiDir: geminiDir,
    stateDir: stateDir,
    configPath: configPath,
  );

  group('validatePluginInstallRequest', () {
    test('returns the requested lanes in order', () {
      final lanes = validatePluginInstallRequest(
        request(targets: ['codex', 'claude']),
      );
      expect(lanes, [PortablePluginLane.codex, PortablePluginLane.claude]);
    });

    test('falls back to the singular target', () {
      final lanes = validatePluginInstallRequest(
        request(targets: const [], target: 'claude'),
      );
      expect(lanes, [PortablePluginLane.claude]);
    });

    test('refuses a combined type selection', () {
      expect(
        () => validatePluginInstallRequest(
          request(resourceTypes: [PackResourceType.plugin, PackResourceType.skill]),
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('refuses a missing pack', () {
      expect(
        () => validatePluginInstallRequest(request(pack: null)),
        throwsA(isA<MambaException>()),
      );
    });

    test('refuses an empty selection', () {
      expect(
        () => validatePluginInstallRequest(request(only: const [])),
        throwsA(isA<MambaException>()),
      );
    });

    test('refuses missing targets', () {
      expect(
        () => validatePluginInstallRequest(request(targets: const [])),
        throwsA(isA<MambaException>()),
      );
    });

    test('refuses an unsupported target', () {
      expect(
        () => validatePluginInstallRequest(request(targets: ['pi'])),
        throwsA(isA<MambaException>()),
      );
    });

    test('refuses a duplicate lane', () {
      expect(
        () => validatePluginInstallRequest(request(targets: ['codex', 'codex'])),
        throwsA(isA<MambaException>()),
      );
    });

    test('refuses ack-clients-stopped without client-install', () {
      expect(
        () => validatePluginInstallRequest(request(ackClientsStopped: true)),
        throwsA(isA<MambaException>()),
      );
    });

    test('accepts ack-clients-stopped with client-install', () {
      expect(
        validatePluginInstallRequest(
          request(ackClientsStopped: true, clientInstall: true),
        ),
        isNotEmpty,
      );
    });
  });

  group('pluginContextArguments', () {
    test('forwards only the present arguments', () {
      expect(
        pluginContextArguments(request()),
        isEmpty,
      );
      expect(
        pluginContextArguments(
          request(
            release: '1.2.3',
            bump: 'minor',
            includePrerelease: true,
            cwd: '/work',
            projectRoot: '/work',
            home: '/home',
            geminiDir: '/gemini',
            stateDir: '/state',
            configPath: '/config/config.toml',
          ),
        ),
        [
          '--release', '1.2.3',
          '--bump', 'minor',
          '--include-prerelease',
          '--cwd', '/work',
          '--project-root', '/work',
          '--home', '/home',
          '--gemini-dir', '/gemini',
          '--state-dir', '/state',
          '--config', '/config/config.toml',
        ],
      );
    });
  });

  group('packRelativeOmittedLinks', () {
    test('passes links through without a subpath', () {
      expect(
        packRelativeOmittedLinks(
          subpath: null,
          omittedLinkPaths: ['plugins/alpha', 'plugins/beta'],
        ),
        ['plugins/alpha', 'plugins/beta'],
      );
    });

    test('expresses the subpath itself as dot', () {
      expect(
        packRelativeOmittedLinks(
          subpath: 'plugins',
          omittedLinkPaths: ['plugins'],
        ),
        ['.'],
      );
    });

    test('strips the subpath prefix from nested links', () {
      expect(
        packRelativeOmittedLinks(
          subpath: 'plugins',
          omittedLinkPaths: ['plugins/alpha', 'plugins/alpha/deep'],
        ),
        ['alpha', 'alpha/deep'],
      );
    });

    test('drops links outside the subpath', () {
      expect(
        packRelativeOmittedLinks(
          subpath: 'plugins',
          omittedLinkPaths: ['other/alpha', 'plugins/beta'],
        ),
        ['beta'],
      );
    });

    test('folds case like the catalog parser', () {
      expect(
        packRelativeOmittedLinks(
          subpath: 'Plugins',
          omittedLinkPaths: ['plugins/Alpha'],
        ),
        ['Alpha'],
      );
    });
  });
}
