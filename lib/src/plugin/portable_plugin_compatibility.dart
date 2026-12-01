import 'package:mamba/mamba.dart';

import '../harness/harness_id.dart';
import '../validation/validation_diagnostics.dart';
import 'portable_plugin_package_report.dart';

/// The package contract a Portable Plugin lane enforces.
enum PortablePluginContract {
  /// The full Agent Plugins portable package contract.
  fullPortable,

  /// The Compatible portable subset: intact portable behavior a harness is
  /// qualified to consume without conversion. Not a conformance claim.
  compatiblePortableSubset,
}

/// One first-release Portable Plugin harness route.
///
/// Pi and every other harness are deliberately absent: they are not Portable
/// Plugin targets.
enum PortablePluginLane {
  codex(HarnessId.codex, PortablePluginContract.fullPortable),
  claude(HarnessId.claude, PortablePluginContract.compatiblePortableSubset),
  antigravity(
    HarnessId.antigravity,
    PortablePluginContract.compatiblePortableSubset,
  );

  const PortablePluginLane(this.harness, this.contract);

  /// The harness this lane consumes Plugins for.
  final HarnessId harness;

  /// The package contract this lane enforces.
  final PortablePluginContract contract;

  String toJson() => name;

  /// The lane for [harness], or `null` when it is not a Portable Plugin target.
  static PortablePluginLane? forHarness(HarnessId harness) {
    for (final lane in values) {
      if (lane.harness == harness) return lane;
    }
    return null;
  }

  /// The lane for a harness wire name, or `null` for Pi and unknown harnesses.
  static PortablePluginLane? forWire(String harness) {
    for (final lane in values) {
      if (lane.harness.wireName == harness) return lane;
    }
    return null;
  }
}

/// An observed harness client identity, matched exactly against the
/// qualification table.
final class PortablePluginClient {
  const PortablePluginClient({required this.version, required this.platform});

  /// The exact client version string as reported by the client.
  final String version;

  /// The exact platform identifier, such as `linux` or `windows`.
  final String platform;

  bool matches(PortablePluginClientQualification qualification) =>
      qualification.version == version && qualification.platform == platform;
}

/// Recorded evidence that one exact client version on one platform is
/// qualified for a lane, and which target extensions it supports.
final class PortablePluginClientQualification {
  new({
    required this.version,
    required this.platform,
    Set<String> extensionNamespaces = const {},
  }) : extensionNamespaces = Set.unmodifiable(extensionNamespaces);

  /// The exact qualified client version.
  final String version;

  /// The exact qualified platform identifier.
  final String platform;

  /// Target extension namespaces this client is qualified to consume.
  final Set<String> extensionNamespaces;
}

/// What the qualification table knows about one lane.
final class PortablePluginLaneQualification {
  new({
    Set<String> implementedExtensionNamespaces = const {},
    List<PortablePluginClientQualification> clients = const [],
  }) : implementedExtensionNamespaces = Set.unmodifiable(
         implementedExtensionNamespaces,
       ),
       clients = List.unmodifiable(clients);

  /// Extension namespaces the lane's harness implements. Any other namespace
  /// is foreign to the lane.
  final Set<String> implementedExtensionNamespaces;

  /// Every qualified exact client identity for the lane.
  final List<PortablePluginClientQualification> clients;
}

/// The injected source of every extension and client qualification.
///
/// Agent Resource hard-codes no client versions: the table is supplied by
/// qualification evidence, and [none] — the default — qualifies nothing, so
/// every qualification-dependent decision fails closed.
final class PortablePluginQualificationTable {
  new({
    Map<PortablePluginLane, PortablePluginLaneQualification> lanes = const {},
  }) : _lanes = Map.unmodifiable(lanes);

  const PortablePluginQualificationTable._none() : _lanes = const {};

  /// The fail-closed table: no lane implements or qualifies anything.
  static const none = PortablePluginQualificationTable._none();

  final Map<PortablePluginLane, PortablePluginLaneQualification> _lanes;

  /// Whether [lane]'s harness implements [namespace]. A namespace qualified
  /// for any client of the lane is implemented by that lane.
  bool implementsExtension(PortablePluginLane lane, String namespace) {
    final entry = _lanes[lane];
    if (entry == null) return false;
    return entry.implementedExtensionNamespaces.contains(namespace) ||
        entry.clients.any(
          (client) => client.extensionNamespaces.contains(namespace),
        );
  }

  /// Whether qualification evidence proves [namespace] foreign to [lane]:
  /// the table records what the lane implements and [namespace] is not among
  /// it. Without evidence for the lane nothing is proven foreign, so an
  /// extension the harness might implement is never silently ignored.
  bool provesForeign(PortablePluginLane lane, String namespace) =>
      _lanes.containsKey(lane) && !implementsExtension(lane, namespace);

  /// Whether [client] exactly matches a qualified client for [lane].
  bool qualifiesClient(PortablePluginLane lane, PortablePluginClient client) =>
      _clientEntry(lane, client) != null;

  /// Whether [client] is qualified for [lane] and proven to support
  /// [namespace].
  bool qualifiesExtension(
    PortablePluginLane lane,
    PortablePluginClient? client,
    String namespace,
  ) {
    if (client == null) return false;
    final entry = _clientEntry(lane, client);
    return entry != null && entry.extensionNamespaces.contains(namespace);
  }

  PortablePluginClientQualification? _clientEntry(
    PortablePluginLane lane,
    PortablePluginClient client,
  ) {
    for (final qualification
        in _lanes[lane]?.clients ??
            const <PortablePluginClientQualification>[]) {
      if (client.matches(qualification)) return qualification;
    }
    return null;
  }
}

/// Whether the observed client matched the qualification table.
enum PortablePluginClientState {
  /// No client identity was supplied.
  unobserved,

  /// The client does not exactly match any qualified identity for the lane.
  unqualified,

  /// The client exactly matches a qualified identity for the lane.
  qualified,
}

/// Why a Plugin cannot use a lane.
enum PortablePluginIncompatibility {
  /// The package does not satisfy the portable package contract.
  invalidPackage,

  /// Root `mcp.json` is invalid.
  invalidMcpConfiguration,

  /// Root `mcp.json` declares at least one server.
  nonEmptyMcpServers,

  /// An extension the lane's harness implements is not qualified.
  unqualifiedTargetExtension,

  /// No consumable Skill or qualified target extension remains.
  noConsumableBehavior,
}

/// One reason a lane is incompatible.
final class PortablePluginLaneReason {
  new({required this.code, required this.message, this.namespace});

  final PortablePluginIncompatibility code;

  /// A human-readable explanation with untrusted values escaped.
  final String message;

  /// The extension namespace concerned, when the reason is about one.
  final String? namespace;

  Map<String, Object?> toJson() => <String, Object?>{
    'code': code.name,
    'message': message,
    if (namespace != null) 'namespace': namespace,
  };
}

/// The outcome of evaluating one Plugin × harness lane.
///
/// A compatible result means only that the intact package fits the lane's
/// contract. It is never a conformance claim and never promises runtime
/// loading.
final class PortablePluginLaneResult {
  new({
    required this.pluginName,
    required this.root,
    required this.lane,
    required this.clientQualification,
    required List<PortablePluginLaneReason> reasons,
    List<String> qualifiedExtensions = const [],
    List<String> ignoredExtensions = const [],
  }) : reasons = List.unmodifiable(reasons),
       qualifiedExtensions = List.unmodifiable(qualifiedExtensions),
       ignoredExtensions = List.unmodifiable(ignoredExtensions);

  /// The manifest name, when it was valid.
  final String? pluginName;

  /// The validated package root.
  final String root;

  final PortablePluginLane lane;

  /// Whether the supplied client matched the qualification table.
  final PortablePluginClientState clientQualification;

  /// Every reason the lane is incompatible, in evaluation order.
  final List<PortablePluginLaneReason> reasons;

  /// Target extension namespaces included because they are qualified.
  final List<String> qualifiedExtensions;

  /// Extension namespaces proven foreign by the qualification table; they do
  /// not affect eligibility.
  final List<String> ignoredExtensions;

  PortablePluginContract get contract => lane.contract;

  bool get compatible => reasons.isEmpty;

  /// A one-line summary that names the lane and every reason.
  String describe() {
    final subject = pluginName == null
        ? 'The Plugin at ${ValidationDiagnostics.escape(root)}'
        : 'Plugin "$pluginName"';
    final target = '${_contractLabel(contract)} for ${lane.name}';
    if (compatible) {
      return '$subject is compatible with the $target; this is not a '
          'conformance claim and runtime loading is not verified.';
    }
    return '$subject is incompatible with the $target: '
        '${reasons.map((reason) => reason.message).join(' ')}';
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'plugin': pluginName,
    'root': root,
    'lane': lane.toJson(),
    'harness': lane.harness.toJson(),
    'contract': contract.name,
    'compatibility': compatible ? 'compatible' : 'incompatible',
    'conformanceClaimed': false,
    'runtimeLoadingClaimed': false,
    'clientQualification': clientQualification.name,
    'qualifiedExtensions': qualifiedExtensions,
    'ignoredExtensions': ignoredExtensions,
    'reasons': [for (final reason in reasons) reason.toJson()],
  };
}

String _contractLabel(PortablePluginContract contract) => switch (contract) {
  PortablePluginContract.fullPortable => 'full portable contract',
  PortablePluginContract.compatiblePortableSubset =>
    'Compatible portable subset',
};

/// Evaluates one Portable Plugin against one harness lane.
///
/// Evaluation is pure: it reads a validated package report and the injected
/// [qualifications], and never writes or probes a client.
final class PortablePluginCompatibilityEvaluator {
  const PortablePluginCompatibilityEvaluator({
    this.qualifications = PortablePluginQualificationTable.none,
  });

  /// The injected qualification evidence; fail-closed by default.
  final PortablePluginQualificationTable qualifications;

  /// Evaluates [report] for the lane of the harness named [harness].
  ///
  /// Throws [MambaException] when [harness] is Pi or unknown, because neither
  /// is a Portable Plugin target.
  PortablePluginLaneResult evaluateHarness(
    PortablePluginPackageReport report,
    String harness, {
    PortablePluginClient? client,
  }) {
    final lane = PortablePluginLane.forWire(harness);
    if (lane == null) {
      throw MambaException(
        'The harness "${ValidationDiagnostics.escape(harness)}" is not a '
        'Portable Plugin target; choose one of '
        '${PortablePluginLane.values.map((lane) => lane.name).join(', ')}.',
      );
    }
    return evaluate(report, lane, client: client);
  }

  /// Evaluates [report] for [lane], reporting every incompatibility reason.
  PortablePluginLaneResult evaluate(
    PortablePluginPackageReport report,
    PortablePluginLane lane, {
    PortablePluginClient? client,
  }) {
    final reasons = <PortablePluginLaneReason>[];
    final qualified = <String>[];
    final ignored = <String>[];
    if (!report.valid) {
      reasons.add(
        PortablePluginLaneReason(
          code: PortablePluginIncompatibility.invalidPackage,
          message:
              'The package does not satisfy the Agent Plugins '
              '$portablePluginSpecificationVersion package contract.',
        ),
      );
    }
    if (lane.contract == PortablePluginContract.compatiblePortableSubset) {
      _evaluateSubset(report, lane, client, reasons, qualified, ignored);
    }
    return PortablePluginLaneResult(
      pluginName: report.manifestName,
      root: report.root,
      lane: lane,
      clientQualification: client == null
          ? PortablePluginClientState.unobserved
          : qualifications.qualifiesClient(lane, client)
          ? PortablePluginClientState.qualified
          : PortablePluginClientState.unqualified,
      reasons: reasons,
      qualifiedExtensions: qualified,
      ignoredExtensions: ignored,
    );
  }

  void _evaluateSubset(
    PortablePluginPackageReport report,
    PortablePluginLane lane,
    PortablePluginClient? client,
    List<PortablePluginLaneReason> reasons,
    List<String> qualified,
    List<String> ignored,
  ) {
    switch (report.mcpState) {
      case PortablePluginMcpState.absent || PortablePluginMcpState.empty:
        break;
      case PortablePluginMcpState.invalid:
        reasons.add(
          PortablePluginLaneReason(
            code: PortablePluginIncompatibility.invalidMcpConfiguration,
            message:
                'Root mcp.json is invalid; ${lane.name} accepts only an '
                'absent or valid empty mcp.json.',
          ),
        );
      case PortablePluginMcpState.nonEmpty:
        final servers = report.mcpServerNames
            .map(ValidationDiagnostics.key)
            .join(', ');
        reasons.add(
          PortablePluginLaneReason(
            code: PortablePluginIncompatibility.nonEmptyMcpServers,
            message:
                'Root mcp.json declares MCP servers ($servers); '
                '${lane.name} accepts only an absent or empty mcpServers '
                'object.',
          ),
        );
    }
    for (final extension in report.extensionNamespaces) {
      final namespace = extension.namespace;
      if (qualifications.provesForeign(lane, namespace)) {
        ignored.add(namespace);
      } else if (qualifications.qualifiesExtension(lane, client, namespace)) {
        qualified.add(namespace);
      } else {
        // Fail closed: an extension is ignored only when evidence proves it
        // foreign; otherwise it is a target extension that must be qualified.
        final key = ValidationDiagnostics.key(namespace);
        reasons.add(
          PortablePluginLaneReason(
            code: PortablePluginIncompatibility.unqualifiedTargetExtension,
            namespace: namespace,
            message: qualifications.implementsExtension(lane, namespace)
                ? 'Extension $key is implemented by ${lane.name} but no '
                      'qualified client supports it.'
                : 'Extension $key is not proven foreign to ${lane.name} and '
                      'no qualified client supports it.',
          ),
        );
      }
    }
    if (report.skills.isEmpty && qualified.isEmpty) {
      reasons.add(
        PortablePluginLaneReason(
          code: PortablePluginIncompatibility.noConsumableBehavior,
          message:
              'The package has no consumable Skill or qualified '
              '${lane.name} extension.',
        ),
      );
    }
  }
}
