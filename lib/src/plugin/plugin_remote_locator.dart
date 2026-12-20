/// Failure categories for remote locator parsing and ref resolution.
enum PluginRemoteFailureCategory {
  invalidLocator,
  containerUnsupported,
  refResolutionFailed,
  ambiguousRefSplit,
  unreachableHost,
  authenticationFailed,
}

/// An error produced while parsing a remote plugin import locator or resolving
/// its ref/path split against `git ls-remote` output.
final class PluginRemoteLocatorException implements Exception {
  const PluginRemoteLocatorException(
    this.message, {
    required this.category,
    this.exitCode = 4,
  });

  final String message;
  final PluginRemoteFailureCategory category;
  final int exitCode;

  @override
  String toString() => message;
}

/// Shape of a parsed remote locator.
enum PluginRemoteLocatorKind {
  /// Repository root or clone URL (inventory-then-select container).
  container,

  /// Provider-native tree URL (exact skill directory).
  tree,

  /// Provider-native blob URL (exact agent file or MCP document).
  blob,

  /// Provider-native blob URL with `#<server-key>` fragment.
  blobWithKey,

  /// Any git URL with `#<ref>:<path>` fragment.
  fragment,

  /// Any git URL with `#<ref>:<path>@<key>` fragment.
  fragmentWithKey,
}

/// Parsed representation of a remote plugin import locator.
final class PluginRemoteLocator {
  const PluginRemoteLocator({
    required this.raw,
    required this.repoUrl,
    required this.kind,
    this.refAndPathSegments = const <String>[],
    this.explicitRef,
    this.explicitPath,
    this.entryKey,
    this.isBitbucket = false,
  });

  final String raw;
  final String repoUrl;
  final PluginRemoteLocatorKind kind;
  final List<String> refAndPathSegments;
  final String? explicitRef;
  final String? explicitPath;
  final String? entryKey;
  final bool isBitbucket;

  bool get isContainer => kind == PluginRemoteLocatorKind.container;
}

/// Resolved `(ref, path)` split after matching against `git ls-remote` refs.
final class PluginResolvedRefPath {
  const PluginResolvedRefPath({required this.ref, required this.path});

  final String ref;
  final String path;
}

final _scpLikePattern = RegExp(r'^[^/@\s]+@[^:\s]+:.+');

/// Whether [locator] uses a remote git URL scheme or SCP-like syntax.
bool isRemotePluginLocator(String locator) {
  final trimmed = locator.trim();
  return trimmed.startsWith('https://') ||
      trimmed.startsWith('http://') ||
      trimmed.startsWith('ssh://') ||
      trimmed.startsWith('git://') ||
      trimmed.startsWith('file://') ||
      _scpLikePattern.hasMatch(trimmed);
}

/// Parses a remote locator into its repository URL, shape, and optional
/// ref/path/key components. No provider API calls are performed.
PluginRemoteLocator parsePluginRemoteLocator(String rawLocator) {
  final trimmed = rawLocator.trim();
  if (trimmed.isEmpty || !isRemotePluginLocator(trimmed)) {
    throw PluginRemoteLocatorException(
      'Invalid remote locator "$rawLocator".',
      category: PluginRemoteFailureCategory.invalidLocator,
    );
  }

  final hashIndex = trimmed.indexOf('#');
  final base = hashIndex == -1 ? trimmed : trimmed.substring(0, hashIndex);
  final fragment = hashIndex == -1 ? null : trimmed.substring(hashIndex + 1);

  if (fragment != null && fragment.contains(':')) {
    final colonIndex = fragment.indexOf(':');
    final rawRef = fragment.substring(0, colonIndex);
    final rest = fragment.substring(colonIndex + 1);
    final atIndex = rest.indexOf('@');
    final rawPath = atIndex == -1 ? rest : rest.substring(0, atIndex);
    final rawKey = atIndex == -1 ? null : rest.substring(atIndex + 1);
    final ref = Uri.decodeComponent(rawRef);
    final path = Uri.decodeComponent(rawPath);
    final key = rawKey == null ? null : Uri.decodeComponent(rawKey);
    if (ref.isEmpty || path.isEmpty || (rawKey != null && key!.isEmpty)) {
      throw PluginRemoteLocatorException(
        'Invalid locator fragment in "$rawLocator". '
        'Expected #<ref>:<path> or #<ref>:<path>@<key>.',
        category: PluginRemoteFailureCategory.invalidLocator,
      );
    }
    return PluginRemoteLocator(
      raw: rawLocator,
      repoUrl: base,
      kind: key == null
          ? PluginRemoteLocatorKind.fragment
          : PluginRemoteLocatorKind.fragmentWithKey,
      explicitRef: ref,
      explicitPath: path,
      entryKey: key,
    );
  }

  final uri = Uri.tryParse(base);
  if (uri != null && (uri.scheme == 'https' || uri.scheme == 'http')) {
    final host = uri.host.toLowerCase();
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    final decodedKey = fragment != null && fragment.isNotEmpty
        ? Uri.decodeComponent(fragment)
        : null;

    if (host == 'github.com' && segments.length >= 4) {
      final mode = segments[2];
      if (mode == 'tree' || mode == 'blob') {
        final repoUrl =
            '${uri.scheme}://${uri.host}/${segments[0]}/${segments[1]}.git';
        final rest = segments.sublist(3);
        return PluginRemoteLocator(
          raw: rawLocator,
          repoUrl: repoUrl,
          kind: mode == 'tree'
              ? PluginRemoteLocatorKind.tree
              : (decodedKey == null
                    ? PluginRemoteLocatorKind.blob
                    : PluginRemoteLocatorKind.blobWithKey),
          refAndPathSegments: rest,
          entryKey: decodedKey,
        );
      }
    }

    if (host == 'gitlab.com') {
      final dashIndex = segments.indexOf('-');
      if (dashIndex >= 2 && dashIndex + 2 < segments.length) {
        final mode = segments[dashIndex + 1];
        if (mode == 'tree' || mode == 'blob') {
          final repoPath = segments.sublist(0, dashIndex).join('/');
          final repoUrl = '${uri.scheme}://${uri.host}/$repoPath.git';
          final rest = segments.sublist(dashIndex + 2);
          return PluginRemoteLocator(
            raw: rawLocator,
            repoUrl: repoUrl,
            kind: mode == 'tree'
                ? PluginRemoteLocatorKind.tree
                : (decodedKey == null
                      ? PluginRemoteLocatorKind.blob
                      : PluginRemoteLocatorKind.blobWithKey),
            refAndPathSegments: rest,
            entryKey: decodedKey,
          );
        }
      }
    }

    if (host == 'bitbucket.org' &&
        segments.length >= 4 &&
        segments[2] == 'src') {
      final repoUrl =
          '${uri.scheme}://${uri.host}/${segments[0]}/${segments[1]}.git';
      final rest = segments.sublist(3);
      return PluginRemoteLocator(
        raw: rawLocator,
        repoUrl: repoUrl,
        kind: decodedKey == null
            ? PluginRemoteLocatorKind.tree
            : PluginRemoteLocatorKind.blobWithKey,
        refAndPathSegments: rest,
        entryKey: decodedKey,
        isBitbucket: true,
      );
    }
  }

  return PluginRemoteLocator(
    raw: rawLocator,
    repoUrl: base,
    kind: PluginRemoteLocatorKind.container,
  );
}

/// Resolves the `(ref, path)` split for [segments] against [availableRefs]
/// from `git ls-remote`, using longest-matching-ref-wins.
PluginResolvedRefPath resolveRefPathSplit(
  List<String> segments,
  Set<String> availableRefs,
) {
  if (segments.length < 2) {
    throw const PluginRemoteLocatorException(
      'Remote locator must include both a ref and a path.',
      category: PluginRemoteFailureCategory.refResolutionFailed,
    );
  }
  final matches = <PluginResolvedRefPath>[];
  for (var i = segments.length - 1; i >= 1; i--) {
    final candidateRef = segments.sublist(0, i).join('/');
    if (availableRefs.contains(candidateRef)) {
      matches.add(
        PluginResolvedRefPath(
          ref: candidateRef,
          path: segments.sublist(i).join('/'),
        ),
      );
    }
  }
  if (matches.isEmpty) {
    throw PluginRemoteLocatorException(
      'Could not resolve ref from "${segments.join('/')}" against repository refs.',
      category: PluginRemoteFailureCategory.refResolutionFailed,
    );
  }
  return matches.first;
}
