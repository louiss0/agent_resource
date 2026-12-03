import 'package:agent_resource/src/pack/pack_configuration.dart';
import 'package:agent_resource/src/pack/pack_models.dart';
import 'package:agent_resource/src/pack/pack_validation.dart';
import 'package:agent_resource/src/pack/skill_admission.dart';
import 'package:agent_resource/src/services/acquisition_service.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  late fslib.FileSystem fs;
  late fslib.Directory source;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    source = fs.directory('/source')..createSync();
  });

  AcquisitionWorkspace workspace() => AcquisitionWorkspace(
    selectedRoot: source.path,
    selectedFile: null,
    provenance: AcquisitionProvenance.fromJson(const <String, Object?>{
      'kind': 'local',
      'requestedLocator': '/source',
      'resolvedLocator': '/source',
      'temporary': false,
      'durableLocalDirectory': true,
    }),
  );

  PackDefinition pack({PackDiscovery discovery = PackDiscovery.defaults}) =>
      PackDefinition(
        key: 'owner/repo',
        source: const LocalPackSource(path: '/source'),
        install: const PackInstall(targets: <String>['claude']),
        update: const PackUpdate(track: LocalTrack()),
        resources: PackResources.empty,
        discovery: discovery,
      );

  PackCatalogReader reader() => PackCatalogReader(fileSystem: fs);

  PackValidationInspector inspector() => PackValidationInspector(
    fileSystem: fs,
    admission: SkillAdmission(fileSystem: fs),
  );

  void writeSkill(String root, String name) {
    fs.directory(root).createSync(recursive: true);
    fs.file(fs.path.join(root, 'SKILL.md')).writeAsStringSync('''---
name: $name
description: A test skill.
---
# $name
''');
  }

  group('isSkillFamilyResourceType', () {
    test('classifies skills and prompts as the skill family', () {
      expect(isSkillFamilyResourceType(PackResourceType.skill), isTrue);
      expect(isSkillFamilyResourceType(PackResourceType.prompt), isTrue);
      expect(isSkillFamilyResourceType(PackResourceType.agent), isFalse);
      expect(isSkillFamilyResourceType(PackResourceType.mcp), isFalse);
      expect(isSkillFamilyResourceType(PackResourceType.plugin), isFalse);
    });
  });

  group('PackCatalogReader', () {
    test('returns null when no publisher catalog exists', () {
      expect(reader().read(workspace()), isNull);
    });

    test('refuses a catalog path that escapes the package', () {
      expect(
        () => reader().path(workspace(), '../outside'),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('escapes the package'),
          ),
        ),
      );
    });

    test('refuses a catalog entry that is a linked alias', () {
      final outside = fs.directory('/outside')..createSync();
      fs.link('/source/linked').createSync(outside.path);

      expect(
        () => reader().path(workspace(), 'linked'),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('linked aliases'),
          ),
        ),
      );
    });

    test('refuses a path containing an omitted unsafe source link', () {
      final ws = AcquisitionWorkspace(
        selectedRoot: source.path,
        selectedFile: null,
        omittedLinkPaths: const ['skills/evil/link'],
        provenance: AcquisitionProvenance.fromJson(const <String, Object?>{
          'kind': 'local',
          'requestedLocator': '/source',
          'resolvedLocator': '/source',
          'temporary': false,
          'durableLocalDirectory': true,
        }),
      );

      expect(() => reader().path(ws, 'skills'), throwsA(isA<MambaException>()));
    });

    test('refuses a declared resource inside a Plugin boundary', () {
      fs.directory('/source/plugin').createSync();
      fs.file('/source/plugin/plugin.json').writeAsStringSync('{}');
      writeSkill('/source/plugin/inner', 'inner');
      fs.file('/source/agent-resources.toml').writeAsStringSync('''
schema_version = 1

[[catalog.skills]]
path = "plugin/inner"
''');

      expect(
        () => reader().read(workspace()),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('Plugin'),
          ),
        ),
      );
    });
  });

  group('PackValidationInspector.candidates', () {
    test('discovers skills under the conventional skills directory', () async {
      writeSkill('/source/skills/reviewer', 'reviewer');

      final candidates = await inspector().candidates(
        workspace(),
        pack(),
        PackResourceType.skill,
      );

      expect(candidates, hasLength(1));
      expect(candidates.single.relativePath, 'skills/reviewer');
      expect(candidates.single.type, PackResourceType.skill);
    });

    test('honors declared catalog paths instead of discovery', () async {
      writeSkill('/source/custom/place', 'declared');
      fs.file('/source/agent-resources.toml').writeAsStringSync('''
schema_version = 1

[[catalog.skills]]
path = "custom/place"
''');
      writeSkill('/source/skills/undiscovered', 'undiscovered');

      final candidates = await inspector().candidates(
        workspace(),
        pack(),
        PackResourceType.skill,
      );

      expect(candidates, hasLength(1));
      expect(candidates.single.relativePath, 'custom/place');
    });

    test('skips discovery roots inside a Plugin boundary', () async {
      fs.directory('/source/plugin').createSync();
      fs.file('/source/plugin/plugin.json').writeAsStringSync('{}');
      writeSkill('/source/plugin/skills/inner', 'inner');

      final candidates = await inspector().candidates(
        workspace(),
        pack(discovery: const PackDiscovery(skillsDirectory: 'plugin/skills')),
        PackResourceType.skill,
      );

      expect(candidates, isEmpty);
    });

    test('refuses linked entries in the source tree', () async {
      writeSkill('/source/skills/reviewer', 'reviewer');
      final outside = fs.file('/outside.txt')..writeAsStringSync('x');
      fs.link('/source/skills/escape').createSync(outside.path);

      expect(
        () =>
            inspector().candidates(workspace(), pack(), PackResourceType.skill),
        throwsA(isA<MambaException>()),
      );
    });

    test('discovers agents as markdown files with the given profile', () async {
      fs.directory('/source/agents').createSync();
      fs.file('/source/agents/reviewer.md').writeAsStringSync('agent');

      final candidates = await inspector().candidates(
        workspace(),
        pack(),
        PackResourceType.agent,
        agentProfile: NativeAgentProfile.claude,
      );

      expect(candidates, hasLength(1));
      expect(candidates.single.relativePath, 'agents/reviewer.md');
      expect(candidates.single.profile, NativeAgentProfile.claude);
    });

    test('does not descend into Plugin package boundaries', () async {
      fs.directory('/source/agents/plugin').createSync(recursive: true);
      fs.file('/source/agents/plugin/plugin.json').writeAsStringSync('{}');
      fs.file('/source/agents/plugin/hidden.md').writeAsStringSync('agent');

      final candidates = await inspector().candidates(
        workspace(),
        pack(),
        PackResourceType.agent,
        agentProfile: NativeAgentProfile.claude,
      );

      expect(candidates, isEmpty);
    });
  });

  group('PackValidationInspector.inspect', () {
    test('reports a valid skill without failures', () {
      writeSkill('/source/skills/reviewer', 'reviewer');

      final inspected = inspector().inspect(
        PackValidationCandidate(
          type: PackResourceType.skill,
          relativePath: 'skills/reviewer',
          path: '/source/skills/reviewer',
          profile: null,
        ),
        pack(),
      );

      expect(inspected.name, 'reviewer');
      expect(inspected.failures, isEmpty);
    });

    test('reports admission rejection as a failure rather than throwing', () {
      writeSkill('/source/skills/reviewer', 'reviewer');
      fs.directory('/source/skills/reviewer/rules').createSync();

      final inspected = inspector().inspect(
        PackValidationCandidate(
          type: PackResourceType.skill,
          relativePath: 'skills/reviewer',
          path: '/source/skills/reviewer',
          profile: null,
        ),
        pack(),
      );

      expect(inspected.failures.single, contains('SKILL_SOURCE_REJECTED'));
    });

    test('requires an explicit profile for discovered agents', () {
      final inspected = inspector().inspect(
        const PackValidationCandidate(
          type: PackResourceType.agent,
          relativePath: 'agents/reviewer.md',
          path: '/source/agents/reviewer.md',
          profile: null,
        ),
        pack(),
      );

      expect(inspected.failures.single, contains('NATIVE_PROFILE_REQUIRED'));
    });
  });

  group('PackValidationInspector.requireUniqueNames', () {
    InspectedPackResource resource(
      String name,
      PackResourceType type,
      String path,
    ) => InspectedPackResource(
      candidate: PackValidationCandidate(
        type: type,
        relativePath: path,
        path: '/source/$path',
        profile: null,
      ),
      name: name,
      failures: const <String>[],
      warnings: const <String>[],
    );

    test('refuses the same name twice within one resource type', () {
      expect(
        () => inspector().requireUniqueNames([
          resource('reviewer', PackResourceType.skill, 'skills/one'),
          resource('reviewer', PackResourceType.skill, 'skills/two'),
        ], pack()),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('Duplicate native name'),
          ),
        ),
      );
    });

    test('allows the same name across different resource types', () {
      expect(
        () => inspector().requireUniqueNames([
          resource('reviewer', PackResourceType.skill, 'skills/reviewer'),
          resource('reviewer', PackResourceType.agent, 'agents/reviewer.md'),
        ], pack()),
        returnsNormally,
      );
    });

    test('accepts distinct names', () {
      expect(
        () => inspector().requireUniqueNames([
          resource('reviewer', PackResourceType.skill, 'skills/reviewer'),
          resource('planner', PackResourceType.skill, 'skills/planner'),
        ], pack()),
        returnsNormally,
      );
    });
  });

  group('PackValidationInspector.selectValidated', () {
    InspectedPackResource resource(String name) => InspectedPackResource(
      candidate: PackValidationCandidate(
        type: PackResourceType.skill,
        relativePath: 'skills/$name',
        path: '/source/skills/$name',
        profile: null,
      ),
      name: name,
      failures: const <String>[],
      warnings: const <String>[],
    );

    test('refuses unknown only-selections', () {
      expect(
        () => inspector().selectValidated(
          only: const ['missing'],
          pack: pack(),
          resources: [resource('reviewer')],
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('Unknown native name'),
          ),
        ),
      );
    });

    test('applies pack exclusions when nothing is selected', () {
      final definition = PackDefinition(
        key: 'owner/repo',
        source: const LocalPackSource(path: '/source'),
        install: const PackInstall(targets: <String>['claude']),
        update: const PackUpdate(track: LocalTrack()),
        resources: const PackResources(
          skills: PackResourceRules(
            exclusions: <String>['excluded'],
            overrides: <ResourceOverride>[],
          ),
          agents: PackResourceRules.empty,
        ),
      );

      final selected = inspector().selectValidated(
        only: const <String>[],
        pack: definition,
        resources: [resource('excluded'), resource('kept')],
      );

      expect(selected.map((entry) => entry.name), ['kept']);
    });

    test('selects only the requested names', () {
      final selected = inspector().selectValidated(
        only: const ['reviewer'],
        pack: pack(),
        resources: [resource('reviewer'), resource('planner')],
      );

      expect(selected.map((entry) => entry.name), ['reviewer']);
    });
  });

  group('compareCandidateIdentity', () {
    test('orders root offerings before grouped offerings', () {
      expect(
        compareCandidateIdentity(
          'a',
          'skills/a',
          null,
          'root',
          'b',
          'skills/b',
          null,
          'group',
        ),
        isNegative,
      );
    });
  });
}
