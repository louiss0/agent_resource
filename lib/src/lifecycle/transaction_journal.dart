import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mamba/mamba.dart';
import 'package:path/path.dart' as p;
import 'package:logsmith/logsmith.dart';

import '../diagnostics/app_diagnostics.dart';
import 'lifecycle_models.dart';
import 'lifecycle_validation.dart';
import 'management_documents.dart';

/// One raw journal document as decoded bounded JSON.
typedef TransactionDocument = Map<String, Object?>;

/// Decodes foreign cross-route evidence without making the lifecycle journal
/// import the conversion module. The facade supplies a closure over
/// `RouteJournalEvidence.decode(...).toJson()`, so the strict route schema
/// stays conversion-owned while this module never imports the conversion
/// layer or the service facade.
typedef RouteJournalDecoder = TransactionDocument Function(String encoded);

/// One canonical transition step recorded in a schema-version-2 journal.
///
/// The type is journal-owned because the schema validation of a coordinated
/// transaction must reconstruct exactly the same deterministic staged and
/// quarantine paths the active writer used; keeping the codec in one place
/// keeps validation and execution from diverging. `withTransaction` uses the
/// host path context rather than the IO seam, exactly as the original
/// engine-side implementation did.
final class CanonicalJournalChange {
  const CanonicalJournalChange({
    required this.location,
    required this.nativeRoot,
    required this.kind,
    required this.removeOld,
    required this.publishNew,
    this.oldBaseline,
    this.newBaseline,
    this.stagedPath,
    this.quarantinePath,
  });

  final String location;
  final String nativeRoot;
  final ArtifactKind kind;
  final bool removeOld;
  final bool publishNew;
  final ArtifactBaseline? oldBaseline;
  final ArtifactBaseline? newBaseline;
  final String? stagedPath;
  final String? quarantinePath;

  CanonicalJournalChange withTransaction(
    String transactionId,
  ) => CanonicalJournalChange(
    location: location,
    nativeRoot: nativeRoot,
    kind: kind,
    removeOld: removeOld,
    publishNew: publishNew,
    oldBaseline: oldBaseline,
    newBaseline: newBaseline,
    stagedPath: publishNew
        ? p.join(
            p.dirname(nativeRoot),
            '.agent-resource',
            'staging',
            transactionId,
            '${sha256.convert(utf8.encode(location)).toString().substring(0, 16)}-${p.basename(location)}',
          )
        : null,
    quarantinePath: removeOld
        ? p.join(
            p.dirname(nativeRoot),
            '.agent-resource',
            'quarantine',
            transactionId,
            '${sha256.convert(utf8.encode(location)).toString().substring(0, 16)}-${p.basename(location)}',
          )
        : null,
  );

  factory CanonicalJournalChange.fromJson(Object? value) {
    final map = requireObject(value, 'canonical change');
    return CanonicalJournalChange(
      location: requireAbsolutePath(requireString(map, 'location')),
      nativeRoot: requireAbsolutePath(requireString(map, 'nativeRoot')),
      kind: artifactKindFromWire(requireString(map, 'artifactKind')),
      removeOld: requireBool(map, 'removeOld'),
      publishNew: requireBool(map, 'publishNew'),
      oldBaseline: map['oldBaseline'] == null
          ? null
          : ArtifactBaseline.fromJson(map['oldBaseline']),
      newBaseline: map['newBaseline'] == null
          ? null
          : ArtifactBaseline.fromJson(map['newBaseline']),
      stagedPath: map['stagedPath'] == null
          ? null
          : requireAbsolutePath(requireString(map, 'stagedPath')),
      quarantinePath: map['quarantinePath'] == null
          ? null
          : requireAbsolutePath(requireString(map, 'quarantinePath')),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'location': location,
    'nativeRoot': nativeRoot,
    'artifactKind': kind.wireName,
    'removeOld': removeOld,
    'publishNew': publishNew,
    if (oldBaseline != null) 'oldBaseline': oldBaseline!.toJson(),
    if (newBaseline != null) 'newBaseline': newBaseline!.toJson(),
    if (stagedPath != null) 'stagedPath': stagedPath,
    if (quarantinePath != null) 'quarantinePath': quarantinePath,
  };
}

/// The transaction-journal persistence and validation store.
///
/// The store owns journal reading, lookup, schema validation, advancing and
/// writing under a state root, plus the pure journal interpreters shared by
/// validation and engine execution. It owns no execution: filesystem
/// rollback interpretation, quarantine or copy-back execution, staging,
/// baseline verification and recovery policy remain engine-side. Document
/// completion state machines and coordinated record reconciliation sit one
/// layer above this store in `transaction_completion.dart`.
///
/// Every write flows through the management-document primitives, so journal
/// documents are published atomically; nothing here serializes concurrently —
/// callers must run inside the engine's coordinated mutation zone. Writes are
/// trusted engine output and deliberately do not schema-validate; validation
/// happens at the scan and recovery read seams.
final class TransactionJournal {
  TransactionJournal({
    required this.io,
    required this.decodeRouteJournal,
    AppDiagnostics? log,
  }) : log = log ?? AppDiagnostics.sharedSilent,
       documents = ManagementDocuments(io);

  /// The filesystem seam every journal operation flows through.
  final LifecycleIO io;

  /// The strict cross-route evidence decoder, injected by the facade.
  final RouteJournalDecoder decodeRouteJournal;

  /// The opt-in diagnostic side channel. It is silent by default.
  final AppDiagnostics log;

  /// The management-document primitives shared with the engine facade.
  final ManagementDocuments documents;

  /// Reads one journal document as a bounded JSON object.
  ///
  /// This is a bounded object decode only; it is not schema validation. It is
  /// intended for journals the current mutation wrote and for internal
  /// merge-then-write operations.
  TransactionDocument readDocument(String path) =>
      requireObject(documents.read(path), 'transaction');

  /// Publishes one journal document atomically.
  ///
  /// Writers are trusted engine code inside the lifecycle coordination zone;
  /// validation happens at the scan and recovery read seams, so this method
  /// deliberately does not schema-validate.
  void writeDocument(String path, TransactionDocument value) {
    documents.write(path, value);
    final transactionId = value['transactionId'];
    if (value['phase'] == 'prepared') {
      log.trace(
        'lifecycle transaction created',
        attrs: <String, Object?>{
          'event': 'lifecycle.transaction.created',
          if (transactionId is String) 'transaction_id': transactionId,
          if (value['operation'] is String) 'operation': value['operation'],
        },
      );
    }
    log.trace(
      'lifecycle transaction evidence written',
      attrs: <String, Object?>{
        'event': 'lifecycle.transaction.evidence_written',
        if (transactionId is String) 'transaction_id': transactionId,
        'evidence_kind': 'journal',
      },
    );
  }

  /// The manager-owned transaction journal directory under [state].
  String transactionsRoot(String state) =>
      io.fs.path.join(state, 'transactions');

  /// The manager-owned path of one transaction document under [state].
  ///
  /// The journal owns the `state/transactions/<id>.json` layout so callers
  /// never reconstruct persistence paths or depend on their spelling.
  String transactionPath(String state, String transactionId) =>
      io.fs.path.join(transactionsRoot(state), '$transactionId.json');

  /// Reads one unvalidated journal document by state root and identity.
  TransactionDocument readDocumentById(String state, String transactionId) =>
      readDocument(transactionPath(state, transactionId));

  /// Publishes one journal document by state root and identity.
  void writeDocumentById(
    String state,
    String transactionId,
    TransactionDocument value,
  ) => writeDocument(transactionPath(state, transactionId), value);

  /// Merges [updates] into one journal document by state root and identity.
  ///
  /// Existing evidence keys not present in [updates] are preserved exactly;
  /// this is the single owner of the journal merge-then-write mechanism.
  void updateDocumentById(
    String state,
    String transactionId,
    Map<String, Object?> updates,
  ) => writeDocumentById(state, transactionId, <String, Object?>{
    ...readDocumentById(state, transactionId),
    ...updates,
  });

  /// Advances one journal to [phase] by state root and transaction identity.
  void advanceDocument(String state, String transactionId, String phase) {
    final current = readDocumentById(state, transactionId);
    final previous = current['phase'];
    updateDocumentById(state, transactionId, <String, Object?>{'phase': phase});
    log.trace(
      'lifecycle transaction phase advanced',
      attrs: <String, Object?>{
        'event': 'lifecycle.transaction.phase_advanced',
        'transaction_id': transactionId,
        if (previous is String) 'from_phase': previous,
        'to_phase': phase,
      },
    );
  }

  /// Merges [updates] into the journal document at [path].
  ///
  /// This path-based form exists for engine action evidence that already
  /// carries a journal-owned path; new callers should prefer
  /// [updateDocumentById] so transaction layout remains journal-owned.
  void updateDocument(String path, Map<String, Object?> updates) {
    writeDocument(path, <String, Object?>{...readDocument(path), ...updates});
  }

  /// Advances one journal to [phase], merging the phase into the existing
  /// document so no other evidence is replaced.
  void advance(String path, String phase) {
    final current = readDocument(path);
    final previous = current['phase'];
    updateDocument(path, <String, Object?>{'phase': phase});
    final transactionId = current['transactionId'];
    log.trace(
      'lifecycle transaction phase advanced',
      attrs: <String, Object?>{
        'event': 'lifecycle.transaction.phase_advanced',
        if (transactionId is String) 'transaction_id': transactionId,
        if (previous is String) 'from_phase': previous,
        'to_phase': phase,
      },
    );
  }

  /// Reads every transaction journal under [state] whose artifact kind is in
  /// [kinds], validating each candidate and sorting by transaction
  /// identifier. The scan runs under a fresh metadata budget so a wide
  /// transactions directory cannot exhaust the enclosing mutation's budget.
  List<TransactionDocument> readTransactions(
    String state,
    Set<ArtifactKind> kinds,
  ) {
    return runZoned(() {
      final root = transactionsRoot(state);
      if (io.type(root, followLinks: false) == FileSystemEntityType.notFound) {
        return <TransactionDocument>[];
      }
      final result = <TransactionDocument>[];
      for (final file in io.list(root)) {
        if (io.fs.path.extension(file.path) != '.json') continue;
        final transaction = validate(
          readDocument(file.path),
          state,
          io.fs.path.basenameWithoutExtension(file.path),
        );
        if (kinds.any((kind) => kind.wireName == transaction['artifactKind'])) {
          result.add(transaction);
        }
      }
      result.sort(
        (left, right) =>
            '${left['transactionId']}'.compareTo('${right['transactionId']}'),
      );
      return result;
    }, zoneValues: <Object, Object?>{metadataBudgetZone: MetadataBudget()});
  }

  /// Reads exactly one transaction journal by identifier and artifact kind,
  /// validating the journal against its filename identity.
  TransactionDocument transactionById(
    String state,
    String id,
    ArtifactKind kind,
  ) {
    if (!RegExp(r'^trx_[a-f0-9]{32}$').hasMatch(id)) {
      throw MambaException('Invalid transaction ID.', exitCode: 4);
    }
    final path = transactionPath(state, id);
    if (io.type(path, followLinks: false) != FileSystemEntityType.file) {
      throw MambaException(
        'No transaction $id exists in the selected scope.',
        exitCode: 4,
      );
    }
    final transaction = validate(readDocument(path), state, id);
    if (transaction['artifactKind'] != kind.wireName) {
      throw MambaException(
        'The transaction is not a ${_resourceLabel(kind)} artifact.',
        exitCode: 4,
      );
    }
    return transaction;
  }

  /// The full schema validation and normalization trust boundary for one
  /// journal document. Validation is lexical and authority-shaped only: it
  /// never reads the ledger, backups, or the live filesystem.
  TransactionDocument validate(
    TransactionDocument transaction,
    String state,
    String expectedId,
  ) {
    try {
      final schemaVersion = requireInteger(transaction, 'schemaVersion');
      if (requireId(requireString(transaction, 'transactionId'), 'trx') !=
              expectedId ||
          (schemaVersion != 1 && schemaVersion != 2)) {
        throw const FormatException(
          'Transaction identity or schema is invalid.',
        );
      }
      if (transaction['operation'] == 'cross-route') {
        return _validateRouteTransaction(transaction, expectedId);
      }
      if (schemaVersion == 2) {
        return _validateCoordinatedTransaction(transaction, state, expectedId);
      }
      final operation = requireEnumValue(
        requireString(transaction, 'operation'),
        const ['install', 'adopt', 'replace', 'remove', 'restore', 'cleanup'],
      );
      final artifactKind = requireEnumValue(
        requireString(transaction, 'artifactKind'),
        const ['skill-copy', 'skill-link', 'skill-canonical', 'agent-file'],
      );
      if (artifactKind == 'skill-canonical' && operation != 'cleanup') {
        throw const FormatException(
          'Canonical transitions require schema-version-2 evidence.',
        );
      }
      requireEnumValue(requireString(transaction, 'scope'), const [
        'project',
        'user',
      ]);
      final location = requireAbsolutePath(
        requireString(transaction, 'location'),
      );
      final nativeRoot = requireAbsolutePath(
        requireString(transaction, 'nativeRoot'),
      );
      if (operation != 'cleanup' &&
          !io.fs.path.isWithin(nativeRoot, location)) {
        throw const FormatException(
          'Transaction location escapes native authority.',
        );
      }
      requireEnumValue(requireString(transaction, 'phase'), const [
        'prepared',
        'quarantined',
        'absentVerified',
        'published',
        'committedCleanupPending',
        'cleanupVerified',
        'committed',
        'rolledBack',
        'failedRestored',
        'recoveryRequired',
        'recoveringRollback',
        'recoveringComplete',
      ]);
      final oldRecord = transaction['oldRecord'] == null
          ? null
          : InstallationRecord.fromJson(transaction['oldRecord']);
      final newRecord = transaction['newRecord'] == null
          ? null
          : InstallationRecord.fromJson(transaction['newRecord']);
      final kindName = transaction['artifactKind']! as String;
      final staged = transaction['stagedPath'];
      if (staged is String) {
        final expectedName = kindName != 'agent-file'
            ? (newRecord ?? oldRecord)?.name
            : io.fs.path.basename(location);
        final expected = io.fs.path.join(
          io.fs.path.dirname(nativeRoot),
          '.agent-resource',
          'staging',
          expectedId,
          expectedName,
        );
        if (!io.fs.path.equals(requireAbsolutePath(staged), expected)) {
          throw const FormatException(
            'Transaction staging path does not match its identity.',
          );
        }
      }
      final quarantine = transaction['quarantinePath'];
      if (quarantine is String) {
        final expected = operation == 'cleanup'
            ? io.fs.path.join(
                state,
                'backups',
                requireId(requireString(transaction, 'backupId'), 'bak'),
                'cleanup-quarantine',
              )
            : io.fs.path.join(
                io.fs.path.dirname(nativeRoot),
                '.agent-resource',
                'quarantine',
                expectedId,
                io.fs.path.basename(location),
              );
        if (!io.fs.path.equals(requireAbsolutePath(quarantine), expected)) {
          throw const FormatException(
            'Transaction quarantine path does not match its identity.',
          );
        }
      }
      final derivedEntries = transaction['derivedPrompts'];
      if (derivedEntries != null) {
        if (operation != 'remove' && operation != 'restore') {
          throw const FormatException(
            'Derived prompt evidence is unexpected for this operation.',
          );
        }
        for (final value in requireList(derivedEntries, 'derived prompts')) {
          final entry = requireObject(value, 'derived prompt');
          final promptPath = requireAbsolutePath(requireString(entry, 'path'));
          ArtifactBaseline.fromJson(entry['baseline']);
          final basename = io.fs.path.basename(promptPath);
          final promptRoot = io.fs.path.dirname(promptPath);
          if (operation == 'remove') {
            if (entry['stagedPath'] != null ||
                !io.fs.path.equals(
                  requireAbsolutePath(requireString(entry, 'quarantinePath')),
                  quarantinePath(promptRoot, expectedId, promptPath),
                )) {
              throw const FormatException(
                'Derived prompt quarantine path does not match its identity.',
              );
            }
          } else {
            if (entry['wasPresent'] is! bool ||
                !io.fs.path.equals(
                  requireAbsolutePath(requireString(entry, 'stagedPath')),
                  stagePath(promptRoot, expectedId, basename),
                )) {
              throw const FormatException(
                'Derived prompt staging path does not match its identity.',
              );
            }
          }
        }
      }
      for (final record in [oldRecord, newRecord]) {
        if (record == null) continue;
        if (!io.fs.path.equals(record.location, location) ||
            !io.fs.path.equals(record.nativeRoot, nativeRoot) ||
            (record == newRecord && record.kind.wireName != kindName) ||
            (record == oldRecord &&
                kindName == 'agent-file' &&
                record.kind != ArtifactKind.agentFile) ||
            (transaction['installationId'] is String &&
                record.installationId != transaction['installationId'])) {
          throw const FormatException(
            'Transaction record and physical authority do not match.',
          );
        }
      }
      if (oldRecord != null &&
          transaction['oldBaseline'] != null &&
          jsonEncode(oldRecord.baseline.toJson()) !=
              jsonEncode(transaction['oldBaseline'])) {
        throw const FormatException(
          'Original baseline evidence does not match.',
        );
      }
      if (newRecord != null &&
          transaction['newBaseline'] != null &&
          jsonEncode(newRecord.baseline.toJson()) !=
              jsonEncode(transaction['newBaseline'])) {
        throw const FormatException('New baseline evidence does not match.');
      }
      return transaction;
    } on FormatException catch (error) {
      log.warning(
        'lifecycle transaction transition refused',
        attrs: <String, Object?>{
          'event': 'lifecycle.transaction.transition_refused',
          'transaction_id': expectedId,
          'failure_category': 'invalid_evidence',
        },
      );
      throw MambaException(
        'Unsafe or unsupported transaction $expectedId: ${error.message}',
        exitCode: 4,
      );
    }
  }

  /// Validates strict cross-route journal evidence and derives the display
  /// fields the shared recovery surface summarizes. The strict foreign-format
  /// decode runs behind the injected [decodeRouteJournal] so this module
  /// never imports the conversion layer.
  TransactionDocument _validateRouteTransaction(
    TransactionDocument transaction,
    String expectedId,
  ) {
    try {
      final doc = decodeRouteJournal(jsonEncode(transaction));
      final firstNew = InstallationRecord.fromJson(
        (doc['newRecords'] as List).first,
      );
      final firstAction = (doc['actions'] as List).first as Map;
      return <String, Object?>{
        ...doc,
        'artifactKind': firstNew.kind.wireName,
        'location': firstAction['path'],
        'installationId': firstNew.installationId,
      };
    } on FormatException catch (error) {
      throw MambaException(
        'Unsafe or unsupported transaction $expectedId: ${error.message}',
        exitCode: 4,
      );
    }
  }

  /// Schema-version-2 validation for coordinated transactions: lexical and
  /// authority validation only, with no filesystem or ledger reads.
  TransactionDocument _validateCoordinatedTransaction(
    TransactionDocument transaction,
    String state,
    String expectedId,
  ) {
    final operation = requireEnumValue(
      requireString(transaction, 'operation'),
      const [
        'resource-unit-install',
        'canonical-replace',
        'canonical-remove',
        'canonical-detach',
        'canonical-restore',
      ],
    );
    artifactKindFromWire(requireString(transaction, 'artifactKind'));
    final scope = requireEnumValue(requireString(transaction, 'scope'), const [
      'project',
      'user',
    ]);
    requireEnumValue(requireString(transaction, 'phase'), const [
      'prepared',
      'quarantined',
      'published',
      'committedCleanupPending',
      'committed',
      'rolledBack',
      'failedRestored',
      'recoveryRequired',
      'recoveringRollback',
      'recoveringComplete',
    ]);
    final location = requireAbsolutePath(
      requireString(transaction, 'location'),
    );
    final nativeRoot = requireAbsolutePath(
      requireString(transaction, 'nativeRoot'),
    );
    if (!io.fs.path.isWithin(nativeRoot, location)) {
      throw const FormatException(
        'Coordinated location escapes its native root.',
      );
    }
    final records = <InstallationRecord>[];
    for (final key in const ['oldRecord', 'newRecord']) {
      if (transaction[key] != null) {
        records.add(InstallationRecord.fromJson(transaction[key]));
      }
    }
    for (final key in const ['oldRecords', 'newRecords']) {
      if (transaction[key] != null) {
        records.addAll([
          for (final value in requireList(transaction[key], key))
            InstallationRecord.fromJson(value),
        ]);
      }
    }
    if (records.isEmpty ||
        records.any(
          (record) =>
              record.scope.name != scope ||
              (record.installationId != transaction['installationId'] &&
                  operation != 'resource-unit-install'),
        ) ||
        !records.any(
          (record) =>
              io.fs.path.equals(record.location, location) &&
              io.fs.path.equals(record.nativeRoot, nativeRoot),
        )) {
      throw const FormatException(
        'Coordinated record authority is inconsistent.',
      );
    }
    if (operation == 'resource-unit-install') {
      final entries = requireList(
        transaction['entries'],
        'resource-unit entries',
      );
      final indices = <int>{};
      for (final value in entries) {
        final entry = requireObject(value, 'resource-unit entry');
        final index = requireNonNegativeValue(entry['index']);
        if (!indices.add(index)) {
          throw const FormatException('Duplicate resource-unit entry index.');
        }
        final entryLocation = requireAbsolutePath(
          requireString(entry, 'location'),
        );
        final entryRoot = requireAbsolutePath(
          requireString(entry, 'nativeRoot'),
        );
        if (!io.fs.path.isWithin(entryRoot, entryLocation)) {
          throw const FormatException(
            'Resource-unit entry escapes its native root.',
          );
        }
        artifactKindFromWire(requireString(entry, 'artifactKind'));
        ArtifactBaseline.fromJson(entry['newBaseline']);
        final expectedStage = stagePath(
          entryRoot,
          expectedId,
          '$index-${io.fs.path.basename(entryLocation)}',
        );
        if (!io.fs.path.equals(
          requireAbsolutePath(requireString(entry, 'stagedPath')),
          expectedStage,
        )) {
          throw const FormatException(
            'Resource-unit staging evidence is unsafe.',
          );
        }
      }
      final published = <int>{};
      for (final value in requireList(
        transaction['publishedIndices'],
        'published indices',
      )) {
        final index = requireNonNegativeValue(value);
        if (!indices.contains(index) || !published.add(index)) {
          throw const FormatException('Invalid published resource-unit index.');
        }
      }
    } else {
      if (transaction['oldRecord'] == null ||
          transaction['newRecord'] == null) {
        throw const FormatException(
          'Canonical transition records are missing.',
        );
      }
      final changes = canonicalJournalChanges(transaction);
      final promptChanges = <CanonicalJournalChange>[];
      for (final change in changes) {
        if (change.kind == ArtifactKind.promptTemplate) {
          promptChanges.add(change);
        }
        if (!io.fs.path.isWithin(change.nativeRoot, change.location)) {
          throw const FormatException(
            'Canonical change escapes its native root.',
          );
        }
        final expected = change.withTransaction(expectedId);
        if (change.stagedPath != expected.stagedPath ||
            change.quarantinePath != expected.quarantinePath) {
          throw const FormatException('Canonical storage evidence is unsafe.');
        }
      }
      final old = InstallationRecord.fromJson(transaction['oldRecord']);
      final desired = InstallationRecord.fromJson(transaction['newRecord']);
      final expectedRemovals =
          operation == 'canonical-replace' && desired.derivedPrompts.isEmpty
          ? canonicalPromptRemovals(old)
          : const <CanonicalJournalChange>[];
      if (jsonEncode([for (final change in promptChanges) change.toJson()]) !=
          jsonEncode([
            for (final change in expectedRemovals)
              change.withTransaction(expectedId).toJson(),
          ])) {
        throw const FormatException(
          'Canonical derived Prompt removals do not match the recorded baselines.',
        );
      }
      for (final action in requireStringList(transaction['completedActions'])) {
        final match = RegExp(r'^(\d+)-(remove|publish)$').firstMatch(action);
        if (match == null ||
            int.parse(match.group(1)!) < 0 ||
            int.parse(match.group(1)!) >= changes.length) {
          throw const FormatException('Invalid completed canonical action.');
        }
      }
    }
    return transaction;
  }

  /// Decodes the resource-unit `entries` of one journal into an index-keyed
  /// map. Pure journal interpretation shared by validation and execution.
  Map<int, TransactionDocument> resourceUnitEntries(
    TransactionDocument transaction,
  ) => <int, TransactionDocument>{
    for (final value in requireList(
      transaction['entries'],
      'resource-unit entries',
    ))
      requireNonNegativeValue(
        requireObject(value, 'resource-unit entry')['index'],
      ): requireObject(
        value,
        'resource-unit entry',
      ),
  };

  /// Decodes the schema-version-2 canonical `changes` of one journal.
  List<CanonicalJournalChange> canonicalJournalChanges(
    TransactionDocument transaction,
  ) => [
    for (final value in requireList(
      transaction['changes'],
      'canonical changes',
    ))
      CanonicalJournalChange.fromJson(value),
  ];

  /// Decodes one nonnegative integer array.
  List<int> nonNegativeIntList(Object? value) => [
    for (final item in requireList(value, 'integer list'))
      requireNonNegativeValue(item),
  ];

  /// Decodes the `oldRecords`/`newRecords` journal key [key] into
  /// installation records. Pure journal parsing shared with the completion
  /// coordinator's record reconciliation machinery.
  List<InstallationRecord> coordinatedRecords(
    TransactionDocument transaction,
    String key,
  ) => [
    for (final value in requireList(transaction[key], key))
      InstallationRecord.fromJson(value),
  ];

  /// Derives the expected prompt-removal changes of one installation record.
  ///
  /// The derivation is journal-owned so active journal construction and
  /// schema validation cannot diverge; the authority checks that gate the
  /// removal itself remain engine-side.
  List<CanonicalJournalChange> canonicalPromptRemovals(
    InstallationRecord record,
  ) => [
    for (final prompt in record.derivedPrompts)
      CanonicalJournalChange(
        location: prompt.path,
        nativeRoot: io.fs.path.dirname(prompt.path),
        kind: ArtifactKind.promptTemplate,
        removeOld: true,
        publishNew: false,
        oldBaseline: prompt.baseline,
      ),
  ];

  /// The deterministic staging path of one journaled artifact.
  String stagePath(String nativeRoot, String transactionId, String? name) =>
      io.fs.path.join(
        io.fs.path.dirname(nativeRoot),
        '.agent-resource',
        'staging',
        transactionId,
        name,
      );

  /// The deterministic quarantine path of one storage entry name.
  ///
  /// Most artifacts use [quarantinePath], whose entry name is the artifact
  /// basename; rollback-only synthetic entries use this primitive directly so
  /// the quarantine layout still has one owner.
  String quarantineEntryPath(
    String nativeRoot,
    String transactionId,
    String entryName,
  ) => io.fs.path.join(
    io.fs.path.dirname(nativeRoot),
    '.agent-resource',
    'quarantine',
    transactionId,
    entryName,
  );

  /// The deterministic quarantine path of one journaled artifact.
  String quarantinePath(
    String nativeRoot,
    String transactionId,
    String location,
  ) => quarantineEntryPath(
    nativeRoot,
    transactionId,
    io.fs.path.basename(location),
  );
}

String _resourceLabel(ArtifactKind kind) =>
    kind == ArtifactKind.agentFile ? 'agent' : 'skill';
