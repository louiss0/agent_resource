import 'plugin_target.dart';

/// Stable submission labels of the scaffold setup form.
///
/// These labels are part of the interaction contract: they key Noctua's
/// fixed submission map and target validation focus actions. They are
/// deliberately UI-independent so services can validate without importing
/// Nocterm or Noctua.
const setupTargetLabel = 'target';
const setupParentLabel = 'parent';
const setupPluginDirectoryLabel = 'plugin_directory';
const setupAdditionalSkillNamesLabel = 'additional_skill_names';
const setupAdditionalAgentNamesLabel = 'additional_agent_names';
const setupAdditionalMcpNamesLabel = 'additional_mcp_names';

/// The user-facing label of a creation target.
///
/// The internal portable target is spelled Generic in the product surface.
String pluginCreationTargetLabel(PluginTarget target) => switch (target) {
  PluginTarget.portable => 'Generic',
  PluginTarget.claude => 'Claude',
  PluginTarget.antigravity => 'Antigravity',
};

/// Whether [target] supports authored Agent resources.
bool pluginCreationTargetSupportsAgents(PluginTarget target) =>
    target != PluginTarget.portable;

/// The resource kinds committed or declared by the setup form.
enum PluginCreationResourceType { skill, agent, mcpServer }

/// One resource name in authoring order.
final class PluginCreationResourceName {
  const PluginCreationResourceName({
    required this.type,
    required this.name,
    required this.committed,
  });

  /// The resource kind.
  final PluginCreationResourceType type;

  /// The exact committed or declared name.
  final String name;

  /// Whether the name came from a command-line commitment rather than an
  /// editable additional-names answer.
  final bool committed;
}

/// The domain value produced by a valid scaffold setup submission.
final class PluginCreationSetup {
  PluginCreationSetup({
    required this.packageName,
    required this.target,
    this.parent,
    this.pluginDirectory,
    required this.destination,
    required List<String> skillNames,
    required List<String> agentNames,
    required List<String> mcpServerNames,
    this.committedSkillCount = 0,
    this.committedAgentCount = 0,
    this.committedMcpServerCount = 0,
  }) : skillNames = List<String>.unmodifiable(skillNames),
       agentNames = List<String>.unmodifiable(agentNames),
       mcpServerNames = List<String>.unmodifiable(mcpServerNames);

  /// The fixed positional package name.
  final String packageName;

  /// The selected package target.
  final PluginTarget target;

  /// The normalized absolute parent directory in dedicated-directory mode;
  /// null when [pluginDirectory] selects the plugin root directly.
  final String? parent;

  /// The normalized absolute plugin root directory in `--cwd` mode: the
  /// package tree merges into this existing directory instead of a dedicated
  /// `<parent>/<package-name>/` folder. Null in dedicated-directory mode.
  final String? pluginDirectory;

  /// The normalized absolute package destination the tree is published into.
  final String destination;

  /// Skill names in authoring order: committed flag order, then setup order.
  final List<String> skillNames;

  /// Agent names in authoring order: committed flag order, then setup order.
  final List<String> agentNames;

  /// MCP server names in authoring order: committed flag order, then setup
  /// order.
  final List<String> mcpServerNames;

  /// How many leading [skillNames] were command-line commitments.
  final int committedSkillCount;

  /// How many leading [agentNames] were command-line commitments.
  final int committedAgentCount;

  /// How many leading [mcpServerNames] were command-line commitments.
  final int committedMcpServerCount;

  /// Every resource in strict Skills → Agents → MCP authoring order.
  List<PluginCreationResourceName> get resourcesInAuthoringOrder {
    return List<PluginCreationResourceName>.unmodifiable(
      <PluginCreationResourceName>[
        for (var index = 0; index < skillNames.length; index++)
          PluginCreationResourceName(
            type: PluginCreationResourceType.skill,
            name: skillNames[index],
            committed: index < committedSkillCount,
          ),
        for (var index = 0; index < agentNames.length; index++)
          PluginCreationResourceName(
            type: PluginCreationResourceType.agent,
            name: agentNames[index],
            committed: index < committedAgentCount,
          ),
        for (var index = 0; index < mcpServerNames.length; index++)
          PluginCreationResourceName(
            type: PluginCreationResourceType.mcpServer,
            name: mcpServerNames[index],
            committed: index < committedMcpServerCount,
          ),
      ],
    );
  }
}

/// Fixed values supplied before the setup form starts.
final class PluginScaffoldSetupSeed {
  PluginScaffoldSetupSeed({
    required String packageName,
    this.target,
    this.parent,
    this.explicitParent = false,
    this.cwd = false,
    List<String> committedSkillNames = const <String>[],
    List<String> committedAgentNames = const <String>[],
    List<String> committedMcpServerNames = const <String>[],
  }) : packageName = packageName.trim(),
       committedSkillNames = List<String>.unmodifiable(
         committedSkillNames.map((name) => name.trim()),
       ),
       committedAgentNames = List<String>.unmodifiable(
         committedAgentNames.map((name) => name.trim()),
       ),
       committedMcpServerNames = List<String>.unmodifiable(
         committedMcpServerNames.map((name) => name.trim()),
       );

  /// The required positional package name.
  final String packageName;

  /// The fixed `--target` pre-answer, when supplied.
  final PluginTarget? target;

  /// The fixed `--parent` pre-answer, when supplied.
  final String? parent;

  /// Whether [parent] came from an explicit `--parent` rather than a harness
  /// default. Occupied destinations under explicit parents are usage errors;
  /// interactive answers are field validation errors instead.
  final bool explicitParent;

  /// Whether `--cwd` selected the current working directory as the plugin
  /// root. Mutually exclusive with an explicit `--parent`.
  final bool cwd;

  /// Names committed through repeated `--skill` flags, in flag order.
  final List<String> committedSkillNames;

  /// Names committed through repeated `--agent` flags, in flag order.
  final List<String> committedAgentNames;

  /// Names committed through repeated `--mcp` flags, in flag order.
  final List<String> committedMcpServerNames;
}

/// Raw application-level answers extracted from a fixed form submission.
///
/// Scalar extraction has already been type-checked by the composition layer;
/// trimming, blank semantics, newline parsing and validation remain owned by
/// the service.
final class PluginScaffoldSetupAnswers {
  const PluginScaffoldSetupAnswers({
    this.target,
    this.parent = '',
    this.additionalSkillNames = '',
    this.additionalAgentNames = '',
    this.additionalMcpServerNames = '',
  });

  /// The selected target, or null when unanswered or fixed by the seed.
  final PluginTarget? target;

  /// The raw parent answer. Blank means the current-directory default.
  final String parent;

  /// Raw newline-delimited additional Skill names.
  final String additionalSkillNames;

  /// Raw newline-delimited additional Agent names.
  final String additionalAgentNames;

  /// Raw newline-delimited additional MCP server names.
  final String additionalMcpServerNames;
}

/// A UI-independent validation failure of the setup answers.
final class PluginSetupValidationIssue {
  const PluginSetupValidationIssue({
    required this.message,
    required this.code,
    this.label,
  });

  /// Human-readable problem text.
  final String message;

  /// Machine-readable validation category.
  final String code;

  /// The stable field label this issue targets, when one exists.
  final String? label;
}

/// Base type for setup resolution results.
sealed class PluginScaffoldSetupResolution {
  const PluginScaffoldSetupResolution();
}

/// The setup answers are valid and converted to domain values.
final class PluginScaffoldSetupAccepted extends PluginScaffoldSetupResolution {
  const PluginScaffoldSetupAccepted(this.setup);

  /// The converted setup domain value.
  final PluginCreationSetup setup;
}

/// The setup answers are invalid; every answer remains owned by the form.
final class PluginScaffoldSetupRejected extends PluginScaffoldSetupResolution {
  PluginScaffoldSetupRejected(List<PluginSetupValidationIssue> issues)
    : issues = List<PluginSetupValidationIssue>.unmodifiable(issues);

  /// Validation issues in deterministic detection order.
  final List<PluginSetupValidationIssue> issues;
}
