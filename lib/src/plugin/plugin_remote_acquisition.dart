import 'dart:io' show Process, ProcessResult;

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;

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

  Future<ProcessResult> _runGitPublic(List<String> args) => _runGit(args);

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

  /// Resolves [locator] and materializes its content under [workspacePath].
  ///
  /// Uses a shallow fetch of the pinned ref and a sparse checkout of the
  /// addressed path — git transport only, no provider APIs. Credentials come
  /// exclusively from the operator's existing git authentication.
  ///
  /// Returns the resolved target with `contentPath` set to the materialized
  /// directory or file inside the workspace, plus the pinned commit SHA as
  /// run-time evidence.
  Future<PluginAcquiredContent> acquire(
    PluginRemoteLocator locator, {
    required String workspacePath,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
  }) async {
    final resolved = await resolve(locator);
    final workspace = fileSystem.directory(workspacePath)
      ..createSync(recursive: true);
    Future<void> run(List<String> args, String step) async {
      final result = await _runGit(<String>['-C', workspace.path, ...args]);
      if (result.exitCode != 0) {
        throw PluginRemoteLocatorException(
          'git $step failed for "${locator.repoUrl}": ${result.stderr}',
          category: PluginRemoteFailureCategory.unreachableHost,
        );
      }
    }

    await run(<String>['init', '--quiet'], 'init');
    await run(<String>['remote', 'add', 'origin', locator.repoUrl], 'remote add');
    await run(
      <String>[
        'fetch',
        '--depth=1',
        'origin',
        resolved.pinnedCommitSha ?? resolved.ref,
      ],
      'fetch',
    );
    await run(
      <String>['checkout', '--quiet', 'FETCH_HEAD', '--', resolved.path],
      'checkout',
    );
    final contentPath = fileSystem.path.join(workspace.path, resolved.path);
    if (fileSystem.typeSync(contentPath, followLinks: true) ==
        fslib.FileSystemEntityType.notFound) {
      throw PluginRemoteLocatorException(
        'Path "${resolved.path}" does not exist at ref "${resolved.ref}" in '
        '"${locator.repoUrl}".',
        category: PluginRemoteFailureCategory.refResolutionFailed,
      );
    }
    return PluginAcquiredContent(
      target: resolved,
      contentPath: contentPath,
    );
  }
}

/// Container acquisition extension on [PluginRemoteAcquisitionService].
extension PluginContainerAcquisition on PluginRemoteAcquisitionService {
  /// Shallow-clones a container repository into [workspacePath] and returns
  /// the workspace path for recursive inventory.
  Future<String> acquireContainer(
    PluginRemoteLocator locator, {
    required String workspacePath,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
  }) async {
    if (!locator.isContainer) {
      throw PluginRemoteLocatorException(
        'Expected a container locator, got "${locator.raw}".',
        category: PluginRemoteFailureCategory.invalidLocator,
      );
    }
    final result = await _runGitPublic(
      <String>[
        'clone',
        '--depth=1',
        '--quiet',
        locator.repoUrl,
        workspacePath,
      ],
    );
    if (result.exitCode != 0) {
      final stderr = '${result.stderr}'.toLowerCase();
      if (stderr.contains('authentication') ||
          stderr.contains('permission denied')) {
        throw PluginRemoteLocatorException(
          'Authentication failed for "${locator.repoUrl}".',
          category: PluginRemoteFailureCategory.authenticationFailed,
        );
      }
      throw PluginRemoteLocatorException(
        'Could not clone "${locator.repoUrl}": ${result.stderr}',
        category: PluginRemoteFailureCategory.unreachableHost,
      );
    }
    return workspacePath;
  }
}

/// Materialized remote content inside an inert acquisition workspace.
final class PluginAcquiredContent {
  const PluginAcquiredContent({
    required this.target,
    required this.contentPath,
  });

  /// The resolved `(ref, path)` and pinned SHA evidence.
  final PluginResolvedRemoteTarget target;

  /// Absolute path of the materialized directory or file in the workspace.
  final String contentPath;
}
