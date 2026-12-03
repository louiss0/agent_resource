import 'package:mamba/mamba.dart';

import '../pack/pack_models.dart';
import '../pack/pack_requests.dart';
import '../validation/validation_diagnostics.dart';
import 'portable_plugin_compatibility.dart' show PortablePluginLane;

/// The validated target lanes of a `--type plugin` lifecycle request.
///
/// Plugin operations never infer a harness: the request must name explicit
/// selectors and explicit targets, each target must be a supported lane,
/// and activation acknowledgements must match the requested operation.
List<PortablePluginLane> validatePluginInstallRequest(
  PackLifecycleRequest request,
) {
  Never refuse(String message) => throw MambaException(
    message,
    exitCode: PackProcessStatus.invalidInput.code,
  );
  final types = request.resourceTypes.isEmpty
      ? [request.resourceType]
      : request.resourceTypes;
  if (types.length > 1) {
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

/// The context arguments forwarded to a lane's client install handoff.
List<String> pluginContextArguments(PackLifecycleRequest request) => [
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

/// The omitted acquisition links re-expressed relative to the selected
/// [subpath], or null when the link is outside the selection.
///
/// The comparisons fold case like the catalog parser: on a case-insensitive
/// filesystem a materialized path whose casing differs from the configured
/// subpath still names the same directory.
List<String> packRelativeOmittedLinks({
  required String? subpath,
  required List<String> omittedLinkPaths,
}) {
  final foldedSubpath = subpath?.toLowerCase();
  return [
    for (final omitted in omittedLinkPaths)
      if (subpath == null)
        omitted
      else if (omitted.toLowerCase() == foldedSubpath)
        '.'
      else if (omitted.toLowerCase().startsWith('$foldedSubpath/'))
        omitted.substring(subpath.length + 1),
  ];
}
