import 'dart:async';
import 'dart:convert';

import 'package:agent_resource/src/diagnostics/app_diagnostics.dart';
import 'package:agent_resource/src/lifecycle/lifecycle_models.dart';
import 'package:agent_resource/src/lifecycle/management_documents.dart';
import 'package:agent_resource/src/lifecycle/transaction_journal.dart';
import 'package:crypto/crypto.dart';
import 'package:file/memory.dart';
import 'package:logsmith/logsmith.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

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

void main() {
  late MemoryFileSystem fs;
  late TransactionJournal journal;
  var counter = 0;

  const state = '/project/.agent-resource';
  const nativeRoot = '/project/.claude/skills';
  const location = '/project/.claude/skills/review';
  final trxId = 'trx_${'a' * 32}';
  final trxIdB = 'trx_${'b' * 32}';
  final insId = 'ins_${'1' * 32}';

  String sandbox() => '/tmp/transaction-journal-${++counter}';

  InstallationRecord recordFor({
    ArtifactKind kind = ArtifactKind.skillCopy,
    String recordLocation = location,
    String recordNativeRoot = nativeRoot,
    String? installationId,
    String name = 'review',
    List<int> content = const [1, 2, 3],
    List<DerivedPromptRecord> derivedPrompts = const <DerivedPromptRecord>[],
    String lifecycle = 'live',
  }) => InstallationRecord(
    installationId: installationId ?? insId,
    kind: kind,
    scope: LifecycleScope.project,
    nativeDestination: 'claude',
    nativeForm: 'skill',
    location: recordLocation,
    nativeRoot: recordNativeRoot,
    name: name,
    nativeProfile: null,
    validatedProfiles: const <String>[],
    knownConsumers: const <String>[],
    baseline: baselineForBytes(content),
    lifecycle: lifecycle,
    origin: const <String, Object?>{'method': 'install'},
    backupIds: const <String>[],
    transactionId: null,
    derivedPrompts: derivedPrompts,
  );

  Map<String, Object?> installJournal({
    String? id,
    InstallationRecord? record,
    Map<String, Object?> overrides = const <String, Object?>{},
  }) {
    final transactionId = id ?? trxId;
    final newRecord = record ?? recordFor();
    return <String, Object?>{
      'schemaVersion': 1,
      'transactionId': transactionId,
      'operation': 'install',
      'artifactKind': 'skill-copy',
      'scope': 'project',
      'location': location,
      'nativeRoot': nativeRoot,
      'installationId': newRecord.installationId,
      'stagedPath': journal.stagePath(nativeRoot, transactionId, 'review'),
      'phase': 'prepared',
      'newRecord': newRecord.toJson(),
      'newBaseline': newRecord.baseline.toJson(),
      ...overrides,
    };
  }

  String journalPath(String id) => '$state/transactions/$id.json';

  /// The strict-route decoder fake every test wires explicitly; the default
  /// throws so a test that never expects route decoding fails loudly.
  TransactionDocument noRouteDecode(String encoded) =>
      throw StateError('unexpected route decode');

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    journal = TransactionJournal(
      io: LifecycleIO(fs: fs),
      decodeRouteJournal: noRouteDecode,
    );
  });

  group('readDocument/writeDocument', () {
    test('round-trips one journal object', () {
      final root = sandbox();
      final path = '$root/transactions/$trxId.json';
      final document = installJournal();
      journal.writeDocument(path, document);
      expect(journal.readDocument(path), document);
    });

    test('write is atomic and leaves no temporary siblings', () {
      final root = sandbox();
      final path = '$root/transactions/$trxId.json';
      journal.writeDocument(path, installJournal());
      final siblings = fs
          .directory('$root/transactions')
          .listSync()
          .map((entity) => entity.path)
          .toList();
      expect(siblings, [path]);
    });
  });

  group('advance', () {
    test('merges only the phase and preserves unrelated keys', () {
      final root = sandbox();
      final path = '$root/transactions/$trxId.json';
      final document = installJournal();
      journal.writeDocument(path, document);
      journal.advance(path, 'committed');
      final advanced = journal.readDocument(path);
      expect(advanced['phase'], 'committed');
      for (final key in document.keys) {
        if (key == 'phase') continue;
        expect(
          jsonEncode(advanced[key]),
          jsonEncode(document[key]),
          reason: key,
        );
      }
    });
  });

  group('readTransactions', () {
    test('returns empty when the transactions directory is absent', () {
      sandbox();
      expect(
        journal.readTransactions(state, {ArtifactKind.skillCopy}),
        isEmpty,
      );
    });

    test('validates, filters by kind, sorts by id, and ignores non-json', () {
      sandbox();
      journal.writeDocument(journalPath(trxIdB), installJournal(id: trxIdB));
      journal.writeDocument(journalPath(trxId), installJournal());
      fs.file('$state/transactions/notes.txt').writeAsStringSync('ignore me');
      final result = journal.readTransactions(state, {ArtifactKind.skillCopy});
      expect(
        [for (final transaction in result) transaction['transactionId']],
        [trxId, trxIdB],
      );
      expect(
        journal.readTransactions(state, {ArtifactKind.agentFile}),
        isEmpty,
      );
    });

    test('runs under a fresh metadata budget zone', () {
      sandbox();
      journal.writeDocument(journalPath(trxId), installJournal());
      final outer = MetadataBudget();
      runZoned(() {
        final result = journal.readTransactions(state, {
          ArtifactKind.skillCopy,
        });
        expect(result, isNotEmpty);
      }, zoneValues: <Object, Object?>{metadataBudgetZone: outer});
      expect(
        outer.bytes,
        0,
        reason: 'the scan must charge its own fresh budget, not the caller\'s',
      );
    });
  });

  group('transactionById', () {
    test('reads one valid journal by id and kind', () {
      sandbox();
      journal.writeDocument(journalPath(trxId), installJournal());
      final transaction = journal.transactionById(
        state,
        trxId,
        ArtifactKind.skillCopy,
      );
      expect(transaction['transactionId'], trxId);
    });

    test('rejects malformed ids with exit code 4', () {
      sandbox();
      expect(
        () =>
            journal.transactionById(state, 'not-a-trx', ArtifactKind.skillCopy),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exitCode',
            4,
          ),
        ),
      );
    });

    test('rejects a missing journal file', () {
      sandbox();
      expect(
        () => journal.transactionById(state, trxId, ArtifactKind.skillCopy),
        throwsA(isA<MambaException>()),
      );
    });

    test('rejects a filename/identity mismatch', () {
      sandbox();
      // Write the document at the wrong file name so validation compares the
      // embedded id against a different expected id.
      journal.writeDocument(journalPath(trxIdB), installJournal());
      expect(
        () => journal.transactionById(state, trxIdB, ArtifactKind.skillCopy),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('Unsafe or unsupported transaction'),
          ),
        ),
      );
    });

    test('rejects an artifact kind mismatch', () {
      sandbox();
      journal.writeDocument(journalPath(trxId), installJournal());
      expect(
        () => journal.transactionById(state, trxId, ArtifactKind.agentFile),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('not a agent artifact'),
          ),
        ),
      );
    });
  });

  group('schema-version-1 validation', () {
    test('accepts a valid install journal', () {
      sandbox();
      final validated = journal.validate(installJournal(), state, trxId);
      expect(validated['operation'], 'install');
    });

    test('rejects an unsupported schema version', () {
      sandbox();
      expect(
        () => journal.validate(
          installJournal(overrides: const {'schemaVersion': 3}),
          state,
          trxId,
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('rejects a location escaping the native root', () {
      sandbox();
      expect(
        () => journal.validate(
          installJournal(overrides: const {'location': '/elsewhere/review'}),
          state,
          trxId,
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('escapes native authority'),
          ),
        ),
      );
    });

    test('rejects a wrong staging path', () {
      sandbox();
      expect(
        () => journal.validate(
          installJournal(
            overrides: const {'stagedPath': '/tmp/anywhere/review'},
          ),
          state,
          trxId,
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('staging path'),
          ),
        ),
      );
    });

    test('rejects a wrong quarantine path', () {
      sandbox();
      expect(
        () => journal.validate(
          installJournal(
            overrides: const {'quarantinePath': '/tmp/anywhere/review'},
          ),
          state,
          trxId,
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('quarantine path'),
          ),
        ),
      );
    });

    test('accepts the deterministic quarantine path', () {
      sandbox();
      final validated = journal.validate(
        installJournal(
          overrides: {
            'quarantinePath': journal.quarantinePath(
              nativeRoot,
              trxId,
              location,
            ),
          },
        ),
        state,
        trxId,
      );
      expect(validated['transactionId'], trxId);
    });

    test('rejects skill-canonical outside cleanup in schema v1', () {
      sandbox();
      expect(
        () => journal.validate(
          installJournal(overrides: const {'artifactKind': 'skill-canonical'}),
          state,
          trxId,
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('schema-version-2'),
          ),
        ),
      );
    });

    test('rejects a record whose authority mismatches the journal', () {
      sandbox();
      final mismatched = recordFor(
        recordLocation: '/project/.claude/skills/other',
      );
      expect(
        () =>
            journal.validate(installJournal(record: mismatched), state, trxId),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('do not match'),
          ),
        ),
      );
    });

    test('rejects mismatched baseline evidence', () {
      sandbox();
      expect(
        () => journal.validate(
          installJournal(
            overrides: {
              'newBaseline': baselineForBytes(const [9, 9]).toJson(),
            },
          ),
          state,
          trxId,
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('baseline evidence'),
          ),
        ),
      );
    });

    test('rejects derived prompt evidence for install', () {
      sandbox();
      expect(
        () => journal.validate(
          installJournal(overrides: const {'derivedPrompts': <Object?>[]}),
          state,
          trxId,
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('Derived prompt evidence'),
          ),
        ),
      );
    });

    test('accepts derived prompt quarantine evidence for remove', () {
      sandbox();
      const promptPath = '/project/.claude/commands/review.md';
      final validated = journal.validate(
        installJournal(
          overrides: {
            'operation': 'remove',
            'derivedPrompts': [
              <String, Object?>{
                'path': promptPath,
                'baseline': baselineForBytes(const [4]).toJson(),
                'quarantinePath': journal.quarantinePath(
                  '/project/.claude/commands',
                  trxId,
                  promptPath,
                ),
              },
            ],
          },
        ),
        state,
        trxId,
      );
      expect(validated['operation'], 'remove');
    });

    test('accepts derived prompt staging evidence for restore', () {
      sandbox();
      const promptPath = '/project/.claude/commands/review.md';
      final validated = journal.validate(
        installJournal(
          overrides: {
            'operation': 'restore',
            'derivedPrompts': [
              <String, Object?>{
                'path': promptPath,
                'baseline': baselineForBytes(const [4]).toJson(),
                'wasPresent': true,
                'stagedPath': journal.stagePath(
                  '/project/.claude/commands',
                  trxId,
                  'review.md',
                ),
              },
            ],
          },
        ),
        state,
        trxId,
      );
      expect(validated['operation'], 'restore');
    });
  });

  group('schema-version-2 resource-unit validation', () {
    Map<String, Object?> resourceUnitJournal({
      List<Object?>? entries,
      List<int> publishedIndices = const <int>[],
      Map<String, Object?> overrides = const <String, Object?>{},
    }) {
      const entryLocation = '/project/.claude/skills/review/entry';
      return <String, Object?>{
        'schemaVersion': 2,
        'transactionId': trxId,
        'operation': 'resource-unit-install',
        'artifactKind': 'skill-copy',
        'scope': 'project',
        'location': location,
        'nativeRoot': nativeRoot,
        'installationId': insId,
        'phase': 'prepared',
        'newRecords': [recordFor().toJson()],
        'entries':
            entries ??
            [
              <String, Object?>{
                'index': 0,
                'location': entryLocation,
                'nativeRoot': nativeRoot,
                'artifactKind': 'skill-copy',
                'newBaseline': baselineForBytes(const [5]).toJson(),
                'stagedPath': journal.stagePath(nativeRoot, trxId, '0-entry'),
              },
            ],
        'publishedIndices': publishedIndices,
        ...overrides,
      };
    }

    test('accepts a valid resource-unit journal', () {
      sandbox();
      final validated = journal.validate(resourceUnitJournal(), state, trxId);
      expect(validated['operation'], 'resource-unit-install');
    });

    test('rejects a duplicate entry index', () {
      sandbox();
      final entry =
          (resourceUnitJournal()['entries']! as List).first
              as Map<String, Object?>;
      expect(
        () => journal.validate(
          resourceUnitJournal(entries: [entry, entry]),
          state,
          trxId,
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('Duplicate resource-unit entry index'),
          ),
        ),
      );
    });

    test('rejects an entry escaping its native root', () {
      sandbox();
      expect(
        () => journal.validate(
          resourceUnitJournal(
            entries: [
              <String, Object?>{
                'index': 0,
                'location': '/elsewhere/entry',
                'nativeRoot': nativeRoot,
                'artifactKind': 'skill-copy',
                'newBaseline': baselineForBytes(const [5]).toJson(),
                'stagedPath': journal.stagePath(nativeRoot, trxId, '0-entry'),
              },
            ],
          ),
          state,
          trxId,
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('escapes its native root'),
          ),
        ),
      );
    });

    test('rejects a wrong entry staging path', () {
      sandbox();
      expect(
        () => journal.validate(
          resourceUnitJournal(
            entries: [
              <String, Object?>{
                'index': 0,
                'location': '/project/.claude/skills/review/entry',
                'nativeRoot': nativeRoot,
                'artifactKind': 'skill-copy',
                'newBaseline': baselineForBytes(const [5]).toJson(),
                'stagedPath': '/tmp/wrong/entry',
              },
            ],
          ),
          state,
          trxId,
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('staging evidence is unsafe'),
          ),
        ),
      );
    });

    test('rejects unknown and duplicate published indices', () {
      sandbox();
      expect(
        () => journal.validate(
          resourceUnitJournal(publishedIndices: const [7]),
          state,
          trxId,
        ),
        throwsA(isA<MambaException>()),
      );
      expect(
        () => journal.validate(
          resourceUnitJournal(publishedIndices: const [0, 0]),
          state,
          trxId,
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('accepts a published index of a known entry', () {
      sandbox();
      final validated = journal.validate(
        resourceUnitJournal(publishedIndices: const [0]),
        state,
        trxId,
      );
      expect(validated['publishedIndices'], [0]);
    });
  });

  group('schema-version-2 canonical validation', () {
    InstallationRecord canonicalRecord({
      List<int> content = const [1, 2, 3],
      List<DerivedPromptRecord> derivedPrompts = const <DerivedPromptRecord>[],
    }) => recordFor(
      kind: ArtifactKind.skillCanonical,
      content: content,
      derivedPrompts: derivedPrompts,
    );

    CanonicalJournalChange contentChange(
      InstallationRecord oldRecord,
      InstallationRecord newRecord,
    ) => CanonicalJournalChange(
      location: location,
      nativeRoot: nativeRoot,
      kind: ArtifactKind.skillCanonical,
      removeOld: true,
      publishNew: true,
      oldBaseline: oldRecord.baseline,
      newBaseline: newRecord.baseline,
    );

    Map<String, Object?> canonicalJournal({
      InstallationRecord? old,
      InstallationRecord? desired,
      List<CanonicalJournalChange>? changes,
      List<String> completedActions = const <String>[],
      Map<String, Object?> overrides = const <String, Object?>{},
    }) {
      final oldRecord = old ?? canonicalRecord();
      final newRecord = desired ?? canonicalRecord(content: const [4, 5, 6]);
      final effectiveChanges = changes ?? [contentChange(oldRecord, newRecord)];
      return <String, Object?>{
        'schemaVersion': 2,
        'transactionId': trxId,
        'operation': 'canonical-replace',
        'artifactKind': 'skill-canonical',
        'scope': 'project',
        'location': location,
        'nativeRoot': nativeRoot,
        'installationId': insId,
        'phase': 'prepared',
        'oldRecord': oldRecord.toJson(),
        'newRecord': newRecord.toJson(),
        'changes': [
          for (final change in effectiveChanges)
            change.withTransaction(trxId).toJson(),
        ],
        'completedActions': completedActions,
        ...overrides,
      };
    }

    test('accepts a valid canonical-replace journal', () {
      sandbox();
      final validated = journal.validate(canonicalJournal(), state, trxId);
      expect(validated['operation'], 'canonical-replace');
    });

    test('rejects missing canonical transition records', () {
      sandbox();
      final journalMap = canonicalJournal();
      journalMap.remove('oldRecord');
      expect(
        () => journal.validate(journalMap, state, trxId),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('records are missing'),
          ),
        ),
      );
    });

    test('rejects storage evidence not derived from the change identity', () {
      sandbox();
      final journalMap = canonicalJournal();
      final change =
          (journalMap['changes']! as List).first as Map<String, Object?>;
      change['stagedPath'] = '/tmp/unsafe/staged';
      expect(
        () => journal.validate(journalMap, state, trxId),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('storage evidence is unsafe'),
          ),
        ),
      );
    });

    test('rejects a change escaping its native root', () {
      sandbox();
      final oldRecord = canonicalRecord();
      final newRecord = canonicalRecord(content: const [4, 5, 6]);
      final escaped = CanonicalJournalChange(
        location: '/elsewhere/review',
        nativeRoot: nativeRoot,
        kind: ArtifactKind.skillCanonical,
        removeOld: true,
        publishNew: true,
        oldBaseline: oldRecord.baseline,
        newBaseline: newRecord.baseline,
      );
      expect(
        () => journal.validate(
          canonicalJournal(
            old: oldRecord,
            desired: newRecord,
            changes: [escaped],
          ),
          state,
          trxId,
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('escapes its native root'),
          ),
        ),
      );
    });

    test('rejects malformed completed actions', () {
      sandbox();
      expect(
        () => journal.validate(
          canonicalJournal(completedActions: const ['bogus']),
          state,
          trxId,
        ),
        throwsA(isA<MambaException>()),
      );
      expect(
        () => journal.validate(
          canonicalJournal(completedActions: const ['9-remove']),
          state,
          trxId,
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('accepts in-range completed actions', () {
      sandbox();
      final validated = journal.validate(
        canonicalJournal(completedActions: const ['0-remove', '0-publish']),
        state,
        trxId,
      );
      expect(validated['completedActions'], ['0-remove', '0-publish']);
    });

    test('accepts the exact derived prompt removal evidence', () {
      sandbox();
      const promptPath = '/project/.claude/commands/review.md';
      final prompt = DerivedPromptRecord(
        path: promptPath,
        baseline: baselineForBytes(const [7]),
      );
      final oldRecord = canonicalRecord(derivedPrompts: [prompt]);
      final newRecord = canonicalRecord(content: const [4, 5, 6]);
      final removal = CanonicalJournalChange(
        location: promptPath,
        nativeRoot: '/project/.claude/commands',
        kind: ArtifactKind.promptTemplate,
        removeOld: true,
        publishNew: false,
        oldBaseline: prompt.baseline,
      );
      final validated = journal.validate(
        canonicalJournal(
          old: oldRecord,
          desired: newRecord,
          changes: [contentChange(oldRecord, newRecord), removal],
        ),
        state,
        trxId,
      );
      expect(validated['operation'], 'canonical-replace');
    });

    test(
      'rejects missing prompt removal evidence when replacing to no prompts',
      () {
        sandbox();
        const promptPath = '/project/.claude/commands/review.md';
        final prompt = DerivedPromptRecord(
          path: promptPath,
          baseline: baselineForBytes(const [7]),
        );
        final oldRecord = canonicalRecord(derivedPrompts: [prompt]);
        final newRecord = canonicalRecord(content: const [4, 5, 6]);
        expect(
          () => journal.validate(
            canonicalJournal(
              old: oldRecord,
              desired: newRecord,
              changes: [contentChange(oldRecord, newRecord)],
            ),
            state,
            trxId,
          ),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('derived Prompt removals'),
            ),
          ),
        );
      },
    );
  });

  group('cross-route validation', () {
    test('invokes only the injected decoder and derives display fields', () {
      sandbox();
      var calls = 0;
      final record = recordFor();
      journal = TransactionJournal(
        io: LifecycleIO(fs: fs),
        decodeRouteJournal: (encoded) {
          calls++;
          return <String, Object?>{
            'schemaVersion': 1,
            'transactionId': trxId,
            'operation': 'cross-route',
            'phase': 'prepared',
            'newRecords': [record.toJson()],
            'actions': [
              <String, Object?>{'path': location},
            ],
          };
        },
      );
      final validated = journal.validate(
        <String, Object?>{
          'schemaVersion': 1,
          'transactionId': trxId,
          'operation': 'cross-route',
        },
        state,
        trxId,
      );
      expect(calls, 1);
      expect(validated['artifactKind'], 'skill-copy');
      expect(validated['location'], location);
      expect(validated['installationId'], insId);
    });

    test('wraps a route decode format failure as a refusal', () {
      sandbox();
      journal = TransactionJournal(
        io: LifecycleIO(fs: fs),
        decodeRouteJournal: (encoded) =>
            throw const FormatException('bad route evidence'),
      );
      expect(
        () => journal.validate(
          <String, Object?>{
            'schemaVersion': 1,
            'transactionId': trxId,
            'operation': 'cross-route',
          },
          state,
          trxId,
        ),
        throwsA(
          isA<MambaException>()
              .having((error) => error.exitCode, 'exitCode', 4)
              .having(
                (error) => error.message,
                'message',
                contains('Unsafe or unsupported transaction'),
              ),
        ),
      );
    });
  });

  group('pure journal interpreters', () {
    test('resourceUnitEntries decodes an index-keyed map', () {
      final entries = journal.resourceUnitEntries(<String, Object?>{
        'entries': [
          <String, Object?>{'index': 0, 'location': '/a'},
          <String, Object?>{'index': 2, 'location': '/b'},
        ],
      });
      expect(entries.keys, [0, 2]);
      expect(entries[2]!['location'], '/b');
    });

    test('canonicalJournalChanges round-trips the change codec', () {
      final change = CanonicalJournalChange(
        location: location,
        nativeRoot: nativeRoot,
        kind: ArtifactKind.skillCanonical,
        removeOld: true,
        publishNew: true,
        oldBaseline: baselineForBytes(const [1]),
        newBaseline: baselineForBytes(const [2]),
      ).withTransaction(trxId);
      final decoded = journal.canonicalJournalChanges(<String, Object?>{
        'changes': [change.toJson()],
      });
      expect(decoded, hasLength(1));
      expect(jsonEncode(decoded.single.toJson()), jsonEncode(change.toJson()));
    });

    test('nonNegativeIntList rejects negative values', () {
      expect(journal.nonNegativeIntList(const [0, 3]), [0, 3]);
      expect(
        () => journal.nonNegativeIntList(const [-1]),
        throwsA(isA<FormatException>()),
      );
    });

    test('coordinatedRecords decodes installation records', () {
      final records = journal.coordinatedRecords(<String, Object?>{
        'newRecords': [recordFor().toJson()],
      }, 'newRecords');
      expect(records.single.installationId, insId);
    });

    test('canonicalPromptRemovals derives one removal per derived prompt', () {
      const promptPath = '/project/.claude/commands/review.md';
      final removals = journal.canonicalPromptRemovals(
        recordFor(
          derivedPrompts: [
            DerivedPromptRecord(
              path: promptPath,
              baseline: baselineForBytes(const [7]),
            ),
          ],
        ),
      );
      expect(removals, hasLength(1));
      expect(removals.single.location, promptPath);
      expect(removals.single.nativeRoot, '/project/.claude/commands');
      expect(removals.single.kind, ArtifactKind.promptTemplate);
      expect(removals.single.removeOld, isTrue);
      expect(removals.single.publishNew, isFalse);
    });
  });

  group('transaction identity persistence', () {
    test('owns the transaction document path layout', () {
      expect(journal.transactionsRoot(state), '$state/transactions');
      expect(
        journal.transactionPath(state, trxId),
        '$state/transactions/$trxId.json',
      );
    });

    test('writes, reads, merges, and advances by transaction identity', () {
      sandbox();
      final document = installJournal();
      journal.writeDocumentById(state, trxId, document);
      expect(journal.readDocumentById(state, trxId), document);

      journal.updateDocumentById(state, trxId, <String, Object?>{
        'publishedIndices': const [0],
        'phase': 'published',
      });
      expect(journal.readDocumentById(state, trxId)['publishedIndices'], const [
        0,
      ]);
      expect(journal.readDocumentById(state, trxId)['operation'], 'install');

      journal.advanceDocument(state, trxId, 'committed');
      expect(journal.readDocumentById(state, trxId)['phase'], 'committed');
    });
  });

  group('path layout', () {
    test('stagePath and quarantinePath follow the deterministic layout', () {
      expect(
        journal.stagePath(nativeRoot, trxId, 'review'),
        '/project/.claude/.agent-resource/staging/$trxId/review',
      );
      expect(
        journal.quarantinePath(nativeRoot, trxId, location),
        '/project/.claude/.agent-resource/quarantine/$trxId/review',
      );
      expect(
        journal.quarantineEntryPath(nativeRoot, trxId, 'rolled-back-new'),
        '/project/.claude/.agent-resource/quarantine/$trxId/rolled-back-new',
      );
    });
  });

  group('diagnostics', () {
    TransactionJournal journalWith(List<Record> records, int verbosity) =>
        TransactionJournal(
          io: LifecycleIO(fs: fs),
          decodeRouteJournal: noRouteDecode,
          log: AppDiagnostics.capturing(records.add, verbosity: verbosity),
        );

    List<String> events(List<Record> records) =>
        records.map((record) => record.attrs['event']).cast<String>().toList();

    test(
      'transaction evidence emits correlated trace records only at -VVV',
      () {
        sandbox();
        final trace = <Record>[];
        final traced = journalWith(trace, 3);
        traced.writeDocumentById(state, trxId, installJournal());
        traced.advanceDocument(state, trxId, 'committed');

        expect(
          events(trace),
          containsAll(<String>[
            'lifecycle.transaction.created',
            'lifecycle.transaction.evidence_written',
            'lifecycle.transaction.phase_advanced',
          ]),
        );
        final created = trace.singleWhere(
          (record) => record.attrs['event'] == 'lifecycle.transaction.created',
        );
        expect(created.attrs['transaction_id'], trxId);
        expect(created.attrs['operation'], 'install');
        final advanced = trace.singleWhere(
          (record) =>
              record.attrs['event'] == 'lifecycle.transaction.phase_advanced',
        );
        expect(advanced.attrs['transaction_id'], trxId);
        expect(advanced.attrs['from_phase'], 'prepared');
        expect(advanced.attrs['to_phase'], 'committed');
        expect(trace.toString(), isNot(contains('Reviews code.')));

        final operational = <Record>[];
        final quiet = journalWith(operational, 1);
        quiet.writeDocumentById(state, trxIdB, installJournal(id: trxIdB));
        quiet.advanceDocument(state, trxIdB, 'committed');
        expect(operational, isEmpty);
      },
    );

    test('refused transition validation warns with a stable category', () {
      final records = <Record>[];
      final refusing = journalWith(records, 1);

      expect(
        () => refusing.validate(installJournal(id: trxIdB), state, trxId),
        throwsA(isA<MambaException>()),
      );

      final refusal = records.singleWhere(
        (record) =>
            record.attrs['event'] == 'lifecycle.transaction.transition_refused',
      );
      expect(refusal.attrs['transaction_id'], trxId);
      expect(refusal.attrs['failure_category'], 'invalid_evidence');
      expect(refusal.message, isNot(contains('Reviews code.')));
    });
  });
}
