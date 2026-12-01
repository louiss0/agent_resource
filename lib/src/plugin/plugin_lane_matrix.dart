import 'package:mamba/mamba.dart';

import '../validation/validation_diagnostics.dart';
import 'portable_plugin_compatibility.dart';
import 'portable_plugin_package_report.dart';

/// The step name reported when a Plugin × harness lane is refused during the
/// write-free matrix preflight.
const pluginLanePreflightStep = 'preflight';

/// One Plugin × harness lane handed to a [PluginLaneDriver].
final class PluginLaneTask {
  new({required this.plugin, required this.compatibility});

  /// The validated Portable Plugin package.
  final PortablePluginPackageReport plugin;

  /// The compatible evaluation of [plugin] for [lane].
  final PortablePluginLaneResult compatibility;

  PortablePluginLane get lane => compatibility.lane;

  /// The manifest name, or the package root when the name was invalid.
  String get pluginName => plugin.manifestName ?? plugin.root;
}

/// How a driver finished one Plugin × harness lane end to end.
enum PluginLaneCompletion {
  /// The lane finished without a more specific availability or activation
  /// outcome.
  completed,

  /// Plugin availability was published; no activation was performed.
  availabilityOnly,

  /// The Plugin was activated through the harness route.
  activated,
}

/// Tracks the named steps of one Plugin × harness lane so that a failure can
/// be reported with the exact incomplete step.
final class PluginLaneSteps {
  final List<String> _completed = [];
  String? _current;

  /// Steps that finished, in order.
  List<String> get completed => List.unmodifiable(_completed);

  /// The step that started and did not finish, if any.
  String? get incomplete => _current;

  /// Runs [action] as the step named [step].
  ///
  /// When [action] throws, [step] remains the incomplete step. Steps cannot be
  /// nested or run concurrently, so the incomplete step is always exact.
  Future<T> run<T>(String step, Future<T> Function() action) async {
    final current = _current;
    if (current != null) {
      throw StateError(
        'Cannot start step "$step" while step "$current" is incomplete.',
      );
    }
    _current = step;
    final value = await action();
    _completed.add(step);
    _current = null;
    return value;
  }
}

/// The injected per-harness implementation the matrix drives.
///
/// The matrix never writes itself. Each driver owns its harness route's
/// writes and reports progress through [PluginLaneSteps].
abstract interface class PluginLaneDriver {
  /// Checks one compatible Plugin × harness lane without writing.
  ///
  /// Throw to refuse the lane before any write in the matrix.
  Future<void> preflight(PluginLaneTask task);

  /// Processes one Plugin end to end for this harness lane.
  ///
  /// Wrap every write in [steps]; throwing fails the lane at the incomplete
  /// step. The matrix never asks a driver to roll back completed work.
  Future<PluginLaneCompletion> run(PluginLaneTask task, PluginLaneSteps steps);
}

/// The preflight of one Plugin × harness lane.
final class PluginLaneMatrixCell {
  new({required this.plugin, required this.compatibility, this.refusal});

  final PortablePluginPackageReport plugin;

  /// The pure compatibility evaluation for this lane.
  final PortablePluginLaneResult compatibility;

  /// Why the driver refused this compatible lane before writes, if it did.
  final String? refusal;

  PortablePluginLane get lane => compatibility.lane;

  /// The manifest name, or the package root when the name was invalid.
  String get pluginName => plugin.manifestName ?? plugin.root;

  bool get compatible => compatibility.compatible;

  bool get refused => refusal != null;

  PluginLaneTask get task =>
      PluginLaneTask(plugin: plugin, compatibility: compatibility);

  Map<String, Object?> toJson() => <String, Object?>{
    'plugin': compatibility.pluginName,
    'root': plugin.root,
    'lane': lane.toJson(),
    'compatibility': compatibility.toJson(),
    'refusal': refusal,
  };
}

/// The preflight of one harness lane: every requested Plugin, in order.
final class PluginHarnessLanePreflight {
  new({required this.lane, required List<PluginLaneMatrixCell> cells})
    : cells = List.unmodifiable(cells);

  final PortablePluginLane lane;
  final List<PluginLaneMatrixCell> cells;

  /// Whether the driver refused this harness lane before writes.
  bool get refused => cells.any((cell) => cell.refused);

  Map<String, Object?> toJson() => <String, Object?>{
    'lane': lane.toJson(),
    'harness': lane.harness.toJson(),
    'refused': refused,
    'plugins': [for (final cell in cells) cell.toJson()],
  };
}

/// The write-free preflight of a whole Plugin × harness matrix.
final class PluginLaneMatrixPreflight {
  new({required List<PluginHarnessLanePreflight> lanes})
    : lanes = List.unmodifiable(lanes);

  final List<PluginHarnessLanePreflight> lanes;

  /// Every incompatible Plugin × harness lane, in matrix order.
  List<PluginLaneMatrixCell> get incompatibleLanes => [
    for (final lane in lanes)
      for (final cell in lane.cells)
        if (!cell.compatible) cell,
  ];

  bool get hasIncompatibleLanes => incompatibleLanes.isNotEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'lanes': [for (final lane in lanes) lane.toJson()],
  };
}

/// How the caller approves a matrix that contains incompatible lanes.
final class PluginLaneMatrixApproval {
  /// Unattended approval: any incompatible lane refuses the whole invocation
  /// unless [allowIncompatibleTargets] is set.
  const PluginLaneMatrixApproval.unattended({
    this.allowIncompatibleTargets = false,
  }) : confirmSkippingIncompatible = null;

  /// Interactive approval: [confirmSkippingIncompatible] is asked whether to
  /// skip incompatible lanes and proceed with compatible ones.
  const PluginLaneMatrixApproval.interactive({
    required Future<bool> Function(PluginLaneMatrixPreflight preflight)
    this.confirmSkippingIncompatible,
    this.allowIncompatibleTargets = false,
  });

  /// Whether compatible lanes may proceed while incompatible lanes are
  /// skipped, without asking.
  final bool allowIncompatibleTargets;

  /// The interactive confirmation, or `null` when unattended.
  final Future<bool> Function(PluginLaneMatrixPreflight preflight)?
  confirmSkippingIncompatible;

  bool get unattended => confirmSkippingIncompatible == null;
}

/// The reported state of one Plugin × harness lane after the matrix ran.
enum PluginLaneStatus {
  completed('completed'),
  availabilityOnly('availability-only'),
  activated('activated'),
  skippedIncompatible('skipped-incompatible'),
  failed('failed'),
  untouched('untouched');

  const PluginLaneStatus(this.wireName);

  /// The structured-output spelling.
  final String wireName;

  String toJson() => wireName;

  static PluginLaneStatus fromCompletion(PluginLaneCompletion completion) =>
      switch (completion) {
        PluginLaneCompletion.completed => completed,
        PluginLaneCompletion.availabilityOnly => availabilityOnly,
        PluginLaneCompletion.activated => activated,
      };
}

/// The outcome of one Plugin × harness lane.
final class PluginLaneOutcome {
  new({
    required this.cell,
    required this.status,
    List<String> completedSteps = const [],
    this.incompleteStep,
    this.message,
  }) : completedSteps = List.unmodifiable(completedSteps);

  final PluginLaneMatrixCell cell;
  final PluginLaneStatus status;

  /// Steps the driver finished, in order. Completed work is never rolled
  /// back by the matrix.
  final List<String> completedSteps;

  /// The exact step that did not finish when [status] is
  /// [PluginLaneStatus.failed] and the failure happened inside a step.
  final String? incompleteStep;

  /// A terminal-safe explanation for failed, skipped and untouched lanes.
  final String? message;

  PortablePluginLane get lane => cell.lane;
  String get pluginName => cell.pluginName;

  Map<String, Object?> toJson() => <String, Object?>{
    'plugin': cell.compatibility.pluginName,
    'root': cell.plugin.root,
    'lane': lane.toJson(),
    'status': status.toJson(),
    'completedSteps': completedSteps,
    'incompleteStep': incompleteStep,
    'message': message,
    'compatibility': cell.compatibility.toJson(),
  };
}

/// Every Plugin outcome of one harness lane, in processing order.
final class PluginHarnessLaneOutcome {
  new({required this.lane, required List<PluginLaneOutcome> outcomes})
    : outcomes = List.unmodifiable(outcomes);

  final PortablePluginLane lane;
  final List<PluginLaneOutcome> outcomes;

  /// The first failed Plugin × harness lane, where this harness lane stopped.
  PluginLaneOutcome? get stoppedAt {
    for (final outcome in outcomes) {
      if (outcome.status == PluginLaneStatus.failed) return outcome;
    }
    return null;
  }

  bool get failed => stoppedAt != null;

  bool get hasIncompatibleLanes => outcomes.any(
    (outcome) => outcome.status == PluginLaneStatus.skippedIncompatible,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'lane': lane.toJson(),
    'harness': lane.harness.toJson(),
    'failed': failed,
    'incompleteStep': stoppedAt?.incompleteStep,
    'plugins': [for (final outcome in outcomes) outcome.toJson()],
  };
}

/// The structured result of running a Plugin × harness matrix.
///
/// Lanes are independent: no batch or cross-harness atomicity is claimed and
/// nothing is rolled back.
final class PluginLaneMatrixResult {
  new({required List<PluginHarnessLaneOutcome> lanes})
    : lanes = List.unmodifiable(lanes);

  final List<PluginHarnessLaneOutcome> lanes;

  /// Whether every requested lane was compatible and none failed.
  bool get succeeded =>
      lanes.every((lane) => !lane.failed && !lane.hasIncompatibleLanes);

  /// Nonzero when any requested lane failed or was incompatible, even when
  /// other lanes succeeded.
  int get exitCode => succeeded ? 0 : 1;

  Map<String, Object?> toJson() => <String, Object?>{
    'succeeded': succeeded,
    'exitCode': exitCode,
    'atomic': false,
    'rolledBack': false,
    'lanes': [for (final lane in lanes) lane.toJson()],
  };
}

/// Drives Plugin × harness lanes through injected [PluginLaneDriver]s.
///
/// The whole matrix is preflighted before any driver write. Harness lanes are
/// then processed independently in requested order: within a lane one Plugin
/// completes before the next, and the lane stops at its first failure while
/// other lanes continue.
final class PluginLaneMatrix {
  new({
    required Map<PortablePluginLane, PluginLaneDriver> drivers,
    this.evaluator = const PortablePluginCompatibilityEvaluator(),
    Map<PortablePluginLane, PortablePluginClient> clients = const {},
  }) : _drivers = Map.unmodifiable(drivers),
       _clients = Map.unmodifiable(clients);

  final Map<PortablePluginLane, PluginLaneDriver> _drivers;
  final Map<PortablePluginLane, PortablePluginClient> _clients;

  /// The pure compatibility evaluator used for every Plugin × harness lane.
  final PortablePluginCompatibilityEvaluator evaluator;

  /// Preflights every Plugin × harness lane without any driver write.
  ///
  /// Repeated [lanes] collapse into one harness lane. Incompatible lanes are
  /// never handed to their driver. A driver preflight refusal, or a missing
  /// driver, refuses that harness lane before writes.
  Future<PluginLaneMatrixPreflight> preflight({
    required List<PortablePluginPackageReport> plugins,
    required List<PortablePluginLane> lanes,
  }) async {
    final harnessLanes = <PluginHarnessLanePreflight>[];
    for (final lane in {...lanes}) {
      final driver = _drivers[lane];
      final cells = <PluginLaneMatrixCell>[];
      for (final plugin in plugins) {
        final compatibility = evaluator.evaluate(
          plugin,
          lane,
          client: _clients[lane],
        );
        String? refusal;
        if (compatibility.compatible) {
          if (driver == null) {
            refusal =
                'The ${lane.name} Plugin route is not yet available: no lane '
                'driver is registered.';
          } else {
            try {
              await driver.preflight(
                PluginLaneTask(plugin: plugin, compatibility: compatibility),
              );
            } on Object catch (error) {
              // Any throw, an Error included, refuses only this lane.
              refusal = _describe(error);
            }
          }
        }
        cells.add(
          PluginLaneMatrixCell(
            plugin: plugin,
            compatibility: compatibility,
            refusal: refusal,
          ),
        );
      }
      harnessLanes.add(PluginHarnessLanePreflight(lane: lane, cells: cells));
    }
    return PluginLaneMatrixPreflight(lanes: harnessLanes);
  }

  /// Preflights and then runs the matrix under [approval].
  Future<PluginLaneMatrixResult> execute({
    required List<PortablePluginPackageReport> plugins,
    required List<PortablePluginLane> lanes,
    required PluginLaneMatrixApproval approval,
  }) async => run(
    await preflight(plugins: plugins, lanes: lanes),
    approval: approval,
  );

  /// Runs a preflighted matrix.
  ///
  /// Throws [MambaException] before any driver write when an incompatible
  /// lane is not approved: unattended callers need
  /// [PluginLaneMatrixApproval.allowIncompatibleTargets], and interactive
  /// callers must confirm skipping.
  Future<PluginLaneMatrixResult> run(
    PluginLaneMatrixPreflight preflight, {
    required PluginLaneMatrixApproval approval,
  }) async {
    await _approve(preflight, approval);
    final outcomes = <PluginHarnessLaneOutcome>[];
    for (final lane in preflight.lanes) {
      outcomes.add(await _runLane(lane));
    }
    return PluginLaneMatrixResult(lanes: outcomes);
  }

  Future<void> _approve(
    PluginLaneMatrixPreflight preflight,
    PluginLaneMatrixApproval approval,
  ) async {
    final incompatible = preflight.incompatibleLanes;
    if (incompatible.isEmpty || approval.allowIncompatibleTargets) return;
    final confirm = approval.confirmSkippingIncompatible;
    if (confirm == null) {
      throw MambaException(
        'Refusing the Plugin matrix before any write: '
        '${incompatible.length} requested Plugin × harness '
        '${incompatible.length == 1 ? 'lane is' : 'lanes are'} '
        'incompatible. ${_listIncompatible(incompatible)} Pass '
        '--allow-incompatible-targets to skip incompatible lanes and proceed '
        'with compatible ones; the result will still be nonzero.',
      );
    }
    if (!await confirm(preflight)) {
      throw MambaException(
        'The Plugin matrix was not confirmed; nothing was written. '
        '${_listIncompatible(incompatible)}',
      );
    }
  }

  Future<PluginHarnessLaneOutcome> _runLane(
    PluginHarnessLanePreflight preflight,
  ) async {
    final outcomes = <PluginLaneOutcome>[];
    if (preflight.refused) {
      for (final cell in preflight.cells) {
        outcomes.add(_refusedLaneOutcome(cell));
      }
      return PluginHarnessLaneOutcome(lane: preflight.lane, outcomes: outcomes);
    }
    // A lane whose every Plugin is incompatible needs no driver; a compatible
    // Plugin on a lane without one was refused in preflight.
    final driver = _drivers[preflight.lane];
    PluginLaneOutcome? failure;
    for (final cell in preflight.cells) {
      if (!cell.compatible) {
        outcomes.add(_skippedOutcome(cell));
      } else if (failure != null) {
        outcomes.add(_untouchedOutcome(cell, failure));
      } else {
        final outcome = await _runCell(driver!, cell);
        if (outcome.status == PluginLaneStatus.failed) failure = outcome;
        outcomes.add(outcome);
      }
    }
    return PluginHarnessLaneOutcome(lane: preflight.lane, outcomes: outcomes);
  }

  Future<PluginLaneOutcome> _runCell(
    PluginLaneDriver driver,
    PluginLaneMatrixCell cell,
  ) async {
    final steps = PluginLaneSteps();
    try {
      final completion = await driver.run(cell.task, steps);
      return PluginLaneOutcome(
        cell: cell,
        status: PluginLaneStatus.fromCompletion(completion),
        completedSteps: steps.completed,
      );
    } on Object catch (error) {
      // Any throw, an Error included, fails only this lane; other lanes
      // continue and completed work is reported.
      final step = steps.incomplete;
      return PluginLaneOutcome(
        cell: cell,
        status: PluginLaneStatus.failed,
        completedSteps: steps.completed,
        incompleteStep: step,
        message: step == null
            ? 'Failed outside a named step: ${_describe(error)}'
            : 'Step "${ValidationDiagnostics.escape(step)}" did not complete: '
                  '${_describe(error)}',
      );
    }
  }

  PluginLaneOutcome _refusedLaneOutcome(PluginLaneMatrixCell cell) {
    if (!cell.compatible) return _skippedOutcome(cell);
    final refusal = cell.refusal;
    if (refusal != null) {
      return PluginLaneOutcome(
        cell: cell,
        status: PluginLaneStatus.failed,
        incompleteStep: pluginLanePreflightStep,
        message: 'Refused before writes: $refusal',
      );
    }
    return PluginLaneOutcome(
      cell: cell,
      status: PluginLaneStatus.untouched,
      message:
          'The ${cell.lane.name} lane was refused before writes; this Plugin '
          'was not processed.',
    );
  }

  PluginLaneOutcome _skippedOutcome(PluginLaneMatrixCell cell) =>
      PluginLaneOutcome(
        cell: cell,
        status: PluginLaneStatus.skippedIncompatible,
        message: cell.compatibility.describe(),
      );

  PluginLaneOutcome _untouchedOutcome(
    PluginLaneMatrixCell cell,
    PluginLaneOutcome failure,
  ) => PluginLaneOutcome(
    cell: cell,
    status: PluginLaneStatus.untouched,
    message:
        'The ${cell.lane.name} lane stopped at Plugin '
        '"${ValidationDiagnostics.escape(failure.pluginName)}"; this Plugin '
        'was not processed.',
  );
}

String _listIncompatible(List<PluginLaneMatrixCell> cells) =>
    cells.map((cell) => cell.compatibility.describe()).join(' ');

String _describe(Object error) => ValidationDiagnostics.escape(switch (error) {
  MambaException(:final message) => message,
  _ => error.toString(),
});
