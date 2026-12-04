import 'package:agent_resource/src/installation/acquisition_model.dart';
import 'package:agent_resource/src/installation/installation_plan.dart';
import 'package:agent_resource/src/pack/pack_configuration.dart';
import 'package:agent_resource/src/pack/pack_models.dart';
import 'package:agent_resource/src/pack/pack_selection.dart';
import 'package:agent_resource/src/services/agent_lifecycle_service.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/services/pack_installation_unit_factory.dart';
import 'package:agent_resource/src/services/skill_lifecycle_service.dart';
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  late MemoryFileSystem fs;
  late LifecycleContext context;
  late PackInstallationUnitFactory factory;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/home/user').createSync(recursive: true);
    fs.directory('/repo').createSync();
    final options = LifecycleOptions(
      processWorkingDirectory: '/repo',
      scope: LifecycleScope.user,
      home: '/home/user',
      cwd: '/repo',
    );
    context = LifecycleContext.resolve(options, fileSystem: fs);
    final state = LifecycleStateService(io: LifecycleIO(fs: fs));
    factory = PackInstallationUnitFactory(
      fileSystem: fs,
      skills: SkillLifecycleService(state: state, fileSystem: fs),
      agents: AgentLifecycleService(state: state, fileSystem: fs),
      operatingSystem: 'linux',
    );
  });

  PackCandidate candidate(
    String name, {
    PackResourceType type = PackResourceType.skill,
    NativeAgentProfile? profile,
    AcquisitionProvenance? provenance,
    String? originalPath,
    String? relativePath,
  }) => PackCandidate(
    type: type,
    name: name,
    path: '/source/skills/$name',
    originalPath: originalPath,
    provenance: provenance,
    relativePath: relativePath,
    profile: profile,
    digest: 'digest',
    extraFolders: const <String>{},
    origin: const <String, Object?>{'packKey': 'owner/repo'},
  );

  AcquisitionProvenance provenance() =>
      AcquisitionProvenance.fromJson(const <String, Object?>{
        'kind': 'local',
        'requestedLocator': '/source',
        'resolvedLocator': '/source',
        'temporary': false,
        'durableLocalDirectory': true,
      });

  group('installationUnit', () {
    test('builds a copy unit with one copy entry per target', () {
      final unit = factory.installationUnit(
        context,
        candidate('reviewer'),
        SkillInstallMethod.copy,
        const ['claude'],
        PackResourceType.skill,
      );

      expect(unit.method, InstallationMethod.copy);
      expect(unit.resourceType, InstallationResourceType.skill);
      final copies = unit.entries.where(
        (entry) => entry.kind == InstallationEntryKind.copy,
      );
      expect(copies, hasLength(1));
      expect(copies.single.artifactKind, OwnedArtifactKind.skillCopy);
      expect(copies.single.action, InstallationEntryAction.createCopy);
      expect(unit.installationRoute, isNull);
    });

    test('builds a canonical unit with content and link entries', () {
      final unit = factory.installationUnit(
        context,
        candidate('reviewer'),
        SkillInstallMethod.canonical,
        const ['claude'],
        PackResourceType.skill,
      );

      expect(unit.method, InstallationMethod.canonical);
      expect(
        unit.entries.any(
          (entry) => entry.artifactKind == OwnedArtifactKind.skillCanonical,
        ),
        isTrue,
      );
    });

    test('links source-link units at the original source path', () {
      final unit = factory.installationUnit(
        context,
        candidate(
          'reviewer',
          originalPath: '/original/skills/reviewer',
          provenance: provenance(),
          relativePath: 'skills/reviewer',
        ),
        SkillInstallMethod.sourceLink,
        const ['claude'],
        PackResourceType.skill,
      );

      expect(unit.method, InstallationMethod.sourceLink);
      expect(unit.sourcePath, '/original/skills/reviewer');
      final links = unit.entries.where(
        (entry) => entry.kind == InstallationEntryKind.link,
      );
      expect(links, isNotEmpty);
      expect(links.first.linkTarget, '/original/skills/reviewer');
      expect(links.first.nativeLinkKind, 'posix-directory-symlink');
    });

    test('records the installation route only with provenance', () {
      final unit = factory.installationUnit(
        context,
        candidate(
          'reviewer',
          provenance: provenance(),
          relativePath: 'skills/reviewer',
        ),
        SkillInstallMethod.copy,
        const ['claude'],
        PackResourceType.skill,
      );

      final route = unit.installationRoute;
      expect(route, isNotNull);
      expect(route!.packKey, 'owner/repo');
      expect(route.sourceRelativePath, 'skills/reviewer');
      expect(route.method, InstallationMethod.copy);
      expect(route.scope, LifecycleScope.user);
    });

    test('builds an agent unit as one native file copy', () {
      final unit = factory.installationUnit(
        context,
        candidate(
          'reviewer',
          type: PackResourceType.agent,
          profile: NativeAgentProfile.claude,
        ),
        null,
        const <String>[],
        PackResourceType.agent,
      );

      expect(unit.resourceType, InstallationResourceType.agent);
      expect(unit.method, InstallationMethod.copy);
      expect(unit.profile, 'claude');
      expect(unit.entries, hasLength(1));
      expect(unit.entries.single.artifactKind, OwnedArtifactKind.agentFile);
    });

    test('adds one template entry per derived prompt content', () {
      final unit = factory.installationUnit(
        context,
        candidate(
          'reviewer',
          provenance: provenance(),
          relativePath: 'skills/reviewer',
        ),
        SkillInstallMethod.copy,
        const ['claude'],
        PackResourceType.skill,
        derivedContents: const {'pi': 'prompt body'},
      );

      final templates = unit.entries.where(
        (entry) => entry.kind == InstallationEntryKind.template,
      );
      expect(templates, hasLength(1));
      expect(templates.single.content, 'prompt body');
      expect(templates.single.artifactKind, OwnedArtifactKind.promptTemplate);
      expect(unit.installationRoute!.promptTargets, ['pi']);
    });
  });

  group('skillRoot', () {
    test('resolves the shared root for the shared target', () {
      expect(
        fs.path.equals(
          factory.skillRoot(context, 'shared'),
          context.sharedSkillsRoot(),
        ),
        isTrue,
      );
    });

    test('resolves harness roots for harness targets', () {
      final root = factory.skillRoot(context, 'claude');
      expect(root, isNotEmpty);
      expect(fs.path.isAbsolute(root), isTrue);
    });
  });

  group('resourceForExisting', () {
    InstallationRecord record({
      required ArtifactKind kind,
      String? nativeProfile,
    }) => InstallationRecord(
      installationId: 'ins_test00000000000000000000000000001',
      kind: kind,
      scope: LifecycleScope.user,
      nativeDestination: 'claude',
      nativeForm: 'copy',
      location: '/home/user/.claude/skills/reviewer',
      nativeRoot: '/home/user/.claude/skills',
      name: 'reviewer',
      nativeProfile: nativeProfile,
      validatedProfiles: const <String>['claude'],
      knownConsumers: const <String>[],
      baseline: const ArtifactBaseline(<BaselineEntry>[]),
      lifecycle: 'live',
      origin: const <String, Object?>{'packKey': 'owner/repo'},
      backupIds: const <String>[],
      transactionId: null,
    );

    test('routes agent records through the agent lifecycle resource', () {
      final resource = factory.resourceForExisting(
        record(kind: ArtifactKind.agentFile, nativeProfile: 'claude'),
      );
      expect(resource, isNotNull);
    });

    test('routes skill records through the skill lifecycle resource', () {
      final resource = factory.resourceForExisting(
        record(kind: ArtifactKind.skillCopy),
      );
      expect(resource, isNotNull);
    });
  });
}
