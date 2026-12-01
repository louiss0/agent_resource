import 'package:mamba/mamba.dart';

import '../pack/pack_models.dart';
import '../validation/validation_diagnostics.dart';
import 'plugin_candidate_discovery.dart';

/// Turns explicit Plugin [selectors] into the selected [candidates].
///
/// A selector is either the exact Pack-relative package root of a candidate
/// or a manifest name that exactly one candidate declares. When several
/// candidates declare the same manifest name, only the exact root selects
/// among them. The resolver refuses before anything is written when a
/// selector is unknown or ambiguous, when a selected package is invalid, and
/// when two selected packages carry the same manifest name (they would aim
/// at the same destination). An invalid or colliding candidate that is not
/// selected never invalidates a separate eligible selection. There is no
/// implicit selection of every Plugin.
///
/// The selected candidates keep the inventory order, without duplicates.
List<PluginCandidate> resolvePluginSelection(
  List<PluginCandidate> candidates,
  List<String> selectors,
) {
  if (selectors.isEmpty) {
    _refuse(
      'Plugin selection requires one or more explicit selectors; '
      'there is no implicit selection of every Plugin.',
    );
  }
  final selected = <PluginCandidate>{};
  for (final selector in selectors) {
    selected.add(_resolve(candidates, selector));
  }
  final ordered = [
    for (final candidate in candidates)
      if (selected.contains(candidate)) candidate,
  ];
  final byName = <String, PluginCandidate>{};
  for (final candidate in ordered) {
    if (!candidate.valid || candidate.manifestName == null) {
      _refuse(
        'The selected Plugin ${_quote(candidate.root)} is not a valid '
        'Portable Plugin package; review `pack discover --type plugin`.',
      );
    }
    final other = byName[candidate.manifestName!];
    if (other != null) {
      _refuse(
        'The selected Plugins ${_quote(other.root)} and '
        '${_quote(candidate.root)} both declare the manifest name '
        '${_quote(candidate.manifestName!)}; select only one of them.',
      );
    }
    byName[candidate.manifestName!] = candidate;
  }
  return List<PluginCandidate>.unmodifiable(ordered);
}

PluginCandidate _resolve(List<PluginCandidate> candidates, String selector) {
  final byRoot = [
    for (final candidate in candidates)
      if (candidate.root == selector) candidate,
  ];
  final byName = [
    for (final candidate in candidates)
      if (candidate.manifestName == selector) candidate,
  ];
  if (byRoot.isNotEmpty) {
    final root = byRoot.single;
    if (byName.any((candidate) => !identical(candidate, root))) {
      _refuse(
        'The Plugin selector ${_quote(selector)} is ambiguous: it is the '
        'root of one candidate and the manifest name of another '
        '(${_roots(byName.where((c) => !identical(c, root)))}).',
      );
    }
    return root;
  }
  if (byName.isEmpty) {
    _refuse(
      'No Plugin candidate has the root or manifest name '
      '${_quote(selector)}.',
    );
  }
  if (byName.length > 1) {
    _refuse(
      'Several Plugin candidates declare the manifest name '
      '${_quote(selector)}; select one by its exact root: '
      '${_roots(byName)}.',
    );
  }
  return byName.single;
}

String _roots(Iterable<PluginCandidate> candidates) =>
    (candidates.map((candidate) => candidate.root).toList()..sort()).join(', ');

String _quote(String value) => '"${ValidationDiagnostics.escape(value)}"';

Never _refuse(String message) => throw MambaException(
  message,
  exitCode: PackProcessStatus.invalidInput.code,
);
