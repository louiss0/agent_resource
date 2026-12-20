import 'dart:io' show Process, ProcessResult;

import 'plugin_remote_locator.dart';

/// Runs a git command with [arguments] and returns its [ProcessResult].
typedef PluginGitRunner = Future<ProcessResult> Function(
  List<String> arguments,
);

/// Default git runner using the operator's existing git installation and auth.
Future<ProcessResult> defaultPluginGitRunner(List<String> arguments) {
  return Process.run('git', arguments);
}

/// Parses `git ls-remote --heads --tags` output into short ref name -> SHA.
Map<String, String> parseGitLsRemoteRefs(String stdout) {
  final refs = <String, String>{};
  for (final rawLine in stdout.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    final parts = line.split(RegExp(r'\s+'));
    if (parts.length < 2) continue;
    final sha = parts[0];
    var ref = parts[1];
    if (ref.endsWith('^{}')) {
      ref = ref.substring(0, ref.length - 3);
    }
    if (ref.startsWith('refs/heads/')) {
      ref = ref.substring('refs/heads/'.length);
    } else if (ref.startsWith('refs/tags/')) {
      ref = ref.substring('refs/tags/'.length);
    } else {
      continue;
    }
    refs[ref] = sha;
  }
  return refs;
}

/// Resolved remote target pinned to a commit SHA when available.
final class PluginResolvedRemoteTarget {
  const PluginResolvedRemoteTarget({
    required this.locator,
    required this.ref,
    required this.path,
    this.pinnedCommitSha,
    this.entryKey,
  });

  final PluginRemoteLocator locator;
  final String ref;
  final String path;
  final String? pinnedCommitSha;
  final String? entryKey;
}

/// Resolves exact remote locators exclusively via the git protocol.
final class PluginRemoteAcquisitionService {
  const PluginRemoteAcquisitionService({
    this._runGit = defaultPluginGitRunner,
  });

  final PluginGitRunner _runGit;

  /// Resolves [locator] against `git ls-remote` output.
  ///
  /// Container locators are refused with [PluginRemoteFailureCategory.containerUnsupported].
  Future<PluginResolvedRemoteTarget> resolve(
    PluginRemoteLocator locator,
  ) async {
    if (locator.isContainer) {
      throw PluginRemoteLocatorException(
        'Container locator "${locator.raw}" requires inventory selection, '
        'which is not yet supported in non-interactive remote acquisition.',
        category: PluginRemoteFailureCategory.containerUnsupported,
      );
    }

    final result = await _runGit(
      <String>['ls-remote', '--heads', '--tags', locator.repoUrl],
    );
    if (result.exitCode != 0) {
      final stderr = '${result.stderr}'.toLowerCase();
      if (stderr.contains('authentication') ||
          stderr.contains('permission denied') ||
          stderr.contains('could not read username')) {
        throw PluginRemoteLocatorException(
          'Authentication failed for "${locator.repoUrl}".',
          category: PluginRemoteFailureCategory.authenticationFailed,
        );
      }
      throw PluginRemoteLocatorException(
        'Could not reach git remote "${locator.repoUrl}": ${result.stderr}',
        category: PluginRemoteFailureCategory.unreachableHost,
      );
    }

    final refs = parseGitLsRemoteRefs('${result.stdout}');
    if (locator.explicitRef != null && locator.explicitPath != null) {
      return PluginResolvedRemoteTarget(
        locator: locator,
        ref: locator.explicitRef!,
        path: locator.explicitPath!,
        pinnedCommitSha: refs[locator.explicitRef!],
        entryKey: locator.entryKey,
      );
    }

    final split = resolveRefPathSplit(
      locator.refAndPathSegments,
      refs.keys.toSet(),
    );
    final sha = refs[split.ref];
    final effectiveRef =
        locator.isBitbucket && split.ref.contains('/') && sha != null
            ? sha
            : split.ref;
    return PluginResolvedRemoteTarget(
      locator: locator,
      ref: effectiveRef,
      path: split.path,
      pinnedCommitSha: sha,
      entryKey: locator.entryKey,
    );
  }
}
