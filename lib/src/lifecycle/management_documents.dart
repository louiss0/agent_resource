import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../shared/native_links.dart';
import '../shared/bounded_json.dart';

/// The schema version every management document carries.
const managementSchemaVersion = 1;

/// The byte cap one management document may never exceed.
const maxManagementDocumentBytes = 8 * 1024 * 1024;

/// The depth budget a management document parse accepts.
const maxManagementDepth = 32;

/// The node budget a management document parse accepts.
const maxManagementNodes = 100000;

/// The aggregate byte budget one coordinated mutation may read and write.
const maxManagementAggregateBytes = 64 * 1024 * 1024;

/// The zone key under which a coordinated mutation installs its per-transaction
/// metadata budget.
///
/// The key lives beside the charging primitive so every store module charges
/// the exact budget the engine installs; splitting them would silently
/// disable the 64 MiB aggregate enforcement inside coordinated mutations.
final metadataBudgetZone = Object();

/// The mutable per-transaction management metadata budget.
final class MetadataBudget {
  var bytes = 0;
}

/// Charges [count] management metadata bytes against the budget installed in
/// [zone], refusing the mutation once the aggregate budget is exceeded.
void chargeManagementBytes(int count, Zone? zone) {
  final budget = zone?[metadataBudgetZone];
  if (budget is! MetadataBudget) return;
  budget.bytes += count;
  if (budget.bytes > maxManagementAggregateBytes) {
    throw MambaException(
      'Management metadata exceeds the 64 MiB per-transaction budget.',
      exitCode: 3,
    );
  }
}

/// The narrow filesystem seam every lifecycle management operation flows
/// through. Deterministic failure tests subclass this seam to inject failures
/// at exact moments of a transaction; the default implementation performs
/// only local filesystem operations.
class LifecycleIO {
  const new({this.fs = const local.LocalFileSystem()});

  final fslib.FileSystem fs;

  void before(String operation, String path) {}

  FileSystemEntityType type(String path, {required bool followLinks}) =>
      fs.typeSync(path, followLinks: followLinks);

  List<FileSystemEntity> list(String path) =>
      fs.directory(path).listSync(followLinks: false);

  List<int> read(String path, int maxBytes) {
    before('read', path);
    final file = fs.file(path).openSync();
    try {
      return file.readSync(maxBytes + 1);
    } finally {
      file.closeSync();
    }
  }

  void createDirectory(String path) {
    before('createDirectory', path);
    fs.directory(path).createSync(recursive: true);
  }

  void copyFile(String source, String destination) {
    before('copy', source);
    fs.file(source).copySync(destination);
  }

  void rename(String source, String destination) {
    before('rename', source);
    final type = this.type(source, followLinks: false);
    switch (type) {
      case FileSystemEntityType.file:
        fs.file(source).renameSync(destination);
      case FileSystemEntityType.directory:
        fs.directory(source).renameSync(destination);
      case FileSystemEntityType.link:
        fs.link(source).renameSync(destination);
      default:
        throw FileSystemException('Cannot rename unsupported entry', source);
    }
  }

  void delete(String path) {
    before('delete', path);
    final type = this.type(path, followLinks: false);
    switch (type) {
      case FileSystemEntityType.file:
        fs.file(path).deleteSync();
      case FileSystemEntityType.directory:
        fs.directory(path).deleteSync(recursive: true);
      case FileSystemEntityType.link:
        fs.link(path).deleteSync();
      default:
        throw FileSystemException('Cannot delete unsupported entry', path);
    }
  }

  void deleteEmptyDirectory(String path) {
    before('deleteEmptyDirectory', path);
    fs.directory(path).deleteSync();
  }

  void write(String path, List<int> bytes) {
    before('write', path);
    fs.file(path).writeAsBytesSync(bytes, flush: true);
  }

  String linkKind(String path) => const NativeLinkService().inspectKind(path);

  String readLink(String path) => const NativeLinkService().readTarget(path);

  void createLink(String path, String target) {
    before('createLink', path);
    const NativeLinkService().createDirectoryLink(path, target);
  }
}

final _random = Random.secure();

/// The management-document primitives shared by the lifecycle ledger store,
/// the transaction journal and the engine facade.
///
/// Every write is bounded by the 8 MiB document cap and charged against the
/// per-transaction metadata budget. [write] publishes atomically through a
/// temporary file and a rename; [writeProtectedDocument] deliberately writes
/// in place because conversion evidence phases replace the same document.
///
/// The primitives perform no serialization of their own: every caller must
/// run inside the engine's coordinated mutation zone so concurrent writes
/// cannot interleave.
final class ManagementDocuments {
  const ManagementDocuments(this.io);

  final LifecycleIO io;

  /// A new random identifier with one wire prefix, e.g. `tmp_<32 hex>`.
  static String newId(String prefix) {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    return '${prefix}_${bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()}';
  }

  /// Reads one bounded management JSON document.
  ///
  /// The read is capped at the 8 MiB document budget and parsed with the
  /// bounded parser so hostile or corrupt input cannot exhaust memory.
  Object? read(String path) {
    final bytes = io.read(path, maxManagementDocumentBytes);
    chargeManagementBytes(bytes.length, Zone.current);
    if (bytes.length > maxManagementDocumentBytes) {
      throw MambaException(
        'Management document exceeds 8 MiB: $path',
        exitCode: 3,
      );
    }
    try {
      return BoundedJsonParser(utf8.decode(bytes, allowMalformed: false))
          .parse();
    } on FormatException catch (error) {
      throw MambaException(
        'Invalid management document $path: ${error.message}',
        exitCode: 4,
      );
    }
  }

  /// Writes one management JSON document atomically.
  ///
  /// The document is flushed to a unique temporary sibling and renamed over
  /// the destination, so a crash never leaves a half-written document behind.
  void write(String path, Object? value) {
    final bytes = utf8.encode(jsonEncode(value));
    // The charge/cap ordering is compatibility-sensitive: this atomic write
    // has historically charged the attempted metadata bytes before rejecting
    // an oversized document, while writeProtectedDocument checks the cap
    // first. Do not unify the order without an explicit failure-precedence
    // migration because near-budget oversized writes can otherwise fail with
    // a different error.
    chargeManagementBytes(bytes.length, Zone.current);
    if (bytes.length > maxManagementDocumentBytes) {
      throw MambaException('Management update exceeds 8 MiB.', exitCode: 3);
    }
    io.createDirectory(io.fs.path.dirname(path));
    protectDirectory(io.fs.path.dirname(path));
    final temporary = '$path.${newId('tmp')}.tmp';
    requireAbsent(temporary);
    io.write(temporary, bytes);
    io.rename(temporary, path);
  }

  /// Writes one protected management document in place.
  ///
  /// The directory is private and the bounded document is flushed by the IO
  /// seam. Conversion phase changes replace the same document, so this method
  /// deliberately does not depend on platform-specific rename-overwrite
  /// behavior.
  void writeProtectedDocument(String path, List<int> bytes) {
    if (bytes.length > maxManagementDocumentBytes) {
      throw MambaException('Management update exceeds 8 MiB.', exitCode: 3);
    }
    chargeManagementBytes(bytes.length, Zone.current);
    final directory = io.fs.path.dirname(path);
    io.createDirectory(directory);
    protectDirectory(directory);
    io.write(path, bytes);
  }

  /// Makes one management directory private.
  ///
  /// On a non-local file system the permission hardening is a no-op so tests
  /// can drive the machinery in memory; the directory validation still runs.
  void protectDirectory(String path) {
    if (io.type(path, followLinks: false) == FileSystemEntityType.notFound) {
      io.createDirectory(path);
    }
    if (io.type(path, followLinks: false) != FileSystemEntityType.directory) {
      throw MambaException(
        'Private storage is not a directory: $path',
        exitCode: 4,
      );
    }
    if (io.fs is! local.LocalFileSystem) return;
    if (Platform.isWindows) {
      final username = Platform.environment['USERNAME'];
      if (username == null || username.trim().isEmpty) {
        throw MambaException(
          'Cannot verify the Windows owner for private management storage.',
          exitCode: 4,
        );
      }
      final restricted = Process.runSync('icacls', [
        path,
        '/inheritance:r',
        '/grant:r',
        '$username:(OI)(CI)F',
        'SYSTEM:(OI)(CI)F',
        'Administrators:(OI)(CI)F',
      ]);
      if (restricted.exitCode != 0) {
        throw MambaException(
          'Could not restrict Windows management storage ACLs: $path',
          exitCode: 4,
        );
      }
      final verification = Process.runSync('icacls', [path]);
      final acl = '${verification.stdout}'.toLowerCase();
      final broadGrants = ['everyone', 'authenticated users', 'builtin\\users'];
      if (verification.exitCode != 0 ||
          !acl.contains(username.toLowerCase()) ||
          broadGrants.any(acl.contains)) {
        throw MambaException(
          'Windows management storage privacy could not be verified: $path',
          exitCode: 4,
        );
      }
      return;
    }
    final result = Process.runSync('chmod', ['700', path]);
    if (result.exitCode != 0) {
      throw MambaException(
        'Could not make management storage private: $path',
        exitCode: 4,
      );
    }
    final mode = FileStat.statSync(path).mode;
    if (mode & 0x3F != 0) {
      throw MambaException(
        'Management storage is not private: $path',
        exitCode: 4,
      );
    }
  }

  /// Refuses to occupy an already occupied destination.
  void requireAbsent(String path) {
    if (io.type(path, followLinks: false) != FileSystemEntityType.notFound) {
      throw MambaException('The destination is occupied: $path', exitCode: 4);
    }
  }
}
