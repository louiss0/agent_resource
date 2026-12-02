import 'dart:io';

import 'package:file/file.dart' as fslib;
import 'package:path/path.dart' as p;

/// The root marker entry of a Portable Plugin package.
const pluginMarkerFileName = 'plugin.json';

/// Whether [directory] carries a Portable Plugin marker.
///
/// Boundary detection needs only the marker: any `plugin.json` entry counts,
/// whether it is a regular file, a directory or a link, and it is never read
/// or parsed. An invalid or unsupported manifest is still a boundary, so
/// standalone discovery never descends through it to find installable
/// internals.
bool hasPluginMarker(String directory, {required fslib.FileSystem fileSystem}) {
  return fileSystem.typeSync(
        fileSystem.path.join(directory, pluginMarkerFileName),
        followLinks: false,
      ) !=
      FileSystemEntityType.notFound;
}

/// The Pack-relative Plugin root that encloses [relativePath], or null.
///
/// [relativePath] is a safe Pack-relative path (`.` is the Pack source root)
/// below [sourceRoot]. A path encloses itself: a Plugin root is inside its own
/// boundary. A declared root from [declaredRoots] encloses its descendants
/// whether or not it carries a marker, compared without regard to case like
/// the catalog parser: on a case-insensitive filesystem a root that differs
/// only in case names the same directory. Otherwise each real directory from
/// the source root down to [relativePath] is checked for a marker. The walk
/// stops at the first link or non-directory, so it never traverses a link.
String? enclosingPluginRoot({
  required String sourceRoot,
  required String relativePath,
  required fslib.FileSystem fileSystem,
  Iterable<String> declaredRoots = const <String>[],
}) {
  for (final root in declaredRoots) {
    if (pluginBoundaryContains(
      root.toLowerCase(),
      relativePath.toLowerCase(),
    )) {
      return root;
    }
  }
  final segments = relativePath == '.'
      ? const <String>[]
      : p.posix.split(relativePath);
  var current = sourceRoot;
  for (var index = 0; index <= segments.length; index++) {
    if (index > 0) {
      current = fileSystem.path.join(current, segments[index - 1]);
    }
    if (fileSystem.typeSync(current, followLinks: false) !=
        FileSystemEntityType.directory) {
      return null;
    }
    if (hasPluginMarker(current, fileSystem: fileSystem)) {
      return index == 0 ? '.' : segments.take(index).join('/');
    }
  }
  return null;
}

/// Whether the safe Pack-relative discovery root [relativePath] lies within a
/// Plugin boundary: a Plugin marker on the root itself or on any directory
/// between it and [sourceRoot]. Standalone discovery skips such a root.
bool insidePluginBoundary({
  required String sourceRoot,
  required String relativePath,
  required fslib.FileSystem fileSystem,
}) =>
    enclosingPluginRoot(
      sourceRoot: sourceRoot,
      relativePath: relativePath,
      fileSystem: fileSystem,
    ) !=
    null;

/// The first Pack-relative Plugin root strictly inside [relativePath], or
/// null.
///
/// [relativePath] is a safe Pack-relative path (`.` is the Pack source root)
/// below [sourceRoot]. A standalone Skill or Prompt directory is installed
/// with its whole tree, so a Plugin marked anywhere inside it would be
/// published as part of the standalone resource. The walk visits real
/// directories only, in sorted order so the reported root is deterministic,
/// and never traverses a link. A file or missing path contains nothing.
String? containedPluginRoot({
  required String sourceRoot,
  required String relativePath,
  required fslib.FileSystem fileSystem,
}) {
  // Each component from the source root down to the starting directory must
  // be a real directory: followLinks: false on the full path only guards the
  // final component, while the filesystem still resolves a linked intermediate
  // component. A marker found through such a link belongs to the link target's
  // tree, not to this Pack-relative path.
  var start = sourceRoot;
  if (fileSystem.typeSync(start, followLinks: false) !=
      FileSystemEntityType.directory) {
    return null;
  }
  if (relativePath != '.') {
    for (final segment in p.posix.split(relativePath)) {
      start = fileSystem.path.join(start, segment);
      if (fileSystem.typeSync(start, followLinks: false) !=
          FileSystemEntityType.directory) {
        return null;
      }
    }
  }
  final pending = [(start, relativePath)];
  while (pending.isNotEmpty) {
    final (directory, relative) = pending.removeAt(0);
    final children =
        fileSystem.directory(directory).listSync(followLinks: false)
          ..sort((a, b) => a.path.compareTo(b.path));
    for (final child in children) {
      if (fileSystem.typeSync(child.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        continue;
      }
      final name = fileSystem.path.basename(child.path);
      final childRelative = relative == '.' ? name : '$relative/$name';
      if (hasPluginMarker(child.path, fileSystem: fileSystem)) {
        return childRelative;
      }
      pending.add((child.path, childRelative));
    }
  }
  return null;
}

/// Whether the safe Pack-relative [path] lies within the Plugin boundary
/// rooted at [root]: the root itself or any of its descendants. The Pack
/// source root (`.`) contains every path.
bool pluginBoundaryContains(String root, String path) {
  if (root == '.' || root == path) return true;
  return path.startsWith('$root/');
}
