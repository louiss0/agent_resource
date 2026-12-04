import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file/file.dart';
import 'package:file/local.dart';

import '../installation/acquisition_model.dart';
import '../lifecycle/lifecycle_models.dart';
import '../skill_files.dart';
import '../shared/bounded_json.dart';
import 'pack_configuration.dart';
import 'pack_models.dart';

const _maximumLockBytes = 8 * 1024 * 1024;

/// The versioned, machine-local pack records stored beside installations.
final class PackLockDocument {
  PackLockDocument({
    required this.installations,
    required this.packs,
    required this.snapshots,
    required this.approvals,
    required this.selections,
    required this.operations,
  });

  factory PackLockDocument.empty() => PackLockDocument(
    installations: <Map<String, Object?>>[],
    packs: <Map<String, Object?>>[],
    snapshots: <Map<String, Object?>>[],
    approvals: <Map<String, Object?>>[],
    selections: <Map<String, Object?>>[],
    operations: <Map<String, Object?>>[],
  );

  final int schemaVersion = 1;
  final List<Map<String, Object?>> installations;
  final List<Map<String, Object?>> packs;
  final List<Map<String, Object?>> snapshots;
  final List<Map<String, Object?>> approvals;
  final List<Map<String, Object?>> selections;
  final List<Map<String, Object?>> operations;

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': schemaVersion,
    'installations': installations,
    'packs': packs,
    'snapshots': snapshots,
    'approvals': approvals,
    'selections': selections,
    'operations': operations,
  };
}

final class RecordedSnapshot {
  const RecordedSnapshot({
    required this.ref,
    required this.installationId,
    required this.installedAt,
    required this.activations,
    required this.contentDigest,
    required this.baseline,
    required this.sourceEvidence,
    required this.contentAvailable,
    this.noncurrentAt,
    this.retentionClass = 'source',
  });

  factory RecordedSnapshot.fromJson(Map<String, Object?> json) {
    final activations = json['activations'];
    final baseline = json['baseline'];
    final source = json['sourceEvidence'];
    final available = json['contentAvailable'];
    final noncurrent = json['noncurrentAt'];
    final retention = json['retentionClass'] ?? 'source';
    final digest = _requiredString(json, 'contentDigest');
    if (activations is! List || activations.any((value) => value is! String)) {
      throw const FormatException('Invalid snapshot activation history.');
    }
    if (baseline is! List) {
      throw const FormatException('Invalid snapshot baseline.');
    }
    if (source is! Map<String, Object?> || available is! bool) {
      throw const FormatException('Invalid snapshot evidence or availability.');
    }
    if (noncurrent != null && noncurrent is! String) {
      throw const FormatException('Invalid snapshot noncurrent timestamp.');
    }
    if (retention != 'source' && retention != 'localEdit') {
      throw const FormatException('Invalid snapshot retention class.');
    }
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(digest)) {
      throw const FormatException('Invalid snapshot content digest.');
    }
    return RecordedSnapshot(
      ref: _requiredString(json, 'ref'),
      installationId: _requiredString(json, 'installationId'),
      installedAt: _requiredString(json, 'installedAt'),
      activations: List<String>.unmodifiable(activations.cast<String>()),
      contentDigest: digest,
      baseline: _records(baseline, 'snapshot baseline'),
      sourceEvidence: Map<String, Object?>.unmodifiable(source),
      contentAvailable: available,
      noncurrentAt: noncurrent as String?,
      retentionClass: retention as String,
    );
  }

  final String ref;
  final String installationId;
  final String installedAt;
  final List<String> activations;
  final String contentDigest;
  final List<Map<String, Object?>> baseline;
  final Map<String, Object?> sourceEvidence;
  Map<String, Object?> get editedEvidence => sourceEvidence;
  final bool contentAvailable;
  final String? noncurrentAt;
  final String retentionClass;

  Map<String, Object?> toJson() => <String, Object?>{
    'ref': ref,
    'installationId': installationId,
    'installedAt': installedAt,
    'activations': activations,
    'contentDigest': contentDigest,
    'baseline': baseline,
    'sourceEvidence': sourceEvidence,
    'contentAvailable': contentAvailable,
    'noncurrentAt': noncurrentAt,
    'retentionClass': retentionClass,
  };
}

/// Persistence and Recorded snapshot refs for the pack lifecycle service.
/// Reads and planning are nonmutating; only explicit record/cleanup calls write.
final class PackState {
  static final _random = Random.secure();

  PackState({
    required String stateDirectory,
    FileSystem? fileSystem,
    DateTime Function()? clock,
  }) : this._(
         stateDirectory: stateDirectory,
         fileSystem: fileSystem ?? LocalFileSystem(),
         clock: clock,
       );

  PackState._({
    required String stateDirectory,
    required FileSystem fileSystem,
    DateTime Function()? clock,
  }) : _fileSystem = fileSystem,
       stateDirectory = fileSystem.path.normalize(stateDirectory),
       _clock = clock ?? DateTime.now;

  final FileSystem _fileSystem;

  final String stateDirectory;
  final DateTime Function() _clock;

  String get lockPath =>
      _fileSystem.path.join(stateDirectory, 'installations.json');

  void updateRecordGroups({
    List<Map<String, Object?>>? packs,
    List<Map<String, Object?>>? approvals,
    List<Map<String, Object?>>? selections,
    List<Map<String, Object?>>? operations,
  }) {
    final current = read();
    final updated = PackLockDocument(
      installations: current.installations,
      packs: packs ?? current.packs,
      snapshots: current.snapshots,
      approvals: approvals ?? current.approvals,
      selections: selections ?? current.selections,
      operations: operations ?? current.operations,
    );
    _write(updated, updated.snapshots);
  }

  List<RecordedSnapshot> snapshots({String? installationId}) => [
    for (final record in read().snapshots)
      if (installationId == null || record['installationId'] == installationId)
        _available(RecordedSnapshot.fromJson(record)),
  ];

  String snapshotArtifactPath({
    required String installationId,
    required String ref,
  }) {
    final selected = snapshot(installationId: installationId, ref: ref);
    if (!selected.contentAvailable) {
      throw StateError(
        'Recorded snapshot content is unavailable locally: $ref',
      );
    }
    return _fileSystem.path.join(
      stateDirectory,
      'snapshots',
      selected.contentDigest,
      'artifact',
    );
  }

  RecordedSnapshot snapshot({
    required String installationId,
    required String ref,
  }) {
    final matches = snapshots(installationId: installationId)
        .where((snapshot) => snapshot.ref == ref);
    if (matches.isEmpty) {
      throw FormatException(
        'Recorded snapshot ref does not belong to installation $installationId: $ref',
      );
    }
    if (matches.length != 1) {
      throw const FormatException('Duplicate Recorded snapshot ref.');
    }
    return matches.single;
  }

  RecordedSnapshot _available(RecordedSnapshot snapshot) => RecordedSnapshot(
    ref: snapshot.ref,
    installationId: snapshot.installationId,
    installedAt: snapshot.installedAt,
    activations: snapshot.activations,
    contentDigest: snapshot.contentDigest,
    baseline: snapshot.baseline,
    sourceEvidence: snapshot.sourceEvidence,
    contentAvailable:
        snapshot.contentAvailable &&
        _fileSystem
            .directory(
              _fileSystem.path.join(
                stateDirectory,
                'snapshots',
                snapshot.contentDigest,
                'artifact',
              ),
            )
            .existsSync() &&
        _artifactDigest(
              _fileSystem.path.join(
                stateDirectory,
                'snapshots',
                snapshot.contentDigest,
                'artifact',
              ),
            ) ==
            snapshot.contentDigest,
    noncurrentAt: snapshot.noncurrentAt,
    retentionClass: snapshot.retentionClass,
  );

  void recordApprovals(Iterable<Map<String, Object?>> approvals) {
    updateRecordGroups(
      approvals: _merge(read().approvals, approvals, const [
        'packKey',
        'resourceType',
        'resourceName',
        'scope',
        'destination',
        'folder',
        'sourceRequested',
        'sourceResolved',
      ]),
    );
  }

  void recordSelections(Iterable<Map<String, Object?>> selections) {
    updateRecordGroups(
      selections: _merge(read().selections, selections, const [
        'packKey',
        'resourceType',
        'resourceName',
        'scope',
      ]),
    );
  }

  void recordOperation(Map<String, Object?> operation) {
    updateRecordGroups(
      operations: _merge(read().operations, [operation], const ['operationId']),
    );
  }

  List<Map<String, Object?>> _merge(
    List<Map<String, Object?>> existing,
    Iterable<Map<String, Object?>> additions,
    List<String> identity,
  ) {
    final merged = <String, Map<String, Object?>>{};
    for (final record in existing) {
      merged[_identity(record, identity)] = record;
    }
    for (final record in additions) {
      for (final key in identity) {
        if (record[key] == null) {
          throw ArgumentError.value(key, 'record', 'Missing identity field.');
        }
      }
      merged[_identity(record, identity)] = Map<String, Object?>.unmodifiable(
        record,
      );
    }
    final keys = merged.keys.toList()..sort();
    final values = [for (final key in keys) merged[key]!];
    if (values.length <= 1000) return values;
    return values.sublist(values.length - 1000);
  }

  String _identity(Map<String, Object?> record, List<String> keys) =>
      jsonEncode([for (final key in keys) record[key]]);

  void markInstallationNoncurrent(String installationId) {
    final document = read();
    final timestamp = _timestamp(_clock());
    final snapshots = [
      for (final record in document.snapshots)
        RecordedSnapshot.fromJson(record),
    ];
    if (!snapshots.any(
      (snapshot) =>
          snapshot.installationId == installationId &&
          snapshot.noncurrentAt == null,
    )) {
      return;
    }
    _write(document, [
      for (final snapshot in snapshots)
        if (snapshot.installationId == installationId &&
            snapshot.noncurrentAt == null)
          _noncurrent(snapshot, timestamp).toJson()
        else
          snapshot.toJson(),
    ]);
  }

  RecordedSnapshot recordLocalEdit({
    required String installationId,
    required String artifactPath,
    required List<Map<String, Object?>> baseline,
    required Map<String, Object?> editedEvidence,
  }) {
    if (installationId.trim().isEmpty) {
      throw ArgumentError.value(
        installationId,
        'installationId',
        'Must not be blank.',
      );
    }
    final now = _clock().toUtc();
    final timestamp = _timestamp(now);
    final digest = _artifactDigest(artifactPath);
    final document = read();
    final snapshots = [
      for (final record in document.snapshots)
        RecordedSnapshot.fromJson(record),
    ];
    final existing = snapshots.where(
      (snapshot) =>
          snapshot.installationId == installationId &&
          snapshot.contentDigest == digest &&
          snapshot.retentionClass == 'localEdit',
    );
    _retainArtifact(
      artifactPath,
      _fileSystem.path.join(stateDirectory, 'snapshots', digest, 'artifact'),
    );
    if (existing.isNotEmpty) {
      final original = existing.first;
      final updated = RecordedSnapshot(
        ref: original.ref,
        installationId: original.installationId,
        installedAt: original.installedAt,
        activations: [...original.activations, timestamp],
        contentDigest: original.contentDigest,
        baseline: original.baseline,
        sourceEvidence: original.sourceEvidence,
        contentAvailable: true,
        noncurrentAt: original.noncurrentAt,
        retentionClass: 'localEdit',
      );
      _write(document, [
        for (final snapshot in snapshots)
          if (snapshot == original) updated.toJson() else snapshot.toJson(),
      ]);
      return updated;
    }
    final snapshot = RecordedSnapshot(
      ref: _newRef(now, digest, snapshots),
      installationId: installationId,
      installedAt: timestamp,
      activations: [timestamp],
      contentDigest: digest,
      baseline: baseline,
      sourceEvidence: editedEvidence,
      contentAvailable: true,
      noncurrentAt: timestamp,
      retentionClass: 'localEdit',
    );
    _write(document, [...document.snapshots, snapshot.toJson()]);
    return snapshot;
  }

  List<String> cleanup({
    int retentionDays = 90,
    bool localEdits = false,
    Set<String> activeRecoveryRefs = const <String>{},
    Set<String>? installationIds,
    bool dryRun = false,
  }) {
    if (retentionDays < 1 || retentionDays > 36500) {
      throw ArgumentError.value(
        retentionDays,
        'retentionDays',
        'Must be 1..36500.',
      );
    }
    final document = read();
    final snapshots = [
      for (final record in document.snapshots)
        RecordedSnapshot.fromJson(record),
    ];
    final now = _clock().toUtc();
    final protectedRefs = _protectedRefs(document, activeRecoveryRefs);
    final candidates = <RecordedSnapshot>[];
    for (final snapshot in snapshots) {
      if (installationIds != null &&
          !installationIds.contains(snapshot.installationId)) {
        continue;
      }
      if (!snapshot.contentAvailable || protectedRefs.contains(snapshot.ref)) {
        continue;
      }
      if (snapshot.retentionClass == 'localEdit') {
        if (localEdits) candidates.add(snapshot);
        continue;
      }
      final noncurrent = snapshot.noncurrentAt;
      if (noncurrent == null) continue;
      final transition = DateTime.tryParse(noncurrent)?.toUtc();
      if (transition == null) {
        throw const FormatException('Invalid snapshot noncurrent timestamp.');
      }
      if (!now.isBefore(transition.add(Duration(days: retentionDays)))) {
        candidates.add(snapshot);
      }
    }
    final candidateDigests = candidates
        .map((snapshot) => snapshot.contentDigest)
        .toSet();
    final protectedDigests = snapshots
        .where((snapshot) => !candidates.contains(snapshot))
        .map((snapshot) => snapshot.contentDigest)
        .toSet();
    final prunable = candidates
        .where((snapshot) => !protectedDigests.contains(snapshot.contentDigest))
        .toList();
    if (prunable.isEmpty) return const <String>[];
    final pruned = prunable.toSet();
    final prunedRefs = prunable.map((snapshot) => snapshot.ref).toSet();
    if (dryRun) return List<String>.unmodifiable(prunedRefs);
    for (final digest in candidateDigests.intersection(
      prunable.map((snapshot) => snapshot.contentDigest).toSet(),
    )) {
      final root = _fileSystem.directory(
        _fileSystem.path.join(stateDirectory, 'snapshots', digest),
      );
      if (root.existsSync()) root.deleteSync(recursive: true);
    }
    _write(document, [
      for (final snapshot in snapshots)
        if (pruned.contains(snapshot))
          RecordedSnapshot(
            ref: snapshot.ref,
            installationId: snapshot.installationId,
            installedAt: snapshot.installedAt,
            activations: snapshot.activations,
            contentDigest: snapshot.contentDigest,
            baseline: snapshot.baseline,
            sourceEvidence: snapshot.sourceEvidence,
            contentAvailable: false,
            noncurrentAt: snapshot.noncurrentAt,
            retentionClass: snapshot.retentionClass,
          ).toJson()
        else
          snapshot.toJson(),
    ]);
    return List<String>.unmodifiable(prunedRefs);
  }

  RecordedSnapshot recordSnapshot({
    required String installationId,
    required String artifactPath,
    required List<Map<String, Object?>> baseline,
    required Map<String, Object?> sourceEvidence,
  }) {
    if (installationId.trim().isEmpty) {
      throw ArgumentError.value(
        installationId,
        'installationId',
        'Must not be blank.',
      );
    }
    final now = _clock().toUtc();
    final timestamp = _timestamp(now);
    final digest = _artifactDigest(artifactPath);
    final document = read();
    final snapshots = [
      for (final record in document.snapshots)
        RecordedSnapshot.fromJson(record),
    ];
    final existing = snapshots.where(
      (snapshot) =>
          snapshot.installationId == installationId &&
          snapshot.contentDigest == digest &&
          snapshot.retentionClass == 'source',
    );
    final retainedDirectory = _fileSystem.path.join(
      stateDirectory,
      'snapshots',
      digest,
      'artifact',
    );
    _retainArtifact(artifactPath, retainedDirectory);
    if (existing.isNotEmpty) {
      final original = existing.first;
      final updated = RecordedSnapshot(
        ref: original.ref,
        installationId: original.installationId,
        installedAt: original.installedAt,
        activations: [...original.activations, timestamp],
        contentDigest: original.contentDigest,
        baseline: original.baseline,
        sourceEvidence: original.sourceEvidence,
        contentAvailable: true,
        noncurrentAt: null,
        retentionClass: original.retentionClass,
      );
      _write(document, [
        for (final snapshot in snapshots)
          if (snapshot == original)
            updated.toJson()
          else if (snapshot.installationId == installationId &&
              snapshot.noncurrentAt == null)
            _noncurrent(snapshot, timestamp).toJson()
          else
            snapshot.toJson(),
      ]);
      return updated;
    }
    final snapshot = RecordedSnapshot(
      ref: _newRef(now, digest, snapshots),
      installationId: installationId,
      installedAt: timestamp,
      activations: [timestamp],
      contentDigest: digest,
      baseline: baseline,
      sourceEvidence: sourceEvidence,
      contentAvailable: true,
    );
    _write(document, [
      for (final current in snapshots)
        if (current.installationId == installationId &&
            current.noncurrentAt == null)
          _noncurrent(current, timestamp).toJson()
        else
          current.toJson(),
      snapshot.toJson(),
    ]);
    return snapshot;
  }

  void _write(PackLockDocument document, List<Map<String, Object?>> snapshots) {
    final json = <String, Object?>{
      'schemaVersion': 1,
      'installations': document.installations,
      'packs': document.packs,
      'snapshots': snapshots,
      'approvals': document.approvals,
      'selections': document.selections,
      'operations': document.operations,
    };
    final bytes = utf8.encode(jsonEncode(json));
    if (bytes.length > _maximumLockBytes) {
      throw const FormatException('Installation ledger update exceeds 8 MiB.');
    }
    _fileSystem.directory(stateDirectory).createSync(recursive: true);
    final temporary = '$lockPath.${_random.nextInt(1 << 32)}.tmp';
    try {
      _fileSystem.file(temporary).writeAsBytesSync(bytes, flush: true);
      _fileSystem.file(temporary).renameSync(lockPath);
    } catch (_) {
      if (_fileSystem.file(temporary).existsSync()) {
        _fileSystem.file(temporary).deleteSync();
      }
      rethrow;
    }
  }

  PackLockDocument read() {
    if (_fileSystem.typeSync(lockPath, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return PackLockDocument.empty();
    }
    if (_fileSystem.typeSync(lockPath, followLinks: false) !=
        FileSystemEntityType.file) {
      throw FormatException(
        'Installation ledger is not a regular file: $lockPath',
      );
    }
    final file = _fileSystem.file(lockPath).openSync();
    final List<int> bytes;
    try {
      bytes = file.readSync(_maximumLockBytes + 1);
    } finally {
      file.closeSync();
    }
    if (bytes.length > _maximumLockBytes) {
      throw const FormatException('Installation ledger exceeds 8 MiB.');
    }
    final Object? decoded;
    try {
      decoded = BoundedJsonParser(
        utf8.decode(bytes, allowMalformed: false),
        rejectDuplicateKeys: false,
        rejectNonFinite: false,
      ).parse();
    } on FormatException catch (error) {
      throw FormatException('Invalid installation ledger: ${error.message}');
    }
    final root = _object(decoded, 'installation ledger');
    if (root['schemaVersion'] != 1) {
      throw const FormatException(
        'Unsupported installation ledger schema. Use a compatible previous '
        'Agent Resource CLI to recover or remove this state; it was not modified.',
      );
    }
    return PackLockDocument(
      installations: _records(root['installations'], 'installations'),
      packs: _records(root['packs'] ?? const [], 'packs'),
      snapshots: _records(root['snapshots'] ?? const [], 'snapshots'),
      approvals: _records(root['approvals'] ?? const [], 'approvals'),
      selections: _records(root['selections'] ?? const [], 'selections'),
      operations: _records(root['operations'] ?? const [], 'operations'),
    );
  }

  String _artifactDigest(String artifactPath) {
    final type = _fileSystem.typeSync(artifactPath, followLinks: false);
    if (type != FileSystemEntityType.directory) {
      throw ArgumentError.value(
        artifactPath,
        'artifactPath',
        'Must be a directory.',
      );
    }
    final entries =
        _fileSystem
            .directory(artifactPath)
            .listSync(recursive: true, followLinks: false)
          ..sort((left, right) => left.path.compareTo(right.path));
    final output = BytesBuilder(copy: false);
    for (final entry in entries) {
      final relative = _fileSystem.path.relative(
        entry.path,
        from: artifactPath,
      );
      final entryType = _fileSystem.typeSync(entry.path, followLinks: false);
      if (entryType == FileSystemEntityType.link) {
        throw FormatException(
          'Snapshot artifacts cannot contain links: $relative',
        );
      }
      output.add(utf8.encode('$relative\x00$entryType\x00'));
      if (entryType == FileSystemEntityType.file) {
        output.add(_fileSystem.file(entry.path).readAsBytesSync());
      }
      output.add(const [0]);
    }
    return sha256.convert(output.takeBytes()).toString();
  }

  void _retainArtifact(String source, String destination) {
    if (_fileSystem.typeSync(destination, followLinks: false) ==
        FileSystemEntityType.directory) {
      if (_artifactDigest(destination) == _artifactDigest(source)) return;
      throw FormatException(
        'Retained snapshot content does not match its digest.',
      );
    }
    final staging = '$destination.staging';
    if (_fileSystem.typeSync(staging, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw StateError('Snapshot staging path already exists: $staging');
    }
    _fileSystem.directory(staging).createSync(recursive: true);
    try {
      _copyDirectory(source, staging);
      if (_artifactDigest(staging) != _artifactDigest(source)) {
        throw StateError('Retained snapshot verification failed.');
      }
      _fileSystem
          .directory(_fileSystem.path.dirname(destination))
          .createSync(recursive: true);
      _fileSystem.directory(staging).renameSync(destination);
    } catch (_) {
      if (_fileSystem.directory(staging).existsSync()) {
        _fileSystem.directory(staging).deleteSync(recursive: true);
      }
      rethrow;
    }
  }

  void _copyDirectory(String source, String destination) {
    for (final entry
        in _fileSystem.directory(source).listSync(followLinks: false)) {
      final target = _fileSystem.path.join(
        destination,
        _fileSystem.path.basename(entry.path),
      );
      final type = _fileSystem.typeSync(entry.path, followLinks: false);
      if (type == FileSystemEntityType.directory) {
        _fileSystem.directory(target).createSync();
        _copyDirectory(entry.path, target);
      } else if (type == FileSystemEntityType.file) {
        _fileSystem.file(entry.path).copySync(target);
      } else {
        throw FormatException(
          'Unsupported snapshot artifact entry: ${entry.path}',
        );
      }
    }
  }
}

Set<String> _protectedRefs(
  PackLockDocument document,
  Set<String> explicitRecoveryRefs,
) {
  final refs = <String>{...explicitRecoveryRefs};
  void addRefs(Map<String, Object?> record) {
    for (final key in const [
      'snapshotRef',
      'currentSnapshotRef',
      'recoverySnapshotRef',
    ]) {
      final value = record[key];
      if (value is String) refs.add(value);
    }
    for (final key in const ['snapshotRefs', 'recoverySnapshotRefs']) {
      final value = record[key];
      if (value is List) refs.addAll(value.whereType<String>());
    }
  }

  for (final installation in document.installations) {
    if (installation['lifecycle'] != 'removed') addRefs(installation);
  }
  for (final operation in document.operations) {
    final active =
        operation['recovery'] == 'active' ||
        operation['recoveryRequired'] == true ||
        operation['status'] == 'active' ||
        operation['status'] == 'pending' ||
        operation['status'] == 'recoveryRequired';
    if (active) addRefs(operation);
  }
  return refs;
}

String _requiredString(Map<String, Object?> json, String key) {
  final value = json[key];
  if (value is! String || value.isEmpty) {
    throw FormatException('Snapshot $key must be a non-empty string.');
  }
  return value;
}

String _timestamp(DateTime value) => value.toUtc().toIso8601String();

String _refPrefix(DateTime value) {
  String two(int number) => number.toString().padLeft(2, '0');
  return '${value.year.toString().padLeft(4, '0')}${two(value.month)}${two(value.day)}'
      'T${two(value.hour)}${two(value.minute)}${two(value.second)}.'
      '${value.millisecond.toString().padLeft(3, '0')}Z';
}

String _newRef(DateTime now, String digest, List<RecordedSnapshot> snapshots) {
  final prefix = _refPrefix(now);
  final refs = snapshots.map((snapshot) => snapshot.ref).toSet();
  var length = 8;
  while (refs.contains('$prefix~${digest.substring(0, length)}') &&
      length < digest.length) {
    length++;
  }
  return '$prefix~${digest.substring(0, length)}';
}

RecordedSnapshot _noncurrent(RecordedSnapshot snapshot, String timestamp) =>
    RecordedSnapshot(
      ref: snapshot.ref,
      installationId: snapshot.installationId,
      installedAt: snapshot.installedAt,
      activations: snapshot.activations,
      contentDigest: snapshot.contentDigest,
      baseline: snapshot.baseline,
      sourceEvidence: snapshot.sourceEvidence,
      contentAvailable: snapshot.contentAvailable,
      noncurrentAt: timestamp,
      retentionClass: snapshot.retentionClass,
    );

List<Map<String, Object?>> _records(Object? value, String label) {
  if (value is! List) {
    throw FormatException('$label must be an array.');
  }
  return List<Map<String, Object?>>.unmodifiable([
    for (final record in value) _object(record, '$label record'),
  ]);
}

Map<String, Object?> _object(Object? value, String label) {
  if (value is! Map<String, Object?>) {
    throw FormatException('$label must be an object.');
  }
  return Map<String, Object?>.unmodifiable(value);
}

/// The JSON shape of one pack-operation context.
///
/// This serialization belongs with the pack state document because the shape
/// is persisted in operation records and plan evidence rather than being
/// request orchestration.
Map<String, Object?> packContextJson({
  required LifecycleScope scope,
  required String? projectRoot,
  required String? target,
  required String configPath,
}) => <String, Object?>{
  'scope': scope.name,
  'projectRoot': scope == LifecycleScope.project ? projectRoot : null,
  'target': target,
  'configPath': configPath,
};

/// The JSON shape of one acquired pack source persisted in pack state.
Map<String, Object?> packSourceJson(
  PackDefinition pack,
  AcquisitionProvenance provenance,
) => <String, Object?>{
  'pack': pack.key,
  ...provenance.toJson(),
  'track': packTrackJson(pack.update.track),
};

/// The JSON shape of one pack update track persisted in pack state.
Map<String, Object?> packTrackJson(PackTrack track) => switch (track) {
  BranchTrack branch => {'kind': 'branch', 'name': branch.name},
  TagTrack tag => {'kind': 'tag', 'name': tag.name},
  CommitTrack commit => {'kind': 'commit', 'commit': commit.commit},
  ReleaseTrack release => {
    'kind': 'release',
    'artifact': release.artifact.name,
    if (release.attachment != null) 'attachment': release.attachment,
  },
  LocalTrack() => {'kind': 'local'},
  DownloadTrack() => {'kind': 'download'},
};

/// The narrow candidate view needed to persist folder approvals.
final class PackOperationApprovalCandidate {
  const PackOperationApprovalCandidate({
    required this.name,
    required this.extraFolders,
  });

  final String name;
  final Set<String> extraFolders;
}

/// Whether [records] contain a source-link installation for [name].
bool packCandidateIsSourceLink(
  Iterable<InstallationRecord> records,
  String name,
) => records.any(
  (record) => record.name == name && record.kind == ArtifactKind.skillLink,
);

/// Snapshot and operation persistence above [PackState]'s document store.
///
/// The serializer owns only pack-state evidence shapes and artifact staging.
/// Ownership selection, lifecycle orchestration and candidate construction
/// remain with the pack facade.
final class PackStateSerializer {
  const PackStateSerializer({
    required this.fileSystem,
    required this.observeBaseline,
  });

  final FileSystem fileSystem;

  /// Observes the current baseline of an edited managed artifact.
  final ArtifactBaseline Function(InstallationRecord record) observeBaseline;

  /// Records snapshots for already-selected live [records].
  ///
  /// The first ref is returned exactly as the facade historically returned
  /// it: record order is the caller's selection order.
  String? recordSnapshots({
    required PackState state,
    required List<InstallationRecord> records,
  }) {
    String? firstRef;
    for (final record in records) {
      final ref = recordSnapshot(state: state, record: record).ref;
      firstRef ??= ref;
    }
    return firstRef;
  }

  /// The current snapshot ref of [record], or null when none is current.
  String? currentSnapshotRef({
    required PackState state,
    required InstallationRecord record,
  }) {
    final current = state
        .snapshots(installationId: record.installationId)
        .where((snapshot) => snapshot.noncurrentAt == null)
        .toList();
    return current.isEmpty ? null : current.single.ref;
  }

  /// Records the locally edited state of [record].
  RecordedSnapshot recordEditedSnapshot({
    required PackState state,
    required InstallationRecord record,
  }) => _withSnapshotArtifact(record, (artifactPath) {
    return state.recordLocalEdit(
      installationId: record.installationId,
      artifactPath: artifactPath,
      baseline: observeBaseline(record).toJson(),
      editedEvidence: <String, Object?>{
        'status': 'localEdit',
        'previousOrigin': record.origin,
      },
    );
  });

  /// Records the source state of [record].
  RecordedSnapshot recordSnapshot({
    required PackState state,
    required InstallationRecord record,
  }) => _withSnapshotArtifact(record, (artifactPath) {
    return state.recordSnapshot(
      installationId: record.installationId,
      artifactPath: artifactPath,
      baseline: record.baseline.toJson(),
      sourceEvidence: <String, Object?>{
        'source': record.origin,
        'installation': record.toJson(),
      },
    );
  });

  T _withSnapshotArtifact<T>(
    InstallationRecord record,
    T Function(String path) body,
  ) {
    if (record.kind == ArtifactKind.skillCopy ||
        record.kind == ArtifactKind.skillCanonical) {
      return body(record.location);
    }
    final temporary = createStagingDirectorySync(
      'agent-resource-snapshot-',
      fs: fileSystem,
    );
    try {
      if (record.kind == ArtifactKind.agentFile) {
        fileSystem
            .file(
              fileSystem.path.join(
                temporary.path,
                fileSystem.path.basename(record.location),
              ),
            )
            .writeAsBytesSync(
              fileSystem.file(record.location).readAsBytesSync(),
              flush: true,
            );
      } else {
        fileSystem
            .file(fileSystem.path.join(temporary.path, 'link.json'))
            .writeAsStringSync(
              jsonEncode(record.baseline.toJson()),
              flush: true,
            );
      }
      return body(temporary.path);
    } finally {
      if (temporary.existsSync()) temporary.deleteSync(recursive: true);
    }
  }

  /// Persists one pack operation, its selections, and its folder approvals.
  void persistPackOperation({
    required PackState state,
    required LifecycleScope scope,
    required PackPlan plan,
    required List<PackResourceResult> results,
    required String outcome,
    required String packKey,
    required String resourceType,
    AcquisitionProvenance? provenance,
    required Iterable<InstallationRecord> liveRecords,
    List<PackOperationApprovalCandidate> candidates =
        const <PackOperationApprovalCandidate>[],
    bool noSave = false,
  }) {
    final recorded = DateTime.now().toUtc().toIso8601String();
    state.recordOperation(<String, Object?>{
      'operationId': plan.planId,
      'operation': plan.operation,
      'outcome': outcome,
      'scope': scope.name,
      'packKey': packKey,
      'context': plan.context,
      'source': plan.source,
      'resources': [for (final result in results) result.toJson()],
      'warnings': [for (final warning in plan.warnings) warning.toJson()],
      'recordedAt': recorded,
    });
    if (!noSave && outcome == 'completed') {
      for (final result in results) {
        state.recordSelections([
          <String, Object?>{
            'packKey': packKey,
            'resourceType': resourceType,
            'resourceName': result.name,
            'scope': scope.name,
            'selected': !const {
              'removed',
              'observed',
              'notAttempted',
              'failed',
            }.contains(result.disposition.wireName),
            'excluded': false,
            'membership': switch (result.disposition.wireName) {
              'removed' => 'removed',
              'observed' => 'known',
              _ => 'selected',
            },
            'reason': result.disposition.wireName,
            'updatedAt': recorded,
          },
        ]);
      }
    }
    for (final candidate in candidates) {
      if (candidate.extraFolders.isEmpty) continue;
      for (final record in liveRecords.where(
        (record) => record.name == candidate.name,
      )) {
        for (final folder in candidate.extraFolders) {
          state.recordApprovals([
            <String, Object?>{
              'packKey': packKey,
              'resourceType': resourceType,
              'resourceName': candidate.name,
              'scope': scope.name,
              'destination': record.nativeDestination,
              'folder': folder,
              'sourceRequested':
                  provenance?.requestedLocator ??
                  plan.source['requestedLocator'] ??
                  packKey,
              'sourceResolved':
                  provenance?.resolvedLocator ??
                  plan.source['resolvedLocator'] ??
                  packKey,
              'approvedAt': recorded,
            },
          ]);
        }
      }
    }
  }
}
