import 'dart:convert';
import 'dart:io' show FileSystemEntityType, Platform;

import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fslib;
import 'package:mamba/mamba.dart';

import '../pack/pack_models.dart';
import '../services/acquisition_service.dart' show sanitizeLocator;
import '../services/lifecycle_state_service.dart' show LifecycleScope;
import '../validation/validation_diagnostics.dart';
import 'plugin_candidate_discovery.dart';
import 'plugin_lane_drivers.dart';
import 'plugin_lane_matrix.dart';
import 'portable_plugin_compatibility.dart';

/// The approval inputs of `pack install --type plugin`.
final class PluginInstallApproval {
  const PluginInstallApproval({
    this.clientInstall = false,
    this.yes = false,
    this.ackClientsStopped = false,
    this.ackSharedActivation = false,
    this.allowIncompatibleTargets = false,
    this.reviewedPlan,
  });

  /// Whether the activation handoff (`--client-install`) is requested.
  final bool clientInstall;
  final bool yes;
  final bool ackClientsStopped;
  final bool ackSharedActivation;
  final bool allowIncompatibleTargets;

  /// The reviewed plan ID (`--reviewed-plan`).
  final String? reviewedPlan;
}

/// One selected Plugin of a reviewed install plan.
final class PluginInstallPlugin {
  new({required this.candidate, required this.digest});

  final PluginCandidate candidate;

  /// The content digest of the intact package.
  final String digest;

  String get root => candidate.root;
  String get name => candidate.manifestName ?? candidate.root;

  Map<String, Object?> toJson() => <String, Object?>{
    'root': root,
    'name': name,
    'digest': digest,
  };
}

/// The inputs of one Plugin install plan.
final class PluginInstallPlanRequest {
  new({
    required this.pack,
    required Map<String, Object?> source,
    required List<PluginCandidate> plugins,
    required List<PortablePluginLane> lanes,
    required this.scope,
    required this.activate,
    required this.cwd,
    this.projectRoot,
    this.home,
    Map<String, String> environment = const {},
  }) : source = Map.unmodifiable(source),
       plugins = List.unmodifiable(plugins),
       lanes = List.unmodifiable(lanes),
       environment = Map.unmodifiable(environment);

  final String pack;
  final Map<String, Object?> source;
  final List<PluginCandidate> plugins;
  final List<PortablePluginLane> lanes;
  final LifecycleScope scope;
  final bool activate;
  final String cwd;
  final String? projectRoot;
  final String? home;
  final Map<String, String> environment;
}

/// Builds write-free Plugin install plans over the registered lane drivers.
final class PluginInstallPlanner {
  new({
    required this.fileSystem,
    this.registry = PluginLaneDriverRegistry.empty,
    this.evaluator = const PortablePluginCompatibilityEvaluator(),
  });

  final fslib.FileSystem fileSystem;
  final PluginLaneDriverRegistry registry;
  final PortablePluginCompatibilityEvaluator evaluator;

  /// Preflights the whole Plugin × harness matrix without any write.
  Future<PluginInstallPlan> plan(PluginInstallPlanRequest request) async {
    final activations = <String, PluginLaneActivation>{};
    final publications = <String, List<String>>{};
    final drivers = <PortablePluginLane, PluginLaneDriver>{};
    for (final lane in {...request.lanes}) {
      final driver = registry.create(
        PluginInstallLaneContext(
          lane: lane,
          scope: request.scope,
          activate: request.activate,
          cwd: request.cwd,
          projectRoot: request.projectRoot,
          home: request.home,
          environment: request.environment,
        ),
      );
      if (driver != null) {
        drivers[lane] = _PlanningDriver(
          driver,
          request.activate,
          activations,
          publications,
        );
      }
    }
    final matrix = PluginLaneMatrix(drivers: drivers, evaluator: evaluator);
    final preflight = await matrix.preflight(
      plugins: [for (final plugin in request.plugins) plugin.report],
      lanes: request.lanes,
    );
    return PluginInstallPlan._(
      request: request,
      plugins: [
        for (final candidate in request.plugins)
          PluginInstallPlugin(
            candidate: candidate,
            digest: pluginPackageDigest(fileSystem, candidate.path),
          ),
      ],
      preflight: preflight,
      matrix: matrix,
      activations: activations,
      publications: publications,
    );
  }
}

/// Records the publication impact and activation each driver discloses
/// during preflight.
final class _PlanningDriver implements PluginLaneDriver {
  _PlanningDriver(
    this._driver,
    this._activate,
    this._activations,
    this._publications,
  );

  final PluginInstallLaneDriver _driver;
  final bool _activate;
  final Map<String, PluginLaneActivation> _activations;
  final Map<String, List<String>> _publications;

  @override
  Future<void> preflight(PluginLaneTask task) async {
    await _driver.preflight(task);
    final publication = await _driver.describePublication(task);
    if (publication.isNotEmpty) {
      _publications[_activationKey(task.lane, task.plugin.root)] =
          List.unmodifiable(publication);
    }
    if (!_activate) return;
    _activations[_activationKey(task.lane, task.plugin.root)] = await _driver
        .describeActivation(task);
  }

  @override
  Future<PluginLaneCompletion> run(
    PluginLaneTask task,
    PluginLaneSteps steps,
  ) => _driver.run(task, steps);
}

String _activationKey(PortablePluginLane lane, String root) =>
    '${lane.name}\u0000$root';

/// A reviewed, write-free plan of `pack install --type plugin`.
///
/// The plan ID covers the Pack source, every selected package digest, the
/// requested lanes, scope, destination (cwd, project root and home),
/// activation request and every lane's compatibility,
/// refusal and disclosed activation consequences.
final class PluginInstallPlan {
  PluginInstallPlan._({
    required this.request,
    required List<PluginInstallPlugin> plugins,
    required this.preflight,
    required this._matrix,
    required Map<String, PluginLaneActivation> activations,
    required Map<String, List<String>> publications,
  }) : plugins = List.unmodifiable(plugins),
       _activations = Map.unmodifiable(activations),
       _publications = Map.unmodifiable(publications) {
    planId =
        'plan_v1_${sha256.convert(utf8.encode(jsonEncode(_identity()))).toString()}';
  }

  final PluginInstallPlanRequest request;
  final List<PluginInstallPlugin> plugins;
  final PluginLaneMatrixPreflight preflight;
  final PluginLaneMatrix _matrix;
  final Map<String, PluginLaneActivation> _activations;
  final Map<String, List<String>> _publications;

  /// The stable identity of the reviewed plan.
  late final String planId;

  bool get activate => request.activate;

  /// The disclosed activation of one Plugin × harness lane, if any.
  PluginLaneActivation? activationOf(PluginLaneMatrixCell cell) =>
      _activations[_activationKey(cell.lane, cell.plugin.root)];

  /// Every incompatible Plugin × harness lane.
  List<PluginLaneMatrixCell> get incompatibleLanes =>
      preflight.incompatibleLanes;

  /// The committed content or configuration the availability publication
  /// of one Plugin × harness lane writes; empty when private.
  List<String> publicationOf(PluginLaneMatrixCell cell) =>
      _publications[_activationKey(cell.lane, cell.plugin.root)] ?? const [];

  /// Shared publication and activation consequences, one line per lane
  /// consequence.
  List<String> get sharedConsequences => [
    for (final lane in preflight.lanes)
      for (final cell in lane.cells) ...[
        for (final consequence in publicationOf(cell))
          '${lane.lane.name} ${_name(cell)}: '
              '${ValidationDiagnostics.escape(consequence)}',
        if (activationOf(cell) case final activation? when activation.shared)
          for (final consequence in activation.sharedConsequences)
            '${lane.lane.name} ${_name(cell)}: '
                '${ValidationDiagnostics.escape(consequence)}',
      ],
  ];

  /// Whether the plan writes committed repository content or committed
  /// activation/configuration state, through publication or activation.
  bool get hasSharedActivation => sharedConsequences.isNotEmpty;

  /// Runs the reviewed matrix; incompatible lanes are skipped only when
  /// [allowIncompatibleTargets] is set.
  Future<PluginLaneMatrixResult> run({
    required bool allowIncompatibleTargets,
  }) => _matrix.run(
    preflight,
    approval: PluginLaneMatrixApproval.unattended(
      allowIncompatibleTargets: allowIncompatibleTargets,
    ),
  );

  Map<String, Object?> _identity() => <String, Object?>{
    'planVersion': 1,
    'operation': 'pack.install',
    'type': 'plugin',
    'pack': request.pack,
    'source': request.source,
    'scope': request.scope.name,
    // The destination binds the plan: a reviewed ID never approves writes
    // into another workspace, project root or home.
    'destination': <String, Object?>{
      'cwd': request.cwd,
      'projectRoot': request.projectRoot,
      'home': request.home,
    },
    'activation': activate,
    'plugins': [for (final plugin in plugins) plugin.toJson()],
    'lanes': [
      for (final lane in preflight.lanes)
        <String, Object?>{
          'lane': lane.lane.name,
          'plugins': [for (final cell in lane.cells) _cellJson(cell)],
        },
    ],
  };

  Map<String, Object?> _cellJson(PluginLaneMatrixCell cell) =>
      <String, Object?>{
        'plugin': _name(cell),
        'compatibility': cell.compatible ? 'compatible' : 'incompatible',
        'reasons': [
          for (final reason in cell.compatibility.reasons) reason.toJson(),
        ],
        'refusal': cell.refusal,
        'sharedPublication': publicationOf(cell),
        'activation': activationOf(cell)?.toJson(),
      };

  Map<String, Object?> toJson() => <String, Object?>{
    'planId': planId,
    ..._identity(),
    'incompatibleLanes': [
      for (final cell in incompatibleLanes)
        <String, Object?>{
          'lane': cell.lane.name,
          'plugin': _name(cell),
          'reason': cell.compatibility.describe(),
        },
    ],
    'sharedActivation': hasSharedActivation,
    'sharedConsequences': sharedConsequences,
  };

  List<String> renderText() {
    final lines = <String>[
      'review plan $planId',
      '  pack: ${ValidationDiagnostics.escape(request.pack)} '
          'scope=${request.scope.name} '
          'activation=${activate ? 'requested' : 'not requested'}',
      for (final plugin in plugins)
        '  plugin ${ValidationDiagnostics.escape(plugin.name)} '
            'root=${ValidationDiagnostics.escape(plugin.root)} '
            'digest=${plugin.digest}',
      '  matrix:',
    ];
    for (final lane in preflight.lanes) {
      lines.add('    lane ${lane.lane.name}:');
      for (final cell in lane.cells) {
        final name = _name(cell);
        if (!cell.compatible) {
          lines.add('      $name: incompatible');
        } else if (cell.refusal case final refusal?) {
          lines.add('      $name: refused before writes: $refusal');
        } else {
          lines.add('      $name: compatible');
          if (activationOf(cell) case final activation?) {
            lines.add(
              '        activation: '
              '${ValidationDiagnostics.escape(activation.handoff)}',
            );
          }
        }
      }
    }
    final incompatible = incompatibleLanes;
    if (incompatible.isNotEmpty) {
      lines.add('  incompatible lanes:');
      for (final cell in incompatible) {
        lines.add('    - ${cell.compatibility.describe()}');
      }
    }
    final shared = sharedConsequences;
    if (shared.isNotEmpty) {
      lines.add(
        '  shared activation (writes committed repository content or '
        'configuration):',
      );
      for (final consequence in shared) {
        lines.add('    - $consequence');
      }
    }
    return lines;
  }
}

String _name(PluginLaneMatrixCell cell) =>
    ValidationDiagnostics.escape(cell.pluginName);

/// The content digest of the package rooted at [root]: every regular file
/// and link target by Pack-relative path, never following links.
String pluginPackageDigest(fslib.FileSystem fileSystem, String root) {
  final entries = <String>[];
  void walk(String directory, String relative) {
    final children =
        fileSystem.directory(directory).listSync(followLinks: false).toList()
          ..sort((left, right) => left.path.compareTo(right.path));
    for (final child in children) {
      final name = fileSystem.path.basename(child.path);
      final path = relative.isEmpty ? name : '$relative/$name';
      switch (fileSystem.typeSync(child.path, followLinks: false)) {
        case FileSystemEntityType.directory:
          entries.add('d:$path');
          walk(child.path, path);
        case FileSystemEntityType.file:
          final bytes = fileSystem.file(child.path).readAsBytesSync();
          entries.add('f:$path:${sha256.convert(bytes)}');
        case FileSystemEntityType.link:
          entries.add('l:$path:${fileSystem.link(child.path).targetSync()}');
        default:
          entries.add('o:$path');
      }
    }
  }

  walk(root, '');
  return 'sha256:${sha256.convert(utf8.encode(entries.join('\n')))}';
}

/// Refuses an unattended Plugin install before any write when its approval
/// does not satisfy the activation approval contract.
///
/// A provided reviewed plan ID must always match [plan]. Activation
/// (`--client-install`) additionally requires the exact reviewed plan ID,
/// `--yes` and `--ack-clients-stopped`. Any plan with shared impact, through
/// publication or activation, also requires `--ack-shared-activation`.
void requireUnattendedPluginApproval(
  PluginInstallPlan plan,
  PluginInstallApproval approval,
) {
  requireCurrentPluginPlan(plan, approval);
  if (!approval.clientInstall) {
    final missing = <String>[
      if (!approval.yes) '--yes',
      if (plan.hasSharedActivation && !approval.ackSharedActivation)
        '--ack-shared-activation',
    ];
    if (missing.isNotEmpty) {
      _refuse(
        'Unattended Plugin availability publication requires '
        '${missing.join(', ')}; nothing was written.',
      );
    }
    return;
  }
  final missing = <String>[
    if (approval.reviewedPlan == null) '--reviewed-plan ${plan.planId}',
    if (!approval.yes) '--yes',
    if (!approval.ackClientsStopped) '--ack-clients-stopped',
    if (plan.hasSharedActivation && !approval.ackSharedActivation)
      '--ack-shared-activation',
  ];
  if (missing.isNotEmpty) {
    _refuse(
      'Unattended Plugin activation requires ${missing.join(', ')}; nothing '
      'was written. Review the plan with --dry-run first.',
    );
  }
}

/// Refuses a provided reviewed plan ID that is not the current plan, before
/// any review or write.
void requireCurrentPluginPlan(
  PluginInstallPlan plan,
  PluginInstallApproval approval,
) {
  final reviewed = approval.reviewedPlan;
  if (reviewed != null && reviewed != plan.planId) {
    _refuse(
      'The reviewed plan ${ValidationDiagnostics.escape(reviewed)} is not '
      'the current plan ${plan.planId}; review the plan again with '
      '--dry-run. Nothing was written.',
    );
  }
}

Never _refuse(String message) => throw MambaException(
  message,
  exitCode: PackProcessStatus.invalidInput.code,
);

/// The acknowledgement question of an interactive Plugin install review.
///
/// It names every consequence the reviewed [plan] would accept: skipped
/// incompatible lanes, stopped clients and shared activation.
String pluginReviewAcknowledgement(PluginInstallPlan plan) {
  final incompatible = plan.incompatibleLanes.length;
  final acknowledgements = <String>[
    if (incompatible > 0)
      'skip $incompatible incompatible Plugin × harness '
          '${incompatible == 1 ? 'lane' : 'lanes'} (the result stays nonzero)',
    if (plan.activate) 'confirm the affected harness clients are stopped',
    if (plan.hasSharedActivation)
      'accept the shared activation or publication that writes committed '
          'repository content or configuration',
  ];
  final action = plan.activate
      ? 'Install and activate the reviewed Plugin plan ${plan.planId}'
      : 'Publish the reviewed Plugin plan ${plan.planId} for availability '
            'only (not activated)';
  return acknowledgements.isEmpty
      ? '$action?'
      : '$action, and ${acknowledgements.join('; ')}?';
}

/// The exact command that activates [plan]'s Plugins unattended, quoted for
/// PowerShell when [windows] and for a POSIX shell otherwise.
///
/// [pack] is the Pack positional the operator gave, so the rerun resolves
/// the same source: an unconfigured source's synthetic Pack key is not a
/// resolvable positional. It defaults to the plan's Pack key. A remote
/// locator is printed without its credentials, query and fragment, like the
/// recorded source provenance, so the plan never discloses a secret.
String pluginActivationCommand(
  PluginInstallPlan plan, {
  required List<String> selectors,
  String? pack,
  List<String> contextArguments = const [],
  bool allowIncompatibleTargets = false,
  bool? windows,
}) {
  final onWindows = windows ?? Platform.isWindows;
  String quote(String value) => pluginShellQuote(value, windows: onWindows);
  return [
    'agent-resource',
    'pack',
    'install',
    quote(sanitizeLocator(pack ?? plan.request.pack)),
    '--type',
    'plugin',
    for (final selector in selectors) ...['--only', quote(selector)],
    for (final lane in {...plan.request.lanes}) ...['--target', lane.name],
    '--scope',
    plan.request.scope.name,
    for (final argument in contextArguments) quote(argument),
    '--client-install',
    '--ack-clients-stopped',
    if (plan.hasSharedActivation) '--ack-shared-activation',
    if (allowIncompatibleTargets || plan.incompatibleLanes.isNotEmpty)
      '--allow-incompatible-targets',
    '--yes',
    '--reviewed-plan',
    plan.planId,
  ].join(' ');
}

/// Quotes one rerun-command argument: PowerShell single quotes with doubled
/// apostrophes when [windows], POSIX single quotes otherwise.
String pluginShellQuote(String value, {required bool windows}) {
  if (windows) {
    // A leading @, a comma and most punctuation are PowerShell syntax; a
    // backslash is an ordinary path character.
    if (RegExp(r'^[A-Za-z0-9_./:\\-]+$').hasMatch(value)) return value;
    return "'${value.replaceAll("'", "''")}'";
  }
  if (RegExp(r'^[A-Za-z0-9_@%+=:,./-]+$').hasMatch(value)) return value;
  return "'${value.replaceAll("'", r"'\''")}'";
}

/// The structured report of `pack install --type plugin`.
final class PluginInstallReport implements PackOperationReport {
  new({
    required this.plan,
    this.result,
    this.activationCommand,
    this.activated = false,
  });

  final PluginInstallPlan plan;

  /// The matrix result, or `null` for a dry run.
  final PluginLaneMatrixResult? result;

  /// The exact activation rerun command when activation was not performed
  /// for every lane.
  final String? activationCommand;

  /// Whether the activation handoff was approved for this run.
  final bool activated;

  @override
  String get key => 'plugins';

  /// The overall outcome. It never says installed without activation.
  String get outcome {
    final result = this.result;
    if (result == null) return 'preview';
    if (!result.succeeded) return 'incomplete';
    final statuses = {
      for (final lane in result.lanes)
        for (final outcome in lane.outcomes) outcome.status,
    };
    if (statuses.length == 1 && statuses.single == PluginLaneStatus.activated) {
      return 'activated';
    }
    if (!statuses.contains(PluginLaneStatus.activated)) {
      return 'availability-only';
    }
    return 'completed';
  }

  int get exitCode => result?.exitCode ?? 0;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'plan': plan.toJson(),
    'activationApproved': activated,
    'matrix': result?.toJson(),
    'activationCommand': activationCommand,
  };

  @override
  List<String> renderText() {
    final lines = [...plan.renderText()];
    final result = this.result;
    if (result != null) {
      lines.add('lanes:');
      for (final lane in result.lanes) {
        for (final outcome in lane.outcomes) {
          final step = outcome.incompleteStep == null
              ? ''
              : ' incomplete-step=${outcome.incompleteStep}';
          lines.add(
            '  ${lane.lane.name} '
            '${ValidationDiagnostics.escape(outcome.pluginName)}: '
            '${outcome.status.wireName}$step',
          );
          if (outcome.message case final message?) {
            lines.add('    $message');
          }
        }
      }
      lines.add(
        'No batch or cross-harness atomicity is claimed and nothing was '
        'rolled back.',
      );
    }
    if (activationCommand case final command?) {
      lines.add(
        result == null
            ? 'Apply with activation: $command'
            : activated
            ? 'Some lanes are available but not active. Activate with: '
                  '$command'
            : 'Activation was not performed; the Plugins are not active. '
                  'Activate with: $command',
      );
    }
    return lines;
  }
}
