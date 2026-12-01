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

/// Whether the safe Pack-relative [path] lies within the Plugin boundary
/// rooted at [root]: the root itself or any of its descendants. The Pack
/// source root (`.`) contains every path.
bool pluginBoundaryContains(String root, String path) {
  if (root == '.' || root == path) return true;
  return path.startsWith('$root/');
}
