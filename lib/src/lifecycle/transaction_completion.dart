import 'dart:convert';
import 'dart:io';

import 'package:mamba/mamba.dart';
import 'package:logsmith/logsmith.dart';

import '../diagnostics/app_diagnostics.dart';
import 'backup_store.dart';
import 'ledger_store.dart';
import 'lifecycle_models.dart';
import 'lifecycle_validation.dart';
import 'management_documents.dart';
import 'transaction_journal.dart';

/// One derived Prompt entry recorded in a schema-version-1 transaction.
typedef TransactionPromptEvidence = ({
  String path,
  ArtifactBaseline baseline,
  String? quarantinePath,
  String? stagedPath,
  bool wasPresent,
});

/// The engine-specific artifact interpretation needed by transaction
/// completion.
///
/// The completion coordinator owns journal-document advancement and the
/// transaction state machine. This hook boundary keeps artifact baseline
/// interpretation, canonical authority policy, and private staging preparation
/// in the lifecycle engine where they belong.
abstract interface class TransactionCompletionEngine {
  /// Prepares the private staging authority below [nativeRoot].
  void prepareStaging(String nativeRoot);

  /// Verifies that [path] exactly matches [expected] for [kind].
  void verifyBaseline(
    String path,
    ArtifactBaseline expected,
    ArtifactKind kind,
  );

  /// Refuses when [path] exists.
  void requireAbsent(String path);

  /// Verifies the live filesystem state represented by [record].
  void verifyCoordinatedRecordState(InstallationRecord record);

  /// Verifies that all canonical Prompt removals have been applied.
  void requireCanonicalPromptRemovalsApplied(
    List<CanonicalJournalChange> changes, {
    bool cleanupPending = false,
  });

  /// Applies one canonical filesystem action and records its progress.
  ///
  /// Progress is engine action evidence, but implementations must write it
  /// through the transaction journal rather than reconstructing journal
  /// layout or merge mechanics themselves.
  void applyCanonicalChange(
    CanonicalJournalChange change,
    List<String> completed,
    String transactionPath,
    int index,
  );
}

/// Coordinates completion of journaled lifecycle transactions.
///
/// This module owns the document-driven completion state machines and the
/// coordinated record reconciliation rules. It is deliberately above the
/// journal, ledger, and backup stores but below the lifecycle engine: durable
/// document mechanics come from the stores, while artifact interpretation and
/// authority-specific verification are injected through
/// [TransactionCompletionEngine].
final class TransactionCompletion {
  TransactionCompletion({
    required this.io,
    required this.journal,
    required this.ledger,
    required this.backups,
    required this.engine,
    AppDiagnostics? log,
  }) : log = log ?? AppDiagnostics.sharedSilent;

  /// The filesystem seam shared with the stores and engine.
  final LifecycleIO io;

  /// The transaction-journal persistence and validation store.
  final TransactionJournal journal;

  /// The installation-record ledger store.
  final LedgerStore ledger;

  /// The backup persistence store.
  final BackupStore backups;

  /// Engine-specific artifact and authority interpretation.
  final TransactionCompletionEngine engine;

  /// The opt-in diagnostic side channel. It is silent by default.
  final AppDiagnostics log;

  void _started(TransactionDocument transaction, String operation) {
    final id = transaction['transactionId'];
    log.trace(
      'lifecycle transaction completion started',
      attrs: <String, Object?>{
        'event': 'lifecycle.transaction.completion_started',
        if (id is String) 'transaction_id': id,
        'operation': operation,
      },
    );
  }

  void _completed(TransactionDocument transaction, String operation) {
    final id = transaction['transactionId'];
    log.trace(
      'lifecycle transaction completed',
      attrs: <String, Object?>{
        'event': 'lifecycle.transaction.completed',
        if (id is String) 'transaction_id': id,
        'operation': operation,
      },
    );
  }

  /// Completes one schema-version-1 transaction document.
  String complete(String state, TransactionDocument transaction) {
    _started(transaction, transaction['operation'] as String? ?? 'unknown');
    if (transaction['operation'] != 'cleanup') {
      engine.prepareStaging(transaction['nativeRoot']! as String);
    }
    final transactionId = transaction['transactionId']! as String;
    final phase = transaction['phase']! as String;
    final operation = transaction['operation']! as String;
    final kind = artifactKindFromWire(transaction['artifactKind']! as String);
    final location = transaction['location']! as String;
    final oldValue = transaction['oldRecord'];
    final old = oldValue == null ? null : InstallationRecord.fromJson(oldValue);
    final quarantine = transaction['quarantinePath'] as String?;
    final recordCommitted =
        phase == 'committedCleanupPending' || phase == 'cleanupVerified';

    void requireQuarantine(
      ArtifactBaseline baseline,
      ArtifactKind evidenceKind,
    ) {
      if (quarantine == null ||
          io.type(quarantine, followLinks: false) ==
              FileSystemEntityType.notFound) {
        throw MambaException(
          'Required pre-commit quarantine is missing or ambiguous.',
          exitCode: 6,
        );
      }
      engine.verifyBaseline(quarantine, baseline, evidenceKind);
    }

    void verifyRecord(InstallationRecord expected) {
      final actual = ledger.find(
        state,
        installationId: expected.installationId,
      );
      if (actual == null ||
          jsonEncode(actual.toJson()) != jsonEncode(expected.toJson())) {
        throw MambaException(
          'The committed installation record does not match transaction evidence.',
          exitCode: 6,
        );
      }
    }

    BackupRecord? cleanupBackup;
    if (operation == 'cleanup') {
      cleanupBackup = backups.backupById(
        state,
        transaction['backupId']! as String,
        kind,
      );
    }

    // Pre-commit physical evidence is validated before any management write.
    if (phase == 'quarantined' && operation == 'remove') {
      if (old == null) {
        throw const FormatException('Missing original record.');
      }
      engine.requireAbsent(location);
      requireQuarantine(old.baseline, old.kind);
      for (final prompt in transactionPrompts(transaction)) {
        final promptQuarantine = prompt.quarantinePath;
        if (promptQuarantine == null ||
            io.type(promptQuarantine, followLinks: false) ==
                FileSystemEntityType.notFound) {
          throw MambaException(
            'Required pre-commit prompt quarantine is missing or ambiguous.',
            exitCode: 6,
          );
        }
        engine.verifyBaseline(
          promptQuarantine,
          prompt.baseline,
          ArtifactKind.promptTemplate,
        );
        engine.requireAbsent(prompt.path);
      }
    } else if (phase == 'quarantined' && operation == 'cleanup') {
      requireQuarantine(cleanupBackup!.baseline, cleanupBackup.kind);
      engine.requireAbsent(cleanupBackup.artifactPath);
    }

    if (phase == 'prepared' && operation == 'adopt') {
      verifyRecord(InstallationRecord.fromJson(transaction['newRecord']));
    } else if (phase == 'published' ||
        (phase == 'prepared' && operation == 'install') ||
        (phase == 'absentVerified' && operation == 'restore') ||
        (recordCommitted &&
            (operation == 'replace' || operation == 'restore'))) {
      final baseline = ArtifactBaseline.fromJson(transaction['newBaseline']);
      if (phase == 'absentVerified' &&
          io.type(location, followLinks: false) ==
              FileSystemEntityType.notFound) {
        final staged = transaction['stagedPath']! as String;
        engine.verifyBaseline(staged, baseline, kind);
        io.createDirectory(io.fs.path.dirname(location));
        io.rename(staged, location);
      }
      engine.verifyBaseline(location, baseline, kind);
      if (operation == 'restore') {
        for (final prompt in transactionPrompts(transaction)) {
          if (io.type(prompt.path, followLinks: false) !=
              FileSystemEntityType.notFound) {
            engine.verifyBaseline(
              prompt.path,
              prompt.baseline,
              ArtifactKind.promptTemplate,
            );
            continue;
          }
          if (prompt.wasPresent) {
            throw MambaException(
              'A pre-existing derived Prompt disappeared during restore: '
              '${prompt.path}',
              exitCode: 6,
            );
          }
          final staged = prompt.stagedPath;
          if (staged == null ||
              io.type(staged, followLinks: false) ==
                  FileSystemEntityType.notFound) {
            throw MambaException(
              'Staged derived Prompt is missing for restore: ${prompt.path}',
              exitCode: 6,
            );
          }
          engine.verifyBaseline(
            staged,
            prompt.baseline,
            ArtifactKind.promptTemplate,
          );
          io.createDirectory(io.fs.path.dirname(prompt.path));
          io.rename(staged, prompt.path);
        }
      }
      final expected = operation == 'install'
          ? InstallationRecord.fromJson(transaction['newRecord'])
          : old!.copyWith(
              baseline: baseline,
              lifecycle: 'live',
              backupIds: <String>{
                ...old.backupIds,
                if (transaction['backupId'] is String && operation == 'replace')
                  transaction['backupId']! as String,
                if (transaction['outgoingBackupId'] is String)
                  transaction['outgoingBackupId']! as String,
              }.toList(),
            );
      if (recordCommitted) {
        verifyRecord(expected);
      } else {
        ledger.commit(state, [expected]);
      }
    } else if (operation == 'remove' &&
        (phase == 'quarantined' || recordCommitted)) {
      if (old == null) {
        throw const FormatException('Missing original record.');
      }
      engine.requireAbsent(location);
      final expected = old.copyWith(
        lifecycle: 'removed',
        backupIds: <String>{
          ...old.backupIds,
          transaction['backupId']! as String,
        }.toList(),
      );
      if (recordCommitted) {
        verifyRecord(expected);
      } else {
        ledger.commit(state, [expected]);
      }
      for (final prompt in transactionPrompts(transaction)) {
        final promptQuarantine = prompt.quarantinePath;
        if (promptQuarantine != null &&
            io.type(promptQuarantine, followLinks: false) !=
                FileSystemEntityType.notFound) {
          engine.verifyBaseline(
            promptQuarantine,
            prompt.baseline,
            ArtifactKind.promptTemplate,
          );
          io.delete(promptQuarantine);
        } else if (io.type(prompt.path, followLinks: false) !=
            FileSystemEntityType.notFound) {
          engine.verifyBaseline(
            prompt.path,
            prompt.baseline,
            ArtifactKind.promptTemplate,
          );
          io.delete(prompt.path);
        }
      }
    } else if (operation == 'cleanup' &&
        (phase == 'quarantined' || recordCommitted)) {
      final backup = cleanupBackup!;
      final record = ledger
          .read(state)
          .firstWhere(
            (record) => record.installationId == backup.installationId,
          );
      if (recordCommitted) {
        if (backup.retention != 'cleaned' ||
            record.backupIds.contains(backup.backupId)) {
          throw MambaException(
            'Cleanup metadata is not in its committed state.',
            exitCode: 6,
          );
        }
      } else {
        backups.writeBackup(backup.copyWith(retention: 'cleaned'));
        ledger.commit(state, [
          record.copyWith(
            backupIds: record.backupIds
                .where((id) => id != backup.backupId)
                .toList(),
          ),
        ]);
      }
    } else if (!recordCommitted) {
      throw MambaException(
        'No interrupted publication or record transition is provable from $phase.',
        exitCode: 6,
      );
    }

    if (quarantine != null &&
        io.type(quarantine, followLinks: false) !=
            FileSystemEntityType.notFound) {
      if (old != null) {
        engine.verifyBaseline(quarantine, old.baseline, old.kind);
      } else if (cleanupBackup != null) {
        engine.verifyBaseline(
          quarantine,
          cleanupBackup.baseline,
          cleanupBackup.kind,
        );
      }
      io.delete(quarantine);
    } else if (operation != 'install' &&
        operation != 'adopt' &&
        !(operation == 'restore' && old?.lifecycle == 'removed') &&
        phase != 'cleanupVerified') {
      throw MambaException(
        'Required quarantine is missing before cleanup verification.',
        exitCode: 6,
      );
    }
    journal.advanceDocument(state, transactionId, 'committed');
    _completed(transaction, operation);
    return 'committed';
  }

  /// Completes one schema-version-2 resource-unit transaction document.
  String completeResourceUnit(String state, TransactionDocument transaction) {
    _started(transaction, 'resource_unit');
    final id = transaction['transactionId']! as String;
    final entries = journal.resourceUnitEntries(transaction);
    final published = journal.nonNegativeIntList(
      transaction['publishedIndices'],
    );
    for (final index in entries.keys) {
      final entry = entries[index]!;
      final location = entry['location']! as String;
      final baseline = ArtifactBaseline.fromJson(entry['newBaseline']);
      final kind = artifactKindFromWire(entry['artifactKind']! as String);
      if (!published.contains(index)) {
        final staged = entry['stagedPath']! as String;
        engine.verifyBaseline(staged, baseline, kind);
        engine.requireAbsent(location);
        io.createDirectory(io.fs.path.dirname(location));
        engine.requireAbsent(location);
        io.rename(staged, location);
        published.add(index);
        journal.updateDocumentById(state, id, <String, Object?>{
          'publishedIndices': published,
          'phase': 'published',
        });
      }
      engine.verifyBaseline(location, baseline, kind);
    }
    final newRecords = journal.coordinatedRecords(transaction, 'newRecords');
    for (final record in newRecords) {
      engine.verifyCoordinatedRecordState(record);
    }
    commitCoordinatedRecords(state, transaction, newRecords);
    journal.updateDocumentById(state, id, <String, Object?>{
      'phase': 'committedCleanupPending',
    });
    for (final entry in entries.values) {
      final staged = entry['stagedPath']! as String;
      if (io.type(staged, followLinks: false) !=
          FileSystemEntityType.notFound) {
        engine.verifyBaseline(
          staged,
          ArtifactBaseline.fromJson(entry['newBaseline']),
          artifactKindFromWire(entry['artifactKind']! as String),
        );
        io.delete(staged);
      }
    }
    final stagingRoots = <String>{
      for (final entry in entries.values)
        io.fs.path.dirname(entry['stagedPath']! as String),
    };
    for (final root in stagingRoots) {
      if (io.type(root, followLinks: false) != FileSystemEntityType.notFound) {
        if (io.list(root).isNotEmpty) {
          throw MambaException(
            'Committed staging cleanup has unexpected remaining evidence: $root',
            exitCode: 6,
          );
        }
        io.delete(root);
      }
    }
    journal.advanceDocument(state, id, 'committed');
    _completed(transaction, 'resource_unit');
    return 'committed';
  }

  /// Completes one schema-version-2 canonical transaction document.
  String completeCanonical(String state, TransactionDocument transaction) {
    _started(transaction, 'canonical');
    final id = transaction['transactionId']! as String;
    final transactionPath = journal.transactionPath(state, id);
    final changes = journal.canonicalJournalChanges(transaction);
    final completed = requireStringList(transaction['completedActions']);
    final desired = InstallationRecord.fromJson(transaction['newRecord']);
    final cleanupPending = transaction['phase'] == 'committedCleanupPending';
    if (cleanupPending &&
        !coordinatedRecordsMatch(state, const [], [desired], committed: true)) {
      throw MambaException(
        'The canonical ledger changed before cleanup recovery.',
        exitCode: 6,
      );
    }
    for (var index = 0; index < changes.length; index++) {
      engine.applyCanonicalChange(
        changes[index],
        completed,
        transactionPath,
        index,
      );
    }
    engine.verifyCoordinatedRecordState(desired);
    engine.requireCanonicalPromptRemovalsApplied(
      changes,
      cleanupPending: cleanupPending,
    );
    commitCoordinatedRecords(state, transaction, [desired]);
    journal.updateDocumentById(state, id, <String, Object?>{
      'phase': 'committedCleanupPending',
    });
    for (final change in changes.where((change) => change.removeOld)) {
      final quarantine = change.quarantinePath!;
      if (cleanupPending &&
          io.type(quarantine, followLinks: false) ==
              FileSystemEntityType.notFound) {
        continue;
      }
      engine.verifyBaseline(quarantine, change.oldBaseline!, change.kind);
      io.delete(quarantine);
    }
    journal.advanceDocument(state, id, 'committed');
    _completed(transaction, 'canonical');
    return 'committed';
  }

  /// Restores the coordinated pre-transaction ledger rows.
  ///
  /// The rollback writes the exact ledger document shape it wrote before the
  /// store split: unknown top-level keys are not preserved here. Row selection,
  /// ordering, and evidence-change refusal are transaction-document mechanics;
  /// the bytes are then persisted by the ledger store.
  void restoreCoordinatedRecords(
    String state,
    TransactionDocument transaction,
  ) {
    final oldRecords = journal.coordinatedRecords(transaction, 'oldRecords');
    final newRecords = journal.coordinatedRecords(transaction, 'newRecords');
    final current = ledger.read(state);
    final expected = <String, List<InstallationRecord>>{};
    for (final record in [...oldRecords, ...newRecords]) {
      expected.putIfAbsent(record.installationId, () => []).add(record);
    }
    for (final record in current) {
      final alternatives = expected[record.installationId];
      if (alternatives != null &&
          alternatives.every(
            (candidate) =>
                jsonEncode(candidate.toJson()) != jsonEncode(record.toJson()),
          )) {
        throw MambaException(
          'Management evidence changed after the coordinated transaction.',
          exitCode: 6,
        );
      }
    }
    final ids = expected.keys.toSet();
    final restored =
        [
          for (final record in current)
            if (!ids.contains(record.installationId)) record,
          ...oldRecords,
        ]..sort(
          (left, right) => left.installationId.compareTo(right.installationId),
        );
    ledger.writeAll(state, restored, preserveUnknownKeys: false);
  }

  /// Commits [desired] coordinated ledger rows after proving the current
  /// rows still match either the old or desired transaction evidence.
  void commitCoordinatedRecords(
    String state,
    TransactionDocument transaction,
    List<InstallationRecord> desired,
  ) {
    final oldRecords = transaction['oldRecords'] != null
        ? journal.coordinatedRecords(transaction, 'oldRecords')
        : [InstallationRecord.fromJson(transaction['oldRecord'])];
    final current = ledger.read(state);
    for (final id in <String>{
      for (final record in [...oldRecords, ...desired]) record.installationId,
    }) {
      final actual = current.where((record) => record.installationId == id);
      if (actual.isEmpty) continue;
      final expected = [
        for (final record in [...oldRecords, ...desired])
          if (record.installationId == id) record,
      ];
      if (expected.every(
        (record) =>
            jsonEncode(record.toJson()) != jsonEncode(actual.single.toJson()),
      )) {
        throw MambaException(
          'Management evidence changed before coordinated recovery.',
          exitCode: 6,
        );
      }
    }
    ledger.commit(state, desired);
  }

  /// Reports whether the ledger is exactly in the pre- or post-commit state
  /// represented by [oldRecords] and [newRecords].
  bool coordinatedRecordsMatch(
    String state,
    List<InstallationRecord> oldRecords,
    List<InstallationRecord> newRecords, {
    required bool committed,
  }) {
    final ids = <String>{
      for (final record in [...oldRecords, ...newRecords])
        record.installationId,
    };
    for (final id in ids) {
      final actual = ledger.find(state, installationId: id);
      if (committed) {
        final expected = newRecords.where(
          (record) => record.installationId == id,
        );
        if (expected.length != 1 ||
            actual == null ||
            jsonEncode(actual.toJson()) !=
                jsonEncode(expected.single.toJson())) {
          return false;
        }
      } else {
        final expected = oldRecords.where(
          (record) => record.installationId == id,
        );
        if (expected.isEmpty) {
          if (actual != null) return false;
        } else if (actual == null ||
            jsonEncode(actual.toJson()) !=
                jsonEncode(expected.single.toJson())) {
          return false;
        }
      }
    }
    return true;
  }

  /// Decodes the derived Prompt evidence of one schema-version-1 transaction.
  List<TransactionPromptEvidence> transactionPrompts(
    TransactionDocument transaction,
  ) {
    final entries = transaction['derivedPrompts'];
    if (entries is! List) return const [];
    return [
      for (final value in entries)
        if (value is Map)
          (
            path: value['path']! as String,
            baseline: ArtifactBaseline.fromJson(value['baseline']),
            quarantinePath: value['quarantinePath'] as String?,
            stagedPath: value['stagedPath'] as String?,
            wasPresent: value['wasPresent'] == true,
          ),
    ];
  }
}
