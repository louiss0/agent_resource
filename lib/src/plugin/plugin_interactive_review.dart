/// Stable row labels of the fixed interactive publication review.
const pluginReviewTargetLabel = 'Target';
const pluginReviewDestinationLabel = 'Destination';
const pluginReviewPackageNameLabel = 'Package name';
const pluginReviewSkillCountLabel = 'Skill count';
const pluginReviewSkillNamesLabel = 'Skill names';
const pluginReviewAgentCountLabel = 'Agent count';
const pluginReviewAgentNamesLabel = 'Agent names';
const pluginReviewMcpServerCountLabel = 'MCP server count';
const pluginReviewMcpServerNamesLabel = 'MCP server names';
const pluginReviewAssetPathsLabel = 'Asset paths';
const pluginReviewMetadataSummaryLabel = 'Metadata summary';
const pluginReviewValidationLabel = 'Validation';
const pluginReviewWarningsLabel = 'Warnings';
const pluginReviewSupportingFileCountsLabel = 'Supporting files';

/// The compact, value-conscious data shown by the final fixed review.
///
/// This type deliberately carries paths, names, counts, validation outcomes,
/// warnings and metadata presence summaries only. It has no field for instruction bodies,
/// file bytes, environment values, header values, credentials, or a plan
/// fingerprint, so a review cannot accidentally render them.
final class PluginInteractiveReview {
  const PluginInteractiveReview({
    required this.targetSpelling,
    required this.destination,
    required this.packageName,
    this.skillNames = const <String>[],
    this.agentNames = const <String>[],
    this.mcpServerNames = const <String>[],
    this.assetPaths = const <String>[],
    this.metadataSummary = const <String>[],
    required this.validationSummary,
    this.warnings = const <String>[],
    this.supportingFileCounts = const <String, int>{},
    this.mergesIntoExistingDirectory = false,
  });

  /// The user-facing target spelling (`generic`, `claude`, `antigravity`).
  final String targetSpelling;

  /// The exact normalized package destination.
  final String destination;

  /// The manifest package name.
  final String packageName;

  /// Authored Skill names in authoring order.
  final List<String> skillNames;

  /// Authored Agent names in authoring order.
  final List<String> agentNames;

  /// Authored MCP server names in authoring order.
  final List<String> mcpServerNames;

  /// Package-relative paths of copied asset files.
  final List<String> assetPaths;

  /// Present metadata field names/counts in declaration order. Entries never
  /// carry metadata values; author details and keywords are summarized only.
  final List<String> metadataSummary;

  /// A concise static-validation outcome such as `valid (0 errors, 1 warning)`.
  final String validationSummary;

  /// Value-free validation warning summaries.
  final List<String> warnings;

  /// Supporting-file counts by category (`scripts`, `references`, `assets`).
  final Map<String, int> supportingFileCounts;

  /// Whether publication merges the package into an existing non-empty
  /// directory rather than creating a dedicated `<parent>/<name>/` folder.
  ///
  /// This is a boolean outcome only: the review never lists directory
  /// contents, so unrelated entries and file bytes cannot leak into the
  /// fixed review.
  final bool mergesIntoExistingDirectory;

  /// The fixed values handed to `FormReview.fixed`.
  ///
  /// Zero-resource categories are omitted to keep the review compact. Rows
  /// that are meaningful even when empty — assets, warnings and
  /// supporting-file counts — remain present with empty collection values.
  Map<String, Object?> fixedValues() {
    return <String, Object?>{
      pluginReviewTargetLabel: targetSpelling,
      pluginReviewDestinationLabel: destination,
      pluginReviewPackageNameLabel: packageName,
      if (skillNames.isNotEmpty) ...<String, Object?>{
        pluginReviewSkillCountLabel: skillNames.length,
        pluginReviewSkillNamesLabel: List<String>.unmodifiable(skillNames),
      },
      if (agentNames.isNotEmpty) ...<String, Object?>{
        pluginReviewAgentCountLabel: agentNames.length,
        pluginReviewAgentNamesLabel: List<String>.unmodifiable(agentNames),
      },
      if (mcpServerNames.isNotEmpty) ...<String, Object?>{
        pluginReviewMcpServerCountLabel: mcpServerNames.length,
        pluginReviewMcpServerNamesLabel: List<String>.unmodifiable(
          mcpServerNames,
        ),
      },
      pluginReviewAssetPathsLabel: List<String>.unmodifiable(assetPaths),
      pluginReviewMetadataSummaryLabel: List<String>.unmodifiable(
        metadataSummary,
      ),
      pluginReviewValidationLabel: validationSummary,
      pluginReviewWarningsLabel: List<String>.unmodifiable(warnings),
      pluginReviewSupportingFileCountsLabel: Map<String, int>.unmodifiable(
        supportingFileCounts,
      ),
    };
  }
}
