import 'dart:io';

import 'package:file/file.dart';
import 'package:logsmith/logsmith.dart';
import 'package:mamba/mamba.dart';

import '../diagnostics/app_diagnostics.dart';
import '../harness/harness_catalog.dart';
import '../installation/acquisition_model.dart';
import '../services/lifecycle_state_service.dart';
import 'pack_configuration.dart';
import 'pack_models.dart';
import 'pack_requests.dart';
import 'pack_selection.dart';
import 'pack_state.dart';

/// The shared operation support of the pack lifecycle lanes.
///
/// The support owns the collaborators and the small decision-free helpers
/// that the install pipeline and the lane operations share: context and
/// configuration resolution, plan confirmation and mutation publication,
/// prompt delegation, record queries, snapshot bookkeeping, and result
/// assembly. The service facade and the extracted operation modules all
/// delegate through this one seam.
final class PackOperationSupport {
  const PackOperationSupport({
    required this.fileSystem,
    required this.lifecycleState,
    required this.stateSerializer,
    required this.prompts,
    this.log,
  });

  final FileSystem fileSystem;
  final LifecycleStateService lifecycleState;
  final PackStateSerializer stateSerializer;
  final PackPrompts prompts;
  final AppDiagnostics? log;

  LifecycleContext context(PackLifecycleRequest request) => resolveContext(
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
  LifecycleContext resolveContext({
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
    fileSystem: fileSystem,
  );

  PackConfiguration loadConfiguration(
    PackLifecycleRequest request,
    LifecycleContext context,
  ) => loadPackConfiguration(
    context: context,
    environment: request.environment,
    configPath: request.configPath,
    scope: request.scope,
  );

  /// The configuration of one pack scope.
  ///
  /// The explicit home directory of the request discovers the user
  /// configuration: the environment never overrides it.
  PackConfiguration loadPackConfiguration({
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
        fileSystem: fileSystem,
      );
    } on PackConfigurationException catch (error) {
      throw MambaException(
        'Configuration validation failed for ${error.configPath}:\n${error.message}',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
  }

  Future<T> publishPackMutation<T>(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackDefinition pack,
    Future<T> Function() body,
  ) {
    if (request.dryRun) return body();
    return lifecycleState.runMutation(
      context: context,
      packKeys: {pack.key, ?request.to},
      body: body,
    );
  }

  Future<void> confirmPlan(PackLifecycleRequest request, PackPlan plan) async {
    final review = request.planReview;
    if (request.yes ||
        request.dryRun ||
        (review == null && !request.interactive)) {
      return;
    }
    if (review == null) stdout.writeln(plan.renderText());
    final log = this.log ?? AppDiagnostics.sharedSilent;
    log.info(
      'pack plan review presented',
      attrs: {
        'event': 'pack.plan.presented',
        'operation': request.operation.name,
        'plan_id': plan.planId,
        'resource_count': plan.resources.length,
        'scope': request.scope?.name,
        'harness': request.target,
      },
    );
    final approved =
        await (review?.call(plan) ??
            promptYesNo('Apply this reviewed pack ${request.operation.name}?'));
    log.info(
      'pack plan approval decided',
      attrs: {
        'event': 'pack.plan.approval_decided',
        'operation': request.operation.name,
        'plan_id': plan.planId,
        'resource_count': plan.resources.length,
        'approved': approved,
      },
    );
    if (!approved) {
      log.info(
        'pack plan cancelled',
        attrs: {
          'event': 'pack.plan.cancelled',
          'operation': request.operation.name,
          'plan_id': plan.planId,
          'resource_count': plan.resources.length,
        },
      );
      throw MambaException(
        'Operation cancelled; no pack or installation state was published.',
        exitCode: PackProcessStatus.cancelled.code,
      );
    }
  }

  Future<bool> promptYesNo(String label) async {
    final injected = prompts.confirmation;
    if (injected != null) return injected(label);
    return false;
  }

  Future<List<int>?> promptMultiChoice(
    String label,
    List<String> choices, {
    List<int> defaults = const <int>[],
  }) async {
    final injected = prompts.multiChoice;
    if (injected != null) return injected(label, choices, defaults);
    return null;
  }

  Future<String?> promptChoice(String label, List<String> choices) async {
    final injected = prompts.choice;
    if (injected != null) return injected(label, choices);
    return null;
  }

  List<InstallationRecord> packRecords(
    LifecycleContext context,
    String packKey,
    PackResourceType type,
  ) => lifecycleState
      .records(context)
      .where(
        (record) =>
            record.origin['packKey'] == packKey &&
            record.origin['resourceType'] == recordTypeOf(type).name,
      )
      .toList();

  List<InstallationRecord> targetedRecords(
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

  /// The record type that owns the resources of one pack type.
  ///
  /// A supported skill-backed Prompt is published through the native Skill
  /// installation, so it keeps the Skill ownership record.
  static PackResourceType recordTypeOf(PackResourceType type) =>
      type == PackResourceType.prompt ? PackResourceType.skill : type;

  /// The native Agent profile a `--target` selection names, or null when the
  /// target is absent or not an Agent harness.
  static NativeAgentProfile? targetAgentProfile(String? target) =>
      switch (target) {
        'claude' => NativeAgentProfile.claude,
        'codex' => NativeAgentProfile.codex,
        'pi' => NativeAgentProfile.piCommon,
        'antigravity' => NativeAgentProfile.antigravity,
        _ => null,
      };

  /// The requested installation targets of a request.
  ///
  /// The request target wins over the pack targets, and the pack targets win
  /// over the configured targets. The resolution never asks: an interactive
  /// installation asks for its target later.
  List<String> requestedTargets(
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
  List<String> validationTargets(
    PackLifecycleRequest request,
    PackDefinition pack,
    PackConfiguration configuration,
  ) {
    final targets = requestedTargets(request, pack, configuration);
    if (targets.isEmpty ||
        targets.any(
          (target) =>
              target != 'shared' &&
              !HarnessCatalog.instance.skillInstallationTargets.any(
                (id) => id.wireName == target,
              ),
        )) {
      throw MambaException(
        'Skill installation requires an explicit ${skillTargetChoices().join(', ')} '
        '--target/configuration choice.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    return targets;
  }

  /// The Skill targets a pack installation may name, catalog-driven.
  List<String> skillTargetChoices() => <String>[
    ...skillHarnessTargetChoices(),
    'shared',
  ];

  /// The harness Skill targets a pack installation may name.
  List<String> skillHarnessTargetChoices() => <String>[
    for (final id in HarnessCatalog.instance.skillInstallationTargets)
      id.wireName,
  ];

  Map<String, Object?> contextJson(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
  ) => packContextJson(
    scope: context.scope,
    projectRoot: context.projectRoot,
    target: request.target,
    configPath: configuration.configPath,
  );

  Map<String, Object?> sourceJson(
    PackDefinition pack,
    AcquisitionProvenance provenance,
  ) => packSourceJson(pack, provenance);

  Map<String, Object?> trackJson(PackTrack track) => packTrackJson(track);

  PackState packState(LifecycleContext context) =>
      PackState(fileSystem: fileSystem, stateDirectory: context.stateRoot());

  String? recordSnapshots(
    LifecycleContext context,
    String packKey,
    PackCandidate candidate,
  ) {
    final records = packRecords(context, packKey, candidate.type)
        .where(
          (record) =>
              record.name == candidate.name && record.lifecycle == 'live',
        )
        .toList();
    return stateSerializer.recordSnapshots(
      state: packState(context),
      records: records,
    );
  }

  String? currentSnapshotRef(
    LifecycleContext context,
    InstallationRecord record,
  ) => stateSerializer.currentSnapshotRef(
    state: packState(context),
    record: record,
  );

  RecordedSnapshot recordEditedSnapshot(
    LifecycleContext context,
    InstallationRecord record,
  ) => stateSerializer.recordEditedSnapshot(
    state: packState(context),
    record: record,
  );

  RecordedSnapshot recordSnapshot(
    LifecycleContext context,
    InstallationRecord record,
  ) =>
      stateSerializer.recordSnapshot(state: packState(context), record: record);

  bool isSourceLink(
    LifecycleContext context,
    String packKey,
    PackCandidate candidate,
  ) => packCandidateIsSourceLink(
    packRecords(context, packKey, candidate.type),
    candidate.name,
  );

  void persistPackOperation({
    required LifecycleContext context,
    required PackPlan plan,
    required List<PackResourceResult> results,
    required String outcome,
    required String packKey,
    required PackResourceType type,
    AcquisitionProvenance? provenance,
    List<PackCandidate> candidates = const <PackCandidate>[],
    bool noSave = false,
  }) {
    final live = packRecords(
      context,
      packKey,
      type,
    ).where((record) => record.lifecycle == 'live');
    stateSerializer.persistPackOperation(
      state: packState(context),
      scope: context.scope,
      plan: plan,
      results: results,
      outcome: outcome,
      packKey: packKey,
      resourceType: type.name,
      provenance: provenance,
      liveRecords: live,
      candidates: [
        for (final candidate in candidates)
          PackOperationApprovalCandidate(
            name: candidate.name,
            extraFolders: candidate.extraFolders,
          ),
      ],
      noSave: noSave,
    );
  }

  PackResourceResult result(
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

  static String recordMethod(ArtifactKind kind) => switch (kind) {
    ArtifactKind.skillCanonical => 'canonical',
    ArtifactKind.skillLink => 'source-link',
    _ => 'copy',
  };

  static String methodName(String value) =>
      value == 'source-link' ? 'sourceLink' : value;
}
