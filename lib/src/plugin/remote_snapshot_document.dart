import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'remote_contract.dart';

/// The schema version of the remote snapshot document.
const int remoteSnapshotSchemaVersion = 1;

/// The identity prefix of one private remote snapshot.
const String remoteSnapshotIdPrefix = 'prs_';

final _snapshotIdPattern = RegExp('^$remoteSnapshotIdPrefix[0-9a-f]{32}\$');

/// Whether [value] is a well-formed remote snapshot identifier.
bool isRemoteSnapshotId(String value) => _snapshotIdPattern.hasMatch(value);

/// The digest of one staged file inside a snapshot.
final class const RemoteStagedFileDigest({
  required final String sha256,
  required final int byteLength,
});

/// The reviewed content identity of one snapshot: every staged file by its
/// POSIX-relative path with content digest and length, plus every staged
/// directory. The manifest binds the exact bytes apply may consume.
final class RemoteStagedContent {
  const RemoteStagedContent({
    required this.files,
    required this.directories,
    required this.totalBytes,
  });

  /// Staged files keyed by POSIX-relative path, sorted by path.
  final Map<String, RemoteStagedFileDigest> files;

  /// Staged directory paths, sorted, including every ancestor of a file.
  final List<String> directories;

  /// The aggregate staged file bytes.
  final int totalBytes;

  int get fileCount => files.length;
}

/// The durable, digest-bound manifest of one private remote snapshot.
///
/// The document carries the deployment and repository identity, the
/// requested selector, the resolved commit or artifact identity, the
/// expected digest where applicable, and the staged path/content digests.
/// It never carries credential values, credential references, download
/// locators, or signed URLs, and it rejects unknown fields so nothing
/// consent- or secret-shaped can be smuggled into it.
final class RemoteSnapshotDocument {
  const RemoteSnapshotDocument({
    required this.snapshotId,
    required this.createdAt,
    required this.expiresAt,
    required this.source,
    required this.content,
  });

  /// Reads a validated snapshot document. Unknown keys, an unknown schema
  /// version, unsafe staged paths, inconsistent content counts and a
  /// corrupt digest all fail closed.
  factory RemoteSnapshotDocument.fromJson(Object? value) {
    final map = _object(value, 'remote snapshot');
    _knownKeys(map, const {
      'schemaVersion',
      'snapshotId',
      'createdAt',
      'expiresAt',
      'source',
      'content',
      'digest',
    }, 'remote snapshot');
    if (_integer(map, 'schemaVersion') != remoteSnapshotSchemaVersion) {
      throw const FormatException(
        'Unsupported remote snapshot schema version.',
      );
    }
    final snapshotId = _string(map, 'snapshotId');
    if (!isRemoteSnapshotId(snapshotId)) {
      throw const FormatException('Invalid remote snapshot identifier.');
    }
    final createdAt = DateTime.tryParse(_string(map, 'createdAt'));
    final expiresAt = DateTime.tryParse(_string(map, 'expiresAt'));
    if (createdAt == null ||
        expiresAt == null ||
        !expiresAt.isAfter(createdAt) ||
        expiresAt.difference(createdAt) > remoteSnapshotRetention) {
      throw const FormatException(
        'The remote snapshot retention window is not usable.',
      );
    }
    final document = RemoteSnapshotDocument(
      snapshotId: snapshotId,
      createdAt: _string(map, 'createdAt'),
      expiresAt: _string(map, 'expiresAt'),
      source: _source(map['source']),
      content: _content(map['content']),
    );
    if (_string(map, 'digest') != document.digest) {
      throw const FormatException(
        'The remote snapshot digest does not bind.',
      );
    }
    return document;
  }

  /// The snapshot identity.
  final String snapshotId;

  /// The creation time, ISO-8601 UTC.
  final String createdAt;

  /// The expiry time, ISO-8601 UTC, at most [remoteSnapshotRetention] after
  /// creation.
  final String expiresAt;

  /// The deployment, repository, selector and resolution evidence.
  final Map<String, Object?> source;

  /// The staged path/content digests.
  final RemoteStagedContent content;

  /// Whether the snapshot is still inside its retention window at [now].
  bool isEligibleAt(DateTime now) =>
      DateTime.parse(expiresAt).isAfter(now.toUtc());

  /// The digest that binds the document.
  String get digest => sha256
      .convert(utf8.encode(jsonEncode(_canonical(_body()))))
      .toString();

  Map<String, Object?> _body() => <String, Object?>{
    'schemaVersion': remoteSnapshotSchemaVersion,
    'snapshotId': snapshotId,
    'createdAt': createdAt,
    'expiresAt': expiresAt,
    'source': source,
    'content': <String, Object?>{
      'fileCount': content.fileCount,
      'totalBytes': content.totalBytes,
      'files': <String, Object?>{
        for (final entry in content.files.entries)
          entry.key: <String, Object?>{
            'sha256': entry.value.sha256,
            'byteLength': entry.value.byteLength,
          },
      },
      'directories': content.directories,
    },
  };

  /// The serialized document.
  Map<String, Object?> toJson() => <String, Object?>{
    ..._body(),
    'digest': digest,
  };

  /// The encoded document.
  String encode() => jsonEncode(toJson());

  /// Reads a snapshot document from its encoded form. The document is
  /// bounded before it is parsed.
  static RemoteSnapshotDocument decode(String encoded) {
    if (utf8.encode(encoded).length > maxRemoteSnapshotDocumentBytes) {
      throw const FormatException(
        'The remote snapshot document exceeds its byte limit.',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(encoded);
    } on FormatException {
      rethrow;
    } on Object {
      throw const FormatException(
        'The remote snapshot document is not valid JSON.',
      );
    }
    return RemoteSnapshotDocument.fromJson(decoded);
  }
}

/// The source evidence of one snapshot: provider and deployment identity,
/// repository identity, the requested selector, and the resolved commit or
/// artifact identity with its expected digest.
Map<String, Object?> _source(Object? value) {
  final map = _object(value, 'remote snapshot source');
  _knownKeys(map, const {
    'provider',
    'profile',
    'deployment',
    'deploymentVersion',
    'repository',
    'selector',
    'resolvedCommit',
    'artifact',
  }, 'remote snapshot source');
  final repository = _object(map['repository'], 'remote snapshot repository');
  _knownKeys(repository, const {'id', 'path'}, 'remote snapshot repository');
  final selector = _object(map['selector'], 'remote snapshot selector');
  if (selector.isEmpty) {
    throw const FormatException('The remote snapshot selector is empty.');
  }
  final artifact = map['artifact'];
  Map<String, Object?>? artifactMap;
  if (artifact != null) {
    artifactMap = _object(artifact, 'remote snapshot artifact');
    if (artifactMap.isEmpty) {
      throw const FormatException('The remote snapshot artifact is empty.');
    }
  }
  final resolvedCommit = map['resolvedCommit'];
  if (resolvedCommit != null &&
      (resolvedCommit is! String ||
          !RegExp(r'^[0-9a-fA-F]{40}(?:[0-9a-fA-F]{24})?$').hasMatch(
            resolvedCommit,
          ))) {
    throw const FormatException('Invalid remote snapshot commit.');
  }
  if (resolvedCommit == null && artifactMap == null) {
    throw const FormatException(
      'The remote snapshot binds neither a commit nor an artifact.',
    );
  }
  if (resolvedCommit != null && artifactMap != null) {
    throw const FormatException(
      'The remote snapshot binds both a commit and an artifact.',
    );
  }
  final provider = _string(map, 'provider');
  if (!const {'github', 'gitlab', 'bitbucket'}.contains(provider)) {
    throw const FormatException('Unknown remote snapshot provider.');
  }
  // A null deployment version is omitted, not encoded: the digest binds
  // the canonical body, so normalization must be the identity on every
  // document the encoder can produce.
  final deploymentVersion = _nullableString(map, 'deploymentVersion');
  return <String, Object?>{
    'provider': provider,
    'profile': _string(map, 'profile'),
    'deployment': _string(map, 'deployment'),
    'deploymentVersion': ?deploymentVersion,
    'repository': <String, Object?>{
      'id': _string(repository, 'id'),
      'path': _string(repository, 'path'),
    },
    'selector': selector,
    'resolvedCommit': ?resolvedCommit,
    'artifact': ?artifactMap,
  };
}

/// The staged content of one snapshot.
RemoteStagedContent _content(Object? value) {
  final map = _object(value, 'remote snapshot content');
  _knownKeys(map, const {
    'fileCount',
    'totalBytes',
    'files',
    'directories',
  }, 'remote snapshot content');
  final rawFiles = _object(map['files'], 'remote snapshot files');
  if (rawFiles.length > remoteMaxEntries) {
    throw const FormatException('The remote snapshot exceeds its entry limit.');
  }
  final files = <String, RemoteStagedFileDigest>{};
  var total = 0;
  for (final entry in rawFiles.entries) {
    _requireStagedPath(entry.key);
    final digest = _object(entry.value, 'remote snapshot file digest');
    _knownKeys(digest, const {'sha256', 'byteLength'}, 'staged file digest');
    final sha256 = _string(digest, 'sha256');
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) {
      throw const FormatException('Invalid staged file digest.');
    }
    final byteLength = _integer(digest, 'byteLength');
    if (byteLength < 0 || byteLength > remoteMaxStagedFileBytes) {
      throw const FormatException('Invalid staged file length.');
    }
    files[entry.key] = RemoteStagedFileDigest(
      sha256: sha256,
      byteLength: byteLength,
    );
    total += byteLength;
  }
  final directories = <String>[];
  for (final item in _strings(map, 'directories')) {
    _requireStagedPath(item);
    directories.add(item);
  }
  directories.sort();
  final fileCount = _integer(map, 'fileCount');
  final totalBytes = _integer(map, 'totalBytes');
  if (fileCount != files.length ||
      totalBytes != total ||
      totalBytes > remoteMaxMaterializedBytes ||
      files.length + directories.length > remoteMaxEntries) {
    throw const FormatException(
      'The remote snapshot content counts do not bind.',
    );
  }
  final directorySet = directories.toSet();
  for (final path in files.keys) {
    var ancestor = _parentPath(path);
    while (ancestor != null) {
      if (!directorySet.contains(ancestor)) {
        throw const FormatException(
          'The remote snapshot misses a staged ancestor directory.',
        );
      }
      ancestor = _parentPath(ancestor);
    }
  }
  for (final path in directories) {
    if (files.containsKey(path)) {
      throw const FormatException(
        'The remote snapshot path is both file and directory.',
      );
    }
    var ancestor = _parentPath(path);
    while (ancestor != null) {
      if (files.containsKey(ancestor)) {
        throw const FormatException(
          'The remote snapshot nests content below a file.',
        );
      }
      ancestor = _parentPath(ancestor);
    }
  }
  return RemoteStagedContent(
    files: Map<String, RemoteStagedFileDigest>.unmodifiable(files),
    directories: List<String>.unmodifiable(directories),
    totalBytes: totalBytes,
  );
}

/// The parent of a POSIX-relative staged path, or null at the root.
String? _parentPath(String path) {
  final index = path.lastIndexOf('/');
  return index < 0 ? null : path.substring(0, index);
}

/// Validates one staged relative path: forward slashes only, no empty,
/// current or parent segments, no absolute or drive form, bounded depth.
void _requireStagedPath(String path) {
  final parts = path.split('/');
  if (path.isEmpty ||
      path.startsWith('/') ||
      path.endsWith('/') ||
      path.contains(r'\') ||
      path.contains(String.fromCharCode(0)) ||
      RegExp(r'^[A-Za-z]:').hasMatch(path) ||
      parts.length > remoteMaxDepth ||
      parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
    throw const FormatException(
      'The remote snapshot contains an unsafe staged path.',
    );
  }
}

/// Recursively sorts JSON-compatible values so the document digest is
/// stable across semantically equivalent map insertion orders.
Object? _canonical(Object? value) {
  if (value is Map) {
    final keys = value.keys.toList()
      ..sort((left, right) => left.toString().compareTo(right.toString()));
    return <String, Object?>{
      for (final key in keys)
        key.toString(): _canonical(value[key]),
    };
  }
  if (value is List) {
    return <Object?>[for (final entry in value) _canonical(entry)];
  }
  return value;
}

Map<String, Object?> _object(Object? value, String label) {
  if (value is! Map) {
    throw FormatException('The $label must be an object.');
  }
  return {
    for (final entry in value.entries)
      if (entry.key is String) entry.key as String: entry.value as Object?,
  };
}

void _knownKeys(
  Map<String, Object?> map,
  Set<String> allowed,
  String label,
) {
  for (final key in map.keys) {
    if (!allowed.contains(key)) {
      throw FormatException('Unknown $label field: $key');
    }
  }
}

String _string(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value is! String || value.isEmpty) {
    throw FormatException('The $key must be a nonblank string.');
  }
  return value;
}

String? _nullableString(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value == null) return null;
  if (value is! String || value.isEmpty) {
    throw FormatException('The $key must be a nonblank string.');
  }
  return value;
}

int _integer(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value is! int) {
    throw FormatException('The $key must be an integer.');
  }
  return value;
}

List<String> _strings(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value is! List<Object?>) {
    throw FormatException('The $key must be an array.');
  }
  final items = <String>[];
  for (final item in value) {
    if (item is! String) {
      throw FormatException('The $key must contain only text values.');
    }
    items.add(item);
  }
  return items;
}
