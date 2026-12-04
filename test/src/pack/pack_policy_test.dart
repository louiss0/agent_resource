import 'package:agent_resource/src/pack/pack_configuration.dart';
import 'package:agent_resource/src/pack/pack_models.dart';
import 'package:agent_resource/src/pack/pack_policy.dart';
import 'package:agent_resource/src/pack/pack_requests.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  late fslib.FileSystem fs;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
  });

  PackLifecycleRequest request({
    PackOperation operation = PackOperation.install,
    String? method,
    bool skipNew = false,
    bool savePolicy = false,
    bool noSave = false,
    String? bump,
    String? release,
    bool includePrerelease = false,
    List<String> keepLocal = const [],
    List<String> replaceLocal = const [],
    List<String> approveRemoval = const [],
    List<String> allowFolder = const [],
    String? to,
    String? snapshot,
    bool localEdits = false,
  }) => PackLifecycleRequest(
    operation: operation,
    resourceType: PackResourceType.skill,
    processWorkingDirectory: '/',
    method: method,
    skipNew: skipNew,
    savePolicy: savePolicy,
    noSave: noSave,
    bump: bump,
    release: release,
    includePrerelease: includePrerelease,
    keepLocal: keepLocal,
    replaceLocal: replaceLocal,
    approveRemoval: approveRemoval,
    allowFolder: allowFolder,
    to: to,
    snapshot: snapshot,
    localEdits: localEdits,
  );

  PackDefinition pack({PackTrack? track}) => PackDefinition(
    key: 'owner/repo',
    source: const LocalPackSource(path: '/source'),
    install: const PackInstall(targets: <String>[]),
    update: PackUpdate(track: track ?? const LocalTrack()),
    resources: PackResources.empty,
    discovery: const PackDiscovery(
      skillsDirectory: '.',
      agentsDirectory: 'agents',
      promptsDirectory: 'prompts',
    ),
  );

  group('packModeWarnings', () {
    test('warns for --method outside install', () {
      final warnings = packModeWarnings(
        request(operation: PackOperation.update, method: 'copy'),
        pack(),
      );
      expect(
        warnings.map((warning) => warning.message),
        contains('--method applies to install and was ignored.'),
      );
    });

    test('warns for --save-policy on install', () {
      final warnings = packModeWarnings(
        request(operation: PackOperation.install, savePolicy: true),
        pack(),
      );
      expect(
        warnings.map((warning) => warning.message),
        contains('--save-policy applies to updates and was ignored.'),
      );
    });

    test('warns for release-only options on a non-release track', () {
      final warnings = packModeWarnings(
        request(operation: PackOperation.update, bump: 'minor', release: '1.0'),
        pack(),
      );
      final messages = warnings.map((warning) => warning.message).toList();
      expect(
        messages,
        contains(
          '--bump is inapplicable to this source track and was ignored.',
        ),
      );
      expect(
        messages,
        contains(
          '--release is inapplicable to this source track and was ignored.',
        ),
      );
    });

    test('does not warn for release options on a release track', () {
      final warnings = packModeWarnings(
        request(operation: PackOperation.update, bump: 'minor'),
        pack(track: const ReleaseTrack(artifact: ReleaseArtifact.archive)),
      );
      expect(
        warnings.map((warning) => warning.message),
        isNot(
          contains(
            '--bump is inapplicable to this source track and was ignored.',
          ),
        ),
      );
    });

    test('reports nothing for a plain install', () {
      expect(packModeWarnings(request(), pack()), isEmpty);
    });
  });

  group('packPolicyChange', () {
    test('is null outside update operations', () {
      expect(
        packPolicyChange(
          request(
            operation: PackOperation.install,
            savePolicy: true,
            bump: 'minor',
          ),
          pack(track: const ReleaseTrack(artifact: ReleaseArtifact.archive)),
        ),
        isNull,
      );
    });

    test('is null without save-policy or with no-save', () {
      expect(
        packPolicyChange(
          request(operation: PackOperation.update, bump: 'minor'),
          pack(track: const ReleaseTrack(artifact: ReleaseArtifact.archive)),
        ),
        isNull,
      );
      expect(
        packPolicyChange(
          request(
            operation: PackOperation.update,
            savePolicy: true,
            noSave: true,
            bump: 'minor',
          ),
          pack(track: const ReleaseTrack(artifact: ReleaseArtifact.archive)),
        ),
        isNull,
      );
    });

    test('is null for non-release tracks', () {
      expect(
        packPolicyChange(
          request(
            operation: PackOperation.update,
            savePolicy: true,
            bump: 'minor',
          ),
          pack(),
        ),
        isNull,
      );
    });

    test('captures the bump and prerelease change', () {
      final change = packPolicyChange(
        request(
          operation: PackOperation.update,
          savePolicy: true,
          bump: 'minor',
          includePrerelease: true,
        ),
        pack(track: const ReleaseTrack(artifact: ReleaseArtifact.archive)),
      );
      expect(change, isNotNull);
      expect(change!.bump, 'minor');
      expect(change.includePrerelease, isTrue);
      expect(change.save, isTrue);
    });
  });

  group('savePackPolicy', () {
    String writeConfig() {
      final file = fs.file('/config/config.toml')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'schema_version = 1\n'
          '\n'
          '[packs."owner/repo".update]\n'
          'track = { kind = "release" }\n'
          '\n'
          '[packs."owner/repo".source]\n'
          'kind = "local"\n',
        );
      return file.path;
    }

    test('rewrites bump in place and preserves other lines', () {
      final path = writeConfig();
      savePackPolicy(
        fileSystem: fs,
        configPath: path,
        packKey: 'owner/repo',
        bump: 'minor',
      );
      final content = fs.file(path).readAsStringSync();
      expect(content, contains('bump = "minor"'));
      expect(content, contains('track = { kind = "release" }'));
      expect(content, contains('[packs."owner/repo".source]'));
    });

    test('adds include_prerelease when absent', () {
      final path = writeConfig();
      savePackPolicy(
        fileSystem: fs,
        configPath: path,
        packKey: 'owner/repo',
        includePrerelease: true,
      );
      expect(
        fs.file(path).readAsStringSync(),
        contains('include_prerelease = true'),
      );
    });

    test('does not write outside the update section', () {
      final path = writeConfig();
      savePackPolicy(
        fileSystem: fs,
        configPath: path,
        packKey: 'owner/repo',
        bump: 'major',
      );
      final lines = fs.file(path).readAsStringSync().split('\n');
      final sourceIndex = lines.indexOf('[packs."owner/repo".source]');
      final bumpIndex = lines.indexWhere((line) => line.startsWith('bump'));
      expect(bumpIndex, lessThan(sourceIndex));
    });

    test('refuses a missing table-form update section', () {
      final file = fs.file('/config/config.toml')
        ..createSync(recursive: true)
        ..writeAsStringSync('schema_version = 1\n');
      expect(
        () => savePackPolicy(
          fileSystem: fs,
          configPath: file.path,
          packKey: 'owner/repo',
          bump: 'minor',
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('removes the temporary file after success', () {
      final path = writeConfig();
      savePackPolicy(
        fileSystem: fs,
        configPath: path,
        packKey: 'owner/repo',
        bump: 'minor',
      );
      expect(fs.file('$path.policy.tmp').existsSync(), isFalse);
    });

    test('is a no-op without a policy change', () {
      final path = writeConfig();
      final before = fs.file(path).readAsStringSync();
      savePackPolicy(fileSystem: fs, configPath: path, packKey: 'owner/repo');
      expect(fs.file(path).readAsStringSync(), before);
    });
  });
}
