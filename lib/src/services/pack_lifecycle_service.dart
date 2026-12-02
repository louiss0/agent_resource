import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';
import 'package:path/path.dart' as p;

import '../../components/installation_approval.dart';
import '../../components/resource_selector.dart';
import '../agent_inspection.dart';
import '../configuration/effective_configuration.dart';
import 'prompt_inspection_service.dart';
import 'configuration_workflow_service.dart';
import '../conversion/derived_prompt.dart';
import '../harness/harness_catalog.dart';
import '../installation/installation_plan.dart';
import '../installation/skill_target_detection.dart'
    show detectSkillInstallationTargets;
import '../installation/installation_route.dart';
import '../installation/resource_catalog.dart';
import '../installation/skill_source_discovery.dart';
import '../installation/skill_root_markdown_migration.dart';
import '../mcp/mcp_native.dart'
    show
        McpNativeLocation,
        McpNativeReader,
        McpNativeResolver,
        mcpCanonicalDigest,
        readMcpNativeText;
import '../mcp/mcp_native_editor.dart'
    show McpEntryMutation, McpInsertEntry, McpNativeEditor, McpPatchEntry;
import '../mcp/mcp_ownership_ledger.dart'
    show McpOwnershipLedger, McpRegistrationRecord;
import '../mcp/mcp_types.dart'
    show McpHarness, McpRegistrationIdentity, McpScope;
import '../pack/github_release_resolver.dart';
import '../pack/pack_change_set.dart';
import '../pack/pack_configuration.dart';
import '../pack/pack_discovery.dart';
import '../plugin/plugin_install_plan.dart';
import '../plugin/plugin_lane_drivers.dart';
import '../plugin/plugin_lane_matrix.dart' show PluginLaneStatus;
import '../plugin/plugin_selection.dart';
import '../plugin/portable_plugin_compatibility.dart' show PortablePluginLane;
import '../plugin/plugin_candidate_discovery.dart';
import '../plugin/plugin_catalog_source.dart';
import '../pack/pack_mcp_admission.dart';
import '../pack/pack_mcp_declaration.dart'
    show mcpPackCollisionReviewRequired, mcpPackTargetUnsupported;
import '../pack/pack_models.dart';
import '../pack/pack_skill_migration_review.dart';
import '../pack/pack_state.dart';
import '../pack/release_policy.dart' as release_policy;
import '../pack/skill_admission.dart';
import '../plugin/plugin_boundary.dart';
import '../skill_files.dart';
import '../skill_validation.dart';
import '../validation/validation_diagnostics.dart';
import 'acquisition_service.dart';
import 'agent_lifecycle_service.dart';
import 'lifecycle_state_service.dart';
import 'mcp_validation_service.dart';
import 'pack_discovery_service.dart';
import 'pack_prompt_service.dart';
import 'skill_lifecycle_service.dart';

const _legacyRecoveryExitCode = 6;

/// The resource kinds of a Pack.
///
/// MCP and Plugin are opt-in kinds: neither is ever part of
/// [packDefaultResourceTypes] or of an untyped discovery.
enum PackResourceType { skill, agent, prompt, mcp, plugin }

/// The resource types an untyped pack operation selects.
///
/// An untyped installation retains the Skill and Agent native form defaults.
/// It never opts into the Prompt, MCP or Plugin selections.
const List<PackResourceType> packDefaultResourceTypes = <PackResourceType>[
  PackResourceType.skill,
  PackResourceType.agent,
];

enum PackOperation {
  install,
  update,
  migrate,
  sourceAssociate,
  sourceChange,
  remove,
  rollback,
  cleanup,
  validate,
  configValidate,
}

final class const PackPrompts({
  final Future<bool> Function(String label)? confirmation,
  final Future<String?> Function(String label, List<String> choices)? choice,
  final Future<List<int>?> Function(
    String label,
    List<String> choices, [
    List<int>? defaults,
  ])?
  multiChoice,
});

final class const PackLifecycleRequest({
  required final PackOperation operation,
  required final PackResourceType resourceType,
  final List<PackResourceType> resourceTypes = const <PackResourceType>[],
  final bool promptSelection = false,
  final bool includeNew = false,
  required final String processWorkingDirectory,
  final Map<String, String> environment = const <String, String>{},
  final String? pack,
  final LifecycleScope? scope,
  final bool? scopeExplicit,
  final String? cwd,
  final String? projectRoot,
  final String? home,
  final String? geminiDir,
  final String? stateDir,
  final String? configPath,
  final String? target,
  final List<String> targets = const <String>[],
  final List<String> only = const <String>[],
  final String? method,
  final String? reviewedPlan,
  final bool clientInstall = false,
  final bool ackClientsStopped = false,
  final bool ackSharedActivation = false,
  final bool allowIncompatibleTargets = false,
  final String? release,
  final String? bump,
  final bool includePrerelease = false,
  final bool savePolicy = false,
  final bool persistPolicy = true,
  final bool noSave = false,
  final bool skipNew = false,
  final List<String> keepLocal = const <String>[],
  final List<String> replaceLocal = const <String>[],
  final List<String> approveRemoval = const <String>[],
  final List<String> allowFolder = const <String>[],
  final List<String> approveMcpCollision = const <String>[],
  final String? to,
  final String? snapshot,
  final bool localEdits = false,
  final bool resolve = false,
  final bool dryRun = false,
  final bool yes = false,
  final bool interactive = false,
  final List<String> promptTargets = const <String>[],
  final bool dropPromptTargets = false,
  final Future<bool> Function(PackPlan plan)? planReview,
  final Future<bool> Function(PluginInstallPlan plan)? pluginReview,
});

/// The read-only discovery request of one configured pack.
///
/// The discovery reports the candidates of a pack source and their
/// per-consumer Prompt views. It never writes management state, never
/// enrolls a membership and never advances an inventory.
final class PackDiscoveryRequest {
  const PackDiscoveryRequest({
    required this.pack,
    this.types = const <PackResourceType>[],
    this.target,
    this.processWorkingDirectory = '.',
    this.environment = const <String, String>{},
    this.scope,
    this.cwd,
    this.projectRoot,
    this.home,
    this.geminiDir,
    this.stateDir,
    this.configPath,
  });

  /// The configured pack key.
  final String pack;

  /// The selected resource kinds. An empty selection reports every kind.
  final List<PackResourceType> types;

  /// The optional consuming harness of the discovery.
  final String? target;

  /// The working directory of the process.
  final String processWorkingDirectory;

  /// The environment of the process.
  final Map<String, String> environment;

  /// The configuration scope of the discovery.
  final LifecycleScope? scope;

  /// The explicit working directory.
  final String? cwd;

  /// The explicit project root.
  final String? projectRoot;

  /// The explicit home directory.
  final String? home;

  /// The explicit Antigravity user root.
  final String? geminiDir;

  /// The explicit state directory.
  final String? stateDir;

  /// The explicit configuration path.
  final String? configPath;
}

interface class PackLifecycleService {
  PackLifecycleService({
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    this._state,
    this._mcpValidation,
    this._pluginDrivers = PluginLaneDriverRegistry.empty,
  }) : _fileSystem = fileSystem,
       _acquisition = null,
       _admission = SkillAdmission(fileSystem: fileSystem),
       _releaseResolver = null,
       prompts = const PackPrompts(),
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
    this._pluginDrivers = PluginLaneDriverRegistry.empty,
  }) : _fileSystem = fileSystem,
       _acquisition = acquisition ?? AcquisitionService(fileSystem: fileSystem),
       _admission = admission ?? SkillAdmission(fileSystem: fileSystem);

  final fslib.FileSystem _fileSystem;
  final AcquisitionService? _acquisition;
  final LifecycleStateService? _state;
  final SkillAdmission _admission;
  final GithubReleaseResolver? _releaseResolver;
  final PackPrompts prompts;
  final String? operatingSystem;
  final McpValidationService? _mcpValidation;

  /// The registered harness lane drivers of Plugin installation.
  final PluginLaneDriverRegistry _pluginDrivers;

  late final LifecycleStateService _lifecycleState =
      _state ?? LifecycleStateService(io: LifecycleIO(fs: _fileSystem));
  late final SkillLifecycleService _skills = SkillLifecycleService(
    state: _lifecycleState,
    fileSystem: _fileSystem,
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

  Future<PackOperationResult> execute(PackLifecycleRequest request) async {
    if (_requestResourceTypes(request).contains(PackResourceType.plugin)) {
      _validateRequest(request);
      return _executePluginRequest(request);
    }
    var result = await _execute(request);
    result = await _registerAdHocPack(request, result);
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
        PackOperation.install || PackOperation.update => _installOrUpdate(
          request,
          context,
          configuration,
          pack,
        ),
        PackOperation.migrate => _migrate(
          request,
          context,
          configuration,
          pack,
        ),
        PackOperation.remove => _remove(request, context, configuration, pack),
        PackOperation.sourceAssociate || PackOperation.sourceChange =>
          _associateSource(request, context, configuration, pack),
        PackOperation.rollback => _rollback(
          request,
          context,
          configuration,
          pack,
        ),
        PackOperation.cleanup => _cleanup(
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
    final acquired = await _acquire(pack, configuration, request: request);
    try {
      final catalog = _readSourceCatalog(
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
          declaredPluginRoots: [
            for (final entry
                in catalog?.plugins ?? const <PluginCatalogEntry>[])
              entry.path,
          ],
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

      final installer = _McpPackInstaller(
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
        final review = request.planReview;
        if (review != null) {
          final approved = await review(plan);
          if (!approved) {
            throw MambaException(
              'Operation cancelled; no pack or installation state was '
              'published.',
              exitCode: PackProcessStatus.cancelled.code,
            );
          }
        } else if (!request.interactive) {
          throw MambaException(
            'An MCP pack install requires --yes or an interactive reviewed '
            'plan; nothing was written.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        } else {
          await _confirmPlan(request, plan);
        }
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
        _savePolicy(configuration, pack, request);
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
      policy: _policyChange(request, pack),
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
          policy: _policyChange(request, pack),
          cleanupRefs: [for (final plan in plans) ...plan.cleanupRefs],
        );
        stdout.writeln(reviewPlan.renderText());
        if (!await _promptYesNo(
          'Apply this reviewed pack ${request.operation.name}?',
        )) {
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
      final expectedKinds = _isSkillFamily(type)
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
      final acquired = await _acquire(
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
              _readSourceCatalog(acquired.workspace),
            )) {
              if (!candidate.promptCandidate) continue;
              match(type, candidate.name);
            }
            continue;
          }
          for (final candidate in await _validationCandidates(
            acquired.workspace,
            pack,
            type,
            agentProfile: _targetAgentProfile(request.target),
          )) {
            final inspected = _inspectPackResource(candidate, pack);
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
    final acquired = await _acquire(pack, configuration, request: request);
    final workspace = acquired.workspace;
    try {
      final types = _requestResourceTypes(request);
      final scope = types.contains(PackResourceType.prompt)
          ? await _discovery.scopeCandidates(
              workspace,
              pack,
              _readSourceCatalog(workspace),
            )
          : const <PackScopeCandidate>[];
      final inspected = <_InspectedPackResource>[];
      for (final type in types) {
        if (type == PackResourceType.prompt) continue;
        for (final candidate in await _validationCandidates(
          workspace,
          pack,
          type,
          agentProfile: _targetAgentProfile(request.target),
        )) {
          inspected.add(_inspectPackResource(candidate, pack));
        }
      }
      for (final candidate in scope) {
        if (!candidate.promptCandidate) continue;
        inspected.add(
          _InspectedPackResource(
            candidate: _PackValidationCandidate(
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
      inspected.sort(_compareInspectedResources);
      _requireUniqueValidationNames(inspected, pack);
      final selected = _selectValidatedResources(request, pack, inspected);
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
    List<_InspectedPackResource> scope,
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
    List<_InspectedPackResource> scope,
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
        final acquired = await _acquire(pack, configuration, request: request);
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
    final acquired = await _acquire(
      pack,
      configuration,
      request: lifecycleRequest,
    );
    try {
      final workspace = acquired.workspace;
      final catalog = _readSourceCatalog(workspace, type: PackResourceType.mcp);
      final discovered = _mcpAdmission.discoverNative(
        workspace.selectedRoot,
        declaredPluginRoots: [
          for (final entry in catalog?.plugins ?? const <PluginCatalogEntry>[])
            entry.path,
        ],
      );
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

  /// Inventories the Portable Plugin candidates of a pack source.
  ///
  /// Plugin discovery is an explicit opt-in that cannot be combined with
  /// other kinds. It validates each candidate statically and never writes.
  /// Installs explicitly selected intact Portable Plugins into explicitly
  /// requested harness lanes.
  ///
  /// The whole Plugin × harness matrix is planned and preflighted before any
  /// write, and every refusal of the approval contract happens before writes.
  Future<PackOperationResult> _executePluginRequest(
    PackLifecycleRequest request,
  ) async {
    if (request.operation != PackOperation.install) {
      throw MambaException(
        'Portable Plugin ${request.operation.name} is not yet available; '
        'review Plugin candidates with `pack discover --type plugin`.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final lanes = _validatePluginInstallRequest(request);
    final context = _context(request);
    final configuration = _loadPackConfiguration(
      context: context,
      environment: request.environment,
      configPath: request.configPath,
      scope: request.scope,
    );
    final pack = _resolvePack(request.pack!, configuration, context);
    if (pack == null) {
      throw MambaException(
        'No configured pack or source matches ${request.pack} in ${configuration.configPath}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    // Acquisition is read-only: only the registered lane drivers write. The
    // release selection and interactive acquisition options still apply.
    final acquired = await _acquire(
      pack,
      configuration,
      request: PackLifecycleRequest(
        operation: PackOperation.install,
        resourceType: PackResourceType.plugin,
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
        release: request.release,
        bump: request.bump,
        includePrerelease: request.includePrerelease,
        interactive: request.interactive,
        dryRun: true,
        yes: request.yes,
      ),
    );
    final workspace = acquired.workspace;
    try {
      final source = resolvePluginCandidateSource(
        _readSourceCatalog(workspace, type: PackResourceType.plugin),
        discoveryRoot: pack.discovery.pluginsDirectory,
      );
      final candidates = PluginCandidateDiscovery(fileSystem: _fileSystem)
          .discover(
            workspace.selectedRoot,
            source,
            omittedLinkPaths: _packRelativeOmittedLinks(workspace),
          );
      final selected = resolvePluginSelection(candidates, request.only);
      final planner = PluginInstallPlanner(
        fileSystem: _fileSystem,
        registry: _pluginDrivers,
      );
      final sourceJson = _sourceJson(pack, workspace.provenance);
      PluginInstallPlanRequest planRequest(bool activate) =>
          PluginInstallPlanRequest(
            pack: pack.key,
            source: sourceJson,
            plugins: selected,
            lanes: lanes,
            scope: context.scope,
            activate: activate,
            cwd: context.cwd,
            projectRoot: context.projectRoot,
            home: context.home,
            environment: request.environment,
          );
      final plan = await planner.plan(planRequest(request.clientInstall));
      final approval = PluginInstallApproval(
        clientInstall: request.clientInstall,
        yes: request.yes,
        ackClientsStopped: request.ackClientsStopped,
        ackSharedActivation: request.ackSharedActivation,
        allowIncompatibleTargets: request.allowIncompatibleTargets,
        reviewedPlan: request.reviewedPlan,
      );
      Future<String> activationCommand() async => pluginActivationCommand(
        request.clientInstall ? plan : await planner.plan(planRequest(true)),
        selectors: request.only,
        pack: request.pack,
        contextArguments: _pluginContextArguments(request),
        allowIncompatibleTargets: request.allowIncompatibleTargets,
      );
      PackOperationResult result(PluginInstallReport report) =>
          PackOperationResult(
            operation: 'plugins.install',
            outcome: report.outcome,
            context: {
              'scope': context.scope.name,
              'targets': [
                for (final lane in {...lanes}) lane.name,
              ],
            },
            source: sourceJson,
            resources: const <PackResourceResult>[],
            dryRun: request.dryRun,
            report: report,
            exitCode: report.exitCode,
          );
      requireCurrentPluginPlan(plan, approval);
      if (request.dryRun) {
        return result(
          PluginInstallReport(
            plan: plan,
            activationCommand: await activationCommand(),
          ),
        );
      }
      var allowIncompatible = request.allowIncompatibleTargets;
      if (request.interactive && !request.yes) {
        // The command line owns the one interactive review surface; the
        // service never renders a second review of its own.
        final review = request.pluginReview;
        if (review == null) {
          throw MambaException(
            'Interactive Plugin installation requires the command-line review; '
            'nothing was written. Review with --dry-run and approve with '
            '--reviewed-plan and --yes.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        if (!await review(plan)) {
          throw MambaException(
            'Plugin installation cancelled; nothing was written.',
            exitCode: PackProcessStatus.cancelled.code,
          );
        }
        // The interactive acknowledgement covers the disclosed incompatible
        // lanes, clients being stopped and any shared activation.
        allowIncompatible = true;
      } else {
        requireUnattendedPluginApproval(plan, approval);
      }
      final matrix = await plan.run(
        allowIncompatibleTargets: allowIncompatible,
      );
      // Any lane left only available, declined or not, gets the exact
      // reactivation command, planned against the state after publication.
      final leftAvailable = matrix.lanes.any(
        (lane) => lane.outcomes.any(
          (outcome) => outcome.status == PluginLaneStatus.availabilityOnly,
        ),
      );
      return result(
        PluginInstallReport(
          plan: plan,
          result: matrix,
          activated: request.clientInstall,
          activationCommand: !request.clientInstall || leftAvailable
              ? await activationCommand()
              : null,
        ),
      );
    } finally {
      await workspace.close();
    }
  }

  /// Validates the explicit selectors and harness lanes of a Plugin install.
  List<PortablePluginLane> _validatePluginInstallRequest(
    PackLifecycleRequest request,
  ) {
    Never refuse(String message) => throw MambaException(
      message,
      exitCode: PackProcessStatus.invalidInput.code,
    );
    if (_requestResourceTypes(request).length > 1) {
      refuse('--type plugin cannot be combined with other resource types.');
    }
    if (request.pack == null) refuse('A pack is required.');
    if (request.only.isEmpty) {
      refuse(
        '--type plugin requires explicit Plugin selectors: pass --only with '
        'a Pack-relative Plugin root or a unique manifest name. There is no '
        'implicit all-Plugins selection.',
      );
    }
    final names = PortablePluginLane.values.map((lane) => lane.name).join(', ');
    final requested = [
      ...request.targets,
      if (request.targets.isEmpty && request.target != null) request.target!,
    ];
    if (requested.isEmpty) {
      refuse(
        '--type plugin requires one or more explicit --target values from '
        '$names; no harness is inferred and there is no default of all '
        'harnesses.',
      );
    }
    final lanes = <PortablePluginLane>[];
    for (final target in requested) {
      final lane = PortablePluginLane.values.asNameMap()[target.trim()];
      if (lane == null) {
        refuse(
          'Unsupported Plugin --target '
          '${ValidationDiagnostics.escape(target)}; choose from $names.',
        );
      }
      if (lanes.contains(lane)) {
        refuse('Duplicate Plugin --target ${lane.name}.');
      }
      lanes.add(lane);
    }
    // --ack-shared-activation also acknowledges a shared availability
    // publication, so only --ack-clients-stopped needs an activation.
    if (!request.clientInstall && request.ackClientsStopped) {
      refuse(
        '--ack-clients-stopped acknowledges an activation; it requires '
        '--client-install.',
      );
    }
    return lanes;
  }

  /// The context and release selection a Plugin rerun command repeats, so
  /// the rerun resolves the same source into the same destination.
  List<String> _pluginContextArguments(PackLifecycleRequest request) => [
    if (request.release case final release?) ...['--release', release],
    if (request.bump case final bump?) ...['--bump', bump],
    if (request.includePrerelease) '--include-prerelease',
    if (request.cwd case final cwd?) ...['--cwd', cwd],
    if (request.projectRoot case final root?) ...['--project-root', root],
    if (request.home case final home?) ...['--home', home],
    if (request.geminiDir case final dir?) ...['--gemini-dir', dir],
    if (request.stateDir case final dir?) ...['--state-dir', dir],
    if (request.configPath case final config?) ...['--config', config],
  ];

  /// The omitted source links of [workspace] as Pack-relative paths. The
  /// acquisition records them relative to the materialized tree, which is
  /// the selected root unless a subpath selects a directory inside it.
  List<String> _packRelativeOmittedLinks(AcquisitionWorkspace workspace) {
    final subpath = workspace.provenance.subpath;
    // The comparisons fold case like the catalog parser: on a
    // case-insensitive filesystem a materialized path whose casing differs
    // from the configured subpath still names the same directory.
    final foldedSubpath = subpath?.toLowerCase();
    return [
      for (final omitted in workspace.omittedLinkPaths)
        if (subpath == null)
          omitted
        else if (omitted.toLowerCase() == foldedSubpath)
          '.'
        else if (omitted.toLowerCase().startsWith('$foldedSubpath/'))
          omitted.substring(subpath.length + 1),
    ];
  }

  Future<PackDiscoveryReport> _discoverPlugins(
    PackDiscoveryRequest request,
  ) async {
    if (request.types.length > 1) {
      throw MambaException(
        '--type plugin cannot be combined with other resource types.',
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
    final acquired = await _acquire(
      pack,
      configuration,
      request: PackLifecycleRequest(
        operation: PackOperation.install,
        resourceType: PackResourceType.plugin,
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
      ),
    );
    final workspace = acquired.workspace;
    try {
      final source = resolvePluginCandidateSource(
        _readSourceCatalog(workspace, type: PackResourceType.plugin),
        discoveryRoot: pack.discovery.pluginsDirectory,
      );
      final plugins = PluginCandidateDiscovery(fileSystem: _fileSystem)
          .discover(
            workspace.selectedRoot,
            source,
            omittedLinkPaths: _packRelativeOmittedLinks(workspace),
          );
      return PackDiscoveryReport(
        pack: pack.key,
        source: _sourceJson(pack, workspace.provenance),
        candidates: [
          for (final plugin in plugins)
            PackDiscoveryCandidate(
              id: plugin.root,
              path: plugin.path,
              kind: PackDiscoveryKind.plugin,
              form: PackDiscoveryForm.portablePlugin,
              plugin: plugin,
            ),
        ],
        types: const <String>['plugin'],
      );
    } finally {
      await workspace.close();
    }
  }

  /// Discovers the candidates of a pack source without changing any state.
  ///
  /// The discovery is a bounded read-only view. It reports every source once
  /// with its per-consumer Prompt views, and it never writes management
  /// state, enrolls a membership or advances an inventory.
  Future<PackDiscoveryReport> discover(PackDiscoveryRequest request) async {
    if (request.types.contains(PackResourceType.plugin)) {
      return _discoverPlugins(request);
    }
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
    final acquired = await _acquire(
      pack,
      configuration,
      request: lifecycleRequest,
    );
    final workspace = acquired.workspace;
    try {
      final catalog = _readSourceCatalog(workspace);
      final scope = await _discovery.scopeCandidates(
        workspace,
        pack,
        catalog,
        target: request.target,
      );
      final agents = await _validationCandidates(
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
      ]..sort(_compareDiscoveryCandidates);
      final reported = <PackDiscoveryCandidate>[];
      for (final candidate in discovered) {
        if (!_discoveryIncludes(request, candidate)) continue;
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
        types: _discoveryTypes(request),
      );
    } finally {
      await workspace.close();
    }
  }

  /// The deterministic order of the discovered candidates.
  int _compareDiscoveryCandidates(
    PackDiscoveryCandidate left,
    PackDiscoveryCandidate right,
  ) {
    final comparison = left.kind.index.compareTo(right.kind.index);
    if (comparison != 0) return comparison;
    return left.id.compareTo(right.id);
  }

  /// Whether the selected kinds include one discovered candidate.
  bool _discoveryIncludes(
    PackDiscoveryRequest request,
    PackDiscoveryCandidate candidate,
  ) {
    if (request.types.isEmpty) return true;
    if (request.types.contains(PackResourceType.agent) &&
        candidate.kind == PackDiscoveryKind.agent) {
      return true;
    }
    if (request.types.contains(PackResourceType.prompt) &&
        candidate.promptCandidate) {
      return true;
    }
    if (request.types.contains(PackResourceType.skill) &&
        candidate.kind == PackDiscoveryKind.skill) {
      return true;
    }
    return false;
  }

  /// The selected kinds of one discovery.
  List<String> _discoveryTypes(PackDiscoveryRequest request) {
    final types = request.types.isEmpty
        ? const <PackResourceType>[
            PackResourceType.skill,
            PackResourceType.agent,
            PackResourceType.prompt,
          ]
        : request.types;
    return [for (final type in types) type.name];
  }

  Future<PackOperationResult> _installOrUpdate(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    PackDefinition pack,
  ) async {
    final existing = _targetedRecords(
      request,
      _packRecords(context, pack.key, request.resourceType),
    ).where((record) => record.lifecycle == 'live').toList();
    if (request.operation == PackOperation.update &&
        _isSkillFamily(request.resourceType)) {
      for (final record in existing) {
        if (record.installationRoute == null) {
          throw MambaException(
            'Cannot update ${record.name}: its legacy installation has no recorded route to verify. Review its source and installation before changing it.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
      }
    }
    if (request.operation == PackOperation.install) {
      final replay = _exactLockReplay(
        request,
        context,
        configuration,
        pack,
        existing,
      );
      if (replay != null) return replay;
    }
    final acquired = await _acquire(
      pack,
      configuration,
      request: request,
      existing: existing,
    );
    final workspace = acquired.workspace;
    final stagedSkills = <StagedSkill>[];
    try {
      final catalog = _readSourceCatalog(workspace);
      final reusableFolders = _reusableFolderApprovals(
        request,
        context,
        configuration,
        existing,
        pack,
        workspace.provenance,
      );
      final warnings = _modeWarnings(request, pack);
      final candidates = await _candidates(
        request,
        context,
        workspace,
        catalog,
        pack,
        acquired.release,
        reusableFolders: reusableFolders,
        stagedSkills: stagedSkills,
        warnings: warnings,
      );
      _requireAcceptedSource(
        pack,
        workspace.provenance,
        existing,
        acquired.release,
      );
      final selectionDecisions = _selectionDecisions(
        context,
        pack.key,
        request.resourceType,
      );
      final declinedGroups = request.only.isEmpty
          ? _declinedGroups(context, pack.key, request.resourceType)
          : const <String>{};
      final effectiveInstall = await _effectiveInstall(
        request,
        context,
        configuration,
        pack,
      );
      final targetSetting = effectiveInstall.settings.singleWhere(
        (setting) => setting.key == EligiblePreference.installTargets.wireName,
      );
      final requestedTargets = (targetSetting.value as List<Object?>)
          .cast<String>();
      final eligibleTargets =
          request.interactive &&
              request.target == null &&
              request.resourceType == PackResourceType.skill
          ? requestedTargets
                .where(
                  (target) => HarnessCatalog.instance.skillInstallationTargets
                      .any((id) => id.wireName == target),
                )
                .toList()
          : requestedTargets;
      final detectedTargets =
          request.interactive &&
              request.resourceType == PackResourceType.skill &&
              eligibleTargets.isEmpty
          ? detectSkillInstallationTargets(context, _fileSystem)
          : <InstallationTarget>{};
      var selected =
          _selectCandidates(
                request,
                pack,
                candidates,
                existing,
                selectionDecisions,
              )
              .where(
                (candidate) => !declinedGroups.contains(_groupKey(candidate)),
              )
              .toList();
      if (request.operation == PackOperation.install &&
          request.interactive &&
          request.resourceType == PackResourceType.agent) {
        final preferred =
            (effectiveInstall.settings
                        .singleWhere(
                          (setting) =>
                              setting.key ==
                              EligiblePreference.installTargets.wireName,
                        )
                        .value
                    as List<Object?>)
                .cast<String>()
                .where(
                  (target) => InstallationTarget.values.any(
                    (value) => value.name == target,
                  ),
                )
                .toSet();
        if (preferred.isNotEmpty) {
          selected = selected
              .where(
                (candidate) =>
                    preferred.contains(_harness(candidate.profile!).name),
              )
              .toList();
          if (selected.isEmpty) {
            throw MambaException(
              'No Agent resources match the preferred targets.',
              exitCode: PackProcessStatus.invalidInput.code,
            );
          }
        }
      }
      final declinedGroupCandidates = <_PackCandidate>[];
      if (request.interactive && !request.yes && request.only.isEmpty) {
        final review = await _reviewCandidateGroups(selected);
        selected = review.selected;
        declinedGroupCandidates.addAll(review.declined);
        for (final candidate in review.declined) {
          warnings.add(
            PackWarning(
              id: 'group-declined-${candidate.discoveryGroup}',
              message:
                  'Skill group ${candidate.discoveryGroup} was not selected; its resources were skipped.',
            ),
          );
        }
      }
      for (final candidate in selected) {
        final admissionError = candidate.admissionError;
        if (admissionError != null) {
          throw MambaException(
            admissionError,
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
      }
      await _requirePromptViews(
        request,
        selected,
        pack,
        configuration,
        existing,
      );
      _preflightRecords(request, selected, existing);
      final results = <PackResourceResult>[];
      final failures = <String>[];
      final candidateNames = candidates
          .map((candidate) => candidate.name)
          .toSet();
      final absent =
          request.operation == PackOperation.update && request.only.isEmpty
          ? existing
                .where(
                  (record) =>
                      record.lifecycle == 'live' &&
                      !candidateNames.contains(record.name),
                )
                .toList()
          : <InstallationRecord>[];
      final approvedRemoval = {...request.approveRemoval};
      if (request.interactive && !request.yes) {
        for (final record in absent.where(
          (record) => !approvedRemoval.contains(record.name),
        )) {
          if (await _promptYesNo(
            '${record.name} is absent upstream. Approve its removal?',
          )) {
            approvedRemoval.add(record.name);
          }
        }
      }
      final unapprovedAbsence = absent
          .where((record) => !approvedRemoval.contains(record.name))
          .map((record) => record.name)
          .toList();
      if (unapprovedAbsence.isNotEmpty) {
        throw MambaException(
          'Upstream absence requires explicit removal approval for: ${unapprovedAbsence.join(', ')}. No resource was published.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final actions = <String, String>{};
      final installMethods = <String, SkillInstallMethod?>{};
      final installTargets = <String, List<String>>{};
      final declinedCandidates = <_PackCandidate>[];
      final planResources = <PackResourcePlan>[];
      for (final candidate in selected) {
        final records = existing
            .where((record) => record.name == candidate.name)
            .toList();
        if (records.length > 1) {
          throw MambaException(
            'Duplicate managed installations for ${candidate.name}; select an unambiguous target.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        final record = records.isEmpty ? null : records.single;
        final changedPaths = record == null
            ? PackChangeSet.between(null, _candidateBaseline(candidate))
            : record.kind == ArtifactKind.skillLink
            ? const <PackChangedPath>[]
            : PackChangeSet.between(
                record.baseline,
                _candidateBaseline(candidate),
              );
        if (record == null) {
          if (request.operation == PackOperation.update &&
              !request.only.contains(candidate.name) &&
              selectionDecisions[candidate.name] != true) {
            if (request.skipNew) {
              actions[candidate.name] = 'skipped';
              continue;
            }
            final includeNew =
                request.includeNew ||
                request.interactive &&
                    !request.yes &&
                    await _promptYesNo(
                      '${candidate.name} is new upstream. Include it?',
                    );
            if (!includeNew) {
              declinedCandidates.add(candidate);
              actions[candidate.name] = 'observed';
              warnings.add(
                PackWarning(
                  id: 'new-resource-unselected',
                  message:
                      '${candidate.name} is new and was not selected; use --only to review inclusion.',
                ),
              );
              planResources.add(
                PackResourcePlan(
                  type: request.resourceType.name,
                  name: candidate.name,
                  action: 'observed',
                  changedPaths: changedPaths,
                ),
              );
              continue;
            }
          }
          final targets = await _targets(
            request,
            pack,
            configuration,
            candidate,
            null,
            eligibleTargets,
            detectedTargets,
          );
          final method = await _method(
            request,
            pack,
            configuration,
            candidate,
            null,
            effectiveInstall,
          );
          if (method == SkillInstallMethod.sourceLink && candidate.migrated) {
            throw MambaException(
              'source-link cannot migrate loose root files for ${candidate.name} '
              'without changing the user-owned target; move them into references/ or assets/ first.',
              exitCode: PackProcessStatus.invalidInput.code,
            );
          }
          actions[candidate.name] = 'install';
          installTargets[candidate.name] = targets;
          installMethods[candidate.name] = method;
          planResources.add(
            PackResourcePlan(
              type: request.resourceType.name,
              name: candidate.name,
              action: 'install',
              method: candidate.type == PackResourceType.agent
                  ? 'copy'
                  : method?.name,
              methodOrigin: candidate.type == PackResourceType.agent
                  ? 'native-profile'
                  : (effectiveInstall.settings
                                .singleWhere(
                                  (setting) =>
                                      setting.key ==
                                      EligiblePreference
                                          .installSkillMethod
                                          .wireName,
                                )
                                .value ==
                            null
                        ? 'built-in-default'
                        : effectiveInstall.settings
                              .singleWhere(
                                (setting) =>
                                    setting.key ==
                                    EligiblePreference
                                        .installSkillMethod
                                        .wireName,
                              )
                              .origin
                              .wireName),
              targets: targets,
              targetOrigin:
                  candidate.type == PackResourceType.agent &&
                      request.target == null &&
                      !request.interactive
                  ? 'native-profile'
                  : eligibleTargets.isEmpty
                  ? candidate.type == PackResourceType.agent
                        ? 'native-profile'
                        : detectedTargets.length == 1 &&
                              targets.length == 1 &&
                              detectedTargets.single.name == targets.single
                        ? 'detection'
                        : 'interactive-selection'
                  : effectiveInstall.settings
                        .singleWhere(
                          (setting) =>
                              setting.key ==
                              EligiblePreference.installTargets.wireName,
                        )
                        .origin
                        .wireName,
              changedPaths: changedPaths,
              blockers: request.dryRun ? const <String>[] : const <String>[],
            ),
          );
          continue;
        }
        if (record.kind == ArtifactKind.skillLink && candidate.migrated) {
          throw MambaException(
            'source-link cannot migrate loose root files for ${candidate.name} '
            'without changing the user-owned target; move them into references/ or assets/ first.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        final modification = _lifecycleState.verify(record);
        final sameBytes = record.kind == ArtifactKind.skillLink
            ? record.origin['contentDigest'] == candidate.digest
            : candidate.digest == record.baseline.digest;
        final originChanged =
            jsonEncode(record.origin) != jsonEncode(candidate.origin);
        final action = request.operation == PackOperation.install
            ? 'unchanged'
            : record.kind == ArtifactKind.skillLink &&
                  modification == ModificationStatus.unchanged
            ? 'observed'
            : sameBytes &&
                  modification == ModificationStatus.unchanged &&
                  !originChanged
            ? 'unchanged'
            : modification != ModificationStatus.unchanged &&
                  request.keepLocal.contains(record.name)
            ? 'keptLocal'
            : modification != ModificationStatus.unchanged
            ? 'replaceLocal'
            : 'update';
        actions[candidate.name] = action;
        final previousSnapshot = _currentSnapshotRef(context, record);
        planResources.add(
          PackResourcePlan(
            type: request.resourceType.name,
            name: candidate.name,
            action: action,
            method: _recordMethod(record.kind),
            methodOrigin: 'installation-record',
            targets: record.validatedProfiles,
            targetOrigin: 'installation-record',
            previousSnapshot: previousSnapshot,
            snapshot:
                action == 'unchanged' ||
                    action == 'observed' ||
                    action == 'keptLocal'
                ? previousSnapshot
                : null,
            localEdit: modification == ModificationStatus.unchanged
                ? null
                : modification.name,
            linkOnly: record.kind == ArtifactKind.skillLink,
            changedPaths: record.kind == ArtifactKind.skillLink
                ? const <PackChangedPath>[]
                : changedPaths,
          ),
        );
      }
      for (final record in absent) {
        actions[record.name] = 'remove';
        planResources.add(
          PackResourcePlan(
            type: request.resourceType.name,
            name: record.name,
            action: 'remove',
            method: _recordMethod(record.kind),
            targets: record.validatedProfiles,
            previousSnapshot: _currentSnapshotRef(context, record),
            changedPaths: PackChangeSet.between(record.baseline, null),
            linkOnly: record.kind == ArtifactKind.skillLink,
          ),
        );
      }
      final derivedAssessments =
          <String, Map<String, DerivedPromptAssessment>>{};
      final derivedType =
          request.resourceType == PackResourceType.skill ||
          request.resourceType == PackResourceType.prompt;
      final derivedHarnesses = derivedType
          ? promptCapableHarnesses()
          : <String>[];
      for (final harness in request.promptTargets) {
        if (!isPromptCapableTarget(harness)) {
          throw MambaException(
            '--prompt-target $harness is not prompt-capable; '
            '${derivedHarnesses.isEmpty ? 'no catalog harness' : 'only ${derivedHarnesses.join(', ')}'} '
            'publishes a native Prompt template.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
      }
      final offersDerived =
          derivedType &&
          derivedHarnesses.isNotEmpty &&
          (request.promptTargets.isNotEmpty ||
              (request.interactive &&
                  !request.yes &&
                  context.scope == LifecycleScope.project));
      if (offersDerived) {
        final perCandidate =
            <_PackCandidate, Map<String, DerivedPromptAssessment>>{};
        final eligible = <String>[];
        final ineligible = <String>[];
        for (final candidate in selected) {
          if (actions[candidate.name] != 'install') continue;
          final perHarness = await _assessDerivedPrompts(
            candidate.path,
            derivedHarnesses,
          );
          perCandidate[candidate] = perHarness;
          if (perHarness.values.any((a) => a.eligible)) {
            eligible.add(candidate.name);
          }
          for (final assessment in perHarness.values) {
            if (assessment.manualOnly && !assessment.eligible) {
              ineligible.add(
                '${candidate.name} for ${assessment.harness} '
                '(${assessment.reasons.join('; ')})',
              );
            }
          }
        }
        var derive = List<String>.of(request.promptTargets);
        if (derive.isEmpty) {
          for (final line in ineligible) {
            stdout.writeln('Ineligible for a derived Prompt: $line');
          }
          if (eligible.isNotEmpty) {
            derive = await _offerPromptTargets(
              'Publish Prompt templates for: ${eligible.join(', ')}',
              derivedHarnesses,
            );
          }
        }
        if (derive.isNotEmpty) {
          for (final candidate in perCandidate.keys) {
            final perHarness = perCandidate[candidate]!;
            final usable = <String, DerivedPromptAssessment>{};
            for (final harness in derive) {
              final assessment = perHarness[harness];
              if (assessment == null || !assessment.manualOnly) {
                if (request.promptTargets.isNotEmpty) {
                  warnings.add(
                    PackWarning(
                      id: 'derived-prompt-not-manual-only',
                      message:
                          '${candidate.name}: no derived Prompt for $harness: '
                          'not manual-only',
                    ),
                  );
                }
                continue;
              }
              if (!assessment.eligible) {
                if (request.promptTargets.isNotEmpty) {
                  throw MambaException(
                    '${candidate.name} is ineligible for a derived Prompt on '
                    '$harness: '
                    '${assessment.reasons.join('; ')}',
                    exitCode: PackProcessStatus.invalidInput.code,
                  );
                }
                continue;
              }
              usable[harness] = assessment;
            }
            if (usable.isNotEmpty) {
              derivedAssessments[candidate.name] = usable;
            }
          }
          if (request.promptTargets.isNotEmpty && derivedAssessments.isEmpty) {
            throw MambaException(
              '--prompt-target ${request.promptTargets.join(' ')} has no '
              'effect: no selected Skill is a manual-only Prompt for the '
              'requested harness; omit the flag to install only the Skills.',
              exitCode: PackProcessStatus.invalidInput.code,
            );
          }
        }
      }
      final plan = PackPlan.create(
        operation: '${request.resourceType.name}s.${request.operation.name}',
        context: {
          ..._contextJson(request, context, configuration),
          'scopeOrigin': (request.scopeExplicit ?? (request.scope != null))
              ? 'explicit-argument'
              : request.scope != null || context.scope == LifecycleScope.user
              ? 'interactive-selection'
              : 'built-in-default',
          'preferenceOrigins': [
            for (final setting in effectiveInstall.settings)
              if (setting.key == EligiblePreference.installTargets.wireName ||
                  setting.key == EligiblePreference.installSkillMethod.wireName)
                setting.toJson(),
          ],
        },
        source: _sourceJson(pack, workspace.provenance),
        resources: planResources,
        warnings: warnings,
        policy: _policyChange(request, pack),
      );
      await _confirmPlan(request, plan);
      return await _publishPackMutation(request, context, pack, () async {
        var recoveryRequired = false;
        for (final candidate in selected) {
          if (recoveryRequired) {
            results.add(_result(request, candidate.name, 'notAttempted'));
            continue;
          }
          final action = actions[candidate.name];
          final records = existing
              .where((record) => record.name == candidate.name)
              .toList();
          try {
            if (action == null || action == 'skipped') continue;
            final record = records.isEmpty ? null : records.single;
            final changedPaths = record == null
                ? PackChangeSet.between(null, _candidateBaseline(candidate))
                : record.kind == ArtifactKind.skillLink
                ? const <PackChangedPath>[]
                : PackChangeSet.between(
                    record.baseline,
                    _candidateBaseline(candidate),
                  );
            if (record == null) {
              if (action == 'observed') {
                results.add(
                  _result(
                    request,
                    candidate.name,
                    'observed',
                    changedPaths: changedPaths,
                  ),
                );
                continue;
              }
              final outcome = await _installCandidate(
                request,
                context,
                pack,
                candidate,
                configuration,
                targets: installTargets[candidate.name]!,
                method: installMethods[candidate.name],
                derived: derivedAssessments[candidate.name],
              );
              final snapshot = request.dryRun
                  ? null
                  : _recordSnapshots(context, pack.key, candidate);
              results.add(
                _result(
                  request,
                  candidate.name,
                  outcome,
                  snapshot: snapshot,
                  linkOnly: _isSourceLink(context, pack.key, candidate),
                  changedPaths: changedPaths,
                ),
              );
            } else {
              final previousSnapshot = _currentSnapshotRef(context, record);
              final outcome = await _updateCandidate(
                request,
                context,
                pack,
                candidate,
                record,
              );
              final snapshot = request.dryRun || outcome == 'keptLocal'
                  ? previousSnapshot
                  : _recordSnapshots(context, pack.key, candidate);
              results.add(
                _result(
                  request,
                  candidate.name,
                  outcome,
                  previousSnapshot: previousSnapshot,
                  snapshot: snapshot,
                  linkOnly: record.kind == ArtifactKind.skillLink,
                  changedPaths: changedPaths,
                ),
              );
            }
          } on MambaException catch (error) {
            failures.add('${candidate.name}: ${error.message}');
            results.add(_result(request, candidate.name, 'failed'));
            if (error.exitCode == _legacyRecoveryExitCode ||
                error.exitCode == PackProcessStatus.recoveryRequired.code) {
              recoveryRequired = true;
            }
          }
        }

        for (final record in absent) {
          if (recoveryRequired) {
            results.add(_result(request, record.name, 'notAttempted'));
            continue;
          }
          if (!request.dryRun) {
            await _removeRecord(request, context, record);
            PackState(
              fileSystem: _fileSystem,
              stateDirectory: context.stateRoot(),
            ).markInstallationNoncurrent(record.installationId);
          }
          results.add(
            _result(
              request,
              record.name,
              'removed',
              changedPaths: PackChangeSet.between(record.baseline, null),
            ),
          );
        }

        if (!request.dryRun) {
          _persistPackOperation(
            context: context,
            plan: plan,
            results: results,
            outcome: failures.isEmpty ? 'completed' : 'failed',
            packKey: pack.key,
            type: request.resourceType,
            provenance: workspace.provenance,
            candidates: candidates,
            noSave: request.noSave,
          );
        }
        if (failures.isNotEmpty) {
          throw MambaException(
            'Pack operation completed with resource failures: ${failures.join(' | ')}',
            exitCode: recoveryRequired
                ? PackProcessStatus.recoveryRequired.code
                : PackProcessStatus.failure.code,
          );
        }
        if (!request.dryRun && !request.noSave) {
          for (final candidate in declinedCandidates) {
            _recordSelectionChoice(
              context,
              pack.key,
              request.resourceType,
              candidate.name,
              selected: false,
              reason: 'declined',
            );
          }
          for (final candidate in declinedGroupCandidates) {
            _recordGroupDecline(context, pack.key, candidate);
          }
        }
        if (!request.dryRun &&
            request.operation == PackOperation.update &&
            request.savePolicy &&
            request.persistPolicy &&
            !request.noSave) {
          _savePolicy(configuration, pack, request);
        }
        return PackOperationResult(
          operation: '${request.resourceType.name}s.${request.operation.name}',
          outcome: request.dryRun
              ? 'preview'
              : results.every(
                  (result) => result.disposition == PackDisposition.unchanged,
                )
              ? 'no-op'
              : 'completed',
          context: plan.context,
          source: _sourceJson(pack, workspace.provenance),
          resources: results,
          warnings: warnings,
          dryRun: request.dryRun,
          plan: plan,
        );
      });
    } finally {
      for (final staged in stagedSkills) {
        await staged.close();
      }
      await workspace.close();
    }
  }

  void _preflightRecords(
    PackLifecycleRequest request,
    List<_PackCandidate> selected,
    List<InstallationRecord> existing,
  ) {
    final selectedNames = selected.map((candidate) => candidate.name).toSet();
    for (final choice in [...request.keepLocal, ...request.replaceLocal]) {
      if (!selectedNames.contains(choice)) {
        throw MambaException(
          'Local-edit choice is outside the selected resources: $choice.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    }
    for (final candidate in selected) {
      final records = existing
          .where((record) => record.name == candidate.name)
          .toList();
      if (records.length > 1) {
        throw MambaException(
          'Duplicate managed installations for ${candidate.name}; select an unambiguous target.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      if (records.isEmpty) continue;
      final record = records.single;
      final route = record.installationRoute;
      if (request.operation == PackOperation.update &&
          candidate.type == PackResourceType.skill &&
          route != null &&
          route.sourceRelativePath != candidate.relativePath) {
        throw MambaException(
          'The upstream path for ${record.name} changed; refusing to replace its recorded source without explicit review.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final modification = _lifecycleState.verify(record);
      if (request.operation == PackOperation.install &&
          ((record.kind != ArtifactKind.skillLink &&
                  candidate.digest != record.baseline.digest) ||
              modification != ModificationStatus.unchanged)) {
        throw MambaException(
          'Ordinary install cannot advance or replace the exact locked state for ${record.name}; use update.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      if (request.operation == PackOperation.update &&
          modification != ModificationStatus.unchanged &&
          !request.keepLocal.contains(record.name) &&
          !request.replaceLocal.contains(record.name)) {
        throw MambaException(
          'Local edits to ${record.name} require --keep-local or --replace-local before any resource is published.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    }
  }

  PackOperationResult? _exactLockReplay(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    PackDefinition pack,
    List<InstallationRecord> existing,
  ) {
    if (existing.isEmpty || pack.update.track is ReleaseTrack) return null;
    final expectedLocator = _expectedLocator(pack);
    final selected = request.only.isEmpty
        ? existing.where((record) => record.lifecycle == 'live').toList()
        : existing
              .where(
                (record) =>
                    record.lifecycle == 'live' &&
                    request.only.contains(record.name),
              )
              .toList();
    if (selected.isEmpty ||
        (request.only.isNotEmpty && selected.length != request.only.length)) {
      return null;
    }
    for (final record in selected) {
      final source = record.origin['source'];
      if (source is! Map<String, Object?> ||
          source['requestedLocator'] != expectedLocator ||
          jsonEncode(record.origin['track']) !=
              jsonEncode(_trackJson(pack.update.track)) ||
          _lifecycleState.verify(record) != ModificationStatus.unchanged) {
        return null;
      }
    }
    final source = <String, Object?>{
      'pack': pack.key,
      'track': _trackJson(pack.update.track),
      'exactLockReplay': true,
    };
    final snapshotRefs = {
      for (final record in selected)
        record.name: _currentSnapshotRef(context, record),
    };
    final plan = PackPlan.create(
      operation: '${request.resourceType.name}s.install',
      context: {
        ..._contextJson(request, context, configuration),
        'scopeOrigin': (request.scopeExplicit ?? (request.scope != null))
            ? 'explicit-argument'
            : request.scope != null || context.scope == LifecycleScope.user
            ? 'interactive-selection'
            : 'built-in-default',
      },
      source: source,
      resources: [
        for (final record in selected)
          PackResourcePlan(
            type: request.resourceType.name,
            name: record.name,
            action: 'unchanged',
            method: _recordMethod(record.kind),
            methodOrigin: 'installation-record',
            targets: record.validatedProfiles,
            targetOrigin: 'installation-record',
            previousSnapshot: snapshotRefs[record.name],
            snapshot: snapshotRefs[record.name],
            linkOnly: record.kind == ArtifactKind.skillLink,
          ),
      ],
    );
    return PackOperationResult(
      operation: '${request.resourceType.name}s.install',
      outcome: 'no-op',
      context: plan.context,
      source: source,
      resources: [
        for (final record in selected)
          _result(
            request,
            record.name,
            'unchanged',
            snapshot: snapshotRefs[record.name],
            linkOnly: record.kind == ArtifactKind.skillLink,
          ),
      ],
      dryRun: request.dryRun,
      plan: plan,
    );
  }

  String _expectedLocator(PackDefinition pack) => switch (pack.source) {
    LocalPackSource local => local.path,
    GitHubPackSource github => 'https://${github.host}/${github.repository}',
    GitPackSource git => git.url,
    DownloadPackSource download => download.url,
  };

  Future<Map<String, DerivedPromptAssessment>> _assessDerivedPrompts(
    String skillDirectory,
    List<String> harnesses,
  ) async {
    final inspection = await PromptInspectionService(fs: _fileSystem)
        .inspect(skillDirectory, form: PromptForm.skill);
    return assessDerivedPrompts(
      skillDirectory: skillDirectory,
      inspection: inspection,
      harnesses: harnesses,
      fileSystem: _fileSystem,
    );
  }

  Future<String> _installCandidate(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackDefinition pack,
    _PackCandidate candidate,
    PackConfiguration configuration, {
    required List<String> targets,
    required SkillInstallMethod? method,
    Map<String, DerivedPromptAssessment>? derived,
  }) async {
    if (request.dryRun) return 'installed';
    final unit = _installationUnit(
      context,
      candidate,
      method,
      targets,
      request.resourceType,
      derivedContents: {
        for (final entry
            in derived?.entries ??
                const <MapEntry<String, DerivedPromptAssessment>>[])
          if (entry.value.content != null) entry.key: entry.value.content!,
      },
    );
    final resource = _resourceFor(candidate, method, unit);
    final outcome = await _lifecycleState.installResourceUnit(
      resource: resource,
      context: context,
      unit: unit,
    );
    return switch (outcome.status) {
      InstallationUnitStatus.installed => 'installed',
      InstallationUnitStatus.unchanged => 'unchanged',
      _ => throw MambaException(
        'Publication ended as ${outcome.status.wireName}; transaction ${outcome.transactionId}.',
        exitCode: outcome.status == InstallationUnitStatus.recoveryRequired
            ? PackProcessStatus.recoveryRequired.code
            : PackProcessStatus.failure.code,
      ),
    };
  }

  Future<String> _updateCandidate(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackDefinition pack,
    _PackCandidate candidate,
    InstallationRecord record,
  ) async {
    final sameBytes = record.kind == ArtifactKind.skillLink
        ? record.origin['contentDigest'] == candidate.digest
        : candidate.digest == record.baseline.digest;
    if (request.operation == PackOperation.install) {
      if (!sameBytes ||
          _lifecycleState.verify(record) != ModificationStatus.unchanged) {
        throw MambaException(
          'Ordinary install cannot advance or replace the exact locked state for ${record.name}; use update.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      return 'unchanged';
    }
    final modification = _lifecycleState.verify(record);
    final originChanged =
        jsonEncode(record.origin) != jsonEncode(candidate.origin);
    if (sameBytes &&
        modification == ModificationStatus.unchanged &&
        !originChanged) {
      return 'unchanged';
    }
    if (record.kind == ArtifactKind.skillLink &&
        modification == ModificationStatus.unchanged) {
      if (!request.dryRun) {
        await _lifecycleState.updateOrigin(
          context: context,
          installationId: record.installationId,
          expectedOrigin: record.origin,
          installationRoute: _routeForRecord(context, candidate, record),
          origin: {
            ...candidate.origin,
            'targetObservation': {
              'contentDigest': candidate.digest,
              'ownership': 'user-owned-target',
            },
          },
        );
      }
      return 'observed';
    }
    if (sameBytes && modification == ModificationStatus.unchanged) {
      if (!request.dryRun) {
        await _lifecycleState.updateOrigin(
          context: context,
          installationId: record.installationId,
          expectedOrigin: record.origin,
          installationRoute: _routeForRecord(context, candidate, record),
          origin: candidate.origin,
        );
      }
      return 'updated';
    }
    if (modification != ModificationStatus.unchanged) {
      if (request.keepLocal.contains(record.name)) return 'keptLocal';
      if (!request.replaceLocal.contains(record.name)) {
        throw MambaException(
          'Local edits to ${record.name} require --keep-local or --replace-local.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    }
    if (request.dryRun) return 'updated';
    if (modification != ModificationStatus.unchanged) {
      _recordEditedSnapshot(context, record);
    }
    final resource = _resourceForRecord(candidate, record);
    await _replaceRecord(request, context, resource, record, candidate);
    return 'updated';
  }

  Future<PackOperationResult> _associateSource(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    PackDefinition pack,
  ) async {
    final changing = request.operation == PackOperation.sourceChange;
    final destination = changing ? configuration.findPack(request.to!) : pack;
    if (destination == null) {
      throw MambaException(
        'The --to pack is not configured: ${request.to}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final acquired = await _acquire(
      destination,
      configuration,
      request: request,
      existing: _packRecords(context, pack.key, request.resourceType),
    );
    final workspace = acquired.workspace;
    try {
      final catalog = _readSourceCatalog(workspace);
      if (catalog == null) {
        throw MambaException(
          'Source association requires an explicit publisher catalog with stable resource identities.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final candidates = await _candidates(
        request,
        context,
        workspace,
        catalog,
        destination,
        acquired.release,
      );
      final byName = {
        for (final candidate in candidates) candidate.name: candidate,
      };
      final records = changing
          ? _packRecords(
              context,
              pack.key,
              request.resourceType,
            ).where((record) => record.lifecycle == 'live').toList()
          : _lifecycleState.records(context).where((record) {
              final expectedKind =
                  request.resourceType == PackResourceType.skill
                  ? const {
                      ArtifactKind.skillCopy,
                      ArtifactKind.skillLink,
                      ArtifactKind.skillCanonical,
                    }
                  : const {ArtifactKind.agentFile};
              return request.only.contains(record.name) &&
                  expectedKind.contains(record.kind) &&
                  record.lifecycle == 'live' &&
                  record.origin['status'] == 'unknown';
            }).toList();
      if (records.isEmpty ||
          (!changing && records.length != request.only.length)) {
        throw MambaException(
          'Source association requires unambiguous adopted records with unknown origin.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      for (final record in records) {
        final candidate = byName[record.name];
        if (candidate == null || candidate.digest != record.baseline.digest) {
          throw MambaException(
            'The reviewed source does not match the complete installed baseline for ${record.name}.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        if (_lifecycleState.verify(record) != ModificationStatus.unchanged) {
          throw MambaException(
            'Local edits must be reviewed before source association for ${record.name}.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
      }
      final plan = PackPlan.create(
        operation:
            '${request.resourceType.name}s.source.${changing ? 'change' : 'associate'}',
        context: _contextJson(request, context, configuration),
        source: _sourceJson(destination, workspace.provenance),
        resources: [
          for (final record in records)
            PackResourcePlan(
              type: request.resourceType.name,
              name: record.name,
              action: changing ? 'sourceChange' : 'sourceAssociate',
              method: _recordMethod(record.kind),
              targets: record.validatedProfiles,
              previousSnapshot: _currentSnapshotRef(context, record),
              snapshot: _currentSnapshotRef(context, record),
              linkOnly: record.kind == ArtifactKind.skillLink,
            ),
        ],
      );
      await _confirmPlan(request, plan);
      return await _publishPackMutation(request, context, pack, () async {
        final results = <PackResourceResult>[];
        for (final record in records) {
          final candidate = byName[record.name]!;
          await _lifecycleState.updateOrigin(
            context: context,
            installationId: record.installationId,
            expectedOrigin: record.origin,
            installationRoute: _routeForRecord(context, candidate, record),
            origin: candidate.origin,
          );
          results.add(_result(request, record.name, 'updated'));
        }
        if (!request.dryRun) {
          _persistPackOperation(
            context: context,
            plan: plan,
            results: results,
            outcome: 'completed',
            packKey: destination.key,
            type: request.resourceType,
            provenance: workspace.provenance,
            candidates: candidates,
            noSave: request.noSave,
          );
        }
        return PackOperationResult(
          operation:
              '${request.resourceType.name}s.source.${changing ? 'change' : 'associate'}',
          outcome: request.dryRun ? 'preview' : 'completed',
          context: _contextJson(request, context, configuration),
          source: _sourceJson(destination, workspace.provenance),
          resources: results,
          dryRun: request.dryRun,
          plan: plan,
        );
      });
    } finally {
      await workspace.close();
    }
  }

  void _requireAcceptedSource(
    PackDefinition pack,
    AcquisitionProvenance provenance,
    List<InstallationRecord> records,
    _ReleaseEvidence? release,
  ) {
    for (final record in records) {
      final source = record.origin['source'];
      final acceptedLocator = source is Map<String, Object?>
          ? source['requestedLocator']
          : null;
      final acceptedSource = switch (pack.update.track) {
        ReleaseTrack() => () {
          final configured = pack.source;
          final provider = record.origin['provider'];
          return configured is GitHubPackSource &&
              release != null &&
              configured.host.toLowerCase() ==
                  release.repositoryHost.toLowerCase() &&
              configured.repository.toLowerCase() ==
                  release.repositoryName.toLowerCase() &&
              provider is Map<String, Object?> &&
              provider['host'] == release.repositoryHost &&
              provider['repositoryId'] == release.repositoryId;
        }(),
        _ => acceptedLocator == provenance.requestedLocator,
      };
      if (jsonEncode(record.origin['track']) !=
              jsonEncode(_trackJson(pack.update.track)) ||
          !acceptedSource) {
        throw MambaException(
          'Configured source or track differs from the accepted lock for ${record.name}; use source change.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      if (pack.update.track is TagTrack &&
          source is Map<String, Object?> &&
          source['resolvedCommit'] != provenance.resolvedCommit) {
        throw MambaException(
          'The pinned tag moved for ${record.name}; explicit source review is required.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    }
  }

  Future<PackOperationResult> _rollback(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    PackDefinition pack,
  ) async {
    final name = request.only.single;
    final records =
        _targetedRecords(
              request,
              _packRecords(context, pack.key, request.resourceType),
            )
            .where(
              (record) => record.name == name && record.lifecycle == 'live',
            )
            .toList();
    if (records.length != 1) {
      throw MambaException(
        'Rollback requires one unambiguous managed installation for $name.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final record = records.single;
    final previousRef = _currentSnapshotRef(context, record);
    final state = PackState(
      fileSystem: _fileSystem,
      stateDirectory: context.stateRoot(),
    );
    final RecordedSnapshot snapshot;
    final String artifact;
    try {
      snapshot = state.snapshot(
        installationId: record.installationId,
        ref: request.snapshot!,
      );
      artifact = state.snapshotArtifactPath(
        installationId: record.installationId,
        ref: request.snapshot!,
      );
    } on FormatException catch (error) {
      throw MambaException(
        error.message,
        exitCode: PackProcessStatus.invalidInput.code,
      );
    } on StateError catch (error) {
      throw MambaException(
        error.message,
        exitCode: PackProcessStatus.failure.code,
      );
    }
    final modification = _lifecycleState.verify(record);
    final rollbackChanges = PackChangeSet.between(
      record.baseline,
      ArtifactBaseline.fromJson(snapshot.baseline),
    );
    final plan = PackPlan.create(
      operation: '${request.resourceType.name}s.rollback',
      context: _contextJson(request, context, configuration),
      source: {'pack': pack.key, 'snapshot': snapshot.ref},
      resources: [
        PackResourcePlan(
          type: request.resourceType.name,
          name: name,
          action: modification == ModificationStatus.unchanged
              ? 'rollback'
              : request.keepLocal.contains(name)
              ? 'keptLocal'
              : 'replaceLocalAndRollback',
          method: _recordMethod(record.kind),
          targets: record.validatedProfiles,
          previousSnapshot: previousRef,
          snapshot: snapshot.ref,
          localEdit: modification == ModificationStatus.unchanged
              ? null
              : modification.name,
          linkOnly: record.kind == ArtifactKind.skillLink,
          changedPaths: rollbackChanges,
        ),
      ],
    );
    if (modification != ModificationStatus.unchanged) {
      if (request.keepLocal.contains(name)) {
        return PackOperationResult(
          operation: '${request.resourceType.name}s.rollback',
          outcome: 'no-op',
          context: _contextJson(request, context, configuration),
          source: {'pack': pack.key, 'snapshot': snapshot.ref},
          resources: [_result(request, name, 'keptLocal')],
          dryRun: request.dryRun,
          plan: plan,
        );
      }
      if (!request.replaceLocal.contains(name)) {
        throw MambaException(
          'Rollback over local edits requires --replace-local $name.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    }
    if (snapshot.retentionClass != 'source') {
      throw MambaException(
        'Rollback selects ordinary source snapshots, not local-edit backup refs.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final evidenceSource = snapshot.sourceEvidence['source'];
    final origin = evidenceSource is Map<String, Object?>
        ? Map<String, Object?>.unmodifiable(evidenceSource)
        : snapshot.sourceEvidence;
    final historical = snapshot.sourceEvidence['installation'];
    final historicalRecord =
        record.kind == ArtifactKind.skillCanonical &&
            historical is Map<String, Object?>
        ? InstallationRecord.fromJson(historical)
        : null;
    if (historicalRecord != null &&
        (historicalRecord.installationId != record.installationId ||
            historicalRecord.location != record.location ||
            historicalRecord.nativeRoot != record.nativeRoot)) {
      throw MambaException(
        'Recorded canonical snapshot belongs to different installation authority.',
        exitCode: PackProcessStatus.recoveryRequired.code,
      );
    }
    final extras = origin['approvedExtraFolders'] is List
        ? (origin['approvedExtraFolders']! as List).whereType<String>().toSet()
        : <String>{};
    var sourcePath = artifact;
    if (record.kind == ArtifactKind.agentFile) {
      final files = _fileSystem
          .directory(artifact)
          .listSync(followLinks: false)
          .whereType<fslib.File>()
          .toList();
      if (files.length != 1) {
        throw MambaException(
          'Recorded Agent snapshot does not contain exactly one native file.',
          exitCode: PackProcessStatus.recoveryRequired.code,
        );
      }
      sourcePath = files.single.path;
    } else if (record.kind == ArtifactKind.skillLink) {
      final linkEvidence = _fileSystem.file(
        _fileSystem.path.join(artifact, 'link.json'),
      );
      final decoded = jsonDecode(linkEvidence.readAsStringSync());
      if (decoded is! List || decoded.length != 1) {
        throw MambaException(
          'Recorded link snapshot is invalid.',
          exitCode: PackProcessStatus.recoveryRequired.code,
        );
      }
      final target = (decoded.single as Map<String, Object?>)['target'];
      if (target is! String) {
        throw MambaException(
          'Recorded link snapshot has no target.',
          exitCode: PackProcessStatus.recoveryRequired.code,
        );
      }
      sourcePath = target;
    }
    final candidate = _PackCandidate(
      type: request.resourceType,
      name: record.name,
      path: sourcePath,
      profile: null,
      digest: record.baseline.digest,
      extraFolders: extras,
      origin: origin,
      historicalInstallation: historicalRecord,
    );
    await _confirmPlan(request, plan);
    return _publishPackMutation(request, context, pack, () async {
      if (!request.dryRun) {
        if (modification != ModificationStatus.unchanged) {
          _recordEditedSnapshot(context, record);
        }
        await _replaceRecord(
          request,
          context,
          _resourceForRecord(candidate, record),
          record,
          candidate,
        );
      }
      final resultingRef = request.dryRun
          ? snapshot.ref
          : _recordSnapshot(
              context,
              _lifecycleState.recordById(context, record.installationId),
            ).ref;
      final results = [
        _result(
          request,
          name,
          'rolledBack',
          previousSnapshot: previousRef,
          snapshot: resultingRef,
          linkOnly: record.kind == ArtifactKind.skillLink,
          changedPaths: rollbackChanges,
        ),
      ];
      if (!request.dryRun) {
        _persistPackOperation(
          context: context,
          plan: plan,
          results: results,
          outcome: 'completed',
          packKey: pack.key,
          type: request.resourceType,
          noSave: request.noSave,
        );
      }
      return PackOperationResult(
        operation: '${request.resourceType.name}s.rollback',
        outcome: request.dryRun ? 'preview' : 'completed',
        context: _contextJson(request, context, configuration),
        source: {'pack': pack.key, 'snapshot': snapshot.ref},
        resources: results,
        dryRun: request.dryRun,
        plan: plan,
      );
    });
  }

  Future<PackOperationResult> _cleanup(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    PackDefinition pack,
  ) async {
    final records = _packRecords(context, pack.key, request.resourceType)
        .where(
          (record) =>
              request.only.isEmpty || request.only.contains(record.name),
        )
        .toList();
    if (request.only.isNotEmpty &&
        request.only.any(
          (name) => records.every((record) => record.name != name),
        )) {
      throw MambaException(
        'Cleanup contains an unknown native name in this pack context.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final state = PackState(
      fileSystem: _fileSystem,
      stateDirectory: context.stateRoot(),
    );
    final snapshots = state.snapshots();
    final installationIds = records
        .map((record) => record.installationId)
        .toSet();
    final eligible = state.cleanup(
      retentionDays: configuration.cli.retention.snapshotDays,
      localEdits: request.localEdits,
      installationIds: installationIds,
      dryRun: true,
    );
    final warnings = <PackWarning>[
      if (request.localEdits)
        const PackWarning(
          id: 'local-edit-cleanup',
          message: 'Explicitly selected locally edited backups are unrecoverable after cleanup.',
        ),
    ];
    final plan = PackPlan.create(
      operation: '${request.resourceType.name}s.cleanup',
      context: _contextJson(request, context, configuration),
      source: {'pack': pack.key},
      resources: [
        for (final record in records)
          PackResourcePlan(
            type: request.resourceType.name,
            name: record.name,
            action: 'cleanup',
            method: _recordMethod(record.kind),
            targets: record.validatedProfiles,
            linkOnly: record.kind == ArtifactKind.skillLink,
          ),
      ],
      warnings: warnings,
      cleanupRefs: eligible,
    );
    if (!request.dryRun) await _confirmPlan(request, plan);
    return _publishPackMutation(request, context, pack, () async {
      final pruned = request.dryRun
          ? eligible
          : state.cleanup(
              retentionDays: configuration.cli.retention.snapshotDays,
              localEdits: request.localEdits,
              installationIds: installationIds,
            );
      final results = <PackResourceResult>[];
      for (final record in records) {
        final refs = pruned.where((ref) {
          return snapshots.any(
            (snapshot) =>
                snapshot.ref == ref &&
                snapshot.installationId == record.installationId,
          );
        }).toList();
        if (refs.isNotEmpty) {
          results.add(
            _result(request, record.name, 'removed', snapshot: refs.join(',')),
          );
        }
      }
      if (!request.dryRun) {
        _persistPackOperation(
          context: context,
          plan: plan,
          results: results,
          outcome: pruned.isEmpty ? 'no-op' : 'completed',
          packKey: pack.key,
          type: request.resourceType,
          noSave: request.noSave,
        );
      }
      return PackOperationResult(
        operation: '${request.resourceType.name}s.cleanup',
        outcome: request.dryRun
            ? 'preview'
            : pruned.isEmpty
            ? 'no-op'
            : 'completed',
        context: _contextJson(request, context, configuration),
        source: {'pack': pack.key, 'prunedSnapshotRefs': pruned},
        resources: results,
        warnings: warnings,
        dryRun: request.dryRun,
        plan: plan,
      );
    });
  }

  /// Reviews and applies one explicitly selected Pack Skill route change
  /// through the journaled cross-route transaction. The preview binds the
  /// complete managed group and destination; a non-interactive apply must
  /// replay its plan ID.
  Future<PackOperationResult> _migrate(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    PackDefinition pack,
  ) async {
    final name = request.only.single;
    final allRecords = _packRecords(context, pack.key, request.resourceType);
    final selected =
        allRecords
            .where(
              (record) => record.lifecycle == 'live' && record.name == name,
            )
            .toList()
          ..sort(
            (left, right) =>
                left.installationId.compareTo(right.installationId),
          );
    if (selected.isEmpty || selected.any((r) => r.installationRoute == null)) {
      throw MambaException(
        'migrate requires a managed Pack Skill with a recorded route: $name.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final method = SkillInstallMethod.values
        .where((value) => value.name == _methodName(request.method!))
        .firstOrNull;
    if (method == null) {
      throw MambaException(
        'migrate supports the canonical, copy, and source-link methods.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    if (request.target != null &&
        InstallationRouteTarget.values
            .where((value) => value.name == request.target)
            .isEmpty) {
      throw MambaException(
        'migrate requires a harness target, not ${request.target}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final acquired = await _acquire(
      pack,
      configuration,
      request: request,
      existing: selected,
    );
    final workspace = acquired.workspace;
    try {
      final catalog = _readSourceCatalog(workspace);
      final candidates = await _candidates(
        request,
        context,
        workspace,
        catalog,
        pack,
        acquired.release,
      );
      final candidate = candidates
          .where(
            (entry) =>
                entry.name == name && entry.type == PackResourceType.skill,
          )
          .firstOrNull;
      if (candidate == null) {
        throw MambaException(
          'The configured pack source no longer offers $name.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final admissionError = candidate.admissionError;
      if (admissionError != null) {
        throw MambaException(
          admissionError,
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final oldRoute = selected.first.installationRoute!;
      final targets =
          (request.target == null
                ? [for (final target in oldRoute.targets) target.name]
                : [request.target!])
            ..sort();
      if (method.name == _methodName(_recordMethod(selected.first.kind)) &&
          jsonEncode(targets) ==
              jsonEncode(
                [for (final target in oldRoute.targets) target.name]..sort(),
              )) {
        throw MambaException(
          'The requested migration does not change the installation route.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final migratePerHarness =
          oldRoute.promptTargets.isNotEmpty && !request.dropPromptTargets
          ? await _assessDerivedPrompts(candidate.path, oldRoute.promptTargets)
          : <String, DerivedPromptAssessment>{};
      if (!request.dropPromptTargets) {
        for (final harness in oldRoute.promptTargets) {
          final assessment = migratePerHarness[harness];
          if (assessment?.content == null) {
            throw MambaException(
              stalePromptTargetDiagnostic(name, harness, assessment),
              exitCode: PackProcessStatus.invalidInput.code,
            );
          }
        }
      }
      final desired = _installationUnit(
        context,
        candidate,
        method,
        targets,
        PackResourceType.skill,
        derivedContents: {
          for (final entry in migratePerHarness.entries)
            if (entry.value.content != null) entry.key: entry.value.content!,
        },
        promptTargets: request.dropPromptTargets
            ? const <String>[]
            : oldRoute.promptTargets,
      );
      const review = PackSkillMigrationReview();
      final plan = review.preview(
        packKey: pack.key,
        name: name,
        records: allRecords,
        desired: desired,
      );
      final results = [
        _result(
          request,
          name,
          'updated',
          changedPaths: [
            for (final resource in plan.resources) ...resource.changedPaths,
          ],
        ),
      ];
      if (request.dryRun) {
        return PackOperationResult(
          operation: '${request.resourceType.name}s.migrate',
          outcome: 'preview',
          context: plan.context,
          source: plan.source,
          resources: results,
          dryRun: true,
          plan: plan,
        );
      }
      if (request.interactive && !request.yes) {
        await _confirmPlan(request, plan);
      } else {
        review.requireReviewed(plan, request.reviewedPlan);
      }
      await RouteMigrationService(state: _lifecycleState)
          .migrate(context, expectedOldRecords: selected, desired: desired);
      _persistPackOperation(
        context: context,
        plan: plan,
        results: results,
        outcome: 'completed',
        packKey: pack.key,
        type: request.resourceType,
        noSave: request.noSave,
      );
      return PackOperationResult(
        operation: '${request.resourceType.name}s.migrate',
        outcome: 'completed',
        context: plan.context,
        source: plan.source,
        resources: results,
        plan: plan,
      );
    } finally {
      await workspace.close();
    }
  }

  Future<PackOperationResult> _remove(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    PackDefinition pack,
  ) async {
    final records = _packRecords(context, pack.key, request.resourceType)
        .where(
          (record) =>
              record.lifecycle == 'live' && request.only.contains(record.name),
        )
        .toList();
    final missing = request.only
        .where((name) => records.every((record) => record.name != name))
        .toList();
    if (missing.isNotEmpty) {
      throw MambaException(
        'Unknown managed native name(s): ${missing.join(', ')}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final plan = PackPlan.create(
      operation: '${request.resourceType.name}s.remove',
      context: _contextJson(request, context, configuration),
      source: {'pack': pack.key},
      resources: [
        for (final record in records)
          PackResourcePlan(
            type: request.resourceType.name,
            name: record.name,
            action: 'remove',
            method: _recordMethod(record.kind),
            targets: record.validatedProfiles,
            previousSnapshot: _currentSnapshotRef(context, record),
            linkOnly: record.kind == ArtifactKind.skillLink,
            changedPaths: PackChangeSet.between(record.baseline, null),
          ),
      ],
    );
    await _confirmPlan(request, plan);
    return _publishPackMutation(request, context, pack, () async {
      final results = <PackResourceResult>[];
      for (final record in records) {
        if (!request.dryRun) {
          await _removeRecord(request, context, record);
          PackState(
            fileSystem: _fileSystem,
            stateDirectory: context.stateRoot(),
          ).markInstallationNoncurrent(record.installationId);
        }
        results.add(
          _result(
            request,
            record.name,
            'removed',
            changedPaths: PackChangeSet.between(record.baseline, null),
          ),
        );
      }
      if (!request.dryRun) {
        _persistPackOperation(
          context: context,
          plan: plan,
          results: results,
          outcome: 'completed',
          packKey: pack.key,
          type: request.resourceType,
          noSave: request.noSave,
        );
      }
      return PackOperationResult(
        operation: '${request.resourceType.name}s.remove',
        outcome: request.dryRun ? 'preview' : 'completed',
        context: _contextJson(request, context, configuration),
        source: {'pack': pack.key},
        resources: results,
        dryRun: request.dryRun,
        plan: plan,
      );
    });
  }

  Future<void> _removeRecord(
    PackLifecycleRequest request,
    LifecycleContext context,
    InstallationRecord record,
  ) async {
    final resource = _resourceForExisting(record);
    if (record.kind == ArtifactKind.skillCanonical) {
      await _lifecycleState.removeCanonical(
        resource: resource,
        context: context,
        installationId: record.installationId,
      );
    } else {
      final modified =
          _lifecycleState.verify(record) != ModificationStatus.unchanged;
      if (modified) _recordEditedSnapshot(context, record);
      await _lifecycleState.remove(
        resource: resource,
        context: context,
        installationId: record.installationId,
        allowModified: modified,
      );
    }
  }

  InstallationRoute? _routeForRecord(
    LifecycleContext context,
    _PackCandidate candidate,
    InstallationRecord record,
  ) {
    if (candidate.type != PackResourceType.skill &&
        candidate.type != PackResourceType.prompt) {
      return null;
    }
    if (candidate.provenance == null) {
      return candidate.historicalInstallation?.installationRoute;
    }
    final method = switch (record.kind) {
      ArtifactKind.skillCanonical => SkillInstallMethod.canonical,
      ArtifactKind.skillLink => SkillInstallMethod.sourceLink,
      ArtifactKind.skillCopy => SkillInstallMethod.copy,
      _ => throw StateError('Not a Skill record.'),
    };
    final targets =
        record.installationRoute?.targets
            .map((target) => target.name)
            .toList() ??
        (record.validatedProfiles.isNotEmpty
            ? record.validatedProfiles
            : [record.nativeDestination]);
    return _installationUnit(
      context,
      candidate,
      method,
      targets,
      PackResourceType.skill,
      promptTargets:
          record.installationRoute?.promptTargets ?? const <String>[],
    ).installationRoute;
  }

  Future<void> _replaceRecord(
    PackLifecycleRequest request,
    LifecycleContext context,
    LifecycleResource resource,
    InstallationRecord record,
    _PackCandidate candidate,
  ) async {
    final derivedWrites = <DerivedPromptWrite>[];
    final oldRoute = record.installationRoute;
    if (oldRoute != null &&
        oldRoute.promptTargets.isNotEmpty &&
        record.derivedPrompts.isNotEmpty) {
      final perHarness = await _assessDerivedPrompts(
        candidate.path,
        oldRoute.promptTargets,
      );
      for (final prompt in record.derivedPrompts) {
        final harness = oldRoute.promptTargets
            .where(
              (candidate) => _fileSystem.path.equals(
                derivedPromptRoot(context, candidate),
                _fileSystem.path.dirname(prompt.path),
              ),
            )
            .firstOrNull;
        final assessment = harness == null ? null : perHarness[harness];
        final content = assessment?.content;
        if (content == null) {
          throw MambaException(
            stalePromptTargetDiagnostic(
              record.name,
              harness ?? _fileSystem.path.dirname(prompt.path),
              assessment,
            ),
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        derivedWrites.add((
          path: prompt.path,
          content: content,
          nativeRoot: _fileSystem.path.dirname(prompt.path),
        ));
      }
    }
    if (record.kind == ArtifactKind.skillCanonical) {
      await _lifecycleState.replaceCanonical(
        resource: resource,
        context: context,
        installationId: record.installationId,
        source: candidate.path,
        origin: candidate.origin,
        installationRoute: _routeForRecord(context, candidate, record),
        exposures: candidate.historicalInstallation?.exposures,
        knownConsumers: candidate.historicalInstallation?.knownConsumers,
        validatedProfiles: candidate.historicalInstallation?.validatedProfiles,
        allowModified:
            _lifecycleState.verify(record) != ModificationStatus.unchanged,
        derivedWrites: derivedWrites,
      );
    } else {
      await _lifecycleState.replace(
        resource: resource,
        context: context,
        installationId: record.installationId,
        source: candidate.path,
        origin: candidate.origin,
        installationRoute: _routeForRecord(context, candidate, record),
        allowModified:
            _lifecycleState.verify(record) != ModificationStatus.unchanged,
        derivedWrites: derivedWrites,
        allowedPaths: {
          for (final other in _packRecords(
            context,
            record.origin['packKey']! as String,
            request.resourceType,
          ))
            if (other.installationId != record.installationId &&
                other.lifecycle == 'live' &&
                other.name == record.name)
              other.location,
        },
      );
    }
  }

  InstallationUnitPlan _installationUnit(
    LifecycleContext context,
    _PackCandidate candidate,
    SkillInstallMethod? method,
    List<String> targets,
    PackResourceType type, {
    Map<String, String> derivedContents = const <String, String>{},
    List<String> promptTargets = const <String>[],
  }) {
    if (type == PackResourceType.agent) {
      final harness = _harness(candidate.profile!);
      final root = _agents.installRoot(context, harness);
      final location = _fileSystem.path.join(
        root,
        _agentSpec(harness).installationFileName(
          candidate.path,
          candidate.name,
          _fileSystem.path,
        ),
      );
      return InstallationUnitPlan(
        resourceType: InstallationResourceType.agent,
        resourceId: candidate.name,
        nativeName: candidate.name,
        profile: candidate.profile!.wireName,
        method: InstallationMethod.copy,
        status: InstallationUnitStatus.planned,
        installationIds: const [],
        entries: [
          InstallationEntryPlan(
            path: location,
            kind: InstallationEntryKind.copy,
            action: InstallationEntryAction.createCopy,
            target: harness.name,
            nativeRoot: root,
            nativeDestination: 'native',
            artifactKind: OwnedArtifactKind.agentFile,
          ),
        ],
        sourcePath: candidate.path,
        sourceDigest: candidate.digest,
        origin: candidate.origin,
      );
    }

    final selectedMethod = method!;
    final entries = <InstallationEntryPlan>[];
    if (selectedMethod == SkillInstallMethod.canonical) {
      final root = _fileSystem.path.normalize(context.sharedSkillsRoot());
      final canonical = _fileSystem.path.join(root, candidate.name);
      entries.add(
        InstallationEntryPlan(
          path: canonical,
          kind: InstallationEntryKind.content,
          action: InstallationEntryAction.createContent,
          target: targets
              .where(
                (target) =>
                    target != 'shared' &&
                    _fileSystem.path.equals(_skillRoot(context, target), root),
              )
              .firstOrNull,
          nativeRoot: root,
          nativeDestination: 'canonical',
          artifactKind: OwnedArtifactKind.skillCanonical,
        ),
      );
      for (final target in HarnessCatalog.instance.skillInstallationTargets.map(
        (id) => id.wireName,
      )) {
        if (!targets.contains(target)) continue;
        final exposureRoot = _skills.canonicalExposureRoot(context, target);
        entries.add(
          exposureRoot == null
              ? InstallationEntryPlan(
                  path: canonical,
                  kind: InstallationEntryKind.consumer,
                  action: InstallationEntryAction.recordConsumer,
                  target: target,
                )
              : InstallationEntryPlan(
                  path: _fileSystem.path.join(exposureRoot, candidate.name),
                  kind: InstallationEntryKind.link,
                  action: InstallationEntryAction.createLink,
                  target: target,
                  linkTarget: canonical,
                  nativeLinkKind: _nativeDirectoryLinkKind,
                  nativeRoot: exposureRoot,
                  nativeDestination: target,
                  artifactKind: OwnedArtifactKind.skillLink,
                ),
        );
      }
    } else {
      for (final target in targets) {
        final root = _fileSystem.path.normalize(_skillRoot(context, target));
        entries.add(
          InstallationEntryPlan(
            path: _fileSystem.path.join(root, candidate.name),
            kind: selectedMethod == SkillInstallMethod.copy
                ? InstallationEntryKind.copy
                : InstallationEntryKind.link,
            action: selectedMethod == SkillInstallMethod.copy
                ? InstallationEntryAction.createCopy
                : InstallationEntryAction.createLink,
            // Shared is a storage destination, not a compatibility profile.
            target: target == 'shared' ? null : target,
            linkTarget: selectedMethod == SkillInstallMethod.sourceLink
                ? candidate.originalPath ?? candidate.path
                : null,
            nativeLinkKind: selectedMethod == SkillInstallMethod.sourceLink
                ? _nativeDirectoryLinkKind
                : null,
            nativeRoot: root,
            nativeDestination: target == 'shared'
                ? 'shared'
                : context.scope == LifecycleScope.user
                ? HarnessCatalog.instance
                      .requireSkillInstallation(HarnessId.fromWire(target))
                      .userInstallationDestination!
                : HarnessCatalog.instance
                      .requireSkillInstallation(HarnessId.fromWire(target))
                      .projectInstallationDestination!,
            artifactKind: selectedMethod == SkillInstallMethod.copy
                ? OwnedArtifactKind.skillCopy
                : OwnedArtifactKind.skillLink,
          ),
        );
      }
    }
    for (final derived in derivedContents.entries) {
      final promptRoot = derivedPromptRoot(context, derived.key);
      entries.add(
        InstallationEntryPlan(
          path: _fileSystem.path.join(promptRoot, '${candidate.name}.md'),
          kind: InstallationEntryKind.template,
          action: InstallationEntryAction.createContent,
          nativeRoot: promptRoot,
          nativeDestination: derived.key,
          artifactKind: OwnedArtifactKind.promptTemplate,
          content: derived.value,
        ),
      );
    }
    return InstallationUnitPlan(
      resourceType: InstallationResourceType.skill,
      resourceId: candidate.name,
      nativeName: candidate.name,
      profile: null,
      method: switch (selectedMethod) {
        SkillInstallMethod.canonical => InstallationMethod.canonical,
        SkillInstallMethod.copy => InstallationMethod.copy,
        SkillInstallMethod.sourceLink => InstallationMethod.sourceLink,
      },
      status: InstallationUnitStatus.planned,
      installationIds: const [],
      entries: entries,
      sourcePath: selectedMethod == SkillInstallMethod.sourceLink
          ? candidate.originalPath ?? candidate.path
          : candidate.path,
      sourceDigest: candidate.digest,
      origin: candidate.origin,
      installationRoute: candidate.provenance == null
          ? null
          : InstallationRoute(
              source: candidate.provenance!,
              sourceKind: AcquisitionSourceKind.collection,
              sourceRelativePath: candidate.relativePath!,
              packKey: candidate.origin['packKey'] as String,
              scope: context.scope,
              targets: [
                for (final target in targets)
                  InstallationRouteTarget.values.byName(target),
              ],
              method: switch (selectedMethod) {
                SkillInstallMethod.canonical => InstallationMethod.canonical,
                SkillInstallMethod.copy => InstallationMethod.copy,
                SkillInstallMethod.sourceLink => InstallationMethod.sourceLink,
              },
              derivedArtifacts: candidate.derivedArtifacts,
              promptTargets: derivedContents.isNotEmpty
                  ? derivedContents.keys.toList()
                  : promptTargets,
            ),
    );
  }

  LifecycleResource _resourceFor(
    _PackCandidate candidate,
    SkillInstallMethod? method,
    InstallationUnitPlan unit,
  ) {
    if (candidate.type == PackResourceType.agent) {
      return _agents.installationResource(_harness(candidate.profile!));
    }
    return _skills.installationResource(
      targets: [
        for (final entry in unit.entries)
          if (entry.kind != InstallationEntryKind.template) ?entry.target,
      ],
      kind: switch (method!) {
        SkillInstallMethod.canonical => ArtifactKind.skillCanonical,
        SkillInstallMethod.copy => ArtifactKind.skillCopy,
        SkillInstallMethod.sourceLink => ArtifactKind.skillLink,
      },
      allowedExtraFolders: candidate.extraFolders,
    );
  }

  LifecycleResource _resourceForRecord(
    _PackCandidate candidate,
    InstallationRecord record,
  ) {
    if (record.kind == ArtifactKind.agentFile) {
      return _agents.installationResource(
        AgentHarness.values.firstWhere(
          (value) => value.name == record.nativeProfile,
        ),
      );
    }
    return _skills.installationResource(
      targets:
          candidate.historicalInstallation?.validatedProfiles ??
          record.validatedProfiles,
      kind: record.kind,
      allowedExtraFolders: candidate.extraFolders,
    );
  }

  LifecycleResource _resourceForExisting(InstallationRecord record) {
    if (record.kind == ArtifactKind.agentFile) {
      return _agents.installationResource(
        AgentHarness.values.firstWhere(
          (value) => value.name == record.nativeProfile,
        ),
      );
    }
    return _skills.installationResource(
      targets: record.validatedProfiles,
      kind: record.kind,
    );
  }

  Future<List<_PackValidationCandidate>> _validationCandidates(
    AcquisitionWorkspace workspace,
    PackDefinition pack,
    PackResourceType type, {
    NativeAgentProfile? agentProfile,
  }) async {
    final catalogPath = _fileSystem.path.join(
      workspace.selectedRoot,
      packConfigurationFileName,
    );
    final catalogType = skillEntityType(
      catalogPath,
      followLinks: false,
      fs: _fileSystem,
    );
    if (catalogType == FileSystemEntityType.link) {
      throw MambaException(
        'The publisher catalog must not be a linked source alias.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final catalog = catalogType == FileSystemEntityType.notFound
        ? null
        : _readSourceCatalog(workspace, type: type);
    final paths = switch (type) {
      PackResourceType.skill || PackResourceType.prompt => [
        for (final entry in catalog?.skills ?? const <SkillCatalogEntry>[])
          (entry.path, null),
      ],
      PackResourceType.agent => [
        for (final entry in catalog?.agents ?? const <AgentCatalogEntry>[])
          (entry.path, entry.profile),
      ],
      // MCP never reaches the native skill/agent validation pipeline; the
      // MCP admission gate handles it before candidate discovery.
      PackResourceType.mcp => throw StateError('MCP is handled by the gate.'),
      // Plugins never reach the native skill/agent validation pipeline.
      PackResourceType.plugin => throw StateError(
        'Plugins are handled by Plugin discovery.',
      ),
    };
    if (catalog?.declared == true) {
      return [
        for (final (relative, profile) in paths)
          _PackValidationCandidate(
            type: type,
            relativePath: relative,
            path: _validationSourcePath(workspace, relative),
            profile: profile,
          ),
      ];
    }
    if (_isSkillFamily(type)) {
      // A root-level discovery (`.`) also probes the conventional `skills/`
      // directory when the source root itself yields no Skill.
      final directories = pack.discovery.skillsDirectory == '.'
          ? const <String>['.', 'skills']
          : <String>[pack.discovery.skillsDirectory];
      for (var index = 0; index < directories.length; index++) {
        final relativeRoot = directories[index];
        final root = _validationSourcePath(workspace, relativeRoot);
        final rootType = skillEntityType(
          root,
          followLinks: false,
          fs: _fileSystem,
        );
        if (rootType == FileSystemEntityType.notFound) continue;
        if (rootType != FileSystemEntityType.directory) {
          if (index == 0) {
            throw MambaException(
              'Pack discovery root must be a real directory: '
              '${ValidationDiagnostics.escape(relativeRoot)}.',
              exitCode: PackProcessStatus.invalidInput.code,
            );
          }
          continue;
        }
        // A discovery root inside a Plugin boundary holds Plugin internals,
        // never standalone Skills.
        if (insidePluginBoundary(
          sourceRoot: workspace.selectedRoot,
          relativePath: relativeRoot,
          fileSystem: _fileSystem,
        )) {
          continue;
        }
        final offerings = await discoverSkillSource(
          root: root,
          relativeRoot: relativeRoot,
          refuseLinkedEntries: true,
          subject: 'Pack',
          budgetExitCode: PackProcessStatus.invalidInput.code,
          linkExitCode: PackProcessStatus.invalidInput.code,
          fileSystem: _fileSystem,
        );
        if (offerings.isEmpty) continue;
        return [
          for (final offering in offerings)
            _PackValidationCandidate(
              type: type,
              relativePath: offering.path,
              path: _validationSourcePath(workspace, offering.path),
              profile: null,
              discoveryRoot: offering.discoveryRoot,
              discoveryGroup: offering.discoveryGroup,
            ),
        ];
      }
      return const [];
    }
    final relativeRoot = pack.discovery.agentsDirectory;
    final root = _validationSourcePath(workspace, relativeRoot);
    final rootType = skillEntityType(root, followLinks: false, fs: _fileSystem);
    if (rootType == FileSystemEntityType.notFound) return const [];
    if (rootType != FileSystemEntityType.directory) {
      throw MambaException(
        'Pack discovery root must be a real directory: '
        '${ValidationDiagnostics.escape(relativeRoot)}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    // An Agent discovery root inside a Plugin boundary holds Plugin
    // internals, never standalone Agents.
    if (insidePluginBoundary(
      sourceRoot: workspace.selectedRoot,
      relativePath: relativeRoot,
      fileSystem: _fileSystem,
    )) {
      return const [];
    }
    final result = <_PackValidationCandidate>[];
    var entries = 0;
    Future<void> visit(
      fslib.Directory directory,
      String relative,
      int depth,
    ) async {
      if (depth > 16) {
        throw MambaException(
          'Pack discovery exceeds its depth-16 budget.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final children = <fslib.FileSystemEntity>[];
      await for (final child in directory.list(followLinks: false)) {
        if (++entries > 20000) {
          throw MambaException(
            'Pack discovery exceeds its 20,000-entry budget.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        children.add(child);
      }
      children.sort((left, right) => left.path.compareTo(right.path));
      for (final child in children) {
        final childRelative = p.posix.join(
          relative,
          _fileSystem.path.basename(child.path),
        );
        final childType = skillEntityType(
          child.path,
          followLinks: false,
          fs: _fileSystem,
        );
        if (childType == FileSystemEntityType.link) {
          throw MambaException(
            'Pack discovery refuses linked source entries: '
            '${ValidationDiagnostics.escape(childRelative)}.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        if (childType == FileSystemEntityType.directory) {
          // A Plugin marker is a package boundary: never descend into it.
          if (hasPluginMarker(child.path, fileSystem: _fileSystem)) continue;
          await visit(child as fslib.Directory, childRelative, depth + 1);
        } else if (childType == FileSystemEntityType.file &&
            const {
              '.md',
              '.toml',
            }.contains(_fileSystem.path.extension(child.path))) {
          result.add(
            _PackValidationCandidate(
              type: type,
              relativePath: childRelative,
              path: child.path,
              profile: agentProfile,
            ),
          );
          if (result.length > 1000) {
            throw MambaException(
              'Pack discovery exceeds its 1,000-resource budget.',
              exitCode: PackProcessStatus.invalidInput.code,
            );
          }
        }
      }
    }

    await visit(_fileSystem.directory(root), relativeRoot, 0);
    return result;
  }

  String _validationSourcePath(
    AcquisitionWorkspace workspace,
    String relative,
  ) {
    if (relative == '.') return workspace.selectedRoot;
    final path = _catalogPath(workspace, relative);
    var current = workspace.selectedRoot;
    if (relative != '.') {
      for (final segment in p.posix.split(relative)) {
        current = _fileSystem.path.join(current, segment);
        if (skillEntityType(current, followLinks: false, fs: _fileSystem) ==
            FileSystemEntityType.link) {
          throw MambaException(
            'Pack source paths must not contain linked aliases: '
            '${ValidationDiagnostics.escape(relative)}.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
      }
    }
    return path;
  }

  _InspectedPackResource _inspectPackResource(
    _PackValidationCandidate candidate,
    PackDefinition pack,
  ) {
    String? name;
    final failures = <String>[];
    final warnings = <String>[];
    try {
      if (_isSkillFamily(candidate.type)) {
        name = readDeclaredSkillName(candidate.path, fs: _fileSystem);
        final approvedExtraFolders = pack.resources.skills.overrides
            .where((override) => override.name == name)
            .expand((override) => override.extraFolders)
            .toSet();
        _admission.inspect(
          candidate.path,
          approvedExtraFolders: approvedExtraFolders,
        );
        final report = validateSkill(candidate.path, fs: _fileSystem);
        for (final diagnostic in report.diagnostics) {
          final label =
              'native: ${_validationDiagnosticLabel(diagnostic.code, diagnostic.field)}';
          if (diagnostic.severity == DiagnosticSeverity.error) {
            failures.add(label);
          } else {
            warnings.add(label);
          }
        }
      } else if (candidate.profile == null) {
        failures.add(
          'eligibility: NATIVE_PROFILE_REQUIRED: discovered Agents require an '
          'explicit catalog profile (claude, codex, pi-common, or '
          'antigravity); no profile was inferred',
        );
      } else {
        final report = inspectNativeAgent(
          AgentInspectionInput(
            nativeFile: candidate.path,
            harness: _harness(candidate.profile!),
          ),
          operation: AgentOperation.validate,
          fileSystem: _fileSystem,
        );
        final identity = report.identity['name'];
        if (identity is Map<String, Object?>) {
          name = identity['resolved'] as String?;
        }
        if (name == null) {
          failures.add('native: NATIVE_NAME_UNRESOLVED');
        }
        for (final diagnostic in report.diagnostics) {
          final label =
              'native: ${_validationDiagnosticLabel(diagnostic.code, diagnostic.field)}';
          if (diagnostic.severity == AgentDiagnosticSeverity.error) {
            failures.add(label);
          } else {
            warnings.add(label);
          }
        }
      }
    } on MambaException catch (error) {
      failures.add(
        _isSkillFamily(candidate.type)
            ? 'eligibility: SKILL_SOURCE_REJECTED (source): the Skill root, '
                  'marker, name, or tree was not admitted '
                  '(status ${error.exitCode})'
            : 'eligibility: NATIVE_INSPECTION_INCOMPLETE: validation could '
                  'not complete safely (status ${error.exitCode})',
      );
    }
    return _InspectedPackResource(
      candidate: candidate,
      name: name,
      failures: failures,
      warnings: warnings,
    );
  }

  String _validationDiagnosticLabel(String code, String? field) => field == null
      ? ValidationDiagnostics.escape(code)
      : '${ValidationDiagnostics.escape(code)} '
            '(${ValidationDiagnostics.escape(field)})';

  void _requireUniqueValidationNames(
    List<_InspectedPackResource> resources,
    PackDefinition pack,
  ) {
    final names = <String, List<_InspectedPackResource>>{};
    for (final resource in resources) {
      if (resource.name != null) {
        names.putIfAbsent(resource.name!, () => []).add(resource);
      }
    }
    final duplicates = names.entries
        .where(
          (entry) =>
              entry.value.length > 1 &&
              entry.value
                      .map((resource) => resource.candidate.type)
                      .toSet()
                      .length !=
                  entry.value.length,
        )
        .map((entry) => entry.key)
        .toList();
    if (duplicates.isNotEmpty) {
      throw MambaException(
        'Duplicate native name(s) in pack ${pack.key}: '
        '${duplicates.map(ValidationDiagnostics.escape).join(', ')}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
  }

  List<_InspectedPackResource> _selectValidatedResources(
    PackLifecycleRequest request,
    PackDefinition pack,
    List<_InspectedPackResource> resources,
  ) {
    if (request.only.isNotEmpty) {
      final unknown = request.only
          .where((name) => resources.every((resource) => resource.name != name))
          .toList();
      if (unknown.isNotEmpty) {
        throw MambaException(
          'Unknown native name(s) in pack ${pack.key}: '
          '${unknown.map(ValidationDiagnostics.escape).join(', ')}.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final ambiguous = request.only.where((name) {
        final matches = resources
            .where((resource) => resource.name == name)
            .toList();
        return matches.length > 1;
      }).toList();
      if (ambiguous.isNotEmpty) {
        throw MambaException(
          'Ambiguous native name(s) across selected types: '
          '${ambiguous.map(ValidationDiagnostics.escape).join(', ')}; '
          'select one --type.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      return resources
          .where(
            (resource) =>
                resource.name == null || request.only.contains(resource.name),
          )
          .toList();
    }
    return resources.where((resource) {
      final name = resource.name;
      if (name == null) return true;
      final rules = _isSkillFamily(resource.candidate.type)
          ? pack.resources.skills
          : pack.resources.agents;
      return !rules.exclusions.contains(name);
    }).toList();
  }

  Future<List<_PackCandidate>> _candidates(
    PackLifecycleRequest request,
    LifecycleContext context,
    AcquisitionWorkspace workspace,
    SourceCatalog? catalog,
    PackDefinition pack,
    _ReleaseEvidence? release, {
    Map<String, Set<String>> reusableFolders = const <String, Set<String>>{},
    List<StagedSkill>? stagedSkills,
    List<PackWarning>? warnings,
  }) async {
    final discovered = catalog == null
        ? await _validationCandidates(
            workspace,
            pack,
            request.resourceType,
            agentProfile: _targetAgentProfile(request.target),
          )
        : const <_PackValidationCandidate>[];
    final paths = request.promptSelection
        ? [
            for (final candidate in await _discovery.scopeCandidates(
              workspace,
              pack,
              catalog,
            ))
              if (candidate.promptCandidate)
                (
                  candidate.id,
                  null,
                  candidate.discoveryRoot,
                  candidate.discoveryGroup,
                ),
          ]
        : catalog != null
        ? request.resourceType == PackResourceType.skill
              ? catalog.skills
                    .map(
                      (entry) =>
                          (entry.path, null, null as String?, null as String?),
                    )
                    .toList()
              : catalog.agents
                    .map(
                      (entry) => (
                        entry.path,
                        entry.profile,
                        null as String?,
                        null as String?,
                      ),
                    )
                    .toList()
        : [
            for (final candidate in discovered)
              (
                candidate.relativePath,
                candidate.profile ??
                    (request.resourceType == PackResourceType.agent
                        ? _targetAgentProfile(request.target)
                        : null),
                candidate.discoveryRoot,
                candidate.discoveryGroup,
              ),
          ];
    final folderApprovals = _folderApprovals(request.allowFolder);
    final rules = request.resourceType == PackResourceType.skill
        ? pack.resources.skills
        : pack.resources.agents;
    final requestedFolders = <String, Set<String>>{
      for (final override in rules.overrides)
        override.name: override.extraFolders.toSet(),
    };
    final result = <_PackCandidate>[];
    final names = <String, String>{};
    for (final (relative, profile, discoveryRoot, discoveryGroup) in paths) {
      final path = _catalogPath(workspace, relative);
      final String name;
      var extraFolders = <String>{};
      var candidatePath = path;
      StagedSkill? staged;
      String? admissionError;
      if (request.resourceType == PackResourceType.skill) {
        final entityType = skillEntityType(
          path,
          followLinks: false,
          fs: _fileSystem,
        );
        if (entityType == FileSystemEntityType.file) {
          // A standalone template is never installable. The Prompt gates
          // refuse the whole selection before any installation effect, so the
          // candidate only carries the identity of the refused source.
          name = _fileSystem.path.basenameWithoutExtension(path);
        } else {
          if (stagedSkills != null) {
            staged = await SkillRootMarkdownMigration(fileSystem: _fileSystem)
                .stage(
                  path,
                  // The staged output keeps the name of the reviewed source,
                  // so its Prompt view agrees with the view of the source.
                  directoryName: _fileSystem.path.basename(path),
                );
            stagedSkills.add(staged);
            candidatePath = staged.path;
          }
          name = readDeclaredSkillName(candidatePath, fs: _fileSystem);
          extraFolders = {...?folderApprovals[name], ...?reusableFolders[name]};
          extraFolders = await _promptExtraFolders(
            request,
            candidatePath,
            name,
            extraFolders,
            requestedFolders: requestedFolders[name] ?? const <String>{},
          );
          try {
            _admission.inspect(
              candidatePath,
              approvedExtraFolders: extraFolders,
            );
          } on MambaException catch (error) {
            admissionError = error.message;
          }
        }
        if (staged != null && staged.movedMarkdown.isNotEmpty) {
          warnings?.add(
            PackWarning(
              id: 'root-markdown-migrated-$name',
              message:
                  '$name: moved root Markdown documents into references/ in staged content (${staged.movedMarkdown.length}): ${staged.movedMarkdown.join(', ')}; SKILL.md references ${staged.rewritten ? 'were' : 'were not'} rewritten. Make a PR or consult the pack maker about adopting standard support directories.',
            ),
          );
        }
        if (staged != null && staged.movedImages.isNotEmpty) {
          warnings?.add(
            PackWarning(
              id: 'root-images-migrated-$name',
              message:
                  '$name: moved root images into assets/ in staged content (${staged.movedImages.length}): ${staged.movedImages.join(', ')}; SKILL.md references ${staged.rewritten ? 'were' : 'were not'} rewritten. Make a PR or consult the pack maker about adopting standard support directories.',
            ),
          );
        }
      } else {
        if (profile == null) {
          throw MambaException(
            'Catalog-less Agent discovery cannot infer a native profile for $relative; pass --target to select claude, codex, pi, or antigravity, or add an explicit publisher catalog entry with profile = "claude", "codex", "pi-common", or "antigravity".',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        final resource = _agents.installationResource(_harness(profile));
        name = (await resource.inspect(path, context)).name;
      }
      final previous = names[name];
      if (previous != null) {
        throw MambaException(
          'Duplicate native name $name in pack ${pack.key}: $previous and $relative.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      names[name] = relative;
      final digest = _lifecycleState.contentDigest(
        candidatePath,
        request.resourceType == PackResourceType.skill
            ? ArtifactKind.skillCopy
            : ArtifactKind.agentFile,
      );
      final origin = <String, Object?>{
        'status': 'evidenced',
        'schemaVersion': 1,
        'packKey': pack.key,
        'resourceType': request.resourceType.name,
        'resourceName': name,
        'catalogPath': relative,
        if (extraFolders.isNotEmpty)
          'approvedExtraFolders': extraFolders.toList()..sort(),
        'source': workspace.provenance.toJson(),
        'track': _trackJson(pack.update.track),
        if (release != null) ...release.toEvidenceJson(),
        'contentDigest': digest,
        if (profile != null) 'profile': profile.wireName,
      };
      result.add(
        _PackCandidate(
          type: request.resourceType,
          name: name,
          path: candidatePath,
          originalPath: path,
          profile: profile,
          digest: digest,
          migrated: staged?.migrated ?? false,
          provenance: workspace.provenance,
          relativePath: relative,
          derivedArtifacts: [
            for (final output in [
              ...?staged?.movedMarkdown,
              ...?staged?.movedImages,
            ])
              ManagedDerivedArtifact(
                operation: DerivedArtifactOperation.moveRootFile,
                sourcePath: output.split('/').last,
                outputPath: output,
              ),
            if (staged?.rewritten == true)
              ManagedDerivedArtifact(
                operation: DerivedArtifactOperation.rewriteMarker,
                sourcePath: 'SKILL.md',
                outputPath: 'SKILL.md',
              ),
          ],
          extraFolders: extraFolders,
          origin: origin,
          admissionError: admissionError,
          discoveryRoot: discoveryRoot,
          discoveryGroup: discoveryGroup,
        ),
      );
    }
    result.sort(_compareCandidates);
    return result;
  }

  List<_PackCandidate> _selectCandidates(
    PackLifecycleRequest request,
    PackDefinition pack,
    List<_PackCandidate> candidates,
    List<InstallationRecord> existing,
    Map<String, bool> selectionDecisions,
  ) {
    final rules = request.resourceType == PackResourceType.skill
        ? pack.resources.skills
        : pack.resources.agents;
    if (request.only.isNotEmpty) {
      final known = <String>{
        ...candidates.map((candidate) => candidate.name),
        ...existing.map((record) => record.name),
      };
      final unknown = request.only
          .where((name) => !known.contains(name))
          .toList();
      if (unknown.isNotEmpty) {
        throw MambaException(
          'Unknown native name(s) in pack ${pack.key}: ${unknown.join(', ')}.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      return candidates
          .where((candidate) => request.only.contains(candidate.name))
          .toList();
    }
    return candidates.where((candidate) {
      if (rules.exclusions.contains(candidate.name) ||
          selectionDecisions[candidate.name] == false) {
        return false;
      }
      if (selectionDecisions[candidate.name] == true) return true;
      if (request.operation == PackOperation.update &&
          existing.every((record) => record.name != candidate.name)) {
        return true;
      }
      return true;
    }).toList();
  }

  Map<String, Set<String>> _reusableFolderApprovals(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    List<InstallationRecord> records,
    PackDefinition pack,
    AcquisitionProvenance provenance,
  ) {
    final approvals =
        PackState(
          fileSystem: _fileSystem,
          stateDirectory: context.stateRoot(),
        ).read().approvals.where((approval) {
          return approval['packKey'] == pack.key &&
              approval['resourceType'] == request.resourceType.name &&
              approval['scope'] == context.scope.name &&
              approval['sourceRequested'] == provenance.requestedLocator &&
              approval['sourceResolved'] == provenance.resolvedLocator;
        }).toList();
    final result = <String, Set<String>>{};
    for (final approval in approvals) {
      final name = approval['resourceName'];
      final folder = approval['folder'];
      if (name is! String || folder is! String) continue;
      final matchingRecords = records
          .where((record) => record.name == name)
          .toList();
      final requestedTargets = request.target != null
          ? <String>{request.target!}
          : pack.install.targets.isNotEmpty
          ? pack.install.targets.toSet()
          : configuration.cli.install.targets.toSet();
      final destinationMatches = matchingRecords.isEmpty
          ? requestedTargets.contains(approval['destination']) ||
                (requestedTargets.contains('codex') &&
                    const {
                      'shared',
                      'canonical',
                    }.contains(approval['destination']))
          : matchingRecords.any(
              (record) => record.nativeDestination == approval['destination'],
            );
      if (!destinationMatches) continue;
      result.putIfAbsent(name, () => <String>{}).add(folder);
    }
    return result;
  }

  Future<({List<_PackCandidate> selected, List<_PackCandidate> declined})>
  _reviewCandidateGroups(List<_PackCandidate> candidates) async {
    final grouped = candidates.any(
      (candidate) => candidate.discoveryGroup != null,
    );
    if (!grouped) return (selected: candidates, declined: <_PackCandidate>[]);
    final groups = <String, List<_PackCandidate>>{};
    for (final candidate in candidates) {
      if (candidate.discoveryGroup == null) continue;
      groups
          .putIfAbsent(_groupKey(candidate), () => <_PackCandidate>[])
          .add(candidate);
    }
    final selected = <_PackCandidate>[
      for (final candidate in candidates)
        if (candidate.discoveryGroup == null) candidate,
    ];
    final declined = <_PackCandidate>[];
    for (final entry in groups.entries) {
      final offerings = entry.value;
      final group = offerings.first.discoveryGroup!;
      final indices = await _promptMultiChoice('Select resources: $group', [
        for (final candidate in offerings) candidate.name,
      ]);
      if (indices == null) {
        throw MambaException(
          'Resource selection was cancelled; no pack or installation state was published.',
          exitCode: PackProcessStatus.cancelled.code,
        );
      }
      if (indices.isEmpty) {
        declined.add(offerings.first);
      } else {
        selected.addAll([for (final index in indices) offerings[index]]);
      }
    }
    selected.sort(_compareCandidates);
    return (selected: selected, declined: declined);
  }

  Set<String> _declinedGroups(
    LifecycleContext context,
    String packKey,
    PackResourceType type,
  ) {
    return {
      for (final selection in PackState(
        fileSystem: _fileSystem,
        stateDirectory: context.stateRoot(),
      ).read().selections)
        if (selection['packKey'] == packKey &&
            selection['resourceType'] == type.name &&
            selection['scope'] == context.scope.name &&
            selection['membership'] == 'group' &&
            selection['selected'] == false &&
            selection['resourceName'] is String)
          selection['resourceName']! as String,
    };
  }

  void _recordGroupDecline(
    LifecycleContext context,
    String packKey,
    _PackCandidate candidate,
  ) {
    PackState(
      fileSystem: _fileSystem,
      stateDirectory: context.stateRoot(),
    ).recordSelections([
      {
        'packKey': packKey,
        'resourceType': candidate.type.name,
        'resourceName': _groupKey(candidate),
        'scope': context.scope.name,
        'selected': false,
        'reason': 'declined',
        'excluded': true,
        'membership': 'group',
        'discoveryRoot': candidate.discoveryRoot,
        'group': candidate.discoveryGroup,
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
      },
    ]);
  }

  Map<String, bool> _selectionDecisions(
    LifecycleContext context,
    String packKey,
    PackResourceType type,
  ) {
    final result = <String, bool>{};
    for (final selection in PackState(
      fileSystem: _fileSystem,
      stateDirectory: context.stateRoot(),
    ).read().selections) {
      if (selection['packKey'] != packKey ||
          selection['resourceType'] != type.name ||
          selection['scope'] != context.scope.name ||
          selection['resourceName'] is! String) {
        continue;
      }
      final name = selection['resourceName']! as String;
      if (selection['excluded'] == true ||
          (selection['reason'] == 'declined' &&
              selection['selected'] == false)) {
        result[name] = false;
      } else if (selection['selected'] == true) {
        result[name] = true;
      }
    }
    return result;
  }

  void _recordSelectionChoice(
    LifecycleContext context,
    String packKey,
    PackResourceType type,
    String name, {
    required bool selected,
    required String reason,
  }) {
    PackState(
      fileSystem: _fileSystem,
      stateDirectory: context.stateRoot(),
    ).recordSelections([
      {
        'packKey': packKey,
        'resourceType': type.name,
        'resourceName': name,
        'scope': context.scope.name,
        'selected': selected,
        'reason': reason,
        'excluded': !selected,
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
      },
    ]);
  }

  List<InstallationRecord> _targetedRecords(
    PackLifecycleRequest request,
    Iterable<InstallationRecord> records,
  ) {
    final target = request.target;
    if (target == null) return records.toList();
    return records.where((record) {
      return record.validatedProfiles.contains(target) ||
          record.nativeDestination == target ||
          target == 'codex' && record.nativeDestination == 'shared';
    }).toList();
  }

  List<InstallationRecord> _packRecords(
    LifecycleContext context,
    String packKey,
    PackResourceType type,
  ) => _lifecycleState
      .records(context)
      .where(
        (record) =>
            record.origin['packKey'] == packKey &&
            record.origin['resourceType'] == _recordTypeOf(type).name,
      )
      .toList();

  /// Applies the Prompt gates of the selected candidates.
  ///
  /// A supported skill-backed Prompt is published through the native Skill
  /// installation. The Prompt selection is validated as a whole before any
  /// installation effect, and the original source and the staged output are
  /// both inspected, so the pack admission and migration cannot disguise an
  /// invalid Prompt.
  Future<void> _requirePromptViews(
    PackLifecycleRequest request,
    List<_PackCandidate> selected,
    PackDefinition pack,
    PackConfiguration configuration,
    List<InstallationRecord> existing,
  ) async {
    if (selected.isEmpty) return;
    final skillCandidates = selected
        .where((candidate) => _isSkillFamily(candidate.type))
        .toList();
    if (skillCandidates.isEmpty) return;
    for (final candidate in skillCandidates) {
      final records = existing.where((record) => record.name == candidate.name);
      final route =
          request.operation == PackOperation.update && records.length == 1
          ? records.single.installationRoute
          : null;
      final requestedTargets = route == null
          ? _requestedTargets(request, pack, configuration)
          : route.targets.map((target) => target.name).toList();
      if (request.promptSelection) {
        _promptService.requireSupportedTargets(requestedTargets);
        if (requestedTargets.isEmpty) {
          throw MambaException(
            'The prompt selection requires an explicit claude or codex '
            '--target/configuration choice; the selection is refused before any '
            'installation effect.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
      }
      final targets = requestedTargets.isEmpty
          ? const <String>['claude', 'codex']
          : requestedTargets;
      final view = await _promptService.inspect(
        candidate.originalPath ?? candidate.path,
        candidate.path,
        name: candidate.name,
      );
      if (request.promptSelection) {
        _promptService.requireSupportedSelection(
          selected: [view],
          targets: targets,
        );
      } else {
        _promptService.requireNoInvalidPromptFallback(
          candidate: view,
          targets: targets,
        );
      }
    }
  }

  /// The requested installation targets of a request.
  ///
  /// The request target wins over the pack targets, and the pack targets win
  /// over the configured targets. The resolution never asks: an interactive
  /// installation asks for its target later.
  List<String> _requestedTargets(
    PackLifecycleRequest request,
    PackDefinition pack,
    PackConfiguration configuration,
  ) {
    final targets = request.target != null
        ? <String>[request.target!]
        : pack.install.targets.isNotEmpty
        ? pack.install.targets
        : configuration.cli.install.targets;
    return List<String>.unmodifiable(targets.toSet());
  }

  /// The installation targets of a validation request.
  ///
  /// The validation never installs and never prompts: the targets come from
  /// the request, the pack or the configuration.
  List<String> _validationTargets(
    PackLifecycleRequest request,
    PackDefinition pack,
    PackConfiguration configuration,
  ) {
    final targets = _requestedTargets(request, pack, configuration);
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
    return targets;
  }

  /// The Skill targets a pack installation may name, catalog-driven.
  List<String> _skillTargetChoices() => <String>[
    ..._skillHarnessTargetChoices(),
    'shared',
  ];

  /// The harness Skill targets a pack installation may name.
  List<String> _skillHarnessTargetChoices() => <String>[
    for (final id in HarnessCatalog.instance.skillInstallationTargets)
      id.wireName,
  ];

  /// The record type that owns the resources of one pack type.
  ///
  /// A supported skill-backed Prompt is published through the native Skill
  /// installation, so it keeps the Skill ownership record.
  PackResourceType _recordTypeOf(PackResourceType type) =>
      type == PackResourceType.prompt ? PackResourceType.skill : type;

  /// Whether the type is published through the native Skill pipeline.
  bool _isSkillFamily(PackResourceType type) =>
      type == PackResourceType.skill || type == PackResourceType.prompt;

  Future<_AcquiredSource> _acquire(
    PackDefinition pack,
    PackConfiguration configuration, {
    required PackLifecycleRequest request,
    List<InstallationRecord> existing = const <InstallationRecord>[],
  }) async {
    final source = pack.source;
    final track = pack.update.track;
    var locator = switch (source) {
      LocalPackSource local => local.path,
      GitHubPackSource github => 'https://${github.host}/${github.repository}',
      GitPackSource git => git.url,
      DownloadPackSource download => download.url,
    };
    var ref = switch (track) {
      BranchTrack branch => branch.name,
      TagTrack tag => tag.name,
      CommitTrack commit => commit.commit,
      _ => null,
    };
    _ReleaseEvidence? release;
    if (track is ReleaseTrack) {
      if (source is! GitHubPackSource) {
        throw MambaException(
          'Release tracks require a GitHub repository source.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final current = existing.isEmpty
          ? null
          : switch (existing.first.origin['release']) {
              final Map<String, Object?> value =>
                release_policy.ReleaseCandidate(
                  literalTag: value['literalTag']! as String,
                  id: value['id']?.toString(),
                  isDraft: value['draft'] == true,
                  isPrerelease: value['prerelease'] == true,
                ),
              _ => null,
            };
      final requestedBump = request.bump ?? pack.update.bump?.name;
      if (request.release == null && current != null && requestedBump == null) {
        if (!request.interactive || request.yes) {
          throw MambaException(
            'A release update requires --bump or a saved update.bump policy; '
            'no implicit latest or major bump is assumed.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
      }
      final bump = requestedBump ?? await _promptReleaseBump(request);
      try {
        final resolution = await _releases.resolve(
          source: source,
          track: track,
          policy: release_policy.ReleasePolicy(
            bump: switch (bump) {
              'patch' => release_policy.ReleaseBump.patch,
              'minor' => release_policy.ReleaseBump.minor,
              'major' => release_policy.ReleaseBump.major,
              null => release_policy.ReleaseBump.major,
              final value => throw MambaException(
                'Unsupported release bump: $value.',
                exitCode: PackProcessStatus.invalidInput.code,
              ),
            },
            includePrerelease:
                request.includePrerelease || pack.update.includePrerelease,
          ),
          current: current,
          exactTag: request.release,
        );
        release = _ReleaseEvidence.fromResolution(resolution);
        switch (resolution.acquisition) {
          case GithubArchiveAcquisition archive:
            locator = archive.repositoryUri.toString();
            ref = archive.commit ?? archive.gitRef;
          case GithubAttachmentAcquisition attachment:
            locator = attachment.downloadUri.toString();
            ref = null;
            await _requireAttachmentIdentity(
              request,
              existing,
              attachment,
              resolution.release,
            );
        }
      } on GithubReleaseResolverException catch (error) {
        throw MambaException(
          error.message,
          exitCode: PackProcessStatus.invalidInput.code,
        );
      } on release_policy.ReleaseSelectionException catch (error) {
        throw MambaException(
          error.message,
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    }
    final workspace = await _acquirer.acquire(
      AcquisitionRequest(
        locator: locator,
        cwd: _fileSystem.path.dirname(configuration.configPath),
        resourceType: CatalogResourceType.skill,
        sourceKind: AcquisitionSourceKind.collection,
        ref: ref,
        subpath: source.subpath,
      ),
    );
    final expectedDigest = release?.attachmentDigest;
    final actualDigest = workspace.provenance.downloadDigest;
    if (expectedDigest != null &&
        actualDigest != null &&
        expectedDigest != 'sha256:$actualDigest') {
      await workspace.close();
      throw MambaException(
        'Downloaded attachment bytes do not match the provider digest.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    return _AcquiredSource(workspace, release);
  }

  static const _nativeSkillFolders = <String>{
    'references',
    'scripts',
    'assets',
    'agents',
  };

  Future<Set<String>> _promptExtraFolders(
    PackLifecycleRequest request,
    String path,
    String name,
    Set<String> approved, {
    Set<String> requestedFolders = const <String>{},
  }) async {
    if (!request.interactive || request.yes) return approved;
    final result = {...approved};
    final actual = <String>{
      for (final entity in listSkillDirectory(path, fs: _fileSystem))
        if (skillEntityType(entity.path, followLinks: false, fs: _fileSystem) ==
            FileSystemEntityType.directory)
          _fileSystem.path.basename(entity.path),
    };
    final folders = {...actual, ...requestedFolders}.toList()..sort();
    for (final folder in folders) {
      if (folder == 'SKILL.md' ||
          _nativeSkillFolders.contains(folder) ||
          result.contains(folder) ||
          !actual.contains(folder)) {
        continue;
      }
      final requested = requestedFolders.contains(folder);
      if (await _promptYesNo(
        requested
            ? 'Skill $name requests extra root folder $folder. Allow it?'
            : 'Skill $name has unexpected root folder $folder. Allow it?',
      )) {
        result.add(folder);
      }
    }
    return result;
  }

  Future<List<String>> _offerPromptTargets(
    String label,
    List<String> harnesses,
  ) async {
    if (harnesses.length == 1) {
      return await _promptYesNo('$label on ${harnesses.single}?')
          ? harnesses
          : const <String>[];
    }
    final picked = await _promptMultiChoice(
      '$label; select harnesses:',
      harnesses,
    );
    return picked == null
        ? const <String>[]
        : [for (final index in picked) harnesses[index]];
  }

  Future<bool> _promptYesNo(String label) async {
    final injected = prompts.confirmation;
    if (injected != null) return injected(label);
    return InstallationApprovalComponent(label: label).render();
  }

  Future<List<int>?> _promptMultiChoice(
    String label,
    List<String> choices, {
    List<int> defaults = const <int>[],
  }) async {
    final injected = prompts.multiChoice;
    if (injected != null) return injected(label, choices, defaults);
    return ResourceSelectorComponent(
      defaults: defaults,
      label: '$label (Ctrl+C to cancel)',
      options: choices,
    ).render();
  }

  Future<String?> _promptChoice(String label, List<String> choices) async {
    final injected = prompts.choice;
    if (injected != null) return injected(label, choices);
    while (true) {
      stdout.write('$label ');
      final answer = stdin.readLineSync()?.trim().toLowerCase();
      if (answer == null || answer.isEmpty) return null;
      if (choices.contains(answer)) return answer;
    }
  }

  Future<String?> _promptReleaseBump(PackLifecycleRequest request) async {
    if (request.operation == PackOperation.validate ||
        !request.interactive ||
        request.yes) {
      return null;
    }
    final answer = await _promptChoice(
      'Release bump [patch/minor/major]:',
      const ['patch', 'minor', 'major'],
    );
    if (answer == null) {
      throw MambaException(
        'Release update cancelled; no implicit bump was selected.',
        exitCode: PackProcessStatus.cancelled.code,
      );
    }
    return answer;
  }

  Future<void> _requireAttachmentIdentity(
    PackLifecycleRequest request,
    List<InstallationRecord> existing,
    GithubAttachmentAcquisition attachment,
    GithubReleaseEvidence release,
  ) async {
    final previous = existing
        .map((record) => record.origin['attachment'])
        .whereType<Map<String, Object?>>()
        .where((value) => value['name'] == attachment.name)
        .toList();
    if (previous.isEmpty) return;
    final recorded = previous.first;
    if (recorded['releaseId'] != release.id) return;
    final same =
        recorded['digest'] == attachment.digest &&
        recorded['id'] == attachment.id;
    if (same) return;
    if (!request.interactive || request.yes) {
      throw MambaException(
        'Changed or unverified same-release attachment bytes require live interactive acceptance; unattended --yes cannot accept them.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final accepted = await _promptYesNo(
      'The same release attachment ${attachment.name} has changed or unverified bytes. Accept this exact candidate?',
    );
    if (!accepted) {
      throw MambaException(
        'Changed attachment review cancelled; no resource was published.',
        exitCode: PackProcessStatus.cancelled.code,
      );
    }
    GithubReleaseResolver.requireAcceptedAttachmentChange(
      previous: GithubAttachmentEvidence(
        releaseId: recorded['releaseId'] is int
            ? recorded['releaseId']! as int
            : -1,
        attachmentId: recorded['id'] is int ? recorded['id']! as int : -1,
        attachmentName: recorded['name'] is String
            ? recorded['name']! as String
            : attachment.name,
        digest: recorded['digest'] is String
            ? recorded['digest']! as String
            : '',
      ),
      candidate: GithubReleaseResolution(
        release: release,
        acquisition: attachment,
      ),
      interactive: true,
      accepted: true,
    );
  }

  SourceCatalog? _readSourceCatalog(
    AcquisitionWorkspace workspace, {
    PackResourceType? type,
  }) {
    final path = _fileSystem.path.join(
      workspace.selectedRoot,
      packConfigurationFileName,
    );
    if (skillEntityType(path, followLinks: false, fs: _fileSystem) ==
        FileSystemEntityType.notFound) {
      return null;
    }
    if (skillEntityType(path, followLinks: false, fs: _fileSystem) !=
        FileSystemEntityType.file) {
      throw MambaException(
        'The publisher catalog must be a regular file.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final bytes = _fileSystem.file(path).readAsBytesSync();
    if (bytes.length > 1024 * 1024) {
      throw MambaException(
        'The publisher catalog exceeds the 1 MiB budget.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final SourceCatalog catalog;
    try {
      catalog = PackConfiguration.parse(
        utf8.decode(bytes, allowMalformed: false),
        configPath: path,
        catalogScope: switch (type) {
          PackResourceType.skill => PackCatalogSection.skills,
          PackResourceType.prompt => PackCatalogSection.prompts,
          PackResourceType.agent => PackCatalogSection.agents,
          PackResourceType.mcp => PackCatalogSection.mcp,
          PackResourceType.plugin || null => PackCatalogSection.all,
        },
      ).catalog;
    } on PackConfigurationException catch (error) {
      throw MambaException(
        'Invalid publisher catalog ${error.configPath}: ${error.message}',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    } on FormatException catch (error) {
      throw MambaException(
        'Invalid publisher catalog: ${error.message}',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    _refuseEncounteredPluginOwnership(workspace, catalog, path);
    return catalog;
  }

  /// Refuses a declared standalone Skill, Agent or Prompt that lies within an
  /// encountered Plugin boundary: a Plugin marker on the declared path or on
  /// a directory above it. A Skill or Prompt directory is installed with its
  /// whole tree, so one that contains a marked directory is refused too, like
  /// one that contains a declared Plugin root. Declared Plugin roots are
  /// already checked by the catalog parser. Only the marker is detected; the
  /// Plugin is never parsed.
  void _refuseEncounteredPluginOwnership(
    AcquisitionWorkspace workspace,
    SourceCatalog catalog,
    String catalogPath,
  ) {
    if (!catalog.declared) return;
    final declarations = [
      for (final (index, entry) in catalog.skills.indexed)
        ('catalog.skills[$index].path', entry.path, directory: true),
      for (final (index, entry) in catalog.agents.indexed)
        ('catalog.agents[$index].path', entry.path, directory: false),
      for (final (index, entry) in catalog.prompts.indexed)
        ('catalog.prompts[$index].path', entry.path, directory: true),
    ];
    final conflicts = <String>[];
    for (final (issuePath, relative, :directory) in declarations) {
      final root = enclosingPluginRoot(
        sourceRoot: workspace.selectedRoot,
        relativePath: relative,
        fileSystem: _fileSystem,
      );
      if (root != null) {
        conflicts.add(
          '$issuePath: conflicts with the Plugin root ${jsonEncode(root)} '
          'marked by its $pluginMarkerFileName: a Plugin owns every path '
          'inside it, so it cannot also be declared as a standalone resource',
        );
        continue;
      }
      if (!directory) continue;
      final contained = containedPluginRoot(
        sourceRoot: workspace.selectedRoot,
        relativePath: relative,
        fileSystem: _fileSystem,
      );
      if (contained == null) continue;
      conflicts.add(
        '$issuePath: contains the Plugin root ${jsonEncode(contained)} '
        'marked by its $pluginMarkerFileName: a Plugin owns every path '
        'inside it, so it cannot also be installed as part of a standalone '
        'resource',
      );
    }
    if (conflicts.isEmpty) return;
    throw MambaException(
      'Invalid publisher catalog $catalogPath: ${conflicts.join('\n')}',
      exitCode: PackProcessStatus.invalidInput.code,
    );
  }

  String _catalogPath(AcquisitionWorkspace workspace, String relative) {
    if (relative == '.') return workspace.selectedRoot;
    if (relative.startsWith('../') ||
        relative == '..' ||
        p.posix.isAbsolute(relative)) {
      throw MambaException(
        'Catalog path escapes the package: $relative',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final path = _fileSystem.path.normalize(
      _fileSystem.path.joinAll([
        workspace.selectedRoot,
        ...p.posix.split(relative),
      ]),
    );
    if (!_fileSystem.path.isWithin(workspace.selectedRoot, path)) {
      throw MambaException(
        'Catalog path escapes the package: $relative',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    if (skillEntityType(path, followLinks: false, fs: _fileSystem) ==
        FileSystemEntityType.link) {
      throw MambaException(
        'Catalog entries must not be linked aliases: $relative',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    for (final omitted in workspace.omittedLinkPaths) {
      if (omitted == relative || omitted.startsWith('$relative/')) {
        throw MambaException(
          'The selected resource contains an unsafe source link: $omitted',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    }
    return path;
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
    final adHoc = _adHocPack(key, context);
    if (adHoc == null) return null;
    for (final pack in configuration.packs) {
      if (_samePackSource(pack.source, adHoc.source)) return pack;
    }
    return adHoc;
  }

  /// Whether two pack sources name the same acquisition origin.
  bool _samePackSource(PackSource first, PackSource second) =>
      switch ((first, second)) {
        (LocalPackSource a, LocalPackSource b) => _fileSystem.path.equals(
          a.path,
          b.path,
        ),
        (GitHubPackSource a, GitHubPackSource b) =>
          a.host.toLowerCase() == b.host.toLowerCase() &&
              a.repository.toLowerCase() == b.repository.toLowerCase(),
        (GitPackSource a, GitPackSource b) => a.url == b.url,
        (DownloadPackSource a, DownloadPackSource b) => a.url == b.url,
        _ => false,
      };

  /// The synthesized definition of an ad-hoc pack source, or null when
  /// [source] is neither an existing directory nor a supported remote
  /// locator. Remote classification mirrors the acquisition provider: a
  /// local directory wins over the `owner/repository` GitHub shorthand.
  PackDefinition? _adHocPack(String source, LifecycleContext context) {
    final packSource = _adHocSource(source, context);
    if (packSource == null) return null;
    return PackDefinition(
      key: _adHocPackKey(packSource),
      source: packSource,
      install: const PackInstall(targets: <String>[]),
      update: _adHocTrack(packSource),
      resources: PackResources.empty,
      discovery: const PackDiscovery(
        skillsDirectory: '.',
        agentsDirectory: 'agents',
        promptsDirectory: 'prompts',
      ),
    );
  }

  /// The pack source an ad-hoc positional names, or null when it is not an
  /// existing directory, GitHub repository, Git URL, or HTTPS download.
  PackSource? _adHocSource(String source, LifecycleContext context) {
    final candidate = _fileSystem.path.isAbsolute(source)
        ? source
        : _fileSystem.path.join(context.cwd, source);
    final normalized = _fileSystem.path.normalize(candidate);
    if (_fileSystem.typeSync(normalized) == FileSystemEntityType.directory) {
      return LocalPackSource(path: normalized);
    }
    final shorthand = RegExp(
      r'^[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*$',
    ).hasMatch(source);
    if (shorthand) {
      return GitHubPackSource(host: 'github.com', repository: source);
    }
    if (RegExp(r'^[A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+:.+$').hasMatch(source)) {
      return GitPackSource(url: source);
    }
    final uri = Uri.tryParse(source);
    if (uri == null) return null;
    if (uri.scheme == 'https' && uri.host.toLowerCase() == 'github.com') {
      final segments = uri.pathSegments
          .where((part) => part.isNotEmpty)
          .toList();
      if (segments.length == 2 &&
          !uri.path.contains('//') &&
          !uri.hasQuery &&
          !uri.hasFragment) {
        final repository =
            '${segments[0]}/${segments[1].replaceAll(RegExp(r'\.git$'), '')}';
        if (_validAdHocRepository(repository)) {
          return GitHubPackSource(host: 'github.com', repository: repository);
        }
      }
    }
    if (uri.scheme == 'git' ||
        uri.scheme == 'ssh' ||
        uri.scheme == 'git+https' ||
        (uri.scheme == 'https' && uri.path.endsWith('.git'))) {
      return GitPackSource(
        url: uri.scheme == 'git+https'
            ? uri.replace(scheme: 'https').toString()
            : source,
      );
    }
    if (uri.scheme == 'http' || uri.scheme == 'https') {
      return DownloadPackSource(url: source);
    }
    return null;
  }

  /// Whether [repository] has the `owner/repository` shape a GitHub source
  /// declaration accepts.
  static bool _validAdHocRepository(String repository) {
    final parts = repository.split('/');
    return parts.length == 2 &&
        parts.every(
          (part) =>
              part.isNotEmpty &&
              part != '.' &&
              part != '..' &&
              RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(part),
        );
  }

  /// The update track an ad-hoc source tracks by default. Git sources follow
  /// HEAD; downloads re-resolve the locator.
  PackUpdate _adHocTrack(PackSource source) => switch (source) {
    GitHubPackSource() ||
    GitPackSource() => const PackUpdate(track: BranchTrack('HEAD')),
    DownloadPackSource() => const PackUpdate(track: DownloadTrack()),
    _ => const PackUpdate(track: LocalTrack()),
  };

  /// The deterministic pack key of an ad-hoc source. The same source always
  /// resolves to the same key, so later pack operations on the same source
  /// find the recorded installations. A GitHub repository keeps its
  /// `owner/repository` identity because source declarations must match the
  /// pack key; other sources hash their canonical locator.
  static String _adHocPackKey(PackSource source) => switch (source) {
    GitHubPackSource github =>
      github.host.toLowerCase() == 'github.com'
          ? github.repository.toLowerCase()
          : '${github.host}/${github.repository}'.toLowerCase(),
    LocalPackSource local => _adHocHash(local.path),
    GitPackSource git => _adHocHash(git.url),
    DownloadPackSource download => _adHocHash(download.url),
  };

  static String _adHocHash(String identity) =>
      'adhoc-${sha256.convert(utf8.encode(identity)).toString().substring(0, 16)}';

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
      final pack = _adHocPack(key, context);
      if (pack == null || configuration.findPack(pack.key) != null) {
        return result;
      }
      final source = pack.source;
      final configPath = configuration.configPath;
      final configDirectory = _fileSystem.path.dirname(configPath);
      for (final declared in configuration.packs) {
        if (_samePackSource(declared.source, source)) return result;
      }
      final storedPath = source is LocalPackSource
          ? _fileSystem.path.isWithin(configDirectory, source.path)
                ? _fileSystem.path.relative(source.path, from: configDirectory)
                : source.path
          : null;
      final file = _fileSystem.file(configPath);
      final existing = file.existsSync() ? await file.readAsString() : '';
      final header = existing.trim().isEmpty ? 'schema_version = 1\n\n' : '';
      String table(String section) =>
          '[packs.${jsonEncode(pack.key)}.$section]';
      final block = StringBuffer()
        ..writeln(existing.isNotEmpty && !existing.endsWith('\n') ? '\n' : '')
        ..writeln(table('source'))
        ..write(switch (source) {
          LocalPackSource() =>
            'kind = "local"\n'
                'path = ${jsonEncode(storedPath)}\n',
          GitHubPackSource github =>
            'kind = "github"\n'
                'host = ${jsonEncode(github.host)}\n'
                'repository = ${jsonEncode(github.repository)}\n',
          GitPackSource git =>
            'kind = "git"\n'
                'url = ${jsonEncode(git.url)}\n',
          DownloadPackSource download =>
            'kind = "download"\n'
                'url = ${jsonEncode(download.url)}\n',
        })
        ..writeln()
        ..writeln(table('discovery'))
        ..writeln(
          'skills_directory = ${jsonEncode(pack.discovery.skillsDirectory)}',
        )
        ..writeln(
          'agents_directory = ${jsonEncode(pack.discovery.agentsDirectory)}',
        )
        ..writeln(
          'prompts_directory = ${jsonEncode(pack.discovery.promptsDirectory)}',
        );
      if (source is GitHubPackSource || source is GitPackSource) {
        block
          ..writeln()
          ..writeln(table('update'))
          ..writeln('track = { kind = "branch", name = "HEAD" }');
      }
      final content = '$header$existing${block.toString()}';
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

  PackConfiguration _loadConfiguration(
    PackLifecycleRequest request,
    LifecycleContext context,
  ) => _loadPackConfiguration(
    context: context,
    environment: request.environment,
    configPath: request.configPath,
    scope: request.scope,
  );

  /// The configuration of one pack scope.
  ///
  /// The explicit home directory of the request discovers the user
  /// configuration: the environment never overrides it.
  PackConfiguration _loadPackConfiguration({
    required LifecycleContext context,
    required Map<String, String> environment,
    required String? configPath,
    required LifecycleScope? scope,
  }) {
    final resolved = scope ?? LifecycleScope.project;
    try {
      return PackConfiguration.load(
        scope: resolved == LifecycleScope.project
            ? PackConfigurationScope.project
            : PackConfigurationScope.user,
        projectRoot: context.projectRoot,
        explicitPath: configPath,
        workingDirectory: context.cwd,
        environment: environment,
        home: context.home,
        fileSystem: _fileSystem,
      );
    } on PackConfigurationException catch (error) {
      throw MambaException(
        'Configuration validation failed for ${error.configPath}:\n${error.message}',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
  }

  LifecycleContext _context(PackLifecycleRequest request) => _resolveContext(
    processWorkingDirectory: request.processWorkingDirectory,
    environment: request.environment,
    scope: request.scope,
    cwd: request.cwd,
    projectRoot: request.projectRoot,
    home: request.home,
    geminiDir: request.geminiDir,
    stateDir: request.stateDir,
    dryRun: request.dryRun,
    approved: request.yes || request.interactive,
  );

  /// The lifecycle context of one pack scope.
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
  }) => LifecycleContext.resolve(
    LifecycleOptions(
      processWorkingDirectory: processWorkingDirectory,
      environment: environment,
      scope: scope ?? LifecycleScope.project,
      cwd: cwd,
      projectRoot: projectRoot,
      home: home,
      geminiDir: geminiDir,
      stateDir: stateDir,
      dryRun: dryRun,
      approved: approved,
    ),
    fileSystem: _fileSystem,
  );

  Future<T> _publishPackMutation<T>(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackDefinition pack,
    Future<T> Function() body,
  ) {
    if (request.dryRun) return body();
    return _lifecycleState.runMutation(
      context: context,
      packKeys: {pack.key, ?request.to},
      body: body,
    );
  }

  Future<void> _confirmPlan(PackLifecycleRequest request, PackPlan plan) async {
    if (!request.interactive || request.yes || request.dryRun) return;
    final review = request.planReview;
    if (review == null) stdout.writeln(plan.renderText());
    final approved =
        await (review?.call(plan) ??
            _promptYesNo(
              'Apply this reviewed pack ${request.operation.name}?',
            ));
    if (!approved) {
      throw MambaException(
        'Operation cancelled; no pack or installation state was published.',
        exitCode: PackProcessStatus.cancelled.code,
      );
    }
  }

  String _recordMethod(ArtifactKind kind) => switch (kind) {
    ArtifactKind.skillCanonical => 'canonical',
    ArtifactKind.skillLink => 'source-link',
    _ => 'copy',
  };

  PackPolicyChange? _policyChange(
    PackLifecycleRequest request,
    PackDefinition pack,
  ) {
    if (request.operation != PackOperation.update ||
        !request.savePolicy ||
        request.noSave ||
        pack.update.track is! ReleaseTrack) {
      return null;
    }
    if (request.bump == null && !request.includePrerelease) return null;
    return PackPolicyChange(
      bump: request.bump,
      includePrerelease: request.includePrerelease,
      save: true,
    );
  }

  String _skillRoot(LifecycleContext context, String target) {
    if (target == 'shared') return context.sharedSkillsRoot();
    final spec = HarnessCatalog.instance.requireSkillInstallation(
      HarnessId.fromWire(target),
    );
    return switch (spec.installationRoot!) {
      SkillInstallationRoot.shared => context.sharedSkillsRoot(),
      SkillInstallationRoot.harness => spec.root(
        context,
        userScope: context.scope == LifecycleScope.user,
      ),
    };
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
    _PackCandidate candidate,
    InstallationRecord? record,
    List<String> targets,
    Set<InstallationTarget> detectedTargets,
  ) async {
    if (candidate.type == PackResourceType.agent) {
      final target = _harness(candidate.profile!).name;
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
                _fileSystem.path.normalize(_skillRoot(context, target)),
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
    _PackCandidate candidate,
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

  Map<String, Set<String>> _folderApprovals(List<String> values) {
    final result = <String, Set<String>>{};
    for (final value in values) {
      final separator = value.indexOf(':');
      if (separator <= 0 || separator == value.length - 1) {
        throw MambaException(
          '--allow-folder requires <skill-name>:<root-folder>: $value',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final name = value.substring(0, separator);
      final folder = value.substring(separator + 1);
      if (_fileSystem.path.basename(folder) != folder ||
          folder == '.' ||
          folder == '..') {
        throw MambaException(
          '--allow-folder must name one root folder: $value',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      result.putIfAbsent(name, () => <String>{}).add(folder);
    }
    return result;
  }

  List<PackWarning> _modeWarnings(
    PackLifecycleRequest request,
    PackDefinition pack,
  ) {
    final warnings = <PackWarning>[
      if (request.operation == PackOperation.install && request.savePolicy)
        const PackWarning(
          id: 'inapplicable-option',
          message: '--save-policy applies to updates and was ignored.',
        ),
      if (request.operation == PackOperation.update &&
          pack.update.track is! ReleaseTrack &&
          request.savePolicy)
        const PackWarning(
          id: 'inapplicable-option',
          message:
              '--save-policy applies only to release tracks and was ignored.',
        ),
      if (request.operation != PackOperation.install && request.method != null)
        const PackWarning(
          id: 'inapplicable-option',
          message: '--method applies to install and was ignored.',
        ),
      if (request.operation != PackOperation.update && request.skipNew)
        const PackWarning(
          id: 'inapplicable-option',
          message: '--skip-new applies to update and was ignored.',
        ),
      if (request.operation != PackOperation.update &&
          request.approveRemoval.isNotEmpty)
        const PackWarning(
          id: 'inapplicable-option',
          message: '--approve-removal applies to update and was ignored.',
        ),
      if (request.operation != PackOperation.sourceChange && request.to != null)
        const PackWarning(
          id: 'inapplicable-option',
          message: '--to applies to source change and was ignored.',
        ),
      if (request.operation != PackOperation.rollback &&
          request.snapshot != null)
        const PackWarning(
          id: 'inapplicable-option',
          message: '--snapshot applies to rollback and was ignored.',
        ),
      if (request.operation != PackOperation.cleanup && request.localEdits)
        const PackWarning(
          id: 'inapplicable-option',
          message: '--local-edits applies to cleanup and was ignored.',
        ),
      if (request.operation != PackOperation.update &&
          request.keepLocal.isNotEmpty)
        const PackWarning(
          id: 'inapplicable-option',
          message: '--keep-local applies to update and was ignored.',
        ),
      if (request.operation != PackOperation.update &&
          request.replaceLocal.isNotEmpty)
        const PackWarning(
          id: 'inapplicable-option',
          message: '--replace-local applies to update and was ignored.',
        ),
      if (request.operation != PackOperation.install &&
          request.operation != PackOperation.update &&
          request.allowFolder.isNotEmpty)
        const PackWarning(
          id: 'inapplicable-option',
          message:
              '--allow-folder applies to install and update and was ignored.',
        ),
    ];
    if (pack.update.track is ReleaseTrack) return warnings;
    return [
      ...warnings,
      if (request.bump != null)
        const PackWarning(
          id: 'inapplicable-option',
          message:
              '--bump is inapplicable to this source track and was ignored.',
        ),
      if (request.release != null)
        const PackWarning(
          id: 'inapplicable-option',
          message:
              '--release is inapplicable to this source track and was ignored.',
        ),
      if (request.includePrerelease)
        const PackWarning(
          id: 'inapplicable-option',
          message: '--include-prerelease is inapplicable and was ignored.',
        ),
    ];
  }

  void _savePolicy(
    PackConfiguration configuration,
    PackDefinition pack,
    PackLifecycleRequest request,
  ) {
    if (pack.update.track is! ReleaseTrack) return;
    if (request.bump == null && !request.includePrerelease) return;
    final file = _fileSystem.file(configuration.configPath);
    final source = file.readAsStringSync();
    final lines = source.split('\n');
    final escaped = pack.key.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
    final headers = {'[packs."$escaped".update]', "[packs.'$escaped'.update]"};
    final start = lines.indexWhere((line) => headers.contains(line.trim()));
    if (start < 0) {
      throw MambaException(
        'Cannot safely save policy without a table-form update section for '
        '${pack.key}; edit ${configuration.configPath} manually.',
        exitCode: PackProcessStatus.failure.code,
      );
    }
    var end = lines.length;
    for (var index = start + 1; index < lines.length; index++) {
      if (lines[index].trim().startsWith('[')) {
        end = index;
        break;
      }
    }
    final section = lines.sublist(start + 1, end);
    void setValue(String key, String value) {
      final pattern = RegExp('^(\\s*)${RegExp.escape(key)}\\s*=');
      final index = section.indexWhere((line) => pattern.hasMatch(line));
      if (index >= 0) {
        final indentation = pattern.firstMatch(section[index])!.group(1)!;
        section[index] = '$indentation$key = $value';
      } else {
        section.add('$key = $value');
      }
    }

    if (request.bump != null) setValue('bump', '"${request.bump}"');
    if (request.includePrerelease) setValue('include_prerelease', 'true');
    final updated = [
      ...lines.sublist(0, start + 1),
      ...section,
      ...lines.sublist(end),
    ];
    final temporary = _fileSystem.file('${file.path}.policy.tmp');
    try {
      temporary.writeAsStringSync(updated.join('\n'), flush: true);
      temporary.renameSync(file.path);
    } finally {
      if (temporary.existsSync()) temporary.deleteSync();
    }
  }

  Map<String, Object?> _contextJson(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
  ) => {
    'scope': context.scope.name,
    'projectRoot': context.scope == LifecycleScope.project
        ? context.projectRoot
        : null,
    'target': request.target,
    'configPath': configuration.configPath,
  };

  Map<String, Object?> _sourceJson(
    PackDefinition pack,
    AcquisitionProvenance provenance,
  ) => {
    'pack': pack.key,
    ...provenance.toJson(),
    'track': _trackJson(pack.update.track),
  };

  Map<String, Object?> _trackJson(PackTrack track) => switch (track) {
    BranchTrack branch => {'kind': 'branch', 'name': branch.name},
    TagTrack tag => {'kind': 'tag', 'name': tag.name},
    CommitTrack commit => {'kind': 'commit', 'commit': commit.commit},
    ReleaseTrack release => {
      'kind': 'release',
      'artifact': release.artifact.name,
      if (release.attachment != null) 'attachment': release.attachment,
    },
    LocalTrack() => {'kind': 'local'},
    DownloadTrack() => {'kind': 'download'},
  };

  String? _recordSnapshots(
    LifecycleContext context,
    String packKey,
    _PackCandidate candidate,
  ) {
    final records = _packRecords(context, packKey, candidate.type)
        .where(
          (record) =>
              record.name == candidate.name && record.lifecycle == 'live',
        )
        .toList();
    String? firstRef;
    for (final record in records) {
      final ref = _recordSnapshot(context, record).ref;
      firstRef ??= ref;
    }
    return firstRef;
  }

  String? _currentSnapshotRef(
    LifecycleContext context,
    InstallationRecord record,
  ) {
    final current =
        PackState(fileSystem: _fileSystem, stateDirectory: context.stateRoot())
            .snapshots(installationId: record.installationId)
            .where((snapshot) => snapshot.noncurrentAt == null)
            .toList();
    return current.isEmpty ? null : current.single.ref;
  }

  RecordedSnapshot _recordEditedSnapshot(
    LifecycleContext context,
    InstallationRecord record,
  ) {
    return _withSnapshotArtifact(record, (artifactPath) {
      return PackState(
        fileSystem: _fileSystem,
        stateDirectory: context.stateRoot(),
      ).recordLocalEdit(
        installationId: record.installationId,
        artifactPath: artifactPath,
        baseline: _lifecycleState.observeBaseline(record).toJson(),
        editedEvidence: {
          'status': 'localEdit',
          'previousOrigin': record.origin,
        },
      );
    });
  }

  RecordedSnapshot _recordSnapshot(
    LifecycleContext context,
    InstallationRecord record,
  ) {
    return _withSnapshotArtifact(record, (artifactPath) {
      return PackState(
        fileSystem: _fileSystem,
        stateDirectory: context.stateRoot(),
      ).recordSnapshot(
        installationId: record.installationId,
        artifactPath: artifactPath,
        baseline: record.baseline.toJson(),
        sourceEvidence: {
          'source': record.origin,
          'installation': record.toJson(),
        },
      );
    });
  }

  T _withSnapshotArtifact<T>(
    InstallationRecord record,
    T Function(String path) body,
  ) {
    if (record.kind == ArtifactKind.skillCopy ||
        record.kind == ArtifactKind.skillCanonical) {
      return body(record.location);
    }
    final temporary = createStagingDirectorySync(
      'agent-resource-snapshot-',
      fs: _fileSystem,
    );
    try {
      if (record.kind == ArtifactKind.agentFile) {
        _fileSystem
            .file(
              _fileSystem.path.join(
                temporary.path,
                _fileSystem.path.basename(record.location),
              ),
            )
            .writeAsBytesSync(
              _fileSystem.file(record.location).readAsBytesSync(),
              flush: true,
            );
      } else {
        _fileSystem
            .file(_fileSystem.path.join(temporary.path, 'link.json'))
            .writeAsStringSync(
              jsonEncode(record.baseline.toJson()),
              flush: true,
            );
      }
      return body(temporary.path);
    } finally {
      if (temporary.existsSync()) temporary.deleteSync(recursive: true);
    }
  }

  bool _isSourceLink(
    LifecycleContext context,
    String packKey,
    _PackCandidate candidate,
  ) => _packRecords(context, packKey, candidate.type).any(
    (record) =>
        record.name == candidate.name && record.kind == ArtifactKind.skillLink,
  );

  void _persistPackOperation({
    required LifecycleContext context,
    required PackPlan plan,
    required List<PackResourceResult> results,
    required String outcome,
    required String packKey,
    required PackResourceType type,
    AcquisitionProvenance? provenance,
    List<_PackCandidate> candidates = const <_PackCandidate>[],
    bool noSave = false,
  }) {
    final state = PackState(
      fileSystem: _fileSystem,
      stateDirectory: context.stateRoot(),
    );
    final recorded = DateTime.now().toUtc().toIso8601String();
    state.recordOperation({
      'operationId': plan.planId,
      'operation': plan.operation,
      'outcome': outcome,
      'scope': context.scope.name,
      'packKey': packKey,
      'context': plan.context,
      'source': plan.source,
      'resources': [for (final result in results) result.toJson()],
      'warnings': [for (final warning in plan.warnings) warning.toJson()],
      'recordedAt': recorded,
    });
    if (!noSave && outcome == 'completed') {
      for (final result in results) {
        state.recordSelections([
          {
            'packKey': packKey,
            'resourceType': type.name,
            'resourceName': result.name,
            'scope': context.scope.name,
            'selected': !const {
              'removed',
              'observed',
              'notAttempted',
              'failed',
            }.contains(result.disposition.wireName),
            'excluded': false,
            'membership': switch (result.disposition.wireName) {
              'removed' => 'removed',
              'observed' => 'known',
              _ => 'selected',
            },
            'reason': result.disposition.wireName,
            'updatedAt': recorded,
          },
        ]);
      }
    }
    final live = _packRecords(
      context,
      packKey,
      type,
    ).where((record) => record.lifecycle == 'live');
    for (final candidate in candidates) {
      if (candidate.extraFolders.isEmpty) continue;
      for (final record in live.where(
        (record) => record.name == candidate.name,
      )) {
        for (final folder in candidate.extraFolders) {
          state.recordApprovals([
            {
              'packKey': packKey,
              'resourceType': type.name,
              'resourceName': candidate.name,
              'scope': context.scope.name,
              'destination': record.nativeDestination,
              'folder': folder,
              'sourceRequested':
                  provenance?.requestedLocator ??
                  plan.source['requestedLocator'] ??
                  packKey,
              'sourceResolved':
                  provenance?.resolvedLocator ??
                  plan.source['resolvedLocator'] ??
                  packKey,
              'approvedAt': recorded,
            },
          ]);
        }
      }
    }
  }

  ArtifactBaseline _candidateBaseline(_PackCandidate candidate) =>
      _lifecycleState.baselineFor(
        candidate.path,
        candidate.type == PackResourceType.agent
            ? ArtifactKind.agentFile
            : ArtifactKind.skillCopy,
      );

  PackResourceResult _result(
    PackLifecycleRequest request,
    String name,
    String disposition, {
    String? previousSnapshot,
    String? snapshot,
    bool linkOnly = false,
    List<PackChangedPath> changedPaths = const <PackChangedPath>[],
  }) => PackResourceResult(
    type: request.resourceType.name,
    name: name,
    disposition: PackDisposition.parse(disposition),
    previousSnapshot: previousSnapshot,
    snapshot: snapshot,
    linkOnly: linkOnly,
    changedPaths: changedPaths,
  );

  /// The native Agent profile a `--target` selection names, or null when the
  /// target is absent or not an Agent harness.
  static NativeAgentProfile? _targetAgentProfile(String? target) =>
      switch (target) {
        'claude' => NativeAgentProfile.claude,
        'codex' => NativeAgentProfile.codex,
        'pi' => NativeAgentProfile.piCommon,
        'antigravity' => NativeAgentProfile.antigravity,
        _ => null,
      };

  AgentHarness _harness(NativeAgentProfile profile) => switch (profile) {
    NativeAgentProfile.claude => AgentHarness.claude,
    NativeAgentProfile.codex => AgentHarness.codex,
    NativeAgentProfile.piCommon => AgentHarness.pi,
    NativeAgentProfile.antigravity => AgentHarness.antigravity,
  };

  AgentHarnessSpec _agentSpec(AgentHarness harness) =>
      HarnessCatalog.instance.requireFacet(
        HarnessId.of(harness),
        HarnessFacet.agent,
      ) as AgentHarnessSpec;

  String _methodName(String value) =>
      value == 'source-link' ? 'sourceLink' : value;

  String get _nativeDirectoryLinkKind =>
      (operatingSystem ?? Platform.operatingSystem) == 'windows'
      ? 'windows-directory-symlink'
      : 'posix-directory-symlink';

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

/// One resolved native target of an admitted MCP pack declaration.
final class _McpPackTarget {
  const _McpPackTarget(
    this.location,
    this.sourceText,
    this.currentFields,
    this.record,
    this.proposedFields,
    this.sourceDigest,
  );

  final McpNativeLocation location;
  final String sourceText;
  final Map<String, Object?>? currentFields;
  final McpRegistrationRecord? record;
  final Map<String, Object?> proposedFields;
  final String sourceDigest;
}

/// One declaration and every native target it will write after review.
final class _McpPackDeclarationPlan {
  const _McpPackDeclarationPlan(this.name, this.fields, this.targets);

  final String name;
  final Map<String, Object?> fields;
  final List<_McpPackTarget> targets;
}

/// Everything needed to review and apply one MCP pack installation. The plan
/// identity is derived from current native bytes, the declarations and the
/// collision decisions; any change to those invalidates a reviewed plan.
final class _McpPackPrepared {
  const _McpPackPrepared(this.declarations, this.planIdentity, this.stateRoot);

  final List<_McpPackDeclarationPlan> declarations;
  final String planIdentity;
  final String stateRoot;
}

enum _McpPackCollisionOrigin { native, ledger }

final class _McpPackCollision {
  const _McpPackCollision(this.name, this.harness, this.origin);

  final String name;
  final McpHarness harness;
  final _McpPackCollisionOrigin origin;
}

/// Entry-only native publication for an admitted MCP pack selection.
///
/// The shared pack admission gate owns credential and bounded-discovery
/// decisions. This installer owns the second, destination-side collision
/// check, per-target static validation, the reviewed plan identity, and the
/// final guard before writing only the selected named entries.
final class _McpPackInstaller {
  const _McpPackInstaller({
    required fslib.FileSystem fileSystem,
    required this._validation,
  }) : _fs = fileSystem;

  static const McpNativeResolver _resolver = McpNativeResolver();
  static const McpNativeEditor _editor = McpNativeEditor();

  final fslib.FileSystem _fs;
  final McpValidationService _validation;

  _McpPackPrepared prepare({
    required List<PackMcpDeclaration> declarations,
    required List<McpHarness> harnesses,
    required LifecycleContext context,
    required Set<String> approvedNames,
  }) {
    final scope = _mcpScope(context.scope);
    final locations = <McpNativeLocation>[];
    for (final harness in harnesses) {
      if (harness == McpHarness.claude && scope != McpScope.project) {
        throw MambaException(
          'Claude user/local MCP registrations live in the shared home file '
          'and are inspect-only; a pack cannot write them.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      if (!McpNativeResolver.supports(harness, scope)) {
        throw MambaException(
          'The ${harness.wireName} harness has no ${scope.wireName} MCP scope; '
          'the pack MCP selection is refused before any write.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final resolved = _resolver.resolve(
        context,
        harness: harness,
        scope: scope,
      );
      if (resolved.length != 1) {
        throw MambaException(
          'Could not resolve exactly one native MCP location for '
          '${harness.wireName}; nothing was written.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      locations.add(resolved.single);
    }

    final ledger = _ledger(context);
    final records = ledger.read();
    final reader = McpNativeReader(_fs);
    final collisions = <_McpPackCollision>[];
    final plans = <_McpPackDeclarationPlan>[];

    for (final declaration in declarations) {
      final targets = <_McpPackTarget>[];
      for (final location in locations) {
        final sourceText = readMcpNativeText(_fs, location.path) ?? '';
        final currentFields = reader.read(location)[declaration.name];
        final identity = McpRegistrationIdentity(
          harness: location.harness,
          scope: location.scope,
          location: location.path,
          name: declaration.name,
        );
        final record = records[identity.storageKey];
        if (currentFields != null) {
          collisions.add(
            _McpPackCollision(
              declaration.name,
              location.harness,
              _McpPackCollisionOrigin.native,
            ),
          );
        }
        if (record != null) {
          collisions.add(
            _McpPackCollision(
              declaration.name,
              location.harness,
              _McpPackCollisionOrigin.ledger,
            ),
          );
        }
        final proposed = currentFields == null
            ? declaration.fields
            : <String, Object?>{...currentFields, ...declaration.fields};
        _requireValid(location, declaration.name, proposed);
        final sourceDigest = mcpCanonicalDigest(<String, Object?>{
          'sourceText': sourceText,
          'location': location.path,
        });
        targets.add(
          _McpPackTarget(
            location,
            sourceText,
            currentFields,
            record,
            proposed,
            sourceDigest,
          ),
        );
      }
      plans.add(
        _McpPackDeclarationPlan(
          declaration.name,
          declaration.fields,
          List<_McpPackTarget>.unmodifiable(targets),
        ),
      );
    }

    final unreviewed =
        collisions
            .where((collision) => !approvedNames.contains(collision.name))
            .toList()
          ..sort(
            (a, b) => a.name.compareTo(b.name) == 0
                ? a.harness.wireName.compareTo(b.harness.wireName)
                : a.name.compareTo(b.name),
          );
    if (unreviewed.isNotEmpty) {
      throw MambaException(
        _collisionAccount(unreviewed),
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }

    final planIdentity = mcpCanonicalDigest(<String, Object?>{
      'operation': 'install',
      'scope': scope.wireName,
      'targets': <String>[for (final h in harnesses) h.wireName],
      'declarations': <Object?>[
        for (final declaration in declarations)
          <String, Object?>{
            'name': declaration.name,
            'fields': declaration.fields,
          },
      ],
      'native': <Object?>[
        for (final entry in plans)
          for (final target in entry.targets)
            <String, Object?>{
              'location': target.location.path,
              'sourceText': target.sourceText,
              'baseline': target.record?.baselineDigest,
            },
      ],
      'decisions': <String, Object?>{
        'approveMcpCollision': (approvedNames.toList()..sort()).toList(),
      },
    });
    return _McpPackPrepared(
      List<_McpPackDeclarationPlan>.unmodifiable(plans),
      planIdentity,
      context.stateRoot(LifecycleScope.user),
    );
  }

  /// Re-reads every reviewed source and baseline, verifies every declaration,
  /// then composes all edits per native location before writing any of them.
  /// A changed byte or baseline refuses the whole publication.
  List<PackChangedPath> apply(_McpPackPrepared prepared) {
    final edits =
        <
          ({
            _McpPackTarget target,
            _McpPackDeclarationPlan declaration,
            McpEntryMutation mutation,
          })
        >[];
    for (final declaration in prepared.declarations) {
      for (final target in declaration.targets) {
        final nowText = readMcpNativeText(_fs, target.location.path) ?? '';
        if (nowText != target.sourceText) {
          throw MambaException(
            'The native MCP source changed before publication; re-review the '
            'plan. Nothing was written.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        final nowRecords = McpOwnershipLedger(
          fs: _fs,
          stateRoot: prepared.stateRoot,
        ).read();
        final identity = McpRegistrationIdentity(
          harness: target.location.harness,
          scope: target.location.scope,
          location: target.location.path,
          name: declaration.name,
        );
        if (nowRecords[identity.storageKey]?.baselineDigest !=
            target.record?.baselineDigest) {
          throw MambaException(
            'The MCP ownership baseline changed before publication; '
            're-review the plan. Nothing was written.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        // The same static contract is applied again after approval (story 44).
        _requireValid(target.location, declaration.name, target.proposedFields);
        edits.add((
          target: target,
          declaration: declaration,
          mutation: target.currentFields == null
              ? McpInsertEntry(target.proposedFields)
              : McpPatchEntry(target.currentFields!, target.proposedFields),
        ));
      }
    }

    // Declarations stay in reviewed order. Each mutation sees the text left by
    // the previous declaration at the same native location, and each location
    // is written exactly once.
    final publications =
        <String, ({McpNativeLocation location, String text})>{};
    for (final edit in edits) {
      final path = edit.target.location.path;
      final source = publications[path]?.text ?? edit.target.sourceText;
      publications[path] = (
        location: edit.target.location,
        text: _editor.apply(
          format: edit.target.location.format,
          name: edit.declaration.name,
          text: source,
          mutation: edit.mutation,
        ),
      );
    }

    for (final publication in publications.values) {
      final file = _fs.file(publication.location.path);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(publication.text);
    }
    for (final edit in edits) {
      McpOwnershipLedger(fs: _fs, stateRoot: prepared.stateRoot).upsert(
        McpRegistrationRecord(
          identity: McpRegistrationIdentity(
            harness: edit.target.location.harness,
            scope: edit.target.location.scope,
            location: edit.target.location.path,
            name: edit.declaration.name,
          ),
          baselineDigest: mcpCanonicalDigest(edit.target.proposedFields),
        ),
      );
    }
    return <PackChangedPath>[
      for (final publication in publications.values)
        PackChangedPath(path: publication.location.path, change: 'modified'),
    ];
  }

  void _requireValid(
    McpNativeLocation location,
    String name,
    Map<String, Object?> fields,
  ) {
    final report = _validation.validate(
      harness: location.harness,
      fields: fields,
      scope: location.scope,
    );
    if (report.valid) return;
    final codes =
        ((report.diagnostics.map((d) => d.code).toSet().toList()..sort()).join(
          ', ',
        ));
    throw MambaException(
      '[$mcpPackTargetUnsupported] The MCP declaration '
      '${ValidationDiagnostics.escape(name)} is not supported by the '
      '${location.harness.wireName} target ($codes). The whole MCP selection '
      'is refused before any write.',
      exitCode: PackProcessStatus.invalidInput.code,
    );
  }

  McpOwnershipLedger _ledger(LifecycleContext context) => McpOwnershipLedger(
    fs: _fs,
    stateRoot: context.stateRoot(LifecycleScope.user),
  );

  McpScope _mcpScope(LifecycleScope scope) => switch (scope) {
    LifecycleScope.project => McpScope.project,
    LifecycleScope.user => McpScope.user,
    LifecycleScope.all => throw MambaException(
      'An MCP pack installation requires exactly one scope.',
      exitCode: PackProcessStatus.invalidInput.code,
    ),
  };

  String _collisionAccount(List<_McpPackCollision> collisions) {
    final buffer = StringBuffer()
      ..writeln(
        '[$mcpPackCollisionReviewRequired] Pack MCP names collide with '
        'existing registrations; the selection is refused before any '
        'installation effect.',
      )
      ..writeln('redaction: credential-and-value-data-omitted');
    for (final collision in collisions) {
      buffer.writeln(
        '- ${ValidationDiagnostics.escape(collision.name)} '
        '(${collision.harness.wireName}, ${collision.origin.name})',
      );
    }
    buffer.writeln(
      'Explicit reviewed resolution is required for each colliding name; '
      'nothing is silently replaced.',
    );
    return buffer.toString();
  }
}

String _groupKey(_PackCandidate candidate) =>
    '${candidate.discoveryRoot}\u0000${candidate.discoveryGroup}';

int _compareCandidateIdentity(
  String leftName,
  String leftPath,
  String? leftRoot,
  String? leftGroup,
  String rightName,
  String rightPath,
  String? rightRoot,
  String? rightGroup,
) {
  final leftIsRoot = leftGroup == 'root';
  final rightIsRoot = rightGroup == 'root';
  if (leftIsRoot != rightIsRoot) return leftIsRoot ? -1 : 1;
  var comparison = (leftGroup ?? '').compareTo(rightGroup ?? '');
  if (comparison != 0) return comparison;
  comparison = (leftRoot ?? '').compareTo(rightRoot ?? '');
  if (comparison != 0) return comparison;
  comparison = leftName.compareTo(rightName);
  if (comparison != 0) return comparison;
  return leftPath.compareTo(rightPath);
}

int _compareCandidates(_PackCandidate left, _PackCandidate right) =>
    _compareCandidateIdentity(
      left.name,
      left.originalPath ?? left.path,
      left.discoveryRoot,
      left.discoveryGroup,
      right.name,
      right.originalPath ?? right.path,
      right.discoveryRoot,
      right.discoveryGroup,
    );

int _compareInspectedResources(
  _InspectedPackResource left,
  _InspectedPackResource right,
) => _compareCandidateIdentity(
  left.name ?? '',
  left.candidate.relativePath,
  left.candidate.discoveryRoot,
  left.candidate.discoveryGroup,
  right.name ?? '',
  right.candidate.relativePath,
  right.candidate.discoveryRoot,
  right.candidate.discoveryGroup,
);

final class _PackValidationCandidate {
  const _PackValidationCandidate({
    required this.type,
    required this.relativePath,
    required this.path,
    required this.profile,
    this.discoveryRoot,
    this.discoveryGroup,
  });

  final PackResourceType type;
  final String relativePath;
  final String path;
  final NativeAgentProfile? profile;
  final String? discoveryRoot;
  final String? discoveryGroup;
}

final class _InspectedPackResource {
  const _InspectedPackResource({
    required this.candidate,
    required this.name,
    required this.failures,
    required this.warnings,
  });

  final _PackValidationCandidate candidate;
  final String? name;
  final List<String> failures;
  final List<String> warnings;

  String get label =>
      '${candidate.type.name} '
      '${ValidationDiagnostics.escape(candidate.relativePath)}';
}

final class _AcquiredSource {
  const _AcquiredSource(this.workspace, this.release);

  final AcquisitionWorkspace workspace;
  final _ReleaseEvidence? release;
}

final class _ReleaseEvidence {
  const _ReleaseEvidence({
    required this.repositoryHost,
    required this.repositoryName,
    required this.repositoryId,
    required this.id,
    required this.literalTag,
    required this.draft,
    required this.prerelease,
    this.commit,
    this.attachmentId,
    this.attachmentName,
    this.attachmentDigest,
  });

  factory _ReleaseEvidence.fromResolution(GithubReleaseResolution resolution) {
    final release = resolution.release;
    final acquisition = resolution.acquisition;
    return _ReleaseEvidence(
      repositoryHost: release.repository.host,
      repositoryName: release.repository.repository,
      repositoryId: release.repository.id,
      id: release.id,
      literalTag: release.literalTag,
      draft: release.isDraft,
      prerelease: release.isPrerelease,
      commit: release.commit,
      attachmentId: switch (acquisition) {
        GithubAttachmentAcquisition attachment => attachment.id,
        _ => null,
      },
      attachmentName: switch (acquisition) {
        GithubAttachmentAcquisition attachment => attachment.name,
        _ => null,
      },
      attachmentDigest: switch (acquisition) {
        GithubAttachmentAcquisition attachment => attachment.digest,
        _ => null,
      },
    );
  }

  final String repositoryHost;
  final String repositoryName;
  final int repositoryId;
  final int id;
  final String literalTag;
  final bool draft;
  final bool prerelease;
  final String? commit;
  final int? attachmentId;
  final String? attachmentName;
  final String? attachmentDigest;

  Map<String, Object?> toEvidenceJson() => {
    'provider': {'host': repositoryHost, 'repositoryId': repositoryId},
    'release': {
      'id': id,
      'literalTag': literalTag,
      'draft': draft,
      'prerelease': prerelease,
      'commit': commit,
    },
    if (attachmentId != null)
      'attachment': {
        'id': attachmentId,
        'releaseId': id,
        'name': attachmentName,
        'digest': attachmentDigest,
      },
  };
}

final class _PackCandidate {
  const _PackCandidate({
    required this.type,
    required this.name,
    required this.path,
    this.originalPath,
    this.migrated = false,
    this.provenance,
    this.relativePath,
    this.derivedArtifacts = const [],
    required this.profile,
    required this.digest,
    required this.extraFolders,
    required this.origin,
    this.admissionError,
    this.discoveryRoot,
    this.discoveryGroup,
    this.historicalInstallation,
  });

  final PackResourceType type;
  final String name;
  final String path;
  final String? originalPath;
  final bool migrated;
  final AcquisitionProvenance? provenance;
  final String? relativePath;
  final List<ManagedDerivedArtifact> derivedArtifacts;
  final NativeAgentProfile? profile;
  final String digest;
  final Set<String> extraFolders;
  final Map<String, Object?> origin;
  final String? admissionError;
  final String? discoveryRoot;
  final String? discoveryGroup;
  final InstallationRecord? historicalInstallation;
}
