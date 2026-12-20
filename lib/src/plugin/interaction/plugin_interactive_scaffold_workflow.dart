import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';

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
import '../plugin_agent_import.dart';
import '../plugin_import_collisions.dart';
import '../plugin_import_inventory.dart';
import '../plugin_import_resolver.dart';
import '../plugin_mcp_import.dart';
import '../plugin_package_validator.dart';
import '../plugin_remote_acquisition.dart';
import '../plugin_remote_locator.dart';
import '../plugin_resource_authoring.dart';
import '../plugin_skill_import.dart';
import '../plugin_target.dart';
import 'noctua_form_session_adapter.dart';
import 'plugin_import_selection_form.dart';
import 'plugin_metadata_presentation_form.dart';
import 'plugin_resource_authoring_form.dart';
import 'plugin_review_publication_form.dart';
import 'plugin_scaffold_setup_form.dart';

/// Runs the setup form and returns its converted domain value.
typedef PluginInteractiveSetupRunner =
    Future<FormSessionResult<PluginCreationSetup>> Function(
      PluginScaffoldSetupSeed seed,
    );

/// Runs the complete generated surface of one resource.
///
/// It returns a typed result rather than an erased object so the workflow
/// cannot silently mix resource kinds.
typedef PluginInteractiveResourceRunner =
    Future<FormSessionResult<PluginInteractiveResourceResult>> Function(
      PluginCreationSetup setup,
      PluginCreationResourceName resource,
    );

/// Runs the metadata and target-presentation section chain.
typedef PluginInteractiveMetadataRunner =
    Future<FormSessionResult<PluginCreationMetadataPresentation>> Function(
      PluginMetadataPresentationSeed seed,
    );

/// Runs the fixed review and returns the final publication decision.
typedef PluginInteractiveReviewRunner =
    Future<FormSessionResult<bool>> Function(PluginInteractiveReview review);

/// Statically validates one privately emitted package tree.
typedef PluginInteractivePackageValidation = PluginPackageReport Function(
  PluginEmittedPackage package,
);

/// Runs a multi-select form: inventory selection, or collision repair.
typedef PluginInteractiveSelectionRunner =
    Future<FormSessionResult<List<String>>> Function(
      String sourceLabel,
      List<PluginInventoryItem> items, {
      required bool truncated,
      String? note,
    });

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

/// A completed Skill.
final class PluginInteractiveSkillResult
    extends PluginInteractiveResourceResult {
  const PluginInteractiveSkillResult(this.resource);

  /// The emitter-compatible Skill value.
  final PluginAuthoredSkill resource;

  @override
  PluginCreationResourceType get type => PluginCreationResourceType.skill;

  @override
  String get name => resource.name;
}

/// A completed Agent.
final class PluginInteractiveAgentResult
    extends PluginInteractiveResourceResult {
  const PluginInteractiveAgentResult(this.resource);

  /// The emitter-compatible Agent value.
  final PluginAuthoredAgent resource;

  @override
  PluginCreationResourceType get type => PluginCreationResourceType.agent;

  @override
  String get name => resource.name;
}

/// A completed MCP server.
final class PluginInteractiveMcpResult extends PluginInteractiveResourceResult {
  const PluginInteractiveMcpResult(this.resource);

  /// The emitter-compatible MCP value.
  final PluginMcpServer resource;

  @override
  PluginCreationResourceType get type => PluginCreationResourceType.mcpServer;

  @override
  String get name => resource.name;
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
  });

  final PluginCreationSetup setup;
  final List<PluginAuthoredSkill> skills;
  final List<PluginAuthoredAgent> agents;
  final List<PluginMcpServer> mcps;
  final PluginMetadata metadata;
  final PluginTargetPresentation? presentation;
  final PluginPackageReport validation;
}

/// Composes the complete interactive creation workflow once.
///
/// The ordering is the product contract: setup, resources in strict Skills →
/// Agents → MCP order, metadata/presentation, private in-memory emission and
/// static validation, fixed value-conscious review, then exactly one
/// publication after the form session has captured the final decision.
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
    this._setupRunner,
    this._resourceRunner,
    this._metadataRunner,
    this._reviewRunner,
    this._selectionRunner,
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
       _forms = forms ?? NoctuaFormSessionAdapter();

  /// The filesystem used for source admission, staged validation and
  /// publication.
  final fslib.FileSystem fileSystem;

  final PluginPublicationService _publication;
  final PluginScaffoldSetupService _setupService;
  final PluginMetadataPresentationService _metadataPresentationService;
  final NoctuaFormSessionAdapter _forms;
  final PluginInteractiveSetupRunner? _setupRunner;
  final PluginInteractiveResourceRunner? _resourceRunner;
  final PluginInteractiveMetadataRunner? _metadataRunner;
  final PluginInteractiveReviewRunner? _reviewRunner;
  final PluginInteractiveSelectionRunner? _selectionRunner;
  final PluginInteractivePackageValidation? _validatePackage;
  final PluginPackageEmitter _emitter;

  /// Runs the complete interactive workflow for one parsed invocation.
  ///
  /// Controlled form cancellation and final-publication decline both throw a
  /// [MambaException] with status 7 after the terminal form session has
  /// ended. Neither path writes the destination.
  Future<String> run({
    required PluginScaffoldSetupSeed seed,
    String? description,
    List<String> importSkillLocators = const <String>[],
    List<String> importAgentLocators = const <String>[],
    List<String> importMcpLocators = const <String>[],
    List<String> approvedImportNames = const <String>[],
  }) async {
    final approvedNames = approvedImportNames.toSet();
    final setupResult = await (_setupRunner ?? _defaultSetupRunner)(seed);
    final setup = _requireCompleted(
      setupResult,
      phase: 'the setup form',
    );
    if (!pluginCreationTargetSupportsAgents(setup.target) &&
        setup.committedAgentCount > 0) {
      // A command-line commitment cannot be edited inside the setup form. When
      // the target was also chosen there rather than pre-answered, this is the
      // first point at which the incompatibility is known; it remains a usage
      // error and happens before every authoring form.
      throw MambaException(
        'The generic target does not support Agent resources; remove the '
        'committed --agent names or choose a target that supports Agents.',
        exitCode: 4,
      );
    }

    final importedSkills = <PluginImportedSkill>[];
    final importedAgents = <PluginImportedAgent>[];
    final importedMcps = <PluginImportedMcpServer>[];
    final resolver = PluginImportResolver(fileSystem: fileSystem);
    try {
      await _resolveImportContainers(
        skillLocators: importSkillLocators,
        agentLocators: importAgentLocators,
        mcpLocators: importMcpLocators,
        target: setup.target,
        resolver: resolver,
        importedSkills: importedSkills,
        importedAgents: importedAgents,
        importedMcps: importedMcps,
        approvedNames: approvedNames,
      );
      for (final locator in importSkillLocators) {
        if (_isContainerLocator(locator)) continue;
        importedSkills.add(await resolver.resolveSkill(locator));
      }
      await _repairCollisions(
        kind: PluginInventoryKind.skill,
        label: 'Skill collision repair',
        check: () => checkPluginSkillCollisions(
          imported: importedSkills,
          freshNames: _freshNames(
            setup,
            PluginCreationResourceType.skill,
          ),
        ),
        dropImported: (names) =>
            importedSkills.removeWhere((i) => names.contains(i.name)),
      );
      throwIfPluginSkillCollisions(
        checkPluginSkillCollisions(
          imported: importedSkills,
          freshNames: _freshNames(
            setup,
            PluginCreationResourceType.skill,
          ),
        ),
      );
      for (final locator in importAgentLocators) {
        if (_isContainerLocator(locator)) continue;
        importedAgents.add(
          await resolver.resolveAgent(
            locator,
            target: setup.target,
            approvedNames: approvedNames,
          ),
        );
      }
      await _repairCollisions(
        kind: PluginInventoryKind.agent,
        label: 'Agent collision repair',
        check: () => findPluginImportCollisions(
          importedNames: <String>[for (final i in importedAgents) i.name],
          freshNames: _freshNames(setup, PluginCreationResourceType.agent),
          noun: 'Agent',
          flag: '--import-agent',
          caseInsensitive: true,
        ),
        dropImported: (names) =>
            importedAgents.removeWhere((i) => names.contains(i.name)),
      );
      throwIfPluginAgentCollisions(
        imported: importedAgents,
        freshNames: _freshNames(setup, PluginCreationResourceType.agent),
      );
      for (final locator in importMcpLocators) {
        if (_isContainerLocator(locator) ||
            _isLocalMcpSelectionContainer(locator)) {
          continue;
        }
        importedMcps.add(await resolver.resolveMcp(locator));
      }
      await _repairCollisions(
        kind: PluginInventoryKind.mcpServer,
        label: 'MCP collision repair',
        check: () => findPluginImportCollisions(
          importedNames: <String>[for (final i in importedMcps) i.name],
          freshNames: _freshNames(
            setup,
            PluginCreationResourceType.mcpServer,
          ),
          noun: 'MCP server',
          flag: '--import-mcp',
          caseInsensitive: false,
        ),
        dropImported: (names) =>
            importedMcps.removeWhere((i) => names.contains(i.name)),
      );
      throwIfPluginMcpCollisions(
        imported: importedMcps,
        freshNames: _freshNames(
          setup,
          PluginCreationResourceType.mcpServer,
        ),
      );
      for (final approved in approvedNames) {
        final bound = <String>{
          for (final i in importedSkills) i.name,
          for (final i in importedAgents) i.name,
          for (final i in importedMcps) i.name,
        }.contains(approved);
        if (!bound) {
          throw MambaException(
            '--approve-import "$approved" does not name any imported '
            'resource.',
            exitCode: 4,
          );
        }
      }
    } on PluginSkillImportException catch (error) {
      throw MambaException(error.message, exitCode: error.exitCode);
    } on PluginAgentImportException catch (error) {
      throw MambaException(error.message, exitCode: error.exitCode);
    } on PluginMcpImportException catch (error) {
      throw MambaException(error.message, exitCode: error.exitCode);
    } on PluginRemoteLocatorException catch (error) {
      throw MambaException(error.message, exitCode: error.exitCode);
    }

    final skills = <PluginAuthoredSkill>[];
    final agents = <PluginAuthoredAgent>[];
    final mcps = <PluginMcpServer>[];

    for (final resource in setup.resourcesInAuthoringOrder) {
      final resourceResult = await (_resourceRunner ?? _defaultResourceRunner)(
        setup,
        resource,
      );
      final value = _requireCompleted(
        resourceResult,
        phase: 'the ${resource.name} resource form',
      );
      if (value.type != resource.type || value.name != resource.name) {
        throw StateError(
          'The ${resource.name} resource form returned incompatible '
          '${value.type.name} resource ${value.name}.',
        );
      }
      switch (value) {
        case PluginInteractiveSkillResult(resource: final skill):
          skills.add(skill);
        case PluginInteractiveAgentResult(resource: final agent):
          agents.add(agent);
        case PluginInteractiveMcpResult(resource: final server):
          mcps.add(server);
      }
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
    );

    final source = PluginPackageSource(
      metadata: metadataPresentation.metadata,
      skills: <PluginSkill>[
        for (final imported in importedSkills) imported.skill,
      ],
      authoredSkills: skills,
      agents: <PluginAuthoredAgent>[
        ...agents,
        for (final imported in importedAgents) imported.agent,
      ],
      mcpServers: <PluginMcpServer>[
        ...mcps,
        for (final imported in importedMcps) imported.server,
      ],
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
      ),
    );
    final reviewResult = await (_reviewRunner ?? _defaultReviewRunner)(review);
    final decision = _requireCompleted(
      reviewResult,
      phase: 'the final review',
    );
    if (!decision) {
      throw MambaException(
        'Publication declined; nothing was published.',
        exitCode: formSessionCancellationExitCode,
      );
    }

    // The final form has completed. This is the single filesystem publication
    // side effect of the workflow; no Noctua retry handler owns or repeats it.
    final request = PluginPublicationRequest.forPackage(
      destination: setup.destination,
      package: package,
      validateStaged: (stagedRoot) =>
          _validateStagedPackage(stagedRoot, setup.target),
    );
    final publication = setup.pluginDirectory == null
        ? await _publication.publish(request)
        : await _publication.publishIntoDirectory(request);
    if (publication.status == PluginPublicationStatus.uncertain) {
      throw MambaException(
        pluginPublicationUncertainMessage(publication),
        exitCode: 1,
      );
    }

    return _successOutput(setup: setup, evidence: resolver.evidence);
  }

  List<String> _freshNames(
    PluginCreationSetup setup,
    PluginCreationResourceType type,
  ) {
    return <String>[
      for (final resource in setup.resourcesInAuthoringOrder)
        if (resource.type == type) resource.name,
    ];
  }

  /// Collision repair: the operator explicitly deselects colliding imports
  /// (or cancels); surviving collisions fail with the normal diagnostic.
  Future<void> _repairCollisions({
    required PluginInventoryKind kind,
    required String label,
    required List<PluginImportCollision> Function() check,
    required void Function(Set<String> dropped) dropImported,
  }) async {
    var collisions = check();
    if (collisions.isEmpty) return;
    final involved = <String>{
      for (final c in collisions) ...<String>[
        c.importedName,
        if (c.kind == PluginImportCollisionKind.importToImport) c.otherName,
      ],
    };
    final items = <PluginInventoryItem>[
      for (final name in involved)
        PluginInventoryItem(kind: kind, relativePath: 'import:$name'),
    ];
    final deselected = await _runSelection(
      label,
      items,
      truncated: false,
      note:
          'Collision repair: check each import to deselect, or cancel. '
          'Fresh names can be renamed by going back through setup.',
    );
    dropImported(<String>{
      for (final id in deselected)
        items
            .firstWhere((i) => i.qualifiedId == id)
            .relativePath
            .substring('import:'.length),
    });
    collisions = check();
    if (collisions.isNotEmpty) {
      throw MambaException(
        collisions.map((c) => c.formatDiagnostic()).join('\n'),
        exitCode: 4,
      );
    }
  }

  bool _isContainerLocator(String locator) {
    if (!isRemotePluginLocator(locator)) return false;
    return parsePluginRemoteLocator(locator).isContainer;
  }

  /// Whether a local `--import-mcp` locator names a multi-key document
  /// needing explicit key selection (no `#<key>` fragment).
  bool _isLocalMcpSelectionContainer(String locator) {
    if (isRemotePluginLocator(locator) || locator.contains('#')) {
      return false;
    }
    final file = fileSystem.file(fileSystem.path.canonicalize(locator.trim()));
    if (!file.existsSync()) return false;
    try {
      return parsePluginMcpDocument(
        file.readAsStringSync(),
        sourceLabel: locator,
      ).length >
          1;
    } on PluginMcpImportException {
      return false;
    }
  }

  /// Acquires every remote container once (deduplicated by repository URL),
  /// inventories it, runs the explicit selection form, and loads the
  /// selected resources through the per-kind loaders. Local multi-key MCP
  /// documents use the same selection form for their server keys.
  Future<void> _resolveImportContainers({
    required List<String> skillLocators,
    required List<String> agentLocators,
    required List<String> mcpLocators,
    required PluginTarget target,
    required PluginImportResolver resolver,
    required List<PluginImportedSkill> importedSkills,
    required List<PluginImportedAgent> importedAgents,
    required List<PluginImportedMcpServer> importedMcps,
    required Set<String> approvedNames,
  }) async {
    const acquisition = PluginRemoteAcquisitionService();
    var workspaceIndex = 0;

    // Remote containers, deduplicated across all three flag kinds by repo URL.
    final remoteContainers = <String, PluginRemoteLocator>{};
    for (final locator in <String>[
      ...skillLocators,
      ...agentLocators,
      ...mcpLocators,
    ]) {
      if (!_isContainerLocator(locator)) continue;
      final parsed = parsePluginRemoteLocator(locator);
      remoteContainers.putIfAbsent(parsed.repoUrl, () => parsed);
    }
    for (final parsed in remoteContainers.values) {
      final workspacePath = fileSystem.path.join(
        'plugin-import-workspace',
        'container-${workspaceIndex++}',
      );
      final root = await acquisition.acquireContainer(
        parsed,
        workspacePath: workspacePath,
        fileSystem: fileSystem,
      );
      final scan = scanPluginImportContainer(root, fileSystem: fileSystem);
      final selection = await _runSelection(
        parsed.raw,
        scan.items,
        truncated: scan.truncated,
      );
      for (final qualifiedId in selection) {
        final item = scan.items.firstWhere((i) => i.qualifiedId == qualifiedId);
        await _loadContainerItem(
          root,
          item,
          target: target,
          approvedNames: approvedNames,
          importedSkills: importedSkills,
          importedAgents: importedAgents,
          importedMcps: importedMcps,
        );
      }
    }

    // Local multi-key MCP documents: same selection form over server keys.
    for (final locator in mcpLocators) {
      if (!_isLocalMcpSelectionContainer(locator)) continue;
      final filePath = fileSystem.path.canonicalize(locator.trim());
      final document = parsePluginMcpDocument(
        fileSystem.file(filePath).readAsStringSync(),
        sourceLabel: locator,
      );
      final items = <PluginInventoryItem>[
        for (final key in (document.keys.toList()..sort()))
          PluginInventoryItem(
            kind: PluginInventoryKind.mcpServer,
            relativePath: filePath,
            entryKey: key,
          ),
      ];
      final selection = await _runSelection(
        locator,
        items,
        truncated: false,
      );
      for (final selected in selection) {
        final item = items.firstWhere((i) => i.qualifiedId == selected);
        importedMcps.add(
          loadLocalMcpServer(
            filePath,
            entryKey: item.entryKey,
            fileSystem: fileSystem,
          ),
        );
      }
    }
  }

  Future<List<String>> _runSelection(
    String sourceLabel,
    List<PluginInventoryItem> items, {
    required bool truncated,
    String? note,
  }) async {
    final runner = _selectionRunner;
    final result = runner != null
        ? await runner(sourceLabel, items, truncated: truncated, note: note)
        : await PluginImportSelectionForm(
            sourceLabel: sourceLabel,
            items: items,
            truncated: truncated,
            note: note,
          ).run(_forms);
    return _requireCompleted(
      result,
      phase: 'the import inventory selection for $sourceLabel',
    );
  }

  Future<void> _loadContainerItem(
    String root,
    PluginInventoryItem item, {
    required PluginTarget target,
    required Set<String> approvedNames,
    required List<PluginImportedSkill> importedSkills,
    required List<PluginImportedAgent> importedAgents,
    required List<PluginImportedMcpServer> importedMcps,
  }) async {
    final path = fileSystem.path.joinAll(<String>[
      root,
      ...item.relativePath.split('/'),
    ]);
    switch (item.kind) {
      case PluginInventoryKind.skill:
        importedSkills.add(
          loadLocalExactSkill(path, fileSystem: fileSystem),
        );
      case PluginInventoryKind.agent:
        importedAgents.add(
          loadLocalExactAgent(
            path,
            target: target,
            fileSystem: fileSystem,
            approvedNames: approvedNames,
          ),
        );
      case PluginInventoryKind.mcpServer:
        importedMcps.add(
          loadLocalMcpServer(
            path,
            entryKey: item.entryKey,
            fileSystem: fileSystem,
          ),
        );
    }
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

  Future<FormSessionResult<PluginInteractiveResourceResult>>
  _defaultResourceRunner(
    PluginCreationSetup setup,
    PluginCreationResourceName resource,
  ) async {
    final authoring = PluginResourceAuthoring(fileSystem: fileSystem);
    if (resource.type == PluginCreationResourceType.mcpServer) {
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

    final steps = _stepsFor(
      setup,
      authoring,
      resource,
      PluginResourceAuthoringStepPart.single,
    );
    if (steps.length != 1) {
      throw StateError(
        'No generated authoring form exists for '
        '${resource.type.name} ${resource.name}.',
      );
    }
    final result = await _runAuthoringStep(steps.single);
    final incomplete = _incompleteResourceResult(result);
    if (incomplete != null) return incomplete;

    final value = result.value;
    if (resource.type == PluginCreationResourceType.skill) {
      if (value is! PluginAuthoredSkill) {
        throw StateError(
          'The Skill form returned an incompatible ${value.runtimeType}.',
        );
      }
      return FormSessionResult<PluginInteractiveResourceResult>.completed(
        PluginInteractiveSkillResult(value),
      );
    }
    if (value is! PluginAuthoredAgent) {
      throw StateError(
        'The Agent form returned an incompatible ${value.runtimeType}.',
      );
    }
    return FormSessionResult<PluginInteractiveResourceResult>.completed(
      PluginInteractiveAgentResult(value),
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

  /// Whether [path] lists at least one entry.
  ///
  /// This only decides whether the final confirmation asks about merging;
  /// the publication boundary re-validates the directory at write time. A
  /// directory that cannot be listed is treated as non-empty so the merge is
  /// still confirmed explicitly.
  bool _directoryContainsEntries(String path) {
    try {
      return fileSystem
          .directory(path)
          .listSync(followLinks: false)
          .isNotEmpty;
    } on Object {
      return true;
    }
  }

  T _requireCompleted<T>(
    FormSessionResult<T> result, {
    required String phase,
  }) {
    if (result.isComplete) return result.value as T;
    if (result.isCancelled) {
      throw MambaException(
        'Plugin scaffolding was cancelled during $phase; nothing was '
        'published.',
        exitCode: formSessionCancellationExitCode,
      );
    }
    throw MambaException(
      'The interactive form session ended during $phase before a submission '
      'or controlled cancellation; nothing was published.',
      exitCode: 1,
    );
  }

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
    return PluginInteractiveReview(
      targetSpelling: setup.target.spelling,
      destination: setup.destination,
      packageName: setup.packageName,
      mergesIntoExistingDirectory:
          setup.pluginDirectory != null &&
          _directoryContainsEntries(setup.pluginDirectory!),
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
    List<String> evidence = const <String>[],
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
    for (final line in evidence) {
      buffer.writeln('Import evidence: $line');
    }
    return buffer.toString();
  }
}
