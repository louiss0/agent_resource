import 'dart:convert';
import 'dart:io' show Platform;

import 'package:crypto/crypto.dart';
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
import '../plugin_file_observation.dart';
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

/// Runs the generated form surface of one resource.
///
/// Skill and Agent runners receive every body handoff collected so far. The
/// returned object is the emitter-compatible resource value; an MCP runner
/// owns both the transport and detail boundaries internally.
typedef PluginInteractiveResourceRunner =
    Future<FormSessionResult<Object?>> Function(
      PluginCreationSetup setup,
      PluginCreationResourceName resource,
      List<PluginInstructionBodyHandoff> bodyHandoffs,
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

    final handoffs = <PluginInstructionBodyHandoff>[];
    final collectedBodies = <String, PluginBodyCollected>{};
    final skills = <PluginAuthoredSkill>[];
    final agents = <PluginAuthoredAgent>[];
    final mcps = <PluginMcpServer>[];
    final resourceOrder = <PluginCreationResourceName>[];

    for (final resource in setup.resourcesInAuthoringOrder) {
      PluginBodyCollected? collected;
      if (resource.type == PluginCreationResourceType.skill ||
          resource.type == PluginCreationResourceType.agent) {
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
        if (outcome is PluginBodyDiscarded) {
          // A declined re-edit discards only this resource. Its draft is not
          // part of the package and is therefore never passed to cleanup.
          continue;
        }
        collected = outcome as PluginBodyCollected;
        final bodyBytes = utf8.encode(collected.text);
        handoffs.add(
          PluginInstructionBodyHandoff(
            type: resource.type,
            name: resource.name,
            bodyBytes: bodyBytes,
          ),
        );
        collectedBodies[_resourceKey(resource)] = collected;
      }

      final resourceResult = await (_resourceRunner ?? _defaultResourceRunner)(
        setup,
        resource,
        List<PluginInstructionBodyHandoff>.unmodifiable(handoffs),
      );
      final value = _requireCompleted(
        resourceResult,
        phase: 'the ${resource.name} resource form',
        retainedDrafts: collectedBodies.values,
      );
      switch ((resource.type, value)) {
        case (
          PluginCreationResourceType.skill,
          final PluginAuthoredSkill skill,
        ):
          if (skill.name != resource.name) {
            throw StateError('The Skill form returned the wrong resource.');
          }
          skills.add(skill);
          resourceOrder.add(resource);
        case (
          PluginCreationResourceType.agent,
          final PluginAuthoredAgent agent,
        ):
          if (agent.name != resource.name) {
            throw StateError('The Agent form returned the wrong resource.');
          }
          agents.add(agent);
          resourceOrder.add(resource);
        case (
          PluginCreationResourceType.mcpServer,
          final PluginMcpServer server,
        ):
          if (server.name != resource.name) {
            throw StateError('The MCP form returned the wrong resource.');
          }
          mcps.add(server);
          resourceOrder.add(resource);
        default:
          throw StateError(
            'The ${resource.name} resource form returned an incompatible '
            'value of type ${value.runtimeType}.',
          );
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
      setup: setup,
      skills: skills,
      agents: agents,
      mcps: mcps,
      presentation: metadataPresentation.presentation,
      validation: validation,
      collectedBodies: collectedBodies,
      resourceOrder: resourceOrder,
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

    final expected = <PluginScaffoldFileObservation>[
      for (final file in package.files)
        PluginScaffoldFileObservation(
          path: file.path,
          byteLength: file.bytes.length,
          sha256: sha256.convert(file.bytes).toString(),
        ),
    ];

    // The final form has completed. This is the single filesystem publication
    // side effect of the workflow; no Noctua retry handler owns or repeats it.
    final publication = await _publication.publish(
      PluginPublicationRequest(
        destination: setup.destination,
        package: package,
        expected: expected,
        validateStaged: (stagedRoot) =>
            _validateStagedPackage(stagedRoot, setup.target),
      ),
    );
    if (publication.status == PluginPublicationStatus.uncertain) {
      throw MambaException(
        'The publication outcome is uncertain and requires reviewed '
        'recovery: ${publication.detail ?? 'the placement could not be verified'}'
        '${publication.stagedPath != null ? ' Staging evidence remains at ${publication.stagedPath}.' : ''}',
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

  Future<FormSessionResult<Object?>> _defaultResourceRunner(
    PluginCreationSetup setup,
    PluginCreationResourceName resource,
    List<PluginInstructionBodyHandoff> bodyHandoffs,
  ) async {
    final authoring = PluginResourceAuthoring(
      fileSystem: fileSystem,
      bodyHandoffs: bodyHandoffs,
    );
    final steps = <NoctuaPaginatedFormStep>[
      for (final step in PluginResourceAuthoringForm(
        setup: setup,
        service: authoring,
      ).buildSteps())
        if (step.type == resource.type && step.resourceName == resource.name)
          step,
    ];
    if (steps.isEmpty) {
      throw StateError(
        'No generated authoring form exists for ${resource.type.name} '
        '${resource.name}.',
      );
    }
    final sequence = await _forms.runPaginatedFormSequence(steps);
    if (sequence.isCancelled) return FormSessionResult<Object?>.cancelled();
    if (!sequence.isComplete) return FormSessionResult<Object?>.incomplete();
    final values = sequence.value!;
    return FormSessionResult<Object?>.completed(values.last);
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

  PluginInteractiveReview _buildReview({
    required PluginCreationSetup setup,
    required List<PluginAuthoredSkill> skills,
    required List<PluginAuthoredAgent> agents,
    required List<PluginMcpServer> mcps,
    required PluginTargetPresentation? presentation,
    required PluginPackageReport validation,
    required Map<String, PluginBodyCollected> collectedBodies,
    required List<PluginCreationResourceName> resourceOrder,
  }) {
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
      validationSummary:
          'valid ($errorCount errors, ${warnings.length} warning'
          '${warnings.length == 1 ? '' : 's'})',
      warnings: warnings,
      supportingFileCounts: supportingCounts,
      draftNotes: draftNotes,
    );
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
