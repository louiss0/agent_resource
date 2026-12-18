import '../skill_validation.dart';
import 'plugin_target.dart';

/// The observed state of a package's optional MCP configuration file.
enum PluginPackageMcpState {
  /// No MCP configuration file exists.
  absent,

  /// A valid MCP file declares an empty `mcpServers` object.
  empty,

  /// A valid MCP file declares at least one server entry.
  nonEmpty,

  /// The MCP file exists but does not satisfy the target's contract.
  invalid,
}

/// One Skill inventoried from `skills/<skill>/SKILL.md`.
final class PluginPackageSkill {
  const PluginPackageSkill({required this.name, required this.path});

  /// The immediate `skills/` child directory name.
  final String name;

  /// The package-relative Skill directory, using `/` separators.
  final String path;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'path': path,
  };
}

/// One native Agent inventoried from a target-supported package layout.
final class PluginPackageAgent {
  const PluginPackageAgent({
    required this.name,
    required this.path,
    required this.layout,
  });

  /// The target-effective local Agent identifier. Claude includes default-scan
  /// subfolder segments (`review:audit`); manifest-listed Claude entries and
  /// Antigravity entries do not.
  final String name;

  /// The package-relative Markdown file, using `/` separators.
  final String path;

  /// The inventory form: `flat`, `directory`, `nested`, or `manifest`.
  final String layout;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'path': path,
    'layout': layout,
  };
}

/// One harness-exclusive package member inventoried as not assessed.
///
/// The entry names what was found — a manifest member or a package path —
/// and states, in fixed value-free terms, that its content was not
/// assessed. Harness-exclusive content is never an error and is never
/// silently validated.
final class PluginNotAssessedEntry {
  const PluginNotAssessedEntry({required this.path, required this.detail});

  /// The package-relative path or `<manifest-path>:<field>` notation of
  /// the inventoried member.
  final String path;

  /// A fixed, value-free description of what was not assessed.
  final String detail;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'detail': detail,
  };
}

/// The typed result of validating one directory as a plugin package for
/// one [PluginTarget].
///
/// The report is [valid] exactly when no diagnostic is an error.
/// Validation reads the package only; it never writes, never executes
/// package content, and never reads outside the package root.
final class PluginPackageReport {
  new({
    required this.root,
    required this.target,
    required List<ValidationDiagnostic> diagnostics,
    required this.manifestName,
    required List<PluginPackageSkill> skills,
    List<PluginPackageAgent> agents = const <PluginPackageAgent>[],
    required this.mcpState,
    required List<String> mcpServerNames,
    required List<PluginNotAssessedEntry> notAssessed,
  }) : diagnostics = List.unmodifiable(diagnostics),
       skills = List.unmodifiable(skills),
       agents = List.unmodifiable(agents),
       mcpServerNames = List.unmodifiable(mcpServerNames),
       notAssessed = List.unmodifiable(notAssessed);

  /// The absolute, lexically normalized package root that was validated.
  final String root;

  /// The target shape the package was validated against.
  final PluginTarget target;

  /// Every finding, in deterministic discovery order.
  final List<ValidationDiagnostic> diagnostics;

  /// The manifest `name` when it satisfies the target's name grammar.
  final String? manifestName;

  /// Inventoried Skills, sorted by name.
  final List<PluginPackageSkill> skills;

  /// Inventoried native Agents, sorted by package path. The generic target
  /// has no native Agent component and therefore always carries an empty list.
  final List<PluginPackageAgent> agents;

  /// The state of the target's optional MCP configuration file.
  final PluginPackageMcpState mcpState;

  /// Declared `mcpServers` member names, sorted, when the outer shape
  /// parsed.
  final List<String> mcpServerNames;

  /// Harness-exclusive package members inventoried without assessment,
  /// sorted by path.
  final List<PluginNotAssessedEntry> notAssessed;

  /// Whether the package satisfies the target's documented shape.
  bool get valid => diagnostics.every(
    (diagnostic) => diagnostic.severity != DiagnosticSeverity.error,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'root': root,
    'target': target.spelling,
    'valid': valid,
    'manifestName': manifestName,
    'skills': [for (final skill in skills) skill.toJson()],
    'agents': [for (final agent in agents) agent.toJson()],
    'mcp': <String, Object?>{'state': mcpState.name, 'servers': mcpServerNames},
    'notAssessed': [for (final entry in notAssessed) entry.toJson()],
    'diagnostics': [for (final diagnostic in diagnostics) diagnostic.toJson()],
  };
}
