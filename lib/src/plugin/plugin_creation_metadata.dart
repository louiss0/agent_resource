import 'plugin_package_source.dart';
import 'plugin_target.dart';

/// Stable human-readable submission labels of the opt-in shared metadata section.
const metadataGateLabel = 'Configure shared metadata?';
const metadataVersionLabel = 'Version';
const metadataDescriptionLabel = 'Description';
const metadataAuthorNameLabel = 'Author name';
const metadataAuthorEmailLabel = 'Author email';
const metadataAuthorUrlLabel = 'Author URL';
const metadataHomepageLabel = 'Homepage';
const metadataRepositoryLabel = 'Repository';
const metadataLicenseLabel = 'License';
const metadataKeywordsLabel = 'Keywords, one per line';

/// Stable human-readable submission labels of the opt-in target presentation section.
const presentationGateLabel = 'Configure target presentation?';
const presentationDisplayNameLabel = 'Display name';
const presentationIconPackagePathLabel = 'Icon package path';
const presentationIconSourceLabel = 'Icon source file';
const presentationDocumentationUrlLabel = 'Documentation URL';
const presentationSupportUrlLabel = 'Support URL';
const presentationPrivacyPolicyUrlLabel = 'Privacy-policy URL';
const presentationTermsOfServiceUrlLabel = 'Terms-of-service URL';
const presentationLogoPackagePathLabel = 'Logo package path';
const presentationLogoSourceLabel = 'Logo source file';
const presentationSuggestedPromptsLabel = 'Suggested prompts, one per line';

/// The conventional editable Claude icon package path.
const conventionalClaudeIconPackagePath = './assets/icon.png';

/// The conventional editable Antigravity logo package path.
const conventionalAntigravityLogoPackagePath = 'assets/logo.png';

/// Fixed package and positional-argument values supplied before the optional
/// metadata/presentation sections start.
final class PluginMetadataPresentationSeed {
  PluginMetadataPresentationSeed({
    required String packageName,
    String? description,
    required this.target,
  }) : packageName = packageName.trim(),
       description = description?.trim();

  /// The fixed positional package name.
  final String packageName;

  /// The positional description seed. Blank means absent.
  final String? description;

  /// The already selected target.
  final PluginTarget target;
}

/// Raw shared-metadata answers extracted from a fixed form submission.
final class PluginMetadataAnswers {
  const PluginMetadataAnswers({
    this.configure = false,
    this.version = '',
    this.description = '',
    this.authorName = '',
    this.authorEmail = '',
    this.authorUrl = '',
    this.homepage = '',
    this.repository = '',
    this.license = '',
    this.keywords = '',
  });

  /// Whether the opt-in metadata gate was accepted.
  final bool configure;

  /// Raw optional scalar/list answers in declaration order.
  final String version;
  final String description;
  final String authorName;
  final String authorEmail;
  final String authorUrl;
  final String homepage;
  final String repository;
  final String license;

  /// Raw newline-delimited keywords.
  final String keywords;
}

/// Raw target-presentation answers extracted from a fixed form submission.
///
/// File-picker values are reduced to path strings by the composition layer;
/// this type remains independent of Noctua.
final class PluginPresentationAnswers {
  const PluginPresentationAnswers({
    this.configure = false,
    this.displayName = '',
    this.iconPackagePath = '',
    this.iconSourcePath,
    this.documentationUrl = '',
    this.supportUrl = '',
    this.privacyPolicyUrl = '',
    this.termsOfServiceUrl = '',
    this.logoPackagePath = '',
    this.logoSourcePath,
    this.suggestedPrompts = '',
  });

  /// Whether the opt-in presentation gate was accepted.
  final bool configure;

  /// The optional human-facing display name.
  final String displayName;

  /// Claude's editable package icon reference.
  final String iconPackagePath;

  /// The selected local icon source path.
  final String? iconSourcePath;

  /// Claude URL fields.
  final String documentationUrl;
  final String supportUrl;
  final String privacyPolicyUrl;
  final String termsOfServiceUrl;

  /// Antigravity's editable package logo reference.
  final String logoPackagePath;

  /// The selected local logo source path.
  final String? logoSourcePath;

  /// Raw newline-delimited Antigravity suggested prompts.
  final String suggestedPrompts;
}

/// The emitter-compatible result of the metadata and presentation sections.
final class PluginCreationMetadataPresentation {
  const PluginCreationMetadataPresentation({
    required this.metadata,
    this.presentation,
  });

  /// Shared manifest metadata, always carrying at least the package name.
  final PluginMetadata metadata;

  /// Target presentation, or null when declined, unsupported, or entirely
  /// blank after the gate was accepted.
  final PluginTargetPresentation? presentation;
}

/// A UI-independent validation failure in the metadata/presentation chain.
final class PluginMetadataPresentationIssue {
  const PluginMetadataPresentationIssue({
    required this.message,
    required this.code,
    this.label,
  });

  /// Human-readable problem text. Messages name rules and paths only; they
  /// never echo file contents or secret values.
  final String message;

  /// Machine-readable validation category.
  final String code;

  /// The stable field label this issue targets, when one exists.
  final String? label;
}

/// Base type for shared-metadata resolution.
sealed class PluginMetadataResolution {
  const PluginMetadataResolution();
}

/// Metadata answers are valid and converted to emitter-compatible values.
final class PluginMetadataAccepted extends PluginMetadataResolution {
  const PluginMetadataAccepted(this.metadata);

  /// The converted metadata value.
  final PluginMetadata metadata;
}

/// Metadata answers are invalid; form answers remain owned by Noctua.
final class PluginMetadataRejected extends PluginMetadataResolution {
  PluginMetadataRejected(List<PluginMetadataPresentationIssue> issues)
    : issues = List<PluginMetadataPresentationIssue>.unmodifiable(issues);

  /// Validation issues in deterministic detection order.
  final List<PluginMetadataPresentationIssue> issues;
}

/// Base type for target-presentation resolution.
sealed class PluginPresentationResolution {
  const PluginPresentationResolution();
}

/// Presentation answers are valid and converted to emitter-compatible values.
final class PluginPresentationAccepted extends PluginPresentationResolution {
  const PluginPresentationAccepted(this.presentation);

  /// The converted target presentation, or null when nothing is emitted.
  final PluginTargetPresentation? presentation;
}

/// Presentation answers are invalid; form answers remain owned by Noctua.
final class PluginPresentationRejected extends PluginPresentationResolution {
  PluginPresentationRejected(List<PluginMetadataPresentationIssue> issues)
    : issues = List<PluginMetadataPresentationIssue>.unmodifiable(issues);

  /// Validation issues in deterministic detection order.
  final List<PluginMetadataPresentationIssue> issues;
}
