/// Shared package-path safety rules for plugin package emission,
/// publication, validation, and import mapping.
///
/// A safe package path is a `/`-separated relative path whose every segment
/// is non-empty, is not `.` or `..`, and contains no character that is
/// unsafe or uncreatable on a supported platform. These rules keep emitted
/// and published trees inside the package root on every supported
/// filesystem.
library;

/// Path characters that are unsafe or uncreatable on a supported platform:
/// separators handled separately, Windows-reserved characters, and control
/// characters.
final _unsafePathCharacters = RegExp(r'[<>:"|?*\\\x00-\x1f\x7f]');

/// Whether [value] contains a character unsafe in a package path segment.
bool hasUnsafePluginPackagePathCharacters(String value) =>
    _unsafePathCharacters.hasMatch(value);

/// Whether every `/`-separated segment of [path] is a safe package path
/// component. An empty path, a leading or doubled `/`, `.`/`..` segments,
/// and unsafe characters are all rejected.
bool isSafePluginPackagePath(String path) {
  for (final segment in path.split('/')) {
    if (segment.isEmpty ||
        segment == '.' ||
        segment == '..' ||
        _unsafePathCharacters.hasMatch(segment)) {
      return false;
    }
  }
  return true;
}

/// Whether [name] is a single safe package path segment: non-empty, not
/// `.` or `..`, containing no `/`, and free of unsafe characters.
bool isSafePluginPackagePathSegment(String name) =>
    name.isNotEmpty &&
    name != '.' &&
    name != '..' &&
    !name.contains('/') &&
    !_unsafePathCharacters.hasMatch(name);
