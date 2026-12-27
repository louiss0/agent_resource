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
    this.targetKind,
    this.targetPayload,
    this.conversion,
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

  /// The artifact kind of the converted target; null keeps the source kind.
  final ArtifactKind? targetKind;

  /// Pre-rendered target content for a cross-kind conversion. A file target
  /// carries the single document under the empty key; a directory target
  /// carries slash-separated relative paths. Null copies the source verbatim.
  final Map<String, String>? targetPayload;

  /// The conversion account recorded in evidence and lineage.
  final Map<String, Object?>? conversion;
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

  ArtifactKind _targetKind(ManagedTransferSpec spec) =>
      spec.targetKind ?? spec.sourceRecord.kind;

  bool _isConversion(ManagedTransferSpec spec) => spec.targetPayload != null;

  bool _targetIsFile(ArtifactKind kind) =>
      kind == ArtifactKind.agentFile || kind == ArtifactKind.promptTemplate;

  /// Read-only preflight for one whole-installation transfer.
  void validate(ManagedTransferSpec spec) {
    final source = spec.sourceRecord;
    final targetKind = _targetKind(spec);
    final converting = _isConversion(spec);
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
    if (converting) {
      if (source.kind == ArtifactKind.skillLink ||
          fs.typeSync(source.location, followLinks: false) ==
              fslib.FileSystemEntityType.link) {
        throw MambaException(
          'Linked managed installations cannot convert kind.',
          exitCode: 4,
        );
      }
      _validateTargetPayload(spec, targetKind);
    }
    final inPlace = fs.path.equals(spec.targetLocation, source.location);
    if (inPlace) {
      if (!converting) {
        throw MambaException(
          'The destination already exists: ${spec.targetLocation}',
          exitCode: 4,
        );
      }
    } else if (fs.typeSync(spec.targetLocation, followLinks: false) !=
        fslib.FileSystemEntityType.notFound) {
      throw MambaException(
        'The destination already exists: ${spec.targetLocation}',
        exitCode: 4,
      );
    }
    final targetRecords = _readLedger(spec.targetStateRoot);
    final sameState = fs.path.equals(
      spec.sourceStateRoot,
      spec.targetStateRoot,
    );
    if (targetRecords.any((record) {
      if (record.lifecycle != 'live') return false;
      if (sameState &&
          record.installationId == source.installationId &&
          fs.path.equals(record.location, source.location)) {
        return false;
      }
      return fs.path.equals(record.location, spec.targetLocation) ||
          record.installationId == source.installationId;
    })) {
      throw MambaException(
        'The destination is already managed or its identity is in use.',
        exitCode: 4,
      );
    }
    if (converting) {
      // A conversion retires the old kind's exposures and derived Prompts;
      // their recorded baselines still have to be unchanged before removal.
      for (final exposure in source.exposures) {
        if (!state.verifyExposure(exposure)) {
          throw MambaException(
            'A recorded exposure changed; ownership is unverified: '
            '${exposure.path}',
            exitCode: 4,
          );
        }
      }
      for (final prompt in source.derivedPrompts) {
        _verifyDerivedPrompt(prompt);
      }
      return;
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

  void _validateTargetPayload(
    ManagedTransferSpec spec,
    ArtifactKind targetKind,
  ) {
    final payload = spec.targetPayload!;
    if (payload.isEmpty) {
      throw MambaException(
        'A converted target requires rendered content.',
        exitCode: 4,
      );
    }
    if (_targetIsFile(targetKind)) {
      if (payload.length != 1 || !payload.containsKey('')) {
        throw MambaException(
          'A converted file target requires exactly one rendered file.',
          exitCode: 4,
        );
      }
      return;
    }
    for (final key in payload.keys) {
      if (key.isEmpty ||
          key.startsWith('/') ||
          key.contains('\\') ||
          key.split('/').contains('..')) {
        throw MambaException(
          'The converted target payload has an unsafe relative path: $key',
          exitCode: 4,
        );
      }
    }
  }

  void _verifyDerivedPrompt(DerivedPromptRecord prompt) {
    try {
      final actual = state.baselineFor(
        prompt.path,
        ArtifactKind.promptTemplate,
      );
      if (actual.digest != prompt.baseline.digest) {
        throw const FormatException('Derived Prompt changed.');
      }
    } on Object {
      throw MambaException(
        'A recorded derived Prompt changed; ownership is unverified: '
        '${prompt.path}',
        exitCode: 4,
      );
    }
  }

  TransferEvidenceRecord move(
    ManagedTransferSpec spec, {
    required TransferEvidenceStore evidence,
    required String planId,
  }) {
    validate(spec);
    final source = spec.sourceRecord;
    final targetKind = _targetKind(spec);
    final converting = _isConversion(spec);
    final inPlace = fs.path.equals(spec.targetLocation, source.location);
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
    final targetRecordsBefore = _readLedger(spec.targetStateRoot);
    final targetExposures = <ExposureRecord>[];
    final exposureMoves = <Map<String, Object?>>[];
    final derivedTargets = <DerivedPromptRecord>[];
    final derivedMoves = <Map<String, Object?>>[];
    final backupMoves = <Map<String, Object?>>[];
    String? lineageId;
    Map<String, Object?>? conversionInfo;
    Map<String, Object?>? snapshot;
    if (converting) {
      lineageId =
          'ln_${sha256.convert(utf8.encode('$transactionId:${source.installationId}:${source.kind.wireName}:${targetKind.wireName}:${spec.targetLocation}')).toString()}';
      conversionInfo = <String, Object?>{
        ...?spec.conversion,
        'lineageId': lineageId,
        'convertedFromInstallationId': source.installationId,
        'sourceArtifactKind': source.kind.wireName,
        'targetArtifactKind': targetKind.wireName,
        'runtimeEquivalence': 'notVerified',
      };
      snapshot = _createSourceSnapshot(spec, evidence, transactionId);
    }
    final payload = <String, Object?>{
      'managed': true,
      'resourceKind': spec.kindLabel,
      'sameState': sameState,
      'sourceStateRoot': spec.sourceStateRoot,
      'targetStateRoot': spec.targetStateRoot,
      'sourceRecord': source.toJson(),
      'targetLocation': spec.targetLocation,
      'targetArtifactKind': targetKind.wireName,
      'inPlace': inPlace,
      'targetNativeRoot': spec.targetNativeRoot,
      'targetNativeDestination': spec.targetNativeDestination,
      'targetNativeForm': spec.targetNativeForm,
      'targetNativeProfile': spec.targetNativeProfile,
      'targetValidatedProfiles': spec.targetValidatedProfiles,
      'targetKnownConsumers': spec.targetKnownConsumers,
      'conversion': ?conversionInfo,
      'sourceSnapshot': ?snapshot,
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
      // Publish the reviewed target: a conversion renders the pre-rendered
      // payload; a verbatim move copies the source entity.
      if (converting) {
        if (inPlace) _deleteEntity(source.location);
        _renderTarget(spec, targetKind);
      } else {
        fs
            .directory(fs.path.dirname(spec.targetLocation))
            .createSync(recursive: true);
        _copyEntity(source.location, spec.targetLocation);
      }
      copiedTarget = true;
      createdPaths.add(spec.targetLocation);
      final targetBaseline = state.baselineFor(spec.targetLocation, targetKind);
      final targetOrigin = converting
          ? <String, Object?>{
              ...source.origin,
              'conversionTransactionId': transactionId,
              'convertedFromInstallationId': source.installationId,
              'convertedFromKind': source.kind.wireName,
              'convertedFromNativeForm': source.nativeForm,
              'convertedFromLocation': source.location,
              'conversionLineageId': lineageId,
              if (spec.conversion?['resourceKind'] is String)
                'conversionSourceKind': spec.conversion!['resourceKind'],
              if (spec.conversion?['targetResourceKind'] is String)
                'conversionTargetKind': spec.conversion!['targetResourceKind'],
            }
          : source.origin;
      final targetRecord = InstallationRecord(
        installationId: source.installationId,
        kind: targetKind,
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
        origin: targetOrigin,
        backupIds: source.backupIds,
        transactionId: null,
        exposures: const <ExposureRecord>[],
        derivedPrompts: const <DerivedPromptRecord>[],
        installationRoute: converting || source.installationRoute == null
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

      if (converting) {
        // The old kind's exposures and derived Prompts are retired with the
        // source; their evidence is retained for reviewed rollback.
        for (final exposure in source.exposures) {
          exposureMoves.add(<String, Object?>{
            'old': exposure.path,
            'new': null,
            'target': exposure.target,
            'retired': true,
            'oldBaseline': exposure.baseline.toJson(),
          });
        }
        for (final prompt in source.derivedPrompts) {
          derivedMoves.add(<String, Object?>{
            'old': prompt.path,
            'new': null,
            'retired': true,
            'oldBaseline': prompt.baseline.toJson(),
          });
        }
      } else {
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
          final newBaseline = state.baselineFor(
            newPath,
            ArtifactKind.skillLink,
          );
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
        if (fs.typeSync(oldPath, followLinks: false) !=
            fslib.FileSystemEntityType.notFound) {
          _deleteEntity(oldPath);
        }
        removedPaths.add(oldPath);
      }
      for (final move in derivedMoves) {
        if (move['unchanged'] == true) continue;
        final oldPath = move['old']! as String;
        if (fs.typeSync(oldPath, followLinks: false) !=
            fslib.FileSystemEntityType.notFound) {
          _deleteEntity(oldPath);
        }
        removedPaths.add(oldPath);
      }
      if (!inPlace) _deleteEntity(source.location);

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
          snapshot: snapshot,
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
    Map<String, Object?>? snapshot,
  }) {
    if (snapshot != null) {
      _restoreFromSnapshot(
        source,
        snapshot,
        createdPaths: createdPaths,
        exposureMoves: exposureMoves,
        derivedMoves: derivedMoves,
      );
      final root = snapshot['root'];
      if (root is String) _deleteEntity(root);
    } else if (copiedTarget) {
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
    if (snapshot == null &&
        copiedTarget &&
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

  void _restoreFromSnapshot(
    InstallationRecord source,
    Map<String, Object?> snapshot, {
    required List<String> createdPaths,
    required List<Map<String, Object?>> exposureMoves,
    required List<Map<String, Object?>> derivedMoves,
  }) {
    for (final path in createdPaths.reversed) {
      _deleteEntity(path);
    }
    final snapshotSource = snapshot['source'];
    if (snapshotSource is! String ||
        fs.typeSync(snapshotSource, followLinks: false) ==
            fslib.FileSystemEntityType.notFound) {
      throw MambaException(
        'The managed source snapshot is missing; rollback refuses.',
        exitCode: 6,
      );
    }
    final actual = state.baselineFor(snapshotSource, source.kind);
    if (actual.digest != source.baseline.digest) {
      throw MambaException(
        'The managed source snapshot changed; rollback refuses.',
        exitCode: 6,
      );
    }
    _deleteEntity(source.location);
    _copyEntity(snapshotSource, source.location);
    for (final move in exposureMoves) {
      if (move['unchanged'] == true) continue;
      final oldPath = move['old']! as String;
      final newPath = move['new'];
      if (newPath is String && !fs.path.equals(newPath, oldPath)) {
        _deleteEntity(newPath);
      }
      final existingType = fs.typeSync(oldPath, followLinks: false);
      if (existingType == fslib.FileSystemEntityType.notFound) {
        fs.directory(fs.path.dirname(oldPath)).createSync(recursive: true);
        _createLink(oldPath, source.location);
      } else if (!_isLinkTo(oldPath, source.location)) {
        throw MambaException(
          'The original exposure path is occupied; rollback refuses: '
          '$oldPath',
          exitCode: 6,
        );
      }
    }
    final derivedSnapshots = snapshot['derived'];
    if (derivedSnapshots is List) {
      for (final raw in derivedSnapshots) {
        if (raw is! Map) continue;
        final entry = Map<String, Object?>.from(raw);
        final oldPath = entry['path'];
        final snapshotPath = entry['snapshot'];
        if (oldPath is! String || snapshotPath is! String) continue;
        final expected = entry['baseline'] is Map
            ? ArtifactBaseline.fromJson(entry['baseline'])
            : null;
        final existingType = fs.typeSync(oldPath, followLinks: false);
        if (existingType != fslib.FileSystemEntityType.notFound) {
          final matches =
              expected != null &&
              existingType == fslib.FileSystemEntityType.file &&
              state.baselineFor(oldPath, ArtifactKind.promptTemplate).digest ==
                  expected.digest;
          if (!matches) {
            throw MambaException(
              'The original derived Prompt path is occupied; rollback '
              'refuses: $oldPath',
              exitCode: 6,
            );
          }
          continue;
        }
        if (fs.typeSync(snapshotPath, followLinks: false) !=
            fslib.FileSystemEntityType.file) {
          throw MambaException(
            'The derived Prompt snapshot is missing; rollback refuses.',
            exitCode: 6,
          );
        }
        fs.directory(fs.path.dirname(oldPath)).createSync(recursive: true);
        fs.file(snapshotPath).copySync(oldPath);
      }
    }
    for (final move in derivedMoves) {
      if (move['unchanged'] == true) continue;
      final oldPath = move['old']! as String;
      final newPath = move['new'];
      if (newPath is String && !fs.path.equals(newPath, oldPath)) {
        _deleteEntity(newPath);
      }
    }
  }

  bool _isLinkTo(String path, String target) {
    if (fs.typeSync(path, followLinks: false) !=
        fslib.FileSystemEntityType.link) {
      return false;
    }
    final raw = fs.link(path).targetSync();
    final resolved = fs.path.isAbsolute(raw)
        ? fs.path.normalize(raw)
        : fs.path.normalize(fs.path.join(fs.path.dirname(path), raw));
    return fs.path.equals(resolved, fs.path.normalize(target));
  }

  Map<String, Object?> _createSourceSnapshot(
    ManagedTransferSpec spec,
    TransferEvidenceStore evidence,
    String transactionId,
  ) {
    final source = spec.sourceRecord;
    final root = fs.path.join(
      evidence.stateRoot,
      'transfers',
      '$transactionId.source',
    );
    _deleteEntity(root);
    fs.directory(root).createSync(recursive: true);
    final sourceSnapshot = fs.path.join(root, 'source');
    _copyEntity(source.location, sourceSnapshot);
    final derived = <Map<String, Object?>>[];
    for (var index = 0; index < source.derivedPrompts.length; index++) {
      final prompt = source.derivedPrompts[index];
      if (fs.typeSync(prompt.path, followLinks: false) !=
          fslib.FileSystemEntityType.file) {
        throw MambaException(
          'The recorded derived Prompt is missing: ${prompt.path}',
          exitCode: 4,
        );
      }
      final snapshotPath = fs.path.join(root, 'derived-$index.md');
      fs.file(prompt.path).copySync(snapshotPath);
      derived.add(<String, Object?>{
        'path': prompt.path,
        'snapshot': snapshotPath,
        'baseline': prompt.baseline.toJson(),
      });
    }
    return <String, Object?>{
      'root': root,
      'source': sourceSnapshot,
      'derived': derived,
    };
  }

  void _renderTarget(ManagedTransferSpec spec, ArtifactKind targetKind) {
    final payload = spec.targetPayload!;
    if (_targetIsFile(targetKind)) {
      fs
          .directory(fs.path.dirname(spec.targetLocation))
          .createSync(recursive: true);
      fs.file(spec.targetLocation).writeAsStringSync(payload['']!);
      return;
    }
    fs.directory(spec.targetLocation).createSync(recursive: true);
    for (final entry in payload.entries) {
      final target = fs.path.join(spec.targetLocation, entry.key);
      fs.directory(fs.path.dirname(target)).createSync(recursive: true);
      fs.file(target).writeAsStringSync(entry.value);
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
    final snapshotRaw = payload['sourceSnapshot'];
    final snapshot = snapshotRaw is Map
        ? Map<String, Object?>.from(snapshotRaw)
        : null;
    List<Map<String, Object?>> moves(Object? raw) => raw is List
        ? <Map<String, Object?>>[
            for (final item in raw)
              if (item is Map) Map<String, Object?>.from(item),
          ]
        : const <Map<String, Object?>>[];
    if (snapshot != null) {
      _restoreFromSnapshot(
        sourceRecord,
        snapshot,
        createdPaths: <String>[targetLocation],
        exposureMoves: moves(payload['exposures']),
        derivedMoves: moves(payload['derived']),
      );
    } else {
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
    }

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
    final inPlace = fs.path.equals(sourceRecord.location, targetLocation);
    if (!inPlace &&
        fs.typeSync(sourceRecord.location, followLinks: false) !=
            fslib.FileSystemEntityType.notFound) {
      throw MambaException(
        'The original managed source is occupied; rollback refuses.',
        exitCode: 6,
      );
    }
    final snapshotRaw = payload['sourceSnapshot'];
    if (snapshotRaw is Map) {
      final snapshotSource = snapshotRaw['source'];
      if (snapshotSource is! String ||
          fs.typeSync(snapshotSource, followLinks: false) ==
              fslib.FileSystemEntityType.notFound) {
        throw MambaException(
          'The managed source snapshot is missing; rollback refuses.',
          exitCode: 6,
        );
      }
      final snapshotBaseline = state.baselineFor(
        snapshotSource,
        sourceRecord.kind,
      );
      if (snapshotBaseline.digest != sourceRecord.baseline.digest) {
        throw MambaException(
          'The managed source snapshot changed; rollback refuses.',
          exitCode: 6,
        );
      }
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
    final inPlace = fs.path.equals(
      sourceRecord.location,
      targetRecord.location,
    );
    if (!inPlace &&
        fs.typeSync(sourceRecord.location, followLinks: false) !=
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
