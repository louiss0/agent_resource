import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../shared/native_links.dart';
import '../skill_files.dart';

/// Bounds for one protected source observation.
const int _maxFingerprintEntries = 20000;
const int _maxFingerprintDepth = 32;
const int _maxFingerprintBytes = 64 * 1024 * 1024;

/// The protected observation of one native occurrence path.
///
/// The observation records exactly what a transfer publishes or retires: the
/// entity type, the link form and target for exposures, and a content digest
/// for ordinary content. Two observations with equal digests describe
/// interchangeable source state.
final class TransferSourceObservation {
  const TransferSourceObservation({
    required this.path,
    required this.entityType,
    required this.fingerprint,
    this.linkKind,
    this.linkTarget,
  });

  /// The observed native path.
  final String path;

  /// The link-aware entity type: `file`, `directory`, or `link`.
  final String entityType;

  /// The stable digest of the observed content.
  final String fingerprint;

  /// The native link kind when [entityType] is `link`.
  final String? linkKind;

  /// The recorded link target when [entityType] is `link`.
  final String? linkTarget;

  bool get isLink => entityType == 'link';

  factory TransferSourceObservation.fromJson(Object? value) {
    if (value is! Map) {
      throw const FormatException('Transfer observation must be an object.');
    }
    String requiredString(String key) {
      final item = value[key];
      if (item is! String || item.isEmpty) {
        throw FormatException('Transfer observation field $key is invalid.');
      }
      return item;
    }

    return TransferSourceObservation(
      path: requiredString('path'),
      entityType: requiredString('entityType'),
      fingerprint: requiredString('fingerprint'),
      linkKind: value['linkKind'] as String?,
      linkTarget: value['linkTarget'] as String?,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'entityType': entityType,
    'fingerprint': fingerprint,
    if (linkKind != null) 'linkKind': linkKind,
    if (linkTarget != null) 'linkTarget': linkTarget,
  };
}

/// Computes protected source observations and content fingerprints.
///
/// The fingerprint covers every entry below the observed path: relative
/// path, entity type, content digest for files, and target for links. It is
/// the source-fingerprint evidence a transfer plan binds and rechecks at
/// submit time.
final class TransferFingerprint {
  const TransferFingerprint({this.fs = const local.LocalFileSystem()});

  final fslib.FileSystem fs;

  /// Observes [path] without following the final entry's link.
  ///
  /// Throws [MambaException] when the path is absent, is not a supported
  /// entity, or exceeds the observation budget.
  TransferSourceObservation observe(String path) {
    final normalized = fs.path.normalize(fs.path.absolute(path));
    final type = skillEntityType(normalized, followLinks: false, fs: fs);
    switch (type) {
      case FileSystemEntityType.file:
        return TransferSourceObservation(
          path: normalized,
          entityType: 'file',
          fingerprint: _digestTree(normalized, isRootFile: true),
        );
      case FileSystemEntityType.directory:
        return TransferSourceObservation(
          path: normalized,
          entityType: 'directory',
          fingerprint: _digestTree(normalized),
        );
      case FileSystemEntityType.link:
        final kind = _linkKind(normalized);
        final target = _linkTarget(normalized);
        return TransferSourceObservation(
          path: normalized,
          entityType: 'link',
          fingerprint: sha256
              .convert(utf8.encode('link\x00$kind\x00$target'))
              .toString(),
          linkKind: kind,
          linkTarget: target,
        );
      case FileSystemEntityType.notFound:
        throw MambaException(
          'The transfer source does not exist: $normalized',
          exitCode: 4,
        );
      case FileSystemEntityType.unixDomainSock:
      case FileSystemEntityType.pipe:
        throw MambaException(
          'The transfer source is not a transferable entity: $normalized',
          exitCode: 4,
        );
      default:
        throw MambaException(
          'The transfer source is not a transferable entity: $normalized',
          exitCode: 4,
        );
    }
  }

  /// Re-observes [path] and compares it with [expected].
  ///
  /// Returns true when the current observation matches the recorded
  /// fingerprint, entity type, and link evidence exactly.
  bool unchanged(TransferSourceObservation expected) {
    final TransferSourceObservation current;
    try {
      current = observe(expected.path);
    } on MambaException {
      return false;
    }
    return current.fingerprint == expected.fingerprint &&
        current.entityType == expected.entityType &&
        current.linkKind == expected.linkKind &&
        current.linkTarget == expected.linkTarget;
  }

  String _digestTree(String root, {bool isRootFile = false}) {
    final lines = <String>[];
    var entries = 0;
    var bytes = 0;
    void visit(String path, String relative, int depth) {
      if (depth > _maxFingerprintDepth) {
        throw MambaException(
          'The transfer source exceeds the $_maxFingerprintDepth-depth '
          'budget: $path',
          exitCode: 3,
        );
      }
      if (++entries > _maxFingerprintEntries) {
        throw MambaException(
          'The transfer source exceeds the $_maxFingerprintEntries-entry '
          'budget: $root',
          exitCode: 3,
        );
      }
      final type = skillEntityType(path, followLinks: false, fs: fs);
      switch (type) {
        case FileSystemEntityType.file:
          bytes += fs.file(path).lengthSync();
          if (bytes > _maxFingerprintBytes) {
            throw MambaException(
              'The transfer source exceeds the $_maxFingerprintBytes-byte '
              'budget: $root',
              exitCode: 3,
            );
          }
          final digest = sha256
              .convert(fs.file(path).readAsBytesSync())
              .toString();
          lines.add('file\x00$relative\x00$digest');
        case FileSystemEntityType.directory:
          lines.add('dir\x00$relative');
          final children = fs.directory(path).listSync(followLinks: false)
            ..sort((a, b) => a.path.compareTo(b.path));
          for (final child in children) {
            visit(
              child.path,
              relative.isEmpty
                  ? fs.path.basename(child.path)
                  : '$relative/${fs.path.basename(child.path)}',
              depth + 1,
            );
          }
        case FileSystemEntityType.link:
          lines.add(
            'link\x00$relative\x00${_linkKind(path)}\x00${_linkTarget(path)}',
          );
        case FileSystemEntityType.notFound:
          throw MambaException(
            'The transfer source changed during observation: $path',
            exitCode: 3,
          );
        case FileSystemEntityType.unixDomainSock:
        case FileSystemEntityType.pipe:
          throw MambaException(
            'The transfer source contains an unsupported entity: $path',
            exitCode: 4,
          );
        default:
          throw MambaException(
            'The transfer source contains an unsupported entity: $path',
            exitCode: 4,
          );
      }
    }

    if (isRootFile) {
      visit(root, '', 0);
    } else {
      lines.add('dir\x00');
      final children = fs.directory(root).listSync(followLinks: false)
        ..sort((a, b) => a.path.compareTo(b.path));
      for (final child in children) {
        visit(child.path, fs.path.basename(child.path), 1);
      }
    }
    lines.sort();
    return sha256.convert(utf8.encode(lines.join('\n'))).toString();
  }

  String _linkKind(String path) {
    if (fs is! local.LocalFileSystem) {
      // Memory filesystems have no platform reparse evidence; the portable
      // spelling keeps observation and verification symmetric.
      return 'posix-directory-symlink';
    }
    return const NativeLinkService().inspectKind(path);
  }

  String _linkTarget(String path) {
    try {
      return fs.link(path).targetSync();
    } on FileSystemException catch (error) {
      throw MambaException(
        'Could not read the transfer link target $path: ${error.message}',
        exitCode: 4,
      );
    }
  }
}
