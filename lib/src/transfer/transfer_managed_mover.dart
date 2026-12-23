import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../installation/installation_route.dart';
import '../lifecycle/ledger_store.dart';
import '../services/lifecycle_state_service.dart';
import '../shared/native_links.dart';
import 'transfer_file_mutation.dart';

/// The computed target identity of one whole-installation transfer.
final class ManagedTransferSpec {
  const ManagedTransferSpec({
    required this.sourceRecord,
    required this.kindLabel,
    required this.targetScope,
    required this.targetLocation,
    required this.targetNativeRoot,
    required this.targetNativeDestination,
    required this.targetNativeForm,
    required this.targetNativeProfile,
    required this.targetValidatedProfiles,
    required this.targetKnownConsumers,
    required this.sourceStateRoot,
    required this.targetStateRoot,
    this.exposureRoot,
    this.derivedHarness,
    this.derivedRoot,
  });

  final InstallationRecord sourceRecord;
  final String kindLabel;
  final LifecycleScope targetScope;
  final String targetLocation;
  final String targetNativeRoot;
  final String targetNativeDestination;
  final String targetNativeForm;
  final String? targetNativeProfile;
  final List<String> targetValidatedProfiles;
  final List<String> targetKnownConsumers;
  final String sourceStateRoot;
  final String targetStateRoot;
  final String? Function(String harness)? exposureRoot;
  final String? Function(String path)? derivedHarness;
  final String? Function(String harness)? derivedRoot;
}

/// Moves a managed installation as one whole lifecycle unit.
///
/// The whole record moves: content, baseline, exposures, derived prompts,
/// retained backups, origin, route, and ledger membership. A failure restores
/// the reviewed state when every published change still matches its evidence.
final class TransferManagedInstallationMover {
  TransferManagedInstallationMover({
    required this.state,
    this.fs = const local.LocalFileSystem(),
  }) : ledger = LedgerStore(state.io);

  final LifecycleStateService state;
  final fslib.FileSystem fs;
  final LedgerStore ledger;

  /// Read-only preflight for one whole-installation transfer.
  void validate(ManagedTransferSpec spec) {
    final source = spec.sourceRecord;
    if (source.lifecycle != 'live') {
      throw MambaException(
        'The selected managed installation is not live.',
        exitCode: 4,
      );
    }
    if (state.verify(source) != ModificationStatus.unchanged) {
      throw MambaException(
        'The managed installation baseline is not unchanged; ownership is '
        'unverified and transfer refuses.',
        exitCode: 4,
      );
    }
    if (fs.typeSync(spec.targetLocation, followLinks: false) !=
        fslib.FileSystemEntityType.notFound) {
      throw MambaException(
        'The destination already exists: ${spec.targetLocation}',
        exitCode: 4,
      );
    }
    final targetRecords = _readLedger(spec.targetStateRoot);
    if (targetRecords.any(
      (record) =>
          record.lifecycle == 'live' &&
          (fs.path.equals(record.location, spec.targetLocation) ||
              record.installationId == source.installationId),
    )) {
      throw MambaException(
        'The destination is already managed or its identity is in use.',
        exitCode: 4,
      );
    }
    for (final exposure in source.exposures) {
      final root = spec.exposureRoot?.call(exposure.target);
      if (root == null) {
        throw MambaException(
          'The target scope has no ${exposure.target} exposure root.',
          exitCode: 4,
        );
      }
      final newPath = fs.path.join(root, source.name);
      if (fs.path.equals(newPath, exposure.path)) continue;
      if (!state.verifyExposure(exposure)) {
        throw MambaException(
          'A recorded exposure changed; ownership is unverified: '
          '${exposure.path}',
          exitCode: 4,
        );
      }
      if (fs.typeSync(newPath, followLinks: false) !=
          fslib.FileSystemEntityType.notFound) {
        throw MambaException(
          'The destination exposure already exists: $newPath',
          exitCode: 4,
        );
      }
    }
    for (final prompt in source.derivedPrompts) {
      final harness = spec.derivedHarness?.call(prompt.path);
      final root = harness == null ? null : spec.derivedRoot?.call(harness);
      if (harness == null || root == null) {
        throw MambaException(
          'A derived Prompt target has no resolvable destination: '
          '${prompt.path}',
          exitCode: 4,
        );
      }
      final newPath = fs.path.join(root, fs.path.basename(prompt.path));
      if (fs.path.equals(newPath, prompt.path)) continue;
      if (fs.typeSync(newPath, followLinks: false) !=
          fslib.FileSystemEntityType.notFound) {
        throw MambaException(
          'The destination derived Prompt already exists: $newPath',
          exitCode: 4,
        );
      }
    }
  }

  TransferEvidenceRecord move(
    ManagedTransferSpec spec, {
    required TransferEvidenceStore evidence,
    required String planId,
  }) {
    validate(spec);
    final source = spec.sourceRecord;
    if (source.lifecycle != 'live') {
      throw MambaException(
        'The selected managed installation is not live.',
        exitCode: 4,
      );
    }
    if (state.verify(source) != ModificationStatus.unchanged) {
      throw MambaException(
        'The managed installation baseline is not unchanged; ownership is '
        'unverified and transfer refuses.',
        exitCode: 4,
      );
    }
    if (fs.typeSync(spec.targetLocation, followLinks: false) !=
        fslib.FileSystemEntityType.notFound) {
      throw MambaException(
        'The destination already exists: ${spec.targetLocation}',
        exitCode: 4,
      );
    }
    final targetRecordsBefore = _readLedger(spec.targetStateRoot);
    if (targetRecordsBefore.any(
      (record) =>
          record.lifecycle == 'live' &&
          (fs.path.equals(record.location, spec.targetLocation) ||
              record.installationId == source.installationId),
    )) {
      throw MambaException(
        'The destination is already managed or its identity is in use.',
        exitCode: 4,
      );
    }
    if (!fs.path.equals(spec.sourceStateRoot, spec.targetStateRoot)) {
      final targetRecords = targetRecordsBefore;
      if (targetRecords.any(
        (record) =>
            record.lifecycle == 'live' &&
            record.installationId == source.installationId,
      )) {
        throw MambaException(
          'The target state already records this installation identity.',
          exitCode: 4,
        );
      }
    }

    final transactionId =
        'trx_${sha256.convert(utf8.encode('$planId:${DateTime.now().microsecondsSinceEpoch}')).toString().substring(0, 24)}';
    final createdAt = DateTime.now().toUtc().toIso8601String();
    final sameState = fs.path.equals(
      spec.sourceStateRoot,
      spec.targetStateRoot,
    );
    final sourceRecords = _readLedger(spec.sourceStateRoot);
    final sourceIndex = sourceRecords.indexWhere(
      (record) => record.installationId == source.installationId,
    );
    if (sourceIndex < 0) {
      throw MambaException(
        'The managed installation record is missing from its ledger.',
        exitCode: 4,
      );
    }
    final targetExposures = <ExposureRecord>[];
    final exposureMoves = <Map<String, Object?>>[];
    final derivedTargets = <DerivedPromptRecord>[];
    final derivedMoves = <Map<String, Object?>>[];
    final backupMoves = <Map<String, Object?>>[];
    final payload = <String, Object?>{
      'managed': true,
      'resourceKind': spec.kindLabel,
      'sameState': sameState,
      'sourceStateRoot': spec.sourceStateRoot,
      'targetStateRoot': spec.targetStateRoot,
      'sourceRecord': source.toJson(),
      'targetLocation': spec.targetLocation,
      'targetNativeRoot': spec.targetNativeRoot,
      'targetNativeDestination': spec.targetNativeDestination,
      'targetNativeForm': spec.targetNativeForm,
      'targetNativeProfile': spec.targetNativeProfile,
      'targetValidatedProfiles': spec.targetValidatedProfiles,
      'targetKnownConsumers': spec.targetKnownConsumers,
      'exposures': exposureMoves,
      'derived': derivedMoves,
      'backups': backupMoves,
    };
    var record = TransferEvidenceRecord(
      transactionId: transactionId,
      planId: planId,
      kind: 'managed',
      phase: 'prepared',
      createdAt: createdAt,
      payload: payload,
    );
    evidence.write(record);

    var copiedTarget = false;
    var ledgerChanged = false;
    var backupsChanged = false;
    final createdPaths = <String>[];
    final removedPaths = <String>[];
    try {
      // Copy the installation content to the reviewed target.
      fs
          .directory(fs.path.dirname(spec.targetLocation))
          .createSync(recursive: true);
      _copyEntity(source.location, spec.targetLocation);
      copiedTarget = true;
      createdPaths.add(spec.targetLocation);
      final targetBaseline = state.baselineFor(
        spec.targetLocation,
        source.kind,
      );
      final targetRecord = InstallationRecord(
        installationId: source.installationId,
        kind: source.kind,
        scope: spec.targetScope,
        nativeDestination: spec.targetNativeDestination,
        nativeForm: spec.targetNativeForm,
        location: spec.targetLocation,
        nativeRoot: spec.targetNativeRoot,
        name: source.name,
        nativeProfile: spec.targetNativeProfile,
        validatedProfiles: spec.targetValidatedProfiles,
        knownConsumers: spec.targetKnownConsumers,
        baseline: targetBaseline,
        lifecycle: 'live',
        origin: source.origin,
        backupIds: source.backupIds,
        transactionId: null,
        exposures: const <ExposureRecord>[],
        derivedPrompts: const <DerivedPromptRecord>[],
        installationRoute: source.installationRoute == null
            ? null
            : InstallationRoute(
                source: source.installationRoute!.source,
                sourceKind: source.installationRoute!.sourceKind,
                sourceRelativePath:
                    source.installationRoute!.sourceRelativePath,
                entryId: source.installationRoute!.entryId,
                packKey: source.installationRoute!.packKey,
                scope: spec.targetScope,
                targets: source.installationRoute!.targets,
                method: source.installationRoute!.method,
                derivedArtifacts: source.installationRoute!.derivedArtifacts,
                promptTargets: source.installationRoute!.promptTargets,
              ),
      );

      // Exposures: recreate each at the target scope root and verify.
      for (final exposure in source.exposures) {
        final root = spec.exposureRoot?.call(exposure.target);
        if (root == null) {
          throw MambaException(
            'The target scope has no ${exposure.target} exposure root.',
            exitCode: 4,
          );
        }
        final newPath = fs.path.join(root, source.name);
        if (fs.path.equals(newPath, exposure.path)) {
          targetExposures.add(exposure);
          exposureMoves.add(<String, Object?>{
            'old': exposure.path,
            'new': newPath,
            'target': exposure.target,
            'unchanged': true,
          });
          continue;
        }
        if (!state.verifyExposure(exposure)) {
          throw MambaException(
            'A recorded exposure changed; ownership is unverified: '
            '${exposure.path}',
            exitCode: 4,
          );
        }
        if (fs.typeSync(newPath, followLinks: false) !=
            fslib.FileSystemEntityType.notFound) {
          throw MambaException(
            'The destination exposure already exists: $newPath',
            exitCode: 4,
          );
        }
        fs.directory(fs.path.dirname(newPath)).createSync(recursive: true);
        _createLink(newPath, spec.targetLocation);
        createdPaths.add(newPath);
        final newBaseline = state.baselineFor(newPath, ArtifactKind.skillLink);
        targetExposures.add(
          ExposureRecord(
            path: newPath,
            target: exposure.target,
            nativeKind: exposure.nativeKind,
            baseline: newBaseline,
          ),
        );
        exposureMoves.add(<String, Object?>{
          'old': exposure.path,
          'new': newPath,
          'target': exposure.target,
          'oldBaseline': exposure.baseline.toJson(),
          'newBaseline': newBaseline.toJson(),
          'unchanged': false,
        });
      }

      // Derived Prompts: move each with the installation.
      for (final prompt in source.derivedPrompts) {
        final harness = spec.derivedHarness?.call(prompt.path);
        final root = harness == null ? null : spec.derivedRoot?.call(harness);
        if (harness == null || root == null) {
          throw MambaException(
            'A derived Prompt target has no resolvable destination: '
            '${prompt.path}',
            exitCode: 4,
          );
        }
        final newPath = fs.path.join(root, fs.path.basename(prompt.path));
        if (fs.path.equals(newPath, prompt.path)) {
          derivedTargets.add(prompt);
          derivedMoves.add(<String, Object?>{
            'old': prompt.path,
            'new': newPath,
            'unchanged': true,
          });
          continue;
        }
        if (fs.typeSync(newPath, followLinks: false) !=
            fslib.FileSystemEntityType.notFound) {
          throw MambaException(
            'The destination derived Prompt already exists: $newPath',
            exitCode: 4,
          );
        }
        fs.directory(fs.path.dirname(newPath)).createSync(recursive: true);
        fs.file(prompt.path).copySync(newPath);
        createdPaths.add(newPath);
        final newBaseline = state.baselineFor(
          newPath,
          ArtifactKind.promptTemplate,
        );
        derivedTargets.add(
          DerivedPromptRecord(path: newPath, baseline: newBaseline),
        );
        derivedMoves.add(<String, Object?>{
          'old': prompt.path,
          'new': newPath,
          'oldBaseline': prompt.baseline.toJson(),
          'newBaseline': newBaseline.toJson(),
          'unchanged': false,
        });
      }

      final finalTargetRecord = InstallationRecord(
        installationId: targetRecord.installationId,
        kind: targetRecord.kind,
        scope: targetRecord.scope,
        nativeDestination: targetRecord.nativeDestination,
        nativeForm: targetRecord.nativeForm,
        location: targetRecord.location,
        nativeRoot: targetRecord.nativeRoot,
        name: targetRecord.name,
        nativeProfile: targetRecord.nativeProfile,
        validatedProfiles: targetRecord.validatedProfiles,
        knownConsumers: targetRecord.knownConsumers,
        baseline: targetRecord.baseline,
        lifecycle: targetRecord.lifecycle,
        origin: targetRecord.origin,
        backupIds: targetRecord.backupIds,
        transactionId: targetRecord.transactionId,
        exposures: targetExposures,
        derivedPrompts: derivedTargets,
        installationRoute: targetRecord.installationRoute,
      );
      payload['targetRecord'] = finalTargetRecord.toJson();

      // Retained backups move with the installation and are re-homed.
      _moveBackups(
        spec,
        finalTargetRecord,
        sameState: sameState,
        backupMoves: backupMoves,
      );
      backupsChanged = true;

      // Ledger transition: source retired, target live.
      if (sameState) {
        final updated = <InstallationRecord>[...sourceRecords];
        updated[sourceIndex] = finalTargetRecord;
        ledger.writeAll(
          spec.sourceStateRoot,
          updated,
          preserveUnknownKeys: true,
        );
      } else {
        final retiredSource = source.copyWith(
          lifecycle: 'removed',
          transactionId:
              'trx_${sha256.convert(utf8.encode(transactionId)).toString().substring(0, 32)}',
        );
        final updatedSource = <InstallationRecord>[...sourceRecords];
        updatedSource[sourceIndex] = retiredSource;
        ledger.writeAll(
          spec.sourceStateRoot,
          updatedSource,
          preserveUnknownKeys: true,
        );
        final updatedTarget = <InstallationRecord>[...targetRecordsBefore];
        updatedTarget.add(finalTargetRecord);
        ledger.writeAll(
          spec.targetStateRoot,
          updatedTarget,
          preserveUnknownKeys: true,
        );
      }
      ledgerChanged = true;

      // Retire the old exposures and derived prompts only after the new
      // copies and ledger are verified.
      for (final move in exposureMoves) {
        if (move['unchanged'] == true) continue;
        final oldPath = move['old']! as String;
        _deleteEntity(oldPath);
        removedPaths.add(oldPath);
      }
      for (final move in derivedMoves) {
        if (move['unchanged'] == true) continue;
        final oldPath = move['old']! as String;
        _deleteEntity(oldPath);
        removedPaths.add(oldPath);
      }
      _deleteEntity(source.location);

      record = TransferEvidenceRecord(
        transactionId: transactionId,
        planId: planId,
        kind: 'managed',
        phase: 'committed',
        createdAt: createdAt,
        payload: <String, Object?>{
          ...payload,
          'removedPaths': removedPaths,
          'createdPaths': createdPaths,
        },
      );
      evidence.write(record);
      return record;
    } on Exception catch (error) {
      try {
        _rollbackInProcess(
          spec,
          source: source,
          sourceRecords: sourceRecords,
          sourceIndex: sourceIndex,
          targetRecordsBefore: targetRecordsBefore,
          createdPaths: createdPaths,
          removedPaths: removedPaths,
          exposureMoves: exposureMoves,
          derivedMoves: derivedMoves,
          backupMoves: backupMoves,
          sameState: sameState,
          copiedTarget: copiedTarget,
          ledgerChanged: ledgerChanged,
          backupsChanged: backupsChanged,
        );
        evidence.write(
          TransferEvidenceRecord(
            transactionId: transactionId,
            planId: planId,
            kind: 'managed',
            phase: 'rolled-back',
            createdAt: createdAt,
            payload: payload,
            error: error.toString(),
          ),
        );
        throw MambaException(
          'The managed transfer failed and the reviewed state was restored; '
          'evidence was persisted ($transactionId): $error',
          exitCode: 5,
        );
      } on MambaException catch (rollbackError) {
        if (rollbackError.exitCode == 5) rethrow;
        evidence.write(
          TransferEvidenceRecord(
            transactionId: transactionId,
            planId: planId,
            kind: 'managed',
            phase: 'recovery-required',
            createdAt: createdAt,
            payload: payload,
            error: error.toString(),
          ),
        );
        throw MambaException(
          'The managed transfer failed and recovery is required; evidence '
          'was persisted ($transactionId): $error',
          exitCode: 6,
        );
      } on Exception {
        evidence.write(
          TransferEvidenceRecord(
            transactionId: transactionId,
            planId: planId,
            kind: 'managed',
            phase: 'recovery-required',
            createdAt: createdAt,
            payload: payload,
            error: error.toString(),
          ),
        );
        throw MambaException(
          'The managed transfer failed and recovery is required; evidence '
          'was persisted ($transactionId): $error',
          exitCode: 6,
        );
      }
    }
  }

  void _rollbackInProcess(
    ManagedTransferSpec spec, {
    required InstallationRecord source,
    required List<InstallationRecord> sourceRecords,
    required int sourceIndex,
    required List<InstallationRecord> targetRecordsBefore,
    required List<String> createdPaths,
    required List<String> removedPaths,
    required List<Map<String, Object?>> exposureMoves,
    required List<Map<String, Object?>> derivedMoves,
    required List<Map<String, Object?>> backupMoves,
    required bool sameState,
    required bool copiedTarget,
    required bool ledgerChanged,
    required bool backupsChanged,
  }) {
    if (copiedTarget) {
      // Restore any removed old exposures/derived from the target copies.
      for (final move in derivedMoves) {
        if (move['unchanged'] == true) continue;
        final oldPath = move['old']! as String;
        final newPath = move['new']! as String;
        if (fs.typeSync(oldPath) == fslib.FileSystemEntityType.notFound &&
            fs.typeSync(newPath) == fslib.FileSystemEntityType.file) {
          fs.directory(fs.path.dirname(oldPath)).createSync(recursive: true);
          fs.file(newPath).copySync(oldPath);
        }
      }
      for (final move in exposureMoves) {
        if (move['unchanged'] == true) continue;
        final oldPath = move['old']! as String;
        if (fs.typeSync(oldPath) == fslib.FileSystemEntityType.notFound) {
          fs.directory(fs.path.dirname(oldPath)).createSync(recursive: true);
          _createLink(oldPath, source.location);
        }
      }
      for (final path in createdPaths.reversed) {
        _deleteEntity(path);
      }
    }
    if (ledgerChanged) {
      if (sameState) {
        final updated = <InstallationRecord>[...sourceRecords];
        updated[sourceIndex] = source;
        ledger.writeAll(
          spec.sourceStateRoot,
          updated,
          preserveUnknownKeys: true,
        );
      } else {
        final updatedSource = <InstallationRecord>[...sourceRecords];
        updatedSource[sourceIndex] = source;
        ledger.writeAll(
          spec.sourceStateRoot,
          updatedSource,
          preserveUnknownKeys: true,
        );
        ledger.writeAll(
          spec.targetStateRoot,
          targetRecordsBefore,
          preserveUnknownKeys: true,
        );
      }
    }
    if (backupsChanged) {
      for (final move in backupMoves) {
        final oldDir = move['oldDir']! as String;
        final newDir = move['newDir']! as String;
        final original = move['originalBackup'];
        if (original is Map) {
          fs.directory(oldDir).createSync(recursive: true);
          fs
              .file(fs.path.join(oldDir, 'backup.json'))
              .writeAsStringSync(jsonEncode(original));
        }
        if (!fs.path.equals(oldDir, newDir)) {
          _deleteEntity(newDir);
        }
      }
    }
    if (copiedTarget &&
        fs.typeSync(source.location) == fslib.FileSystemEntityType.notFound) {
      // The source was retired; restore it from the target copy if still
      // present before target cleanup.
      final targetStill = createdPaths.contains(spec.targetLocation);
      if (!targetStill) {
        throw MambaException(
          'The managed source could not be restored.',
          exitCode: 6,
        );
      }
    }
  }

  /// Builds a fresh read-only rollback plan for managed evidence.
  Map<String, Object?> previewRollback(
    TransferEvidenceRecord record,
    TransferEvidenceStore evidence,
  ) {
    _validateManagedRollback(record);
    return <String, Object?>{
      'transactionId': record.transactionId,
      'kind': record.kind,
      'resourceKind': record.payload['resourceKind'],
      'action': 'rollback',
      'phase': record.phase,
      'apply': false,
      'sourceLocation': (record.payload['sourceRecord']! as Map)['location'],
      'targetLocation': record.payload['targetLocation'],
    };
  }

  /// Builds a fresh read-only completion plan for managed evidence.
  Map<String, Object?> previewComplete(
    TransferEvidenceRecord record,
    TransferEvidenceStore evidence,
  ) {
    _validateManagedComplete(record);
    return <String, Object?>{
      'transactionId': record.transactionId,
      'kind': record.kind,
      'resourceKind': record.payload['resourceKind'],
      'action': 'complete',
      'phase': record.phase,
      'apply': false,
      'targetLocation': record.payload['targetLocation'],
    };
  }

  /// Rolls back a managed whole-installation transfer after fresh checks.
  TransferEvidenceRecord rollbackEvidence(
    TransferEvidenceRecord record,
    TransferEvidenceStore evidence,
  ) {
    _validateManagedRollback(record);
    final payload = record.payload;
    final sourceRecord = InstallationRecord.fromJson(payload['sourceRecord']);
    final sourceStateRoot = payload['sourceStateRoot']! as String;
    final targetStateRoot = payload['targetStateRoot']! as String;
    final sameState = payload['sameState'] == true;
    final targetLocation = payload['targetLocation']! as String;
    final sourceLocation = sourceRecord.location;

    // Restore content and old exposures/derived copies before retiring the
    // target, so a failure cannot lose the installation.
    if (fs.path.equals(targetLocation, sourceLocation)) {
      // no-op
    } else {
      _deleteEntity(sourceLocation);
      _copyEntity(targetLocation, sourceLocation);
    }
    final exposures = payload['exposures'];
    if (exposures is List) {
      for (final raw in exposures) {
        if (raw is! Map) continue;
        final move = Map<String, Object?>.from(raw);
        if (move['unchanged'] == true) continue;
        final oldPath = move['old']! as String;
        final newPath = move['new']! as String;
        _deleteEntity(newPath);
        if (fs.typeSync(oldPath, followLinks: false) ==
            fslib.FileSystemEntityType.notFound) {
          fs.directory(fs.path.dirname(oldPath)).createSync(recursive: true);
          _createLink(oldPath, sourceLocation);
        }
      }
    }
    final derived = payload['derived'];
    if (derived is List) {
      for (final raw in derived) {
        if (raw is! Map) continue;
        final move = Map<String, Object?>.from(raw);
        if (move['unchanged'] == true) continue;
        final oldPath = move['old']! as String;
        final newPath = move['new']! as String;
        if (fs.typeSync(newPath) == fslib.FileSystemEntityType.file) {
          fs.directory(fs.path.dirname(oldPath)).createSync(recursive: true);
          fs.file(newPath).copySync(oldPath);
        }
        _deleteEntity(newPath);
      }
    }
    _deleteEntity(targetLocation);

    // Restore ledgers.
    final sourceRecords = _readLedger(sourceStateRoot);
    final targetRecords = _readLedger(targetStateRoot);
    if (sameState) {
      final updated = <InstallationRecord>[...sourceRecords];
      final index = updated.indexWhere(
        (item) => item.installationId == sourceRecord.installationId,
      );
      if (index >= 0) {
        updated[index] = sourceRecord;
      } else {
        updated.add(sourceRecord);
      }
      ledger.writeAll(sourceStateRoot, updated, preserveUnknownKeys: true);
    } else {
      final updatedSource = <InstallationRecord>[...sourceRecords];
      final index = updatedSource.indexWhere(
        (item) => item.installationId == sourceRecord.installationId,
      );
      if (index >= 0) {
        updatedSource[index] = sourceRecord;
      } else {
        updatedSource.add(sourceRecord);
      }
      ledger.writeAll(
        sourceStateRoot,
        updatedSource,
        preserveUnknownKeys: true,
      );
      final updatedTarget = targetRecords
          .where((item) => item.installationId != sourceRecord.installationId)
          .toList();
      ledger.writeAll(
        targetStateRoot,
        updatedTarget,
        preserveUnknownKeys: true,
      );
    }

    // Restore backups.
    final backups = payload['backups'];
    if (backups is List) {
      for (final raw in backups) {
        if (raw is! Map) continue;
        final move = Map<String, Object?>.from(raw);
        final oldDir = move['oldDir']! as String;
        final newDir = move['newDir']! as String;
        final original = move['originalBackup'];
        if (!fs.path.equals(oldDir, newDir) &&
            fs.typeSync(newDir, followLinks: false) !=
                fslib.FileSystemEntityType.notFound) {
          _deleteEntity(oldDir);
          _copyEntity(newDir, oldDir);
          _deleteEntity(newDir);
        }
        if (original is Map) {
          fs.directory(oldDir).createSync(recursive: true);
          fs
              .file(fs.path.join(oldDir, 'backup.json'))
              .writeAsStringSync(jsonEncode(original));
        }
      }
    }

    final rolledBack = TransferEvidenceRecord(
      transactionId: record.transactionId,
      planId: record.planId,
      kind: record.kind,
      phase: 'rolled-back',
      createdAt: record.createdAt,
      payload: payload,
    );
    evidence.write(rolledBack);
    return rolledBack;
  }

  /// Completes a managed transfer after fresh verification.
  TransferEvidenceRecord completeEvidence(
    TransferEvidenceRecord record,
    TransferEvidenceStore evidence,
  ) {
    _validateManagedComplete(record);
    final completed = TransferEvidenceRecord(
      transactionId: record.transactionId,
      planId: record.planId,
      kind: record.kind,
      phase: 'committed',
      createdAt: record.createdAt,
      payload: record.payload,
    );
    evidence.write(completed);
    return completed;
  }

  void _validateManagedRollback(TransferEvidenceRecord record) {
    final payload = record.payload;
    final sourceRecord = InstallationRecord.fromJson(payload['sourceRecord']);
    final targetRaw = payload['targetRecord'];
    final targetRecord = targetRaw is Map
        ? InstallationRecord.fromJson(Map<String, Object?>.from(targetRaw))
        : sourceRecord;
    final targetLocation = payload['targetLocation']! as String;
    if (fs.typeSync(targetLocation, followLinks: false) ==
        fslib.FileSystemEntityType.notFound) {
      throw MambaException(
        'The managed target is missing; rollback refuses.',
        exitCode: 6,
      );
    }
    final actual = state.baselineFor(targetLocation, targetRecord.kind);
    if (actual.digest != targetRecord.baseline.digest) {
      throw MambaException(
        'The managed target changed; rollback refuses to overwrite it.',
        exitCode: 6,
      );
    }
    if (fs.typeSync(sourceRecord.location, followLinks: false) !=
        fslib.FileSystemEntityType.notFound) {
      throw MambaException(
        'The original managed source is occupied; rollback refuses.',
        exitCode: 6,
      );
    }
  }

  void _validateManagedComplete(TransferEvidenceRecord record) {
    if (const <String>{'committed', 'rolled-back'}.contains(record.phase)) {
      throw MambaException(
        'Transfer transaction ${record.transactionId} is already terminal.',
        exitCode: 4,
      );
    }
    final payload = record.payload;
    final targetRaw = payload['targetRecord'];
    if (targetRaw is! Map) {
      throw MambaException(
        'Managed publication evidence is incomplete; completion refuses.',
        exitCode: 6,
      );
    }
    final targetRecord = InstallationRecord.fromJson(
      Map<String, Object?>.from(targetRaw),
    );
    if (fs.typeSync(targetRecord.location, followLinks: false) ==
        fslib.FileSystemEntityType.notFound) {
      throw MambaException(
        'The managed target is missing; completion refuses.',
        exitCode: 6,
      );
    }
    final actual = state.baselineFor(targetRecord.location, targetRecord.kind);
    if (actual.digest != targetRecord.baseline.digest) {
      throw MambaException(
        'The managed target changed; completion refuses.',
        exitCode: 6,
      );
    }
    final sourceRecord = InstallationRecord.fromJson(payload['sourceRecord']);
    if (fs.typeSync(sourceRecord.location, followLinks: false) !=
        fslib.FileSystemEntityType.notFound) {
      throw MambaException(
        'The managed source is still present; completion refuses.',
        exitCode: 6,
      );
    }
  }

  void _moveBackups(
    ManagedTransferSpec spec,
    InstallationRecord targetRecord, {
    required bool sameState,
    required List<Map<String, Object?>> backupMoves,
  }) {
    final sourceBackups = fs.directory(
      fs.path.join(spec.sourceStateRoot, 'backups'),
    );
    if (!sourceBackups.existsSync()) return;
    for (final entity in sourceBackups.listSync(followLinks: false)) {
      if (fs.typeSync(entity.path, followLinks: false) !=
          fslib.FileSystemEntityType.directory) {
        continue;
      }
      final metadata = fs.file(fs.path.join(entity.path, 'backup.json'));
      if (!metadata.existsSync()) continue;
      final original =
          jsonDecode(metadata.readAsStringSync()) as Map<String, Object?>;
      if (original['installationId'] != targetRecord.installationId) continue;
      final backupId = original['backupId']! as String;
      final targetDir = sameState
          ? entity.path
          : fs.path.join(spec.targetStateRoot, 'backups', backupId);
      if (!sameState) {
        _copyEntity(entity.path, targetDir);
      }
      final updated = Map<String, Object?>.from(original);
      updated['scope'] = targetRecord.scope.name;
      updated['location'] = targetRecord.location;
      updated['nativeRoot'] = targetRecord.nativeRoot;
      final artifactName = fs.path.basename(
        original['artifactPath']! as String,
      );
      updated['artifactPath'] = fs.path.join(targetDir, artifactName);
      if (original['canonicalRecord'] is Map) {
        updated['canonicalRecord'] = targetRecord.toJson();
      }
      if (original['derivedPrompts'] is List) {
        updated['derivedPrompts'] = <Map<String, Object?>>[
          for (final item in original['derivedPrompts']! as List)
            if (item is Map)
              <String, Object?>{
                ...Map<String, Object?>.from(item),
                'artifactPath': fs.path.join(
                  targetDir,
                  fs.path.basename(
                    (item['artifactPath'] as String?) ?? 'prompt.md',
                  ),
                ),
              },
        ];
      }
      fs
          .file(fs.path.join(targetDir, 'backup.json'))
          .writeAsStringSync(jsonEncode(updated));
      backupMoves.add(<String, Object?>{
        'backupId': backupId,
        'oldDir': entity.path,
        'newDir': targetDir,
        'originalBackup': original,
        'updatedBackup': updated,
      });
      if (!sameState) {
        fs.directory(entity.path).deleteSync(recursive: true);
      }
    }
  }

  List<InstallationRecord> _readLedger(String stateRoot) {
    try {
      return ledger.read(stateRoot);
    } on MambaException catch (error) {
      throw MambaException(
        'The managed transfer could not read lifecycle state: '
        '${error.message}',
        exitCode: 6,
      );
    }
  }

  void _copyEntity(String source, String target) {
    final type = fs.typeSync(source, followLinks: false);
    switch (type) {
      case fslib.FileSystemEntityType.file:
        fs.directory(fs.path.dirname(target)).createSync(recursive: true);
        fs.file(source).copySync(target);
      case fslib.FileSystemEntityType.directory:
        fs.directory(target).createSync(recursive: true);
        for (final child in fs.directory(source).listSync(followLinks: false)) {
          _copyEntity(
            child.path,
            fs.path.join(target, fs.path.basename(child.path)),
          );
        }
      case fslib.FileSystemEntityType.link:
        fs.directory(fs.path.dirname(target)).createSync(recursive: true);
        fs.link(target).createSync(fs.link(source).targetSync());
      default:
        throw MambaException(
          'The managed source is not transferable: $source',
          exitCode: 4,
        );
    }
  }

  void _createLink(String path, String target) {
    if (fs is local.LocalFileSystem) {
      const NativeLinkService().createDirectoryLink(path, target);
    } else {
      fs.link(path).createSync(target);
    }
  }

  void _deleteEntity(String path) {
    final type = fs.typeSync(path, followLinks: false);
    switch (type) {
      case fslib.FileSystemEntityType.directory:
        fs.directory(path).deleteSync(recursive: true);
      case fslib.FileSystemEntityType.file:
        fs.file(path).deleteSync();
      case fslib.FileSystemEntityType.link:
        fs.link(path).deleteSync();
      default:
        break;
    }
  }
}
