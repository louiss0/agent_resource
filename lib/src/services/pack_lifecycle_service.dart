import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:logsmith/logsmith.dart';
import 'package:mamba/mamba.dart';

import '../diagnostics/app_diagnostics.dart';
import '../configuration/effective_configuration.dart';
import 'configuration_workflow_service.dart';
import '../harness/harness_catalog.dart';
import '../installation/installation_plan.dart';
import '../installation/skill_root_markdown_migration.dart';
import '../mcp/mcp_native.dart' show mcpCanonicalDigest;
import '../mcp/mcp_types.dart' show McpHarness;
import '../pack/github_release_resolver.dart';
import '../pack/pack_adhoc.dart';
import '../pack/pack_acquisition.dart';
import '../pack/pack_candidate_assembly.dart';
import '../pack/pack_install_pipeline.dart';
import '../pack/pack_lane_operations.dart';
import '../pack/pack_operation_support.dart';
import '../pack/pack_configuration.dart';
import '../pack/pack_discovery.dart';
import '../pack/pack_mcp_admission.dart';
import '../pack/pack_models.dart';
import '../pack/pack_policy.dart';
import '../pack/pack_requests.dart';
import '../pack/pack_state.dart';
import '../pack/pack_selection.dart';
import '../pack/pack_validation.dart';
import '../pack/skill_admission.dart';
import 'acquisition_service.dart';
import 'agent_lifecycle_service.dart';
import 'lifecycle_state_service.dart';
import 'mcp_validation_service.dart';
import 'pack_discovery_service.dart';
import 'pack_installation_unit_factory.dart';
import '../pack/pack_mcp_installer.dart';
import 'pack_prompt_service.dart';
import 'skill_lifecycle_service.dart';

export '../pack/pack_models.dart'
    show PackOperation, PackResourceType, packDefaultResourceTypes;

export '../pack/pack_requests.dart'
    show PackPrompts, PackLifecycleRequest, PackDiscoveryRequest;

interface class PackLifecycleService {
  PackLifecycleService({
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    this._state,
    this._mcpValidation,
    this.prompts = const PackPrompts(),
    AppDiagnostics? diagnostics,
  }) : _fileSystem = fileSystem,
       _acquisition = null,
       _admission = SkillAdmission(fileSystem: fileSystem),
       _releaseResolver = null,
       _log = diagnostics,
       operatingSystem = Platform.operatingSystem;

  PackLifecycleService.withDependencies({
    AcquisitionService? acquisition,
    this._state,
    SkillAdmission? admission,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    this._releaseResolver = const GithubReleaseResolver(),
    this.prompts = const PackPrompts(),
    this.operatingSystem,
    this._mcpValidation,
    AppDiagnostics? diagnostics,
  }) : _fileSystem = fileSystem,
       _acquisition = acquisition ?? AcquisitionService(fileSystem: fileSystem),
       _admission = admission ?? SkillAdmission(fileSystem: fileSystem),
       _log = diagnostics;

  final fslib.FileSystem _fileSystem;
  final AcquisitionService? _acquisition;
  final LifecycleStateService? _state;
  final SkillAdmission _admission;
  final GithubReleaseResolver? _releaseResolver;
  final PackPrompts prompts;
  final String? operatingSystem;
  final McpValidationService? _mcpValidation;
  final AppDiagnostics? _log;

  late final LifecycleStateService _lifecycleState =
      _state ?? LifecycleStateService(io: LifecycleIO(fs: _fileSystem));
  late final SkillLifecycleService _skills = SkillLifecycleService(
    state: _lifecycleState,
    fileSystem: _fileSystem,
    log: _log,
    acquisition: _acquisition,
  );
  late final PackStateSerializer _packStateSerializer = PackStateSerializer(
    fileSystem: _fileSystem,
    observeBaseline: _lifecycleState.observeBaseline,
  );
  late final PackCatalogReader _catalogReader = PackCatalogReader(
    fileSystem: _fileSystem,
  );
  late final PackValidationInspector _validationInspector =
      PackValidationInspector(fileSystem: _fileSystem, admission: _admission);
  late final PackInstallationUnitFactory _unitFactory =
      PackInstallationUnitFactory(
        fileSystem: _fileSystem,
        skills: _skills,
        agents: _agents,
        operatingSystem: operatingSystem,
      );
  late final AgentLifecycleService _agents = AgentLifecycleService(
    state: _lifecycleState,
    fileSystem: _fileSystem,
  );
  late final PackPromptService _promptService = PackPromptService(
    fileSystem: _fileSystem,
  );
  late final PackDiscoveryService _discovery = PackDiscoveryService(
    fileSystem: _fileSystem,
    prompts: _promptService,
  );
  late final PackMcpAdmissionService _mcpAdmission = PackMcpAdmissionService(
    fileSystem: _fileSystem,
    validation: _mcpValidation,
  );
  late final McpValidationService _mcpValidationService =
      _mcpValidation ?? McpValidationService(fileSystem: _fileSystem);
  AcquisitionService get _acquirer =>
      _acquisition ?? AcquisitionService(fileSystem: _fileSystem);
  GithubReleaseResolver get _releases =>
      _releaseResolver ?? const GithubReleaseResolver();

  late final PackAcquisitionCoordinator _packAcquisition =
      PackAcquisitionCoordinator(
        fileSystem: _fileSystem,
        acquirer: _acquirer,
        releases: _releases,
        confirm: _promptYesNo,
        choose: _promptChoice,
      );

  late final PackOperationSupport _operationSupport = PackOperationSupport(
    fileSystem: _fileSystem,
    lifecycleState: _lifecycleState,
    stateSerializer: _packStateSerializer,
    prompts: prompts,
    log: _log,
  );
  late final PackCandidateAssembly _candidateAssembly = PackCandidateAssembly(
    fileSystem: _fileSystem,
    lifecycleState: _lifecycleState,
    catalogReader: _catalogReader,
    validationInspector: _validationInspector,
    discovery: _discovery,
    admission: _admission,
    agents: _agents,
    support: _operationSupport,
  );
  late final PackLaneOperations _laneOperations = PackLaneOperations(
    fileSystem: _fileSystem,
    lifecycleState: _lifecycleState,
    unitFactory: _unitFactory,
    acquisition: _packAcquisition,
    catalogReader: _catalogReader,
    support: _operationSupport,
    candidateAssembly: _candidateAssembly,
  );

  late final PackInstallPipeline _installPipeline = PackInstallPipeline(
    fileSystem: _fileSystem,
    lifecycleState: _lifecycleState,
    unitFactory: _unitFactory,
    acquisition: _packAcquisition,
    catalogReader: _catalogReader,
    promptService: _promptService,
    support: _operationSupport,
    candidateAssembly: _candidateAssembly,
    laneOperations: _laneOperations,
    resolveEffectiveInstall: _effectiveInstall,
    resolveTargets: _targets,
    resolveMethod: _method,
  );

  Future<PackOperationResult> execute(PackLifecycleRequest request) async {
    final started = DateTime.now();
    try {
      var result = await _execute(request);
      result = await _registerAdHocPack(request, result);
      _logPackOutcomes(request, result, started);
      final plan = result.plan;
      if (plan != null) {
        (_log ?? AppDiagnostics.sharedSilent).info(
          'pack plan built',
          attrs: {
            'event': 'pack.plan.built',
            'operation': request.operation.name,
            'plan_id': plan.planId,
            'resource_count': plan.resources.length,
            'harness': request.target,
            'scope': result.context['scope'],
            'dry_run': request.dryRun,
            'duration_ms': DateTime.now().difference(started).inMilliseconds,
          },
        );
        if (request.dryRun) {
          (_log ?? AppDiagnostics.sharedSilent).info(
            'pack dry run selected',
            attrs: {
              'event': 'pack.plan.dry_run',
              'operation': request.operation.name,
              'plan_id': plan.planId,
              'resource_count': plan.resources.length,
              'scope': result.context['scope'],
            },
          );
        }
      }
      return await _saveInstallationPreferences(request, result);
    } on MambaException catch (error) {
      (_log ?? AppDiagnostics.sharedSilent).warning(
        'pack operation refused',
        attrs: {
          'event': 'pack.operation.refused',
          'operation': request.operation.name,
          'dry_run': request.dryRun,
          'failure_category': _packFailureCategory(error.exitCode),
          'exit_code': error.exitCode,
          'duration_ms': DateTime.now().difference(started).inMilliseconds,
        },
      );
      rethrow;
    }
  }

  Future<PackOperationResult> _saveInstallationPreferences(
    PackLifecycleRequest request,
    PackOperationResult result,
  ) async {
    if (request.operation != PackOperation.install ||
        !request.interactive ||
        request.yes ||
        request.dryRun ||
        request.noSave ||
        result.outcome != 'completed' ||
        result.resources.any(
          (resource) =>
              resource.disposition == PackDisposition.failed ||
              resource.disposition == PackDisposition.notAttempted,
        )) {
      return result;
    }
    final plan = result.plan;
    if (plan == null) return result;
    final installedNames = result.resources
        .where((resource) => resource.disposition == PackDisposition.installed)
        .map((resource) => '${resource.type}\u0000${resource.name}')
        .toSet();
    final installed = plan.resources
        .where(
          (resource) =>
              (resource.type == 'skill' || resource.type == 'agent') &&
              installedNames.contains('${resource.type}\u0000${resource.name}'),
        )
        .toList();
    final targets =
        installed.expand((resource) => resource.targets).toSet().toList()
          ..sort();
    if (targets.isEmpty) return result;
    final methods = installed
        .where((resource) => resource.type == 'skill')
        .map((resource) => resource.method)
        .whereType<String>()
        .toSet();
    final preferences = <String>[
      'cli.install.targets=${targets.join(',')}',
      if (methods.length == 1)
        'cli.install.skill_method=${methods.single == 'sourceLink' ? 'source-link' : methods.single}',
    ];
    final context = _context(request);
    try {
      if (!await _promptYesNo(
        'Save ${context.scope.name} installation preferences (${preferences.join(', ')})?',
      )) {
        return result;
      }
      await ConfigurationWorkflowService(
        fileSystem: _fileSystem,
        environment: request.environment,
        operatingSystem: operatingSystem,
      ).execute(
        ConfigurationWorkflowRequest(
          operation: ConfigurationWorkflowOperation.prefer,
          scope: context.scope == LifecycleScope.project
              ? PackConfigurationScope.project
              : PackConfigurationScope.user,
          cwd: context.cwd,
          projectRoot: context.projectRoot,
          home: context.home,
          configPath: request.configPath,
          preferences: preferences,
          apply: true,
        ),
      );
      return result;
    } on Exception catch (error) {
      return PackOperationResult(
        operation: result.operation,
        outcome: result.outcome,
        context: result.context,
        source: result.source,
        resources: result.resources,
        warnings: [
          ...result.warnings,
          PackWarning(
            id: 'preference-save-failed',
            message:
                'Installation succeeded, but preferences were not saved: $error',
          ),
        ],
        dryRun: result.dryRun,
        plan: result.plan,
      );
    }
  }

  String _packFailureCategory(int exitCode) => switch (exitCode) {
    3 => 'cancelled',
    2 => 'invalid_input',
    4 => 'recovery_required',
    130 => 'interrupted',
    _ => 'operation_failed',
  };

  void _logPackOutcomes(
    PackLifecycleRequest request,
    PackOperationResult result,
    DateTime started,
  ) {
    final log = _log ?? AppDiagnostics.sharedSilent;
    final duration = DateTime.now().difference(started).inMilliseconds;
    final succeeded = result.resources
        .where(
          (resource) => const {
            'installed',
            'updated',
            'removed',
            'rolledBack',
            'validated',
          }.contains(resource.disposition.wireName),
        )
        .length;
    final skipped = result.resources
        .where(
          (resource) => const {
            'unchanged',
            'keptLocal',
            'observed',
            'notAttempted',
          }.contains(resource.disposition.wireName),
        )
        .length;
    final failed = result.resources
        .where((resource) => resource.disposition == PackDisposition.failed)
        .length;
    for (final resource in result.resources) {
      log.info(
        'pack resource outcome recorded',
        attrs: {
          'event': 'pack.resource.outcome',
          'operation': request.operation.name,
          'resource_kind': resource.type,
          'harness': request.target,
          'scope': result.context['scope'],
          'outcome': _packOutcomeName(resource.disposition),
          'dry_run': request.dryRun,
          'duration_ms': duration,
        },
      );
    }
    final counts = <String, Object?>{
      'event': failed > 0
          ? 'pack.operation.partially_failed'
          : 'pack.operation.completed',
      'operation': request.operation.name,
      'resource_count': result.resources.length,
      'attempted_count': succeeded + failed,
      'succeeded_count': succeeded,
      'skipped_count': skipped,
      'failed_count': failed,
      'dry_run': request.dryRun,
      'duration_ms': duration,
    };
    if (failed > 0) {
      log.warning('pack operation partially failed', attrs: counts);
    } else {
      log.success('pack operation completed', attrs: counts);
    }
  }

  String _packOutcomeName(PackDisposition disposition) {
    return switch (disposition.wireName) {
      'rolledBack' => 'rolled_back',
      'keptLocal' || 'observed' || 'notAttempted' => 'skipped',
      final value => value,
    };
  }

  Future<PackOperationResult> _execute(PackLifecycleRequest request) async {
    _validateRequest(request);
    final requestedTypes = _requestResourceTypes(request);
    if (requestedTypes.contains(PackResourceType.mcp)) {
      return _executeMcpPackRequest(request, requestedTypes);
    }
    if (request.operation != PackOperation.validate &&
        request.resourceTypes.isNotEmpty) {
      return _executeTypedPackRequest(request);
    }
    final context = _context(request);
    final configuration = _loadConfiguration(request, context);
    if (request.operation == PackOperation.configValidate) {
      return _validateConfiguration(request, configuration);
    }
    final pack = _resolvePack(request.pack!, configuration, context);
    if (pack == null) {
      throw MambaException(
        'No configured pack or source matches ${request.pack} in ${configuration.configPath}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    if (request.operation == PackOperation.validate) {
      return _validatePack(request, context, configuration, pack);
    }
    if (request.scope == null && !request.interactive) {
      throw MambaException(
        'Noninteractive mutations require explicit --scope project|user.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    if (!request.dryRun && !request.yes && !request.interactive) {
      throw MambaException(
        'Unattended mutation requires --yes after all special choices are explicit.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }

    _validateModeConflicts(request, pack);
    try {
      // The reviewed plan of a pack operation is refused while a coordinated
      // transaction reserves the pack or one of its members. The applied
      // mutation repeats the check inside the lifecycle coordination domain.
      _lifecycleState.checkPendingConversions(
        context,
        packKeys: {pack.key, ?request.to},
      );
      return await switch (request.operation) {
        PackOperation.install ||
        PackOperation.update => _installPipeline.installOrUpdate(
          request,
          context,
          configuration,
          pack,
        ),
        PackOperation.migrate => _laneOperations.migrate(
          request,
          context,
          configuration,
          pack,
        ),
        PackOperation.remove => _laneOperations.remove(
          request,
          context,
          configuration,
          pack,
        ),
        PackOperation.sourceAssociate ||
        PackOperation.sourceChange => _installPipeline.associateSource(
          request,
          context,
          configuration,
          pack,
        ),
        PackOperation.rollback => _laneOperations.rollback(
          request,
          context,
          configuration,
          pack,
        ),
        PackOperation.cleanup => _laneOperations.cleanup(
          request,
          context,
          configuration,
          pack,
        ),
        PackOperation.validate ||
        PackOperation.configValidate => throw StateError('Handled above.'),
      };
    } on MambaException catch (error) {
      if (!request.dryRun) rethrow;
      final names = request.only.isEmpty ? <String>[pack.key] : request.only;
      final plan = PackPlan.create(
        operation: '${request.resourceType.name}s.${request.operation.name}',
        context: _contextJson(request, context, configuration),
        source: {'pack': pack.key, 'track': _trackJson(pack.update.track)},
        resources: [
          for (final name in names)
            PackResourcePlan(
              type: request.resourceType.name,
              name: name,
              action: 'blocked',
              blockers: [error.message],
            ),
        ],
      );
      throw MambaException(
        'Dry-run is blocked; no managed state was published.\n${plan.renderText()}',
        exitCode: error.exitCode,
      );
    }
  }

  /// Runs the opt-in MCP selection. `validate` only admits and reports;
  /// `install` additionally builds a reviewed entry-only plan and, after
  /// explicit approval, writes only the named native entries and records
  /// their ownership. Every other MCP pack operation is refused before any
  /// acquisition or native effect.
  Future<PackOperationResult> _executeMcpPackRequest(
    PackLifecycleRequest request,
    List<PackResourceType> types,
  ) async {
    if (types.length > 1) {
      throw MambaException(
        'The mcp type is an isolated opt-in selection; do not combine it with '
        'another resource type. The selection is refused before any effect.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    if (request.operation != PackOperation.install &&
        request.operation != PackOperation.validate) {
      throw MambaException(
        'pack --type mcp does not support ${request.operation.name}; only '
        'install and validate are defined for MCP selections. Nothing was '
        'written.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final context = _context(request);
    final configuration = _loadConfiguration(request, context);
    final pack = _resolvePack(request.pack!, configuration, context);
    if (pack == null) {
      throw MambaException(
        'No configured pack or source matches ${request.pack} in ${configuration.configPath}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final acquired = await _packAcquisition.acquire(
      pack,
      configuration,
      request: request,
    );
    try {
      final catalog = _catalogReader.read(
        acquired.workspace,
        type: PackResourceType.mcp,
      );
      final declarations = catalog?.mcp ?? const <PackMcpDeclaration>[];
      final harnesses = _mcpTargetHarnesses(request, pack, configuration);
      final report = _mcpAdmission.admit(
        PackMcpAdmissionRequest(
          declarations: declarations,
          targetHarnesses: harnesses,
          sourceRoot: acquired.workspace.selectedRoot,
          stateRoot: context.stateRoot(LifecycleScope.user),
          reviewedResolutions: request.approveMcpCollision.toSet(),
        ),
      );
      final source = _sourceJson(pack, acquired.workspace.provenance);
      if (request.operation == PackOperation.validate) {
        return PackOperationResult(
          operation: 'pack.validate',
          outcome: 'validated',
          context: _contextJson(request, context, configuration),
          source: source,
          resources: <PackResourceResult>[
            for (final name in report.admittedNames)
              PackResourceResult(
                type: PackResourceType.mcp.name,
                name: name,
                disposition: PackDisposition.validated,
              ),
          ],
          warnings: const <PackWarning>[
            PackWarning(
              id: 'mcp-static-validation',
              message:
                  'MCP declarations are statically admitted; no native '
                  'registration file was written and no server was launched, '
                  'connected to, or authenticated.',
            ),
          ],
          dryRun: request.dryRun,
        );
      }

      final installer = McpPackInstaller(
        fileSystem: _fileSystem,
        validation: _mcpValidationService,
      );
      final prepared = installer.prepare(
        declarations: declarations,
        harnesses: harnesses,
        context: context,
        approvedNames: request.approveMcpCollision.toSet(),
      );
      final plan = PackPlan.create(
        operation: 'pack.${request.operation.name}',
        context: _contextJson(request, context, configuration),
        source: <String, Object?>{
          ...source,
          'mcpPlanIdentity': prepared.planIdentity,
          'collisionsApproved': (request.approveMcpCollision.toList()..sort())
              .toList(),
        },
        resources: <PackResourcePlan>[
          for (final entry in prepared.declarations)
            PackResourcePlan(
              type: PackResourceType.mcp.name,
              name: entry.name,
              action: 'install',
              method: 'entry-only',
              targets: <String>[
                for (final target in entry.targets)
                  target.location.harness.wireName,
              ],
              previousSnapshot: <String>[
                for (final target in entry.targets) target.sourceDigest,
              ].join(','),
              snapshot: mcpCanonicalDigest(entry.fields),
            ),
        ],
        warnings: const <PackWarning>[
          PackWarning(
            id: 'mcp-static-review',
            message:
                'Only the selected named MCP entries and ownership state are '
                'written after review; no server is launched, connected to, '
                'or authenticated.',
          ),
        ],
      );
      if (request.dryRun) {
        return PackOperationResult(
          operation: 'pack.${request.operation.name}',
          outcome: 'preview',
          context: _contextJson(request, context, configuration),
          source: source,
          resources: <PackResourceResult>[
            for (final entry in prepared.declarations)
              PackResourceResult(
                type: PackResourceType.mcp.name,
                name: entry.name,
                disposition: PackDisposition.validated,
              ),
          ],
          warnings: const <PackWarning>[
            PackWarning(
              id: 'mcp-dry-run',
              message:
                  'The reviewed MCP plan was published without any '
                  'native, ownership, or server effect.',
            ),
          ],
          dryRun: true,
          plan: plan,
        );
      }

      if (!request.yes && !request.dryRun) {
        if (request.planReview == null && !request.interactive) {
          throw MambaException(
            'An MCP pack install requires --yes or an interactive reviewed '
            'plan; nothing was written.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        await _confirmPlan(request, plan);
      }
      final List<PackChangedPath> changedPaths = await _publishPackMutation(
        request,
        context,
        pack,
        () async => installer.apply(prepared),
      );
      return PackOperationResult(
        operation: 'pack.${request.operation.name}',
        outcome: 'installed',
        context: _contextJson(request, context, configuration),
        source: source,
        resources: <PackResourceResult>[
          for (final entry in prepared.declarations)
            PackResourceResult(
              type: PackResourceType.mcp.name,
              name: entry.name,
              disposition: PackDisposition.installed,
              snapshot: mcpCanonicalDigest(entry.fields),
              changedPaths: changedPaths,
            ),
        ],
        dryRun: false,
        plan: plan,
      );
    } finally {
      await acquired.workspace.close();
    }
  }

  /// The requested target harnesses of an MCP selection. The request target
  /// wins over the pack targets, which win over the configured targets; an
  /// empty selection validates against every harness. `shared` expands to the
  /// Claude and Codex harnesses.
  List<McpHarness> _mcpTargetHarnesses(
    PackLifecycleRequest request,
    PackDefinition pack,
    PackConfiguration configuration,
  ) {
    final targets = _requestedTargets(request, pack, configuration);
    final resolved = <McpHarness>{};
    if (targets.isEmpty) {
      resolved.addAll(McpHarness.values);
    } else {
      for (final target in targets) {
        switch (target) {
          case 'claude':
            resolved.add(McpHarness.claude);
          case 'codex':
            resolved.add(McpHarness.codex);
          case 'pi':
            resolved.add(McpHarness.pi);
          case 'antigravity':
            resolved.add(McpHarness.antigravity);
          case 'shared':
            resolved.addAll(const <McpHarness>[
              McpHarness.claude,
              McpHarness.codex,
            ]);
          default:
            throw MambaException(
              'Unsupported MCP installation target: $target.',
              exitCode: PackProcessStatus.invalidInput.code,
            );
        }
      }
    }
    final ordered = resolved.toList()
      ..sort((a, b) => a.index.compareTo(b.index));
    return List<McpHarness>.unmodifiable(ordered);
  }

  Future<PackOperationResult> _executeTypedPackRequest(
    PackLifecycleRequest request,
  ) async {
    final types = _requestResourceTypes(request);
    if (types.contains(PackResourceType.prompt) && types.length > 1) {
      // The Prompt selection and the ordinary Skill selection disagree about
      // the same resources. The mixed selection is refused as a whole.
      throw MambaException(
        'The prompt type cannot be combined with another resource type; the '
        'selection is refused before any installation effect.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final namesByType = await _routeNamesByType(request, types);
    final completed = <({PackResourceType type, PackOperationResult result})>[];
    final failures = <({PackResourceType type, MambaException error})>[];
    final typedRequests =
        <({PackResourceType type, PackLifecycleRequest request})>[];
    for (final type in types) {
      final routedNames = namesByType?[type];
      if (namesByType != null && (routedNames == null || routedNames.isEmpty)) {
        continue;
      }
      final only = request.only.isEmpty
          ? request.only
          : routedNames ?? request.only;
      if (type == PackResourceType.prompt) {
        if (request.operation != PackOperation.install) {
          throw MambaException(
            'The prompt type applies to pack install and pack validate only; '
            'an installed skill-backed Prompt keeps the existing Skill '
            'lifecycle selectors.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        // A supported skill-backed Prompt is published through the native
        // Skill installation. The Prompt selection is validated before the
        // installation, so the whole selection is atomic.
        typedRequests.add((
          type: type,
          request: _requestForType(
            request,
            PackResourceType.skill,
            only: only,
            promptSelection: true,
          ),
        ));
        continue;
      }
      typedRequests.add((
        type: type,
        request: _requestForType(request, type, only: only),
      ));
    }
    if (request.interactive &&
        !request.yes &&
        !request.dryRun &&
        typedRequests.length > 1) {
      final outcome = await _executeReviewedTypedRequests(
        request,
        typedRequests,
      );
      completed.addAll(outcome.completed);
      failures.addAll(outcome.failures);
    } else {
      for (final entry in typedRequests) {
        try {
          final result = await _execute(entry.request);
          completed.add((type: entry.type, result: result));
        } on MambaException catch (error) {
          failures.add((type: entry.type, error: error));
          if (error.exitCode == PackProcessStatus.recoveryRequired.code ||
              error.exitCode == PackProcessStatus.cancelled.code ||
              error.exitCode == PackProcessStatus.interrupted.code) {
            break;
          }
        }
      }
    }
    if (failures.isNotEmpty) {
      final exitCode =
          failures.any(
            (failure) =>
                failure.error.exitCode ==
                PackProcessStatus.recoveryRequired.code,
          )
          ? PackProcessStatus.recoveryRequired.code
          : failures.any(
              (failure) =>
                  failure.error.exitCode == PackProcessStatus.failure.code,
            )
          ? PackProcessStatus.failure.code
          : failures.first.error.exitCode;
      throw MambaException(
        'Pack operation failed for one or more resource types:\n'
        '${failures.map((failure) => '- ${failure.type.name}: ${failure.error.message}').join('\n')}',
        exitCode: exitCode,
      );
    }

    final context = _context(request);
    final configuration = _loadConfiguration(request, context);
    final pack = _resolvePack(request.pack!, configuration, context)!;
    if (!request.dryRun &&
        request.operation == PackOperation.update &&
        request.savePolicy &&
        !request.noSave) {
      await _publishPackMutation(request, context, pack, () async {
        if (pack.update.track is ReleaseTrack) {
          savePackPolicy(
            fileSystem: _fileSystem,
            configPath: configuration.configPath,
            packKey: pack.key,
            bump: request.bump,
            includePrerelease: request.includePrerelease,
          );
        }
      });
    }

    final resources = [
      for (final entry in completed) ...entry.result.resources,
    ];
    final warnings = <PackWarning>[];
    final warningKeys = <String>{};
    for (final entry in completed) {
      for (final warning in entry.result.warnings) {
        if (warningKeys.add(jsonEncode(warning.toJson()))) {
          warnings.add(warning);
        }
      }
    }
    final operation = switch (request.operation) {
      PackOperation.sourceAssociate => 'pack.source.associate',
      PackOperation.sourceChange => 'pack.source.change',
      _ => 'pack.${request.operation.name}',
    };
    final firstSource = completed.isEmpty
        ? null
        : completed.first.result.source;
    final sharedSource =
        firstSource != null &&
        completed.every(
          (entry) => jsonEncode(entry.result.source) == jsonEncode(firstSource),
        );
    final source = <String, Object?>{
      if (sharedSource)
        ...firstSource
      else ...{
        'pack': pack.key,
        'track': _trackJson(pack.update.track),
        if (completed.isNotEmpty)
          'byType': {
            for (final entry in completed) entry.type.name: entry.result.source,
          },
      },
    };
    final resultContext = completed.isEmpty
        ? _contextJson(request, context, configuration)
        : completed.first.result.context;
    final plan = PackPlan.create(
      operation: operation,
      context: resultContext,
      source: source,
      resources: [
        for (final entry in completed) ...?entry.result.plan?.resources,
      ],
      warnings: warnings,
      policy: packPolicyChange(request, pack),
      cleanupRefs: [
        for (final entry in completed) ...?entry.result.plan?.cleanupRefs,
      ],
    );
    return PackOperationResult(
      operation: operation,
      outcome: request.dryRun
          ? 'preview'
          : resources.every(
              (result) => result.disposition == PackDisposition.unchanged,
            )
          ? 'no-op'
          : 'completed',
      context: resultContext,
      source: source,
      resources: resources,
      warnings: warnings,
      dryRun: request.dryRun,
      plan: plan,
    );
  }

  Future<
    ({
      List<({PackResourceType type, PackOperationResult result})> completed,
      List<({PackResourceType type, MambaException error})> failures,
    })
  >
  _executeReviewedTypedRequests(
    PackLifecycleRequest request,
    List<({PackResourceType type, PackLifecycleRequest request})> requests,
  ) async {
    final completed = <({PackResourceType type, PackOperationResult result})>[];
    final failures = <({PackResourceType type, MambaException error})>[];
    final pending =
        <
          ({
            PackResourceType type,
            PackPlan plan,
            Completer<bool> approval,
            Future<PackOperationResult> execution,
          })
        >[];

    Future<void> cancelPending() async {
      Object? cleanupError;
      StackTrace? cleanupStack;
      for (final operation in pending) {
        if (!operation.approval.isCompleted) {
          operation.approval.complete(false);
        }
      }
      for (final operation in pending) {
        try {
          await operation.execution;
        } on MambaException {
          // Cancellation before publication is the expected outcome here.
        } catch (error, stackTrace) {
          cleanupError ??= error;
          cleanupStack ??= stackTrace;
        }
      }
      if (cleanupError != null) {
        Error.throwWithStackTrace(cleanupError, cleanupStack!);
      }
    }

    try {
      for (final entry in requests) {
        final ready = Completer<PackPlan>();
        final approval = Completer<bool>();
        Future<bool> review(PackPlan plan) {
          if (!ready.isCompleted) ready.complete(plan);
          return approval.future;
        }

        final execution = _execute(
          _requestForType(
            entry.request,
            entry.type,
            only: entry.request.only,
            planReview: review,
          ),
        );
        try {
          final event =
              await Future.any<({PackPlan? plan, PackOperationResult? result})>(
                [
                  ready.future.then((plan) => (plan: plan, result: null)),
                  execution.then((result) => (plan: null, result: result)),
                ],
              );
          final plan = event.plan;
          if (plan == null) {
            completed.add((type: entry.type, result: event.result!));
          } else {
            pending.add((
              type: entry.type,
              plan: plan,
              approval: approval,
              execution: execution,
            ));
          }
        } on MambaException catch (error) {
          failures.add((type: entry.type, error: error));
          await cancelPending();
          return (completed: completed, failures: failures);
        }
      }

      if (pending.isNotEmpty) {
        final context = _context(request);
        final configuration = _loadConfiguration(request, context);
        final pack = _resolvePack(request.pack!, configuration, context)!;
        final plans = [
          ...completed.map((entry) => entry.result.plan),
          ...pending.map((entry) => entry.plan),
        ].whereType<PackPlan>().toList();
        final operation = switch (request.operation) {
          PackOperation.sourceAssociate => 'pack.source.associate',
          PackOperation.sourceChange => 'pack.source.change',
          _ => 'pack.${request.operation.name}',
        };
        final reviewPlan = PackPlan.create(
          operation: operation,
          context: plans.first.context,
          source: plans.first.source,
          resources: [for (final plan in plans) ...plan.resources],
          warnings: [for (final plan in plans) ...plan.warnings],
          policy: packPolicyChange(request, pack),
          cleanupRefs: [for (final plan in plans) ...plan.cleanupRefs],
        );
        stdout.writeln(reviewPlan.renderText());
        (_log ?? AppDiagnostics.sharedSilent).info(
          'pack plan review presented',
          attrs: {
            'event': 'pack.plan.presented',
            'operation': request.operation.name,
            'plan_id': reviewPlan.planId,
            'resource_count': reviewPlan.resources.length,
            'scope': request.scope?.name,
          },
        );
        final approved = await _promptYesNo(
          'Apply this reviewed pack ${request.operation.name}?',
        );
        (_log ?? AppDiagnostics.sharedSilent).info(
          'pack plan approval decided',
          attrs: {
            'event': 'pack.plan.approval_decided',
            'operation': request.operation.name,
            'plan_id': reviewPlan.planId,
            'resource_count': reviewPlan.resources.length,
            'approved': approved,
          },
        );
        if (!approved) {
          await cancelPending();
          throw MambaException(
            'Operation cancelled; no pack or installation state was published.',
            exitCode: PackProcessStatus.cancelled.code,
          );
        }
      }

      var stop = false;
      for (final operation in pending) {
        if (stop) {
          operation.approval.complete(false);
          try {
            await operation.execution;
          } on MambaException {
            // Shared recovery failures prevent later types from starting.
          }
          continue;
        }
        operation.approval.complete(true);
        try {
          final result = await operation.execution;
          completed.add((type: operation.type, result: result));
        } on MambaException catch (error) {
          failures.add((type: operation.type, error: error));
          if (error.exitCode == PackProcessStatus.recoveryRequired.code ||
              error.exitCode == PackProcessStatus.interrupted.code) {
            stop = true;
          }
        }
      }
      return (completed: completed, failures: failures);
    } catch (error, stackTrace) {
      await cancelPending();
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<Map<PackResourceType, List<String>>?> _routeNamesByType(
    PackLifecycleRequest request,
    List<PackResourceType> types,
  ) async {
    final sourceRouting =
        (request.operation == PackOperation.install ||
            request.operation == PackOperation.update) &&
        request.only.isNotEmpty;
    final recordRouting =
        request.only.isNotEmpty ||
        request.operation == PackOperation.sourceChange;
    if (!sourceRouting && !recordRouting) return null;

    final context = _context(request);
    final configuration = _loadConfiguration(request, context);
    final pack = _resolvePack(request.pack!, configuration, context);
    if (pack == null) {
      throw MambaException(
        'No configured pack or source matches ${request.pack} in ${configuration.configPath}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final matches = <PackResourceType, Set<String>>{
      for (final type in types) type: <String>{},
    };
    void match(PackResourceType type, String name) {
      if (request.only.isEmpty || request.only.contains(name)) {
        matches[type]!.add(name);
      }
    }

    for (final type in types) {
      final expectedKinds = isSkillFamilyResourceType(type)
          ? const {
              ArtifactKind.skillCopy,
              ArtifactKind.skillLink,
              ArtifactKind.skillCanonical,
            }
          : const {ArtifactKind.agentFile};
      final records = request.operation == PackOperation.sourceAssociate
          ? _lifecycleState
                .records(context)
                .where(
                  (record) =>
                      expectedKinds.contains(record.kind) &&
                      record.lifecycle == 'live' &&
                      record.origin['status'] == 'unknown',
                )
          : _packRecords(context, pack.key, type).where(
              (record) =>
                  request.operation == PackOperation.cleanup ||
                  record.lifecycle == 'live',
            );
      for (final record in records) {
        match(type, record.name);
      }
    }

    if (sourceRouting) {
      final acquired = await _packAcquisition.acquire(
        pack,
        configuration,
        request: request,
        existing: [
          for (final type in types) ..._packRecords(context, pack.key, type),
        ],
      );
      try {
        for (final type in types) {
          if (type == PackResourceType.prompt) {
            for (final candidate in await _discovery.scopeCandidates(
              acquired.workspace,
              pack,
              _catalogReader.read(acquired.workspace),
            )) {
              if (!candidate.promptCandidate) continue;
              match(type, candidate.name);
            }
            continue;
          }
          for (final candidate in await _validationInspector.candidates(
            acquired.workspace,
            pack,
            type,
            agentProfile: _targetAgentProfile(request.target),
          )) {
            final inspected = _validationInspector.inspect(candidate, pack);
            final name = inspected.name;
            if (name != null) match(type, name);
          }
        }
      } finally {
        await acquired.workspace.close();
      }
    }

    if (request.only.isNotEmpty) {
      final unknown = request.only
          .where(
            (name) => matches.values.every((names) => !names.contains(name)),
          )
          .toList();
      if (unknown.isNotEmpty) {
        throw MambaException(
          'Unknown native name(s) in pack ${pack.key}: ${unknown.join(', ')}.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final ambiguous = request.only
          .where(
            (name) =>
                matches.values.where((names) => names.contains(name)).length >
                1,
          )
          .toList();
      if (ambiguous.isNotEmpty) {
        throw MambaException(
          'Ambiguous native name(s) across selected types: '
          '${ambiguous.join(', ')}; select one --type.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    } else if (matches.values.every((names) => names.isEmpty)) {
      return null;
    }
    return {
      for (final entry in matches.entries) entry.key: entry.value.toList(),
    };
  }

  PackLifecycleRequest _requestForType(
    PackLifecycleRequest request,
    PackResourceType type, {
    required List<String> only,
    bool promptSelection = false,
    Future<bool> Function(PackPlan plan)? planReview,
  }) => PackLifecycleRequest(
    operation: request.operation,
    resourceType: type,
    promptSelection: promptSelection,
    includeNew: request.includeNew,
    processWorkingDirectory: request.processWorkingDirectory,
    environment: request.environment,
    pack: request.pack,
    scope: request.scope,
    scopeExplicit: request.scopeExplicit,
    cwd: request.cwd,
    projectRoot: request.projectRoot,
    home: request.home,
    geminiDir: request.geminiDir,
    stateDir: request.stateDir,
    configPath: request.configPath,
    target: request.target,
    only: only,
    method: request.method,
    release: request.release,
    bump: request.bump,
    includePrerelease: request.includePrerelease,
    savePolicy: request.savePolicy,
    persistPolicy: false,
    noSave: request.noSave,
    skipNew: request.skipNew,
    keepLocal: request.keepLocal,
    replaceLocal: request.replaceLocal,
    approveRemoval: request.approveRemoval,
    allowFolder: request.allowFolder,
    to: request.to,
    snapshot: request.snapshot,
    localEdits: request.localEdits,
    resolve: request.resolve,
    dryRun: request.dryRun,
    yes: request.yes,
    interactive: request.interactive,
    planReview: planReview ?? request.planReview,
  );

  Future<PackOperationResult> _validatePack(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    PackDefinition pack,
  ) async {
    final acquired = await _packAcquisition.acquire(
      pack,
      configuration,
      request: request,
    );
    final workspace = acquired.workspace;
    try {
      final types = _requestResourceTypes(request);
      final scope = types.contains(PackResourceType.prompt)
          ? await _discovery.scopeCandidates(
              workspace,
              pack,
              _catalogReader.read(workspace),
            )
          : const <PackScopeCandidate>[];
      final inspected = <InspectedPackResource>[];
      for (final type in types) {
        if (type == PackResourceType.prompt) continue;
        for (final candidate in await _validationInspector.candidates(
          workspace,
          pack,
          type,
          agentProfile: _targetAgentProfile(request.target),
        )) {
          inspected.add(_validationInspector.inspect(candidate, pack));
        }
      }
      for (final candidate in scope) {
        if (!candidate.promptCandidate) continue;
        inspected.add(
          InspectedPackResource(
            candidate: PackValidationCandidate(
              type: PackResourceType.prompt,
              relativePath: candidate.id,
              path: candidate.path,
              profile: null,
            ),
            name: candidate.name,
            failures: const <String>[],
            warnings: const <String>[],
          ),
        );
      }
      inspected.sort(compareInspectedResources);
      _validationInspector.requireUniqueNames(inspected, pack);
      final selected = _validationInspector.selectValidated(
        only: request.only,
        pack: pack,
        resources: inspected,
      );
      final failures = <String>[
        for (final resource in selected)
          ...resource.failures.map((failure) => '${resource.label}: $failure'),
      ];
      final selectedPrompts = selected
          .where(
            (resource) => resource.candidate.type == PackResourceType.prompt,
          )
          .toList();
      if (selectedPrompts.isNotEmpty) {
        failures.addAll(
          await _promptScopeFailures(
            request,
            pack,
            configuration,
            selectedPrompts,
          ),
        );
      }
      final selectedSkills = selected
          .where(
            (resource) => resource.candidate.type == PackResourceType.skill,
          )
          .toList();
      if (selectedSkills.isNotEmpty) {
        failures.addAll(
          await _skillPromptFallbackFailures(
            request,
            pack,
            configuration,
            selectedSkills,
          ),
        );
      }
      if (failures.isNotEmpty) {
        throw MambaException(
          'Pack validation failed for ${pack.key}; no managed state was changed.\n'
          '${failures.map((failure) => '- $failure').join('\n')}',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      return PackOperationResult(
        operation: 'pack.validate',
        outcome: 'valid',
        context: _contextJson(request, context, configuration),
        source: _sourceJson(pack, workspace.provenance),
        resources: [
          for (final resource in selected)
            PackResourceResult(
              type: resource.candidate.type.name,
              name: resource.name!,
              disposition: PackDisposition.validated,
            ),
        ],
        warnings: [
          for (final resource in selected)
            for (final warning in resource.warnings)
              PackWarning(
                id: '${resource.candidate.type.name}-${resource.name}-$warning',
                message: '${resource.name}: $warning',
              ),
        ],
        dryRun: true,
      );
    } finally {
      await workspace.close();
    }
  }

  /// The Prompt failures of the selected ordinary Skills.
  ///
  /// A manual-only Skill that is an invalid Prompt in a target view is not an
  /// ordinary Skill fallback. The validation refuses the same selection that
  /// the installation refuses, and the Prompt policy never reaches a target
  /// whose view is an ordinary Skill.
  Future<List<String>> _skillPromptFallbackFailures(
    PackLifecycleRequest request,
    PackDefinition pack,
    PackConfiguration configuration,
    List<InspectedPackResource> scope,
  ) async {
    final requested = _requestedTargets(request, pack, configuration);
    final targets = requested.isEmpty
        ? const <String>['claude', 'codex']
        : requested;
    final failures = <String>[];
    for (final resource in scope) {
      final view = await _promptService.inspectView(resource.candidate.path);
      try {
        _promptService.requireNoInvalidPromptFallback(
          candidate: PackPromptCandidate(
            name: resource.name ?? resource.candidate.relativePath,
            source: view,
            template: view.isTemplate,
          ),
          targets: targets,
        );
      } on MambaException catch (error) {
        failures.add('${resource.label}: ${error.message}');
      }
    }
    return failures;
  }

  /// The Prompt failures of the selected scope candidates.
  ///
  /// The validation inspects the reviewed source and its staged output: the
  /// pack admission and the root Markdown migration cannot disguise an
  /// invalid Prompt.
  Future<List<String>> _promptScopeFailures(
    PackLifecycleRequest request,
    PackDefinition pack,
    PackConfiguration configuration,
    List<InspectedPackResource> scope,
  ) async {
    late final List<String> targets;
    try {
      targets = _validationTargets(request, pack, configuration);
    } on MambaException catch (error) {
      return <String>[error.message];
    }
    final failures = <String>[];
    for (final resource in scope) {
      final staged = await SkillRootMarkdownMigration(fileSystem: _fileSystem)
          .stage(
            resource.candidate.path,
            directoryName: _fileSystem.path.basename(resource.candidate.path),
          );
      late final PackPromptCandidate view;
      try {
        view = await _promptService.inspect(
          resource.candidate.path,
          staged.path,
          name: resource.name ?? resource.candidate.relativePath,
          consumer: PackPromptService.consumerOf(request.target),
        );
      } finally {
        await staged.close();
      }
      try {
        _promptService.requireSupportedSelection(
          selected: <PackPromptCandidate>[view],
          targets: targets,
        );
      } on MambaException catch (error) {
        failures.add('${resource.label}: ${error.message}');
      }
    }
    return failures;
  }

  Future<PackOperationResult> _validateConfiguration(
    PackLifecycleRequest request,
    PackConfiguration configuration,
  ) async {
    if (request.resolve) {
      for (final pack in configuration.packs) {
        final source = pack.source;
        if (pack.update.track is ReleaseTrack && source is GitHubPackSource) {
          try {
            await _releases.inspect(source: source);
          } on GithubReleaseResolverException catch (error) {
            throw MambaException(
              error.message,
              exitCode: PackProcessStatus.invalidInput.code,
            );
          }
          continue;
        }
        final acquired = await _packAcquisition.acquire(
          pack,
          configuration,
          request: request,
        );
        await acquired.workspace.close();
      }
    }
    return PackOperationResult(
      operation: 'config.validate',
      outcome: 'valid',
      context: {
        'scope': configuration.scope.name,
        'configPath': configuration.configPath,
        'resolved': request.resolve,
      },
      source: {'packs': configuration.packs.length},
      resources: const [],
      dryRun: true,
    );
  }

  /// A read-only, bounded MCP discovery view. It reports inline MCP
  /// declarations plus the server names found in the fixed project-level
  /// native files inside the pack source, and never recurses, reads user
  /// configuration, follows links, or writes any state.
  Future<PackDiscoveryReport> _discoverMcp(PackDiscoveryRequest request) async {
    if (request.types.length > 1) {
      throw MambaException(
        'The mcp type is an isolated opt-in selection; do not combine it with '
        'another resource type. The selection is refused before any effect.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final target = request.target;
    if (target != null &&
        !const {'claude', 'codex', 'pi', 'antigravity'}.contains(target)) {
      throw MambaException(
        'Unsupported MCP discovery target: $target. The supported targets '
        'are claude, codex, pi, and antigravity.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final context = _resolveContext(
      processWorkingDirectory: request.processWorkingDirectory,
      environment: request.environment,
      scope: request.scope,
      cwd: request.cwd,
      projectRoot: request.projectRoot,
      home: request.home,
      geminiDir: request.geminiDir,
      stateDir: request.stateDir,
    );
    final configuration = _loadPackConfiguration(
      context: context,
      environment: request.environment,
      configPath: request.configPath,
      scope: request.scope,
    );
    final pack = _resolvePack(request.pack, configuration, context);
    if (pack == null) {
      throw MambaException(
        'No configured pack or source matches ${request.pack} in ${configuration.configPath}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final lifecycleRequest = PackLifecycleRequest(
      operation: PackOperation.install,
      resourceType: PackResourceType.mcp,
      pack: request.pack,
      processWorkingDirectory: request.processWorkingDirectory,
      environment: request.environment,
      scope: request.scope,
      cwd: request.cwd,
      projectRoot: request.projectRoot,
      home: request.home,
      geminiDir: request.geminiDir,
      stateDir: request.stateDir,
      configPath: request.configPath,
      dryRun: true,
      yes: true,
    );
    final acquired = await _packAcquisition.acquire(
      pack,
      configuration,
      request: lifecycleRequest,
    );
    try {
      final workspace = acquired.workspace;
      final catalog = _catalogReader.read(
        workspace,
        type: PackResourceType.mcp,
      );
      final discovered = _mcpAdmission.discoverNative(workspace.selectedRoot);
      final candidates = <PackDiscoveryCandidate>[];
      final seen = <String>{};
      for (final declaration in catalog?.mcp ?? const <PackMcpDeclaration>[]) {
        if (seen.add(declaration.name)) {
          candidates.add(
            PackDiscoveryCandidate(
              id: declaration.name,
              path: workspace.selectedRoot,
              kind: PackDiscoveryKind.mcp,
              form: PackDiscoveryForm.mcpRegistration,
            ),
          );
        }
      }
      for (final entry in discovered.entries) {
        final names = entry.value.toList()..sort();
        for (final name in names) {
          if (seen.add(name)) {
            candidates.add(
              PackDiscoveryCandidate(
                id: name,
                path: workspace.selectedRoot,
                kind: PackDiscoveryKind.mcp,
                form: PackDiscoveryForm.mcpRegistration,
                profile: entry.key.wireName,
              ),
            );
          }
        }
      }
      candidates.sort((a, b) => a.id.compareTo(b.id));
      return PackDiscoveryReport(
        pack: pack.key,
        source: _sourceJson(pack, workspace.provenance),
        candidates: List<PackDiscoveryCandidate>.unmodifiable(candidates),
        types: const <String>['mcp'],
      );
    } finally {
      await acquired.workspace.close();
    }
  }

  /// Discovers the candidates of a pack source without changing any state.
  ///
  /// The discovery is a bounded read-only view. It reports every source once
  /// with its per-consumer Prompt views, and it never writes management
  /// state, enrolls a membership or advances an inventory.
  Future<PackDiscoveryReport> discover(PackDiscoveryRequest request) async {
    if (request.types.contains(PackResourceType.mcp)) {
      return _discoverMcp(request);
    }
    final target = request.target;
    if (target != null &&
        !const {'claude', 'codex', 'pi', 'antigravity'}.contains(target)) {
      throw MambaException(
        'Unsupported discovery target: $target. The supported targets are '
        'claude, codex, and pi.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final context = _resolveContext(
      processWorkingDirectory: request.processWorkingDirectory,
      environment: request.environment,
      scope: request.scope,
      cwd: request.cwd,
      projectRoot: request.projectRoot,
      home: request.home,
      geminiDir: request.geminiDir,
      stateDir: request.stateDir,
    );
    final configuration = _loadPackConfiguration(
      context: context,
      environment: request.environment,
      configPath: request.configPath,
      scope: request.scope,
    );
    final pack = _resolvePack(request.pack, configuration, context);
    if (pack == null) {
      throw MambaException(
        'No configured pack or source matches ${request.pack} in ${configuration.configPath}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final lifecycleRequest = PackLifecycleRequest(
      operation: PackOperation.install,
      resourceType: PackResourceType.skill,
      pack: request.pack,
      processWorkingDirectory: request.processWorkingDirectory,
      environment: request.environment,
      scope: request.scope,
      cwd: request.cwd,
      projectRoot: request.projectRoot,
      home: request.home,
      geminiDir: request.geminiDir,
      stateDir: request.stateDir,
      configPath: request.configPath,
      dryRun: true,
      yes: true,
    );
    final acquired = await _packAcquisition.acquire(
      pack,
      configuration,
      request: lifecycleRequest,
    );
    final workspace = acquired.workspace;
    try {
      final catalog = _catalogReader.read(workspace);
      final scope = await _discovery.scopeCandidates(
        workspace,
        pack,
        catalog,
        target: request.target,
      );
      final agents = await _validationInspector.candidates(
        workspace,
        pack,
        PackResourceType.agent,
        agentProfile: _targetAgentProfile(request.target),
      );
      final discovered = [
        for (final candidate in agents)
          PackDiscoveryCandidate(
            id: candidate.relativePath,
            path: candidate.path,
            kind: PackDiscoveryKind.agent,
            form: PackDiscoveryForm.agentFile,
            profile: candidate.profile?.wireName,
          ),
        ...await _discovery.candidates(
          workspace,
          pack,
          catalog,
          target: request.target,
          scope: scope,
        ),
      ]..sort(comparePackDiscoveryCandidates);
      final reported = <PackDiscoveryCandidate>[];
      for (final candidate in discovered) {
        if (!packDiscoveryIncludes(request, candidate)) continue;
        reported.add(
          candidate.kind == PackDiscoveryKind.skill
              ? candidate.withAdmission(
                  await _skills.installationAdmission(candidate.path),
                )
              : candidate,
        );
      }
      return PackDiscoveryReport(
        pack: pack.key,
        source: _sourceJson(pack, workspace.provenance),
        candidates: reported,
        types: packDiscoveryTypeNames(request),
      );
    } finally {
      await workspace.close();
    }
  }

  /// Resolves the pack positional to a configured pack or an ad-hoc source.
  /// An ad-hoc source — a local directory, a GitHub repository, a Git URL,
  /// or an HTTPS download — is synthesized into a pack definition so
  /// single-resource installs need no manifest. When the source is already
  /// declared by a configured pack, that pack wins so a positional and its
  /// registered key share one definition.
  PackDefinition? _resolvePack(
    String key,
    PackConfiguration configuration,
    LifecycleContext context,
  ) {
    final configured = configuration.findPack(key);
    if (configured != null) return configured;
    final adHoc = adHocPack(key, cwd: context.cwd, fileSystem: _fileSystem);
    if (adHoc == null) return null;
    for (final pack in configuration.packs) {
      if (samePackSource(pack.source, adHoc.source, fileSystem: _fileSystem)) {
        return pack;
      }
    }
    return adHoc;
  }

  /// Registers a successfully installed ad-hoc pack in the scope's
  /// configuration so later pack operations can manage it. Registration is
  /// skipped when the source is already declared by another configured pack
  /// or when the pack key is already present. Failures surface as warnings;
  /// the installation itself already succeeded.
  Future<PackOperationResult> _registerAdHocPack(
    PackLifecycleRequest request,
    PackOperationResult result,
  ) async {
    if (request.operation != PackOperation.install ||
        request.dryRun ||
        result.resources.isEmpty ||
        !const {'completed', 'no-op', 'installed'}.contains(result.outcome) ||
        result.resources.any(
          (resource) =>
              resource.disposition == PackDisposition.failed ||
              resource.disposition == PackDisposition.notAttempted,
        )) {
      return result;
    }
    final key = request.pack;
    if (key == null) return result;
    try {
      final context = _context(request);
      final configuration = _loadConfiguration(request, context);
      if (configuration.findPack(key) != null) return result;
      final pack = adHocPack(key, cwd: context.cwd, fileSystem: _fileSystem);
      if (pack == null || configuration.findPack(pack.key) != null) {
        return result;
      }
      final source = pack.source;
      final configPath = configuration.configPath;
      final configDirectory = _fileSystem.path.dirname(configPath);
      for (final declared in configuration.packs) {
        if (samePackSource(declared.source, source, fileSystem: _fileSystem)) {
          return result;
        }
      }
      final file = _fileSystem.file(configPath);
      final existing = file.existsSync() ? await file.readAsString() : '';
      final content = adHocRegistrationContent(
        pack,
        existing: existing,
        configDirectory: configDirectory,
        fileSystem: _fileSystem,
      );
      // The generated block must keep the file a valid configuration before
      // it is written.
      PackConfiguration.parse(content, configPath: configPath);
      await _fileSystem.directory(configDirectory).create(recursive: true);
      await file.writeAsString(content);
      return result;
    } on Exception catch (error) {
      return PackOperationResult(
        operation: result.operation,
        outcome: result.outcome,
        context: result.context,
        source: result.source,
        resources: result.resources,
        warnings: [
          ...result.warnings,
          PackWarning(
            id: 'pack-registration-failed',
            message:
                'Installation succeeded, but the pack was not registered in '
                'the configuration: $error',
          ),
        ],
        dryRun: result.dryRun,
        plan: result.plan,
      );
    }
  }

  Future<ConfigurationWorkflowResult> _effectiveInstall(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    PackDefinition pack,
  ) =>
      ConfigurationWorkflowService(
        fileSystem: _fileSystem,
        environment: request.environment,
        operatingSystem: operatingSystem,
      ).execute(
        ConfigurationWorkflowRequest(
          operation: ConfigurationWorkflowOperation.effective,
          scope: context.scope == LifecycleScope.project
              ? PackConfigurationScope.project
              : PackConfigurationScope.user,
          cwd: context.cwd,
          projectRoot: context.projectRoot,
          home: context.home,
          configPath: request.configPath,
          // An ad-hoc pack has no configured install overrides until its
          // registration is written after the installation.
          packKey: configuration.findPack(pack.key) == null ? null : pack.key,
          explicitTargets: [if (request.target != null) request.target!],
          explicitMethod: request.operation == PackOperation.install
              ? request.method
              : null,
        ),
      );

  Future<List<String>> _targets(
    PackLifecycleRequest request,
    PackDefinition pack,
    PackConfiguration configuration,
    PackCandidate candidate,
    InstallationRecord? record,
    List<String> targets,
    Set<InstallationTarget> detectedTargets,
  ) async {
    if (candidate.type == PackResourceType.agent) {
      final target = agentHarnessForProfile(candidate.profile!).name;
      if (request.target != null && request.target != target) {
        throw MambaException(
          'Agent target ${request.target} does not match native profile $target.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      return [target];
    }
    if (targets.isEmpty && record != null) return record.validatedProfiles;
    if (targets.isEmpty && request.interactive && !request.yes) {
      if (detectedTargets.length == 1) return [detectedTargets.single.name];
      final harnesses = _skillHarnessTargetChoices();
      // `shared` is the `.agents/` storage destination: it carries no harness
      // profile, so harnesses that already resolve to that root are dropped
      // from a combined selection to avoid duplicate entries.
      const sharedLabel = 'shared (.agents/skills)';
      final choices = <String>[...harnesses, sharedLabel];
      final resolved = <String>[...harnesses, 'shared'];
      final defaults = <int>[
        for (var index = 0; index < harnesses.length; index++)
          if (detectedTargets.any(
            (detected) => detected.name == harnesses[index],
          ))
            index,
      ];
      final picked = await _promptMultiChoice(
        'Skill target; select harnesses:',
        choices,
        defaults: defaults,
      );
      if (picked == null || picked.isEmpty) {
        throw MambaException(
          picked == null
              ? 'Skill target selection was cancelled; no resource was published.'
              : 'No Skill targets selected; no resource was published.',
          exitCode: PackProcessStatus.cancelled.code,
        );
      }
      final selected = <String>{for (final index in picked) resolved[index]};
      if (selected.contains('shared')) {
        final context = _context(request);
        final sharedRoot = _fileSystem.path.normalize(
          context.sharedSkillsRoot(),
        );
        selected.removeWhere(
          (target) =>
              target != 'shared' &&
              _fileSystem.path.equals(
                _fileSystem.path.normalize(
                  _unitFactory.skillRoot(context, target),
                ),
                sharedRoot,
              ),
        );
      }
      return List<String>.unmodifiable(selected);
    }
    if (targets.isEmpty ||
        targets.any(
          (target) =>
              target != 'shared' &&
              !HarnessCatalog.instance.skillInstallationTargets.any(
                (id) => id.wireName == target,
              ),
        )) {
      throw MambaException(
        'Skill installation requires an explicit ${_skillTargetChoices().join(', ')} '
        '--target/configuration choice.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    return List<String>.unmodifiable(targets.toSet());
  }

  Future<SkillInstallMethod?> _method(
    PackLifecycleRequest request,
    PackDefinition pack,
    PackConfiguration configuration,
    PackCandidate candidate,
    InstallationRecord? record,
    ConfigurationWorkflowResult effective,
  ) async {
    if (candidate.type == PackResourceType.agent) return null;
    final requested =
        request.operation != PackOperation.install || request.method == null
        ? null
        : SkillInstallMethod.values.firstWhere(
            (method) => method.name == _methodName(request.method!),
          );
    final methodName =
        effective.settings
                .singleWhere(
                  (setting) =>
                      setting.key ==
                      EligiblePreference.installSkillMethod.wireName,
                )
                .value
            as String?;
    final method =
        requested ??
        (methodName == null
            ? null
            : SkillInstallMethod.values.firstWhere(
                (method) => method.name == _methodName(methodName),
              ));
    if (method == null && record != null) {
      return switch (record.kind) {
        ArtifactKind.skillCanonical => SkillInstallMethod.canonical,
        ArtifactKind.skillLink => SkillInstallMethod.sourceLink,
        _ => SkillInstallMethod.copy,
      };
    }
    if (method == null && request.interactive && !request.yes) {
      return SkillInstallMethod.canonical;
    }
    if (method == null) {
      throw MambaException(
        'Skill installation requires an explicit canonical, copy, or source-link method.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    if (method == SkillInstallMethod.sourceLink &&
        pack.source is! LocalPackSource) {
      throw MambaException(
        'source-link requires a durable local pack source.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    return method;
  }

  LifecycleContext _context(PackLifecycleRequest request) =>
      _operationSupport.context(request);

  LifecycleContext _resolveContext({
    required String processWorkingDirectory,
    required Map<String, String> environment,
    LifecycleScope? scope,
    String? cwd,
    String? projectRoot,
    String? home,
    String? geminiDir,
    String? stateDir,
    bool dryRun = false,
    bool approved = false,
  }) => _operationSupport.resolveContext(
    processWorkingDirectory: processWorkingDirectory,
    environment: environment,
    scope: scope,
    cwd: cwd,
    projectRoot: projectRoot,
    home: home,
    geminiDir: geminiDir,
    stateDir: stateDir,
    dryRun: dryRun,
    approved: approved,
  );

  PackConfiguration _loadConfiguration(
    PackLifecycleRequest request,
    LifecycleContext context,
  ) => _operationSupport.loadConfiguration(request, context);

  PackConfiguration _loadPackConfiguration({
    required LifecycleContext context,
    required Map<String, String> environment,
    required String? configPath,
    required LifecycleScope? scope,
  }) => _operationSupport.loadPackConfiguration(
    context: context,
    environment: environment,
    configPath: configPath,
    scope: scope,
  );

  Future<T> _publishPackMutation<T>(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackDefinition pack,
    Future<T> Function() body,
  ) => _operationSupport.publishPackMutation(request, context, pack, body);

  Future<void> _confirmPlan(PackLifecycleRequest request, PackPlan plan) =>
      _operationSupport.confirmPlan(request, plan);

  Future<bool> _promptYesNo(String label) =>
      _operationSupport.promptYesNo(label);

  Future<List<int>?> _promptMultiChoice(
    String label,
    List<String> choices, {
    List<int> defaults = const <int>[],
  }) => _operationSupport.promptMultiChoice(label, choices, defaults: defaults);

  Future<String?> _promptChoice(String label, List<String> choices) =>
      _operationSupport.promptChoice(label, choices);

  List<InstallationRecord> _packRecords(
    LifecycleContext context,
    String packKey,
    PackResourceType type,
  ) => _operationSupport.packRecords(context, packKey, type);

  static NativeAgentProfile? _targetAgentProfile(String? target) =>
      PackOperationSupport.targetAgentProfile(target);

  List<String> _requestedTargets(
    PackLifecycleRequest request,
    PackDefinition pack,
    PackConfiguration configuration,
  ) => _operationSupport.requestedTargets(request, pack, configuration);

  List<String> _validationTargets(
    PackLifecycleRequest request,
    PackDefinition pack,
    PackConfiguration configuration,
  ) => _operationSupport.validationTargets(request, pack, configuration);

  List<String> _skillTargetChoices() => _operationSupport.skillTargetChoices();

  List<String> _skillHarnessTargetChoices() =>
      _operationSupport.skillHarnessTargetChoices();

  Map<String, Object?> _contextJson(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
  ) => _operationSupport.contextJson(request, context, configuration);

  Map<String, Object?> _sourceJson(
    PackDefinition pack,
    AcquisitionProvenance provenance,
  ) => _operationSupport.sourceJson(pack, provenance);

  Map<String, Object?> _trackJson(PackTrack track) =>
      _operationSupport.trackJson(track);

  String _methodName(String value) => PackOperationSupport.methodName(value);

  void _validateModeConflicts(
    PackLifecycleRequest request,
    PackDefinition pack,
  ) {
    if (pack.update.track is! ReleaseTrack) return;
    if (request.release != null && request.bump != null) {
      throw MambaException(
        '--release and --bump cannot be combined for a release track.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    if (request.noSave &&
        request.savePolicy &&
        (request.bump != null || request.includePrerelease)) {
      throw MambaException(
        '--no-save and --save-policy conflict when the policy change is applicable.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
  }

  void _validateRequest(PackLifecycleRequest request) {
    void unique(Iterable<String> values, String option) {
      final seen = <String>{};
      if (values.any((value) => !seen.add(value))) {
        throw MambaException(
          '$option requires unique native names.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    }

    unique(request.only, '--only');
    unique(request.keepLocal, '--keep-local');
    unique(request.replaceLocal, '--replace-local');
    unique(request.approveRemoval, '--approve-removal');
    if (request.only.isNotEmpty && request.skipNew) {
      throw MambaException(
        '--only and --skip-new contradict selection semantics.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    if (request.keepLocal
        .toSet()
        .intersection(request.replaceLocal.toSet())
        .isNotEmpty) {
      throw MambaException(
        '--keep-local and --replace-local cannot name the same resource.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    if (_requestResourceTypes(request).contains(PackResourceType.agent) &&
        request.method != null) {
      throw MambaException(
        '--method is Skill-only; Agents retain native-copy behavior.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    if (_requestResourceTypes(request).contains(PackResourceType.agent) &&
        request.allowFolder.isNotEmpty) {
      throw MambaException(
        '--allow-folder is Skill-only.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    if (request.operation == PackOperation.rollback &&
        (request.only.length != 1 || request.snapshot == null)) {
      throw MambaException(
        'rollback requires exactly one --only name and --snapshot ref.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    if (request.operation == PackOperation.migrate &&
        (request.only.length != 1 ||
            request.method == null ||
            request.resourceType != PackResourceType.skill)) {
      throw MambaException(
        'migrate requires exactly one --only Skill name and an explicit --method.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
  }

  List<PackResourceType> _requestResourceTypes(PackLifecycleRequest request) =>
      request.resourceTypes.isEmpty
      ? [request.resourceType]
      : request.resourceTypes;
}
