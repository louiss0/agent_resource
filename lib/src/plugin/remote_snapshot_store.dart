import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:logsmith/logsmith.dart';
import 'package:mamba/mamba.dart';

import '../authoring/instruction_draft_privacy.dart';
import '../diagnostics/app_diagnostics.dart';
import '../lifecycle/lifecycle_context.dart';
import '../lifecycle/management_documents.dart';
import 'remote_contract.dart';
import 'remote_snapshot_document.dart';

/// The guard that establishes the protected storage of a snapshot.
///
/// The guard mutates permissions; it is only used by operations that write.
typedef RemoteSnapshotPrivacyGuard = void Function(String path);

/// The verifier that confirms the protected storage of a snapshot.
///
/// The verifier is read-only: it inspects existing permissions and never
/// restricts, creates or replaces anything.
typedef RemoteSnapshotPrivacyVerifier = void Function(String path);

/// The factory of one opaque snapshot identity.
typedef RemoteSnapshotIdFactory = String Function();

/// The published result of one remote snapshot.
final class RemoteSnapshotPublication {
  const RemoteSnapshotPublication({
    required this.snapshotId,
    required this.document,
    required this.directory,
    required this.payloadDirectory,
  });

  /// The snapshot identity.
  final String snapshotId;

  /// The validated, digest-bound manifest.
  final RemoteSnapshotDocument document;

  /// The private snapshot directory.
  final String directory;

  /// The private staged payload root inside [directory].
  final String payloadDirectory;
}

/// One eligible remote snapshot read back from private storage.
final class RemoteSnapshotRead {
  const RemoteSnapshotRead({
    required this.document,
    required this.directory,
    required this.payloadDirectory,
  });

  /// The validated, digest-bound manifest.
  final RemoteSnapshotDocument document;

  /// The private snapshot directory.
  final String directory;

  /// The private staged payload root.
  final String payloadDirectory;
}

/// One entry the expiry cleanup could not remove.
final class RemoteSnapshotCleanupFailure {
  const RemoteSnapshotCleanupFailure({
    required this.entry,
    required this.reason,
  });

  /// The snapshot identifier or storage entry that failed.
  final String entry;

  /// Why the entry was retained.
  final String reason;
}

/// The outcome of one expiry cleanup pass.
final class RemoteSnapshotCleanupReport {
  const RemoteSnapshotCleanupReport({
    required this.removed,
    required this.failures,
  });

  /// Snapshot identifiers removed because their retention window ended.
  final List<String> removed;

  /// Entries retained because cleanup could not verify or remove them.
  final List<RemoteSnapshotCleanupFailure> failures;
}

/// The private, expiring snapshot store of the remote import contract.
///
/// Snapshots live under `<stateRoot>/plugin-remote-snapshots/<id>` with a
/// digest-bound `snapshot.json` manifest and a `payload/` tree. Every write
/// establishes protected storage first; every read confirms privacy,
/// re-validates the manifest digest, refuses expired snapshots and — when
/// asked — re-verifies every staged byte against the manifest. Cleanup
/// removes only snapshots whose manifests prove expiry and reports every
/// failure instead of throwing.
interface class RemoteSnapshotStore {
  factory RemoteSnapshotStore({
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    LifecycleIO? io,
    RemoteSnapshotPrivacyGuard? privacy,
    RemoteSnapshotPrivacyVerifier? verifier,
    RemoteSnapshotIdFactory? newSnapshotId,
    DateTime Function()? clock,
    AppDiagnostics? log,
  }) {
    final resolvedIo = io ?? LifecycleIO(fs: fileSystem);
    final documents = ManagementDocuments(resolvedIo);
    return RemoteSnapshotStore._(
      fileSystem,
      resolvedIo,
      documents,
      // ManagementDocuments.protectDirectory validates the directory and
      // applies the platform privacy hardening; on a non-local filesystem
      // the permission step is a no-op so memory-filesystem tests can drive
      // the machinery with their own verifier.
      privacy ?? documents.protectDirectory,
      verifier ?? (path) => verifyPrivateDirectory(fileSystem, path),
      newSnapshotId ?? (() => ManagementDocuments.newId('prs')),
      clock ?? DateTime.now,
      log,
    );
  }

  RemoteSnapshotStore._(
    this._fileSystem,
    this._io,
    this._documents,
    this._privacy,
    this._verifier,
    this._newSnapshotId,
    this._clock,
    this._log,
  );

  final fslib.FileSystem _fileSystem;
  final LifecycleIO _io;
  final ManagementDocuments _documents;
  final RemoteSnapshotPrivacyGuard _privacy;
  final RemoteSnapshotPrivacyVerifier _verifier;
  final RemoteSnapshotIdFactory _newSnapshotId;
  final DateTime Function() _clock;
  final AppDiagnostics? _log;

  /// The snapshot storage directory of one resolved state root.
  String snapshotsDirectory(LifecycleContext context) =>
      _fileSystem.path.join(context.stateRoot(), remoteSnapshotDirectoryName);

  /// Publishes one reviewed snapshot.
  ///
  /// Exactly one payload form is accepted: a staged [payloadDirectory] tree
  /// with its precomputed [content], or a single staged file named by
  /// [payloadFileName] at [payloadFilePath] whose digest is already in
  /// [content]. Every staged byte is re-hashed while it is copied, so the
  /// manifest binds exactly the bytes private storage retains. Any refusal
  /// or failure leaves no usable snapshot behind.
  Future<RemoteSnapshotPublication> publish(
    LifecycleContext context, {
    required Map<String, Object?> source,
    required RemoteStagedContent content,
    String? payloadDirectory,
    String? payloadFilePath,
    String? payloadFileName,
    DateTime? now,
  }) async {
    final started = Stopwatch()..start();
    final hasTree = payloadDirectory != null;
    final hasFile = payloadFilePath != null || payloadFileName != null;
    if (hasTree == hasFile) {
      throw MambaException(
        'A remote snapshot publish requires exactly one payload form.',
        exitCode: 4,
      );
    }
    if (hasFile &&
        (payloadFilePath == null ||
            payloadFileName == null ||
            content.files.length != 1 ||
            !content.files.containsKey(payloadFileName) ||
            content.directories.isNotEmpty)) {
      throw MambaException(
        'A single-file remote snapshot must bind exactly its file.',
        exitCode: 4,
      );
    }
    final root = snapshotsDirectory(context);
    _requireUnlinkedAncestors(root);
    final snapshotId = _newSnapshotId();
    if (!isRemoteSnapshotId(snapshotId)) {
      throw MambaException(
        'The snapshot identity factory produced an invalid identifier.',
        exitCode: 6,
      );
    }
    final directory = _fileSystem.path.join(root, snapshotId);
    final payloadRoot = _fileSystem.path.join(directory, 'payload');
    _documents.requireAbsent(directory);
    final createdAt = (now ?? _clock()).toUtc();
    final document = _validatedDocument(
      snapshotId: snapshotId,
      createdAt: createdAt,
      source: source,
      content: content,
    );
    try {
      _protectDirectory(root);
      _io.createDirectory(directory);
      _protectDirectory(directory);
      _io.createDirectory(payloadRoot);
      _protectDirectory(payloadRoot);
      if (hasTree) {
        _copyTree(payloadDirectory, payloadRoot, content);
      } else {
        _copyFile(
          payloadFilePath!,
          _fileSystem.path.joinAll([
            payloadRoot,
            ...payloadFileName!.split('/'),
          ]),
          content.files[payloadFileName]!,
        );
      }
      _writeManifest(directory, document);
    } on Exception {
      _log?.warning(
        'remote snapshot cleanup pending',
        attrs: {
          'event': 'remote.snapshot.cleanup_failed',
          'snapshot_id': snapshotId,
          'failure_category': 'cleanup_pending',
        },
      );
      // A failed publish never leaves a usable snapshot: the manifest is
      // the commit point and it is written last.
      try {
        if (_io.type(directory, followLinks: false) !=
            FileSystemEntityType.notFound) {
          _io.delete(directory);
        }
      } on Exception {
        // The partial directory is retained evidence; the publish failure
        // is what the caller sees.
      }
      rethrow;
    }
    _log?.debug(
      'remote snapshot cleaned up',
      attrs: {
        'event': 'remote.snapshot.cleanup_completed',
        'snapshot_id': snapshotId,
        'duration_ms': started.elapsedMilliseconds,
      },
    );
    _log?.trace(
      'remote snapshot persisted',
      attrs: {
        'event': 'remote.snapshot.persisted',
        'snapshot_id': snapshotId,
        'bytes': content.totalBytes,
        'files': content.files.length,
        'duration_ms': started.elapsedMilliseconds,
      },
    );
    return RemoteSnapshotPublication(
      snapshotId: snapshotId,
      document: document,
      directory: directory,
      payloadDirectory: payloadRoot,
    );
  }

  /// Reads one eligible snapshot.
  ///
  /// The read is fail-closed: the identifier must be well-formed, the
  /// directory must be private, the manifest must decode with a binding
  /// digest, the snapshot must be inside its retention window, and — when
  /// [verifyDigests] is set — every staged byte must hash to the manifest
  /// digest. An expired snapshot is refused, never served.
  Future<RemoteSnapshotRead> read(
    LifecycleContext context,
    String snapshotId, {
    DateTime? now,
    bool verifyDigests = true,
  }) async {
    if (!isRemoteSnapshotId(snapshotId)) {
      throw MambaException('Invalid remote snapshot identifier.', exitCode: 4);
    }
    final root = snapshotsDirectory(context);
    final directory = _fileSystem.path.join(root, snapshotId);
    _requireUnlinkedAncestors(directory);
    final directoryType = _io.type(directory, followLinks: false);
    if (directoryType == FileSystemEntityType.notFound) {
      throw MambaException(
        'No remote snapshot exists for $snapshotId.',
        exitCode: 4,
      );
    }
    if (directoryType != FileSystemEntityType.directory) {
      throw MambaException(
        'The remote snapshot path is not a directory; a substituted '
        'snapshot is refused: $directory',
        exitCode: 6,
      );
    }
    _verifier(directory);
    final manifestPath = _fileSystem.path.join(directory, 'snapshot.json');
    final document = _readManifestDocument(manifestPath, snapshotId);
    if (!document.isEligibleAt(now ?? _clock())) {
      throw MambaException(
        'The remote snapshot $snapshotId has expired.',
        exitCode: 4,
      );
    }
    final payloadRoot = _fileSystem.path.join(directory, 'payload');
    if (_io.type(payloadRoot, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw MambaException(
        'The remote snapshot payload is missing: $payloadRoot',
        exitCode: 6,
      );
    }
    if (verifyDigests) {
      _verifyPayload(payloadRoot, document.content);
    }
    _log?.trace(
      'remote snapshot reused',
      attrs: {
        'event': 'remote.snapshot.reused',
        'snapshot_id': snapshotId,
        'bytes': document.content.totalBytes,
        'files': document.content.files.length,
        'digests_verified': verifyDigests,
      },
    );
    return RemoteSnapshotRead(
      document: document,
      directory: directory,
      payloadDirectory: payloadRoot,
    );
  }

  /// The identifiers of the snapshot directories currently stored.
  ///
  /// The listing is read-only: it confirms the container privacy without
  /// changing anything. Entries that are not well-formed snapshot
  /// directories are not reported.
  Future<List<String>> list(LifecycleContext context) async {
    final root = snapshotsDirectory(context);
    _requireUnlinkedAncestors(root);
    if (_io.type(root, followLinks: false) == FileSystemEntityType.notFound) {
      return const <String>[];
    }
    if (_io.type(root, followLinks: false) != FileSystemEntityType.directory) {
      throw MambaException(
        'The remote snapshot storage is not a directory: $root',
        exitCode: 4,
      );
    }
    _verifier(root);
    final ids = <String>[];
    for (final entity in _io.list(root)) {
      final name = _fileSystem.path.basename(entity.path);
      if (isRemoteSnapshotId(name) &&
          _io.type(entity.path, followLinks: false) ==
              FileSystemEntityType.directory) {
        ids.add(name);
      }
    }
    ids.sort();
    return List<String>.unmodifiable(ids);
  }

  /// Removes one snapshot whose content was consumed.
  ///
  /// The removal is fail-closed like [read]: the identifier must be
  /// well-formed, the path must be a real private directory, and its
  /// manifest must decode and bind the identity before anything is deleted
  /// — an entry that cannot prove it is the named snapshot is retained.
  /// A missing snapshot is a no-op because it is already cleaned.
  Future<void> remove(LifecycleContext context, String snapshotId) async {
    if (!isRemoteSnapshotId(snapshotId)) {
      throw MambaException('Invalid remote snapshot identifier.', exitCode: 4);
    }
    final root = snapshotsDirectory(context);
    final directory = _fileSystem.path.join(root, snapshotId);
    _requireUnlinkedAncestors(directory);
    final type = _io.type(directory, followLinks: false);
    if (type == FileSystemEntityType.notFound) return;
    if (type != FileSystemEntityType.directory) {
      throw MambaException(
        'The remote snapshot path is not a directory; a substituted '
        'snapshot is refused: $directory',
        exitCode: 6,
      );
    }
    _verifier(directory);
    _readManifest(directory, snapshotId);
    _io.delete(directory);
    _log?.debug(
      'remote snapshot removed',
      attrs: {'event': 'remote.snapshot.removed', 'snapshot_id': snapshotId},
    );
  }

  /// Removes every snapshot whose manifest proves its retention window
  /// ended.
  ///
  /// Cleanup never throws: every entry it cannot verify or remove is
  /// reported as a failure and retained. An entry whose manifest is missing
  /// or corrupt cannot prove expiry, so it is retained and reported rather
  /// than deleted blind.
  Future<RemoteSnapshotCleanupReport> cleanupExpired(
    LifecycleContext context, {
    DateTime? now,
  }) async {
    final removed = <String>[];
    final failures = <RemoteSnapshotCleanupFailure>[];
    final root = snapshotsDirectory(context);
    try {
      _requireUnlinkedAncestors(root);
      if (_io.type(root, followLinks: false) == FileSystemEntityType.notFound) {
        return RemoteSnapshotCleanupReport(
          removed: List.unmodifiable(removed),
          failures: List.unmodifiable(failures),
        );
      }
      if (_io.type(root, followLinks: false) !=
          FileSystemEntityType.directory) {
        failures.add(
          RemoteSnapshotCleanupFailure(
            entry: root,
            reason: 'The remote snapshot storage is not a directory.',
          ),
        );
        return RemoteSnapshotCleanupReport(
          removed: List.unmodifiable(removed),
          failures: List.unmodifiable(failures),
        );
      }
      _verifier(root);
      for (final entity in _io.list(root)) {
        final name = _fileSystem.path.basename(entity.path);
        if (!isRemoteSnapshotId(name)) continue;
        if (_io.type(entity.path, followLinks: false) !=
            FileSystemEntityType.directory) {
          failures.add(
            RemoteSnapshotCleanupFailure(
              entry: name,
              reason: 'The snapshot entry is not a directory.',
            ),
          );
          continue;
        }
        try {
          final document = _readManifest(entity.path, name);
          if (document.isEligibleAt(now ?? _clock())) continue;
        } on MambaException catch (error) {
          failures.add(
            RemoteSnapshotCleanupFailure(entry: name, reason: error.message),
          );
          continue;
        } on Exception catch (error) {
          failures.add(
            RemoteSnapshotCleanupFailure(
              entry: name,
              reason: 'The snapshot manifest could not be read: $error',
            ),
          );
          continue;
        }
        try {
          _io.delete(entity.path);
          removed.add(name);
        } on Exception catch (error) {
          failures.add(
            RemoteSnapshotCleanupFailure(
              entry: name,
              reason: 'The expired snapshot could not be removed: $error',
            ),
          );
        }
      }
    } on Exception catch (error) {
      failures.add(
        RemoteSnapshotCleanupFailure(
          entry: remoteSnapshotDirectoryName,
          reason: '$error',
        ),
      );
    }
    return RemoteSnapshotCleanupReport(
      removed: List.unmodifiable(removed),
      failures: List.unmodifiable(failures),
    );
  }

  // ---------------------------------------------------------------------
  // Publish internals
  // ---------------------------------------------------------------------

  RemoteSnapshotDocument _validatedDocument({
    required String snapshotId,
    required DateTime createdAt,
    required Map<String, Object?> source,
    required RemoteStagedContent content,
  }) {
    final draft = RemoteSnapshotDocument(
      snapshotId: snapshotId,
      createdAt: createdAt.toIso8601String(),
      expiresAt: createdAt.add(remoteSnapshotRetention).toIso8601String(),
      source: Map<String, Object?>.unmodifiable(source),
      content: content,
    );
    // The public constructor is permissive; routing the document through
    // the validating decoder binds every contract invariant before it is
    // ever written.
    return RemoteSnapshotDocument.fromJson(draft.toJson());
  }

  void _writeManifest(String directory, RemoteSnapshotDocument document) {
    final encoded = document.encode();
    if (utf8.encode(encoded).length > maxRemoteSnapshotDocumentBytes) {
      throw MambaException(
        'The remote snapshot manifest exceeds its byte limit.',
        exitCode: 3,
      );
    }
    _documents.writeProtectedDocument(
      _fileSystem.path.join(directory, 'snapshot.json'),
      utf8.encode(encoded),
    );
  }

  /// Copies the staged tree while re-hashing every byte against the
  /// manifest content.
  void _copyTree(
    String source,
    String destination,
    RemoteStagedContent content,
  ) {
    final sourceType = _io.type(source, followLinks: false);
    if (sourceType != FileSystemEntityType.directory) {
      throw MambaException(
        'The remote payload source is not a directory: $source',
        exitCode: 4,
      );
    }
    for (final directory in content.directories) {
      _io.createDirectory(
        _fileSystem.path.joinAll([destination, ...directory.split('/')]),
      );
    }
    for (final entry in content.files.entries) {
      final segments = entry.key.split('/');
      final sourcePath = _fileSystem.path.joinAll([source, ...segments]);
      final stagedPath = _fileSystem.path.joinAll([destination, ...segments]);
      _copyFile(sourcePath, stagedPath, entry.value);
    }
  }

  /// Copies one staged file, verifying its digest and length while the
  /// bytes move.
  void _copyFile(
    String source,
    String destination,
    RemoteStagedFileDigest expected,
  ) {
    if (_io.type(source, followLinks: false) != FileSystemEntityType.file) {
      throw MambaException(
        'A staged snapshot source is not a regular file: $source',
        exitCode: 4,
      );
    }
    final length = _fileSystem.file(source).lengthSync();
    if (length != expected.byteLength || length > remoteMaxStagedFileBytes) {
      throw MambaException(
        'A staged snapshot file does not match its manifest length.',
        exitCode: 6,
      );
    }
    // io.read returns at most maxBytes + 1 bytes, so a file that grew
    // between the length check and the read is detected, never truncated.
    final bytes = _io.read(source, expected.byteLength);
    if (bytes.length != expected.byteLength) {
      throw MambaException(
        'A staged snapshot file changed while it was read.',
        exitCode: 6,
      );
    }
    final digest = sha256.convert(bytes).toString();
    if (digest != expected.sha256) {
      throw MambaException(
        'A staged snapshot file does not match its manifest digest.',
        exitCode: 6,
      );
    }
    _io.createDirectory(_fileSystem.path.dirname(destination));
    _io.write(destination, bytes);
  }

  /// Re-verifies the staged payload against the manifest: every listed
  /// file exists with its exact bytes, every listed directory exists, and
  /// no unlisted entry is present.
  void _verifyPayload(String payloadRoot, RemoteStagedContent content) {
    final actualFiles = <String>{};
    final actualDirectories = <String>{};
    void walk(String directory, String relative, int depth) {
      if (depth > remoteMaxDepth) {
        throw MambaException(
          'The remote snapshot payload exceeds its depth limit.',
          exitCode: 6,
        );
      }
      for (final entity in _io.list(directory)) {
        final name = _fileSystem.path.basename(entity.path);
        final childRelative = relative.isEmpty ? name : '$relative/$name';
        final type = _io.type(entity.path, followLinks: false);
        if (type == FileSystemEntityType.directory) {
          actualDirectories.add(childRelative);
          walk(entity.path, childRelative, depth + 1);
        } else if (type == FileSystemEntityType.file) {
          actualFiles.add(childRelative);
        } else {
          throw MambaException(
            'The remote snapshot payload contains an unsupported entry: '
            '$childRelative',
            exitCode: 6,
          );
        }
      }
    }

    walk(payloadRoot, '', 0);
    final expectedFiles = content.files.keys.toSet();
    final expectedDirectories = content.directories.toSet();
    if (actualFiles.length != expectedFiles.length ||
        !actualFiles.containsAll(expectedFiles)) {
      throw MambaException(
        'The remote snapshot payload files do not match the manifest.',
        exitCode: 6,
      );
    }
    if (actualDirectories.length != expectedDirectories.length ||
        !actualDirectories.containsAll(expectedDirectories)) {
      throw MambaException(
        'The remote snapshot payload directories do not match the manifest.',
        exitCode: 6,
      );
    }
    for (final entry in content.files.entries) {
      final path = _fileSystem.path.joinAll([
        payloadRoot,
        ...entry.key.split('/'),
      ]);
      final length = _fileSystem.file(path).lengthSync();
      if (length != entry.value.byteLength) {
        throw MambaException(
          'The remote snapshot file length does not match the manifest.',
          exitCode: 6,
        );
      }
      final bytes = _io.read(path, entry.value.byteLength);
      if (bytes.length != entry.value.byteLength ||
          sha256.convert(bytes).toString() != entry.value.sha256) {
        throw MambaException(
          'The remote snapshot file digest does not match the manifest.',
          exitCode: 6,
        );
      }
    }
  }

  /// Reads and validates one snapshot manifest for cleanup decisions.
  RemoteSnapshotDocument _readManifest(String directory, String snapshotId) =>
      _readManifestDocument(
        _fileSystem.path.join(directory, 'snapshot.json'),
        snapshotId,
      );

  /// Reads, decodes, and identity-checks one snapshot manifest: it must be
  /// a regular file within the byte limit, valid UTF-8 JSON, and bound to
  /// [snapshotId].
  RemoteSnapshotDocument _readManifestDocument(
    String manifestPath,
    String snapshotId,
  ) {
    final manifestType = _io.type(manifestPath, followLinks: false);
    if (manifestType == FileSystemEntityType.notFound) {
      throw MambaException(
        'The remote snapshot $snapshotId has no manifest.',
        exitCode: 6,
      );
    }
    if (manifestType != FileSystemEntityType.file) {
      throw MambaException(
        'The remote snapshot manifest is not a regular file: $manifestPath',
        exitCode: 6,
      );
    }
    final bytes = _io.read(manifestPath, maxRemoteSnapshotDocumentBytes);
    if (bytes.length > maxRemoteSnapshotDocumentBytes) {
      throw MambaException(
        'The remote snapshot manifest exceeds its byte limit.',
        exitCode: 6,
      );
    }
    final String encoded;
    try {
      encoded = utf8.decode(bytes, allowMalformed: false);
    } on FormatException {
      throw MambaException(
        'The remote snapshot manifest is not valid UTF-8.',
        exitCode: 6,
      );
    }
    final RemoteSnapshotDocument document;
    try {
      document = RemoteSnapshotDocument.decode(encoded);
    } on FormatException catch (error) {
      throw MambaException(
        'The remote snapshot manifest is not readable: ${error.message}',
        exitCode: 6,
      );
    }
    if (document.snapshotId != snapshotId) {
      throw MambaException(
        'The remote snapshot manifest binds a different identity.',
        exitCode: 6,
      );
    }
    return document;
  }

  // ---------------------------------------------------------------------
  // Privacy and path internals
  // ---------------------------------------------------------------------

  void _protectDirectory(String path) {
    final type = _io.type(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      _io.createDirectory(path);
    } else if (type != FileSystemEntityType.directory) {
      throw MambaException(
        'The private snapshot storage is not a directory: $path',
        exitCode: 4,
      );
    }
    _privacy(path);
    if (_io.type(path, followLinks: false) != FileSystemEntityType.directory) {
      throw MambaException(
        'The private snapshot storage is not a directory: $path',
        exitCode: 4,
      );
    }
  }

  /// Refuses a path whose ancestors contain a link.
  void _requireUnlinkedAncestors(String path) {
    final normalized = _fileSystem.path.normalize(path);
    var current = normalized;
    while (true) {
      if (_io.type(current, followLinks: false) == FileSystemEntityType.link) {
        throw MambaException(
          'The private snapshot storage path contains a link: $current',
          exitCode: 4,
        );
      }
      final parent = _fileSystem.path.dirname(current);
      if (parent.isEmpty || _fileSystem.path.equals(parent, current)) break;
      current = parent;
    }
  }
}
