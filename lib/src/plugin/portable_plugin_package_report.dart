import '../skill_validation.dart';

/// The Agent Plugins version whose package contract the validator enforces.
const portablePluginSpecificationVersion = '1.0.0';

/// The canonical `plugin.json` `$schema` identifier for Agent Plugins 1.0.0.
const portablePluginManifestSchema =
    'https://agent-plugins.org/schemas/1.0.0/plugin.schema.json';

/// The canonical `mcp.json` `$schema` identifier for Agent Plugins 1.0.0.
const portablePluginMcpSchema =
    'https://agent-plugins.org/schemas/1.0.0/mcp.schema.json';

/// The observed state of a Portable Plugin's optional root `mcp.json`.
enum PortablePluginMcpState {
  /// No root `mcp.json` exists.
  absent,

  /// A valid `mcp.json` declares an empty `mcpServers` object.
  empty,

  /// A valid `mcp.json` declares at least one server entry.
  nonEmpty,

  /// `mcp.json` exists but does not satisfy the 1.0.0 MCP contract.
  invalid,
}

/// Where an extension namespace was observed in a Portable Plugin package.
enum PortablePluginExtensionSource {
  /// A member name of the manifest's `extensions` object.
  manifest,

  /// A top-level extension directory named exactly for the namespace.
  directory,
}

/// One Skill inventoried from `skills/<skill>/SKILL.md`.
final class PortablePluginSkill {
  new({required this.name, required this.path});

  /// The immediate `skills/` child directory name.
  final String name;

  /// The package-relative Skill directory, using `/` separators.
  final String path;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'path': path,
  };
}

/// One reverse-domain extension namespace, reported without interpretation.
final class PortablePluginExtensionNamespace {
  new({
    required this.namespace,
    required Set<PortablePluginExtensionSource> sources,
  }) : sources = Set.unmodifiable(sources);

  /// The exact namespace string.
  final String namespace;

  /// Every place the namespace was observed.
  final Set<PortablePluginExtensionSource> sources;

  Map<String, Object?> toJson() => <String, Object?>{
    'namespace': namespace,
    'sources': [
      for (final source in PortablePluginExtensionSource.values)
        if (sources.contains(source)) source.name,
    ],
  };
}

/// The typed result of validating one directory as a Portable Plugin package.
///
/// The report is [valid] exactly when no diagnostic is an error. Validation
/// reads the package only; it never writes.
final class PortablePluginPackageReport {
  new({
    required this.root,
    required List<ValidationDiagnostic> diagnostics,
    required this.manifestName,
    required List<PortablePluginSkill> skills,
    required this.mcpState,
    required List<String> mcpServerNames,
    required List<PortablePluginExtensionNamespace> extensionNamespaces,
  }) : diagnostics = List.unmodifiable(diagnostics),
       skills = List.unmodifiable(skills),
       mcpServerNames = List.unmodifiable(mcpServerNames),
       extensionNamespaces = List.unmodifiable(extensionNamespaces);

  /// The absolute, lexically normalized package root that was validated.
  final String root;

  /// Every finding, in discovery order.
  final List<ValidationDiagnostic> diagnostics;

  /// The manifest `name` when it satisfies the 1.0.0 name grammar.
  final String? manifestName;

  /// Inventoried Skills, sorted by name.
  final List<PortablePluginSkill> skills;

  /// The state of the optional root `mcp.json`.
  final PortablePluginMcpState mcpState;

  /// Declared `mcpServers` member names, sorted, when the outer shape parsed.
  final List<String> mcpServerNames;

  /// Reverse-domain extension namespaces, sorted by namespace.
  final List<PortablePluginExtensionNamespace> extensionNamespaces;

  /// Whether the package satisfies the Agent Plugins 1.0.0 package contract.
  bool get valid => diagnostics.every(
    (diagnostic) => diagnostic.severity != DiagnosticSeverity.error,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'root': root,
    'specificationVersion': portablePluginSpecificationVersion,
    'valid': valid,
    'manifestName': manifestName,
    'skills': [for (final skill in skills) skill.toJson()],
    'mcp': <String, Object?>{'state': mcpState.name, 'servers': mcpServerNames},
    'extensionNamespaces': [
      for (final namespace in extensionNamespaces) namespace.toJson(),
    ],
    'diagnostics': [for (final diagnostic in diagnostics) diagnostic.toJson()],
  };
}
