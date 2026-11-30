import 'package:mamba/mamba.dart';

import '../pack/pack_configuration.dart';
import '../pack/pack_models.dart';

/// Where the Portable Plugin candidates of one Pack source come from.
///
/// A declared Pack catalog is authoritative: its `[[catalog.plugins]]` roots
/// are the whole Plugin inventory, even when the section is empty or omitted.
/// Only a source without a declared catalog falls back to catalog-less
/// discovery from a Plugin discovery root.
sealed class PluginCandidateSource {
  const PluginCandidateSource();
}

/// The declared Plugin roots of a Pack catalog. Never supplemented by
/// discovery, and an invalid declared root never falls back to it.
final class DeclaredPluginRoots extends PluginCandidateSource {
  const DeclaredPluginRoots(this.entries);

  final List<PluginCatalogEntry> entries;
}

/// The catalog-less Plugin discovery root of a Pack source.
///
/// [relativeRoot] is the Pack source root (`.`) unless the operator chose a
/// subdirectory. Discovery owns its containment check before reading it.
final class PluginDiscoveryRoot extends PluginCandidateSource {
  const PluginDiscoveryRoot(this.relativeRoot);

  final String relativeRoot;
}

/// Decides where Plugin candidates come from for a Pack source with
/// [catalog] (null when the source carries no publisher catalog).
///
/// A declared catalog refuses an operator [discoveryRoot]: the catalog is
/// authoritative and must not be overridden by a discovery root.
PluginCandidateSource resolvePluginCandidateSource(
  SourceCatalog? catalog, {
  String? discoveryRoot,
}) {
  if (catalog != null && catalog.declared) {
    if (discoveryRoot != null) {
      throw MambaException(
        'A declared Pack catalog is authoritative for Plugins; '
        'a Plugin discovery root cannot override it. '
        'Declare the Plugin under [[catalog.plugins]] instead.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    return DeclaredPluginRoots(catalog.plugins);
  }
  return PluginDiscoveryRoot(discoveryRoot ?? '.');
}
