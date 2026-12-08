import 'dart:convert';
import 'dart:io' as io;

import 'package:agent_resource/src/diagnostics/app_diagnostics.dart';
import 'package:agent_resource/src/lifecycle/backup_store.dart';
import 'package:agent_resource/src/lifecycle/lifecycle_models.dart';
import 'package:agent_resource/src/lifecycle/management_documents.dart';
import 'package:crypto/crypto.dart';
import 'package:file/memory.dart';
import 'package:logsmith/logsmith.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

/// A test-double baseline computation: digests the bytes of one regular file into a
/// single-entry baseline, mirroring what the engine's real `_manifest`
/// produces for a flat artifact closely enough to exercise the store's
/// digest comparisons.
ArtifactBaseline Function(String, ArtifactKind) testManifest(
  MemoryFileSystem fs,
) => (String path, ArtifactKind kind) {
  final bytes = fs.file(path).readAsBytesSync();
  return ArtifactBaseline([
    BaselineEntry(
      path: '.',
      type: 'file',
      length: bytes.length,
      sha256: sha256.convert(bytes).toString(),
      executable: false,
      readOnly: false,
    ),
  ]);
};

ArtifactBaseline baselineForBytes(List<int> bytes) => ArtifactBaseline([
  BaselineEntry(
    path: '.',
    type: 'file',
    length: bytes.length,
    sha256: sha256.convert(bytes).toString(),
    executable: false,
    readOnly: false,
  ),
]);

InstallationRecord recordFor({
  required MemoryFileSystem fs,
  required String root,
  required ArtifactKind kind,
  required List<int> content,
  List<DerivedPromptRecord> derivedPrompts = const <DerivedPromptRecord>[],
  String locationName = 'skill',
}) {
  final location = '$root/live/$locationName';
  fs.file(location)
    ..createSync(recursive: true)
    ..writeAsBytesSync(content, flush: true);
  return InstallationRecord(
    installationId: 'ins_${'1' * 32}',
    kind: kind,
    scope: LifecycleScope.project,
    nativeDestination: 'claude',
    nativeForm: 'skill',
    location: location,
    nativeRoot: '$root/live',
    name: locationName,
    nativeProfile: null,
    validatedProfiles: const <String>[],
    knownConsumers: const <String>[],
    baseline: baselineForBytes(content),
    lifecycle: 'live',
    origin: const <String, Object?>{'method': 'install'},
    backupIds: const <String>[],
    transactionId: 'trx_${'2' * 32}',
    derivedPrompts: derivedPrompts,
  );
}

void main() {
  late MemoryFileSystem fs;
  late BackupStore store;
  var counter = 0;

  String sandbox() {
    counter++;
    return '/tmp/backup-store-$counter';
  }

  String? copySource(
    String source,
    String stage,
    ArtifactKind kind, {
    String? linkDestination,
  }) {
    fs.file(stage).createSync(recursive: true);
    fs.file(source).copySync(stage);
    return null;
  }

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    store = BackupStore(
      io: LifecycleIO(fs: fs),
      computeBaseline: testManifest(fs),
      copySource: copySource,
    );
  });

  group('BackupStore.createBackup', () {
    test('copies the artifact and writes backup metadata atomically', () {
      final root = sandbox();
      final state = '$root/state';
      final record = recordFor(
        fs: fs,
        root: root,
        kind: ArtifactKind.skillCopy,
        content: utf8.encode('skill bytes'),
      );
      final backup = store.createBackup(state, record, 'trx_${'3' * 32}');
      expect(backup.backupId, matches(RegExp(r'^bak_[a-f0-9]{32}$')));
      expect(backup.installationId, record.installationId);
      expect(backup.kind, ArtifactKind.skillCopy);
      expect(backup.retention, 'retained');
      expect(backup.retentionState, BackupRetention.retained);
      expect(
        BackupRetention.values.map((retention) => retention.wireName).toList(),
        ['retained', 'cleaned'],
      );
      expect(
        BackupIntegrity.values.map((integrity) => integrity.wireName).toList(),
        ['unchanged', 'unableToVerify'],
      );
      expect(backup.artifactPath, '$state/backups/${backup.backupId}/artifact');
      expect(fs.file(backup.artifactPath).readAsStringSync(), 'skill bytes');
      final metadata = fs
          .file('$state/backups/${backup.backupId}/backup.json')
          .readAsStringSync();
      final decoded = jsonDecode(metadata) as Map<String, Object?>;
      expect(decoded['backupId'], backup.backupId);
      expect(decoded['artifactKind'], 'skill-copy');
      expect(decoded['schemaVersion'], 1);
      // The atomic write leaves no temporary siblings behind.
      final entries = fs
          .directory('$state/backups/${backup.backupId}')
          .listSync()
          .map((entry) => entry.path)
          .toList();
      expect(entries.any((path) => path.contains('.tmp')), isFalse);
    });

    test('refuses when the independent copy does not match the baseline', () {
      final root = sandbox();
      final state = '$root/state';
      final record = recordFor(
        fs: fs,
        root: root,
        kind: ArtifactKind.skillCopy,
        content: utf8.encode('skill bytes'),
      );
      final corrupted = BackupStore(
        io: LifecycleIO(fs: fs),
        computeBaseline: testManifest(fs),
        copySource: (source, stage, kind, {linkDestination}) {
          fs.file(stage).createSync(recursive: true);
          fs.file(stage).writeAsStringSync('corrupted', flush: true);
          return null;
        },
      );
      expect(
        () => corrupted.createBackup(state, record, 'trx_${'3' * 32}'),
        throwsA(
          isA<MambaException>()
              .having((error) => error.exitCode, 'exitCode', 4)
              .having(
                (error) => error.message,
                'message',
                contains('did not match the owned baseline'),
              ),
        ),
      );
    });

    test('backs up existing derived prompts and skips missing ones', () {
      final root = sandbox();
      final state = '$root/state';
      final presentPath = '$root/live/prompt.md';
      final presentBytes = utf8.encode('prompt bytes');
      fs.file(presentPath)
        ..createSync(recursive: true)
        ..writeAsBytesSync(presentBytes, flush: true);
      final record = recordFor(
        fs: fs,
        root: root,
        kind: ArtifactKind.skillCopy,
        content: utf8.encode('skill bytes'),
        derivedPrompts: [
          DerivedPromptRecord(
            path: presentPath,
            baseline: baselineForBytes(presentBytes),
          ),
          DerivedPromptRecord(
            path: '$root/live/missing.md',
            baseline: baselineForBytes(utf8.encode('never written')),
          ),
        ],
      );
      final backup = store.createBackup(state, record, 'trx_${'3' * 32}');
      expect(backup.derivedPrompts, hasLength(1));
      final prompt = backup.derivedPrompts.single;
      expect(prompt.path, presentPath);
      expect(
        prompt.artifactPath,
        '$state/backups/${backup.backupId}/prompt-0.md',
      );
      expect(fs.file(prompt.artifactPath).readAsStringSync(), 'prompt bytes');
    });

    test(
      'agent artifacts keep their location extension through validation',
      () {
        final root = sandbox();
        final state = '$root/state';
        final record = recordFor(
          fs: fs,
          root: root,
          kind: ArtifactKind.agentFile,
          content: utf8.encode('agent bytes'),
          locationName: 'agent.md',
        );
        final backup = store.createBackup(state, record, 'trx_${'3' * 32}');
        expect(backup.artifactPath, endsWith('/artifact.md'));
        final decoded = BackupRecord.fromJson(backup.toJson(), state);
        expect(decoded.artifactPath, backup.artifactPath);
      },
    );

    test('writes linked artifact baselines as json metadata', () {
      final root = sandbox();
      final state = '$root/state';
      final record = recordFor(
        fs: fs,
        root: root,
        kind: ArtifactKind.skillLink,
        content: utf8.encode('link evidence'),
      );
      final linked = BackupStore(
        io: LifecycleIO(fs: fs),
        // A link artifact is json metadata; the injected baseline computation
        // reproduces the record baseline digest, which is what the engine
        // machinery guarantees for a faithful copy.
        computeBaseline: (path, kind) => record.baseline,
        copySource: copySource,
      );
      final backup = linked.createBackup(state, record, 'trx_${'3' * 32}');
      expect(backup.artifactPath, endsWith('artifact-link.json'));
      final written = jsonDecode(
        fs.file(backup.artifactPath).readAsStringSync(),
      ) as List<Object?>;
      expect(written, hasLength(record.baseline.entries.length));
    });
  });

  group('BackupStore write/read/lookup', () {
    test('writeBackup + backupById round-trips one record', () {
      final root = sandbox();
      final state = '$root/state';
      final record = recordFor(
        fs: fs,
        root: root,
        kind: ArtifactKind.skillCopy,
        content: utf8.encode('skill bytes'),
      );
      final backup = store.createBackup(state, record, 'trx_${'3' * 32}');
      final read = store.backupById(
        state,
        backup.backupId,
        ArtifactKind.skillCopy,
      );
      expect(read.backupId, backup.backupId);
      expect(read.installationId, backup.installationId);
      expect(read.location, backup.location);
      expect(read.retention, 'retained');
      expect(read.artifactPath, backup.artifactPath);
    });

    test('readBackups filters by kind and sorts by id', () {
      final root = sandbox();
      final state = '$root/state';
      final copyRecord = recordFor(
        fs: fs,
        root: root,
        kind: ArtifactKind.skillCopy,
        content: utf8.encode('copy'),
      );
      final first = store.createBackup(state, copyRecord, 'trx_${'3' * 32}');
      final second = store.createBackup(state, copyRecord, 'trx_${'4' * 32}');
      final all = store.readBackups(state, ArtifactKind.values.toSet());
      expect(
        all.map((backup) => backup.backupId).toList(),
        [first.backupId, second.backupId]..sort(),
      );
      expect(
        store.readBackups(state, <ArtifactKind>{ArtifactKind.agentFile}),
        isEmpty,
      );
    });

    test('readBackups returns empty when the backup root is absent', () {
      final root = sandbox();
      expect(
        store.readBackups('$root/state', ArtifactKind.values.toSet()),
        isEmpty,
      );
    });

    test('readBackups refuses a backup root that is not a directory', () {
      final root = sandbox();
      fs.file('$root/state/backups').createSync(recursive: true);
      expect(
        () => store.readBackups('$root/state', ArtifactKind.values.toSet()),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exitCode',
            4,
          ),
        ),
      );
    });

    test('readBackups refuses unexpected non-directory entries', () {
      final root = sandbox();
      final state = '$root/state';
      final record = recordFor(
        fs: fs,
        root: root,
        kind: ArtifactKind.skillCopy,
        content: utf8.encode('copy'),
      );
      store.createBackup(state, record, 'trx_${'3' * 32}');
      fs.file('$state/backups/stray').createSync();
      expect(
        () => store.readBackups(state, ArtifactKind.values.toSet()),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('Unexpected entry in backup storage'),
          ),
        ),
      );
    });

    test('readBackups refuses a backup directory missing metadata', () {
      final root = sandbox();
      final state = '$root/state';
      final record = recordFor(
        fs: fs,
        root: root,
        kind: ArtifactKind.skillCopy,
        content: utf8.encode('copy'),
      );
      final backup = store.createBackup(state, record, 'trx_${'3' * 32}');
      fs.file('$state/backups/${backup.backupId}/backup.json').deleteSync();
      expect(
        () => store.readBackups(state, ArtifactKind.values.toSet()),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('Backup metadata is missing'),
          ),
        ),
      );
    });

    test('backupById rejects malformed or missing identifiers', () {
      final root = sandbox();
      final state = '$root/state';
      expect(
        () => store.backupById(state, 'not-a-backup', ArtifactKind.skillCopy),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('No retained backup'),
          ),
        ),
      );
      expect(
        () =>
            store.backupById(state, 'bak_${'9' * 32}', ArtifactKind.skillCopy),
        throwsA(isA<MambaException>()),
      );
    });

    test('backupById rejects an artifact kind mismatch', () {
      final root = sandbox();
      final state = '$root/state';
      final record = recordFor(
        fs: fs,
        root: root,
        kind: ArtifactKind.skillCopy,
        content: utf8.encode('copy'),
      );
      final backup = store.createBackup(state, record, 'trx_${'3' * 32}');
      expect(
        () => store.backupById(state, backup.backupId, ArtifactKind.agentFile),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('does not match'),
          ),
        ),
      );
    });

    test('decodeBackup wraps invalid documents in a MambaException', () {
      final root = sandbox();
      final state = '$root/state';
      final path = '$state/backups/bak_${'5' * 32}/backup.json';
      fs.file(path)
        ..createSync(recursive: true)
        ..writeAsStringSync(jsonEncode(<String, Object?>{'wrong': true}));
      expect(
        () => store.decodeBackup(path, state),
        throwsA(
          isA<MambaException>()
              .having((error) => error.exitCode, 'exitCode', 4)
              .having(
                (error) => error.message,
                'message',
                contains('Invalid backup record'),
              ),
        ),
      );
    });
  });

  group('BackupStore verification', () {
    test(
      'verifyBackup passes and integrity is unchanged for a sound backup',
      () {
        final root = sandbox();
        final state = '$root/state';
        final record = recordFor(
          fs: fs,
          root: root,
          kind: ArtifactKind.skillCopy,
          content: utf8.encode('copy'),
        );
        final backup = store.createBackup(state, record, 'trx_${'3' * 32}');
        expect(() => store.verifyBackup(backup), returnsNormally);
        expect(store.backupIntegrity(backup), BackupIntegrity.unchanged);
      },
    );

    test('verifyBackup refuses a backup that is not retained', () {
      final root = sandbox();
      final state = '$root/state';
      final record = recordFor(
        fs: fs,
        root: root,
        kind: ArtifactKind.skillCopy,
        content: utf8.encode('copy'),
      );
      final backup = store
          .createBackup(state, record, 'trx_${'3' * 32}')
          .copyWith(retention: 'cleaned');
      expect(
        () => store.verifyBackup(backup),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('not retained'),
          ),
        ),
      );
    });

    test('verifyBackup refuses a changed artifact and integrity degrades', () {
      final root = sandbox();
      final state = '$root/state';
      final record = recordFor(
        fs: fs,
        root: root,
        kind: ArtifactKind.skillCopy,
        content: utf8.encode('copy'),
      );
      final backup = store.createBackup(state, record, 'trx_${'3' * 32}');
      fs.file(backup.artifactPath).writeAsStringSync('tampered', flush: true);
      expect(
        () => store.verifyBackup(backup),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('changed or ambiguous'),
          ),
        ),
      );
      expect(store.backupIntegrity(backup), BackupIntegrity.unableToVerify);
    });
  });

  group('BackupRecord document validation', () {
    test('round-trips through json', () {
      final root = sandbox();
      final state = '$root/state';
      final record = recordFor(
        fs: fs,
        root: root,
        kind: ArtifactKind.skillCopy,
        content: utf8.encode('copy'),
      );
      final backup = store.createBackup(state, record, 'trx_${'3' * 32}');
      final decoded = BackupRecord.fromJson(backup.toJson(), state);
      expect(decoded.backupId, backup.backupId);
      expect(decoded.artifactPath, backup.artifactPath);
      expect(decoded.retention, backup.retention);
    });

    test('rejects an artifact path outside the backup directory', () {
      final root = sandbox();
      final state = '$root/state';
      final record = recordFor(
        fs: fs,
        root: root,
        kind: ArtifactKind.skillCopy,
        content: utf8.encode('copy'),
      );
      final backup = store.createBackup(state, record, 'trx_${'3' * 32}');
      final json = backup.toJson()
        ..['artifactPath'] = '$state/backups/elsewhere/artifact';
      expect(
        () => BackupRecord.fromJson(json, state),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects a schema version that does not match the artifact kind', () {
      final root = sandbox();
      final state = '$root/state';
      final record = recordFor(
        fs: fs,
        root: root,
        kind: ArtifactKind.skillCopy,
        content: utf8.encode('copy'),
      );
      final backup = store.createBackup(state, record, 'trx_${'3' * 32}');
      final json = backup.toJson()..['schemaVersion'] = 2;
      expect(
        () => BackupRecord.fromJson(json, state),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects invalid backup identifiers', () {
      final root = sandbox();
      final state = '$root/state';
      final record = recordFor(
        fs: fs,
        root: root,
        kind: ArtifactKind.skillCopy,
        content: utf8.encode('copy'),
      );
      final backup = store.createBackup(state, record, 'trx_${'3' * 32}');
      final json = backup.toJson()..['backupId'] = 'bogus';
      expect(
        () => BackupRecord.fromJson(json, state),
        throwsA(isA<FormatException>()),
      );
    });

    test('copyWith retention preserves every other field', () {
      final root = sandbox();
      final state = '$root/state';
      final record = recordFor(
        fs: fs,
        root: root,
        kind: ArtifactKind.skillCopy,
        content: utf8.encode('copy'),
      );
      final backup = store.createBackup(state, record, 'trx_${'3' * 32}');
      final cleaned = backup.copyWith(retention: 'cleaned');
      expect(cleaned.retention, 'cleaned');
      expect(cleaned.backupId, backup.backupId);
      expect(cleaned.artifactPath, backup.artifactPath);
      expect(backup.copyWith().retention, 'retained');
      expect(
        () => backup.copyWith(retention: 'unvalidated'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('diagnostics', () {
    BackupStore storeWith(List<Record> records, int verbosity) => BackupStore(
      io: LifecycleIO(fs: fs),
      computeBaseline: testManifest(fs),
      copySource: copySource,
      log: AppDiagnostics.capturing(records.add, verbosity: verbosity),
    );

    List<String> events(List<Record> records) =>
        records.map((record) => record.attrs['event']).cast<String>().toList();

    test(
      'backup creation and verification emit correlated records by verbosity',
      () {
        final root = sandbox();
        final state = '$root/state';
        final record = recordFor(
          fs: fs,
          root: root,
          kind: ArtifactKind.skillCopy,
          content: utf8.encode('private-artifact-bytes'),
        );

        final operational = <Record>[];
        final operationalStore = storeWith(operational, 1);
        final backup = operationalStore.createBackup(
          state,
          record,
          'trx_${'3' * 32}',
        );
        expect(
          events(operational),
          containsAll(<String>[
            'lifecycle.backup.creation_started',
            'lifecycle.backup.created',
          ]),
        );
        expect(
          events(operational),
          isNot(contains('lifecycle.backup.evidence_written')),
        );
        final created = operational.singleWhere(
          (record) => record.attrs['event'] == 'lifecycle.backup.created',
        );
        expect(created.attrs['backup_id'], backup.backupId);
        expect(created.attrs['transaction_id'], 'trx_${'3' * 32}');
        expect(
          operational.toString(),
          isNot(contains('private-artifact-bytes')),
        );

        operationalStore.verifyBackup(backup);
        expect(
          events(operational),
          isNot(contains('lifecycle.backup.verified')),
        );

        final trace = <Record>[];
        final traced = storeWith(trace, 3);
        traced.verifyBackup(backup);
        expect(events(trace), contains('lifecycle.backup.verified'));
      },
    );

    test('verification refusal warns with a stable failure category', () {
      final root = sandbox();
      final state = '$root/state';
      final record = recordFor(
        fs: fs,
        root: root,
        kind: ArtifactKind.skillCopy,
        content: utf8.encode('copy'),
      );
      final records = <Record>[];
      final refusing = storeWith(records, 1);
      final backup = refusing.createBackup(state, record, 'trx_${'3' * 32}');
      fs.file(backup.artifactPath).writeAsStringSync('tampered', flush: true);

      expect(
        () => refusing.verifyBackup(backup),
        throwsA(isA<MambaException>()),
      );

      final refusal = records.singleWhere(
        (record) =>
            record.attrs['event'] == 'lifecycle.backup.verification_refused',
      );
      expect(refusal.attrs['backup_id'], backup.backupId);
      expect(refusal.attrs['failure_category'], 'evidence_changed');
      expect(refusal.message, isNot(contains('tampered')));
    });
  });

  group('backup store module boundaries', () {
    test('backup_store never imports the lifecycle engine', () {
      final source = io.File('lib/src/lifecycle/backup_store.dart')
          .readAsStringSync();
      final offenders = <String>[];
      for (final line in source.split('\n')) {
        final trimmed = line.trim();
        if (!trimmed.startsWith('import ') && !trimmed.startsWith('export ')) {
          continue;
        }
        if (trimmed.contains('lifecycle_state_service') ||
            trimmed.contains('lifecycle_canonical') ||
            trimmed.contains('route_migration_service') ||
            trimmed.contains('/services/')) {
          offenders.add(trimmed);
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            'the backup store must stay importable without the lifecycle '
            'facade or any service-layer file so the dependency direction '
            'store <- engine cannot become circular',
      );
    });
  });
}
