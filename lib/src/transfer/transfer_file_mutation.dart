import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fslib;
import 'package:mamba/mamba.dart';

import 'transfer_fingerprint.dart';

/// Versioned transfer evidence shared by the expanded adapters.
///
/// Existing Skill/Prompt transfers keep their original schema-2 evidence.
/// Agent, MCP, and managed-installation transfers use this envelope so the
/// recovery hierarchy can list and inspect every transfer kind uniformly.
final class TransferEvidenceRecord {
  const TransferEvidenceRecord({
    required this.transactionId,
    required this.planId,
    required this.kind,
    required this.phase,
    required this.createdAt,
    required this.payload,
    this.error,
  });

  static const int schemaVersion = 1;

  final String transactionId;
  final String planId;
  final String kind;
  final String phase;
  final String createdAt;
  final Map<String, Object?> payload;
  final String? error;

  factory TransferEvidenceRecord.fromJson(Object? value) {
    if (value is! Map) {
      throw const FormatException('Transfer evidence must be an object.');
    }
    String requiredString(String key) {
      final item = value[key];
      if (item is! String || item.isEmpty) {
        throw FormatException('Transfer evidence field $key is invalid.');
      }
      return item;
    }

    final schema = value['schemaVersion'];
    if (schema != schemaVersion) {
      throw const FormatException('Unsupported transfer evidence schema.');
    }
    final payload = value['payload'];
    if (payload is! Map) {
      throw const FormatException('Transfer evidence payload is invalid.');
    }
    return TransferEvidenceRecord(
      transactionId: requiredString('transactionId'),
      planId: requiredString('planId'),
      kind: requiredString('kind'),
      phase: requiredString('phase'),
      createdAt: requiredString('createdAt'),
      payload: Map<String, Object?>.from(payload),
      error: value['error'] as String?,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': schemaVersion,
    'transactionId': transactionId,
    'planId': planId,
    'kind': kind,
    'phase': phase,
    'createdAt': createdAt,
    'payload': payload,
    if (error != null) 'error': error,
  };

  TransferEvidenceRecord withPhase(String nextPhase, {String? error}) =>
      TransferEvidenceRecord(
        transactionId: transactionId,
        planId: planId,
        kind: kind,
        phase: nextPhase,
        createdAt: createdAt,
        payload: payload,
        error: error ?? this.error,
      );
}

/// Reads and writes expanded transfer evidence under a lifecycle state root.
final class TransferEvidenceStore {
  TransferEvidenceStore({required this.fs, required this.stateRoot});

  final fslib.FileSystem fs;
  final String stateRoot;

  String get directory => fs.path.join(stateRoot, 'transfers');

  String pathFor(String transactionId) =>
      fs.path.join(directory, '$transactionId.json');

  void write(TransferEvidenceRecord record) {
    fs.directory(directory).createSync(recursive: true);
    fs
        .file(pathFor(record.transactionId))
        .writeAsStringSync(jsonEncode(record.toJson()));
  }

  List<TransferEvidenceRecord> list() {
    final dir = fs.directory(directory);
    if (!dir.existsSync()) return const <TransferEvidenceRecord>[];
    final result = <TransferEvidenceRecord>[];
    for (final entity in dir.listSync(followLinks: false)) {
      if (fs.path.extension(entity.path) != '.json' ||
          fs.typeSync(entity.path, followLinks: false) !=
              fslib.FileSystemEntityType.file) {
        continue;
      }
      try {
        final value = jsonDecode(fs.file(entity.path).readAsStringSync());
        final map = value is Map ? Map<String, Object?>.from(value) : null;
        if (map != null &&
            map['schemaVersion'] == TransferEvidenceRecord.schemaVersion) {
          result.add(TransferEvidenceRecord.fromJson(map));
        }
      } on Object {
        // Older schema-2 Skill/Prompt evidence is owned by the original
        // transfer engine; skip it here rather than corrupting the listing.
      }
    }
    result.sort((left, right) => left.createdAt.compareTo(right.createdAt));
    return List<TransferEvidenceRecord>.unmodifiable(result);
  }

  TransferEvidenceRecord? byId(String transactionId) {
    final path = pathFor(transactionId);
    if (fs.typeSync(path, followLinks: false) !=
        fslib.FileSystemEntityType.file) {
      return null;
    }
    return TransferEvidenceRecord.fromJson(
      jsonDecode(fs.file(path).readAsStringSync()),
    );
  }
}

/// One source path action after target publication.
enum TransferSourceAction { retire, replace }

final class TransferFileSource {
  const TransferFileSource({
    required this.path,
    required this.observation,
    this.action = TransferSourceAction.retire,
    this.replacement,
  });

  final String path;
  final TransferSourceObservation observation;
  final TransferSourceAction action;

  /// Replacement content for [TransferSourceAction.replace].
  final String? replacement;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'observation': observation.toJson(),
    'action': action.name,
    if (replacement != null) 'replacement': replacement,
  };
}

final class TransferFileTarget {
  const TransferFileTarget({
    required this.path,
    required this.files,
    this.replaceExisting = false,
  });

  final String path;

  /// Slash-separated relative paths and their complete rendered content.
  final Map<String, String> files;

  /// Whether an existing shared file may be replaced by this reviewed target
  /// (for example a parent Codex config edited entry-only). The original
  /// bytes are staged so rollback can restore them.
  final bool replaceExisting;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'files': files.keys.toList()..sort(),
  };
}

final class TransferFileMutationResult {
  const TransferFileMutationResult({
    required this.transactionId,
    required this.targetObservation,
    required this.sourceObservations,
  });

  final String transactionId;
  final TransferSourceObservation targetObservation;
  final Map<String, TransferSourceObservation> sourceObservations;
}

/// Publishes rendered file/directory targets and retires or replaces sources
/// with staging, verification, rollback, and durable evidence.
final class TransferFilePublisher {
  TransferFilePublisher({
    required this.fs,
    required this.evidence,
    TransferFingerprint? fingerprint,
  }) : fingerprint = fingerprint ?? TransferFingerprint(fs: fs);

  final fslib.FileSystem fs;
  final TransferEvidenceStore evidence;
  final TransferFingerprint fingerprint;

  Future<TransferFileMutationResult> publish({
    required String kind,
    required String planId,
    required List<TransferFileSource> sources,
    required List<TransferFileTarget> targets,
    Map<String, Object?> payload = const <String, Object?>{},
  }) async {
    for (final source in sources) {
      if (!fingerprint.unchanged(source.observation)) {
        throw MambaException(
          'The transfer source changed after review: ${source.path}',
          exitCode: 4,
        );
      }
    }
    for (final target in targets) {
      final exists =
          fs.typeSync(target.path, followLinks: false) !=
          fslib.FileSystemEntityType.notFound;
      if (exists && !target.replaceExisting) {
        throw MambaException(
          'The destination already exists: ${target.path}',
          exitCode: 4,
        );
      }
    }

    final transactionId =
        'trx_${sha256.convert(utf8.encode('$planId:${DateTime.now().microsecondsSinceEpoch}')).toString().substring(0, 24)}';
    final createdAt = DateTime.now().toUtc().toIso8601String();
    final stagingRoot = fs.path.join(
      evidence.stateRoot,
      'transfer-staging-${transactionId.substring(4)}',
    );
    fs.directory(stagingRoot).createSync(recursive: true);

    final published = <String>[];
    final stagedTargets = <String, TransferSourceObservation>{};
    final stagedSources = <String, String>{};
    final sourceObservations = <String, TransferSourceObservation>{};
    final targetObservations = <String, Object?>{};
    final sourceAfterObservations = <String, Object?>{};
    final originalTargets = <String, Map<String, Object?>>{};
    final payloadBase = <String, Object?>{
      ...payload,
      'sources': [for (final source in sources) source.toJson()],
      'targets': [for (final target in targets) target.toJson()],
      'stagingRoot': stagingRoot,
      'publishedPaths': <String>[],
      'retiredPaths': <String>[],
      'replacedPaths': <String>[],
    };
    var phase = 'prepared';
    void persist(String next, {String? error}) {
      phase = next;
      evidence.write(
        TransferEvidenceRecord(
          transactionId: transactionId,
          planId: planId,
          kind: kind,
          phase: phase,
          createdAt: createdAt,
          payload: <String, Object?>{
            ...payloadBase,
            'publishedPaths': List<String>.of(published),
            'targetObservations': Map<String, Object?>.of(targetObservations),
            'sourceAfterObservations': Map<String, Object?>.of(
              sourceAfterObservations,
            ),
            'targetOriginals': <String, Object?>{
              for (final entry in originalTargets.entries)
                entry.key: entry.value,
            },
          },
          error: error,
        ),
      );
    }

    try {
      persist('preparing');
      for (final source in sources) {
        final staged = fs.path.join(stagingRoot, 'src-${_key(source.path)}');
        stagedSources[source.path] = staged;
        _copyEntity(source.path, staged);
        sourceObservations[source.path] = source.observation;
      }
      for (var index = 0; index < targets.length; index++) {
        final target = targets[index];
        if (target.replaceExisting &&
            fs.typeSync(target.path, followLinks: false) !=
                fslib.FileSystemEntityType.notFound) {
          final original = fs.path.join(stagingRoot, 'orig-$index');
          _copyEntity(target.path, original);
          originalTargets[target.path] = <String, Object?>{
            'observation': fingerprint.observe(original).toJson(),
            'stagedPath': original,
          };
        }
        final staged = fs.path.join(stagingRoot, 'dst-$index');
        _renderTarget(staged, target);
        stagedTargets[target.path] = fingerprint.observe(staged);
        targetObservations[target.path] = stagedTargets[target.path]!.toJson();
      }
      persist('prepared');

      for (final target in targets) {
        final staged = fs.path.join(
          stagingRoot,
          'dst-${targets.indexOf(target)}',
        );
        final exists =
            fs.typeSync(target.path, followLinks: false) !=
            fslib.FileSystemEntityType.notFound;
        if (exists && !target.replaceExisting) {
          throw MambaException(
            'The destination appeared after review: ${target.path}',
            exitCode: 4,
          );
        }
        if (exists) _deleteEntity(target.path);
        fs.directory(fs.path.dirname(target.path)).createSync(recursive: true);
        _moveEntity(staged, target.path);
        published.add(target.path);
        final expected = stagedTargets[target.path]!;
        if (!_matches(target.path, expected)) {
          throw MambaException(
            'The published destination changed during verification: '
            '${target.path}',
            exitCode: 6,
          );
        }
        persist('publishing');
      }
      persist('published');

      for (final source in sources) {
        if (source.action == TransferSourceAction.retire) {
          _deleteEntity(source.path);
        } else {
          fs.file(source.path).writeAsStringSync(source.replacement ?? '');
          sourceAfterObservations[source.path] = fingerprint
              .observe(source.path)
              .toJson();
        }
        persist('retiring');
      }
      persist('committed');

      try {
        if (fs.typeSync(stagingRoot, followLinks: false) !=
            fslib.FileSystemEntityType.notFound) {
          fs.directory(stagingRoot).deleteSync(recursive: true);
        }
      } on Exception {
        persist('committed-cleanup-pending');
      }
      return TransferFileMutationResult(
        transactionId: transactionId,
        targetObservation: stagedTargets.values.first,
        sourceObservations: sourceObservations,
      );
    } on Exception catch (error) {
      var safe = true;
      for (final path in published.reversed) {
        final expected = stagedTargets[path];
        if (expected == null || !_matches(path, expected)) {
          safe = false;
          continue;
        }
        try {
          final original = originalTargets[path];
          if (original != null) {
            _deleteEntity(path);
            _copyEntity(original['stagedPath']! as String, path);
          } else {
            _deleteEntity(path);
          }
        } on Exception {
          safe = false;
        }
      }
      for (final source in sources) {
        final staged = stagedSources[source.path];
        if (staged == null) continue;
        try {
          final current = fs.typeSync(source.path, followLinks: false);
          if (current == fslib.FileSystemEntityType.notFound ||
              (source.action == TransferSourceAction.replace &&
                  !_matches(source.path, source.observation))) {
            _deleteEntity(source.path);
            _copyEntity(staged, source.path);
          }
          if (!_matches(source.path, source.observation)) safe = false;
        } on Exception {
          safe = false;
        }
      }
      if (safe) {
        persist('rolled-back', error: error.toString());
        throw MambaException(
          'The transfer failed and the reviewed filesystem state was restored; '
          'evidence was persisted ($transactionId): $error',
          exitCode: 5,
        );
      }
      persist('recovery-required', error: error.toString());
      throw MambaException(
        'The transfer failed and recovery is required; evidence was persisted '
        '($transactionId): $error',
        exitCode: 6,
      );
    }
  }

  void _renderTarget(String staged, TransferFileTarget target) {
    if (target.files.length == 1 && target.files.containsKey('')) {
      fs.file(staged).writeAsStringSync(target.files['']!);
      return;
    }
    fs.directory(staged).createSync(recursive: true);
    for (final entry in target.files.entries) {
      final path = fs.path.join(staged, entry.key);
      fs.directory(fs.path.dirname(path)).createSync(recursive: true);
      fs.file(path).writeAsStringSync(entry.value);
    }
  }

  bool _matches(String path, TransferSourceObservation expected) {
    try {
      final current = fingerprint.observe(path);
      return current.fingerprint == expected.fingerprint &&
          current.entityType == expected.entityType;
    } on MambaException {
      return false;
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
          'The transfer source is not transferable: $source',
          exitCode: 4,
        );
    }
  }

  void _moveEntity(String staged, String target) {
    fs.directory(fs.path.dirname(target)).createSync(recursive: true);
    final type = fs.typeSync(staged, followLinks: false);
    if (type == fslib.FileSystemEntityType.directory) {
      fs.directory(staged).renameSync(target);
    } else if (type == fslib.FileSystemEntityType.link) {
      fs.link(staged).renameSync(target);
    } else {
      fs.file(staged).renameSync(target);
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

  String _key(String path) =>
      sha256.convert(utf8.encode(path)).toString().substring(0, 16);
}
