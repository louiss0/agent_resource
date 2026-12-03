import 'dart:io';

import 'package:file/file.dart' as fslib;

import '../agent_inspection.dart';
import '../conversion/derived_prompt.dart';
import '../harness/harness_catalog.dart';
import '../installation/acquisition_model.dart';
import '../installation/installation_plan.dart';
import '../installation/installation_route.dart';
import '../pack/pack_configuration.dart';
import '../pack/pack_models.dart';
import '../pack/pack_selection.dart';
import '../pack/pack_validation.dart';
import 'agent_lifecycle_service.dart';
import 'lifecycle_state_service.dart';
import 'skill_lifecycle_service.dart';

/// Constructs installation units, routes, and lifecycle resources for pack
/// candidates.
///
/// The factory is pure plan construction: it resolves native geometry through
/// the harness catalog and the two sibling lifecycle services, but publishes
/// nothing itself. The lifecycle facade decides when a unit is needed and the
/// state engine publishes it.
final class PackInstallationUnitFactory {
  const PackInstallationUnitFactory({
    required this.fileSystem,
    required this.skills,
    required this.agents,
    this.operatingSystem,
  });

  final fslib.FileSystem fileSystem;
  final SkillLifecycleService skills;
  final AgentLifecycleService agents;
  final String? operatingSystem;

  InstallationUnitPlan installationUnit(
    LifecycleContext context,
    PackCandidate candidate,
    SkillInstallMethod? method,
    List<String> targets,
    PackResourceType type, {
    Map<String, String> derivedContents = const <String, String>{},
    List<String> promptTargets = const <String>[],
  }) {
    if (type == PackResourceType.agent) {
      final harness = agentHarnessForProfile(candidate.profile!);
      final root = agents.installRoot(context, harness);
      final location = fileSystem.path.join(
        root,
        _agentSpec(
          harness,
        ).installationFileName(candidate.path, candidate.name, fileSystem.path),
      );
      return InstallationUnitPlan(
        resourceType: InstallationResourceType.agent,
        resourceId: candidate.name,
        nativeName: candidate.name,
        profile: candidate.profile!.wireName,
        method: InstallationMethod.copy,
        status: InstallationUnitStatus.planned,
        installationIds: const [],
        entries: [
          InstallationEntryPlan(
            path: location,
            kind: InstallationEntryKind.copy,
            action: InstallationEntryAction.createCopy,
            target: harness.name,
            nativeRoot: root,
            nativeDestination: 'native',
            artifactKind: OwnedArtifactKind.agentFile,
          ),
        ],
        sourcePath: candidate.path,
        sourceDigest: candidate.digest,
        origin: candidate.origin,
      );
    }

    final selectedMethod = method!;
    final entries = <InstallationEntryPlan>[];
    if (selectedMethod == SkillInstallMethod.canonical) {
      final root = fileSystem.path.normalize(context.sharedSkillsRoot());
      final canonical = fileSystem.path.join(root, candidate.name);
      entries.add(
        InstallationEntryPlan(
          path: canonical,
          kind: InstallationEntryKind.content,
          action: InstallationEntryAction.createContent,
          target: targets
              .where(
                (target) =>
                    target != 'shared' &&
                    fileSystem.path.equals(skillRoot(context, target), root),
              )
              .firstOrNull,
          nativeRoot: root,
          nativeDestination: 'canonical',
          artifactKind: OwnedArtifactKind.skillCanonical,
        ),
      );
      for (final target in HarnessCatalog.instance.skillInstallationTargets.map(
        (id) => id.wireName,
      )) {
        if (!targets.contains(target)) continue;
        final exposureRoot = skills.canonicalExposureRoot(context, target);
        entries.add(
          exposureRoot == null
              ? InstallationEntryPlan(
                  path: canonical,
                  kind: InstallationEntryKind.consumer,
                  action: InstallationEntryAction.recordConsumer,
                  target: target,
                )
              : InstallationEntryPlan(
                  path: fileSystem.path.join(exposureRoot, candidate.name),
                  kind: InstallationEntryKind.link,
                  action: InstallationEntryAction.createLink,
                  target: target,
                  linkTarget: canonical,
                  nativeLinkKind: _nativeDirectoryLinkKind,
                  nativeRoot: exposureRoot,
                  nativeDestination: target,
                  artifactKind: OwnedArtifactKind.skillLink,
                ),
        );
      }
    } else {
      for (final target in targets) {
        final root = fileSystem.path.normalize(skillRoot(context, target));
        entries.add(
          InstallationEntryPlan(
            path: fileSystem.path.join(root, candidate.name),
            kind: selectedMethod == SkillInstallMethod.copy
                ? InstallationEntryKind.copy
                : InstallationEntryKind.link,
            action: selectedMethod == SkillInstallMethod.copy
                ? InstallationEntryAction.createCopy
                : InstallationEntryAction.createLink,
            // Shared is a storage destination, not a compatibility profile.
            target: target == 'shared' ? null : target,
            linkTarget: selectedMethod == SkillInstallMethod.sourceLink
                ? candidate.originalPath ?? candidate.path
                : null,
            nativeLinkKind: selectedMethod == SkillInstallMethod.sourceLink
                ? _nativeDirectoryLinkKind
                : null,
            nativeRoot: root,
            nativeDestination: target == 'shared'
                ? 'shared'
                : context.scope == LifecycleScope.user
                ? HarnessCatalog.instance
                      .requireSkillInstallation(HarnessId.fromWire(target))
                      .userInstallationDestination!
                : HarnessCatalog.instance
                      .requireSkillInstallation(HarnessId.fromWire(target))
                      .projectInstallationDestination!,
            artifactKind: selectedMethod == SkillInstallMethod.copy
                ? OwnedArtifactKind.skillCopy
                : OwnedArtifactKind.skillLink,
          ),
        );
      }
    }
    for (final derived in derivedContents.entries) {
      final promptRoot = derivedPromptRoot(context, derived.key);
      entries.add(
        InstallationEntryPlan(
          path: fileSystem.path.join(promptRoot, '${candidate.name}.md'),
          kind: InstallationEntryKind.template,
          action: InstallationEntryAction.createContent,
          nativeRoot: promptRoot,
          nativeDestination: derived.key,
          artifactKind: OwnedArtifactKind.promptTemplate,
          content: derived.value,
        ),
      );
    }
    return InstallationUnitPlan(
      resourceType: InstallationResourceType.skill,
      resourceId: candidate.name,
      nativeName: candidate.name,
      profile: null,
      method: switch (selectedMethod) {
        SkillInstallMethod.canonical => InstallationMethod.canonical,
        SkillInstallMethod.copy => InstallationMethod.copy,
        SkillInstallMethod.sourceLink => InstallationMethod.sourceLink,
      },
      status: InstallationUnitStatus.planned,
      installationIds: const [],
      entries: entries,
      sourcePath: selectedMethod == SkillInstallMethod.sourceLink
          ? candidate.originalPath ?? candidate.path
          : candidate.path,
      sourceDigest: candidate.digest,
      origin: candidate.origin,
      installationRoute: candidate.provenance == null
          ? null
          : InstallationRoute(
              source: candidate.provenance!,
              sourceKind: AcquisitionSourceKind.collection,
              sourceRelativePath: candidate.relativePath!,
              packKey: candidate.origin['packKey'] as String,
              scope: context.scope,
              targets: [
                for (final target in targets)
                  InstallationRouteTarget.values.byName(target),
              ],
              method: switch (selectedMethod) {
                SkillInstallMethod.canonical => InstallationMethod.canonical,
                SkillInstallMethod.copy => InstallationMethod.copy,
                SkillInstallMethod.sourceLink => InstallationMethod.sourceLink,
              },
              derivedArtifacts: candidate.derivedArtifacts,
              promptTargets: derivedContents.isNotEmpty
                  ? derivedContents.keys.toList()
                  : promptTargets,
            ),
    );
  }

  InstallationRoute? routeForRecord(
    LifecycleContext context,
    PackCandidate candidate,
    InstallationRecord record,
  ) {
    if (candidate.type != PackResourceType.skill &&
        candidate.type != PackResourceType.prompt) {
      return null;
    }
    if (candidate.provenance == null) {
      return candidate.historicalInstallation?.installationRoute;
    }
    final method = switch (record.kind) {
      ArtifactKind.skillCanonical => SkillInstallMethod.canonical,
      ArtifactKind.skillLink => SkillInstallMethod.sourceLink,
      ArtifactKind.skillCopy => SkillInstallMethod.copy,
      _ => throw StateError('Not a Skill record.'),
    };
    final targets =
        record.installationRoute?.targets
            .map((target) => target.name)
            .toList() ??
        (record.validatedProfiles.isNotEmpty
            ? record.validatedProfiles
            : [record.nativeDestination]);
    return installationUnit(
      context,
      candidate,
      method,
      targets,
      PackResourceType.skill,
      promptTargets:
          record.installationRoute?.promptTargets ?? const <String>[],
    ).installationRoute;
  }

  LifecycleResource resourceFor(
    PackCandidate candidate,
    SkillInstallMethod? method,
    InstallationUnitPlan unit,
  ) {
    if (candidate.type == PackResourceType.agent) {
      return agents.installationResource(
        agentHarnessForProfile(candidate.profile!),
      );
    }
    return skills.installationResource(
      targets: [
        for (final entry in unit.entries)
          if (entry.kind != InstallationEntryKind.template) ?entry.target,
      ],
      kind: switch (method!) {
        SkillInstallMethod.canonical => ArtifactKind.skillCanonical,
        SkillInstallMethod.copy => ArtifactKind.skillCopy,
        SkillInstallMethod.sourceLink => ArtifactKind.skillLink,
      },
      allowedExtraFolders: candidate.extraFolders,
    );
  }

  LifecycleResource resourceForRecord(
    PackCandidate candidate,
    InstallationRecord record,
  ) {
    if (record.kind == ArtifactKind.agentFile) {
      return agents.installationResource(
        AgentHarness.values.firstWhere(
          (value) => value.name == record.nativeProfile,
        ),
      );
    }
    return skills.installationResource(
      targets:
          candidate.historicalInstallation?.validatedProfiles ??
          record.validatedProfiles,
      kind: record.kind,
      allowedExtraFolders: candidate.extraFolders,
    );
  }

  LifecycleResource resourceForExisting(InstallationRecord record) {
    if (record.kind == ArtifactKind.agentFile) {
      return agents.installationResource(
        AgentHarness.values.firstWhere(
          (value) => value.name == record.nativeProfile,
        ),
      );
    }
    return skills.installationResource(
      targets: record.validatedProfiles,
      kind: record.kind,
    );
  }

  String skillRoot(LifecycleContext context, String target) {
    if (target == 'shared') return context.sharedSkillsRoot();
    final spec = HarnessCatalog.instance.requireSkillInstallation(
      HarnessId.fromWire(target),
    );
    return switch (spec.installationRoot!) {
      SkillInstallationRoot.shared => context.sharedSkillsRoot(),
      SkillInstallationRoot.harness => spec.root(
        context,
        userScope: context.scope == LifecycleScope.user,
      ),
    };
  }

  AgentHarnessSpec _agentSpec(AgentHarness harness) =>
      HarnessCatalog.instance.requireFacet(
        HarnessId.of(harness),
        HarnessFacet.agent,
      ) as AgentHarnessSpec;

  String get _nativeDirectoryLinkKind =>
      (operatingSystem ?? Platform.operatingSystem) == 'windows'
      ? 'windows-directory-symlink'
      : 'posix-directory-symlink';
}
