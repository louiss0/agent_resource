import 'dart:convert';
import 'dart:io';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:logsmith/logsmith.dart';
import 'package:mamba/mamba.dart';

import 'acquisition_service.dart';
import '../diagnostics/app_diagnostics.dart';

import '../authoring/authoring_receipt.dart';
import '../mcp/mcp_types.dart';
import '../plugin/plugin_import_inventory.dart';
import '../plugin/plugin_import_mapping.dart';
import '../plugin/plugin_import_model.dart';
import '../plugin/plugin_package_emitter.dart';
import '../plugin/plugin_package_paths.dart';
import '../plugin/plugin_package_source.dart';
import '../plugin/plugin_package_validator.dart';
import '../plugin/plugin_scaffold_plan.dart';
import '../plugin/plugin_target.dart';
import '../plugin/remote_contract.dart';
import '../plugin/remote_import_source.dart';
import '../plugin/remote_provider_http.dart';
import '../plugin/remote_provider_profile.dart';
import '../plugin/remote_snapshot_document.dart';
import '../plugin/remote_snapshot_store.dart';
import '../plugin/remote_source_resolver.dart';
import '../skill_validation.dart';
import 'guided_authoring_service.dart';
import 'lifecycle_state_service.dart';
import 'plugin_publication_service.dart';
import 'remote_import_acquisition_service.dart';

/// The component sources the scaffold component-decision question offers.
enum PluginComponentDecision { fresh, imports, both }

/// The pre-answered inputs of one `plugin scaffold` invocation.
///
/// Every field is optional: a supplied value skips its question, and every
/// supplied value is validated exactly as a typed answer is. There is no
/// noninteractive content input — the component decision and every content
/// question always require the guided flow.
final class PluginScaffoldRequest {
  const PluginScaffoldRequest({
    this.target,
    this.name,
    this.parent,
    this.dryRun = false,
    this.showContent = false,
    this.apply = false,
    this.planId,
    this.yes = false,
  });

  /// The pre-answered package target.
  final PluginTarget? target;

  /// The pre-answered manifest name, validated against the selected target.
  final String? name;

  /// The pre-answered parent directory.
  final String? parent;

  /// Whether the plan is printed without review.
  final bool dryRun;

  /// Whether the proposed file contents are disclosed.
  final bool showContent;

  /// Whether the reviewed plan is applied. Requires [planId]; the command
  /// enforces the pairing before the service runs.
  final bool apply;

  /// The reviewed plan identity the caller expects. A stale identity is
  /// refused after replanning, never repaired.
  final String? planId;

  /// Whether the final publication confirmation is skipped. It never
  /// substitutes for any content decision.
  final bool yes;
}

/// The result of one `plugin scaffold` run.
///
/// [outcome] is `planned` for a dry run or a declined review, `published`
/// for a verified placement, and `recovery-required` for an uncertain
/// placement that needs reviewed recovery — never a success. [plan]
/// carries the read-only plan and [displayContent] the proposed bytes when
/// the operator asked for `--show-content`.
final class PluginScaffoldOutcome {
  const PluginScaffoldOutcome({
    required this.command,
    required this.outcome,
    required this.data,
    required this.diagnostics,
    required this.plan,
    this.displayContent,
  });

  /// The canonical command name.
  final String command;

  /// The outcome spelling: `planned`, `published` or `recovery-required`.
  final String outcome;

  /// The report data of the versioned envelope.
  final Map<String, Object?> data;

  /// Value-free diagnostics of the run.
  final List<Map<String, Object?>> diagnostics;

  /// The read-only plan of the run.
  final PluginScaffoldPlan plan;

  /// The proposed file contents when `--show-content` was supplied, with
  /// credential-bearing values redacted; null otherwise.
  final Map<String, String>? displayContent;
}

/// Runs the interactive `plugin scaffold` flow.
///
/// The service owns the guided flow of spec section 4: the required questions
/// (target, manifest name, parent directory, component decision) in order,
/// then the fresh-authoring collection for Skills, MCP servers and the
/// opt-in metadata group. Every answer is validated when given; a null answer
/// cancels the session with exit code 7 and no re-ask loops follow a
/// cancellation.
///
/// Planning is read-only: the authored core is emitted into private in-memory
/// bytes and observed into a stable plan identity. A dry run, a declined
/// review and every pre-placement refusal write no destination, staging,
/// plan store, backup or log. Only a confirmed run publishes: the verified
/// no-replace primitive stages the exact reviewed bytes beside the
/// destination and moves them without replacement, then the authoring
/// receipt is recorded and the consumed remote snapshots are cleaned up.
///
/// Interactive behavior arrives through the injected [ask]/[confirm]/
/// [presentReview]/[terminal] callbacks; this service never imports prompt
/// components.
interface class PluginScaffoldService {
  factory PluginScaffoldService({
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    PluginPackageEmitter emitter = const PluginPackageEmitter(),
    GuidedValueRequest? ask,
    GuidedConfirmationRequest? confirm,
    void Function(String)? presentReview,
    bool Function()? terminal,
    RemoteImportAcquisitionService? remoteImports,
    RemoteSnapshotStore? remoteSnapshots,
    RemoteProviderHttpClient? remoteHttp,
    PluginPublicationService? publication,
    Map<String, String>? environment,
    AppDiagnostics? log,
    AcquisitionService? acquisition,
  }) {
    final http = remoteHttp ?? const RemoteProviderHttp();
    final env = environment ?? Platform.environment;
    return PluginScaffoldService._(
      fileSystem,
      emitter,
      ask,
      confirm,
      presentReview,
      terminal,
      remoteImports ??
          RemoteImportAcquisitionService(
            fileSystem: fileSystem,
            http: http,
            environment: env,
            log: log,
            acquisition:
                acquisition ??
                AcquisitionService(fileSystem: fileSystem, log: log),
          ),
      remoteSnapshots ?? RemoteSnapshotStore(fileSystem: fileSystem, log: log),
      http,
      publication ?? PluginPublicationService(fileSystem: fileSystem, log: log),
      env,
      log ?? AppDiagnostics.sharedSilent,
    );
  }

  PluginScaffoldService._(
    this._fileSystem,
    this._emitter,
    this._ask,
    this._confirm,
    this._presentReview,
    this._terminal,
    this._remoteImports,
    this._remoteSnapshots,
    this._remoteHttp,
    this._publication,
    this._environment,
    this._log,
  );

  final fslib.FileSystem _fileSystem;
  final PluginPackageEmitter _emitter;
  final GuidedValueRequest? _ask;
  final GuidedConfirmationRequest? _confirm;
  final void Function(String)? _presentReview;
  final bool Function()? _terminal;
  final RemoteImportAcquisitionService _remoteImports;
  final RemoteSnapshotStore _remoteSnapshots;
  final RemoteProviderHttpClient _remoteHttp;
  final PluginPublicationService _publication;
  final Map<String, String> _environment;
  final AppDiagnostics _log;
  LifecycleContext? _remoteContext;

  /// The file system of the scaffold flow.
  fslib.FileSystem get fileSystem => _fileSystem;

  /// Whether the session of the process has a usable terminal.
  bool get hasTerminal => _terminal?.call() ?? _processHasTerminal();

  /// The question that collects a free-text answer.
  GuidedValueRequest? get valueQuestion => _ask;

  /// The question that collects a yes/no decision.
  GuidedConfirmationRequest? get confirmation => _confirm;

  /// Runs the guided scaffold flow and returns the run outcome.
  ///
  /// A dry run stops at the plan: it never reviews and never confirms.
  /// Every other run reviews the plan — the value-free review summary is
  /// disclosed through [presentReview] and offered for publication
  /// confirmation; [PluginScaffoldRequest.yes] skips only the confirmation
  /// question, never the disclosure. An `apply` run first replans and
  /// compares the supplied [PluginScaffoldRequest.planId] with the
  /// recomputed identity; a stale token is refused with the current
  /// identity, never repaired. A confirmed run publishes the reviewed
  /// package through the verified no-replace primitive: remote imports
  /// bind only the reviewed private snapshots — never a re-fetch — and
  /// every pre-placement refusal or failure leaves the filesystem as
  /// found. A verified placement writes the authoring receipt and cleans
  /// the consumed snapshots; an uncertain placement is reported as
  /// `recovery-required`, never as success.
  Future<PluginScaffoldOutcome> scaffold(PluginScaffoldRequest request) async {
    final started = Stopwatch()..start();
    _log.info(
      'plugin scaffold started',
      attrs: {
        'event': 'plugin.scaffold.started',
        'operation': request.apply ? 'apply' : 'scaffold',
        'dry_run': request.dryRun,
        if (request.name != null) 'plugin': request.name,
        if (request.target != null) 'harness': request.target!.name,
      },
    );
    try {
      final outcome = await _scaffold(request);
      final recovery = outcome.outcome == 'recovery-required';
      final record = outcome.outcome == 'published'
          ? _log.success
          : recovery
          ? _log.warning
          : _log.info;
      record(
        'plugin scaffold ${outcome.outcome}',
        attrs: {
          'event': recovery
              ? 'plugin.scaffold.recovery_required'
              : 'plugin.scaffold.completed',
          'plugin': _fileSystem.path.basename(outcome.plan.destination),
          'harness': outcome.plan.target.name,
          'operation': outcome.outcome == 'published' ? 'publish' : 'scaffold',
          'plan_id': outcome.plan.planId,
          'outcome': outcome.outcome,
          'duration_ms': started.elapsedMilliseconds,
        },
      );
      return outcome;
    } on Object catch (error) {
      final refused = error is MambaException;
      final record = refused ? _log.warning : _log.failure;
      record(
        'plugin scaffold ${refused ? 'refused' : 'failed'}',
        attrs: {
          'event': refused
              ? 'plugin.scaffold.refused'
              : 'plugin.scaffold.failed',
          'operation': request.apply ? 'apply' : 'scaffold',
          if (request.name != null) 'plugin': request.name,
          if (request.target != null) 'harness': request.target!.name,
          'failure_category': _pluginFailureCategory(error),
          'duration_ms': started.elapsedMilliseconds,
        },
      );
      rethrow;
    }
  }

  Future<PluginScaffoldOutcome> _scaffold(PluginScaffoldRequest request) async {
    if (!hasTerminal) {
      throw MambaException(
        'plugin scaffold requires a usable terminal; there is no '
        'noninteractive content mode.',
        exitCode: 4,
      );
    }
    if (request.apply && request.planId == null) {
      throw MambaException(
        '--apply requires the reviewed --plan-id.',
        exitCode: 4,
      );
    }
    final target = await _resolveTarget(request.target);
    final descriptor = PluginTargetDescriptor.of(target);
    final name = await _resolveName(request.name, descriptor);
    final parent = await _resolveParent(request.parent);
    final decision = await _resolveComponentDecision();
    final collected = await _collectSource(
      decision,
      name,
      descriptor,
      apply: request.apply,
    );
    final package = _emitter.emit(collected.source, target);
    _log.success(
      'plugin package created',
      attrs: {
        'event': 'plugin.package.created',
        'plugin': name,
        'harness': target.name,
        'operation': 'scaffold',
        'file_count': package.files.length,
        'skill_count': collected.source.skills.length,
        'mcp_server_count': collected.source.mcpServers.length,
      },
    );
    final plan = PluginScaffoldPlan.build(
      destination: _fileSystem.path.join(parent, name),
      target: target,
      package: package,
      imports: collected.importObservation,
      remoteSnapshots: collected.remoteSnapshots,
    );
    if (request.dryRun) {
      return _outcome(request, plan, collected, descriptor);
    }

    // Review binding (spec section 5): approval binds the observations.
    // The plan identity is recomputed from the replanned observations and
    // the planned bytes, so a supplied token that no longer matches is
    // stale — the current identity is reported, never repaired.
    if (request.apply && request.planId != plan.planId) {
      throw MambaException(
        'The supplied plan ID is stale; the current plan is ${plan.planId}. '
        'Review the current plan and apply it with '
        '--plan-id ${plan.planId}.',
        exitCode: 4,
      );
    }

    // --yes skips only the confirmation question; the value-free review
    // summary is still disclosed before publication.
    final bool confirmed;
    _log.info(
      'plugin publication approval requested',
      attrs: {
        'event': 'plugin.publication.approval_requested',
        'plugin': name,
        'harness': target.name,
        'operation': 'publish',
        'plan_id': plan.planId,
        'publication_unit': 'plugin_package',
      },
    );
    if (request.yes) {
      _presentReview?.call(_reviewSummary(plan, collected, descriptor));
      confirmed = true;
    } else {
      confirmed = await _confirmPublication(plan, collected, descriptor);
    }
    _log.info(
      'plugin publication approval decided',
      attrs: {
        'event': 'plugin.publication.approval_decided',
        'plugin': name,
        'harness': target.name,
        'operation': 'publish',
        'plan_id': plan.planId,
        'publication_unit': 'plugin_package',
        'approved': confirmed,
      },
    );
    if (!confirmed) {
      if (request.apply) {
        throw MambaException(
          'The publication was cancelled; no output was written. The '
          'reviewed plan ${plan.planId} remains valid for a later '
          '--apply --plan-id.',
          exitCode: 7,
        );
      }
      return _outcome(
        request,
        plan,
        collected,
        descriptor,
        publication: 'declined',
      );
    }

    // Publication (spec section 5): the verified no-replace primitive
    // stages the exact reviewed bytes beside the destination, revalidates
    // the staged tree against the target shape, rechecks every reviewed
    // remote snapshot offline, re-checks occupancy and moves without
    // replacement. Every refusal or pre-placement failure throws and
    // leaves the filesystem as found; only a verified placement writes
    // the receipt and cleans the consumed snapshots.
    final publication = await _publication.publish(
      PluginPublicationRequest(
        destination: plan.destination,
        package: plan.package,
        expected: plan.files,
        validateStaged: (stagedRoot) async {
          _validateStagedPackage(stagedRoot, plan);
          await _recheckRemoteSnapshots(plan);
        },
      ),
    );
    if (publication.status == PluginPublicationStatus.uncertain) {
      return _outcome(
        request,
        plan,
        collected,
        descriptor,
        outcome: 'recovery-required',
        publication: <String, Object?>{
          'status': 'uncertain',
          'detail': publication.detail,
          if (publication.stagedPath != null)
            'stagedPath': publication.stagedPath,
        },
        writes: true,
      );
    }
    return _publishedOutcome(request, plan, collected, descriptor);
  }

  // -------------------------------------------------------------------------
  // Review and staged revalidation (spec section 5)

  /// Asks the final publication confirmation.
  ///
  /// The review summary is value-free: destination, target, plan identity,
  /// file observations, component names, import accounts and remote
  /// snapshot pins — never file content, credentials, environment values
  /// or signed locators.
  Future<bool> _confirmPublication(
    PluginScaffoldPlan plan,
    _CollectedComponents collected,
    PluginTargetDescriptor descriptor,
  ) async {
    final confirm = _confirm;
    if (confirm == null) {
      throw MambaException(
        'plugin scaffold needs a usable terminal to confirm publication.',
        exitCode: 4,
      );
    }
    return confirm(_reviewSummary(plan, collected, descriptor));
  }

  /// The value-free review summary shown before the publication
  /// confirmation.
  String _reviewSummary(
    PluginScaffoldPlan plan,
    _CollectedComponents collected,
    PluginTargetDescriptor descriptor,
  ) {
    final source = collected.source;
    final report = collected.importReport;
    final lines = <String>[
      'Publish the reviewed plugin package?',
      '  target: ${plan.target.name}',
      '  destination: ${plan.destination}',
      '  plan: ${plan.planId}',
      '  manifest: ${descriptor.manifestPath}',
      '  files: ${plan.files.length}',
      for (final file in plan.files)
        '    ${file.path} (${file.byteLength} bytes, sha256 ${file.sha256})',
      '  skills: '
          '${source.skills.isEmpty ? 'none' : source.skills.map((PluginSkill skill) => skill.name).join(', ')}',
      '  mcpServers: '
          '${source.mcpServers.isEmpty ? 'none' : source.mcpServers.map((PluginMcpServer server) => server.name).join(', ')}',
      '  sources: ${collected.decision.name}',
    ];
    if (report != null) {
      final approvals = report.components.fold<int>(
        0,
        (count, component) => count + component.approvals.length,
      );
      final refusals = report.components.fold<int>(
        0,
        (count, component) => count + component.refusals.length,
      );
      lines.add(
        '  imports: ${report.components.length} components, '
        '$approvals approvals, $refusals refusals, '
        '${report.unsupported.length} unsupported',
      );
    }
    for (final snapshot in plan.remote) {
      lines.add(
        '  remote snapshot: ${snapshot.snapshotId} '
        '(manifest ${snapshot.digest})',
      );
    }
    return lines.join('\n');
  }

  /// The outcome of one verified placement: the authoring receipt is
  /// recorded and every consumed remote snapshot is cleaned up. A receipt
  /// or cleanup failure never unpublishes the verified tree — it is
  /// reported as pending work on an otherwise published outcome.
  Future<PluginScaffoldOutcome> _publishedOutcome(
    PluginScaffoldRequest request,
    PluginScaffoldPlan plan,
    _CollectedComponents collected,
    PluginTargetDescriptor descriptor,
  ) async {
    final diagnostics = <Map<String, Object?>>[];
    var receiptId = authoringReceiptId(plan.planId, plan.destination);
    var recordingPending = false;
    try {
      receiptId = _writePublicationReceipt(plan);
    } on Object {
      recordingPending = true;
      diagnostics.add(<String, Object?>{
        'code': 'PLUGIN_SCAFFOLD_RECEIPT_PENDING',
        'category': 'advisory',
        'severity': 'warning',
        'field': 'receipt',
        'message':
            'The package was published but its authoring receipt could not '
            'be recorded; recording is pending.',
      });
    }
    final cleanup = await _cleanupRemoteSnapshots(plan, diagnostics);
    return _outcome(
      request,
      plan,
      collected,
      descriptor,
      outcome: 'published',
      publication: <String, Object?>{
        'status': 'published',
        'receiptId': receiptId,
        'recordingPending': recordingPending,
        'snapshotCleanup': cleanup,
      },
      writes: true,
      diagnostics: diagnostics,
    );
  }

  /// Writes the authoring receipt of one verified placement.
  ///
  /// The receipt is authoring evidence only: it records the plan, the
  /// published location and the honest provenance of the output. It is
  /// never an installation, adoption, activation or retirement record.
  String _writePublicationReceipt(PluginScaffoldPlan plan) {
    final context = _lifecycleContext();
    final state = LifecycleStateService(io: LifecycleIO(fs: _fileSystem));
    final receiptId = authoringReceiptId(plan.planId, plan.destination);
    writeAuthoringReceipt(
      state: state,
      stateRoot: context.stateRoot(),
      document: authoringReceiptDocument(
        receiptId: receiptId,
        planId: plan.planId,
        operation: 'pluginScaffold',
        kind: 'pluginPackage',
        profile: plan.target.name,
        target: plan.destination,
        root: _fileSystem.path.dirname(plan.destination),
        form: _fileSystem.path.basename(plan.destination),
      ),
    );
    return receiptId;
  }

  /// Removes every reviewed remote snapshot whose content was consumed by
  /// the verified placement. A removal failure is reported per snapshot —
  /// the retained snapshot expires on its own — and never unpublishes.
  Future<List<Map<String, Object?>>> _cleanupRemoteSnapshots(
    PluginScaffoldPlan plan,
    List<Map<String, Object?>> diagnostics,
  ) async {
    if (plan.remote.isEmpty) return const <Map<String, Object?>>[];
    final context = _lifecycleContext();
    final cleanup = <Map<String, Object?>>[];
    for (final observation in plan.remote) {
      try {
        await _remoteSnapshots.remove(context, observation.snapshotId);
        _log.debug(
          'plugin remote snapshot released',
          attrs: {
            'event': 'plugin.snapshot.cleanup_completed',
            'snapshot_id': observation.snapshotId,
            'outcome': 'removed',
          },
        );
        cleanup.add(<String, Object?>{
          'snapshotId': observation.snapshotId,
          'removed': true,
        });
      } on Object catch (error) {
        cleanup.add(<String, Object?>{
          'snapshotId': observation.snapshotId,
          'removed': false,
          'reason': '$error',
        });
        diagnostics.add(<String, Object?>{
          'code': 'PLUGIN_SCAFFOLD_SNAPSHOT_CLEANUP_FAILED',
          'category': 'advisory',
          'severity': 'warning',
          'field': 'remoteSnapshots',
          'message':
              'The reviewed remote snapshot ${observation.snapshotId} '
              'could not be removed after publication; it was retained.',
        });
      }
    }
    return cleanup;
  }

  /// Rechecks every reviewed remote snapshot offline immediately before
  /// placement: the fail-closed store read re-verifies every staged byte
  /// against the manifest, and the manifest digest must still be the one
  /// the plan reviewed. A missing, changed, expired or unverifiable
  /// snapshot refuses publication; there is never a re-fetch.
  Future<void> _recheckRemoteSnapshots(PluginScaffoldPlan plan) async {
    if (plan.remote.isEmpty) return;
    final context = _lifecycleContext();
    for (final observation in plan.remote) {
      final snapshot = await _remoteSnapshots.read(
        context,
        observation.snapshotId,
      );
      if (snapshot.document.digest != observation.digest) {
        _log.warning(
          'plugin remote snapshot evidence changed',
          attrs: {
            'event': 'plugin.snapshot.changed_refused',
            'snapshot_id': observation.snapshotId,
            'outcome': 'changed_evidence',
            'failure_category': 'changed_upstream_evidence',
          },
        );
        throw MambaException(
          'The reviewed remote snapshot ${observation.snapshotId} changed '
          'since the plan was reviewed; a fresh review is required.',
          exitCode: 4,
        );
      }
    }
  }

  /// Revalidates the staged package tree against the selected target's
  /// shape before the no-replace move.
  ///
  /// The publication service has already proven the staged bytes equal the
  /// reviewed observations; this check runs the same
  /// [PluginPackageValidator] `plugin validate` uses over the staged root.
  /// Validation never executes package content and makes no compatibility
  /// claim.
  void _validateStagedPackage(String stagedRoot, PluginScaffoldPlan plan) {
    _log.info(
      'plugin validation started',
      attrs: {
        'event': 'plugin.validation.started',
        'harness': plan.target.name,
        'operation': 'publish',
        'plan_id': plan.planId,
        'phase': 'staged',
      },
    );
    final report = PluginPackageValidator(fileSystem: _fileSystem)
        .validate(stagedRoot, plan.target);
    final errors = <ValidationDiagnostic>[
      for (final diagnostic in report.diagnostics)
        if (diagnostic.severity == DiagnosticSeverity.error) diagnostic,
    ];
    if (errors.isNotEmpty) {
      _log.warning(
        'plugin validation refused',
        attrs: {
          'event': 'plugin.validation.refused',
          'harness': plan.target.name,
          'operation': 'publish',
          'plan_id': plan.planId,
          'phase': 'staged',
          'failure_category': 'specification',
          'finding_count': errors.length,
          'outcome': 'invalid',
        },
      );
      throw MambaException(
        'The staged package fails ${plan.target.name} package '
        'validation: ${errors.map((diagnostic) => diagnostic.code).join(', ')}.',
        exitCode: 2,
      );
    }
    _log.success(
      'plugin validation completed',
      attrs: {
        'event': 'plugin.validation.completed',
        'harness': plan.target.name,
        'operation': 'publish',
        'plan_id': plan.planId,
        'phase': 'staged',
        'outcome': 'valid',
      },
    );
  }

  // -------------------------------------------------------------------------
  // Required questions (spec section 4.1)

  Future<PluginTarget> _resolveTarget(PluginTarget? supplied) async {
    if (supplied != null) return supplied;
    final answer = (await _question(
      'Plugin target (portable, claude, antigravity):',
    )).trim().toLowerCase();
    for (final target in PluginTarget.values) {
      if (target.name == answer) return target;
    }
    throw MambaException(
      'Unknown plugin target "$answer". Expected portable, claude or '
      'antigravity.',
      exitCode: 2,
    );
  }

  Future<String> _resolveName(
    String? supplied,
    PluginTargetDescriptor descriptor,
  ) async {
    final candidate =
        supplied ??
        await _question('Plugin manifest name (${descriptor.nameRule}):');
    final name = candidate.trim();
    final error = descriptor.nameError(name);
    if (error != null) throw MambaException(error, exitCode: 2);
    return name;
  }

  Future<String> _resolveParent(String? supplied) async {
    if (supplied != null) return _resolveParentPath(supplied);
    final cwd = _fileSystem.currentDirectory.path;
    if (await _gate('Use $cwd as the parent directory?')) {
      return _resolveParentPath(cwd);
    }
    return _resolveParentPath(
      await _question('Parent directory for the package:'),
    );
  }

  /// Resolves [raw] to an absolute, normalized directory that exists.
  ///
  /// The same validation applies to a `--parent` pre-answer and a typed
  /// answer: relative paths resolve against the working directory and the
  /// result must be an existing directory.
  String _resolveParentPath(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw MambaException(
        'The parent directory must not be blank.',
        exitCode: 2,
      );
    }
    final absolute = _fileSystem.path.normalize(
      _fileSystem.path.absolute(trimmed),
    );
    if (_fileSystem.typeSync(absolute, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw MambaException(
        'The parent directory "$absolute" does not exist or is not a '
        'directory.',
        exitCode: 2,
      );
    }
    return absolute;
  }

  Future<PluginComponentDecision> _resolveComponentDecision() async {
    final answer = (await _question(
      'Component source — fresh authoring, imports, or both:',
    )).trim().toLowerCase();
    return switch (answer) {
      'fresh' => PluginComponentDecision.fresh,
      'imports' => PluginComponentDecision.imports,
      'both' => PluginComponentDecision.both,
      _ => throw MambaException(
        'Unknown component source "$answer". Expected fresh, imports or '
        'both.',
        exitCode: 2,
      ),
    };
  }

  // -------------------------------------------------------------------------
  // Component collection (spec section 4.2 onward)

  /// Collects the authored core for the selected component decision.
  ///
  /// `imports` and `both` admit explicit local sources (Skill directories,
  /// Pack directories and named native MCP files), inventory them without
  /// selecting, and map each explicitly selected component through its
  /// per-field decisions. `both` then layers fresh authoring on top; the
  /// merge refuses any name claimed by two selections.
  ///
  /// An apply run binds remote sources to the reviewed private snapshots
  /// only — never a provider re-fetch — so the replanned observations are
  /// exactly what the plan identity reviewed.
  Future<_CollectedComponents> _collectSource(
    PluginComponentDecision decision,
    String name,
    PluginTargetDescriptor descriptor, {
    bool apply = false,
  }) async {
    switch (decision) {
      case PluginComponentDecision.fresh:
        return _CollectedComponents(
          source: await _collectFresh(name, descriptor),
          decision: decision,
        );
      case PluginComponentDecision.imports:
        final imports = await _collectImports(descriptor, apply: apply);
        final merged = mergePluginComponents(
          const PluginImportMergeInput(),
          <PluginImportMergeInput>[imports.merge],
        );
        return _CollectedComponents(
          source: PluginPackageSource(
            metadata: await _collectMetadata(name),
            skills: merged.skills,
            mcpServers: merged.mcpServers,
            supportingFiles: merged.supportingFiles,
          ),
          decision: decision,
          importReport: imports.report,
          importObservations: imports.observations,
          remoteSnapshots: imports.remoteSnapshots,
        );
      case PluginComponentDecision.both:
        final imports = await _collectImports(descriptor, apply: apply);
        final freshSkills = await _collectSkills();
        final freshServers = await _collectMcpServers(descriptor);
        final merged = mergePluginComponents(
          PluginImportMergeInput(skills: freshSkills, mcpServers: freshServers),
          <PluginImportMergeInput>[imports.merge],
        );
        return _CollectedComponents(
          source: PluginPackageSource(
            metadata: await _collectMetadata(name),
            skills: merged.skills,
            mcpServers: merged.mcpServers,
            supportingFiles: merged.supportingFiles,
          ),
          decision: decision,
          importReport: imports.report,
          importObservations: imports.observations,
          remoteSnapshots: imports.remoteSnapshots,
        );
    }
  }

  /// Admits one reviewed remote snapshot through the same inventory and
  /// mapping pipeline as a fresh acquisition — offline, with no provider
  /// traffic and no ref advancement.
  ///
  /// The operator names one stored snapshot; the fail-closed store read
  /// refuses a missing, expired, changed or unverifiable snapshot before
  /// any content is consumed. The snapshot's pinned source must agree with
  /// the declared source kind — a repository snapshot never binds an
  /// artifact source and vice versa.
  Future<void> _admitReviewedSnapshot(
    _ImportSourceKind kind,
    String sourceId,
    _ImportDraft draft,
  ) async {
    final context = _lifecycleContext();
    final eligible = await _remoteSnapshots.list(context);
    final label = eligible.isEmpty
        ? 'Reviewed remote snapshot identity (no snapshots are stored):'
        : 'Reviewed remote snapshot identity '
              '(${eligible.join(', ')}):';
    final snapshotId = (await _question(label)).trim();
    final snapshot = await _remoteSnapshots.read(context, snapshotId);
    final isRepository = snapshot.document.source['resolvedCommit'] != null;
    final expectedKind = isRepository
        ? _ImportSourceKind.remoteRepository
        : _ImportSourceKind.remoteArtifact;
    if (kind != expectedKind) {
      throw MambaException(
        'The reviewed snapshot $snapshotId is a '
        '${isRepository ? 'repository' : 'artifact'} snapshot, not the '
        '${kind == _ImportSourceKind.remoteRepository ? 'repository' : 'artifact'} '
        'source kind.',
        exitCode: 2,
      );
    }
    draft.remoteSnapshots.add(snapshot.document);
    await _admitSnapshotSources(
      snapshot,
      isRepository: isRepository,
      sourceId: sourceId,
      draft: draft,
    );
  }

  /// Runs the import flow: admit explicit local and remote sources,
  /// inventory them without selecting, then map each explicitly selected
  /// Skill and MCP entry through its mapping decisions.
  ///
  /// Local sources are admitted by name — a Skill directory, a Pack
  /// directory, or a native MCP file with its declared profile. Remote
  /// sources are admitted only after explicit acquisition authorization:
  /// the operator chooses a qualified provider profile and an explicit
  /// repository or artifact selector, supplies or confirms the expected
  /// artifact digest before any payload download, and the acquired content
  /// lands in the private expiring snapshot store before it is inventoried
  /// through the same pipeline. Nothing is scanned implicitly and no
  /// profile is guessed. An apply run instead binds each remote source to
  /// one reviewed private snapshot — offline, never a re-fetch.
  Future<_ImportCollection> _collectImports(
    PluginTargetDescriptor descriptor, {
    bool apply = false,
  }) async {
    final engine = PluginImportInventoryEngine(fileSystem: _fileSystem);
    final draft = _ImportDraft(engine: engine, descriptor: descriptor);
    String nextSourceId() => 'src${draft.nextIndex++}';
    while (await _gate('Add an import source?')) {
      final kind = await _importSourceKind();
      switch (kind) {
        case _ImportSourceKind.skillDirectory:
        case _ImportSourceKind.packDirectory:
        case _ImportSourceKind.mcpFile:
          await _admitLocalSource(kind, nextSourceId(), draft);
        case _ImportSourceKind.remoteRepository:
        case _ImportSourceKind.remoteArtifact:
          if (apply) {
            await _admitReviewedSnapshot(kind, nextSourceId(), draft);
          } else {
            await _admitRemoteSource(kind, nextSourceId(), draft);
          }
      }
    }
    return draft.collection();
  }

  /// Admits one explicit local source and selects from its inventory.
  Future<void> _admitLocalSource(
    _ImportSourceKind kind,
    String sourceId,
    _ImportDraft draft,
  ) async {
    final form = switch (kind) {
      _ImportSourceKind.skillDirectory => PluginImportSourceForm.skillDirectory,
      _ImportSourceKind.packDirectory => PluginImportSourceForm.packDirectory,
      _ImportSourceKind.mcpFile => PluginImportSourceForm.mcpFile,
      _ => throw StateError('unreachable'),
    };
    final formLabel = switch (form) {
      PluginImportSourceForm.skillDirectory => 'skill directory',
      PluginImportSourceForm.packDirectory => 'pack directory',
      PluginImportSourceForm.mcpFile => 'MCP file',
      _ => throw StateError('unreachable'),
    };
    final rawPath = (await _question('Path to the $formLabel import source:'))
        .trim();
    if (rawPath.isEmpty) {
      throw MambaException(
        'The import source path must not be blank.',
        exitCode: 2,
      );
    }
    McpHarness? profile;
    if (form == PluginImportSourceForm.mcpFile) {
      profile = await _importSourceProfile();
    }
    final source = PluginImportSource(
      id: sourceId,
      form: form,
      path: _fileSystem.path.normalize(_fileSystem.path.absolute(rawPath)),
      profile: profile,
    );
    final inventory = await draft.engine.inventory(source);
    draft.sources.add(source);
    draft.unsupported.addAll(inventory.unsupported);
    await _selectInventorySkills(inventory, source, draft);
    await _selectInventoryMcp(inventory, source, draft);
  }

  /// Admits one explicit remote source: authorization, provider review into
  /// the private snapshot store, then the same inventory/selection pipeline
  /// over the verified staged payload.
  Future<void> _admitRemoteSource(
    _ImportSourceKind kind,
    String sourceId,
    _ImportDraft draft,
  ) async {
    final isRepository = kind == _ImportSourceKind.remoteRepository;
    final profile = await _remoteProviderProfile();
    final repository = await _remoteRepository(profile);
    // The selector and digest questions come first so the credential
    // question — the last thing before authorization — follows the full
    // description of what will be fetched.
    final RemoteRepositorySelector? selector;
    final RemoteArtifactSelector? artifact;
    final String? expected;
    if (isRepository) {
      selector = await _remoteRepositorySelector();
      artifact = null;
      expected = null;
    } else {
      selector = null;
      artifact = await _remoteArtifactSelector(profile, repository);
      expected = await _remoteExpectedDigest();
    }
    final credentialVariable = await _remoteCredentialVariable();
    final RemoteImportSource source;
    final String authorization;
    if (isRepository) {
      source = RemoteRepositorySource(
        profile: profile,
        repository: repository,
        selector: selector!,
        credentialVariable: credentialVariable,
      );
      authorization =
          'the ${profile.deployment.name} repository "$repository" at '
          '${_selectorLabel(selector)}';
    } else {
      source = RemoteArtifactSource(
        profile: profile,
        repository: repository,
        artifact: artifact!,
        expectedSha256: expected,
        credentialVariable: credentialVariable,
      );
      authorization =
          'the ${profile.deployment.name} artifact "${_artifactLabel(artifact)}" '
          'of "$repository"';
    }
    // Explicit acquisition authorization precedes every network exchange:
    // provider resolution, payload download and staging all happen inside
    // the review below.
    if (!await _gate(
      'Authorize remote acquisition of $authorization? This downloads '
      'content over the network and retains a private expiring snapshot.',
    )) {
      throw MambaException(
        'Remote acquisition was not authorized.',
        exitCode: 2,
      );
    }
    var reviewed = source;
    if (source is RemoteArtifactSource) {
      // Establish the effective expected digest — operator-supplied or
      // provider-documented — and confirm it before any payload download.
      // The confirmed digest is then pinned as operator input so a changed
      // provider evidence value conflicts inside the review instead of
      // silently advancing.
      final resolved = await RemoteSourceResolver(
        http: _remoteHttp,
        environment: _environment,
      ).resolveArtifact(profile, source);
      if (!await _gate(
        'Confirm expected SHA-256 ${resolved.expectedSha256} for '
        '${_artifactLabel(source.artifact)} of "$repository"? The payload '
        'is refused when its digest differs.',
      )) {
        throw MambaException(
          'The expected artifact digest was not confirmed.',
          exitCode: 2,
        );
      }
      reviewed = RemoteArtifactSource(
        profile: profile,
        repository: repository,
        artifact: source.artifact,
        expectedSha256: resolved.expectedSha256,
        credentialVariable: credentialVariable,
      );
    }
    final context = _lifecycleContext();
    final reviewStarted = Stopwatch()..start();
    final reviewAttrs = <String, Object?>{
      'event': 'plugin.remote.review.started',
      'provider': profile.provider.name,
      'profile': profile.id,
      'source_kind': isRepository ? 'repository' : 'artifact',
      'credential_present': credentialVariable != null,
      'operation': 'remote_review',
    };
    _log.info('plugin remote review started', attrs: reviewAttrs);
    final RemoteImportReview review;
    try {
      review = await _remoteImports.review(context, reviewed);
    } on Object catch (error) {
      final refused = error is MambaException;
      final record = refused ? _log.warning : _log.failure;
      record(
        'plugin remote review ${refused ? 'refused' : 'failed'}',
        attrs: {
          ...reviewAttrs,
          'event': refused
              ? 'plugin.remote.review.refused'
              : 'plugin.remote.review.failed',
          'failure_category': _pluginFailureCategory(error),
          'duration_ms': reviewStarted.elapsedMilliseconds,
        },
      );
      rethrow;
    }
    _log.success(
      'plugin remote review completed',
      attrs: {
        ...reviewAttrs,
        'event': 'plugin.remote.review.completed',
        'snapshot_id': review.snapshotId,
        'outcome': 'persisted',
        'bytes': review.downloadedBytes,
        'source_digest': review.provenance.downloadDigest,
        'pinned_ref': review.sourceEvidence['resolvedCommit'],
        'artifact_digest': review.sourceEvidence['artifact'] is Map
            ? (review.sourceEvidence['artifact']! as Map)['expectedSha256']
            : null,
        'duration_ms': reviewStarted.elapsedMilliseconds,
      },
    );
    if (!review.persisted || review.snapshotId == null) {
      throw MambaException(
        'The remote review did not retain a snapshot.',
        exitCode: 6,
      );
    }
    // Read the snapshot back through the fail-closed store: expired,
    // missing or changed staging is a refusal, never a partial inventory.
    _log.success(
      'plugin remote snapshot persisted',
      attrs: {
        'event': 'plugin.snapshot.persisted',
        'snapshot_id': review.snapshotId,
        'outcome': 'persisted',
        'source_digest': review.provenance.downloadDigest,
        'bytes': review.downloadedBytes,
        'operation': 'remote_import',
      },
    );
    _log.info(
      'plugin remote snapshot reused',
      attrs: {
        'event': 'plugin.snapshot.reused',
        'snapshot_id': review.snapshotId,
        'outcome': 'reused',
        'source_digest': review.provenance.downloadDigest,
        'operation': 'remote_import',
      },
    );
    final snapshot = await _remoteSnapshots.read(context, review.snapshotId!);
    draft.remoteSnapshots.add(snapshot.document);
    await _admitSnapshotSources(
      snapshot,
      isRepository: isRepository,
      sourceId: sourceId,
      draft: draft,
    );
  }

  /// Admits the verified payload of one reviewed snapshot as import
  /// sources and selects from their inventories.
  ///
  /// A tree payload becomes one directory source; a single-file payload is
  /// an explicitly profiled MCP file. MCP configuration files inside a
  /// tree are admitted only when the operator names them, each as its own
  /// source bound to the same snapshot.
  Future<void> _admitSnapshotSources(
    RemoteSnapshotRead snapshot, {
    required bool isRepository,
    required String sourceId,
    required _ImportDraft draft,
  }) async {
    final binding = PluginImportRemoteBinding(document: snapshot.document);
    final content = snapshot.document.content;
    if (content.directories.isEmpty && content.files.length == 1) {
      final fileName = content.files.keys.single;
      final profile = await _importSourceProfile();
      final source = PluginImportSource(
        id: sourceId,
        form: PluginImportSourceForm.mcpFile,
        path: _fileSystem.path.join(snapshot.payloadDirectory, fileName),
        profile: profile,
        remote: binding,
      );
      final inventory = await draft.engine.inventory(source);
      draft.sources.add(source);
      draft.unsupported.addAll(inventory.unsupported);
      await _selectInventorySkills(inventory, source, draft);
      await _selectInventoryMcp(inventory, source, draft);
      return;
    }
    final source = PluginImportSource(
      id: sourceId,
      form: isRepository
          ? PluginImportSourceForm.remoteRepository
          : PluginImportSourceForm.remoteArtifact,
      path: snapshot.payloadDirectory,
      remote: binding,
    );
    final inventory = await draft.engine.inventory(source);
    draft.sources.add(source);
    draft.unsupported.addAll(inventory.unsupported);
    await _selectInventorySkills(inventory, source, draft);
    // MCP configurations inside a remote tree are never discovered: the
    // operator names each file and declares its profile explicitly.
    while (await _gate(
      'Import an MCP configuration file from this remote source?',
    )) {
      final relative = (await _question(
        'MCP configuration path relative to the remote source:',
      )).trim();
      final safe = _safeSnapshotRelativePath(relative);
      if (safe == null) {
        throw MambaException(
          '"$relative" is not a safe path inside the remote source.',
          exitCode: 2,
        );
      }
      final profile = await _importSourceProfile();
      final mcpSource = PluginImportSource(
        id: 'src${draft.nextIndex++}',
        form: PluginImportSourceForm.mcpFile,
        path: _fileSystem.path.joinAll(<String>[
          snapshot.payloadDirectory,
          ...safe.split('/'),
        ]),
        profile: profile,
        remote: binding,
      );
      final mcpInventory = await draft.engine.inventory(mcpSource);
      draft.sources.add(mcpSource);
      draft.unsupported.addAll(mcpInventory.unsupported);
      await _selectInventoryMcp(mcpInventory, mcpSource, draft);
    }
  }

  /// The lifecycle context remote reviews and snapshots resolve against:
  /// project scope at the working directory, resolved lazily so purely
  /// local runs never touch remote state.
  LifecycleContext _lifecycleContext() {
    return _remoteContext ??= LifecycleContext.resolve(
      LifecycleOptions(
        processWorkingDirectory: _fileSystem.currentDirectory.path,
        environment: _environment,
        scope: LifecycleScope.project,
        log: _log,
      ),
      fileSystem: _fileSystem,
    );
  }

  /// Whether [relative] is a safe `/`-separated path inside a snapshot
  /// payload: no absolute form, no empty/dot/dot-dot segments.
  static String? _safeSnapshotRelativePath(String relative) {
    if (relative.isEmpty ||
        relative.startsWith('/') ||
        relative.contains('\\') ||
        relative.contains(String.fromCharCode(0))) {
      return null;
    }
    final segments = relative.split('/');
    if (segments.any(
      (segment) => segment.isEmpty || segment == '.' || segment == '..',
    )) {
      return null;
    }
    return segments.join('/');
  }

  // -------------------------------------------------------------------------
  // Remote source questions (spec section 4.2)

  /// Asks the admission kind of one import source.
  Future<_ImportSourceKind> _importSourceKind() async {
    final answer = (await _question(
      'Import source kind — skill directory, pack directory, MCP file, '
      'repository, or artifact:',
    )).trim().toLowerCase();
    return switch (answer) {
      'skill' => _ImportSourceKind.skillDirectory,
      'pack' => _ImportSourceKind.packDirectory,
      'mcp' => _ImportSourceKind.mcpFile,
      'repository' || 'repo' => _ImportSourceKind.remoteRepository,
      'artifact' => _ImportSourceKind.remoteArtifact,
      _ => throw MambaException(
        'Unknown import source kind "$answer". Expected skill, pack, mcp, '
        'repository or artifact.',
        exitCode: 2,
      ),
    };
  }

  /// Asks the qualified provider profile of a remote source. Only the
  /// shipped SaaS profiles resolve; custom hosts are never guessed.
  Future<RemoteProviderProfile> _remoteProviderProfile() async {
    final answer = (await _question(
      'Remote provider profile (github-com, gitlab-com or bitbucket-cloud):',
    )).trim();
    final profile = remoteSaasProfileById(answer);
    if (profile == null) {
      throw MambaException(
        'Unknown remote provider profile "$answer". Expected github-com, '
        'gitlab-com or bitbucket-cloud.',
        exitCode: 2,
      );
    }
    return profile;
  }

  /// Asks the provider repository coordinate of a remote source.
  Future<String> _remoteRepository(RemoteProviderProfile profile) async {
    final repository = (await _question(
      'Repository coordinate on ${profile.deployment.name} '
      '(owner/name, or the provider project path):',
    )).trim();
    if (repository.isEmpty) {
      throw MambaException(
        'The remote repository coordinate must not be blank.',
        exitCode: 2,
      );
    }
    return repository;
  }

  /// Asks the explicit repository selector: commit, branch, tag or the
  /// default branch. The default branch is the interactive convenience;
  /// the resolved commit is pinned by the review regardless.
  Future<RemoteRepositorySelector> _remoteRepositorySelector() async {
    final kind = (await _question(
      'Repository selector — commit, branch, tag, or default branch:',
    )).trim().toLowerCase();
    return switch (kind) {
      'commit' => RemoteCommitSelector(await _remoteSelectorValue('commit id')),
      'branch' => RemoteBranchSelector(await _remoteSelectorValue('branch')),
      'tag' => RemoteTagSelector(await _remoteSelectorValue('tag')),
      'default' => const RemoteDefaultBranchSelector(),
      _ => throw MambaException(
        'Unknown repository selector "$kind". Expected commit, branch, '
        'tag or default.',
        exitCode: 2,
      ),
    };
  }

  Future<String> _remoteSelectorValue(String label) async {
    final value = (await _question('The $label to select:')).trim();
    if (value.isEmpty) {
      throw MambaException('The remote $label must not be blank.', exitCode: 2);
    }
    return value;
  }

  /// Asks the provider-specific artifact coordinate.
  Future<RemoteArtifactSelector> _remoteArtifactSelector(
    RemoteProviderProfile profile,
    String repository,
  ) async {
    return switch (profile.provider) {
      RemoteProvider.github => RemoteGithubReleaseAssetSelector(
        releaseTag: await _remoteSelectorValue('release tag'),
        assetName: await _remoteSelectorValue('asset name'),
      ),
      RemoteProvider.gitlab => await _gitlabArtifactSelector(),
      RemoteProvider.bitbucket => RemoteBitbucketDownloadSelector(
        fileName: await _remoteSelectorValue('download file name'),
      ),
    };
  }

  /// Asks the GitLab artifact coordinate: a Generic Package file or a
  /// release link that resolves to an eligible package coordinate.
  Future<RemoteArtifactSelector> _gitlabArtifactSelector() async {
    final form = (await _question(
      'GitLab artifact form — package file or release link:',
    )).trim().toLowerCase();
    return switch (form) {
      'package' => RemoteGitlabPackageFileSelector(
        packageName: await _remoteSelectorValue('package name'),
        packageVersion: await _remoteSelectorValue('package version'),
        fileName: await _remoteSelectorValue('file name'),
      ),
      'link' => RemoteGitlabReleaseLinkSelector(
        releaseTag: await _remoteSelectorValue('release tag'),
        linkName: await _gate('Restrict the release link to one named link?')
            ? await _remoteSelectorValue('release link name')
            : null,
      ),
      _ => throw MambaException(
        'Unknown GitLab artifact form "$form". Expected package or link.',
        exitCode: 2,
      ),
    };
  }

  /// Asks the operator-supplied expected SHA-256 of an artifact payload.
  /// A blank answer defers to provider-documented digest evidence, which
  /// the review still has to confirm before download.
  Future<String?> _remoteExpectedDigest() async {
    final answer = (await _question(
      'Expected SHA-256 for the artifact payload (64 hex characters, or '
      'blank to accept the provider-documented digest):',
    )).trim();
    if (answer.isEmpty) return null;
    final digest = normalizeRemoteSha256(answer);
    if (digest == null) {
      throw MambaException(
        '"$answer" is not a valid SHA-256 digest.',
        exitCode: 2,
      );
    }
    return digest;
  }

  /// Asks whether this source uses an explicitly named read-only
  /// credential environment variable. The variable name is a reference
  /// only; its value is never recorded.
  Future<String?> _remoteCredentialVariable() async {
    if (!await _gate(
      'Use a read-only credential environment variable for this source?',
    )) {
      return null;
    }
    final name = (await _question('Credential environment variable name:'))
        .trim();
    if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) {
      throw MambaException(
        '"$name" is not a valid environment variable name.',
        exitCode: 2,
      );
    }
    return name;
  }

  /// A value-free label for one repository selector.
  static String _selectorLabel(RemoteRepositorySelector selector) =>
      switch (selector) {
        RemoteCommitSelector(:final commit) => 'commit $commit',
        RemoteBranchSelector(:final branch) => 'branch $branch',
        RemoteTagSelector(:final tag) => 'tag $tag',
        RemoteDefaultBranchSelector() => 'the default branch',
      };

  /// A value-free label for one artifact selector.
  static String _artifactLabel(RemoteArtifactSelector selector) =>
      switch (selector) {
        RemoteGithubReleaseAssetSelector(:final releaseTag, :final assetName) =>
          'release asset "$assetName" of tag "$releaseTag"',
        RemoteGitlabPackageFileSelector(
          :final packageName,
          :final packageVersion,
          :final fileName,
        ) =>
          'package file "$fileName" of $packageName $packageVersion',
        RemoteGitlabReleaseLinkSelector(:final releaseTag, :final linkName) =>
          'release link of tag "$releaseTag"'
              '${linkName == null ? '' : ' ($linkName)'}',
        RemoteBitbucketDownloadSelector(:final fileName) =>
          'download "$fileName"',
      };

  /// Asks the explicitly declared native profile of an MCP import source.
  /// The profile is never guessed from the file's shape or location.
  Future<McpHarness> _importSourceProfile() async {
    final answer = (await _question(
      'Native MCP source profile (claude, codex, pi or antigravity):',
    )).trim().toLowerCase();
    for (final profile in McpHarness.values) {
      if (profile.wireName == answer) return profile;
    }
    throw MambaException(
      'Unknown MCP source profile "$answer". Expected claude, codex, pi '
      'or antigravity.',
      exitCode: 2,
    );
  }

  /// Selects Skills from one admitted source's inventory and maps each
  /// selection through its path-specific review.
  Future<void> _selectInventorySkills(
    PluginImportInventory inventory,
    PluginImportSource source,
    _ImportDraft draft,
  ) async {
    final selected = await _selectInventoryEntries(
      inventory.skills,
      (entry) => entry.identity,
      gateNoun: 'Skills',
      entryNoun: 'Skill',
      source: source,
    );
    if (selected == null) return;
    for (final entry in selected) {
      if (!entry.eligible) {
        throw MambaException(
          'The Skill "${entry.identity}" is not importable: '
          '${entry.ineligibleReason ?? 'ineligible'}.',
          exitCode: 2,
        );
      }
      final result = await mapPluginSkillImport(
        entry: entry,
        source: source,
        fileSystem: _fileSystem,
        confirm: _gate,
      );
      draft.components.add(result.report);
      draft.observations.addAll(result.fileObservations);
      final skill = result.skill;
      if (skill != null) draft.skills.add(skill);
    }
  }

  /// Selects MCP entries from one admitted source's inventory and maps
  /// each selection through its per-field decisions.
  Future<void> _selectInventoryMcp(
    PluginImportInventory inventory,
    PluginImportSource source,
    _ImportDraft draft,
  ) async {
    final selected = await _selectInventoryEntries(
      inventory.mcpEntries,
      (entry) => entry.identity,
      gateNoun: 'MCP entries',
      entryNoun: 'MCP entry',
      source: source,
    );
    if (selected == null) return;
    for (final entry in selected) {
      final result = await mapPluginMcpImport(
        entry: entry,
        source: source,
        target: draft.descriptor.target,
        fileSystem: _fileSystem,
        confirm: _gate,
      );
      draft.components.add(result.report);
      draft.observations.addAll(result.fileObservations);
      final server = result.server;
      if (server != null) draft.servers.add(server);
      draft.supporting.addAll(result.supportingFiles);
    }
  }

  /// Runs the shared import gate and identity question for one inventory
  /// section, returning the deduplicated selected entries or null when the
  /// section is empty or the operator declined the gate.
  Future<List<E>?> _selectInventoryEntries<E>(
    List<E> candidates,
    String Function(E entry) identityOf, {
    required String gateNoun,
    required String entryNoun,
    required PluginImportSource source,
  }) async {
    if (candidates.isEmpty) return null;
    final offered = candidates.map(identityOf).join(', ');
    if (!await _gate(
      'Import $gateNoun from ${source.path}? Candidates: $offered',
    )) {
      return null;
    }
    final identities = _csv(
      await _question('$entryNoun identities to import, comma-separated:'),
    );
    if (identities.isEmpty) {
      throw MambaException(
        'At least one $entryNoun identity is required.',
        exitCode: 2,
      );
    }
    final seen = <String>{};
    final selected = <E>[];
    for (final identity in identities) {
      if (!seen.add(identity)) continue;
      E? entry;
      for (final candidate in candidates) {
        if (identityOf(candidate) == identity) {
          entry = candidate;
          break;
        }
      }
      if (entry == null) {
        throw MambaException(
          'Unknown $entryNoun identity "$identity" for source ${source.id}; '
          'the inventory offers: $offered',
          exitCode: 2,
        );
      }
      selected.add(entry);
    }
    return selected;
  }

  Future<PluginPackageSource> _collectFresh(
    String name,
    PluginTargetDescriptor descriptor,
  ) async {
    final skills = await _collectSkills();
    final servers = await _collectMcpServers(descriptor);
    final metadata = await _collectMetadata(name);
    return PluginPackageSource(
      metadata: metadata,
      skills: skills,
      mcpServers: servers,
    );
  }

  Future<List<PluginSkill>> _collectSkills() async {
    final skills = <PluginSkill>[];
    if (!await _gate('Add a Skill to the package?')) return skills;
    while (true) {
      final name = (await _question(
        'Skill name (published under skills/<name>/):',
      )).trim();
      final nameError = _skillNameError(skills, name);
      if (nameError != null) throw MambaException(nameError, exitCode: 2);
      final skillMarkdown = await _question(
        'Exact SKILL.md content for "$name" (the whole file on one line):',
      );
      final files = <String, List<int>>{'SKILL.md': utf8.encode(skillMarkdown)};
      while (await _gate('Add another file to skill "$name"?')) {
        final path = (await _question(
          'File path relative to skills/$name/ '
          '(for example references/guide.md):',
        )).trim();
        final pathError = _packageFileError(files, path);
        if (pathError != null) throw MambaException(pathError, exitCode: 2);
        final content = await _question(
          'Exact content for "$path" (the whole file on one line):',
        );
        files[path] = utf8.encode(content);
      }
      skills.add(PluginSkill(name: name, files: files));
      if (!await _gate('Add another Skill?')) return skills;
    }
  }

  Future<List<PluginMcpServer>> _collectMcpServers(
    PluginTargetDescriptor descriptor,
  ) async {
    final servers = <PluginMcpServer>[];
    if (!await _gate('Add an MCP server?')) return servers;
    while (true) {
      final name = (await _question('MCP server name:')).trim();
      final nameError = _mcpNameError(servers, name);
      if (nameError != null) throw MambaException(nameError, exitCode: 2);
      final server = switch (await _mcpTransport()) {
        McpTransport.stdio => await _stdioServer(name, descriptor),
        McpTransport.http => await _httpServer(name),
      };
      servers.add(server);
      if (!await _gate('Add another MCP server?')) return servers;
    }
  }

  Future<McpTransport> _mcpTransport() async {
    final answer = (await _question('Transport (stdio or http):'))
        .trim()
        .toLowerCase();
    return switch (answer) {
      'stdio' => McpTransport.stdio,
      'http' => McpTransport.http,
      _ => throw MambaException(
        'Unknown MCP transport "$answer". Expected stdio or http.',
        exitCode: 2,
      ),
    };
  }

  Future<PluginMcpServer> _stdioServer(
    String name,
    PluginTargetDescriptor descriptor,
  ) async {
    final command = (await _question('Command:')).trim();
    if (command.isEmpty) {
      throw MambaException('The command must not be blank.', exitCode: 2);
    }
    var args = const <String>[];
    if (await _gate('Add command arguments?')) {
      args = _csv(await _question('Arguments as a comma-separated list:'));
    }
    var env = const <String, String>{};
    if (await _gate('Set environment variables?')) {
      env = await _collectPairs('environment variable');
    }
    String? cwd;
    if (await _gate('Set a working directory?')) {
      if (descriptor.target == PluginTarget.claude) {
        throw MambaException(
          'The claude target has no documented .mcp.json equivalent for '
          'cwd.',
          exitCode: 2,
        );
      }
      cwd = (await _question('Working directory:')).trim();
      if (cwd.isEmpty) {
        throw MambaException(
          'The working directory must not be blank.',
          exitCode: 2,
        );
      }
    }
    return PluginMcpServer(
      name: name,
      transport: McpTransport.stdio,
      command: command,
      args: args,
      env: env,
      cwd: cwd,
    );
  }

  Future<PluginMcpServer> _httpServer(String name) async {
    final url = (await _question('URL:')).trim();
    if (url.isEmpty) {
      throw MambaException('The URL must not be blank.', exitCode: 2);
    }
    var headers = const <String, String>{};
    if (await _gate('Set headers?')) {
      headers = await _collectPairs('header');
    }
    return PluginMcpServer(
      name: name,
      transport: McpTransport.http,
      url: url,
      headers: headers,
    );
  }

  /// Collects name/value pairs — environment variables or headers — behind
  /// one opt-in gate per pair.
  Future<Map<String, String>> _collectPairs(String what) async {
    final pairs = <String, String>{};
    while (true) {
      final key = (await _question('$what name:')).trim();
      if (key.isEmpty) {
        throw MambaException('A $what name must not be blank.', exitCode: 2);
      }
      if (pairs.containsKey(key)) {
        throw MambaException('The $what "$key" is already set.', exitCode: 2);
      }
      final value = (await _question('$what value for "$key":')).trim();
      pairs[key] = value;
      if (!await _gate('Add another $what?')) return pairs;
    }
  }

  /// The opt-in metadata group (spec section 4.4), offered in the metadata
  /// declaration order and skippable as a whole.
  Future<PluginMetadata> _collectMetadata(String name) async {
    String? version;
    String? description;
    PluginAuthor? author;
    String? homepage;
    String? repository;
    String? license;
    List<String>? keywords;
    if (await _gate('Add optional metadata?')) {
      if (await _gate('Set version?')) {
        version = await _metadataValue('Version');
      }
      if (await _gate('Set description?')) {
        description = await _metadataValue('Description');
      }
      if (await _gate('Set author?')) {
        final authorName = await _metadataValue('Author name');
        String? email;
        String? url;
        if (await _gate('Set author email?')) {
          email = await _metadataValue('Author email');
        }
        if (await _gate('Set author URL?')) {
          url = await _metadataValue('Author URL');
        }
        author = PluginAuthor(name: authorName, email: email, url: url);
      }
      if (await _gate('Set homepage?')) {
        homepage = await _metadataValue('Homepage');
      }
      if (await _gate('Set repository?')) {
        repository = await _metadataValue('Repository');
      }
      if (await _gate('Set license?')) {
        license = await _metadataValue('License');
      }
      if (await _gate('Set keywords?')) {
        keywords = _csv(await _question('Keywords as a comma-separated list:'));
        if (keywords.isEmpty) {
          throw MambaException(
            'At least one keyword is required.',
            exitCode: 2,
          );
        }
      }
    }
    return PluginMetadata(
      name: name,
      version: version,
      description: description,
      author: author,
      homepage: homepage,
      repository: repository,
      license: license,
      keywords: keywords,
    );
  }

  Future<String> _metadataValue(String label) async {
    final value = (await _question('$label:')).trim();
    if (value.isEmpty) {
      throw MambaException('$label must not be blank.', exitCode: 2);
    }
    return value;
  }

  // -------------------------------------------------------------------------
  // Answer primitives

  /// Asks one free-text question. A null answer cancels the session.
  Future<String> _question(String label) async {
    final ask = _ask;
    if (ask == null) {
      throw MambaException(
        'plugin scaffold needs a usable terminal to ask "$label".',
        exitCode: 4,
      );
    }
    final answer = await ask(label);
    if (answer == null) {
      throw MambaException('The scaffold session was cancelled.', exitCode: 7);
    }
    return answer;
  }

  /// Asks one yes/no gate. Declining skips the optional section; it is not
  /// a cancellation.
  Future<bool> _gate(String label) async {
    final confirm = _confirm;
    if (confirm == null) {
      throw MambaException(
        'plugin scaffold needs a usable terminal to confirm "$label".',
        exitCode: 4,
      );
    }
    return confirm(label);
  }

  // -------------------------------------------------------------------------
  // Validation helpers

  String? _skillNameError(List<PluginSkill> skills, String name) {
    if (name.isEmpty || name == '.' || name == '..' || name.contains('/')) {
      return 'A skill name must be a single safe directory name.';
    }
    if (hasUnsafePluginPackagePathCharacters(name)) {
      return 'A skill name is not a safe package path segment.';
    }
    if (skills.any((skill) => skill.name == name)) {
      return 'The skill "$name" is already declared.';
    }
    return null;
  }

  String? _packageFileError(Map<String, List<int>> files, String path) {
    if (!isSafePluginPackagePath(path)) {
      return '"$path" is not a safe package-relative path.';
    }
    for (final existing in files.keys) {
      if (existing == path) {
        return 'The file "$path" is already declared.';
      }
      if (path.startsWith('$existing/') || existing.startsWith('$path/')) {
        return '"$path" conflicts with the declared file "$existing": a '
            'package path cannot be both a file and a directory.';
      }
    }
    return null;
  }

  String? _mcpNameError(List<PluginMcpServer> servers, String name) {
    if (name.isEmpty) {
      return 'An MCP server name must not be blank.';
    }
    if (servers.any((server) => server.name == name)) {
      return 'The MCP server "$name" is already declared.';
    }
    return null;
  }

  static List<String> _csv(String answer) => answer
      .split(',')
      .map((entry) => entry.trim())
      .where((entry) => entry.isNotEmpty)
      .toList(growable: false);

  // -------------------------------------------------------------------------
  // Outcome

  PluginScaffoldOutcome _outcome(
    PluginScaffoldRequest request,
    PluginScaffoldPlan plan,
    _CollectedComponents collected,
    PluginTargetDescriptor descriptor, {
    String? outcome,
    Object? publication,
    bool writes = false,
    List<Map<String, Object?>> diagnostics = const <Map<String, Object?>>[],
  }) {
    final source = collected.source;
    final report = collected.importReport;
    final deferred = _deferredNotes(descriptor);
    return PluginScaffoldOutcome(
      command: 'plugin scaffold',
      outcome: outcome ?? 'planned',
      plan: plan,
      displayContent: request.showContent ? plan.displayContent : null,
      data: <String, Object?>{
        'operation': 'plugin scaffold',
        'target': plan.target.name,
        'destination': plan.destination,
        'planId': plan.planId,
        'dryRun': request.dryRun,
        'reviewed': !request.dryRun,
        'writes': writes,
        'manifest': descriptor.manifestPath,
        if (source.mcpServers.isNotEmpty) 'mcpFile': descriptor.mcpFileName,
        'components': <String, Object?>{
          'skills': <String>[for (final skill in source.skills) skill.name],
          'mcpServers': <String>[
            for (final server in source.mcpServers) server.name,
          ],
        },
        'sources': <String, Object?>{
          'decision': collected.decision.name,
          'imports': report == null ? const <Object?>[] : report.toJson(),
        },
        'files': <Object?>[for (final file in plan.files) file.toJson()],
        'remoteSnapshots': <Object?>[
          for (final snapshot in plan.remote) snapshot.toJson(),
        ],
        'publication': ?publication,
        'review': <String>[
          'target: ${plan.target.name}',
          'destination: ${plan.destination}',
          'plan: ${plan.planId}',
          'files: ${plan.files.length}',
          'skills: ${source.skills.isEmpty ? 'none' : source.skills.map((PluginSkill skill) => skill.name).join(', ')}',
          'mcpServers: ${source.mcpServers.isEmpty ? 'none' : source.mcpServers.map((PluginMcpServer server) => server.name).join(', ')}',
          ..._remoteReviewLines(report),
        ],
        'deferred': deferred,
      },
      diagnostics: <Map<String, Object?>>[
        <String, Object?>{
          'code': 'PLUGIN_SCAFFOLD_DEFERRED',
          'category': 'advisory',
          'severity': 'info',
          'field': 'capabilities',
          'message': deferred.join(' '),
        },
        ...diagnostics,
      ],
    );
  }

  /// One value-free review line per remote source: deployment, repository,
  /// requested selector, resolved commit or artifact digest and snapshot
  /// identity — the resolved pin is shown and bound in the plan.
  List<String> _remoteReviewLines(PluginImportReport? report) {
    if (report == null) return const <String>[];
    final lines = <String>[];
    for (final source in report.sources) {
      final binding = source.remote;
      if (binding == null) continue;
      final evidence = binding.document.source;
      final repository = evidence['repository'];
      final repositoryLabel = repository is Map
          ? (repository['path'] ?? repository['id'])
          : null;
      final resolved =
          evidence['resolvedCommit'] ??
          (evidence['artifact'] is Map
              ? (evidence['artifact']! as Map)['expectedSha256']
              : null);
      lines.add(
        'remote ${source.id}: ${evidence['deployment']} '
        '${repositoryLabel ?? 'repository'} '
        'selector ${jsonEncode(evidence['selector'])} '
        'resolved ${resolved ?? 'artifact'} '
        'snapshot ${binding.snapshotId}',
      );
    }
    return lines;
  }

  /// The deferred-capability notes reported with every plan (spec sections
  /// 3 and 4.5): harness-exclusive manifest fields, component types beyond
  /// Skills and MCP, and imports are explained, never offered.
  List<String> _deferredNotes(PluginTargetDescriptor descriptor) => <String>[
    if (descriptor.manifestFields.contains('extensions'))
      'Manifest extensions entries are deferred.',
    if (descriptor.harnessExclusiveFields.isNotEmpty)
      'Harness-exclusive manifest fields are deferred: '
          '${descriptor.harnessExclusiveFields.join(', ')}.',
    'Component types beyond Skills and MCP servers — commands, agents, '
        'hooks, rules and other harness-native components — are deferred.',
    'Remote imports require explicit acquisition authorization and bind to '
        'a private expiring snapshot; reviewed snapshots never publish on '
        'their own.',
    'Hooks output is deferred in every form.',
  ];
}

/// The admission kinds the import-source question offers.
enum _ImportSourceKind {
  skillDirectory,
  packDirectory,
  mcpFile,
  remoteRepository,
  remoteArtifact,
}

/// The collected package core plus the import observation of the run.
final class _CollectedComponents {
  const _CollectedComponents({
    required this.source,
    required this.decision,
    this.importReport,
    this.importObservations = const <PluginImportFileObservation>[],
    this.remoteSnapshots = const <RemoteSnapshotDocument>[],
  });

  /// The authored core handed to the emitter.
  final PluginPackageSource source;

  /// The component decision the operator selected.
  final PluginComponentDecision decision;

  /// The value-free import report, or null for a pure fresh run.
  final PluginImportReport? importReport;

  /// The exact local file observations of every admitted source.
  final List<PluginImportFileObservation> importObservations;

  /// The reviewed remote snapshot manifests the run consumed. The remote
  /// import flow populates this; a local-only run carries none.
  final List<RemoteSnapshotDocument> remoteSnapshots;

  /// The value-free observation folded into the plan identity.
  Map<String, Object?>? get importObservation {
    final report = importReport;
    if (report == null) return null;
    return <String, Object?>{
      'report': report.toJson(),
      'files': <Object?>[
        for (final observation in importObservations) observation.toJson(),
      ],
    };
  }
}

/// The accumulating state of one import collection round: admitted
/// sources, mapped components, file observations and the next source id.
final class _ImportDraft {
  _ImportDraft({required this.engine, required this.descriptor});

  /// The inventory engine admissions run through.
  final PluginImportInventoryEngine engine;

  /// The selected target descriptor mapping decisions need.
  final PluginTargetDescriptor descriptor;

  /// The next session-scoped source index.
  var nextIndex = 1;

  final sources = <PluginImportSource>[];
  final skills = <PluginSkill>[];
  final servers = <PluginMcpServer>[];
  final supporting = <PluginSupportingFile>[];
  final components = <PluginImportComponentReport>[];
  final observations = <PluginImportFileObservation>[];
  final unsupported = <String>[];
  final remoteSnapshots = <RemoteSnapshotDocument>[];

  /// The collection handed to the merge and the plan.
  _ImportCollection collection() => _ImportCollection(
    merge: PluginImportMergeInput(
      skills: skills,
      mcpServers: servers,
      supportingFiles: supporting,
    ),
    report: PluginImportReport(
      sources: sources,
      components: components,
      unsupported: unsupported,
    ),
    observations: observations,
    remoteSnapshots: remoteSnapshots,
  );
}

/// The accumulated result of the import flow.
final class _ImportCollection {
  const _ImportCollection({
    required this.merge,
    required this.report,
    required this.observations,
    required this.remoteSnapshots,
  });

  /// The merged import components for [mergePluginComponents].
  final PluginImportMergeInput merge;

  /// The value-free import report of the run.
  final PluginImportReport report;

  /// The exact local file observations of every admitted source.
  final List<PluginImportFileObservation> observations;

  /// The reviewed remote snapshot manifests admitted by the run. The
  /// remote import flow (#202) populates this; local sources contribute
  /// none.
  final List<RemoteSnapshotDocument> remoteSnapshots;
}

/// Stable categories for existing refusals; raw exception text is never logged.
String _pluginFailureCategory(Object error) => switch (error) {
  MambaException(:final exitCode) => switch (exitCode) {
    2 => 'invalid_input',
    3 => 'constraint',
    4 => 'invalid_input',
    6 => 'cleanup_pending',
    7 => 'cancelled',
    _ => 'operational',
  },
  _ => 'operational',
};

/// Whether the session of the process has a usable terminal.
bool _processHasTerminal() {
  try {
    return stdin.hasTerminal && stdout.hasTerminal;
  } on Object {
    return false;
  }
}
