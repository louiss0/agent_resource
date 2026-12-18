import 'package:nocterm/nocterm.dart';
import 'package:noctua/noctua.dart';

import '../../services/plugin_metadata_presentation_service.dart';
import '../plugin_creation_metadata.dart';
import '../plugin_package_source.dart';
import '../plugin_target.dart';
import 'noctua_form_session_adapter.dart';

/// Builds and interprets the opt-in metadata and target-presentation forms.
///
/// This is composition-layer code and is the only part of the section chain
/// that imports Nocterm/Noctua. Validation, newline-list conversion, strict
/// URL rules, asset admission and copy planning remain in UI-independent
/// services. The optional sections are separate small paginated forms because
/// Noctua field-set cardinality is fixed at construction time; the interaction
/// contract explicitly permits splitting at optional-section boundaries.
final class PluginMetadataPresentationForm {
  const PluginMetadataPresentationForm({
    required this.seed,
    required this.service,
  });

  /// Fixed package, positional-description and target values.
  final PluginMetadataPresentationSeed seed;

  /// The UI-independent validation and conversion service.
  final PluginMetadataPresentationService service;

  /// Whether the selected target has a presentation form at all.
  bool get hasPresentationForm => seed.target.supportsPresentation;

  /// The chain steps in logical section order.
  List<NoctuaPaginatedFormStep> steps() => <NoctuaPaginatedFormStep>[
    NoctuaFormStep<PluginMetadata>(
      buildForm: (priorValues, onSuccess) =>
          buildMetadataForm(onSuccess: onSuccess),
      interpret: interpretMetadataSubmission,
    ),
    if (hasPresentationForm)
      NoctuaFormStep<PluginTargetPresentation?>(
        buildForm: (priorValues, onSuccess) =>
            buildPresentationForm(onSuccess: onSuccess),
        interpret: interpretPresentationSubmission,
      ),
  ];

  /// Runs metadata and, when supported, target presentation through [adapter].
  Future<FormSessionResult<PluginCreationMetadataPresentation>> run(
    NoctuaFormSessionAdapter adapter,
  ) async {
    final metadataResult = await adapter.runPaginatedForm<PluginMetadata>(
      buildForm: (onSuccess) => buildMetadataForm(onSuccess: onSuccess),
      interpret: interpretMetadataSubmission,
    );
    if (metadataResult.isCancelled) {
      return FormSessionResult.cancelled();
    }
    if (!metadataResult.isComplete) {
      return FormSessionResult.incomplete();
    }

    PluginTargetPresentation? presentation;
    if (hasPresentationForm) {
      final presentationResult = await adapter
          .runPaginatedForm<PluginTargetPresentation?>(
            buildForm: (onSuccess) =>
                buildPresentationForm(onSuccess: onSuccess),
            interpret: interpretPresentationSubmission,
          );
      if (presentationResult.isCancelled) {
        return FormSessionResult.cancelled();
      }
      if (!presentationResult.isComplete) {
        return FormSessionResult.incomplete();
      }
      presentation = presentationResult.value;
    }
    return FormSessionResult.completed(
      PluginCreationMetadataPresentation(
        metadata: metadataResult.value!,
        presentation: presentation,
      ),
    );
  }

  /// Builds the shared-metadata gate and detail form.
  PaginatedForm buildMetadataForm({
    required SubmissionSuccessHandler<Map<String, Object?>> onSuccess,
    FormController? controller,
  }) {
    return PaginatedForm(
      controller: controller,
      onSuccess: onSuccess,
      validate: validateMetadataSubmission,
      feedbackValidator: validateMetadataSubmission,
      submitLabel: 'Continue',
      fieldSets: <FieldSet>[
        FieldSet(
          name: 'Shared metadata',
          children: <Component>[
            const FormNote(
              'Optional package metadata. Blank answers are omitted.',
            ),
            const CheckboxField(label: metadataGateLabel),
            _FormAnswerBuilder(
              builder: (context, values) {
                if (values[metadataGateLabel] != true) {
                  return const SizedBox.shrink();
                }
                return Column(
                  children: <Component>[
                    const TextInput(label: metadataVersionLabel),
                    TextInput(
                      label: metadataDescriptionLabel,
                      initialValue: seed.description ?? '',
                    ),
                    const TextInput(label: metadataAuthorNameLabel),
                    const TextInput(label: metadataAuthorEmailLabel),
                    const TextInput(label: metadataAuthorUrlLabel),
                    const TextInput(label: metadataHomepageLabel),
                    const TextInput(label: metadataRepositoryLabel),
                    const TextInput(label: metadataLicenseLabel),
                    const MultilineTextInput(label: metadataKeywordsLabel),
                  ],
                );
              },
            ),
          ],
        ),
      ],
    );
  }

  /// Builds the target-presentation gate and detail form.
  ///
  /// The generic target has no documented presentation surface; callers use
  /// [hasPresentationForm] or [steps] rather than building this form there.
  PaginatedForm buildPresentationForm({
    required SubmissionSuccessHandler<Map<String, Object?>> onSuccess,
    FormController? controller,
  }) {
    if (!hasPresentationForm) {
      throw StateError('The generic target has no target presentation form.');
    }
    return PaginatedForm(
      controller: controller,
      onSuccess: onSuccess,
      validate: validatePresentationSubmission,
      feedbackValidator: validatePresentationSubmission,
      submitLabel: 'Continue',
      fieldSets: <FieldSet>[
        FieldSet(
          name: 'Target presentation',
          children: <Component>[
            const FormNote(
              'Optional harness presentation. Blank answers are omitted.',
            ),
            const CheckboxField(label: presentationGateLabel),
            _FormAnswerBuilder(
              builder: (context, values) {
                if (values[presentationGateLabel] != true) {
                  return const SizedBox.shrink();
                }
                return Column(
                  children: <Component>[
                    const TextInput(label: presentationDisplayNameLabel),
                    if (seed.target == PluginTarget.claude) ...<Component>[
                      const TextInput(
                        label: presentationIconPackagePathLabel,
                        initialValue: conventionalClaudeIconPackagePath,
                      ),
                      _assetPickerWhenReferenced(
                        packagePathLabel: presentationIconPackagePathLabel,
                        sourceLabel: presentationIconSourceLabel,
                      ),
                      const TextInput(label: presentationDocumentationUrlLabel),
                      const TextInput(label: presentationSupportUrlLabel),
                      const TextInput(label: presentationPrivacyPolicyUrlLabel),
                      const TextInput(
                        label: presentationTermsOfServiceUrlLabel,
                      ),
                    ] else ...<Component>[
                      const TextInput(
                        label: presentationLogoPackagePathLabel,
                        initialValue: conventionalAntigravityLogoPackagePath,
                      ),
                      _assetPickerWhenReferenced(
                        packagePathLabel: presentationLogoPackagePathLabel,
                        sourceLabel: presentationLogoSourceLabel,
                      ),
                      const MultilineTextInput(
                        label: presentationSuggestedPromptsLabel,
                      ),
                    ],
                  ],
                );
              },
            ),
          ],
        ),
      ],
    );
  }

  /// Shows a file picker exactly while its package-path reference is nonblank.
  Component _assetPickerWhenReferenced({
    required String packagePathLabel,
    required String sourceLabel,
  }) {
    return _FormAnswerBuilder(
      builder: (context, values) {
        final rawPath = values[packagePathLabel];
        if (rawPath is! String || rawPath.trim().isEmpty) {
          return const SizedBox.shrink();
        }
        return SingleFilePickerField(
          label: sourceLabel,
          selectionKind: FileSelectionKind.file,
        );
      },
    );
  }

  /// Extracts raw metadata answers from Noctua's fixed map.
  PluginMetadataAnswers metadataAnswersFromSubmission(
    Map<String, Object?> submission,
  ) {
    return PluginMetadataAnswers(
      configure: _boolValue(submission, metadataGateLabel),
      version: _stringValue(submission, metadataVersionLabel),
      description: _stringValue(submission, metadataDescriptionLabel),
      authorName: _stringValue(submission, metadataAuthorNameLabel),
      authorEmail: _stringValue(submission, metadataAuthorEmailLabel),
      authorUrl: _stringValue(submission, metadataAuthorUrlLabel),
      homepage: _stringValue(submission, metadataHomepageLabel),
      repository: _stringValue(submission, metadataRepositoryLabel),
      license: _stringValue(submission, metadataLicenseLabel),
      keywords: _stringValue(submission, metadataKeywordsLabel),
    );
  }

  /// Extracts raw presentation answers from Noctua's fixed map.
  PluginPresentationAnswers presentationAnswersFromSubmission(
    Map<String, Object?> submission,
  ) {
    return PluginPresentationAnswers(
      configure: _boolValue(submission, presentationGateLabel),
      displayName: _stringValue(submission, presentationDisplayNameLabel),
      iconPackagePath: _stringValue(
        submission,
        presentationIconPackagePathLabel,
      ),
      iconSourcePath: _filePathValue(submission, presentationIconSourceLabel),
      documentationUrl: _stringValue(
        submission,
        presentationDocumentationUrlLabel,
      ),
      supportUrl: _stringValue(submission, presentationSupportUrlLabel),
      privacyPolicyUrl: _stringValue(
        submission,
        presentationPrivacyPolicyUrlLabel,
      ),
      termsOfServiceUrl: _stringValue(
        submission,
        presentationTermsOfServiceUrlLabel,
      ),
      logoPackagePath: _stringValue(
        submission,
        presentationLogoPackagePathLabel,
      ),
      logoSourcePath: _filePathValue(submission, presentationLogoSourceLabel),
      suggestedPrompts: _stringValue(
        submission,
        presentationSuggestedPromptsLabel,
      ),
    );
  }

  /// Validates metadata through the domain service and maps failures to
  /// label-targeted Noctua issues.
  ValidationResult validateMetadataSubmission(Map<String, Object?> submission) {
    final resolution = service.resolveMetadata(
      seed,
      metadataAnswersFromSubmission(submission),
    );
    return switch (resolution) {
      PluginMetadataAccepted() => const ValidationSuccess(),
      PluginMetadataRejected(:final issues) => ValidationFailure(
        <ValidationIssue>[
          for (final issue in issues)
            ValidationIssue(
              label: issue.label,
              code: issue.code,
              message: issue.message,
            ),
        ],
      ),
    };
  }

  /// Validates presentation through the domain service and maps failures to
  /// label-targeted Noctua issues.
  ValidationResult validatePresentationSubmission(
    Map<String, Object?> submission,
  ) {
    final resolution = service.resolvePresentation(
      seed,
      presentationAnswersFromSubmission(submission),
    );
    return switch (resolution) {
      PluginPresentationAccepted() => const ValidationSuccess(),
      PluginPresentationRejected(:final issues) => ValidationFailure(
        <ValidationIssue>[
          for (final issue in issues)
            ValidationIssue(
              label: issue.label,
              code: issue.code,
              message: issue.message,
            ),
        ],
      ),
    };
  }

  /// Converts an already validated metadata submission.
  PluginMetadata interpretMetadataSubmission(Map<String, Object?> submission) {
    final resolution = service.resolveMetadata(
      seed,
      metadataAnswersFromSubmission(submission),
    );
    if (resolution is PluginMetadataAccepted) return resolution.metadata;
    final rejected = resolution as PluginMetadataRejected;
    throw StateError(
      'Cannot interpret invalid metadata answers: '
      '${rejected.issues.map((issue) => issue.code).join(', ')}',
    );
  }

  /// Converts an already validated presentation submission.
  PluginTargetPresentation? interpretPresentationSubmission(
    Map<String, Object?> submission,
  ) {
    final resolution = service.resolvePresentation(
      seed,
      presentationAnswersFromSubmission(submission),
    );
    if (resolution is PluginPresentationAccepted) {
      return resolution.presentation;
    }
    final rejected = resolution as PluginPresentationRejected;
    throw StateError(
      'Cannot interpret invalid presentation answers: '
      '${rejected.issues.map((issue) => issue.code).join(', ')}',
    );
  }

  static String _stringValue(Map<String, Object?> submission, String label) {
    final value = submission[label];
    return value is String ? value : '';
  }

  static bool _boolValue(Map<String, Object?> submission, String label) =>
      submission[label] == true;

  static String? _filePathValue(Map<String, Object?> submission, String label) {
    final value = submission[label];
    if (value is FilePathValue) return value.path;
    if (value is String && value.trim().isNotEmpty) return value;
    return null;
  }
}

/// Rebuilds when any answer in the ambient form changes.
///
/// Optional sections use this seam to mount or unmount detail fields from one
/// small paginated form. Hidden fields are unmounted, so they contribute no
/// submission entry and are neither validated nor emitted.
final class _FormAnswerBuilder extends StatefulComponent {
  const _FormAnswerBuilder({required this.builder});

  final Component Function(BuildContext context, Map<String, Object?> values)
  builder;

  @override
  State<_FormAnswerBuilder> createState() => _FormAnswerBuilderState();
}

final class _FormAnswerBuilderState extends State<_FormAnswerBuilder> {
  FormController? _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = FormScope.maybeOf(context);
    if (identical(controller, _controller)) return;
    _controller?.removeAnswerChangeListener(_handleAnswerChange);
    _controller = controller;
    controller?.addAnswerChangeListener(_handleAnswerChange);
  }

  @override
  void dispose() {
    _controller?.removeAnswerChangeListener(_handleAnswerChange);
    _controller = null;
    super.dispose();
  }

  void _handleAnswerChange(FormAnswerChange change) {
    if (mounted) setState(() {});
  }

  @override
  Component build(BuildContext context) {
    return component.builder(
      context,
      _controller?.snapshot() ?? const <String, Object?>{},
    );
  }
}
