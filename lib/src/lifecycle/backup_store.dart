import 'dart:async';
import 'dart:io';

import 'package:mamba/mamba.dart';
import 'package:path/path.dart' as p;
import 'package:logsmith/logsmith.dart';

import '../diagnostics/app_diagnostics.dart';

import 'lifecycle_models.dart';
import 'lifecycle_validation.dart';
import 'management_documents.dart';

/// The durable retention state of one backup. The string field remains the
/// compatibility boundary for existing callers and persisted documents; this
/// enum is the typed domain view used inside the new store.
enum BackupRetention {
  retained('retained'),
  cleaned('cleaned');

  const BackupRetention(this.wireName);

  final String wireName;
}

/// The verification outcome of one backup. This type is new with the store;
/// the facade converts it to the pre-existing output strings at its boundary.
enum BackupIntegrity {
  unchanged('unchanged'),
  unableToVerify('unableToVerify');

  const BackupIntegrity(this.wireName);

  final String wireName;
}

BackupRetention _backupRetentionFromWire(String value) =>
    BackupRetention.values.firstWhere(
      (retention) => retention.wireName == value,
      orElse: () =>
          throw FormatException('Unsupported backup retention: $value'),
    );

/// The manager-owned artifact file name for one backup kind.
///
/// [artifactLocation] is lazy so validation preserves the existing order in
/// which malformed backup fields are examined; only agent-file artifacts need
/// the location extension.
String _backupArtifactFileName(
  ArtifactKind kind,
  p.Context path,
  String Function() artifactLocation,
) => switch (kind) {
  ArtifactKind.skillCopy || ArtifactKind.skillCanonical => 'artifact',
  ArtifactKind.skillLink => 'artifact-link.json',
  ArtifactKind.agentFile => 'artifact${path.extension(artifactLocation())}',
  ArtifactKind.promptTemplate => 'artifact.md',
};

/// One derived Prompt template preserved alongside a managed backup. The
/// artifact bytes live inside the backup directory so a later restore can
/// republish the template at its recorded native path.
final class BackupDerivedPrompt {
  const BackupDerivedPrompt({
    required this.path,
    required this.baseline,
    required this.artifactPath,
  });

  factory BackupDerivedPrompt.fromJson(
    Object? value,
    String backupDirectory,
    p.Context path,
  ) {
    final map = requireObject(value, 'backup derived prompt');
    final artifact = requireAbsolutePath(requireString(map, 'artifactPath'));
    final basename = path.basename(artifact);
    if (!path.equals(path.dirname(artifact), backupDirectory) ||
        !RegExp(r'^prompt-\d+\.md$').hasMatch(basename)) {
      throw const FormatException(
        'Backup derived prompt artifact is not manager-owned.',
      );
    }
    return BackupDerivedPrompt(
      path: requireAbsolutePath(requireString(map, 'path')),
      baseline: ArtifactBaseline.fromJson(map['baseline']),
      artifactPath: artifact,
    );
  }

  final String path;
  final ArtifactBaseline baseline;
  final String artifactPath;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'baseline': baseline.toJson(),
    'artifactPath': artifactPath,
  };
}

/// One managed backup of a live installation, captured before a mutation so
/// the engine can restore or recover the previous state.
final class BackupRecord {
  const new({
    required this.backupId,
    required this.installationId,
    required this.transactionId,
    required this.kind,
    required this.scope,
    required this.location,
    required this.nativeRoot,
    required this.baseline,
    required this.artifactPath,
    required this.retention,
    this.canonicalRecord,
    this.derivedPrompts = const <BackupDerivedPrompt>[],
  });

  factory BackupRecord.fromJson(Object? value, String state) {
    final map = requireObject(value, 'backup');
    final backupId = requireId(requireString(map, 'backupId'), 'bak');
    final kindName = requireEnumValue(
      requireString(map, 'artifactKind'),
      ArtifactKind.values.map((value) => value.wireName).toList(),
    );
    final kind = ArtifactKind.values.firstWhere(
      (value) => value.wireName == kindName,
    );
    final schemaVersion = requireInteger(map, 'schemaVersion');
    if ((kind == ArtifactKind.skillCanonical && schemaVersion != 2) ||
        (kind != ArtifactKind.skillCanonical && schemaVersion != 1)) {
      throw const FormatException(
        'Unsupported backup schema for artifact kind.',
      );
    }
    if (kind != ArtifactKind.skillCanonical &&
        map.containsKey('canonicalRecord')) {
      throw const FormatException('Unexpected canonical backup evidence.');
    }
    final artifactPath = requireAbsolutePath(
      requireString(map, 'artifactPath'),
    );
    final path = p.posix.isAbsolute(state) ? p.posix : p.context;
    final expectedDirectory = path.join(state, 'backups', backupId);
    if (!path.equals(path.dirname(artifactPath), expectedDirectory) ||
        path.basename(artifactPath) !=
            _backupArtifactFileName(
              kind,
              path,
              () => requireString(map, 'location'),
            )) {
      throw const FormatException('Backup artifact path is not manager-owned.');
    }
    final scopeName = requireEnumValue(requireString(map, 'scope'), const [
      'project',
      'user',
    ]);
    return BackupRecord(
      backupId: backupId,
      installationId: requireId(requireString(map, 'installationId'), 'ins'),
      transactionId: requireId(requireString(map, 'transactionId'), 'trx'),
      kind: kind,
      scope: LifecycleScope.values.firstWhere(
        (value) => value.name == scopeName,
      ),
      location: requireAbsolutePath(requireString(map, 'location')),
      nativeRoot: requireAbsolutePath(requireString(map, 'nativeRoot')),
      baseline: ArtifactBaseline.fromJson(map['baseline']),
      artifactPath: artifactPath,
      retention: _backupRetentionFromWire(
        requireEnumValue(requireString(map, 'retention'), const [
          'retained',
          'cleaned',
        ]),
      ).wireName,
      canonicalRecord: kind == ArtifactKind.skillCanonical
          ? InstallationRecord.fromJson(map['canonicalRecord'])
          : null,
      derivedPrompts: map['derivedPrompts'] == null
          ? const <BackupDerivedPrompt>[]
          : [
              for (final value in requireList(
                map['derivedPrompts'],
                'backup derived prompts',
              ))
                BackupDerivedPrompt.fromJson(value, expectedDirectory, path),
            ],
    );
  }

  final String backupId;
  final String installationId;
  final String transactionId;
  final ArtifactKind kind;
  final LifecycleScope scope;
  final String location;
  final String nativeRoot;
  final ArtifactBaseline baseline;
  final String artifactPath;

  /// The persisted retention spelling. [retentionState] is the typed view;
  /// this string remains source- and wire-compatible with existing callers.
  final String retention;
  final InstallationRecord? canonicalRecord;
  final List<BackupDerivedPrompt> derivedPrompts;

  /// The typed view of [retention]. Parsing a manually constructed invalid
  /// string is a format failure; documents decoded through [BackupRecord.fromJson]
  /// have already been validated against the same wire values.
  BackupRetention get retentionState => _backupRetentionFromWire(retention);

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': kind == ArtifactKind.skillCanonical ? 2 : 1,
    'backupId': backupId,
    'installationId': installationId,
    'transactionId': transactionId,
    'artifactKind': kind.wireName,
    'scope': scope.name,
    'location': location,
    'nativeRoot': nativeRoot,
    'baseline': baseline.toJson(),
    'artifactDigest': baseline.digest,
    'artifactPath': artifactPath,
    'retention': retention,
    if (canonicalRecord != null) 'canonicalRecord': canonicalRecord!.toJson(),
    if (derivedPrompts.isNotEmpty)
      'derivedPrompts': [for (final prompt in derivedPrompts) prompt.toJson()],
  };

  /// Copies the record, validating any replacement retention wire value.
  ///
  /// The parameter remains the historical string spelling for source and
  /// wire compatibility; invalid values are rejected at this typed boundary
  /// rather than being allowed to leak into a persisted document.
  BackupRecord copyWith({String? retention}) => BackupRecord(
    backupId: backupId,
    installationId: installationId,
    transactionId: transactionId,
    kind: kind,
    scope: scope,
    location: location,
    nativeRoot: nativeRoot,
    baseline: baseline,
    artifactPath: artifactPath,
    retention: retention == null
        ? this.retention
        : _backupRetentionFromWire(retention).wireName,
    canonicalRecord: canonicalRecord,
    derivedPrompts: derivedPrompts,
  );
}

/// The backup persistence store: creation, writing, reading, lookup, decoding
/// and integrity verification of managed backups under a state root.
///
/// The store owns backup persistence but not artifact analysis. The engine's
/// copy and digest machinery stays engine-side per the lifecycle split spec,
/// so the narrow seams the store cannot own are injected at construction:
///
/// - [computeBaseline] computes the independent baseline of one artifact path;
/// - [copySource] copies one live artifact into the backup directory.
///
/// Every write flows through the management-document primitives, so backup
/// metadata is published atomically; nothing here serializes concurrently —
/// callers must run inside the engine's coordinated mutation zone.
final class BackupStore {
  BackupStore({
    required this.io,
    required this.computeBaseline,
    required this.copySource,
    AppDiagnostics? log,
  }) : log = log ?? AppDiagnostics.sharedSilent,
       documents = ManagementDocuments(io);

  /// The filesystem seam every backup operation flows through.
  final LifecycleIO io;

  /// Computes the independent artifact baseline for one backed-up path.
  final ArtifactBaseline Function(String path, ArtifactKind kind)
  computeBaseline;

  /// Copies one live artifact into the backup directory.
  final String? Function(
    String source,
    String stage,
    ArtifactKind kind, {
    String? linkDestination,
  })
  copySource;

  /// The opt-in diagnostic side channel. It is silent by default.
  final AppDiagnostics log;

  /// The management-document primitives shared with the engine facade.
  final ManagementDocuments documents;

  /// Captures one independent backup of [record] under
  /// `$state/backups/bak_<id>`, verifying the copied bytes against the owned
  /// baseline before the metadata document is published.
  BackupRecord createBackup(
    String state,
    InstallationRecord record,
    String transactionId,
  ) {
    final backupId = ManagementDocuments.newId('bak');
    log.info(
      'lifecycle backup creation started',
      attrs: <String, Object?>{
        'event': 'lifecycle.backup.creation_started',
        'backup_id': backupId,
        'transaction_id': transactionId,
        'resource_kind': record.kind.wireName,
      },
    );
    final directory = io.fs.path.join(state, 'backups', backupId);
    final artifact = io.fs.path.join(
      directory,
      _backupArtifactFileName(record.kind, io.fs.path, () => record.location),
    );
    documents.protectDirectory(directory);
    if (record.kind == ArtifactKind.skillLink) {
      documents.write(artifact, record.baseline.toJson());
    } else {
      copySource(record.location, artifact, record.kind);
    }
    final actual = computeBaseline(artifact, record.kind);
    if (actual.digest != record.baseline.digest) {
      throw MambaException(
        'The independent backup did not match the owned baseline.',
        exitCode: 4,
      );
    }
    final derived = <BackupDerivedPrompt>[];
    for (var index = 0; index < record.derivedPrompts.length; index++) {
      final prompt = record.derivedPrompts[index];
      if (io.type(prompt.path, followLinks: false) ==
          FileSystemEntityType.notFound) {
        continue;
      }
      final promptArtifact = io.fs.path.join(directory, 'prompt-$index.md');
      io.copyFile(prompt.path, promptArtifact);
      final promptActual = computeBaseline(
        promptArtifact,
        ArtifactKind.promptTemplate,
      );
      if (promptActual.digest != prompt.baseline.digest) {
        throw MambaException(
          'The independent backup did not match the owned baseline.',
          exitCode: 4,
        );
      }
      derived.add(
        BackupDerivedPrompt(
          path: prompt.path,
          baseline: prompt.baseline,
          artifactPath: promptArtifact,
        ),
      );
    }
    final backup = BackupRecord(
      backupId: backupId,
      installationId: record.installationId,
      transactionId: transactionId,
      kind: record.kind,
      scope: record.scope,
      location: record.location,
      nativeRoot: record.nativeRoot,
      baseline: record.baseline,
      artifactPath: artifact,
      retention: BackupRetention.retained.wireName,
      canonicalRecord: record.kind == ArtifactKind.skillCanonical
          ? record
          : null,
      derivedPrompts: derived,
    );
    writeBackup(backup);
    log.success(
      'lifecycle backup created',
      attrs: <String, Object?>{
        'event': 'lifecycle.backup.created',
        'backup_id': backup.backupId,
        'transaction_id': backup.transactionId,
        'resource_kind': backup.kind.wireName,
        'duration_ms': 0,
      },
    );
    return backup;
  }

  /// Resolves `$state` from a manager-owned artifact path without exposing a
  /// speculative general-purpose path API. The layout is fixed as
  /// `$state/backups/<backup-id>/<artifact-name>`.
  String _stateRootForArtifact(String artifactPath) {
    final backupDirectory = io.fs.path.dirname(artifactPath);
    final backupsDirectory = io.fs.path.dirname(backupDirectory);
    return io.fs.path.dirname(backupsDirectory);
  }

  /// Publishes the metadata document of one backup atomically.
  void writeBackup(BackupRecord backup) {
    final state = _stateRootForArtifact(backup.artifactPath);
    documents.write(
      io.fs.path.join(state, 'backups', backup.backupId, 'backup.json'),
      backup.toJson(),
    );
    log.trace(
      'lifecycle backup evidence written',
      attrs: <String, Object?>{
        'event': 'lifecycle.backup.evidence_written',
        'backup_id': backup.backupId,
        'transaction_id': backup.transactionId,
      },
    );
  }

  /// Reads every backup under [state] whose kind is in [kinds], sorted by
  /// backup identifier. The scan runs under a fresh metadata budget so a wide
  /// backup directory cannot exhaust the enclosing mutation's budget.
  List<BackupRecord> readBackups(String state, Set<ArtifactKind> kinds) {
    return runZoned(() {
      final root = io.fs.path.join(state, 'backups');
      if (io.type(root, followLinks: false) == FileSystemEntityType.notFound) {
        return <BackupRecord>[];
      }
      if (io.type(root, followLinks: false) != FileSystemEntityType.directory) {
        throw MambaException(
          'Backup storage is not a directory: $root',
          exitCode: 4,
        );
      }
      final result = <BackupRecord>[];
      for (final directory in io.list(root)) {
        if (io.type(directory.path, followLinks: false) !=
            FileSystemEntityType.directory) {
          throw MambaException(
            'Unexpected entry in backup storage: ${directory.path}',
            exitCode: 4,
          );
        }
        final metadata = io.fs.path.join(directory.path, 'backup.json');
        if (io.type(metadata, followLinks: false) ==
            FileSystemEntityType.notFound) {
          throw MambaException(
            'Backup metadata is missing: $metadata',
            exitCode: 4,
          );
        }
        final backup = decodeBackup(metadata, state);
        if (kinds.contains(backup.kind)) result.add(backup);
      }
      result.sort((left, right) => left.backupId.compareTo(right.backupId));
      return result;
    }, zoneValues: <Object, Object?>{metadataBudgetZone: MetadataBudget()});
  }

  /// Reads exactly one retained backup by identifier and artifact kind.
  BackupRecord backupById(String state, String id, ArtifactKind kind) {
    final metadata = io.fs.path.join(state, 'backups', id, 'backup.json');
    if (!RegExp(r'^bak_[a-f0-9]{32}$').hasMatch(id) ||
        io.type(metadata, followLinks: false) ==
            FileSystemEntityType.notFound) {
      throw MambaException(
        'No retained backup $id exists in the selected scope.',
        exitCode: 4,
      );
    }
    final backup = decodeBackup(metadata, state);
    if (backup.backupId != id || backup.kind != kind) {
      throw MambaException(
        'Backup identity or artifact kind does not match.',
        exitCode: 4,
      );
    }
    return backup;
  }

  /// Decodes one backup metadata document, wrapping format failures in a
  /// [MambaException] so corrupt backup evidence is a refusal, never a crash.
  BackupRecord decodeBackup(String metadata, String state) {
    try {
      return BackupRecord.fromJson(documents.read(metadata), state);
    } on FormatException catch (error) {
      throw MambaException(
        'Invalid backup record $metadata: ${error.message}',
        exitCode: 4,
      );
    }
  }

  /// Reports whether one backup verifies unchanged; verification failures
  /// degrade to [BackupIntegrity.unableToVerify] rather than throwing.
  BackupIntegrity backupIntegrity(BackupRecord backup) {
    try {
      verifyBackup(backup);
      return BackupIntegrity.unchanged;
    } on Exception {
      return BackupIntegrity.unableToVerify;
    }
  }

  /// Verifies one retained backup against its owned baseline.
  void verifyBackup(BackupRecord backup) {
    try {
      if (backup.retentionState != BackupRetention.retained) {
        throw MambaException('The backup is not retained.', exitCode: 4);
      }
      if (computeBaseline(backup.artifactPath, backup.kind).digest !=
          backup.baseline.digest) {
        throw MambaException(
          'The retained backup is changed or ambiguous.',
          exitCode: 4,
        );
      }
      log.trace(
        'lifecycle backup verified',
        attrs: <String, Object?>{
          'event': 'lifecycle.backup.verified',
          'backup_id': backup.backupId,
          'transaction_id': backup.transactionId,
        },
      );
    } on MambaException catch (error) {
      log.warning(
        'lifecycle backup verification refused',
        attrs: <String, Object?>{
          'event': 'lifecycle.backup.verification_refused',
          'backup_id': backup.backupId,
          'transaction_id': backup.transactionId,
          'failure_category': error.exitCode == 4
              ? 'evidence_changed'
              : 'invalid_backup',
        },
      );
      rethrow;
    }
  }
}
