import 'package:mamba/mamba.dart';

import '../installation/acquisition_model.dart';
import '../installation/installation_route.dart';
import '../lifecycle/lifecycle_models.dart';
import '../pack/pack_configuration.dart';
import '../pack/pack_models.dart';
import '../pack/pack_state.dart';
import '../pack/pack_validation.dart';

/// One discovered and admitted pack resource offered to the install pipeline.
final class PackCandidate {
  const PackCandidate({
    required this.type,
    required this.name,
    required this.path,
    this.originalPath,
    this.migrated = false,
    this.provenance,
    this.relativePath,
    this.derivedArtifacts = const [],
    required this.profile,
    required this.digest,
    required this.extraFolders,
    required this.origin,
    this.admissionError,
    this.discoveryRoot,
    this.discoveryGroup,
    this.historicalInstallation,
  });

  final PackResourceType type;
  final String name;
  final String path;
  final String? originalPath;
  final bool migrated;
  final AcquisitionProvenance? provenance;
  final String? relativePath;
  final List<ManagedDerivedArtifact> derivedArtifacts;
  final NativeAgentProfile? profile;
  final String digest;
  final Set<String> extraFolders;
  final Map<String, Object?> origin;
  final String? admissionError;
  final String? discoveryRoot;
  final String? discoveryGroup;
  final InstallationRecord? historicalInstallation;
}

/// The persisted group identity of one discovery-grouped candidate.
String packCandidateGroupKey(PackCandidate candidate) =>
    '${candidate.discoveryRoot}\u0000${candidate.discoveryGroup}';

/// The ordering of two candidates by their native identity.
int comparePackCandidates(PackCandidate left, PackCandidate right) =>
    compareCandidateIdentity(
      left.name,
      left.originalPath ?? left.path,
      left.discoveryRoot,
      left.discoveryGroup,
      right.name,
      right.originalPath ?? right.path,
      right.discoveryRoot,
      right.discoveryGroup,
    );

/// Parses `--allow-folder` values of the form `<skill-name>:<root-folder>`.
///
/// [basename] is the host path basename operation so the validation matches
/// the filesystem the command runs against.
Map<String, Set<String>> parseFolderApprovals(
  List<String> values, {
  required String Function(String path) basename,
}) {
  final result = <String, Set<String>>{};
  for (final value in values) {
    final separator = value.indexOf(':');
    if (separator <= 0 || separator == value.length - 1) {
      throw MambaException(
        '--allow-folder requires <skill-name>:<root-folder>: $value',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final name = value.substring(0, separator);
    final folder = value.substring(separator + 1);
    if (basename(folder) != folder || folder == '.' || folder == '..') {
      throw MambaException(
        '--allow-folder must name one root folder: $value',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    result.putIfAbsent(name, () => <String>{}).add(folder);
  }
  return result;
}

/// Applies the pack's exclusion rules, persisted selection decisions, and the
/// request's `only` selection to the admitted candidates.
///
/// This is pure decision logic: every persisted input arrives as a parameter.
List<PackCandidate> selectPackCandidates({
  required List<String> only,
  required PackOperation operation,
  required PackResourceType resourceType,
  required PackDefinition pack,
  required List<PackCandidate> candidates,
  required List<InstallationRecord> existing,
  required Map<String, bool> selectionDecisions,
}) {
  final rules = resourceType == PackResourceType.skill
      ? pack.resources.skills
      : pack.resources.agents;
  if (only.isNotEmpty) {
    final known = <String>{
      ...candidates.map((candidate) => candidate.name),
      ...existing.map((record) => record.name),
    };
    final unknown = only.where((name) => !known.contains(name)).toList();
    if (unknown.isNotEmpty) {
      throw MambaException(
        'Unknown native name(s) in pack ${pack.key}: ${unknown.join(', ')}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    return candidates
        .where((candidate) => only.contains(candidate.name))
        .toList();
  }
  return candidates.where((candidate) {
    if (rules.exclusions.contains(candidate.name) ||
        selectionDecisions[candidate.name] == false) {
      return false;
    }
    if (selectionDecisions[candidate.name] == true) return true;
    if (operation == PackOperation.update &&
        existing.every((record) => record.name != candidate.name)) {
      return true;
    }
    return true;
  }).toList();
}

/// The persisted selection and folder-approval evidence of one pack scope.
///
/// The store reads and writes selection facts in the pack state document. It
/// does not decide anything itself: target resolution, prompting, and
/// candidate construction stay with the lifecycle facade.
final class PackSelectionStore {
  const PackSelectionStore();

  /// The persisted per-resource selection decisions of one pack and scope.
  Map<String, bool> selectionDecisions({
    required PackState state,
    required String packKey,
    required PackResourceType type,
    required LifecycleScope scope,
  }) {
    final result = <String, bool>{};
    for (final selection in state.read().selections) {
      if (selection['packKey'] != packKey ||
          selection['resourceType'] != type.name ||
          selection['scope'] != scope.name ||
          selection['resourceName'] is! String) {
        continue;
      }
      final name = selection['resourceName']! as String;
      if (selection['excluded'] == true ||
          (selection['reason'] == 'declined' &&
              selection['selected'] == false)) {
        result[name] = false;
      } else if (selection['selected'] == true) {
        result[name] = true;
      }
    }
    return result;
  }

  /// Records one interactive selection choice.
  void recordSelectionChoice({
    required PackState state,
    required String packKey,
    required PackResourceType type,
    required LifecycleScope scope,
    required String name,
    required bool selected,
    required String reason,
  }) {
    state.recordSelections([
      <String, Object?>{
        'packKey': packKey,
        'resourceType': type.name,
        'resourceName': name,
        'scope': scope.name,
        'selected': selected,
        'reason': reason,
        'excluded': !selected,
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
      },
    ]);
  }

  /// The group keys the operator previously declined for one pack and scope.
  Set<String> declinedGroups({
    required PackState state,
    required String packKey,
    required PackResourceType type,
    required LifecycleScope scope,
  }) {
    return <String>{
      for (final selection in state.read().selections)
        if (selection['packKey'] == packKey &&
            selection['resourceType'] == type.name &&
            selection['scope'] == scope.name &&
            selection['membership'] == 'group' &&
            selection['selected'] == false &&
            selection['resourceName'] is String)
          selection['resourceName']! as String,
    };
  }

  /// Records that the operator declined one discovery group.
  void recordGroupDecline({
    required PackState state,
    required String packKey,
    required PackCandidate candidate,
    required LifecycleScope scope,
  }) {
    state.recordSelections([
      <String, Object?>{
        'packKey': packKey,
        'resourceType': candidate.type.name,
        'resourceName': packCandidateGroupKey(candidate),
        'scope': scope.name,
        'selected': false,
        'reason': 'declined',
        'excluded': true,
        'membership': 'group',
        'discoveryRoot': candidate.discoveryRoot,
        'group': candidate.discoveryGroup,
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
      },
    ]);
  }

  /// The extra-folder approvals of one pack and scope that may be reused for
  /// the current source and destination selection.
  ///
  /// [requestedTargets] is resolved by the facade from the request, the pack,
  /// and the consumer configuration; the store only matches evidence.
  Map<String, Set<String>> reusableFolderApprovals({
    required PackState state,
    required String packKey,
    required PackResourceType resourceType,
    required LifecycleScope scope,
    required AcquisitionProvenance provenance,
    required List<InstallationRecord> records,
    required Set<String> requestedTargets,
  }) {
    final approvals = state.read().approvals.where((approval) {
      return approval['packKey'] == packKey &&
          approval['resourceType'] == resourceType.name &&
          approval['scope'] == scope.name &&
          approval['sourceRequested'] == provenance.requestedLocator &&
          approval['sourceResolved'] == provenance.resolvedLocator;
    }).toList();
    final result = <String, Set<String>>{};
    for (final approval in approvals) {
      final name = approval['resourceName'];
      final folder = approval['folder'];
      if (name is! String || folder is! String) continue;
      final matchingRecords = records
          .where((record) => record.name == name)
          .toList();
      final destinationMatches = matchingRecords.isEmpty
          ? requestedTargets.contains(approval['destination']) ||
                (requestedTargets.contains('codex') &&
                    const {
                      'shared',
                      'canonical',
                    }.contains(approval['destination']))
          : matchingRecords.any(
              (record) => record.nativeDestination == approval['destination'],
            );
      if (!destinationMatches) continue;
      result.putIfAbsent(name, () => <String>{}).add(folder);
    }
    return result;
  }
}
