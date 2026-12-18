import 'dart:convert';
import 'dart:io' show Platform;

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';

import '../../authoring/authoring_inputs.dart';
import '../../services/instruction_draft_service.dart';
import '../../services/lifecycle_state_service.dart';
import '../../services/plugin_body_collection_service.dart';
import '../../services/plugin_metadata_presentation_service.dart';
import '../../services/plugin_presentation_asset_service.dart';
import '../../services/plugin_publication_service.dart';
import '../../services/plugin_scaffold_setup_service.dart';
import '../../skill_validation.dart';
import '../plugin_creation_metadata.dart';
import '../plugin_creation_setup.dart';
import '../plugin_interactive_review.dart';
import '../plugin_package_emitter.dart';
import '../plugin_package_report.dart';
import '../plugin_package_source.dart';
import '../plugin_package_validator.dart';
import '../plugin_resource_authoring.dart';
import '../plugin_target.dart';
import 'noctua_form_session_adapter.dart';
import 'plugin_editor_handoff.dart';
import 'plugin_metadata_presentation_form.dart';
import 'plugin_resource_authoring_form.dart';
import 'plugin_review_publication_form.dart';
import 'plugin_scaffold_setup_form.dart';

/// Runs the setup form and returns its converted domain value.
typedef PluginInteractiveSetupRunner =
    Future<FormSessionResult<PluginCreationSetup>> Function(
      PluginScaffoldSetupSeed seed,
    );

/// Collects the body of the current Skill or Agent at its editor boundary.
///
/// Resource runners own the precise invocation point: after the pre-body
/// field surface and before any post-body surface. MCP runners never invoke
/// it. The workflow supplies the seam so editor/draft orchestration remains
/// consistent even when tests substitute form execution.
typedef PluginInteractiveBodyCollector = Future<PluginBodyOutcome> Function();

/// Runs the complete generated surface of one resource.
///
/// The runner owns resource-local ordering, including the external-editor
/// handoff for instruction-bearing resources. It returns a typed result rather
/// than an erased object so the workflow cannot silently mix resource kinds.
typedef PluginInteractiveResourceRunner =
    Future<FormSessionResult<PluginInteractiveResourceResult>> Function(
      PluginCreationSetup setup,
      PluginCreationResourceName resource,
      PluginInteractiveBodyCollector collectBody,
    );

/// Runs the metadata and target-presentation section chain.
typedef PluginInteractiveMetadataRunner =
    Future<FormSessionResult<PluginCreationMetadataPresentation>> Function(
      PluginMetadataPresentationSeed seed,
    );

/// Runs the fixed review and returns the final publication decision.
typedef PluginInteractiveReviewRunner =
    Future<FormSessionResult<bool>> Function(PluginInteractiveReview review);

/// Collects one Skill or Agent body through the editor/draft seam.
typedef PluginInteractiveBodyRunner = Future<PluginBodyOutcome> Function(
  LifecycleOptions options, {
  required PluginBodyResourceKind kind,
  required String name,
  required AuthoringProfile profile,
  String? editorChoice,
  PluginBodyValidator? validateBody,
});

/// Cleans drafts whose bodies actually became published resources.
typedef PluginInteractiveDraftCleanupRunner =
    Future<PluginDraftCleanupReport> Function(
      LifecycleOptions options,
      Iterable<String> draftIds,
    );

/// Statically validates one privately emitted package tree.
typedef PluginInteractivePackageValidation = PluginPackageReport Function(
  PluginEmittedPackage package,
);

/// Validates an emitted package in a private in-memory filesystem.
///
/// This is intentionally not destination staging: nothing is written to the
/// publication parent or user-visible package location before the final
/// decision. The emitted bytes are materialized in memory only so the exact
/// static validator used by `plugin validate` assesses the same file tree
/// shape it would assess after publication.
PluginPackageReport validatePluginPackageInMemory(
  PluginEmittedPackage package,
) {
  final memory = MemoryFileSystem(style: FileSystemStyle.posix);
  const root = '/package';
  memory.directory(root).createSync(recursive: true);
  for (final file in package.files) {
    final path = memory.path.joinAll(<String>[root, ...file.path.split('/')]);
    memory.directory(memory.path.dirname(path)).createSync(recursive: true);
    memory.file(path).writeAsBytesSync(file.bytes, flush: true);
  }
  return PluginPackageValidator(fileSystem: memory)
      .validate(root, package.target);
}

/// Base type for one typed interactive resource outcome.
sealed class PluginInteractiveResourceResult {
  const PluginInteractiveResourceResult();

  /// The resource kind expected by the workflow.
  PluginCreationResourceType get type;

  /// The fixed resource name expected by the workflow.
  String get name;
}

/// A completed Skill and the protected draft collection that supplied it.
final class PluginInteractiveSkillResult
    extends PluginInteractiveResourceResult {
  const PluginInteractiveSkillResult({
    required this.resource,
    required this.body,
  });

  /// The emitter-compatible Skill value.
  final PluginAuthoredSkill resource;

  /// The collected body/draft identity used for review and cleanup.
  final PluginBodyCollected body;

  @override
  PluginCreationResourceType get type => PluginCreationResourceType.skill;

  @override
  String get name => resource.name;
}

/// A completed Agent and the protected draft collection that supplied it.
final class PluginInteractiveAgentResult
    extends PluginInteractiveResourceResult {
  const PluginInteractiveAgentResult({
    required this.resource,
    required this.body,
  });

  /// The emitter-compatible Agent value.
  final PluginAuthoredAgent resource;

  /// The collected body/draft identity used for review and cleanup.
  final PluginBodyCollected body;

  @override
  PluginCreationResourceType get type => PluginCreationResourceType.agent;

  @override
  String get name => resource.name;
}

/// A completed MCP server. MCP entries have no editor/draft body.
final class PluginInteractiveMcpResult extends PluginInteractiveResourceResult {
  const PluginInteractiveMcpResult(this.resource);

  /// The emitter-compatible MCP value.
  final PluginMcpServer resource;

  @override
  PluginCreationResourceType get type => PluginCreationResourceType.mcpServer;

  @override
  String get name => resource.name;
}

/// One instruction-bearing resource discarded after declining re-edit.
///
/// This is a completed resource-boundary outcome, not whole-session
/// cancellation. Its protected draft remains available but is not part of the
/// package and is therefore never passed to published-draft cleanup.
final class PluginInteractiveDiscardedResourceResult
    extends PluginInteractiveResourceResult {
  const PluginInteractiveDiscardedResourceResult({
    required this.type,
    required this.name,
    required this.discarded,
  });

  @override
  final PluginCreationResourceType type;

  @override
  final String name;

  /// The discarded draft identity already named to the operator.
  final PluginBodyDiscarded discarded;
}

/// The immutable inputs needed to build the fixed value-conscious review.
///
/// Grouping these values keeps the review builder focused on projection
/// rather than an eight-argument positional data clump. The context still
/// contains no instruction body text, file bytes, environment values, or
/// header values.
final class _PluginInteractiveReviewContext {
  const _PluginInteractiveReviewContext({
    required this.setup,
    required this.skills,
    required this.agents,
    required this.mcps,
    required this.metadata,
    required this.presentation,
    required this.validation,
    required this.collectedBodies,
    required this.resourceOrder,
  });

  final PluginCreationSetup setup;
  final List<PluginAuthoredSkill> skills;
  final List<PluginAuthoredAgent> agents;
  final List<PluginMcpServer> mcps;
  final PluginMetadata metadata;
  final PluginTargetPresentation? presentation;
  final PluginPackageReport validation;
  final Map<String, PluginBodyCollected> collectedBodies;
  final List<PluginCreationResourceName> resourceOrder;
}

/// Composes the complete interactive creation workflow once.
///
/// The ordering is the product contract: setup, resources in strict Skills →
/// Agents → MCP order with editor handoffs at their resource boundaries,
/// metadata/presentation, private in-memory emission and static validation,
/// fixed value-conscious review, then exactly one publication after the form
/// session has captured the final decision.
///
/// This is composition-layer code and may depend on Noctua form classes. The
/// validation/conversion services it uses remain UI-independent. Publication
/// is deliberately outside every Noctua retryable submission handler.
class PluginInteractiveScaffoldWorkflow {
  PluginInteractiveScaffoldWorkflow({
    this.fileSystem = const local.LocalFileSystem(),
    PluginPublicationService? publication,
    PluginScaffoldSetupService? setupService,
    PluginMetadataPresentationService? metadataPresentationService,
    NoctuaFormSessionAdapter? forms,
    PluginBodyCollectionService? bodyCollectionService,
    this._editorHandoff,
    this._lifecycleOptions,
    this._setupRunner,
    this._resourceRunner,
    this._metadataRunner,
    this._reviewRunner,
    this._bodyRunner,
    this._draftCleanupRunner,
    this._validatePackage,
    this._emitter = const PluginPackageEmitter(),
  }) : _publication =
           publication ?? PluginPublicationService(fileSystem: fileSystem),
       _setupService =
           setupService ?? PluginScaffoldSetupService(fileSystem: fileSystem),
       _metadataPresentationService =
           metadataPresentationService ??
           PluginMetadataPresentationService(
             assetService: PluginPresentationAssetService(
               fileSystem: fileSystem,
             ),
           ),
       _forms = forms ?? NoctuaFormSessionAdapter(),
       _bodyCollectionService =
           bodyCollectionService ??
           PluginBodyCollectionService(
             drafts: InstructionDraftService(fileSystem: fileSystem),
             fileSystem: fileSystem,
           );

  /// The filesystem used for source admission, lifecycle state, staged
  /// validation and publication.
  final fslib.FileSystem fileSystem;

  final PluginPublicationService _publication;
  final PluginScaffoldSetupService _setupService;
  final PluginMetadataPresentationService _metadataPresentationService;
  final NoctuaFormSessionAdapter _forms;
  final PluginBodyCollectionService _bodyCollectionService;
  final PluginEditorHandoff? _editorHandoff;
  final LifecycleOptions? _lifecycleOptions;
  final PluginInteractiveSetupRunner? _setupRunner;
  final PluginInteractiveResourceRunner? _resourceRunner;
  final PluginInteractiveMetadataRunner? _metadataRunner;
  final PluginInteractiveReviewRunner? _reviewRunner;
  final PluginInteractiveBodyRunner? _bodyRunner;
  final PluginInteractiveDraftCleanupRunner? _draftCleanupRunner;
  final PluginInteractivePackageValidation? _validatePackage;
  final PluginPackageEmitter _emitter;

  PluginEditorHandoff? _resolvedEditorHandoff;

  /// Runs the complete interactive workflow for one parsed invocation.
  ///
  /// Controlled form cancellation and final-publication decline both throw a
  /// [MambaException] with status 7 after the terminal form session has
  /// ended. Neither path writes the destination. Drafts created before either
  /// outcome remain in protected user state and are named in the message.
  Future<String> run({
    required PluginScaffoldSetupSeed seed,
    String? description,
    String? editor,
  }) async {
    final setupResult = await (_setupRunner ?? _defaultSetupRunner)(seed);
    final setup = _requireCompleted(
      setupResult,
      phase: 'the setup form',
      retainedDrafts: const <PluginBodyCollected>[],
    );
    if (!pluginCreationTargetSupportsAgents(setup.target) &&
        setup.committedAgentCount > 0) {
      // A command-line commitment cannot be edited inside the setup form. When
      // the target was also chosen there rather than pre-answered, this is the
      // first point at which the incompatibility is known; it remains a usage
      // error and happens before every authoring form and editor handoff.
      throw MambaException(
        'The generic target does not support Agent resources; remove the '
        'committed --agent names or choose a target that supports Agents.',
        exitCode: 4,
      );
    }

    final collectedBodies = <String, PluginBodyCollected>{};
    final skills = <PluginAuthoredSkill>[];
    final agents = <PluginAuthoredAgent>[];
    final mcps = <PluginMcpServer>[];
    final resourceOrder = <PluginCreationResourceName>[];

    for (final resource in setup.resourcesInAuthoringOrder) {
      Future<PluginBodyOutcome> collectBody() async {
        if (resource.type == PluginCreationResourceType.mcpServer) {
          throw StateError('MCP server resources have no instruction body.');
        }
        final kind = resource.type == PluginCreationResourceType.skill
            ? PluginBodyResourceKind.skill
            : PluginBodyResourceKind.agent;
        final outcome = await (_bodyRunner ?? _defaultBodyRunner)(
          _effectiveLifecycleOptions(),
          kind: kind,
          name: resource.name,
          profile: _authoringProfileFor(setup.target),
          editorChoice: editor,
          validateBody: _validateEditedBody,
        );
        if (outcome is PluginBodyCollected) {
          // A draft exists as soon as collection succeeds. Recording it before
          // post-body forms means cancellation there still names the retained
          // protected draft exactly as the draft contract requires.
          collectedBodies[_resourceKey(resource)] = outcome;
        }
        return outcome;
      }

      final resourceResult = await (_resourceRunner ?? _defaultResourceRunner)(
        setup,
        resource,
        collectBody,
      );
      final value = _requireCompleted(
        resourceResult,
        phase: 'the ${resource.name} resource form',
        retainedDrafts: collectedBodies.values,
      );
      if (value.type != resource.type || value.name != resource.name) {
        throw StateError(
          'The ${resource.name} resource form returned incompatible '
          '${value.type.name} resource ${value.name}.',
        );
      }
      switch (value) {
        case PluginInteractiveSkillResult(
          resource: final skill,
          body: final body,
        ):
          skills.add(skill);
          resourceOrder.add(resource);
          collectedBodies[_resourceKey(resource)] = body;
        case PluginInteractiveAgentResult(
          resource: final agent,
          body: final body,
        ):
          agents.add(agent);
          resourceOrder.add(resource);
          collectedBodies[_resourceKey(resource)] = body;
        case PluginInteractiveMcpResult(resource: final server):
          mcps.add(server);
          resourceOrder.add(resource);
        case PluginInteractiveDiscardedResourceResult():
          // A declined re-edit discards only this resource. Its draft is not
          // part of the package and is therefore never passed to cleanup.
          continue;
      }
    }

    if (skills.isEmpty && agents.isEmpty && mcps.isEmpty) {
      throw MambaException(
        'No Skill, Agent, or MCP server completed authoring; nothing was '
        'published. Every instruction draft remains available for recovery.'
        '${_retainedDraftText(collectedBodies.values)}',
        exitCode: 2,
      );
    }

    final metadataResult = await (_metadataRunner ?? _defaultMetadataRunner)(
      PluginMetadataPresentationSeed(
        packageName: setup.packageName,
        description: description,
        target: setup.target,
      ),
    );
    final metadataPresentation = _requireCompleted(
      metadataResult,
      phase: 'the metadata and presentation forms',
      retainedDrafts: collectedBodies.values,
    );

    final source = PluginPackageSource(
      metadata: metadataPresentation.metadata,
      authoredSkills: skills,
      agents: agents,
      mcpServers: mcps,
      presentation: metadataPresentation.presentation,
    );
    final package = _emitter.emit(source, setup.target);
    final validation = (_validatePackage ?? validatePluginPackageInMemory)(
      package,
    );
    if (!validation.valid) {
      throw MambaException(_renderValidationFailure(validation), exitCode: 2);
    }

    final review = _buildReview(
      _PluginInteractiveReviewContext(
        setup: setup,
        skills: skills,
        agents: agents,
        mcps: mcps,
        metadata: metadataPresentation.metadata,
        presentation: metadataPresentation.presentation,
        validation: validation,
        collectedBodies: collectedBodies,
        resourceOrder: resourceOrder,
      ),
    );
    final reviewResult = await (_reviewRunner ?? _defaultReviewRunner)(review);
    final decision = _requireCompleted(
      reviewResult,
      phase: 'the final review',
      retainedDrafts: collectedBodies.values,
    );
    if (!decision) {
      throw MambaException(
        'Publication declined; nothing was published.'
        '${_retainedDraftText(collectedBodies.values)}',
        exitCode: formSessionCancellationExitCode,
      );
    }

    // The final form has completed. This is the single filesystem publication
    // side effect of the workflow; no Noctua retry handler owns or repeats it.
    final publication = await _publication.publish(
      PluginPublicationRequest.forPackage(
        destination: setup.destination,
        package: package,
        validateStaged: (stagedRoot) =>
            _validateStagedPackage(stagedRoot, setup.target),
      ),
    );
    if (publication.status == PluginPublicationStatus.uncertain) {
      throw MambaException(
        pluginPublicationUncertainMessage(publication),
        exitCode: 1,
      );
    }

    final publishedDraftIds = <String>[
      for (final resource in resourceOrder)
        if (collectedBodies[_resourceKey(resource)] case final collected?)
          collected.draftId,
    ];
    PluginDraftCleanupReport? cleanup;
    if (publishedDraftIds.isNotEmpty) {
      try {
        cleanup = await (_draftCleanupRunner ?? _defaultDraftCleanupRunner)(
          _effectiveLifecycleOptions(),
          publishedDraftIds,
        );
      } on Object catch (error) {
        // Publication is already verified. Even an operational cleanup
        // failure is therefore success plus a warning naming every retained
        // published draft, never a reinterpretation of publication as failed.
        cleanup = PluginDraftCleanupReport(
          cleanedDraftIds: const <String>[],
          failures: <PluginDraftCleanupFailure>[
            for (final draftId in publishedDraftIds)
              PluginDraftCleanupFailure(
                draftId: draftId,
                reason: error.toString(),
              ),
          ],
        );
      }
    }

    return _successOutput(
      setup: setup,
      validation: validation,
      cleanup: cleanup,
    );
  }

  Future<FormSessionResult<PluginCreationSetup>> _defaultSetupRunner(
    PluginScaffoldSetupSeed seed,
  ) {
    return PluginScaffoldSetupForm(
      seed: seed,
      service: _setupService,
    ).run(_forms);
  }

  Future<FormSessionResult<Object?>> _runAuthoringStep(
    PluginResourceAuthoringFormStep step, [
    List<Object?> priorValues = const <Object?>[],
  ]) {
    return _forms.runPaginatedForm<Object?>(
      buildForm: (onSuccess) =>
          step.buildForm(List<Object?>.unmodifiable(priorValues), onSuccess),
      interpret: step.interpret,
    );
  }

  FormSessionResult<PluginInteractiveResourceResult>? _incompleteResourceResult(
    FormSessionResult<Object?> result,
  ) {
    if (result.isCancelled) {
      return FormSessionResult<PluginInteractiveResourceResult>.cancelled();
    }
    if (!result.isComplete) {
      return FormSessionResult<PluginInteractiveResourceResult>.incomplete();
    }
    return null;
  }

  List<PluginResourceAuthoringFormStep> _stepsFor(
    PluginCreationSetup setup,
    PluginResourceAuthoring authoring,
    PluginCreationResourceName resource,
    PluginResourceAuthoringStepPart part,
  ) {
    return <PluginResourceAuthoringFormStep>[
      for (final step in PluginResourceAuthoringForm(
        setup: setup,
        service: authoring,
      ).buildSteps())
        if (step.type == resource.type &&
            step.resourceName == resource.name &&
            step.part == part)
          step,
    ];
  }

  /// Runs one resource boundary in wireframe order.
  ///
  /// Instruction-bearing resources are deliberately split at the editor
  /// handoff: pre-body inputs complete and the terminal form closes, the
  /// editor opens, then any post-body inputs run. Agents have no post-body
  /// inputs, so their validated prelude and collected body convert directly.
  /// Noctua 1.0.0 has no field type that can yield control to an arbitrary
  /// editor process while Nocterm owns the raw terminal, so this suspend-
  /// resume boundary is the closest conforming implementation of the single
  /// logical wireframe order.
  Future<FormSessionResult<PluginInteractiveResourceResult>>
  _defaultResourceRunner(
    PluginCreationSetup setup,
    PluginCreationResourceName resource,
    PluginInteractiveBodyCollector collectBody,
  ) async {
    if (resource.type == PluginCreationResourceType.mcpServer) {
      final authoring = PluginResourceAuthoring(fileSystem: fileSystem);
      final steps = <NoctuaPaginatedFormStep>[
        ..._stepsFor(
          setup,
          authoring,
          resource,
          PluginResourceAuthoringStepPart.transport,
        ),
        ..._stepsFor(
          setup,
          authoring,
          resource,
          PluginResourceAuthoringStepPart.details,
        ),
      ];
      if (steps.length != 2) {
        throw StateError(
          'No generated authoring form exists for MCP server ${resource.name}.',
        );
      }
      final sequence = await _forms.runPaginatedFormSequence(steps);
      if (sequence.isCancelled) {
        return FormSessionResult<PluginInteractiveResourceResult>.cancelled();
      }
      if (!sequence.isComplete) {
        return FormSessionResult<PluginInteractiveResourceResult>.incomplete();
      }
      final server = sequence.value!.last;
      if (server is! PluginMcpServer) {
        throw StateError(
          'The MCP form returned an incompatible ${server.runtimeType}.',
        );
      }
      return FormSessionResult<PluginInteractiveResourceResult>.completed(
        PluginInteractiveMcpResult(server),
      );
    }

    final preludeAuthoring = PluginResourceAuthoring(fileSystem: fileSystem);
    final preludeSteps = _stepsFor(
      setup,
      preludeAuthoring,
      resource,
      PluginResourceAuthoringStepPart.beforeBody,
    );
    if (preludeSteps.length != 1) {
      throw StateError(
        'No generated pre-body authoring form exists for '
        '${resource.type.name} ${resource.name}.',
      );
    }
    final preludeResult = await _runAuthoringStep(preludeSteps.single);
    final preludeIncomplete = _incompleteResourceResult(preludeResult);
    if (preludeIncomplete != null) return preludeIncomplete;
    final prelude = preludeResult.value;

    final outcome = await collectBody();
    if (outcome is PluginBodyDiscarded) {
      return FormSessionResult<PluginInteractiveResourceResult>.completed(
        PluginInteractiveDiscardedResourceResult(
          type: resource.type,
          name: resource.name,
          discarded: outcome,
        ),
      );
    }
    final collected = outcome as PluginBodyCollected;
    final handoff = PluginInstructionBodyHandoff(
      type: resource.type,
      name: resource.name,
      bodyBytes: utf8.encode(collected.text),
    );
    final authoring = PluginResourceAuthoring(
      fileSystem: fileSystem,
      bodyHandoffs: <PluginInstructionBodyHandoff>[handoff],
    );

    if (resource.type == PluginCreationResourceType.skill) {
      if (prelude is! PluginSkillAuthoringPrelude) {
        throw StateError(
          'The Skill pre-body form returned an incompatible '
          '${prelude.runtimeType}.',
        );
      }
      final completionSteps = _stepsFor(
        setup,
        authoring,
        resource,
        PluginResourceAuthoringStepPart.afterBody,
      );
      if (completionSteps.length != 1) {
        throw StateError(
          'No generated post-body authoring form exists for Skill '
          '${resource.name}.',
        );
      }
      final completionResult = await _runAuthoringStep(
        completionSteps.single,
        <Object?>[prelude],
      );
      final completionIncomplete = _incompleteResourceResult(completionResult);
      if (completionIncomplete != null) return completionIncomplete;
      final skill = completionResult.value;
      if (skill is! PluginAuthoredSkill) {
        throw StateError(
          'The Skill post-body form returned an incompatible '
          '${skill.runtimeType}.',
        );
      }
      return FormSessionResult<PluginInteractiveResourceResult>.completed(
        PluginInteractiveSkillResult(resource: skill, body: collected),
      );
    }

    if (prelude is! PluginAgentAuthoringPrelude) {
      throw StateError(
        'The Agent pre-body form returned an incompatible '
        '${prelude.runtimeType}.',
      );
    }
    final resolution = authoring.resolveAgent(
      resource,
      setup.target,
      PluginAgentAuthoringAnswers(
        description: prelude.description,
        tools: prelude.tools,
      ),
    );
    if (resolution is PluginResourceAuthoringAccepted<PluginAuthoredAgent>) {
      return FormSessionResult<PluginInteractiveResourceResult>.completed(
        PluginInteractiveAgentResult(
          resource: resolution.value,
          body: collected,
        ),
      );
    }
    final rejected =
        resolution as PluginResourceAuthoringRejected<PluginAuthoredAgent>;
    throw StateError(
      'Cannot complete a valid Agent editor boundary: '
      '${rejected.issues.map((issue) => issue.code).join(', ')}',
    );
  }

  Future<FormSessionResult<PluginCreationMetadataPresentation>>
  _defaultMetadataRunner(PluginMetadataPresentationSeed seed) {
    return PluginMetadataPresentationForm(
      seed: seed,
      service: _metadataPresentationService,
    ).run(_forms);
  }

  Future<FormSessionResult<bool>> _defaultReviewRunner(
    PluginInteractiveReview review,
  ) {
    return PluginReviewPublicationForm(review: review).run(_forms);
  }

  Future<PluginBodyOutcome> _defaultBodyRunner(
    LifecycleOptions options, {
    required PluginBodyResourceKind kind,
    required String name,
    required AuthoringProfile profile,
    String? editorChoice,
    PluginBodyValidator? validateBody,
  }) {
    final handoff = _resolvedEditorHandoff ??=
        _editorHandoff ??
        PluginEditorHandoff(service: _bodyCollectionService, forms: _forms);
    return handoff.collectBody(
      options,
      kind: kind,
      name: name,
      profile: profile,
      editorChoice: editorChoice,
      validateBody: validateBody,
    );
  }

  Future<PluginDraftCleanupReport> _defaultDraftCleanupRunner(
    LifecycleOptions options,
    Iterable<String> draftIds,
  ) => _bodyCollectionService.cleanupPublished(options, draftIds);

  /// Blank bodies are invalid; exact byte preservation, UTF-8 validity and
  /// the instruction-size boundary remain owned by the editor/draft service.
  static String? _validateEditedBody(PluginBodyCandidate candidate) {
    if (candidate.text.trim().isEmpty) {
      return 'The instruction body must not be blank.';
    }
    return null;
  }

  static AuthoringProfile _authoringProfileFor(PluginTarget target) {
    // Draft authoring has no portable/generic profile. The profile only
    // shapes the protected draft metadata matrix; Claude is the neutral
    // fallback for generic plugin resources, while native Antigravity
    // resources retain their profile.
    return target == PluginTarget.antigravity
        ? AuthoringProfile.antigravity
        : AuthoringProfile.claude;
  }

  LifecycleOptions _effectiveLifecycleOptions() {
    final provided = _lifecycleOptions;
    if (provided != null) return provided;
    return LifecycleOptions(
      processWorkingDirectory: fileSystem.currentDirectory.path,
      environment: Map<String, String>.unmodifiable(Platform.environment),
      scope: LifecycleScope.user,
    );
  }

  T _requireCompleted<T>(
    FormSessionResult<T> result, {
    required String phase,
    required Iterable<PluginBodyCollected> retainedDrafts,
  }) {
    if (result.isComplete) return result.value as T;
    if (result.isCancelled) {
      throw MambaException(
        'Plugin scaffolding was cancelled during $phase; nothing was '
        'published.${_retainedDraftText(retainedDrafts)}',
        exitCode: formSessionCancellationExitCode,
      );
    }
    throw MambaException(
      'The interactive form session ended during $phase before a submission '
      'or controlled cancellation; nothing was published.'
      '${_retainedDraftText(retainedDrafts)}',
      exitCode: 1,
    );
  }

  static String _retainedDraftText(
    Iterable<PluginBodyCollected> retainedDrafts,
  ) {
    final drafts = retainedDrafts.toList(growable: false);
    if (drafts.isEmpty) return '';
    final buffer = StringBuffer('\nRetained instruction drafts:');
    for (final draft in drafts) {
      buffer.write('\n  ${draft.draftId} at ${draft.draftPath}');
    }
    return buffer.toString();
  }

  static String _resourceKey(PluginCreationResourceName resource) =>
      '${resource.type.name}:${resource.name}';

  PluginInteractiveReview _buildReview(
    _PluginInteractiveReviewContext context,
  ) {
    final setup = context.setup;
    final skills = context.skills;
    final agents = context.agents;
    final mcps = context.mcps;
    final metadata = context.metadata;
    final presentation = context.presentation;
    final validation = context.validation;
    final collectedBodies = context.collectedBodies;
    final resourceOrder = context.resourceOrder;
    final errorCount = validation.diagnostics
        .where((diagnostic) => diagnostic.severity == DiagnosticSeverity.error)
        .length;
    final warnings = <String>[
      for (final diagnostic in validation.diagnostics)
        if (diagnostic.severity == DiagnosticSeverity.warning)
          '${diagnostic.code}${diagnostic.field == null ? '' : ' ${diagnostic.field}'}: '
              '${diagnostic.message}',
    ];
    final supportingCounts = <String, int>{
      'scripts': skills.fold<int>(
        0,
        (total, skill) => total + skill.scriptFiles.length,
      ),
      'references': skills.fold<int>(
        0,
        (total, skill) => total + skill.referenceFiles.length,
      ),
      'assets': skills.fold<int>(
        0,
        (total, skill) => total + skill.assetFiles.length,
      ),
    }..removeWhere((_, count) => count == 0);
    final assetPaths = <String>[
      for (final skill in skills)
        for (final file in skill.assetFiles)
          'skills/${skill.name}/assets/${file.basename}',
      if (presentation?.icon case final icon?)
        _normalizePresentationAssetPath(icon.packagePath),
      if (presentation?.logo case final logo?)
        _normalizePresentationAssetPath(logo.packagePath),
    ];
    final draftNotes = <String>[
      for (final resource in resourceOrder)
        if (collectedBodies[_resourceKey(resource)] case final collected?)
          '${resource.type == PluginCreationResourceType.skill ? 'skill' : 'agent'} '
              '${resource.name} draft ${collected.draftId}',
    ];
    return PluginInteractiveReview(
      targetSpelling: setup.target.spelling,
      destination: setup.destination,
      packageName: setup.packageName,
      skillNames: <String>[for (final skill in skills) skill.name],
      agentNames: <String>[for (final agent in agents) agent.name],
      mcpServerNames: <String>[for (final server in mcps) server.name],
      assetPaths: assetPaths,
      metadataSummary: _metadataSummary(metadata),
      validationSummary:
          'valid ($errorCount errors, ${warnings.length} warning'
          '${warnings.length == 1 ? '' : 's'})',
      warnings: warnings,
      supportingFileCounts: supportingCounts,
      draftNotes: draftNotes,
    );
  }

  /// Builds a presence-only metadata summary in declaration order.
  ///
  /// Metadata values are operator-authored rather than secret, but the fixed
  /// review remains value-conscious: it names only configured fields and a
  /// keyword count, never descriptions, URLs, names, email addresses, or
  /// keyword content.
  static List<String> _metadataSummary(PluginMetadata metadata) {
    final entries = <String>[
      if (metadata.version != null) 'version',
      if (metadata.description != null) 'description',
    ];
    final author = metadata.author;
    if (author != null) {
      final details = <String>[
        if (author.email != null) 'email',
        if (author.url != null) 'URL',
      ];
      entries.add(
        details.isEmpty ? 'author' : 'author (with ${details.join(', ')})',
      );
    }
    entries.addAll(<String>[
      if (metadata.homepage != null) 'homepage',
      if (metadata.repository != null) 'repository',
      if (metadata.license != null) 'license',
      if (metadata.keywords != null) 'keywords (${metadata.keywords!.length})',
    ]);
    return List<String>.unmodifiable(entries);
  }

  static String _normalizePresentationAssetPath(String packagePath) {
    return packagePath.startsWith('./')
        ? packagePath.substring(2)
        : packagePath;
  }

  String _renderValidationFailure(PluginPackageReport report) {
    final buffer = StringBuffer(
      'Static plugin package validation failed before review; nothing was '
      'published.\nDiagnostics:',
    );
    for (final diagnostic in report.diagnostics) {
      buffer.write(
        '\n  [${diagnostic.severity.name}] ${diagnostic.code}'
        '${diagnostic.field == null ? '' : ' ${diagnostic.field}'}: '
        '${diagnostic.message}',
      );
    }
    return buffer.toString();
  }

  Future<void> _validateStagedPackage(
    String stagedRoot,
    PluginTarget target,
  ) async {
    final report = PluginPackageValidator(fileSystem: fileSystem)
        .validate(stagedRoot, target);
    if (!report.valid) {
      throw MambaException(
        'The staged package no longer passes static validation; nothing was '
        'published.\n${_renderValidationFailure(report)}',
        exitCode: 1,
      );
    }
  }

  static String _successOutput({
    required PluginCreationSetup setup,
    required PluginPackageReport validation,
    required PluginDraftCleanupReport? cleanup,
  }) {
    final buffer = StringBuffer()
      ..writeln(
        'Published plugin package "${setup.packageName}" for '
        '${setup.target.spelling} at ${setup.destination}.',
      )
      ..writeln('Next steps:')
      ..writeln('  1. Inspect the published package files.')
      ..writeln(
        '  2. Run `agent_resource plugin validate '
        '"${setup.destination}" --target ${setup.target.spelling}`.',
      )
      ..writeln(
        '  3. Follow the target harness documentation to install or enable '
        'it; this command does not perform runtime activation.',
      );
    final failures = cleanup?.failures ?? const <PluginDraftCleanupFailure>[];
    if (failures.isNotEmpty) {
      buffer.writeln(
        'Warning: ${failures.length} published draft'
        '${failures.length == 1 ? '' : 's'} could not be cleaned and '
        'remain${failures.length == 1 ? 's' : ''} available:',
      );
      for (final failure in failures) {
        buffer.writeln('  ${failure.draftId}: ${failure.reason}');
      }
    }
    return buffer.toString();
  }
}
