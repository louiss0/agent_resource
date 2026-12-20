import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;

import 'plugin_agent_import.dart';
import 'plugin_conversion_review.dart';
import 'plugin_mcp_import.dart';
import 'plugin_remote_acquisition.dart';
import 'plugin_remote_locator.dart';
import 'plugin_skill_import.dart';
import 'plugin_target.dart';

/// Resolves one `--import-*` locator string — local or remote — into the
/// canonical model, delegating each kind to its existing loader.
///
/// Remote locators are parsed by [parsePluginRemoteLocator], resolved and
/// materialized by [PluginRemoteAcquisitionService] into an inert workspace
/// under [workspaceRoot], then fed through the same loaders as local paths —
/// the published package is a pure copy and only the pinned commit SHA is
/// retained as run-time evidence (never emitted).
final class PluginImportResolver {
  PluginImportResolver({
    this.fileSystem = const local.LocalFileSystem(),
    this.workspaceRoot,
    PluginRemoteAcquisitionService? acquisition,
  }) : _acquisition = acquisition ?? const PluginRemoteAcquisitionService();

  final fslib.FileSystem fileSystem;

  /// Root for materialization workspaces; when omitted, a fresh directory
  /// under the system temp is created per acquisition so remote checkouts
  /// stay inert and outside the working tree.
  final String? workspaceRoot;
  final PluginRemoteAcquisitionService _acquisition;
  String? _tempWorkspaceRoot;

  var _workspaceCounter = 0;

  /// Run-reporting evidence lines accumulated during resolution: pinned
  /// commit SHAs for remote acquisitions and conversion field accounts for
  /// every import carrying a review. Emitted at run time only — no provenance
  /// survives into the published package.
  final List<String> evidence = <String>[];

  String _nextWorkspace() {
    final root =
        workspaceRoot ??
        (_tempWorkspaceRoot ??= fileSystem.systemTempDirectory
            .createTempSync('plugin-import-')
            .path);
    return fileSystem.path.join(root, '${_workspaceCounter++}');
  }

  Future<PluginImportedSkill> resolveSkill(
    String locator, {
    String sourceLabel = '--import-skill',
  }) async {
    if (!isRemotePluginLocator(locator)) {
      return loadLocalExactSkill(locator, fileSystem: fileSystem);
    }
    final parsed = parsePluginRemoteLocator(locator);
    switch (parsed.kind) {
      case PluginRemoteLocatorKind.tree:
      case PluginRemoteLocatorKind.fragment:
        break;
      case PluginRemoteLocatorKind.container:
        throw PluginRemoteLocatorException(
          '$sourceLabel "$locator": repository containers require inventory '
          'selection, which is not yet supported.',
          category: PluginRemoteFailureCategory.containerUnsupported,
        );
      default:
        throw PluginRemoteLocatorException(
          '$sourceLabel "$locator": expected a skill directory locator '
          '(tree URL or #<ref>:<path> fragment).',
          category: PluginRemoteFailureCategory.invalidLocator,
        );
    }
    final acquired = await _acquire(parsed, locator);
    return loadLocalExactSkill(acquired.contentPath, fileSystem: fileSystem);
  }

  Future<PluginImportedAgent> resolveAgent(
    String locator, {
    required PluginTarget target,
    String sourceLabel = '--import-agent',
    Set<String> approvedNames = const <String>{},
  }) async {
    if (!isRemotePluginLocator(locator)) {
      final imported = loadLocalExactAgent(
        locator,
        target: target,
        fileSystem: fileSystem,
        approvedNames: approvedNames,
      );
      _recordReview(imported.review);
      return imported;
    }
    final parsed = parsePluginRemoteLocator(locator);
    if (parsed.kind == PluginRemoteLocatorKind.container) {
      throw PluginRemoteLocatorException(
        '$sourceLabel "$locator": repository containers require inventory '
        'selection, which is not yet supported.',
        category: PluginRemoteFailureCategory.containerUnsupported,
      );
    }
    // Bitbucket /src/ URLs address files or directories alike.
    final isExactFile =
        parsed.kind == PluginRemoteLocatorKind.blob ||
        parsed.kind == PluginRemoteLocatorKind.fragment ||
        (parsed.kind == PluginRemoteLocatorKind.tree && parsed.isBitbucket);
    if (!isExactFile) {
      throw PluginRemoteLocatorException(
        '$sourceLabel "$locator": expected an agent file locator '
        '(blob URL or #<ref>:<path> fragment).',
        category: PluginRemoteFailureCategory.invalidLocator,
      );
    }
    final acquired = await _acquire(parsed, locator);
    final imported = loadLocalExactAgent(
      acquired.contentPath,
      target: target,
      fileSystem: fileSystem,
      approvedNames: approvedNames,
    );
    _recordReview(imported.review);
    return imported;
  }

  Future<PluginImportedMcpServer> resolveMcp(
    String locator, {
    String sourceLabel = '--import-mcp',
  }) async {
    if (!isRemotePluginLocator(locator)) {
      final hashIndex = locator.indexOf('#');
      if (hashIndex == -1) {
        return loadLocalMcpServer(locator, fileSystem: fileSystem);
      }
      final rawKey = locator.substring(hashIndex + 1);
      String? entryKey;
      if (rawKey.isNotEmpty) {
        try {
          entryKey = Uri.decodeComponent(rawKey);
        } on FormatException {
          throw PluginRemoteLocatorException(
            '$sourceLabel "$locator": malformed #server-key fragment.',
            category: PluginRemoteFailureCategory.invalidLocator,
          );
        }
      }
      return loadLocalMcpServer(
        locator.substring(0, hashIndex),
        entryKey: entryKey,
        fileSystem: fileSystem,
      );
    }
    final parsed = parsePluginRemoteLocator(locator);
    if (parsed.kind == PluginRemoteLocatorKind.container) {
      throw PluginRemoteLocatorException(
        '$sourceLabel "$locator": repository containers require inventory '
        'selection, which is not yet supported.',
        category: PluginRemoteFailureCategory.containerUnsupported,
      );
    }
    // Bitbucket /src/ URLs address files or directories alike.
    final isExactFile =
        parsed.kind == PluginRemoteLocatorKind.blob ||
        parsed.kind == PluginRemoteLocatorKind.fragment ||
        parsed.kind == PluginRemoteLocatorKind.blobWithKey ||
        parsed.kind == PluginRemoteLocatorKind.fragmentWithKey ||
        (parsed.kind == PluginRemoteLocatorKind.tree && parsed.isBitbucket);
    if (!isExactFile) {
      throw PluginRemoteLocatorException(
        '$sourceLabel "$locator": expected an MCP document locator '
        '(blob URL or fragment).',
        category: PluginRemoteFailureCategory.invalidLocator,
      );
    }
    final acquired = await _acquire(parsed, locator);
    return loadLocalMcpServer(
      acquired.contentPath,
      entryKey: acquired.target.entryKey ?? parsed.entryKey,
      fileSystem: fileSystem,
    );
  }

  Future<PluginAcquiredContent> _acquire(
    PluginRemoteLocator parsed,
    String locator,
  ) async {
    final acquired = await _acquisition.acquire(
      parsed,
      workspacePath: _nextWorkspace(),
      fileSystem: fileSystem,
    );
    evidence.add(
      'import source $locator resolved to '
      '${acquired.target.pinnedCommitSha ?? acquired.target.ref} '
      'at ${acquired.target.path}',
    );
    return acquired;
  }

  void _recordReview(PluginConversionReview? review) {
    if (review == null) return;
    for (final field in review.fields) {
      if (field.requiresApproval) {
        evidence.add(
          'conversion ${review.resourceName}: ${field.field} '
          '(${field.status.name}${field.reason == null ? '' : ' — '
                    '${field.reason}'})',
        );
      }
    }
  }
}
