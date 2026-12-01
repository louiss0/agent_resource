import '../services/lifecycle_state_service.dart' show LifecycleScope;
import 'plugin_lane_matrix.dart';
import 'portable_plugin_compatibility.dart';

/// The request context a harness lane driver is created for.
///
/// A driver is created once per invocation and lane, after the activation
/// decision is known, so its preflight can refuse an activation handoff it
/// cannot perform without blocking availability-only publication.
final class PluginInstallLaneContext {
  new({
    required this.lane,
    required this.scope,
    required this.activate,
    required this.cwd,
    this.projectRoot,
    this.home,
    Map<String, String> environment = const {},
  }) : environment = Map.unmodifiable(environment);

  final PortablePluginLane lane;

  /// The installation scope: project (repository/workspace) or user
  /// (personal).
  final LifecycleScope scope;

  /// Whether the caller requested the activation handoff for this run.
  final bool activate;

  final String cwd;
  final String? projectRoot;
  final String? home;
  final Map<String, String> environment;
}

/// What activating one Plugin in one harness lane would do, disclosed for
/// review before any write.
final class PluginLaneActivation {
  new({required this.handoff, List<String> sharedConsequences = const []})
    : sharedConsequences = List.unmodifiable(sharedConsequences);

  /// The activation step, such as a native client installer invocation or a
  /// direct placement into a discovery root.
  final String handoff;

  /// Committed repository content or committed activation/configuration
  /// state this activation writes. Non-empty means shared activation.
  final List<String> sharedConsequences;

  bool get shared => sharedConsequences.isNotEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'handoff': handoff,
    'shared': shared,
    'sharedConsequences': sharedConsequences,
  };
}

/// A harness lane driver of `pack install --type plugin`.
abstract interface class PluginInstallLaneDriver implements PluginLaneDriver {
  /// Describes, without writing, the committed repository content or
  /// committed configuration that availability publication of [task] writes,
  /// such as a shared marketplace registration. Empty means the publication
  /// is private.
  ///
  /// Asked during every preflight, with or without activation; throw to
  /// refuse the lane before writes.
  Future<List<String>> describePublication(PluginLaneTask task);

  /// Describes, without writing, the activation handoff of [task].
  ///
  /// Asked only during the preflight of an activation request; throw to
  /// refuse the lane before writes.
  Future<PluginLaneActivation> describeActivation(PluginLaneTask task);
}

/// Creates the driver of one harness lane for one invocation.
typedef PluginInstallLaneDriverFactory = PluginInstallLaneDriver Function(
  PluginInstallLaneContext context,
);

/// The registered harness lane drivers of Plugin installation.
///
/// A lane without a registered driver is refused before writes with an
/// explicit "route not yet available" lane failure.
final class PluginLaneDriverRegistry {
  const PluginLaneDriverRegistry([
    this._factories =
        const <PortablePluginLane, PluginInstallLaneDriverFactory>{},
  ]);

  /// The registry with no driver: every lane is not yet available.
  static const empty = PluginLaneDriverRegistry();

  final Map<PortablePluginLane, PluginInstallLaneDriverFactory> _factories;

  bool supports(PortablePluginLane lane) => _factories.containsKey(lane);

  /// The driver of [context]'s lane, or `null` when none is registered.
  PluginInstallLaneDriver? create(PluginInstallLaneContext context) =>
      _factories[context.lane]?.call(context);
}
