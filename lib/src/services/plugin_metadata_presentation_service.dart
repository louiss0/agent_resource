import '../plugin/newline_list_parser.dart';
import '../plugin/plugin_creation_metadata.dart';
import '../plugin/plugin_creation_validation.dart';
import '../plugin/plugin_package_source.dart';
import '../plugin/plugin_target.dart';
import 'plugin_presentation_asset_service.dart';

/// Validates and converts the opt-in metadata and target-presentation form
/// sections without importing UI packages.
///
/// Declined gates and irrelevant target fields are neither validated nor
/// emitted. Accepted sections trim ordinary scalars, omit blank optional
/// answers, parse newline lists in authored order, and return the same
/// [PluginMetadata] / [PluginTargetPresentation] model types consumed by the
/// package emitter. Presentation asset admission is delegated to
/// [PluginPresentationAssetService], so copy planning remains regular-file,
/// link, path-safety and budget aware.
final class PluginMetadataPresentationService {
  const PluginMetadataPresentationService({
    PluginPresentationAssetService assetService =
        const PluginPresentationAssetService(),
  }) : _assetService = assetService;

  final PluginPresentationAssetService _assetService;

  /// Validates and converts the shared-metadata section.
  PluginMetadataResolution resolveMetadata(
    PluginMetadataPresentationSeed seed,
    PluginMetadataAnswers answers,
  ) {
    final seededDescription = _blankToNull(seed.description ?? '');
    if (!answers.configure) {
      return PluginMetadataAccepted(
        PluginMetadata(name: seed.packageName, description: seededDescription),
      );
    }

    final issues = <PluginMetadataPresentationIssue>[];
    final authorName = _blankToNull(answers.authorName);
    final authorEmail = _blankToNull(answers.authorEmail);
    final authorUrl = _blankToNull(answers.authorUrl);
    if (authorName == null && (authorEmail != null || authorUrl != null)) {
      issues.add(
        const PluginMetadataPresentationIssue(
          label: metadataAuthorNameLabel,
          code: 'author-name-required',
          message: 'Author email and author URL require an author name.',
        ),
      );
    }

    final keywordParse = parseNewlineList(answers.keywords);
    if (keywordParse.hasDuplicates) {
      issues.add(
        const PluginMetadataPresentationIssue(
          label: metadataKeywordsLabel,
          code: 'duplicate-keyword',
          message: 'Keywords must not contain duplicate entries.',
        ),
      );
    }

    if (issues.isNotEmpty) return PluginMetadataRejected(issues);
    return PluginMetadataAccepted(
      PluginMetadata(
        name: seed.packageName,
        version: _blankToNull(answers.version),
        description: _blankToNull(answers.description),
        author: authorName == null
            ? null
            : PluginAuthor(
                name: authorName,
                email: authorEmail,
                url: authorUrl,
              ),
        homepage: _blankToNull(answers.homepage),
        repository: _blankToNull(answers.repository),
        license: _blankToNull(answers.license),
        keywords: keywordParse.isBlank ? null : keywordParse.entries,
      ),
    );
  }

  /// Validates and converts the target-presentation section.
  PluginPresentationResolution resolvePresentation(
    PluginMetadataPresentationSeed seed,
    PluginPresentationAnswers answers,
  ) {
    if (!answers.configure || !seed.target.supportsPresentation) {
      return const PluginPresentationAccepted(null);
    }
    final issues = <PluginMetadataPresentationIssue>[];
    final selections = <PluginPresentationAssetSelection>[];

    final displayName = _blankToNull(answers.displayName);
    PluginPresentationAsset? icon;
    PluginPresentationAsset? logo;
    String? documentationUrl;
    String? supportUrl;
    String? privacyPolicyUrl;
    String? termsOfServiceUrl;
    List<String>? suggestedPrompts;

    switch (seed.target) {
      case PluginTarget.portable:
        return const PluginPresentationAccepted(null);
      case PluginTarget.claude:
        final packagePath = answers.iconPackagePath.trim();
        final sourcePath = answers.iconSourcePath?.trim() ?? '';
        if (packagePath.isNotEmpty) {
          if (sourcePath.isEmpty) {
            issues.add(
              const PluginMetadataPresentationIssue(
                label: presentationIconSourceLabel,
                code: 'asset-source-required',
                message:
                    'Select the local source file for the referenced icon.',
              ),
            );
          } else {
            selections.add(
              PluginPresentationAssetSelection(
                role: PluginPresentationAssetRole.icon,
                packagePath: packagePath,
                sourcePath: sourcePath,
              ),
            );
          }
        }
        documentationUrl = _strictOptionalUrl(
          answers.documentationUrl,
          label: presentationDocumentationUrlLabel,
          fieldName: 'documentation URL',
          issues: issues,
        );
        supportUrl = _strictOptionalUrl(
          answers.supportUrl,
          label: presentationSupportUrlLabel,
          fieldName: 'support URL',
          issues: issues,
        );
        privacyPolicyUrl = _strictOptionalUrl(
          answers.privacyPolicyUrl,
          label: presentationPrivacyPolicyUrlLabel,
          fieldName: 'privacy-policy URL',
          issues: issues,
        );
        termsOfServiceUrl = _strictOptionalUrl(
          answers.termsOfServiceUrl,
          label: presentationTermsOfServiceUrlLabel,
          fieldName: 'terms-of-service URL',
          issues: issues,
        );
      case PluginTarget.antigravity:
        final packagePath = answers.logoPackagePath.trim();
        final sourcePath = answers.logoSourcePath?.trim() ?? '';
        if (packagePath.isNotEmpty) {
          if (sourcePath.isEmpty) {
            issues.add(
              const PluginMetadataPresentationIssue(
                label: presentationLogoSourceLabel,
                code: 'asset-source-required',
                message:
                    'Select the local source file for the referenced logo.',
              ),
            );
          } else {
            selections.add(
              PluginPresentationAssetSelection(
                role: PluginPresentationAssetRole.logo,
                packagePath: packagePath,
                sourcePath: sourcePath,
              ),
            );
          }
        }
        final promptParse = parseNewlineList(answers.suggestedPrompts);
        if (promptParse.hasDuplicates) {
          issues.add(
            const PluginMetadataPresentationIssue(
              label: presentationSuggestedPromptsLabel,
              code: 'duplicate-suggested-prompt',
              message: 'Suggested prompts must not contain duplicates.',
            ),
          );
        } else if (promptParse.entries.length > 3) {
          issues.add(
            const PluginMetadataPresentationIssue(
              label: presentationSuggestedPromptsLabel,
              code: 'too-many-suggested-prompts',
              message: 'At most three suggested prompts may be declared.',
            ),
          );
        } else if (!promptParse.isBlank) {
          suggestedPrompts = promptParse.entries;
        }
    }

    if (selections.isNotEmpty) {
      final copies = _assetService.planCopies(selections);
      if (copies is PluginPresentationAssetCopyAccepted) {
        icon = copies.plan.assetFor(PluginPresentationAssetRole.icon);
        logo = copies.plan.assetFor(PluginPresentationAssetRole.logo);
      } else {
        final rejected = copies as PluginPresentationAssetCopyRejected;
        for (final issue in rejected.issues) {
          issues.add(
            PluginMetadataPresentationIssue(
              label: _assetLabel(issue),
              code: issue.code,
              message: issue.message,
            ),
          );
        }
      }
    }

    if (issues.isNotEmpty) return PluginPresentationRejected(issues);
    final hasAnyValue =
        displayName != null ||
        icon != null ||
        documentationUrl != null ||
        supportUrl != null ||
        privacyPolicyUrl != null ||
        termsOfServiceUrl != null ||
        logo != null ||
        suggestedPrompts != null;
    if (!hasAnyValue) return const PluginPresentationAccepted(null);
    return PluginPresentationAccepted(
      PluginTargetPresentation(
        displayName: displayName,
        icon: icon,
        documentationUrl: documentationUrl,
        supportUrl: supportUrl,
        privacyPolicyUrl: privacyPolicyUrl,
        termsOfServiceUrl: termsOfServiceUrl,
        logo: logo,
        suggestedPrompts: suggestedPrompts,
      ),
    );
  }

  static String? _strictOptionalUrl(
    String value, {
    required String label,
    required String fieldName,
    required List<PluginMetadataPresentationIssue> issues,
  }) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    final error = strictPluginHttpsUrlError(trimmed);
    if (error != null) {
      issues.add(
        PluginMetadataPresentationIssue(
          label: label,
          code: 'invalid-url',
          message: 'The $fieldName is invalid: $error',
        ),
      );
      return null;
    }
    return trimmed;
  }

  static String _assetLabel(PluginPresentationAssetIssue issue) {
    return switch ((issue.role, issue.targetsPackagePath)) {
      (PluginPresentationAssetRole.icon, true) =>
        presentationIconPackagePathLabel,
      (PluginPresentationAssetRole.icon, false) => presentationIconSourceLabel,
      (PluginPresentationAssetRole.logo, true) =>
        presentationLogoPackagePathLabel,
      (PluginPresentationAssetRole.logo, false) => presentationLogoSourceLabel,
    };
  }

  static String? _blankToNull(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
