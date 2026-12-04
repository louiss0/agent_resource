import 'package:agent_resource/src/installation/acquisition_model.dart';
import 'package:agent_resource/src/lifecycle/lifecycle_models.dart';
import 'package:agent_resource/src/pack/pack_configuration.dart';
import 'package:agent_resource/src/pack/pack_models.dart';
import 'package:agent_resource/src/pack/pack_state.dart';
import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  late FileSystem fs;
  late Directory state;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    state = fs.directory('/state')..createSync(recursive: true);
  });

  PackState packState() =>
      PackState(fileSystem: fs, stateDirectory: state.path);

  PackStateSerializer serializer({
    ArtifactBaseline Function(InstallationRecord record)? observeBaseline,
  }) => PackStateSerializer(
    fileSystem: fs,
    observeBaseline: observeBaseline ?? (record) => record.baseline,
  );

  InstallationRecord record({
    required String name,
    required ArtifactKind kind,
    required String location,
    String installationId = 'ins_test00000000000000000000000000001',
  }) => InstallationRecord(
    installationId: installationId,
    kind: kind,
    scope: LifecycleScope.user,
    nativeDestination: 'shared',
    nativeForm: 'copy',
    location: location,
    nativeRoot: '/',
    name: name,
    nativeProfile: null,
    validatedProfiles: const <String>[],
    knownConsumers: const <String>[],
    baseline: const ArtifactBaseline(<BaselineEntry>[]),
    lifecycle: 'live',
    origin: const <String, Object?>{'pack': 'owner/repo'},
    backupIds: const <String>[],
    transactionId: null,
  );

  group('packContextJson', () {
    test('includes the project root only for project scope', () {
      final project = packContextJson(
        scope: LifecycleScope.project,
        projectRoot: '/repo',
        target: 'claude',
        configPath: '/repo/agent-resource.yaml',
      );
      expect(project['scope'], 'project');
      expect(project['projectRoot'], '/repo');
      expect(project['target'], 'claude');
      expect(project['configPath'], '/repo/agent-resource.yaml');

      final user = packContextJson(
        scope: LifecycleScope.user,
        projectRoot: '/repo',
        target: null,
        configPath: '/home/user/.agent-resource/config.yaml',
      );
      expect(user['scope'], 'user');
      expect(user['projectRoot'], isNull);
      expect(user['target'], isNull);
    });
  });

  group('packTrackJson', () {
    test('serializes every track kind with its evidence', () {
      expect(packTrackJson(const BranchTrack('main')), {
        'kind': 'branch',
        'name': 'main',
      });
      expect(packTrackJson(const TagTrack('v1.0.0')), {
        'kind': 'tag',
        'name': 'v1.0.0',
      });
      expect(packTrackJson(const CommitTrack('abc123')), {
        'kind': 'commit',
        'commit': 'abc123',
      });
      expect(packTrackJson(const LocalTrack()), {'kind': 'local'});
      expect(packTrackJson(const DownloadTrack()), {'kind': 'download'});
    });
  });

  group('packSourceJson', () {
    test('combines pack key, provenance, and track evidence', () {
      const pack = PackDefinition(
        key: 'owner/repo',
        source: LocalPackSource(path: '/source'),
        install: PackInstall(targets: <String>['claude']),
        update: PackUpdate(track: LocalTrack()),
        resources: PackResources.empty,
      );
      final provenance = AcquisitionProvenance.fromJson(<String, Object?>{
        'kind': 'local',
        'requestedLocator': '/source',
        'resolvedLocator': '/source',
        'temporary': false,
        'durableLocalDirectory': true,
      });
      final json = packSourceJson(pack, provenance);
      expect(json['pack'], 'owner/repo');
      expect(json['requestedLocator'], '/source');
      expect(json['track'], isA<Map<String, Object?>>());
    });
  });

  group('packCandidateIsSourceLink', () {
    test('is true only for a matching skill-link record', () {
      final link = record(
        name: 'reviewer',
        kind: ArtifactKind.skillLink,
        location: '/links/reviewer',
      );
      final copy = record(
        name: 'reviewer',
        kind: ArtifactKind.skillCopy,
        location: '/copies/reviewer',
      );
      expect(packCandidateIsSourceLink([link], 'reviewer'), isTrue);
      expect(packCandidateIsSourceLink([copy], 'reviewer'), isFalse);
      expect(packCandidateIsSourceLink([link], 'other'), isFalse);
    });
  });

  group(PackStateSerializer, () {
    test('records a snapshot for a copied skill at its live location', () {
      final skill = fs.directory('/skills/reviewer')
        ..createSync(recursive: true);
      fs.file('/skills/reviewer/SKILL.md')
        ..createSync()
        ..writeAsStringSync('# reviewer');
      final installation = record(
        name: 'reviewer',
        kind: ArtifactKind.skillCopy,
        location: skill.path,
      );

      final snapshot = serializer().recordSnapshot(
        state: packState(),
        record: installation,
      );

      expect(snapshot.retentionClass, 'source');
      expect(snapshot.contentAvailable, isTrue);
      expect(snapshot.sourceEvidence['source'], {'pack': 'owner/repo'});
      expect(snapshot.sourceEvidence['installation'], isNotNull);
      final persisted = packState().snapshots(
        installationId: installation.installationId,
      );
      expect(persisted, hasLength(1));
      expect(persisted.single.ref, snapshot.ref);
    });

    test('returns the first ref when recording several snapshots', () {
      for (final name in ['alpha', 'beta']) {
        final directory = fs.directory('/skills/$name')
          ..createSync(recursive: true);
        fs.file('${directory.path}/SKILL.md')
          ..createSync()
          ..writeAsStringSync('# $name');
      }
      final records = [
        record(
          name: 'alpha',
          kind: ArtifactKind.skillCopy,
          location: '/skills/alpha',
          installationId: 'ins_test0000000000000000000000000000a',
        ),
        record(
          name: 'beta',
          kind: ArtifactKind.skillCopy,
          location: '/skills/beta',
          installationId: 'ins_test0000000000000000000000000000b',
        ),
      ];

      final ref = serializer().recordSnapshots(
        state: packState(),
        records: records,
      );

      final first = packState().snapshots(
        installationId: 'ins_test0000000000000000000000000000a',
      );
      expect(ref, first.single.ref);
      expect(
        packState().snapshots(
          installationId: 'ins_test0000000000000000000000000000b',
        ),
        hasLength(1),
      );
    });

    test('stages a link record as evidence instead of using its location', () {
      final installation = record(
        name: 'linked',
        kind: ArtifactKind.skillLink,
        location: '/links/linked',
      );

      final snapshot = serializer().recordSnapshot(
        state: packState(),
        record: installation,
      );

      expect(snapshot.contentAvailable, isTrue);
      expect(
        packState().snapshots(installationId: installation.installationId),
        hasLength(1),
      );
    });

    test('stages an agent file copy for snapshot evidence', () {
      fs.file('/agents/reviewer.md')
        ..createSync(recursive: true)
        ..writeAsStringSync('agent instructions');
      final installation = record(
        name: 'reviewer',
        kind: ArtifactKind.agentFile,
        location: '/agents/reviewer.md',
      );

      final snapshot = serializer().recordSnapshot(
        state: packState(),
        record: installation,
      );

      expect(snapshot.contentAvailable, isTrue);
      final persisted = packState().snapshots(
        installationId: installation.installationId,
      );
      expect(persisted.single.ref, snapshot.ref);
    });

    test('currentSnapshotRef returns the live snapshot ref only', () {
      final skill = fs.directory('/skills/reviewer')
        ..createSync(recursive: true);
      fs.file('${skill.path}/SKILL.md')
        ..createSync()
        ..writeAsStringSync('# reviewer');
      final installation = record(
        name: 'reviewer',
        kind: ArtifactKind.skillCopy,
        location: skill.path,
      );
      final store = packState();
      final snapshot = serializer().recordSnapshot(
        state: store,
        record: installation,
      );

      expect(
        serializer().currentSnapshotRef(
          state: packState(),
          record: installation,
        ),
        snapshot.ref,
      );
    });

    test('recordEditedSnapshot uses the observed baseline callback', () {
      final skill = fs.directory('/skills/edited')..createSync(recursive: true);
      fs.file('${skill.path}/SKILL.md')
        ..createSync()
        ..writeAsStringSync('# edited');
      final installation = record(
        name: 'edited',
        kind: ArtifactKind.skillCopy,
        location: skill.path,
      );
      var observed = false;

      final snapshot = serializer(
        observeBaseline: (record) {
          observed = true;
          return record.baseline;
        },
      ).recordEditedSnapshot(state: packState(), record: installation);

      expect(observed, isTrue);
      expect(snapshot.retentionClass, 'localEdit');
      expect(snapshot.sourceEvidence['status'], 'localEdit');
    });

    test('persistPackOperation writes operations, selections, approvals', () {
      final plan = PackPlan.create(
        operation: 'skills.install',
        context: const <String, Object?>{'scope': 'user'},
        source: const <String, Object?>{
          'requestedLocator': '/source',
          'resolvedLocator': '/source',
        },
        resources: const <PackResourcePlan>[],
      );
      final results = [
        const PackResourceResult(
          type: 'skill',
          name: 'reviewer',
          disposition: PackDisposition.installed,
        ),
      ];
      final live = record(
        name: 'reviewer',
        kind: ArtifactKind.skillCopy,
        location: '/skills/reviewer',
      );
      final provenance = AcquisitionProvenance.fromJson(<String, Object?>{
        'kind': 'local',
        'requestedLocator': '/source',
        'resolvedLocator': '/source',
        'temporary': false,
        'durableLocalDirectory': true,
      });

      serializer().persistPackOperation(
        state: packState(),
        scope: LifecycleScope.user,
        plan: plan,
        results: results,
        outcome: 'completed',
        packKey: 'owner/repo',
        resourceType: 'skill',
        provenance: provenance,
        liveRecords: [live],
        candidates: [
          const PackOperationApprovalCandidate(
            name: 'reviewer',
            extraFolders: {'rules'},
          ),
        ],
      );

      final document = packState().read();
      expect(document.operations.single['operationId'], plan.planId);
      expect(document.operations.single['outcome'], 'completed');
      expect(document.selections.single['resourceName'], 'reviewer');
      expect(document.selections.single['selected'], isTrue);
      expect(document.approvals.single['folder'], 'rules');
      expect(document.approvals.single['sourceRequested'], '/source');
    });

    test('persistPackOperation with noSave omits selections', () {
      final plan = PackPlan.create(
        operation: 'skills.install',
        context: const <String, Object?>{'scope': 'user'},
        source: const <String, Object?>{'requestedLocator': '/source'},
        resources: const <PackResourcePlan>[],
      );

      serializer().persistPackOperation(
        state: packState(),
        scope: LifecycleScope.user,
        plan: plan,
        results: const [
          PackResourceResult(
            type: 'skill',
            name: 'reviewer',
            disposition: PackDisposition.installed,
          ),
        ],
        outcome: 'completed',
        packKey: 'owner/repo',
        resourceType: 'skill',
        liveRecords: const <InstallationRecord>[],
        noSave: true,
      );

      final document = packState().read();
      expect(document.operations, hasLength(1));
      expect(document.selections, isEmpty);
    });

    test('removed results are recorded as unselected removals', () {
      final plan = PackPlan.create(
        operation: 'skills.remove',
        context: const <String, Object?>{'scope': 'user'},
        source: const <String, Object?>{'requestedLocator': '/source'},
        resources: const <PackResourcePlan>[],
      );

      serializer().persistPackOperation(
        state: packState(),
        scope: LifecycleScope.user,
        plan: plan,
        results: const [
          PackResourceResult(
            type: 'skill',
            name: 'reviewer',
            disposition: PackDisposition.removed,
          ),
        ],
        outcome: 'completed',
        packKey: 'owner/repo',
        resourceType: 'skill',
        liveRecords: const <InstallationRecord>[],
      );

      final document = packState().read();
      expect(document.selections.single['selected'], isFalse);
      expect(document.selections.single['membership'], 'removed');
    });
  });
}
