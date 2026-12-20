import 'package:nocterm/nocterm.dart';
import 'package:noctua/noctua.dart';

import '../../services/plugin_scaffold_setup_service.dart';
import '../plugin_creation_setup.dart';
import '../plugin_target.dart';
import 'noctua_form_session_adapter.dart';

/// Builds and interprets the scaffold setup `PaginatedForm`.
///
/// This class is composition-layer code and is therefore allowed to import
/// Nocterm/Noctua. All validation, conversion, ordering, parsing and
/// filesystem semantics are delegated to [PluginScaffoldSetupService], which
/// remains UI-independent.
final class PluginScaffoldSetupForm {
  const PluginScaffoldSetupForm({required this.seed, required this.service});

  /// Fixed positional and flag-supplied values.
  final PluginScaffoldSetupSeed seed;

  /// The UI-independent validation and conversion service.
  final PluginScaffoldSetupService service;

  /// Builds the two-field-set setup form.
  PaginatedForm build({
    required SubmissionSuccessHandler<Map<String, Object?>> onSuccess,
    FormController? controller,
  }) {
    return PaginatedForm(
      controller: controller,
      onSuccess: onSuccess,
      validate: validateSubmission,
      feedbackValidator: validateSubmission,
      submitLabel: 'Finish setup',
      fieldSets: <FieldSet>[
        FieldSet(name: 'Package', children: _packageChildren()),
        FieldSet(name: 'Resource commitments', children: _resourceChildren()),
      ],
    );
  }

  /// Runs this setup form through [adapter] and returns its domain result.
  Future<FormSessionResult<PluginCreationSetup>> run(
    NoctuaFormSessionAdapter adapter,
  ) {
    return adapter.runPaginatedForm<PluginCreationSetup>(
      buildForm: (onSuccess) => build(onSuccess: onSuccess),
      interpret: interpretSubmission,
    );
  }

  /// Validates a fixed submission through the UI-independent service and maps
  /// failures to label-targeted Noctua issues.
  ValidationResult validateSubmission(Map<String, Object?> submission) {
    final resolution = resolveSubmission(submission);
    return switch (resolution) {
      PluginScaffoldSetupAccepted() => const ValidationSuccess(),
      PluginScaffoldSetupRejected(:final issues) => ValidationFailure(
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

  /// Extracts raw application answers from Noctua's fixed label-keyed map.
  PluginScaffoldSetupAnswers answersFromSubmission(
    Map<String, Object?> submission,
  ) {
    return PluginScaffoldSetupAnswers(
      target: submission[setupTargetLabel] is PluginTarget
          ? submission[setupTargetLabel]! as PluginTarget
          : null,
      parent: _stringValue(submission, setupParentLabel),
      additionalSkillNames: _stringValue(
        submission,
        setupAdditionalSkillNamesLabel,
      ),
      additionalAgentNames: _stringValue(
        submission,
        setupAdditionalAgentNamesLabel,
      ),
      additionalMcpServerNames: _stringValue(
        submission,
        setupAdditionalMcpNamesLabel,
      ),
    );
  }

  /// Resolves a fixed submission without transforming validation failures.
  PluginScaffoldSetupResolution resolveSubmission(
    Map<String, Object?> submission,
  ) {
    return service.resolve(seed, answersFromSubmission(submission));
  }

  /// Converts an already validated fixed submission to setup domain values.
  ///
  /// Noctua calls this only after validation success in the normal adapter
  /// path. Direct callers receive a StateError if they bypass validation.
  PluginCreationSetup interpretSubmission(Map<String, Object?> submission) {
    final resolution = resolveSubmission(submission);
    if (resolution is PluginScaffoldSetupAccepted) return resolution.setup;
    final rejected = resolution as PluginScaffoldSetupRejected;
    throw StateError(
      'Cannot interpret an invalid scaffold setup submission: '
      '${rejected.issues.map((issue) => issue.code).join(', ')}',
    );
  }

  List<Component> _packageChildren() {
    final fixedTarget = seed.target;
    final fixedParent = seed.parent;
    final useCurrentDirectory = seed.cwd;
    return <Component>[
      const FormNote(
        'Author fresh Skills, Agents, and MCP server entries into one package.',
        label: 'Plugin scaffold',
      ),
      FormNote('Plugin name: ${seed.packageName}'),
      if (fixedTarget != null)
        FormNote('Target: ${pluginCreationTargetLabel(fixedTarget)}')
      else
        Select<PluginTarget>(
          label: setupTargetLabel,
          horizontal: true,
          options: const <ChoiceOption<PluginTarget>>[
            ChoiceOption(value: PluginTarget.portable, label: 'Generic'),
            ChoiceOption(value: PluginTarget.claude, label: 'Claude'),
            ChoiceOption(value: PluginTarget.antigravity, label: 'Antigravity'),
          ],
        ),
      if (useCurrentDirectory) ...<Component>[
        FormNote('Plugin directory: ${service.defaultParent}'),
        FormNote('Destination: ${service.defaultParent}'),
      ] else ...<Component>[
        if (fixedParent != null)
          FormNote('Parent directory: ${fixedParent.trim()}')
        else
          TextInput(
            label: setupParentLabel,
            initialValue: service.defaultParent,
          ),
        if (fixedParent != null)
          FormNote(
            'Destination: '
            '${service.destinationPreview(fixedParent, seed.packageName)}',
          )
        else
          _FormAnswerBuilder(
            builder: (context, values) {
              final rawParent = values[setupParentLabel];
              final parent = rawParent is String && rawParent.trim().isNotEmpty
                  ? rawParent
                  : service.defaultParent;
              return FormNote(
                'Destination: ${service.destinationPreview(parent, seed.packageName)}',
              );
            },
          ),
      ],
    ];
  }

  List<Component> _resourceChildren() {
    return <Component>[
      FormNote(_committedText(), label: 'Committed resource names'),
      const MultilineTextInput(label: setupAdditionalSkillNamesLabel),
      _FormAnswerBuilder(
        builder: (context, values) {
          final rawTarget = seed.target ?? values[setupTargetLabel];
          final visible =
              rawTarget is! PluginTarget ||
              pluginCreationTargetSupportsAgents(rawTarget);
          if (!visible) return const SizedBox.shrink();
          return const MultilineTextInput(
            label: setupAdditionalAgentNamesLabel,
          );
        },
      ),
      const MultilineTextInput(label: setupAdditionalMcpNamesLabel),
    ];
  }

  String _committedText() {
    String line(String label, List<String> names) =>
        '$label: ${names.isEmpty ? '(none)' : names.join(', ')}';
    return <String>[
      line('Skills', seed.committedSkillNames),
      line('Agents', seed.committedAgentNames),
      line('MCP', seed.committedMcpServerNames),
    ].join('\n');
  }

  static String _stringValue(Map<String, Object?> submission, String label) {
    final value = submission[label];
    return value is String ? value : '';
  }
}

/// Rebuilds when any answer in the ambient form changes.
///
/// Noctua field sets are fixed at construction time, while the setup form's
/// target answer determines whether the additional-Agent input belongs to the
/// form. This small composition seam keeps the conditional input inside the
/// same logical `PaginatedForm` instead of splitting target selection into a
/// separate product step. When hidden, the nested field is unmounted and
/// contributes neither validation nor a submission entry.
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
