import 'dart:convert';
import 'dart:io' show FileSystemEntityType, FileSystemException;

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;

import '../shared/bounded_json.dart';
import 'plugin_boundary.dart';
import 'plugin_target.dart';

const _maxManifestBytes = 1048576;

/// Whether a candidate directory can be validated as a plugin package.
///
/// Eligibility is decided before any validation verdict: the root must
/// exist, must be a real directory — a linked root is refused — and must
/// carry at least one target's marker. Marker checks never read file
/// content.
enum PluginPackageRootStatus {
  /// The root exists, is a real directory, and carries a target marker.
  eligible,

  /// No filesystem entry exists at the root path.
  missing,

  /// The root exists but is not a directory.
  notDirectory,

  /// The root itself is a link, even when it resolves to a directory.
  linked,

  /// The root is a real directory but carries no target's marker.
  noMarker,
}

/// Returns the [PluginPackageRootStatus] of [root].
///
/// The check is lexical and read-only: it never follows the root link
/// itself, never reads manifest content, and never looks outside [root].
PluginPackageRootStatus pluginPackageRootStatus(
  String root, {
  fslib.FileSystem fileSystem = const local.LocalFileSystem(),
}) {
  final fs = fileSystem;
  final path = fs.path.normalize(fs.directory(root).absolute.path);
  final type = fs.typeSync(path, followLinks: false);
  if (type == FileSystemEntityType.notFound) {
    return PluginPackageRootStatus.missing;
  }
  if (type == FileSystemEntityType.link) {
    return PluginPackageRootStatus.linked;
  }
  if (type != FileSystemEntityType.directory) {
    return PluginPackageRootStatus.notDirectory;
  }
  return _hasAnyMarker(fs, path)
      ? PluginPackageRootStatus.eligible
      : PluginPackageRootStatus.noMarker;
}

/// The outcome of detecting which target a package root carries.
enum PluginTargetDetectionKind {
  /// Exactly one target's marker evidence was found.
  detected,

  /// Markers for more than one target were found; the caller must refuse
  /// and require an explicit `--target`.
  ambiguous,

  /// No target's marker evidence was found; the caller must refuse and
  /// require an explicit `--target`.
  undetected,
}

/// The result of [detectPluginPackageTarget].
final class PluginTargetDetection {
  const PluginTargetDetection._(this.kind, this.target);

  /// The single detected target, or null unless [kind] is
  /// [PluginTargetDetectionKind.detected].
  final PluginTarget? target;

  /// Whether detection found one, several, or no target markers.
  final PluginTargetDetectionKind kind;
}

/// Detects the package target of an eligible root without `--target`.
///
/// A `.claude-plugin/` manifest selects `claude`; a root `plugin.json`
/// carrying the canonical portable `$schema` selects `portable`; a root
/// `plugin.json` carrying the Antigravity schema identifier selects
/// `antigravity`. Detection never guesses: zero or several candidates are
/// reported as [PluginTargetDetectionKind.undetected] or
/// [PluginTargetDetectionKind.ambiguous] so the caller can refuse with a
/// `--target` requirement.
///
/// Only a regular root `plugin.json` is read for `$schema` evidence: a
/// linked or non-file manifest contributes no evidence, so detection never
/// reads through a link that could escape the package root.
PluginTargetDetection detectPluginPackageTarget(
  String root, {
  fslib.FileSystem fileSystem = const local.LocalFileSystem(),
}) {
  final fs = fileSystem;
  final path = fs.path.normalize(fs.directory(root).absolute.path);
  final candidates = <PluginTarget>{};
  if (_hasClaudeMarker(fs, path)) {
    candidates.add(PluginTarget.claude);
  }
  final schema = _manifestSchema(fs, path, pluginMarkerFileName);
  if (schema == PluginTargetDescriptor.portable.manifestSchema) {
    candidates.add(PluginTarget.portable);
  }
  if (schema == PluginTargetDescriptor.antigravity.manifestSchema) {
    candidates.add(PluginTarget.antigravity);
  }
  final nestedSchema = _manifestSchema(
    fs,
    path,
    '.antigravity-plugin/plugin.json',
  );
  if (nestedSchema == PluginTargetDescriptor.antigravity.manifestSchema) {
    candidates.add(PluginTarget.antigravity);
  }
  if (candidates.isEmpty) {
    return const PluginTargetDetection._(
      PluginTargetDetectionKind.undetected,
      null,
    );
  }
  if (candidates.length > 1) {
    return const PluginTargetDetection._(
      PluginTargetDetectionKind.ambiguous,
      null,
    );
  }
  return PluginTargetDetection._(
    PluginTargetDetectionKind.detected,
    candidates.single,
  );
}

/// Whether [path] carries at least one target's marker.
bool _hasAnyMarker(fslib.FileSystem fs, String path) =>
    _hasClaudeMarker(fs, path) ||
    fs.typeSync(fs.path.join(path, pluginMarkerFileName), followLinks: false) !=
        FileSystemEntityType.notFound ||
    fs.typeSync(
          fs.path.join(path, '.antigravity-plugin', 'plugin.json'),
          followLinks: false,
        ) !=
        FileSystemEntityType.notFound;

/// Whether [path] carries the claude marker: a `.claude-plugin/`
/// directory or a `.claude-plugin/plugin.json` entry of any type.
bool _hasClaudeMarker(fslib.FileSystem fs, String path) {
  final claudeDir = fs.path.join(path, '.claude-plugin');
  if (fs.typeSync(claudeDir, followLinks: false) ==
      FileSystemEntityType.directory) {
    return true;
  }
  return fs.typeSync(
        fs.path.join(claudeDir, 'plugin.json'),
        followLinks: false,
      ) !=
      FileSystemEntityType.notFound;
}

/// The `$schema` string of a regular package-relative manifest, or null when
/// the manifest is absent, not a regular file, unreadable, oversized, not a
/// JSON object, or carries no string `$schema`.
String? _manifestSchema(
  fslib.FileSystem fs,
  String path,
  String relativeManifest,
) {
  final manifest = fs.path.join(path, relativeManifest);
  if (fs.typeSync(manifest, followLinks: false) != FileSystemEntityType.file) {
    return null;
  }
  final List<int> bytes;
  try {
    final file = fs.file(manifest).openSync();
    try {
      bytes = file.readSync(_maxManifestBytes + 1);
    } finally {
      file.closeSync();
    }
  } on FileSystemException {
    return null;
  }
  if (bytes.length > _maxManifestBytes) return null;
  try {
    final value = parseStrictJson(utf8.decode(bytes));
    if (value is Map && value[r'$schema'] is String) {
      return value[r'$schema'] as String;
    }
  } on FormatException {
    return null;
  }
  return null;
}
