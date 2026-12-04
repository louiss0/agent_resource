import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/src/lifecycle/backup_store.dart';
import 'package:agent_resource/src/lifecycle/ledger_store.dart';
import 'package:agent_resource/src/lifecycle/lifecycle_models.dart';
import 'package:agent_resource/src/lifecycle/management_documents.dart';
import 'package:agent_resource/src/lifecycle/transaction_completion.dart';
import 'package:agent_resource/src/lifecycle/transaction_journal.dart';
import 'package:crypto/crypto.dart';
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

ArtifactBaseline _baselineForBytes(List<int> bytes) => ArtifactBaseline([
  BaselineEntry(
    path: '.',
    type: 'file',
    length: bytes.length,
    sha256: sha256.convert(bytes).toString(),
    executable: false,
    readOnly: false,
  ),
]);

final class _NoopCompletionEngine implements TransactionCompletionEngine {
  @override
  void applyCanonicalChange(
    CanonicalJournalChange change,
    List<String> completed,
    String transactionPath,
    int index,
  ) {}

  @override
  void prepareStaging(String nativeRoot) {}

  @override
  void requireAbsent(String path) {}

  @override
  void requireCanonicalPromptRemovalsApplied(
    List<CanonicalJournalChange> changes, {
    bool cleanupPending = false,
  }) {}

  @override
  void verifyBaseline(
    String path,
    ArtifactBaseline expected,
    ArtifactKind kind,
  ) {}

  @override
  void verifyCoordinatedRecordState(InstallationRecord record) {}
}

void main() {
  late MemoryFileSystem fs;
  late LifecycleIO io;
  late LedgerStore ledger;
  late TransactionJournal journal;
  late TransactionCompletion completion;

  const state = '/project/.agent-resource';
  const location = '/project/.claude/skills/review';
  const nativeRoot = '/project/.claude/skills';
  final transactionId = 'trx_${'a' * 32}';
  final installationId = 'ins_${'1' * 32}';

  InstallationRecord recordFor({
    String lifecycle = 'live',
    List<int> content = const [1, 2, 3],
  }) => InstallationRecord(
    installationId: installationId,
    kind: ArtifactKind.skillCopy,
    scope: LifecycleScope.project,
    nativeDestination: 'claude',
    nativeForm: 'skill',
    location: location,
    nativeRoot: nativeRoot,
    name: 'review',
    nativeProfile: null,
    validatedProfiles: const <String>[],
    knownConsumers: const <String>[],
    baseline: _baselineForBytes(content),
    lifecycle: lifecycle,
    origin: const <String, Object?>{'method': 'install'},
    backupIds: const <String>[],
    transactionId: null,
    derivedPrompts: const <DerivedPromptRecord>[],
  );

  TransactionDocument coordinatedTransaction(
    InstallationRecord oldRecord,
    InstallationRecord newRecord,
  ) => <String, Object?>{
    'schemaVersion': 2,
    'transactionId': transactionId,
    'operation': 'resource-unit-install',
    'artifactKind': 'skill-copy',
    'scope': 'project',
    'location': location,
    'nativeRoot': nativeRoot,
    'entries': const <Object?>[],
    'oldRecords': [oldRecord.toJson()],
    'newRecords': [newRecord.toJson()],
    'publishedIndices': const <int>[],
    'phase': 'prepared',
  };

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    io = LifecycleIO(fs: fs);
    ledger = LedgerStore(io);
    journal = TransactionJournal(
      io: io,
      decodeRouteJournal: (_) => throw StateError('unexpected route decode'),
    );
    completion = TransactionCompletion(
      io: io,
      journal: journal,
      ledger: ledger,
      backups: BackupStore(
        io: io,
        computeBaseline: (_, _) => throw StateError('unexpected baseline'),
        copySource: (_, _, _, {linkDestination}) =>
            throw StateError('unexpected copy'),
      ),
      engine: _NoopCompletionEngine(),
    );
  });

  test('complete commits a prepared schema-version-1 install journal', () {
    final newRecord = recordFor();
    final transaction = <String, Object?>{
      'schemaVersion': 1,
      'transactionId': transactionId,
      'operation': 'install',
      'artifactKind': 'skill-copy',
      'scope': 'project',
      'location': location,
      'nativeRoot': nativeRoot,
      'installationId': installationId,
      'phase': 'prepared',
      'newRecord': newRecord.toJson(),
      'newBaseline': newRecord.baseline.toJson(),
    };
    journal.writeDocumentById(state, transactionId, transaction);
    ledger.writeAll(state, const [], preserveUnknownKeys: false);

    expect(completion.complete(state, transaction), 'committed');

    expect(ledger.read(state).single.installationId, installationId);
    expect(
      journal.readDocumentById(state, transactionId)['phase'],
      'committed',
    );
  });

  group('coordinated completion and record reconciliation', () {
    test('commit replaces old evidence with desired records', () {
      final oldRecord = recordFor();
      final newRecord = recordFor(content: const [4, 5, 6]);
      ledger.writeAll(state, [oldRecord], preserveUnknownKeys: false);

      completion.commitCoordinatedRecords(
        state,
        coordinatedTransaction(oldRecord, newRecord),
        [newRecord],
      );

      expect(
        jsonEncode(ledger.read(state).single.toJson()),
        jsonEncode(newRecord.toJson()),
      );
    });

    test(
      'commit refuses management evidence changed outside the transaction',
      () {
        final oldRecord = recordFor();
        final newRecord = recordFor(content: const [4, 5, 6]);
        ledger.writeAll(state, [
          recordFor(content: const [9]),
        ], preserveUnknownKeys: false);

        expect(
          () => completion.commitCoordinatedRecords(
            state,
            coordinatedTransaction(oldRecord, newRecord),
            [newRecord],
          ),
          throwsA(
            isA<MambaException>()
                .having((error) => error.exitCode, 'exitCode', 6)
                .having(
                  (error) => error.message,
                  'message',
                  contains(
                    'Management evidence changed before coordinated recovery',
                  ),
                ),
          ),
        );
      },
    );

    test('restore rewrites old records while preserving unrelated rows', () {
      final oldRecord = recordFor();
      final newRecord = recordFor(content: const [4, 5, 6]);
      final unrelated = InstallationRecord(
        installationId: 'ins_${'2' * 32}',
        kind: ArtifactKind.skillCopy,
        scope: LifecycleScope.project,
        nativeDestination: 'claude',
        nativeForm: 'skill',
        location: '/project/.claude/skills/other',
        nativeRoot: nativeRoot,
        name: 'other',
        nativeProfile: null,
        validatedProfiles: const <String>[],
        knownConsumers: const <String>[],
        baseline: _baselineForBytes(const [8]),
        lifecycle: 'live',
        origin: const <String, Object?>{'method': 'install'},
        backupIds: const <String>[],
        transactionId: null,
        derivedPrompts: const <DerivedPromptRecord>[],
      );
      ledger.writeAll(state, [
        newRecord,
        unrelated,
      ], preserveUnknownKeys: false);

      completion.restoreCoordinatedRecords(
        state,
        coordinatedTransaction(oldRecord, newRecord),
      );

      expect([
        for (final record in ledger.read(state)) record.installationId,
      ], [installationId, unrelated.installationId]..sort());
      expect(
        jsonEncode(
          ledger
              .read(state)
              .firstWhere((record) => record.installationId == installationId)
              .toJson(),
        ),
        jsonEncode(oldRecord.toJson()),
      );
    });

    test('completeResourceUnit publishes, commits, cleans, and advances', () {
      final newRecord = recordFor();
      const entryLocation = '/project/.claude/skills/review/entry';
      final stagedPath = journal.stagePath(
        nativeRoot,
        transactionId,
        '0-entry',
      );
      fs.directory(fs.path.dirname(stagedPath)).createSync(recursive: true);
      fs.file(stagedPath).writeAsBytesSync(const [7, 8, 9]);
      final transaction = <String, Object?>{
        ...coordinatedTransaction(newRecord, newRecord),
        'entries': [
          <String, Object?>{
            'index': 0,
            'location': entryLocation,
            'nativeRoot': nativeRoot,
            'artifactKind': 'skill-copy',
            'newBaseline': _baselineForBytes(const [7, 8, 9]).toJson(),
            'stagedPath': stagedPath,
          },
        ],
      };
      journal.writeDocumentById(state, transactionId, transaction);
      ledger.writeAll(state, const [], preserveUnknownKeys: false);

      expect(completion.completeResourceUnit(state, transaction), 'committed');

      expect(fs.file(entryLocation).readAsBytesSync(), const [7, 8, 9]);
      expect(
        fs.typeSync(stagedPath, followLinks: false),
        FileSystemEntityType.notFound,
      );
      expect(
        fs.typeSync(fs.path.dirname(stagedPath), followLinks: false),
        FileSystemEntityType.notFound,
      );
      expect(ledger.read(state).single.installationId, installationId);
      final persisted = journal.readDocumentById(state, transactionId);
      expect(persisted['phase'], 'committed');
      expect(persisted['publishedIndices'], const [0]);
    });

    test('coordinatedRecordsMatch recognizes old and committed states', () {
      final oldRecord = recordFor();
      final newRecord = recordFor(content: const [4, 5, 6]);
      ledger.writeAll(state, [newRecord], preserveUnknownKeys: false);

      expect(
        completion.coordinatedRecordsMatch(
          state,
          [oldRecord],
          [newRecord],
          committed: true,
        ),
        isTrue,
      );
      expect(
        completion.coordinatedRecordsMatch(
          state,
          [oldRecord],
          [newRecord],
          committed: false,
        ),
        isFalse,
      );
    });
  });
}
