import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file/file.dart';
import 'package:mamba/mamba.dart';

import '../configuration/effective_configuration.dart';
import '../conversion/derived_prompt.dart';
import '../harness/harness_catalog.dart';
import '../installation/acquisition_model.dart';
import '../installation/installation_plan.dart';
import '../installation/skill_root_markdown_migration.dart';
import '../installation/skill_target_detection.dart'
    show detectSkillInstallationTargets;
import '../services/lifecycle_state_service.dart';
import '../services/pack_installation_unit_factory.dart';
import '../services/pack_prompt_service.dart';
import 'pack_acquisition.dart';
import 'pack_candidate_assembly.dart';
import 'pack_change_set.dart';
import 'pack_configuration.dart';
import 'pack_lane_operations.dart';
import 'pack_models.dart';
import 'pack_operation_support.dart';
import 'pack_policy.dart';
import 'pack_requests.dart';
import 'pack_selection.dart';
import 'pack_state.dart';
import 'pack_validation.dart';

const _legacyRecoveryExitCode = 6;

/// Resolves the effective install view for one pack operation.
typedef PackEffectiveInstallResolver =
    Future<ConfigurationWorkflowResult> Function(
      PackLifecycleRequest request,
      LifecycleContext context,
      PackConfiguration configuration,
      PackDefinition pack,
    );

/// Resolves the installation targets of one candidate.
typedef PackTargetResolver = Future<List<String>> Function(
  PackLifecycleRequest request,
  PackDefinition pack,
  PackConfiguration configuration,
  PackCandidate candidate,
  InstallationRecord? record,
  List<String> targets,
  Set<InstallationTarget> detectedTargets,
);

/// Resolves the install method of one candidate.
typedef PackMethodResolver = Future<SkillInstallMethod?> Function(
  PackLifecycleRequest request,
  PackDefinition pack,
  PackConfiguration configuration,
  PackCandidate candidate,
  InstallationRecord? record,
  ConfigurationWorkflowResult effective,
);

/// The install and update pipeline of the pack lifecycle.
///
/// The pipeline owns candidate review, preflight, per-resource install and
/// update, source association, and the plan persistence around them. Target
/// and method resolution plus the effective-install view stay with the
/// service as injected resolvers so interactive glue keeps one home.
final class PackInstallPipeline {
  const PackInstallPipeline({
    required this.fileSystem,
    required this.lifecycleState,
    required this.unitFactory,
    required this.acquisition,
    required this.catalogReader,
    required this.promptService,
    required this.support,
    required this.candidateAssembly,
    required this.laneOperations,
    required this.resolveEffectiveInstall,
    required this.resolveTargets,
    required this.resolveMethod,
  });

  final FileSystem fileSystem;
  final LifecycleStateService lifecycleState;
  final PackInstallationUnitFactory unitFactory;
  final PackAcquisitionCoordinator acquisition;
  final PackCatalogReader catalogReader;
  final PackPromptService promptService;
  final PackOperationSupport support;
  final PackCandidateAssembly candidateAssembly;
  final PackLaneOperations laneOperations;
  final PackEffectiveInstallResolver resolveEffectiveInstall;
  final PackTargetResolver resolveTargets;
  final PackMethodResolver resolveMethod;

  Future<PackOperationResult> installOrUpdate(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    PackDefinition pack,
  ) async {
    final existing = support
        .targetedRecords(
          request,
          support.packRecords(context, pack.key, request.resourceType),
        )
        .where((record) => record.lifecycle == 'live')
        .toList();
    if (request.operation == PackOperation.update &&
        isSkillFamilyResourceType(request.resourceType)) {
      for (final record in existing) {
        if (record.installationRoute == null) {
          throw MambaException(
            'Cannot update ${record.name}: its legacy installation has no recorded route to verify. Review its source and installation before changing it.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
      }
    }
    if (request.operation == PackOperation.install) {
      final replay = _exactLockReplay(
        request,
        context,
        configuration,
        pack,
        existing,
      );
      if (replay != null) return replay;
    }
    final acquired = await acquisition.acquire(
      pack,
      configuration,
      request: request,
      existing: existing,
    );
    final workspace = acquired.workspace;
    final stagedSkills = <StagedSkill>[];
    try {
      final catalog = catalogReader.read(workspace);
      final reusableFolders = _reusableFolderApprovals(
        request,
        context,
        configuration,
        existing,
        pack,
        workspace.provenance,
      );
      final warnings = packModeWarnings(request, pack);
      final candidates = await candidateAssembly.candidates(
        request,
        context,
        workspace,
        catalog,
        pack,
        acquired.release,
        reusableFolders: reusableFolders,
        stagedSkills: stagedSkills,
        warnings: warnings,
      );
      _requireAcceptedSource(
        pack,
        workspace.provenance,
        existing,
        acquired.release,
      );
      final selectionDecisions = _selectionDecisions(
        context,
        pack.key,
        request.resourceType,
      );
      final declinedGroups = request.only.isEmpty
          ? _declinedGroups(context, pack.key, request.resourceType)
          : const <String>{};
      final effectiveInstall = await resolveEffectiveInstall(
        request,
        context,
        configuration,
        pack,
      );
      final targetSetting = effectiveInstall.settings.singleWhere(
        (setting) => setting.key == EligiblePreference.installTargets.wireName,
      );
      final requestedTargets = (targetSetting.value as List<Object?>)
          .cast<String>();
      final eligibleTargets =
          request.interactive &&
              request.target == null &&
              request.resourceType == PackResourceType.skill
          ? requestedTargets
                .where(
                  (target) => HarnessCatalog.instance.skillInstallationTargets
                      .any((id) => id.wireName == target),
                )
                .toList()
          : requestedTargets;
      final detectedTargets =
          request.interactive &&
              request.resourceType == PackResourceType.skill &&
              eligibleTargets.isEmpty
          ? detectSkillInstallationTargets(context, fileSystem)
          : <InstallationTarget>{};
      var selected =
          selectPackCandidates(
                only: request.only,
                operation: request.operation,
                resourceType: request.resourceType,
                pack: pack,
                candidates: candidates,
                existing: existing,
                selectionDecisions: selectionDecisions,
              )
              .where(
                (candidate) =>
                    !declinedGroups.contains(packCandidateGroupKey(candidate)),
              )
              .toList();
      if (request.operation == PackOperation.install &&
          request.interactive &&
          request.resourceType == PackResourceType.agent) {
        final preferred =
            (effectiveInstall.settings
                        .singleWhere(
                          (setting) =>
                              setting.key ==
                              EligiblePreference.installTargets.wireName,
                        )
                        .value
                    as List<Object?>)
                .cast<String>()
                .where(
                  (target) => InstallationTarget.values.any(
                    (value) => value.name == target,
                  ),
                )
                .toSet();
        if (preferred.isNotEmpty) {
          selected = selected
              .where(
                (candidate) => preferred.contains(
                  agentHarnessForProfile(candidate.profile!).name,
                ),
              )
              .toList();
          if (selected.isEmpty) {
            throw MambaException(
              'No Agent resources match the preferred targets.',
              exitCode: PackProcessStatus.invalidInput.code,
            );
          }
        }
      }
      final declinedGroupCandidates = <PackCandidate>[];
      if (request.interactive && !request.yes && request.only.isEmpty) {
        final review = await _reviewCandidateGroups(selected);
        selected = review.selected;
        declinedGroupCandidates.addAll(review.declined);
        for (final candidate in review.declined) {
          warnings.add(
            PackWarning(
              id: 'group-declined-${candidate.discoveryGroup}',
              message:
                  'Skill group ${candidate.discoveryGroup} was not selected; its resources were skipped.',
            ),
          );
        }
      }
      for (final candidate in selected) {
        final admissionError = candidate.admissionError;
        if (admissionError != null) {
          throw MambaException(
            admissionError,
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
      }
      await _requirePromptViews(
        request,
        selected,
        pack,
        configuration,
        existing,
      );
      _preflightRecords(request, selected, existing);
      final results = <PackResourceResult>[];
      final failures = <String>[];
      final candidateNames = candidates
          .map((candidate) => candidate.name)
          .toSet();
      final absent =
          request.operation == PackOperation.update && request.only.isEmpty
          ? existing
                .where(
                  (record) =>
                      record.lifecycle == 'live' &&
                      !candidateNames.contains(record.name),
                )
                .toList()
          : <InstallationRecord>[];
      final approvedRemoval = {...request.approveRemoval};
      if (request.interactive && !request.yes) {
        for (final record in absent.where(
          (record) => !approvedRemoval.contains(record.name),
        )) {
          if (await support.promptYesNo(
            '${record.name} is absent upstream. Approve its removal?',
          )) {
            approvedRemoval.add(record.name);
          }
        }
      }
      final unapprovedAbsence = absent
          .where((record) => !approvedRemoval.contains(record.name))
          .map((record) => record.name)
          .toList();
      if (unapprovedAbsence.isNotEmpty) {
        throw MambaException(
          'Upstream absence requires explicit removal approval for: ${unapprovedAbsence.join(', ')}. No resource was published.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final actions = <String, String>{};
      final installMethods = <String, SkillInstallMethod?>{};
      final installTargets = <String, List<String>>{};
      final declinedCandidates = <PackCandidate>[];
      final planResources = <PackResourcePlan>[];
      for (final candidate in selected) {
        final records = existing
            .where((record) => record.name == candidate.name)
            .toList();
        if (records.length > 1) {
          throw MambaException(
            'Duplicate managed installations for ${candidate.name}; select an unambiguous target.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        final record = records.isEmpty ? null : records.single;
        final changedPaths = record == null
            ? PackChangeSet.between(null, _candidateBaseline(candidate))
            : record.kind == ArtifactKind.skillLink
            ? const <PackChangedPath>[]
            : PackChangeSet.between(
                record.baseline,
                _candidateBaseline(candidate),
              );
        if (record == null) {
          if (request.operation == PackOperation.update &&
              !request.only.contains(candidate.name) &&
              selectionDecisions[candidate.name] != true) {
            if (request.skipNew) {
              actions[candidate.name] = 'skipped';
              continue;
            }
            final includeNew =
                request.includeNew ||
                request.interactive &&
                    !request.yes &&
                    await support.promptYesNo(
                      '${candidate.name} is new upstream. Include it?',
                    );
            if (!includeNew) {
              declinedCandidates.add(candidate);
              actions[candidate.name] = 'observed';
              warnings.add(
                PackWarning(
                  id: 'new-resource-unselected',
                  message:
                      '${candidate.name} is new and was not selected; use --only to review inclusion.',
                ),
              );
              planResources.add(
                PackResourcePlan(
                  type: request.resourceType.name,
                  name: candidate.name,
                  action: 'observed',
                  changedPaths: changedPaths,
                ),
              );
              continue;
            }
          }
          final targets = await resolveTargets(
            request,
            pack,
            configuration,
            candidate,
            null,
            eligibleTargets,
            detectedTargets,
          );
          final method = await resolveMethod(
            request,
            pack,
            configuration,
            candidate,
            null,
            effectiveInstall,
          );
          if (method == SkillInstallMethod.sourceLink && candidate.migrated) {
            throw MambaException(
              'source-link cannot migrate loose root files for ${candidate.name} '
              'without changing the user-owned target; move them into references/ or assets/ first.',
              exitCode: PackProcessStatus.invalidInput.code,
            );
          }
          actions[candidate.name] = 'install';
          installTargets[candidate.name] = targets;
          installMethods[candidate.name] = method;
          planResources.add(
            PackResourcePlan(
              type: request.resourceType.name,
              name: candidate.name,
              action: 'install',
              method: candidate.type == PackResourceType.agent
                  ? 'copy'
                  : method?.name,
              methodOrigin: candidate.type == PackResourceType.agent
                  ? 'native-profile'
                  : (effectiveInstall.settings
                                .singleWhere(
                                  (setting) =>
                                      setting.key ==
                                      EligiblePreference
                                          .installSkillMethod
                                          .wireName,
                                )
                                .value ==
                            null
                        ? 'built-in-default'
                        : effectiveInstall.settings
                              .singleWhere(
                                (setting) =>
                                    setting.key ==
                                    EligiblePreference
                                        .installSkillMethod
                                        .wireName,
                              )
                              .origin
                              .wireName),
              targets: targets,
              targetOrigin:
                  candidate.type == PackResourceType.agent &&
                      request.target == null &&
                      !request.interactive
                  ? 'native-profile'
                  : eligibleTargets.isEmpty
                  ? candidate.type == PackResourceType.agent
                        ? 'native-profile'
                        : detectedTargets.length == 1 &&
                              targets.length == 1 &&
                              detectedTargets.single.name == targets.single
                        ? 'detection'
                        : 'interactive-selection'
                  : effectiveInstall.settings
                        .singleWhere(
                          (setting) =>
                              setting.key ==
                              EligiblePreference.installTargets.wireName,
                        )
                        .origin
                        .wireName,
              changedPaths: changedPaths,
              blockers: request.dryRun ? const <String>[] : const <String>[],
            ),
          );
          continue;
        }
        if (record.kind == ArtifactKind.skillLink && candidate.migrated) {
          throw MambaException(
            'source-link cannot migrate loose root files for ${candidate.name} '
            'without changing the user-owned target; move them into references/ or assets/ first.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        final modification = lifecycleState.verify(record);
        final sameBytes = record.kind == ArtifactKind.skillLink
            ? record.origin['contentDigest'] == candidate.digest
            : candidate.digest == record.baseline.digest;
        final originChanged =
            jsonEncode(record.origin) != jsonEncode(candidate.origin);
        final action = request.operation == PackOperation.install
            ? 'unchanged'
            : record.kind == ArtifactKind.skillLink &&
                  modification == ModificationStatus.unchanged
            ? 'observed'
            : sameBytes &&
                  modification == ModificationStatus.unchanged &&
                  !originChanged
            ? 'unchanged'
            : modification != ModificationStatus.unchanged &&
                  request.keepLocal.contains(record.name)
            ? 'keptLocal'
            : modification != ModificationStatus.unchanged
            ? 'replaceLocal'
            : 'update';
        actions[candidate.name] = action;
        final previousSnapshot = support.currentSnapshotRef(context, record);
        planResources.add(
          PackResourcePlan(
            type: request.resourceType.name,
            name: candidate.name,
            action: action,
            method: PackOperationSupport.recordMethod(record.kind),
            methodOrigin: 'installation-record',
            targets: record.validatedProfiles,
            targetOrigin: 'installation-record',
            previousSnapshot: previousSnapshot,
            snapshot:
                action == 'unchanged' ||
                    action == 'observed' ||
                    action == 'keptLocal'
                ? previousSnapshot
                : null,
            localEdit: modification == ModificationStatus.unchanged
                ? null
                : modification.name,
            linkOnly: record.kind == ArtifactKind.skillLink,
            changedPaths: record.kind == ArtifactKind.skillLink
                ? const <PackChangedPath>[]
                : changedPaths,
          ),
        );
      }
      for (final record in absent) {
        actions[record.name] = 'remove';
        planResources.add(
          PackResourcePlan(
            type: request.resourceType.name,
            name: record.name,
            action: 'remove',
            method: PackOperationSupport.recordMethod(record.kind),
            targets: record.validatedProfiles,
            previousSnapshot: support.currentSnapshotRef(context, record),
            changedPaths: PackChangeSet.between(record.baseline, null),
            linkOnly: record.kind == ArtifactKind.skillLink,
          ),
        );
      }
      final derivedAssessments =
          <String, Map<String, DerivedPromptAssessment>>{};
      final derivedType =
          request.resourceType == PackResourceType.skill ||
          request.resourceType == PackResourceType.prompt;
      final derivedHarnesses = derivedType
          ? promptCapableHarnesses()
          : <String>[];
      for (final harness in request.promptTargets) {
        if (!isPromptCapableTarget(harness)) {
          throw MambaException(
            '--prompt-target $harness is not prompt-capable; '
            '${derivedHarnesses.isEmpty ? 'no catalog harness' : 'only ${derivedHarnesses.join(', ')}'} '
            'publishes a native Prompt template.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
      }
      final offersDerived =
          derivedType &&
          derivedHarnesses.isNotEmpty &&
          (request.promptTargets.isNotEmpty ||
              (request.interactive &&
                  !request.yes &&
                  context.scope == LifecycleScope.project));
      if (offersDerived) {
        final perCandidate =
            <PackCandidate, Map<String, DerivedPromptAssessment>>{};
        final eligible = <String>[];
        final ineligible = <String>[];
        for (final candidate in selected) {
          if (actions[candidate.name] != 'install') continue;
          final perHarness = await candidateAssembly.derivedPromptAssessments(
            candidate.path,
            derivedHarnesses,
          );
          perCandidate[candidate] = perHarness;
          if (perHarness.values.any((a) => a.eligible)) {
            eligible.add(candidate.name);
          }
          for (final assessment in perHarness.values) {
            if (assessment.manualOnly && !assessment.eligible) {
              ineligible.add(
                '${candidate.name} for ${assessment.harness} '
                '(${assessment.reasons.join('; ')})',
              );
            }
          }
        }
        var derive = List<String>.of(request.promptTargets);
        if (derive.isEmpty) {
          for (final line in ineligible) {
            stdout.writeln('Ineligible for a derived Prompt: $line');
          }
          if (eligible.isNotEmpty) {
            derive = await _offerPromptTargets(
              'Publish Prompt templates for: ${eligible.join(', ')}',
              derivedHarnesses,
            );
          }
        }
        if (derive.isNotEmpty) {
          for (final candidate in perCandidate.keys) {
            final perHarness = perCandidate[candidate]!;
            final usable = <String, DerivedPromptAssessment>{};
            for (final harness in derive) {
              final assessment = perHarness[harness];
              if (assessment == null || !assessment.manualOnly) {
                if (request.promptTargets.isNotEmpty) {
                  warnings.add(
                    PackWarning(
                      id: 'derived-prompt-not-manual-only',
                      message:
                          '${candidate.name}: no derived Prompt for $harness: '
                          'not manual-only',
                    ),
                  );
                }
                continue;
              }
              if (!assessment.eligible) {
                if (request.promptTargets.isNotEmpty) {
                  throw MambaException(
                    '${candidate.name} is ineligible for a derived Prompt on '
                    '$harness: '
                    '${assessment.reasons.join('; ')}',
                    exitCode: PackProcessStatus.invalidInput.code,
                  );
                }
                continue;
              }
              usable[harness] = assessment;
            }
            if (usable.isNotEmpty) {
              derivedAssessments[candidate.name] = usable;
            }
          }
          if (request.promptTargets.isNotEmpty && derivedAssessments.isEmpty) {
            throw MambaException(
              '--prompt-target ${request.promptTargets.join(' ')} has no '
              'effect: no selected Skill is a manual-only Prompt for the '
              'requested harness; omit the flag to install only the Skills.',
              exitCode: PackProcessStatus.invalidInput.code,
            );
          }
        }
      }
      final plan = PackPlan.create(
        operation: '${request.resourceType.name}s.${request.operation.name}',
        context: {
          ...support.contextJson(request, context, configuration),
          'scopeOrigin': (request.scopeExplicit ?? (request.scope != null))
              ? 'explicit-argument'
              : request.scope != null || context.scope == LifecycleScope.user
              ? 'interactive-selection'
              : 'built-in-default',
          'preferenceOrigins': [
            for (final setting in effectiveInstall.settings)
              if (setting.key == EligiblePreference.installTargets.wireName ||
                  setting.key == EligiblePreference.installSkillMethod.wireName)
                setting.toJson(),
          ],
        },
        source: support.sourceJson(pack, workspace.provenance),
        resources: planResources,
        warnings: warnings,
        policy: packPolicyChange(request, pack),
      );
      await support.confirmPlan(request, plan);
      return await support.publishPackMutation(request, context, pack, () async {
        var recoveryRequired = false;
        for (final candidate in selected) {
          if (recoveryRequired) {
            results.add(
              support.result(request, candidate.name, 'notAttempted'),
            );
            continue;
          }
          final action = actions[candidate.name];
          final records = existing
              .where((record) => record.name == candidate.name)
              .toList();
          try {
            if (action == null || action == 'skipped') continue;
            final record = records.isEmpty ? null : records.single;
            final changedPaths = record == null
                ? PackChangeSet.between(null, _candidateBaseline(candidate))
                : record.kind == ArtifactKind.skillLink
                ? const <PackChangedPath>[]
                : PackChangeSet.between(
                    record.baseline,
                    _candidateBaseline(candidate),
                  );
            if (record == null) {
              if (action == 'observed') {
                results.add(
                  support.result(
                    request,
                    candidate.name,
                    'observed',
                    changedPaths: changedPaths,
                  ),
                );
                continue;
              }
              final outcome = await _installCandidate(
                request,
                context,
                pack,
                candidate,
                configuration,
                targets: installTargets[candidate.name]!,
                method: installMethods[candidate.name],
                derived: derivedAssessments[candidate.name],
              );
              final snapshot = request.dryRun
                  ? null
                  : support.recordSnapshots(context, pack.key, candidate);
              results.add(
                support.result(
                  request,
                  candidate.name,
                  outcome,
                  snapshot: snapshot,
                  linkOnly: support.isSourceLink(context, pack.key, candidate),
                  changedPaths: changedPaths,
                ),
              );
            } else {
              final previousSnapshot = support.currentSnapshotRef(
                context,
                record,
              );
              final outcome = await _updateCandidate(
                request,
                context,
                pack,
                candidate,
                record,
              );
              final snapshot = request.dryRun || outcome == 'keptLocal'
                  ? previousSnapshot
                  : support.recordSnapshots(context, pack.key, candidate);
              results.add(
                support.result(
                  request,
                  candidate.name,
                  outcome,
                  previousSnapshot: previousSnapshot,
                  snapshot: snapshot,
                  linkOnly: record.kind == ArtifactKind.skillLink,
                  changedPaths: changedPaths,
                ),
              );
            }
          } on MambaException catch (error) {
            failures.add('${candidate.name}: ${error.message}');
            results.add(support.result(request, candidate.name, 'failed'));
            if (error.exitCode == _legacyRecoveryExitCode ||
                error.exitCode == PackProcessStatus.recoveryRequired.code) {
              recoveryRequired = true;
            }
          }
        }

        for (final record in absent) {
          if (recoveryRequired) {
            results.add(support.result(request, record.name, 'notAttempted'));
            continue;
          }
          if (!request.dryRun) {
            await laneOperations.removeRecord(request, context, record);
            PackState(
              fileSystem: fileSystem,
              stateDirectory: context.stateRoot(),
            ).markInstallationNoncurrent(record.installationId);
          }
          results.add(
            support.result(
              request,
              record.name,
              'removed',
              changedPaths: PackChangeSet.between(record.baseline, null),
            ),
          );
        }

        if (!request.dryRun) {
          support.persistPackOperation(
            context: context,
            plan: plan,
            results: results,
            outcome: failures.isEmpty ? 'completed' : 'failed',
            packKey: pack.key,
            type: request.resourceType,
            provenance: workspace.provenance,
            candidates: candidates,
            noSave: request.noSave,
          );
        }
        if (failures.isNotEmpty) {
          throw MambaException(
            'Pack operation completed with resource failures: ${failures.join(' | ')}',
            exitCode: recoveryRequired
                ? PackProcessStatus.recoveryRequired.code
                : PackProcessStatus.failure.code,
          );
        }
        if (!request.dryRun && !request.noSave) {
          for (final candidate in declinedCandidates) {
            _recordSelectionChoice(
              context,
              pack.key,
              request.resourceType,
              candidate.name,
              selected: false,
              reason: 'declined',
            );
          }
          for (final candidate in declinedGroupCandidates) {
            _recordGroupDecline(context, pack.key, candidate);
          }
        }
        if (!request.dryRun &&
            request.operation == PackOperation.update &&
            request.savePolicy &&
            request.persistPolicy &&
            !request.noSave) {
          if (pack.update.track is ReleaseTrack) {
            savePackPolicy(
              fileSystem: fileSystem,
              configPath: configuration.configPath,
              packKey: pack.key,
              bump: request.bump,
              includePrerelease: request.includePrerelease,
            );
          }
        }
        return PackOperationResult(
          operation: '${request.resourceType.name}s.${request.operation.name}',
          outcome: request.dryRun
              ? 'preview'
              : results.every(
                  (result) => result.disposition == PackDisposition.unchanged,
                )
              ? 'no-op'
              : 'completed',
          context: plan.context,
          source: support.sourceJson(pack, workspace.provenance),
          resources: results,
          warnings: warnings,
          dryRun: request.dryRun,
          plan: plan,
        );
      });
    } finally {
      for (final staged in stagedSkills) {
        await staged.close();
      }
      await workspace.close();
    }
  }

  void _preflightRecords(
    PackLifecycleRequest request,
    List<PackCandidate> selected,
    List<InstallationRecord> existing,
  ) {
    final selectedNames = selected.map((candidate) => candidate.name).toSet();
    for (final choice in [...request.keepLocal, ...request.replaceLocal]) {
      if (!selectedNames.contains(choice)) {
        throw MambaException(
          'Local-edit choice is outside the selected resources: $choice.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    }
    for (final candidate in selected) {
      final records = existing
          .where((record) => record.name == candidate.name)
          .toList();
      if (records.length > 1) {
        throw MambaException(
          'Duplicate managed installations for ${candidate.name}; select an unambiguous target.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      if (records.isEmpty) continue;
      final record = records.single;
      final route = record.installationRoute;
      if (request.operation == PackOperation.update &&
          candidate.type == PackResourceType.skill &&
          route != null &&
          route.sourceRelativePath != candidate.relativePath) {
        throw MambaException(
          'The upstream path for ${record.name} changed; refusing to replace its recorded source without explicit review.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final modification = lifecycleState.verify(record);
      if (request.operation == PackOperation.install &&
          ((record.kind != ArtifactKind.skillLink &&
                  candidate.digest != record.baseline.digest) ||
              modification != ModificationStatus.unchanged)) {
        throw MambaException(
          'Ordinary install cannot advance or replace the exact locked state for ${record.name}; use update.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      if (request.operation == PackOperation.update &&
          modification != ModificationStatus.unchanged &&
          !request.keepLocal.contains(record.name) &&
          !request.replaceLocal.contains(record.name)) {
        throw MambaException(
          'Local edits to ${record.name} require --keep-local or --replace-local before any resource is published.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    }
  }

  PackOperationResult? _exactLockReplay(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    PackDefinition pack,
    List<InstallationRecord> existing,
  ) {
    if (existing.isEmpty || pack.update.track is ReleaseTrack) return null;
    final expectedLocator = _expectedLocator(pack);
    final selected = request.only.isEmpty
        ? existing.where((record) => record.lifecycle == 'live').toList()
        : existing
              .where(
                (record) =>
                    record.lifecycle == 'live' &&
                    request.only.contains(record.name),
              )
              .toList();
    if (selected.isEmpty ||
        (request.only.isNotEmpty && selected.length != request.only.length)) {
      return null;
    }
    for (final record in selected) {
      final source = record.origin['source'];
      if (source is! Map<String, Object?> ||
          source['requestedLocator'] != expectedLocator ||
          jsonEncode(record.origin['track']) !=
              jsonEncode(support.trackJson(pack.update.track)) ||
          lifecycleState.verify(record) != ModificationStatus.unchanged) {
        return null;
      }
    }
    final source = <String, Object?>{
      'pack': pack.key,
      'track': support.trackJson(pack.update.track),
      'exactLockReplay': true,
    };
    final snapshotRefs = {
      for (final record in selected)
        record.name: support.currentSnapshotRef(context, record),
    };
    final plan = PackPlan.create(
      operation: '${request.resourceType.name}s.install',
      context: {
        ...support.contextJson(request, context, configuration),
        'scopeOrigin': (request.scopeExplicit ?? (request.scope != null))
            ? 'explicit-argument'
            : request.scope != null || context.scope == LifecycleScope.user
            ? 'interactive-selection'
            : 'built-in-default',
      },
      source: source,
      resources: [
        for (final record in selected)
          PackResourcePlan(
            type: request.resourceType.name,
            name: record.name,
            action: 'unchanged',
            method: PackOperationSupport.recordMethod(record.kind),
            methodOrigin: 'installation-record',
            targets: record.validatedProfiles,
            targetOrigin: 'installation-record',
            previousSnapshot: snapshotRefs[record.name],
            snapshot: snapshotRefs[record.name],
            linkOnly: record.kind == ArtifactKind.skillLink,
          ),
      ],
    );
    return PackOperationResult(
      operation: '${request.resourceType.name}s.install',
      outcome: 'no-op',
      context: plan.context,
      source: source,
      resources: [
        for (final record in selected)
          support.result(
            request,
            record.name,
            'unchanged',
            snapshot: snapshotRefs[record.name],
            linkOnly: record.kind == ArtifactKind.skillLink,
          ),
      ],
      dryRun: request.dryRun,
      plan: plan,
    );
  }

  String _expectedLocator(PackDefinition pack) => switch (pack.source) {
    LocalPackSource local => local.path,
    GitHubPackSource github => 'https://${github.host}/${github.repository}',
    GitPackSource git => git.url,
    DownloadPackSource download => download.url,
  };

  Future<String> _installCandidate(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackDefinition pack,
    PackCandidate candidate,
    PackConfiguration configuration, {
    required List<String> targets,
    required SkillInstallMethod? method,
    Map<String, DerivedPromptAssessment>? derived,
  }) async {
    if (request.dryRun) return 'installed';
    final unit = unitFactory.installationUnit(
      context,
      candidate,
      method,
      targets,
      request.resourceType,
      derivedContents: {
        for (final entry
            in derived?.entries ??
                const <MapEntry<String, DerivedPromptAssessment>>[])
          if (entry.value.content != null) entry.key: entry.value.content!,
      },
    );
    final resource = unitFactory.resourceFor(candidate, method, unit);
    final outcome = await lifecycleState.installResourceUnit(
      resource: resource,
      context: context,
      unit: unit,
    );
    return switch (outcome.status) {
      InstallationUnitStatus.installed => 'installed',
      InstallationUnitStatus.unchanged => 'unchanged',
      _ => throw MambaException(
        'Publication ended as ${outcome.status.wireName}; transaction ${outcome.transactionId}.',
        exitCode: outcome.status == InstallationUnitStatus.recoveryRequired
            ? PackProcessStatus.recoveryRequired.code
            : PackProcessStatus.failure.code,
      ),
    };
  }

  Future<String> _updateCandidate(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackDefinition pack,
    PackCandidate candidate,
    InstallationRecord record,
  ) async {
    final sameBytes = record.kind == ArtifactKind.skillLink
        ? record.origin['contentDigest'] == candidate.digest
        : candidate.digest == record.baseline.digest;
    if (request.operation == PackOperation.install) {
      if (!sameBytes ||
          lifecycleState.verify(record) != ModificationStatus.unchanged) {
        throw MambaException(
          'Ordinary install cannot advance or replace the exact locked state for ${record.name}; use update.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      return 'unchanged';
    }
    final modification = lifecycleState.verify(record);
    final originChanged =
        jsonEncode(record.origin) != jsonEncode(candidate.origin);
    if (sameBytes &&
        modification == ModificationStatus.unchanged &&
        !originChanged) {
      return 'unchanged';
    }
    if (record.kind == ArtifactKind.skillLink &&
        modification == ModificationStatus.unchanged) {
      if (!request.dryRun) {
        await lifecycleState.updateOrigin(
          context: context,
          installationId: record.installationId,
          expectedOrigin: record.origin,
          installationRoute: unitFactory.routeForRecord(
            context,
            candidate,
            record,
          ),
          origin: {
            ...candidate.origin,
            'targetObservation': {
              'contentDigest': candidate.digest,
              'ownership': 'user-owned-target',
            },
          },
        );
      }
      return 'observed';
    }
    if (sameBytes && modification == ModificationStatus.unchanged) {
      if (!request.dryRun) {
        await lifecycleState.updateOrigin(
          context: context,
          installationId: record.installationId,
          expectedOrigin: record.origin,
          installationRoute: unitFactory.routeForRecord(
            context,
            candidate,
            record,
          ),
          origin: candidate.origin,
        );
      }
      return 'updated';
    }
    if (modification != ModificationStatus.unchanged) {
      if (request.keepLocal.contains(record.name)) return 'keptLocal';
      if (!request.replaceLocal.contains(record.name)) {
        throw MambaException(
          'Local edits to ${record.name} require --keep-local or --replace-local.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    }
    if (request.dryRun) return 'updated';
    if (modification != ModificationStatus.unchanged) {
      support.recordEditedSnapshot(context, record);
    }
    final resource = unitFactory.resourceForRecord(candidate, record);
    await laneOperations.replaceRecord(
      request,
      context,
      resource,
      record,
      candidate,
    );
    return 'updated';
  }

  Future<PackOperationResult> associateSource(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    PackDefinition pack,
  ) async {
    final changing = request.operation == PackOperation.sourceChange;
    final destination = changing ? configuration.findPack(request.to!) : pack;
    if (destination == null) {
      throw MambaException(
        'The --to pack is not configured: ${request.to}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final acquired = await acquisition.acquire(
      destination,
      configuration,
      request: request,
      existing: support.packRecords(context, pack.key, request.resourceType),
    );
    final workspace = acquired.workspace;
    try {
      final catalog = catalogReader.read(workspace);
      if (catalog == null) {
        throw MambaException(
          'Source association requires an explicit publisher catalog with stable resource identities.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final candidates = await candidateAssembly.candidates(
        request,
        context,
        workspace,
        catalog,
        destination,
        acquired.release,
      );
      final byName = {
        for (final candidate in candidates) candidate.name: candidate,
      };
      final records = changing
          ? support
                .packRecords(context, pack.key, request.resourceType)
                .where((record) => record.lifecycle == 'live')
                .toList()
          : lifecycleState.records(context).where((record) {
              final expectedKind =
                  request.resourceType == PackResourceType.skill
                  ? const {
                      ArtifactKind.skillCopy,
                      ArtifactKind.skillLink,
                      ArtifactKind.skillCanonical,
                    }
                  : const {ArtifactKind.agentFile};
              return request.only.contains(record.name) &&
                  expectedKind.contains(record.kind) &&
                  record.lifecycle == 'live' &&
                  record.origin['status'] == 'unknown';
            }).toList();
      if (records.isEmpty ||
          (!changing && records.length != request.only.length)) {
        throw MambaException(
          'Source association requires unambiguous adopted records with unknown origin.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      for (final record in records) {
        final candidate = byName[record.name];
        if (candidate == null || candidate.digest != record.baseline.digest) {
          throw MambaException(
            'The reviewed source does not match the complete installed baseline for ${record.name}.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        if (lifecycleState.verify(record) != ModificationStatus.unchanged) {
          throw MambaException(
            'Local edits must be reviewed before source association for ${record.name}.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
      }
      final plan = PackPlan.create(
        operation:
            '${request.resourceType.name}s.source.${changing ? 'change' : 'associate'}',
        context: support.contextJson(request, context, configuration),
        source: support.sourceJson(destination, workspace.provenance),
        resources: [
          for (final record in records)
            PackResourcePlan(
              type: request.resourceType.name,
              name: record.name,
              action: changing ? 'sourceChange' : 'sourceAssociate',
              method: PackOperationSupport.recordMethod(record.kind),
              targets: record.validatedProfiles,
              previousSnapshot: support.currentSnapshotRef(context, record),
              snapshot: support.currentSnapshotRef(context, record),
              linkOnly: record.kind == ArtifactKind.skillLink,
            ),
        ],
      );
      await support.confirmPlan(request, plan);
      return await support.publishPackMutation(request, context, pack, () async {
        final results = <PackResourceResult>[];
        for (final record in records) {
          final candidate = byName[record.name]!;
          await lifecycleState.updateOrigin(
            context: context,
            installationId: record.installationId,
            expectedOrigin: record.origin,
            installationRoute: unitFactory.routeForRecord(
              context,
              candidate,
              record,
            ),
            origin: candidate.origin,
          );
          results.add(support.result(request, record.name, 'updated'));
        }
        if (!request.dryRun) {
          support.persistPackOperation(
            context: context,
            plan: plan,
            results: results,
            outcome: 'completed',
            packKey: destination.key,
            type: request.resourceType,
            provenance: workspace.provenance,
            candidates: candidates,
            noSave: request.noSave,
          );
        }
        return PackOperationResult(
          operation:
              '${request.resourceType.name}s.source.${changing ? 'change' : 'associate'}',
          outcome: request.dryRun ? 'preview' : 'completed',
          context: support.contextJson(request, context, configuration),
          source: support.sourceJson(destination, workspace.provenance),
          resources: results,
          dryRun: request.dryRun,
          plan: plan,
        );
      });
    } finally {
      await workspace.close();
    }
  }

  void _requireAcceptedSource(
    PackDefinition pack,
    AcquisitionProvenance provenance,
    List<InstallationRecord> records,
    PackReleaseEvidence? release,
  ) {
    for (final record in records) {
      final source = record.origin['source'];
      final acceptedLocator = source is Map<String, Object?>
          ? source['requestedLocator']
          : null;
      final acceptedSource = switch (pack.update.track) {
        ReleaseTrack() => () {
          final configured = pack.source;
          final provider = record.origin['provider'];
          return configured is GitHubPackSource &&
              release != null &&
              configured.host.toLowerCase() ==
                  release.repositoryHost.toLowerCase() &&
              configured.repository.toLowerCase() ==
                  release.repositoryName.toLowerCase() &&
              provider is Map<String, Object?> &&
              provider['host'] == release.repositoryHost &&
              provider['repositoryId'] == release.repositoryId;
        }(),
        _ => acceptedLocator == provenance.requestedLocator,
      };
      if (jsonEncode(record.origin['track']) !=
              jsonEncode(support.trackJson(pack.update.track)) ||
          !acceptedSource) {
        throw MambaException(
          'Configured source or track differs from the accepted lock for ${record.name}; use source change.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      if (pack.update.track is TagTrack &&
          source is Map<String, Object?> &&
          source['resolvedCommit'] != provenance.resolvedCommit) {
        throw MambaException(
          'The pinned tag moved for ${record.name}; explicit source review is required.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    }
  }

  Future<({List<PackCandidate> selected, List<PackCandidate> declined})>
  _reviewCandidateGroups(List<PackCandidate> candidates) async {
    final grouped = candidates.any(
      (candidate) => candidate.discoveryGroup != null,
    );
    if (!grouped) return (selected: candidates, declined: <PackCandidate>[]);
    final groups = <String, List<PackCandidate>>{};
    for (final candidate in candidates) {
      if (candidate.discoveryGroup == null) continue;
      groups
          .putIfAbsent(
            packCandidateGroupKey(candidate),
            () => <PackCandidate>[],
          )
          .add(candidate);
    }
    final selected = <PackCandidate>[
      for (final candidate in candidates)
        if (candidate.discoveryGroup == null) candidate,
    ];
    final declined = <PackCandidate>[];
    for (final entry in groups.entries) {
      final offerings = entry.value;
      final group = offerings.first.discoveryGroup!;
      final indices = await support.promptMultiChoice(
        'Select resources: $group',
        [for (final candidate in offerings) candidate.name],
      );
      if (indices == null) {
        throw MambaException(
          'Resource selection was cancelled; no pack or installation state was published.',
          exitCode: PackProcessStatus.cancelled.code,
        );
      }
      if (indices.isEmpty) {
        declined.add(offerings.first);
      } else {
        selected.addAll([for (final index in indices) offerings[index]]);
      }
    }
    selected.sort(comparePackCandidates);
    return (selected: selected, declined: declined);
  }

  Map<String, Set<String>> _reusableFolderApprovals(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    List<InstallationRecord> records,
    PackDefinition pack,
    AcquisitionProvenance provenance,
  ) {
    final requestedTargets = request.target != null
        ? <String>{request.target!}
        : pack.install.targets.isNotEmpty
        ? pack.install.targets.toSet()
        : configuration.cli.install.targets.toSet();
    return const PackSelectionStore().reusableFolderApprovals(
      state: support.packState(context),
      packKey: pack.key,
      resourceType: request.resourceType,
      scope: context.scope,
      provenance: provenance,
      records: records,
      requestedTargets: requestedTargets,
    );
  }

  Set<String> _declinedGroups(
    LifecycleContext context,
    String packKey,
    PackResourceType type,
  ) => const PackSelectionStore().declinedGroups(
    state: support.packState(context),
    packKey: packKey,
    type: type,
    scope: context.scope,
  );

  void _recordGroupDecline(
    LifecycleContext context,
    String packKey,
    PackCandidate candidate,
  ) => const PackSelectionStore().recordGroupDecline(
    state: support.packState(context),
    packKey: packKey,
    candidate: candidate,
    scope: context.scope,
  );

  Map<String, bool> _selectionDecisions(
    LifecycleContext context,
    String packKey,
    PackResourceType type,
  ) => const PackSelectionStore().selectionDecisions(
    state: support.packState(context),
    packKey: packKey,
    type: type,
    scope: context.scope,
  );

  void _recordSelectionChoice(
    LifecycleContext context,
    String packKey,
    PackResourceType type,
    String name, {
    required bool selected,
    required String reason,
  }) => const PackSelectionStore().recordSelectionChoice(
    state: support.packState(context),
    packKey: packKey,
    type: type,
    scope: context.scope,
    name: name,
    selected: selected,
    reason: reason,
  );

  /// Applies the Prompt gates of the selected candidates.
  ///
  /// A supported skill-backed Prompt is published through the native Skill
  /// installation. The Prompt selection is validated as a whole before any
  /// installation effect, and the original source and the staged output are
  /// both inspected, so the pack admission and migration cannot disguise an
  /// invalid Prompt.
  Future<void> _requirePromptViews(
    PackLifecycleRequest request,
    List<PackCandidate> selected,
    PackDefinition pack,
    PackConfiguration configuration,
    List<InstallationRecord> existing,
  ) async {
    if (selected.isEmpty) return;
    final skillCandidates = selected
        .where((candidate) => isSkillFamilyResourceType(candidate.type))
        .toList();
    if (skillCandidates.isEmpty) return;
    for (final candidate in skillCandidates) {
      final records = existing.where((record) => record.name == candidate.name);
      final route =
          request.operation == PackOperation.update && records.length == 1
          ? records.single.installationRoute
          : null;
      final requestedTargets = route == null
          ? support.requestedTargets(request, pack, configuration)
          : route.targets.map((target) => target.name).toList();
      if (request.promptSelection) {
        promptService.requireSupportedTargets(requestedTargets);
        if (requestedTargets.isEmpty) {
          throw MambaException(
            'The prompt selection requires an explicit claude or codex '
            '--target/configuration choice; the selection is refused before any '
            'installation effect.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
      }
      final targets = requestedTargets.isEmpty
          ? const <String>['claude', 'codex']
          : requestedTargets;
      final view = await promptService.inspect(
        candidate.originalPath ?? candidate.path,
        candidate.path,
        name: candidate.name,
      );
      if (request.promptSelection) {
        promptService.requireSupportedSelection(
          selected: [view],
          targets: targets,
        );
      } else {
        promptService.requireNoInvalidPromptFallback(
          candidate: view,
          targets: targets,
        );
      }
    }
  }

  Future<List<String>> _offerPromptTargets(
    String label,
    List<String> harnesses,
  ) async {
    if (harnesses.length == 1) {
      return await support.promptYesNo('$label on ${harnesses.single}?')
          ? harnesses
          : const <String>[];
    }
    final picked = await support.promptMultiChoice(
      '$label; select harnesses:',
      harnesses,
    );
    return picked == null
        ? const <String>[]
        : [for (final index in picked) harnesses[index]];
  }

  ArtifactBaseline _candidateBaseline(PackCandidate candidate) =>
      lifecycleState.baselineFor(
        candidate.path,
        candidate.type == PackResourceType.agent
            ? ArtifactKind.agentFile
            : ArtifactKind.skillCopy,
      );
}
