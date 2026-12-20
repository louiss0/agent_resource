import 'dart:convert';

import 'package:file/file.dart';
import 'package:mamba/mamba.dart';

import '../conversion/derived_prompt.dart';
import '../installation/installation_route.dart';
import '../services/lifecycle_state_service.dart';
import '../services/pack_installation_unit_factory.dart';
import 'pack_acquisition.dart';
import 'pack_candidate_assembly.dart';
import 'pack_change_set.dart';
import 'pack_configuration.dart';
import 'pack_models.dart';
import 'pack_operation_support.dart';
import 'pack_requests.dart';
import 'pack_selection.dart';
import 'pack_skill_migration_review.dart';
import 'pack_state.dart';
import 'pack_validation.dart';

/// The journal-driven lane operations of one pack.
///
/// The lanes own the rollback, cleanup, migrate, and remove operations plus
/// the record surgery they share with the install pipeline: candidate
/// replacement and record removal through the lifecycle state service. Every
/// lane reviews its plan, publishes through the coordinated mutation
/// envelope, and persists the operation evidence.
final class PackLaneOperations {
  const PackLaneOperations({
    required this.fileSystem,
    required this.lifecycleState,
    required this.unitFactory,
    required this.acquisition,
    required this.catalogReader,
    required this.support,
    required this.candidateAssembly,
  });

  final FileSystem fileSystem;
  final LifecycleStateService lifecycleState;
  final PackInstallationUnitFactory unitFactory;
  final PackAcquisitionCoordinator acquisition;
  final PackCatalogReader catalogReader;
  final PackOperationSupport support;
  final PackCandidateAssembly candidateAssembly;

  Future<PackOperationResult> rollback(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    PackDefinition pack,
  ) async {
    final name = request.only.single;
    final records = support
        .targetedRecords(
          request,
          support.packRecords(context, pack.key, request.resourceType),
        )
        .where((record) => record.name == name && record.lifecycle == 'live')
        .toList();
    if (records.length != 1) {
      throw MambaException(
        'Rollback requires one unambiguous managed installation for $name.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final record = records.single;
    final previousRef = support.currentSnapshotRef(context, record);
    final state = PackState(
      fileSystem: fileSystem,
      stateDirectory: context.stateRoot(),
    );
    final RecordedSnapshot snapshot;
    final String artifact;
    try {
      snapshot = state.snapshot(
        installationId: record.installationId,
        ref: request.snapshot!,
      );
      artifact = state.snapshotArtifactPath(
        installationId: record.installationId,
        ref: request.snapshot!,
      );
    } on FormatException catch (error) {
      throw MambaException(
        error.message,
        exitCode: PackProcessStatus.invalidInput.code,
      );
    } on StateError catch (error) {
      throw MambaException(
        error.message,
        exitCode: PackProcessStatus.failure.code,
      );
    }
    final modification = lifecycleState.verify(record);
    final rollbackChanges = PackChangeSet.between(
      record.baseline,
      ArtifactBaseline.fromJson(snapshot.baseline),
    );
    final plan = PackPlan.create(
      operation: '${request.resourceType.name}s.rollback',
      context: support.contextJson(request, context, configuration),
      source: {'pack': pack.key, 'snapshot': snapshot.ref},
      resources: [
        PackResourcePlan(
          type: request.resourceType.name,
          name: name,
          action: modification == ModificationStatus.unchanged
              ? 'rollback'
              : request.keepLocal.contains(name)
              ? 'keptLocal'
              : 'replaceLocalAndRollback',
          method: PackOperationSupport.recordMethod(record.kind),
          targets: record.validatedProfiles,
          previousSnapshot: previousRef,
          snapshot: snapshot.ref,
          localEdit: modification == ModificationStatus.unchanged
              ? null
              : modification.name,
          linkOnly: record.kind == ArtifactKind.skillLink,
          changedPaths: rollbackChanges,
        ),
      ],
    );
    if (modification != ModificationStatus.unchanged) {
      if (request.keepLocal.contains(name)) {
        return PackOperationResult(
          operation: '${request.resourceType.name}s.rollback',
          outcome: 'no-op',
          context: support.contextJson(request, context, configuration),
          source: {'pack': pack.key, 'snapshot': snapshot.ref},
          resources: [support.result(request, name, 'keptLocal')],
          dryRun: request.dryRun,
          plan: plan,
        );
      }
      if (!request.replaceLocal.contains(name)) {
        throw MambaException(
          'Rollback over local edits requires --replace-local $name.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    }
    if (snapshot.retentionClass != 'source') {
      throw MambaException(
        'Rollback selects ordinary source snapshots, not local-edit backup refs.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final evidenceSource = snapshot.sourceEvidence['source'];
    final origin = evidenceSource is Map<String, Object?>
        ? Map<String, Object?>.unmodifiable(evidenceSource)
        : snapshot.sourceEvidence;
    final historical = snapshot.sourceEvidence['installation'];
    final historicalRecord =
        record.kind == ArtifactKind.skillCanonical &&
            historical is Map<String, Object?>
        ? InstallationRecord.fromJson(historical)
        : null;
    if (historicalRecord != null &&
        (historicalRecord.installationId != record.installationId ||
            historicalRecord.location != record.location ||
            historicalRecord.nativeRoot != record.nativeRoot)) {
      throw MambaException(
        'Recorded canonical snapshot belongs to different installation authority.',
        exitCode: PackProcessStatus.recoveryRequired.code,
      );
    }
    final extras = origin['approvedExtraFolders'] is List
        ? (origin['approvedExtraFolders']! as List).whereType<String>().toSet()
        : <String>{};
    var sourcePath = artifact;
    if (record.kind == ArtifactKind.agentFile) {
      final files = fileSystem
          .directory(artifact)
          .listSync(followLinks: false)
          .whereType<File>()
          .toList();
      if (files.length != 1) {
        throw MambaException(
          'Recorded Agent snapshot does not contain exactly one native file.',
          exitCode: PackProcessStatus.recoveryRequired.code,
        );
      }
      sourcePath = files.single.path;
    } else if (record.kind == ArtifactKind.skillLink) {
      final linkEvidence = fileSystem.file(
        fileSystem.path.join(artifact, 'link.json'),
      );
      final decoded = jsonDecode(linkEvidence.readAsStringSync());
      if (decoded is! List || decoded.length != 1) {
        throw MambaException(
          'Recorded link snapshot is invalid.',
          exitCode: PackProcessStatus.recoveryRequired.code,
        );
      }
      final target = (decoded.single as Map<String, Object?>)['target'];
      if (target is! String) {
        throw MambaException(
          'Recorded link snapshot has no target.',
          exitCode: PackProcessStatus.recoveryRequired.code,
        );
      }
      sourcePath = target;
    }
    final candidate = PackCandidate(
      type: request.resourceType,
      name: record.name,
      path: sourcePath,
      profile: null,
      digest: record.baseline.digest,
      extraFolders: extras,
      origin: origin,
      historicalInstallation: historicalRecord,
    );
    await support.confirmPlan(request, plan);
    return support.publishPackMutation(request, context, pack, () async {
      if (!request.dryRun) {
        if (modification != ModificationStatus.unchanged) {
          support.recordEditedSnapshot(context, record);
        }
        await replaceRecord(
          request,
          context,
          unitFactory.resourceForRecord(candidate, record),
          record,
          candidate,
        );
      }
      final resultingRef = request.dryRun
          ? snapshot.ref
          : support
                .recordSnapshot(
                  context,
                  lifecycleState.recordById(context, record.installationId),
                )
                .ref;
      final results = [
        support.result(
          request,
          name,
          'rolledBack',
          previousSnapshot: previousRef,
          snapshot: resultingRef,
          linkOnly: record.kind == ArtifactKind.skillLink,
          changedPaths: rollbackChanges,
        ),
      ];
      if (!request.dryRun) {
        support.persistPackOperation(
          context: context,
          plan: plan,
          results: results,
          outcome: 'completed',
          packKey: pack.key,
          type: request.resourceType,
          noSave: request.noSave,
        );
      }
      return PackOperationResult(
        operation: '${request.resourceType.name}s.rollback',
        outcome: request.dryRun ? 'preview' : 'completed',
        context: support.contextJson(request, context, configuration),
        source: {'pack': pack.key, 'snapshot': snapshot.ref},
        resources: results,
        dryRun: request.dryRun,
        plan: plan,
      );
    });
  }

  Future<PackOperationResult> cleanup(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    PackDefinition pack,
  ) async {
    final records = support
        .packRecords(context, pack.key, request.resourceType)
        .where(
          (record) =>
              request.only.isEmpty || request.only.contains(record.name),
        )
        .toList();
    if (request.only.isNotEmpty &&
        request.only.any(
          (name) => records.every((record) => record.name != name),
        )) {
      throw MambaException(
        'Cleanup contains an unknown native name in this pack context.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final state = PackState(
      fileSystem: fileSystem,
      stateDirectory: context.stateRoot(),
    );
    final snapshots = state.snapshots();
    final installationIds = records
        .map((record) => record.installationId)
        .toSet();
    final eligible = state.cleanup(
      retentionDays: configuration.cli.retention.snapshotDays,
      localEdits: request.localEdits,
      installationIds: installationIds,
      dryRun: true,
    );
    final warnings = <PackWarning>[
      if (request.localEdits)
        const PackWarning(
          id: 'local-edit-cleanup',
          message: 'Explicitly selected locally edited backups are unrecoverable after cleanup.',
        ),
    ];
    final plan = PackPlan.create(
      operation: '${request.resourceType.name}s.cleanup',
      context: support.contextJson(request, context, configuration),
      source: {'pack': pack.key},
      resources: [
        for (final record in records)
          PackResourcePlan(
            type: request.resourceType.name,
            name: record.name,
            action: 'cleanup',
            method: PackOperationSupport.recordMethod(record.kind),
            targets: record.validatedProfiles,
            linkOnly: record.kind == ArtifactKind.skillLink,
          ),
      ],
      warnings: warnings,
      cleanupRefs: eligible,
    );
    if (!request.dryRun) await support.confirmPlan(request, plan);
    return support.publishPackMutation(request, context, pack, () async {
      final pruned = request.dryRun
          ? eligible
          : state.cleanup(
              retentionDays: configuration.cli.retention.snapshotDays,
              localEdits: request.localEdits,
              installationIds: installationIds,
            );
      final results = <PackResourceResult>[];
      for (final record in records) {
        final refs = pruned.where((ref) {
          return snapshots.any(
            (snapshot) =>
                snapshot.ref == ref &&
                snapshot.installationId == record.installationId,
          );
        }).toList();
        if (refs.isNotEmpty) {
          results.add(
            support.result(
              request,
              record.name,
              'removed',
              snapshot: refs.join(','),
            ),
          );
        }
      }
      if (!request.dryRun) {
        support.persistPackOperation(
          context: context,
          plan: plan,
          results: results,
          outcome: pruned.isEmpty ? 'no-op' : 'completed',
          packKey: pack.key,
          type: request.resourceType,
          noSave: request.noSave,
        );
      }
      return PackOperationResult(
        operation: '${request.resourceType.name}s.cleanup',
        outcome: request.dryRun
            ? 'preview'
            : pruned.isEmpty
            ? 'no-op'
            : 'completed',
        context: support.contextJson(request, context, configuration),
        source: {'pack': pack.key, 'prunedSnapshotRefs': pruned},
        resources: results,
        warnings: warnings,
        dryRun: request.dryRun,
        plan: plan,
      );
    });
  }

  /// Reviews and applies one explicitly selected Pack Skill route change
  /// through the journaled cross-route transaction. The preview binds the
  /// complete managed group and destination; a non-interactive apply must
  /// replay its plan ID.
  Future<PackOperationResult> migrate(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    PackDefinition pack,
  ) async {
    final name = request.only.single;
    final allRecords = support.packRecords(
      context,
      pack.key,
      request.resourceType,
    );
    final selected =
        allRecords
            .where(
              (record) => record.lifecycle == 'live' && record.name == name,
            )
            .toList()
          ..sort(
            (left, right) =>
                left.installationId.compareTo(right.installationId),
          );
    if (selected.isEmpty || selected.any((r) => r.installationRoute == null)) {
      throw MambaException(
        'migrate requires a managed Pack Skill with a recorded route: $name.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final method = SkillInstallMethod.values
        .where(
          (value) =>
              value.name == PackOperationSupport.methodName(request.method!),
        )
        .firstOrNull;
    if (method == null) {
      throw MambaException(
        'migrate supports the canonical, copy, and source-link methods.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    if (request.target != null &&
        InstallationRouteTarget.values
            .where((value) => value.name == request.target)
            .isEmpty) {
      throw MambaException(
        'migrate requires a harness target, not ${request.target}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final acquired = await acquisition.acquire(
      pack,
      configuration,
      request: request,
      existing: selected,
    );
    final workspace = acquired.workspace;
    try {
      final catalog = catalogReader.read(workspace);
      final packCandidates = await candidateAssembly.candidates(
        request,
        context,
        workspace,
        catalog,
        pack,
        acquired.release,
      );
      final candidate = packCandidates
          .where(
            (entry) =>
                entry.name == name && entry.type == PackResourceType.skill,
          )
          .firstOrNull;
      if (candidate == null) {
        throw MambaException(
          'The configured pack source no longer offers $name.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final admissionError = candidate.admissionError;
      if (admissionError != null) {
        throw MambaException(
          admissionError,
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final oldRoute = selected.first.installationRoute!;
      final targets =
          (request.target == null
                ? [for (final target in oldRoute.targets) target.name]
                : [request.target!])
            ..sort();
      if (method.name ==
              PackOperationSupport.methodName(
                PackOperationSupport.recordMethod(selected.first.kind),
              ) &&
          jsonEncode(targets) ==
              jsonEncode(
                [for (final target in oldRoute.targets) target.name]..sort(),
              )) {
        throw MambaException(
          'The requested migration does not change the installation route.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final migratePerHarness =
          oldRoute.promptTargets.isNotEmpty && !request.dropPromptTargets
          ? await candidateAssembly.derivedPromptAssessments(
              candidate.path,
              oldRoute.promptTargets,
            )
          : <String, DerivedPromptAssessment>{};
      if (!request.dropPromptTargets) {
        for (final harness in oldRoute.promptTargets) {
          final assessment = migratePerHarness[harness];
          if (assessment?.content == null) {
            throw MambaException(
              stalePromptTargetDiagnostic(name, harness, assessment),
              exitCode: PackProcessStatus.invalidInput.code,
            );
          }
        }
      }
      final desired = unitFactory.installationUnit(
        context,
        candidate,
        method,
        targets,
        PackResourceType.skill,
        derivedContents: {
          for (final entry in migratePerHarness.entries)
            if (entry.value.content != null) entry.key: entry.value.content!,
        },
        promptTargets: request.dropPromptTargets
            ? const <String>[]
            : oldRoute.promptTargets,
      );
      const review = PackSkillMigrationReview();
      final plan = review.preview(
        packKey: pack.key,
        name: name,
        records: allRecords,
        desired: desired,
      );
      final results = [
        support.result(
          request,
          name,
          'updated',
          changedPaths: [
            for (final resource in plan.resources) ...resource.changedPaths,
          ],
        ),
      ];
      if (request.dryRun) {
        return PackOperationResult(
          operation: '${request.resourceType.name}s.migrate',
          outcome: 'preview',
          context: plan.context,
          source: plan.source,
          resources: results,
          dryRun: true,
          plan: plan,
        );
      }
      if (request.interactive && !request.yes) {
        await support.confirmPlan(request, plan);
      } else {
        review.requireReviewed(plan, request.reviewedPlan);
      }
      await RouteMigrationService(state: lifecycleState)
          .migrate(context, expectedOldRecords: selected, desired: desired);
      support.persistPackOperation(
        context: context,
        plan: plan,
        results: results,
        outcome: 'completed',
        packKey: pack.key,
        type: request.resourceType,
        noSave: request.noSave,
      );
      return PackOperationResult(
        operation: '${request.resourceType.name}s.migrate',
        outcome: 'completed',
        context: plan.context,
        source: plan.source,
        resources: results,
        plan: plan,
      );
    } finally {
      await workspace.close();
    }
  }

  Future<PackOperationResult> remove(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    PackDefinition pack,
  ) async {
    final records = support
        .packRecords(context, pack.key, request.resourceType)
        .where(
          (record) =>
              record.lifecycle == 'live' && request.only.contains(record.name),
        )
        .toList();
    final missing = request.only
        .where((name) => records.every((record) => record.name != name))
        .toList();
    if (missing.isNotEmpty) {
      throw MambaException(
        'Unknown managed native name(s): ${missing.join(', ')}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final plan = PackPlan.create(
      operation: '${request.resourceType.name}s.remove',
      context: support.contextJson(request, context, configuration),
      source: {'pack': pack.key},
      resources: [
        for (final record in records)
          PackResourcePlan(
            type: request.resourceType.name,
            name: record.name,
            action: 'remove',
            method: PackOperationSupport.recordMethod(record.kind),
            targets: record.validatedProfiles,
            previousSnapshot: support.currentSnapshotRef(context, record),
            linkOnly: record.kind == ArtifactKind.skillLink,
            changedPaths: PackChangeSet.between(record.baseline, null),
          ),
      ],
    );
    await support.confirmPlan(request, plan);
    return support.publishPackMutation(request, context, pack, () async {
      final results = <PackResourceResult>[];
      for (final record in records) {
        if (!request.dryRun) {
          await removeRecord(request, context, record);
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
          outcome: 'completed',
          packKey: pack.key,
          type: request.resourceType,
          noSave: request.noSave,
        );
      }
      return PackOperationResult(
        operation: '${request.resourceType.name}s.remove',
        outcome: request.dryRun ? 'preview' : 'completed',
        context: support.contextJson(request, context, configuration),
        source: {'pack': pack.key},
        resources: results,
        dryRun: request.dryRun,
        plan: plan,
      );
    });
  }

  Future<void> removeRecord(
    PackLifecycleRequest request,
    LifecycleContext context,
    InstallationRecord record,
  ) async {
    final resource = unitFactory.resourceForExisting(record);
    if (record.kind == ArtifactKind.skillCanonical) {
      await lifecycleState.removeCanonical(
        resource: resource,
        context: context,
        installationId: record.installationId,
      );
    } else {
      final modified =
          lifecycleState.verify(record) != ModificationStatus.unchanged;
      if (modified) support.recordEditedSnapshot(context, record);
      await lifecycleState.remove(
        resource: resource,
        context: context,
        installationId: record.installationId,
        allowModified: modified,
      );
    }
  }

  Future<void> replaceRecord(
    PackLifecycleRequest request,
    LifecycleContext context,
    LifecycleResource resource,
    InstallationRecord record,
    PackCandidate candidate,
  ) async {
    final derivedWrites = <DerivedPromptWrite>[];
    final oldRoute = record.installationRoute;
    if (oldRoute != null &&
        oldRoute.promptTargets.isNotEmpty &&
        record.derivedPrompts.isNotEmpty) {
      final perHarness = await candidateAssembly.derivedPromptAssessments(
        candidate.path,
        oldRoute.promptTargets,
      );
      for (final prompt in record.derivedPrompts) {
        final harness = oldRoute.promptTargets
            .where(
              (candidate) => fileSystem.path.equals(
                derivedPromptRoot(context, candidate),
                fileSystem.path.dirname(prompt.path),
              ),
            )
            .firstOrNull;
        final assessment = harness == null ? null : perHarness[harness];
        final content = assessment?.content;
        if (content == null) {
          throw MambaException(
            stalePromptTargetDiagnostic(
              record.name,
              harness ?? fileSystem.path.dirname(prompt.path),
              assessment,
            ),
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        derivedWrites.add((
          path: prompt.path,
          content: content,
          nativeRoot: fileSystem.path.dirname(prompt.path),
        ));
      }
    }
    if (record.kind == ArtifactKind.skillCanonical) {
      await lifecycleState.replaceCanonical(
        resource: resource,
        context: context,
        installationId: record.installationId,
        source: candidate.path,
        origin: candidate.origin,
        installationRoute: unitFactory.routeForRecord(
          context,
          candidate,
          record,
        ),
        exposures: candidate.historicalInstallation?.exposures,
        knownConsumers: candidate.historicalInstallation?.knownConsumers,
        validatedProfiles: candidate.historicalInstallation?.validatedProfiles,
        allowModified:
            lifecycleState.verify(record) != ModificationStatus.unchanged,
        derivedWrites: derivedWrites,
      );
    } else {
      await lifecycleState.replace(
        resource: resource,
        context: context,
        installationId: record.installationId,
        source: candidate.path,
        origin: candidate.origin,
        installationRoute: unitFactory.routeForRecord(
          context,
          candidate,
          record,
        ),
        allowModified:
            lifecycleState.verify(record) != ModificationStatus.unchanged,
        derivedWrites: derivedWrites,
        allowedPaths: {
          for (final other in support.packRecords(
            context,
            record.origin['packKey']! as String,
            request.resourceType,
          ))
            if (other.installationId != record.installationId &&
                other.lifecycle == 'live' &&
                other.name == record.name)
              other.location,
        },
      );
    }
  }
}
