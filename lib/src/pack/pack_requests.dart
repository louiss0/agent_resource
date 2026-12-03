import '../lifecycle/lifecycle_scope.dart';
import '../plugin/plugin_install_plan.dart';
import 'pack_models.dart';

/// The interactive prompt surface injected into pack lifecycle execution.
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

/// The lifecycle request of one pack operation.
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
