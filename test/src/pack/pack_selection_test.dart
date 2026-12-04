import 'package:agent_resource/src/installation/acquisition_model.dart';
import 'package:agent_resource/src/lifecycle/lifecycle_models.dart';
import 'package:agent_resource/src/pack/pack_configuration.dart';
import 'package:agent_resource/src/pack/pack_models.dart';
import 'package:agent_resource/src/pack/pack_selection.dart';
import 'package:agent_resource/src/pack/pack_state.dart';
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  PackDefinition pack({
    List<String> skillExclusions = const <String>[],
    List<String> installTargets = const <String>['claude'],
  }) => PackDefinition(
    key: 'owner/repo',
    source: const LocalPackSource(path: '/source'),
    install: PackInstall(targets: installTargets),
    update: const PackUpdate(track: LocalTrack()),
    resources: PackResources(
      skills: PackResourceRules(
        exclusions: skillExclusions,
        overrides: const <ResourceOverride>[],
      ),
      agents: PackResourceRules.empty,
    ),
  );

  PackCandidate candidate(
    String name, {
    PackResourceType type = PackResourceType.skill,
    String? discoveryRoot,
    String? discoveryGroup,
  }) => PackCandidate(
    type: type,
    name: name,
    path: '/source/skills/$name',
    profile: null,
    digest: 'digest',
    extraFolders: const <String>{},
    origin: const <String, Object?>{'pack': 'owner/repo'},
    discoveryRoot: discoveryRoot,
    discoveryGroup: discoveryGroup,
  );

  group('parseFolderApprovals', () {
    test('groups approved root folders by resource name', () {
      final parsed = parseFolderApprovals(const [
        'reviewer:rules',
        'reviewer:templates',
        'planner:rules',
      ], basename: (path) => path.split('/').last);
      expect(parsed['reviewer'], {'rules', 'templates'});
      expect(parsed['planner'], {'rules'});
    });

    test('refuses values without the name:folder shape', () {
      for (final value in const ['rules', ':rules', 'reviewer:']) {
        expect(
          () => parseFolderApprovals([value], basename: (path) => path),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('requires <skill-name>:<root-folder>'),
            ),
          ),
        );
      }
    });

    test('refuses folders that are not one root folder', () {
      for (final folder in const ['nested/rules', '.', '..']) {
        expect(
          () => parseFolderApprovals([
            'reviewer:$folder',
          ], basename: (path) => path.split('/').last),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('must name one root folder'),
            ),
          ),
        );
      }
    });
  });

  group('selectPackCandidates', () {
    test('refuses unknown only-selections', () {
      expect(
        () => selectPackCandidates(
          only: const ['missing'],
          operation: PackOperation.install,
          resourceType: PackResourceType.skill,
          pack: pack(),
          candidates: [candidate('reviewer')],
          existing: const <InstallationRecord>[],
          selectionDecisions: const <String, bool>{},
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

    test('selects only the requested names', () {
      final selected = selectPackCandidates(
        only: const ['reviewer'],
        operation: PackOperation.install,
        resourceType: PackResourceType.skill,
        pack: pack(),
        candidates: [candidate('reviewer'), candidate('planner')],
        existing: const <InstallationRecord>[],
        selectionDecisions: const <String, bool>{},
      );
      expect(selected.map((entry) => entry.name), ['reviewer']);
    });

    test('applies exclusions and declined persisted decisions', () {
      final selected = selectPackCandidates(
        only: const <String>[],
        operation: PackOperation.install,
        resourceType: PackResourceType.skill,
        pack: pack(skillExclusions: const ['excluded']),
        candidates: [
          candidate('excluded'),
          candidate('declined'),
          candidate('kept'),
        ],
        existing: const <InstallationRecord>[],
        selectionDecisions: const <String, bool>{'declined': false},
      );
      expect(selected.map((entry) => entry.name), ['kept']);
    });
  });

  group('PackSelectionStore', () {
    late MemoryFileSystem fs;
    late PackState state;

    setUp(() {
      fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/state').createSync();
      state = PackState(fileSystem: fs, stateDirectory: '/state');
    });

    const store = PackSelectionStore();

    test('selection decisions round-trip through the state document', () {
      store.recordSelectionChoice(
        state: state,
        packKey: 'owner/repo',
        type: PackResourceType.skill,
        scope: LifecycleScope.user,
        name: 'declined',
        selected: false,
        reason: 'declined',
      );
      store.recordSelectionChoice(
        state: state,
        packKey: 'owner/repo',
        type: PackResourceType.skill,
        scope: LifecycleScope.user,
        name: 'chosen',
        selected: true,
        reason: 'selected',
      );

      final decisions = store.selectionDecisions(
        state: PackState(fileSystem: fs, stateDirectory: '/state'),
        packKey: 'owner/repo',
        type: PackResourceType.skill,
        scope: LifecycleScope.user,
      );

      expect(decisions, {'declined': false, 'chosen': true});
    });

    test('decisions of other packs, types, or scopes do not leak', () {
      store.recordSelectionChoice(
        state: state,
        packKey: 'owner/other',
        type: PackResourceType.skill,
        scope: LifecycleScope.user,
        name: 'other',
        selected: false,
        reason: 'declined',
      );
      store.recordSelectionChoice(
        state: state,
        packKey: 'owner/repo',
        type: PackResourceType.agent,
        scope: LifecycleScope.user,
        name: 'wrongType',
        selected: false,
        reason: 'declined',
      );

      final decisions = store.selectionDecisions(
        state: state,
        packKey: 'owner/repo',
        type: PackResourceType.skill,
        scope: LifecycleScope.user,
      );

      expect(decisions, isEmpty);
    });

    test('group declines round-trip through the state document', () {
      final declined = candidate(
        'reviewer',
        discoveryRoot: 'skills',
        discoveryGroup: 'reviewers',
      );
      store.recordGroupDecline(
        state: state,
        packKey: 'owner/repo',
        candidate: declined,
        scope: LifecycleScope.user,
      );

      final groups = store.declinedGroups(
        state: PackState(fileSystem: fs, stateDirectory: '/state'),
        packKey: 'owner/repo',
        type: PackResourceType.skill,
        scope: LifecycleScope.user,
      );

      expect(groups, {packCandidateGroupKey(declined)});
    });

    test('reusable folder approvals match source and destination evidence', () {
      state.recordApprovals([
        <String, Object?>{
          'packKey': 'owner/repo',
          'resourceType': 'skill',
          'resourceName': 'reviewer',
          'scope': 'user',
          'destination': 'claude',
          'folder': 'rules',
          'sourceRequested': '/source',
          'sourceResolved': '/source',
          'approvedAt': 'now',
        },
        <String, Object?>{
          'packKey': 'owner/repo',
          'resourceType': 'skill',
          'resourceName': 'reviewer',
          'scope': 'user',
          'destination': 'claude',
          'folder': 'stale',
          'sourceRequested': '/other',
          'sourceResolved': '/other',
          'approvedAt': 'now',
        },
      ]);
      final provenance = AcquisitionProvenance.fromJson(const <String, Object?>{
        'kind': 'local',
        'requestedLocator': '/source',
        'resolvedLocator': '/source',
        'temporary': false,
        'durableLocalDirectory': true,
      });

      final reusable = store.reusableFolderApprovals(
        state: state,
        packKey: 'owner/repo',
        resourceType: PackResourceType.skill,
        scope: LifecycleScope.user,
        provenance: provenance,
        records: const <InstallationRecord>[],
        requestedTargets: const {'claude'},
      );

      expect(reusable, {
        'reviewer': {'rules'},
      });
    });

    test('shared and canonical approvals are reusable for codex targets', () {
      state.recordApprovals([
        <String, Object?>{
          'packKey': 'owner/repo',
          'resourceType': 'skill',
          'resourceName': 'reviewer',
          'scope': 'user',
          'destination': 'shared',
          'folder': 'rules',
          'sourceRequested': '/source',
          'sourceResolved': '/source',
          'approvedAt': 'now',
        },
      ]);
      final provenance = AcquisitionProvenance.fromJson(const <String, Object?>{
        'kind': 'local',
        'requestedLocator': '/source',
        'resolvedLocator': '/source',
        'temporary': false,
        'durableLocalDirectory': true,
      });

      final reusable = store.reusableFolderApprovals(
        state: state,
        packKey: 'owner/repo',
        resourceType: PackResourceType.skill,
        scope: LifecycleScope.user,
        provenance: provenance,
        records: const <InstallationRecord>[],
        requestedTargets: const {'codex'},
      );

      expect(reusable, {
        'reviewer': {'rules'},
      });
    });

    test('approvals for other destinations are not reusable', () {
      state.recordApprovals([
        <String, Object?>{
          'packKey': 'owner/repo',
          'resourceType': 'skill',
          'resourceName': 'reviewer',
          'scope': 'user',
          'destination': 'claude',
          'folder': 'rules',
          'sourceRequested': '/source',
          'sourceResolved': '/source',
          'approvedAt': 'now',
        },
      ]);
      final provenance = AcquisitionProvenance.fromJson(const <String, Object?>{
        'kind': 'local',
        'requestedLocator': '/source',
        'resolvedLocator': '/source',
        'temporary': false,
        'durableLocalDirectory': true,
      });

      final reusable = store.reusableFolderApprovals(
        state: state,
        packKey: 'owner/repo',
        resourceType: PackResourceType.skill,
        scope: LifecycleScope.user,
        provenance: provenance,
        records: const <InstallationRecord>[],
        requestedTargets: const {'antigravity'},
      );

      expect(reusable, isEmpty);
    });
  });

  group('comparePackCandidates', () {
    test('orders root offerings before grouped offerings', () {
      final root = candidate('a', discoveryGroup: 'root');
      final grouped = candidate('b', discoveryGroup: 'group');
      expect(comparePackCandidates(root, grouped), isNegative);
    });
  });
}
