import 'dart:async';

import 'package:nocterm/nocterm.dart';
import 'package:noctua/noctua.dart';

import '../../mcp/mcp_types.dart';
import '../plugin_creation_setup.dart';
import '../plugin_resource_authoring.dart';
import '../plugin_target.dart';
import 'noctua_form_session_adapter.dart';

/// Which part of one generated resource surface a step represents.
enum PluginResourceAuthoringStepPart {
  /// The Skill/Agent inputs before the external-editor handoff.
  beforeBody,

  /// The Skill inputs after the external-editor handoff.
  afterBody,

  /// The MCP transport selection boundary.
  transport,

  /// The transport-specific MCP detail boundary.
  details,
}

/// One generated, metadata-rich Noctua form step.
///
/// The metadata makes generation order and conditional target behavior
/// inspectable without rendering terminal output. The step remains compatible
/// with [NoctuaPaginatedFormStep]: ordinary skill/agent steps interpret their
/// fixed submission directly, while an MCP detail step injects the transport
/// chosen at its immediately preceding transport boundary into the success
/// map it forwards. That small adapter-compatible correlation is the
/// transport split permitted by the spec; no transport answer is rendered as
/// a hidden editable field.
final class PluginResourceAuthoringFormStep implements NoctuaPaginatedFormStep {
  const PluginResourceAuthoringFormStep._({
    required this.type,
    required this.resourceName,
    required this.part,
    required this.buildForm,
    required this.interpret,
    required this.interpretWithTransport,
    required this.buildFormWithController,
  });

  /// The resource kind represented by this step.
  final PluginCreationResourceType type;

  /// The fixed committed or setup-declared resource name.
  final String resourceName;

  /// The generated boundary represented by this step.
  final PluginResourceAuthoringStepPart part;

  @override
  final PaginatedForm Function(
    List<Object?> priorValues,
    SubmissionSuccessHandler<Map<String, Object?>> onSuccess,
  )
  buildForm;

  @override
  final Object? Function(Map<String, Object?> submission) interpret;

  /// Interprets one submission with an explicit transport when the caller is
  /// testing or composing the MCP detail boundary directly.
  final Object? Function(
    Map<String, Object?> submission, {
    McpTransport? transport,
  })
  interpretWithTransport;

  /// Builds the same form with a caller-supplied controller for focused
  /// Nocterm harness evidence.
  final PaginatedForm Function(
    List<Object?> priorValues,
    SubmissionSuccessHandler<Map<String, Object?>> onSuccess, {
    FormController? controller,
  })
  buildFormWithController;
}

/// Builds the generated resource-authoring Noctua form chain.
///
/// This composition class owns only Noctua widgets, fixed-map extraction, and
/// translation of domain validation into label-targeted `ValidationIssue`s.
/// [PluginResourceAuthoring] owns all conversion, newline parsing,
/// target/transport rules, file admission, copy budgets, and body validation.
/// Resource names are rendered as fixed text and never as editable inputs.
final class PluginResourceAuthoringForm {
  const PluginResourceAuthoringForm({
    required this.setup,
    required this.service,
  });

  /// The valid setup value whose resource order drives generation.
  final PluginCreationSetup setup;

  /// The UI-independent resource validation and conversion service.
  final PluginResourceAuthoring service;

  /// Builds form steps in strict global Skills → Agents → MCP order.
  ///
  /// Flag-committed entries are already first inside each setup list and keep
  /// flag order; additional entries follow in setup order. Generic hides all
  /// Agent steps even if a malformed in-memory setup carries Agent names.
  List<PluginResourceAuthoringFormStep> buildSteps() {
    final steps = <PluginResourceAuthoringFormStep>[];
    for (final resource in setup.resourcesInAuthoringOrder) {
      switch (resource.type) {
        case PluginCreationResourceType.skill:
          steps.add(_skillPreludeStep(resource.name));
          steps.add(_skillCompletionStep(resource.name));
        case PluginCreationResourceType.agent:
          if (pluginCreationTargetSupportsAgents(setup.target)) {
            steps.add(_agentPreludeStep(resource.name));
          }
        case PluginCreationResourceType.mcpServer:
          steps.add(_mcpTransportStep(resource.name));
          steps.add(_mcpDetailsStep(resource.name));
      }
    }
    return List<PluginResourceAuthoringFormStep>.unmodifiable(steps);
  }

  PluginResourceAuthoringFormStep _skillPreludeStep(String name) {
    PaginatedForm build(
      List<Object?> priorValues,
      SubmissionSuccessHandler<Map<String, Object?>> onSuccess, {
      FormController? controller,
    }) {
      return PaginatedForm(
        controller: controller,
        onSuccess: onSuccess,
        validate: (submission) => _validateSkillPrelude(name, submission),
        feedbackValidator: (submission) =>
            _validateSkillPrelude(name, submission),
        submitLabel: 'Continue to editor',
        fieldSets: <FieldSet>[
          FieldSet(
            name: 'Skill $name before instruction body',
            children: <Component>[
              FormNote('Skill name: $name'),
              TextInput(label: pluginSkillDescriptionLabel(name)),
              const FormNote(
                'External editor required; it opens next at this resource boundary.',
                label: 'Instruction body',
              ),
            ],
          ),
        ],
      );
    }

    Object? interpret(
      Map<String, Object?> submission, {
      McpTransport? transport,
    }) {
      final resolution = service.resolveSkillPrelude(
        _resource(PluginCreationResourceType.skill, name),
        _stringValue(submission, pluginSkillDescriptionLabel(name)),
      );
      return _requireAccepted<PluginSkillAuthoringPrelude>(
        resolution,
        'Skill $name before instruction body',
      );
    }

    return PluginResourceAuthoringFormStep._(
      type: PluginCreationResourceType.skill,
      resourceName: name,
      part: PluginResourceAuthoringStepPart.beforeBody,
      buildForm: (prior, onSuccess) => build(prior, onSuccess),
      interpret: (submission) => interpret(submission),
      interpretWithTransport: interpret,
      buildFormWithController: build,
    );
  }

  PluginResourceAuthoringFormStep _skillCompletionStep(String name) {
    PluginSkillAuthoringPrelude preludeFrom(List<Object?> priorValues) {
      for (final value in priorValues.reversed) {
        if (value is PluginSkillAuthoringPrelude &&
            value.resourceName == name) {
          return value;
        }
      }
      throw StateError(
        'Skill $name after instruction body requires its pre-body answers.',
      );
    }

    PaginatedForm build(
      List<Object?> priorValues,
      SubmissionSuccessHandler<Map<String, Object?>> onSuccess, {
      FormController? controller,
    }) {
      final prelude = preludeFrom(priorValues);
      Map<String, Object?> withPrelude(Map<String, Object?> submission) {
        return <String, Object?>{
          ...submission,
          pluginSkillDescriptionLabel(name): prelude.description,
        };
      }

      FutureOr<String?> forwardWithPrelude(Map<String, Object?> submission) {
        // The fixed description is correlated into the success map rather
        // than rendered as hidden editable input, matching the transport
        // boundary pattern while every editable answer remains user-owned.
        return onSuccess(withPrelude(submission));
      }

      return PaginatedForm(
        controller: controller,
        onSuccess: forwardWithPrelude,
        validate: (submission) => _validateSkill(name, withPrelude(submission)),
        feedbackValidator: (submission) =>
            _validateSkill(name, withPrelude(submission)),
        submitLabel: 'Continue',
        fieldSets: <FieldSet>[
          FieldSet(
            name: 'Skill $name after instruction body',
            children: <Component>[
              FormNote('Skill name: $name'),
              const FormNote(
                'Instruction body collected through the external editor.',
                label: 'Instruction body',
              ),
              MultiFilePickerField(
                label: pluginSkillScriptsLabel(name),
                selectionKind: FileSelectionKind.file,
              ),
              MultiFilePickerField(
                label: pluginSkillReferencesLabel(name),
                selectionKind: FileSelectionKind.file,
              ),
              MultiFilePickerField(
                label: pluginSkillAssetsLabel(name),
                selectionKind: FileSelectionKind.file,
              ),
              CheckboxField(label: pluginSkillModelInvocableLabel(name)),
            ],
          ),
        ],
      );
    }

    Object? interpret(
      Map<String, Object?> submission, {
      McpTransport? transport,
    }) {
      final resolution = service.resolveSkill(
        _resource(PluginCreationResourceType.skill, name),
        _skillAnswers(name, submission),
      );
      return _requireAccepted<PluginAuthoredSkill>(resolution, 'Skill $name');
    }

    return PluginResourceAuthoringFormStep._(
      type: PluginCreationResourceType.skill,
      resourceName: name,
      part: PluginResourceAuthoringStepPart.afterBody,
      buildForm: (prior, onSuccess) => build(prior, onSuccess),
      interpret: (submission) => interpret(submission),
      interpretWithTransport: interpret,
      buildFormWithController: build,
    );
  }

  PluginResourceAuthoringFormStep _agentPreludeStep(String name) {
    PaginatedForm build(
      List<Object?> priorValues,
      SubmissionSuccessHandler<Map<String, Object?>> onSuccess, {
      FormController? controller,
    }) {
      return PaginatedForm(
        controller: controller,
        onSuccess: onSuccess,
        validate: (submission) => _validateAgentPrelude(name, submission),
        feedbackValidator: (submission) =>
            _validateAgentPrelude(name, submission),
        submitLabel: 'Continue to editor',
        fieldSets: <FieldSet>[
          FieldSet(
            name: 'Agent $name',
            children: <Component>[
              FormNote('Agent name: $name'),
              TextInput(label: pluginAgentDescriptionLabel(name)),
              MultilineTextInput(label: pluginAgentToolsLabel(name)),
              const FormNote(
                'External editor required; opened at this resource boundary.',
                label: 'Instruction body',
              ),
            ],
          ),
        ],
      );
    }

    Object? interpret(
      Map<String, Object?> submission, {
      McpTransport? transport,
    }) {
      final resolution = service.resolveAgentPrelude(
        _resource(PluginCreationResourceType.agent, name),
        setup.target,
        PluginAgentAuthoringAnswers(
          description: _stringValue(
            submission,
            pluginAgentDescriptionLabel(name),
          ),
          tools: _stringValue(submission, pluginAgentToolsLabel(name)),
        ),
      );
      return _requireAccepted<PluginAgentAuthoringPrelude>(
        resolution,
        'Agent $name before instruction body',
      );
    }

    return PluginResourceAuthoringFormStep._(
      type: PluginCreationResourceType.agent,
      resourceName: name,
      part: PluginResourceAuthoringStepPart.beforeBody,
      buildForm: (prior, onSuccess) => build(prior, onSuccess),
      interpret: (submission) => interpret(submission),
      interpretWithTransport: interpret,
      buildFormWithController: build,
    );
  }

  PluginResourceAuthoringFormStep _mcpTransportStep(String name) {
    PaginatedForm build(
      List<Object?> priorValues,
      SubmissionSuccessHandler<Map<String, Object?>> onSuccess, {
      FormController? controller,
    }) {
      return PaginatedForm(
        controller: controller,
        onSuccess: onSuccess,
        validate: (submission) => _validateMcpTransport(name, submission),
        feedbackValidator: (submission) =>
            _validateMcpTransport(name, submission),
        submitLabel: 'Continue',
        fieldSets: <FieldSet>[
          FieldSet(
            name: 'MCP $name transport',
            children: <Component>[
              FormNote('Server name: $name'),
              Select<McpTransport>(
                label: pluginMcpTransportLabel(name),
                horizontal: true,
                options: const <ChoiceOption<McpTransport>>[
                  ChoiceOption(value: McpTransport.stdio, label: 'stdio'),
                  ChoiceOption(
                    value: McpTransport.http,
                    label: 'streamable HTTP',
                  ),
                ],
              ),
            ],
          ),
        ],
      );
    }

    Object? interpret(
      Map<String, Object?> submission, {
      McpTransport? transport,
    }) {
      final selected = transport ?? _transportValue(submission, name);
      final resolution = service.resolveMcpTransport(
        _resource(PluginCreationResourceType.mcpServer, name),
        selected,
      );
      return _requireAccepted<McpTransport>(resolution, 'MCP $name transport');
    }

    return PluginResourceAuthoringFormStep._(
      type: PluginCreationResourceType.mcpServer,
      resourceName: name,
      part: PluginResourceAuthoringStepPart.transport,
      buildForm: (prior, onSuccess) => build(prior, onSuccess),
      interpret: (submission) => interpret(submission),
      interpretWithTransport: interpret,
      buildFormWithController: build,
    );
  }

  PluginResourceAuthoringFormStep _mcpDetailsStep(String name) {
    McpTransport transportFromPrior(List<Object?> priorValues) {
      for (final value in priorValues.reversed) {
        if (value is McpTransport) return value;
      }
      throw StateError(
        'MCP $name details require a completed transport selection.',
      );
    }

    PaginatedForm build(
      List<Object?> priorValues,
      SubmissionSuccessHandler<Map<String, Object?>> onSuccess, {
      FormController? controller,
    }) {
      final transport = transportFromPrior(priorValues);
      FutureOr<String?> forwardWithTransport(Map<String, Object?> submission) {
        // The transport is fixed by the prior boundary. It is correlated in
        // the fixed success map rather than rendered as a hidden editable
        // input, so the detail interpreter remains adapter-compatible.
        return onSuccess(<String, Object?>{
          ...submission,
          pluginMcpTransportLabel(name): transport,
        });
      }

      final stdio = transport == McpTransport.stdio;
      return PaginatedForm(
        controller: controller,
        onSuccess: forwardWithTransport,
        validate: (submission) =>
            _validateMcpDetails(name, submission, transport: transport),
        feedbackValidator: (submission) =>
            _validateMcpDetails(name, submission, transport: transport),
        submitLabel: 'Continue',
        fieldSets: <FieldSet>[
          FieldSet(
            name: stdio ? 'MCP $name stdio' : 'MCP $name HTTP',
            children: <Component>[
              FormNote('Server name: $name'),
              if (stdio) ...<Component>[
                TextInput(label: pluginMcpCommandLabel(name)),
                MultilineTextInput(label: pluginMcpArgsLabel(name)),
                MultilineTextInput(label: pluginMcpEnvLabel(name)),
                if (setup.target != PluginTarget.claude)
                  TextInput(label: pluginMcpCwdLabel(name)),
              ] else ...<Component>[
                TextInput(label: pluginMcpUrlLabel(name)),
                MultilineTextInput(label: pluginMcpHeadersLabel(name)),
              ],
            ],
          ),
        ],
      );
    }

    Object? interpret(
      Map<String, Object?> submission, {
      McpTransport? transport,
    }) {
      final selected = transport ?? _transportValue(submission, name);
      final resolution = service.resolveMcp(
        _resource(PluginCreationResourceType.mcpServer, name),
        setup.target,
        PluginMcpAuthoringAnswers(
          transport: selected,
          command: _nullableStringValue(
            submission,
            pluginMcpCommandLabel(name),
          ),
          args: _nullableStringValue(submission, pluginMcpArgsLabel(name)),
          env: _nullableStringValue(submission, pluginMcpEnvLabel(name)),
          cwd: _nullableStringValue(submission, pluginMcpCwdLabel(name)),
          url: _nullableStringValue(submission, pluginMcpUrlLabel(name)),
          headers: _nullableStringValue(
            submission,
            pluginMcpHeadersLabel(name),
          ),
        ),
      );
      return _requireAccepted<PluginMcpServer>(resolution, 'MCP $name details');
    }

    return PluginResourceAuthoringFormStep._(
      type: PluginCreationResourceType.mcpServer,
      resourceName: name,
      part: PluginResourceAuthoringStepPart.details,
      buildForm: (prior, onSuccess) => build(prior, onSuccess),
      interpret: (submission) => interpret(submission),
      interpretWithTransport: interpret,
      buildFormWithController: build,
    );
  }

  ValidationResult _validateSkillPrelude(
    String name,
    Map<String, Object?> submission,
  ) {
    return _validationResult(
      service.resolveSkillPrelude(
        _resource(PluginCreationResourceType.skill, name),
        _stringValue(submission, pluginSkillDescriptionLabel(name)),
      ),
    );
  }

  ValidationResult _validateAgentPrelude(
    String name,
    Map<String, Object?> submission,
  ) {
    return _validationResult(
      service.resolveAgentPrelude(
        _resource(PluginCreationResourceType.agent, name),
        setup.target,
        PluginAgentAuthoringAnswers(
          description: _stringValue(
            submission,
            pluginAgentDescriptionLabel(name),
          ),
          tools: _stringValue(submission, pluginAgentToolsLabel(name)),
        ),
      ),
    );
  }

  ValidationResult _validateSkill(
    String name,
    Map<String, Object?> submission,
  ) {
    return _validationResult(
      service.resolveSkill(
        _resource(PluginCreationResourceType.skill, name),
        _skillAnswers(name, submission),
      ),
    );
  }

  ValidationResult _validateMcpTransport(
    String name,
    Map<String, Object?> submission,
  ) {
    return _validationResult(
      service.resolveMcpTransport(
        _resource(PluginCreationResourceType.mcpServer, name),
        _transportValue(submission, name),
      ),
    );
  }

  ValidationResult _validateMcpDetails(
    String name,
    Map<String, Object?> submission, {
    required McpTransport transport,
  }) {
    return _validationResult(
      service.resolveMcp(
        _resource(PluginCreationResourceType.mcpServer, name),
        setup.target,
        PluginMcpAuthoringAnswers(
          transport: transport,
          command: _nullableStringValue(
            submission,
            pluginMcpCommandLabel(name),
          ),
          args: _nullableStringValue(submission, pluginMcpArgsLabel(name)),
          env: _nullableStringValue(submission, pluginMcpEnvLabel(name)),
          cwd: _nullableStringValue(submission, pluginMcpCwdLabel(name)),
          url: _nullableStringValue(submission, pluginMcpUrlLabel(name)),
          headers: _nullableStringValue(
            submission,
            pluginMcpHeadersLabel(name),
          ),
        ),
      ),
    );
  }

  PluginSkillAuthoringAnswers _skillAnswers(
    String name,
    Map<String, Object?> submission,
  ) {
    return PluginSkillAuthoringAnswers(
      description: _stringValue(submission, pluginSkillDescriptionLabel(name)),
      scriptFilePaths: _filePaths(submission, pluginSkillScriptsLabel(name)),
      referenceFilePaths: _filePaths(
        submission,
        pluginSkillReferencesLabel(name),
      ),
      assetFilePaths: _filePaths(submission, pluginSkillAssetsLabel(name)),
      modelInvocable: submission[pluginSkillModelInvocableLabel(name)] == true,
    );
  }

  static PluginCreationResourceName _resource(
    PluginCreationResourceType type,
    String name,
  ) => PluginCreationResourceName(type: type, name: name, committed: true);

  static ValidationResult _validationResult<T>(
    PluginResourceAuthoringResolution<T> resolution,
  ) {
    return switch (resolution) {
      PluginResourceAuthoringAccepted() => const ValidationSuccess(),
      PluginResourceAuthoringRejected(:final issues) => ValidationFailure(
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

  static T _requireAccepted<T>(
    PluginResourceAuthoringResolution<T> resolution,
    String surface,
  ) {
    if (resolution is PluginResourceAuthoringAccepted<T>) {
      return resolution.value;
    }
    final rejected = resolution as PluginResourceAuthoringRejected<T>;
    throw StateError(
      'Cannot interpret invalid $surface answers: '
      '${rejected.issues.map((issue) => issue.code).join(', ')}',
    );
  }

  static String _stringValue(Map<String, Object?> submission, String label) {
    final value = submission[label];
    return value is String ? value : '';
  }

  static String? _nullableStringValue(
    Map<String, Object?> submission,
    String label,
  ) {
    final value = submission[label];
    return value is String ? value : null;
  }

  static McpTransport? _transportValue(
    Map<String, Object?> submission,
    String name,
  ) {
    final value = submission[pluginMcpTransportLabel(name)];
    return value is McpTransport ? value : null;
  }

  static List<String> _filePaths(
    Map<String, Object?> submission,
    String label,
  ) {
    final value = submission[label];
    if (value is! Iterable) return const <String>[];
    return <String>[
      for (final item in value)
        if (item is FilePathValue) item.path else if (item is String) item,
    ];
  }
}
