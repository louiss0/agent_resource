import 'package:mamba/mamba.dart';

import 'portable_plugin_package_report.dart';
import 'portable_plugin_package_validator.dart';

/// The package envelope a scaffold or validation invocation targets.
///
/// `portable` is the Agent Plugins 1.0.0 package; `claude` and
/// `antigravity` are each harness's native plugin envelope carrying the
/// same authored Skills and MCP servers.
///
/// Spelling seam: the user-facing CLI spelling of the portable target is
/// `generic`, never `portable`. The conversion happens exactly here, in
/// this enum's [MambaEnumValue] implementation, which Mamba choice
/// declarations use for parsing, help, defaults, and artifacts. Output
/// rendering must use [PluginTargetSpelling.spelling] rather than [name],
/// because [name] remains the internal `portable` spelling.
enum PluginTarget implements MambaEnumValue {
  portable,
  claude,
  antigravity;

  /// The exact user-facing spelling accepted and displayed for this target.
  @override
  String get value => switch (this) {
    PluginTarget.portable => 'generic',
    PluginTarget.claude => 'claude',
    PluginTarget.antigravity => 'antigravity',
  };
}

/// User-facing spelling helpers for [PluginTarget].
extension PluginTargetSpelling on PluginTarget {
  /// The user-facing spelling of this target: `generic`, `claude`, or
  /// `antigravity`. Never exposes the internal `portable` spelling.
  String get spelling => value;

  /// Whether the target expresses authored native Agents. The generic
  /// (portable) contract carries Skills and MCP servers only.
  bool get supportsAgents => this != PluginTarget.portable;

  /// Whether the target's manifest expresses curated presentation fields
  /// such as a display name, an icon or logo, and harness-specific URLs or
  /// suggested prompts.
  bool get supportsPresentation => this != PluginTarget.portable;

  /// Parses one exact user-facing target spelling. Returns null for any
  /// other input, including the internal `portable` spelling, which is
  /// never user-facing.
  static PluginTarget? parse(String text) {
    for (final target in PluginTarget.values) {
      if (target.value == text) return target;
    }
    return null;
  }
}

/// The per-target package contract: where the manifest and MCP file live,
/// the canonical `$schema` values, the recognized manifest and MCP
/// top-level field sets, the harness-exclusive fields and directories
/// scaffold never emits, and the manifest-name constraint enforced at
/// answer time.
final class PluginTargetDescriptor {
  const PluginTargetDescriptor._({
    required this.target,
    required this.manifestPath,
    required this.manifestSchema,
    required this.mcpFileName,
    required this.mcpSchema,
    required this.manifestFields,
    required this.mcpFields,
    required this.harnessExclusiveFields,
    required this.harnessExclusiveDirectories,
    required this.nameRule,
  });

  /// The Agent Plugins 1.0.0 package shape.
  static const PluginTargetDescriptor portable = PluginTargetDescriptor._(
    target: PluginTarget.portable,
    manifestPath: 'plugin.json',
    manifestSchema: portablePluginManifestSchema,
    mcpFileName: 'mcp.json',
    mcpSchema: portablePluginMcpSchema,
    manifestFields: <String>{
      r'$schema',
      'name',
      'version',
      'description',
      'homepage',
      'repository',
      'license',
      'author',
      'keywords',
      'extensions',
    },
    mcpFields: <String>{r'$schema', 'mcpServers'},
    harnessExclusiveFields: <String>{},
    harnessExclusiveDirectories: <String>{},
    nameRule:
        '1-64 lowercase ASCII letters, digits, hyphens or periods, '
        'starting and ending alphanumeric, with no "--" or ".."',
  );

  /// The Claude Code plugin shape (`.claude-plugin/plugin.json` plus a
  /// project-scope `.mcp.json`).
  static const PluginTargetDescriptor claude = PluginTargetDescriptor._(
    target: PluginTarget.claude,
    manifestPath: '.claude-plugin/plugin.json',
    manifestSchema:
        'https://json.schemastore.org/claude-code-plugin-manifest.json',
    mcpFileName: '.mcp.json',
    mcpSchema: null,
    // The documented plugin.json field set; unrecognized top-level keys
    // are stripped by the harness, and `themes`/`monitors` still load with
    // a validation warning.
    manifestFields: <String>{
      r'$schema',
      'name',
      'displayName',
      'version',
      'description',
      'author',
      'homepage',
      'repository',
      'license',
      'keywords',
      'metadata',
      'icon',
      'documentationUrl',
      'supportUrl',
      'privacyPolicyUrl',
      'termsOfServiceUrl',
      'defaultEnabled',
      'engines',
      'dependencies',
      'network',
      'userConfig',
      'types',
      'channels',
      'skills',
      'commands',
      'agents',
      'hooks',
      'mcpServers',
      'lspServers',
      'outputStyles',
      'workflows',
      'experimental',
      'themes',
      'monitors',
    },
    mcpFields: <String>{'mcpServers'},
    harnessExclusiveFields: <String>{
      'userConfig',
      'commands',
      'agents',
      'hooks',
      'defaultEnabled',
      'engines',
      'dependencies',
    },
    harnessExclusiveDirectories: <String>{'commands', 'agents', 'hooks'},
    nameRule: 'lowercase kebab-case (^[a-z0-9]+(-[a-z0-9]+)*)',
  );

  /// The Antigravity plugin shape (root `plugin.json` plus
  /// `mcp_config.json`).
  static const PluginTargetDescriptor antigravity = PluginTargetDescriptor._(
    target: PluginTarget.antigravity,
    manifestPath: 'plugin.json',
    manifestSchema: 'https://antigravity.google/schemas/v1/plugin.json',
    mcpFileName: 'mcp_config.json',
    mcpSchema: null,
    // The published plugin.json schema is closed
    // (`additionalProperties: false`).
    manifestFields: <String>{
      r'$schema',
      'name',
      'displayName',
      'description',
      'version',
      'disabled',
      'logo',
      'suggestedPrompts',
      'skills',
      'author',
      'homepage',
      'repository',
      'license',
      'keywords',
      'extensions',
    },
    mcpFields: <String>{'mcpServers'},
    harnessExclusiveFields: <String>{
      'displayName',
      'logo',
      'suggestedPrompts',
      'disabled',
    },
    harnessExclusiveDirectories: <String>{'rules', 'hooks'},
    nameRule:
        'lowercase kebab-case of at most 64 characters '
        '(^[a-z0-9]+(-[a-z0-9]+)*)',
  );

  /// Returns the descriptor for [target].
  static PluginTargetDescriptor of(PluginTarget target) => switch (target) {
    PluginTarget.portable => portable,
    PluginTarget.claude => claude,
    PluginTarget.antigravity => antigravity,
  };

  /// The target this descriptor describes.
  final PluginTarget target;

  /// Package-relative manifest path using `/` separators.
  final String manifestPath;

  /// The canonical `plugin.json` `$schema` value always emitted.
  final String manifestSchema;

  /// Package-relative MCP configuration file name at the package root.
  final String mcpFileName;

  /// The canonical MCP file `$schema` value, or null when the target's MCP
  /// file format has no `$schema` member.
  final String? mcpSchema;

  /// Every top-level manifest field the target recognizes.
  final Set<String> manifestFields;

  /// Every top-level field the target's MCP file recognizes.
  final Set<String> mcpFields;

  /// Harness-exclusive manifest fields scaffold never emits, deferred
  /// capabilities reported as not assessed rather than validated.
  final Set<String> harnessExclusiveFields;

  /// Top-level package directories whose contents are harness-exclusive:
  /// inventoried and reported as not assessed rather than validated.
  final Set<String> harnessExclusiveDirectories;

  /// The manifest-name constraint stated to the operator, for example when
  /// rejecting an answer at prompt time.
  final String nameRule;

  /// Whether this target's plugin envelope expresses authored native
  /// Agents. The generic (portable) contract carries Skills and MCP
  /// servers only, so Generic agents are invalid.
  bool get supportsAgents => target.supportsAgents;

  /// Whether this target's manifest expresses curated presentation fields.
  bool get supportsPresentation => target.supportsPresentation;

  /// Whether this target's MCP file shape can express a stdio working
  /// directory. Claude's documented `.mcp.json` plugin shape cannot, so a
  /// `cwd` there is inexpressible rather than silently dropped.
  bool get supportsMcpCwd => target != PluginTarget.claude;

  /// The package-relative path of one authored native Agent definition.
  ///
  /// Both supporting harnesses emit the flat `agents/<name>.md` layout: it
  /// is Claude's documented plugin component shape and Antigravity's
  /// canonical flat native form (its `<name>/agent.md` directory form is
  /// inventoried by validation but is not the emission shape).
  ///
  /// Throws [StateError] for targets that do not support Agents; callers
  /// must check [supportsAgents] first.
  String agentDefinitionPath(String name) {
    if (!supportsAgents) {
      throw StateError('The generic target expresses no native Agents.');
    }
    return 'agents/$name.md';
  }

  /// Returns null when [name] satisfies this target's manifest-name
  /// constraint, otherwise a message stating the rule that was violated.
  ///
  /// The portable grammar is `isPortablePluginManifestName` from
  /// `PortablePluginPackageValidator`; the kebab-case grammars follow each
  /// harness's documented manifest rules (Antigravity pins
  /// `^[a-z0-9]+(-[a-z0-9]+)*$` with a 64-character bound; Claude documents
  /// kebab-case with no length bound).
  String? nameError(String name) {
    final valid = switch (target) {
      PluginTarget.portable => isPortablePluginManifestName(name),
      PluginTarget.claude => _kebabName.hasMatch(name),
      PluginTarget.antigravity =>
        name.length <= 64 && _kebabName.hasMatch(name),
    };
    return valid ? null : 'The manifest name must be $nameRule.';
  }
}

final _kebabName = RegExp(r'^[a-z0-9]+(-[a-z0-9]+)*$');
