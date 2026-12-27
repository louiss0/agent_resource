import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../conversion/derived_prompt.dart';
import '../harness/harness_catalog.dart';
import '../services/lifecycle_state_service.dart';
import '../services/skill_lifecycle_service.dart';
import 'transfer_conversion.dart';
import 'transfer_discovery.dart';
import 'transfer_file_mutation.dart';
import 'transfer_managed_mover.dart';
import 'transfer_managed_payload.dart';
import 'transfer_occurrence.dart';
import 'transfer_orchestration_service.dart';
import 'transfer_profile.dart';
import 'transfer_report.dart';
import 'transfer_request.dart';

/// The Skill/Prompt transfer adapter.
///
/// It resolves durable logical names against the existing occurrence
/// discovery engine, validates ownership, and delegates planning and atomic
/// publication to the existing occurrence/fingerprint transfer engine. The
/// adapter never reimplements conversion or staging semantics.
final class TransferSkillPromptAdapter {
  TransferSkillPromptAdapter({
    required this.state,
    required this.options,
    this.fs = const local.LocalFileSystem(),
    TransferDiscoveryService? discovery,
    TransferOrchestrationService? orchestration,
  }) : discovery = discovery ?? TransferDiscoveryService(state: state, fs: fs),
       orchestration =
           orchestration ??
           TransferOrchestrationService(
             state: state,
             options: options,
             fs: fs,
             discovery: discovery,
           ) {
    String root;
    try {
      root = LifecycleContext.resolve(
        options.copyWith(scope: LifecycleScope.project),
        fileSystem: fs,
      ).stateRoot();
    } on MambaException {
      root = LifecycleContext.resolve(
        options.copyWith(scope: LifecycleScope.user, clearProjectRoot: true),
        fileSystem: fs,
      ).stateRoot();
    }
    _evidence = TransferEvidenceStore(fs: fs, stateRoot: root);
    _mover = TransferManagedInstallationMover(state: state, fs: fs);
  }

  final LifecycleStateService state;
  final LifecycleOptions options;
  final fslib.FileSystem fs;
  final TransferDiscoveryService discovery;
  final TransferOrchestrationService orchestration;
  late final TransferEvidenceStore _evidence;
  late final TransferManagedInstallationMover _mover;

  Future<TransferReport> execute(TransferRequest request) async {
    final command = 'transfer ${request.sourceKind.name}';
    if (request.sourceKind == TransferResourceKind.mcp ||
        request.targetKind == TransferResourceKind.mcp) {
      throw ArgumentError('MCP transfer is handled by the MCP adapter.');
    }
    if (request.targetKind == TransferResourceKind.agent) {
      return _blocked(command, request, const <Map<String, Object?>>[
        <String, Object?>{
          'code': 'AGENT_CONVERSION_UNAVAILABLE',
          'severity': 'error',
          'message': 'Skill/Prompt to Agent conversion is handled by the Agent adapter.',
        },
      ]);
    }
    final inventory = await discovery.discover(
      TransferDiscoveryInput(options: options),
    );
    final fromScope = request.fromScope.lifecycleScope!;
    final resolution = _resolve(request, inventory, fromScope);
    if (resolution.blocks.isNotEmpty) {
      return _blocked(command, request, resolution.blocks);
    }
    final targetScope = request.toScope.lifecycleScope!;
    final sourceContext = LifecycleContext.resolve(
      options.copyWith(
        scope: fromScope,
        clearProjectRoot: fromScope == LifecycleScope.user,
      ),
      fileSystem: fs,
    );
    final targetContext = LifecycleContext.resolve(
      options.copyWith(
        scope: targetScope,
        clearProjectRoot: targetScope == LifecycleScope.user,
      ),
      fileSystem: fs,
    );
    final blocks = <Map<String, Object?>>[];
    final managed = <_ManagedPlan>[];
    final unmanaged = <_SelectedOccurrence>[];
    for (final selected in resolution.selected) {
      if (!selected.view.managed) {
        unmanaged.add(selected);
        continue;
      }
      final installationId = selected.view.installationId;
      if (installationId == null) {
        blocks.add(<String, Object?>{
          'code': 'OWNERSHIP_UNVERIFIED',
          'severity': 'error',
          'name': selected.name,
          'occurrenceId': selected.view.occurrenceId,
          'message':
              'The selected occurrence has management evidence without a '
              'verifiable installation identity; transfer refuses rather than '
              'guessing managed or unmanaged ownership.',
        });
        continue;
      }
      final InstallationRecord record;
      try {
        record = state.recordById(sourceContext, installationId);
      } on Exception {
        blocks.add(<String, Object?>{
          'code': 'OWNERSHIP_UNVERIFIED',
          'severity': 'error',
          'name': selected.name,
          'occurrenceId': selected.view.occurrenceId,
          'message':
              'The managed installation record could not be read; ownership '
              'is unverified and transfer refuses.',
        });
        continue;
      }
      final planned = await _planManaged(
        selected,
        record,
        request,
        sourceContext: sourceContext,
        targetContext: targetContext,
      );
      if (planned.blocks.isNotEmpty) {
        blocks.addAll(planned.blocks);
        continue;
      }
      managed.add(planned.plan!);
    }

    TransferPlan? plan;
    if (unmanaged.isNotEmpty) {
      final namespace = transferNamespaceId(
        targetScope,
        request.to,
        request.targetKind,
      );
      final requests = <TransferMoveRequest>[
        for (final selected in unmanaged)
          TransferMoveRequest(
            occurrenceId: selected.view.occurrenceId,
            destinationNamespace: namespace,
          ),
      ];
      plan = await orchestration.plan(requests);
      if (!plan.ready) {
        for (final block in plan.blocks) {
          blocks.add(<String, Object?>{
            'code': block.code,
            'severity': 'error',
            'message': block.message,
            if (block.occurrenceId != null) 'occurrenceId': block.occurrenceId,
            if (block.namespace != null) 'namespace': block.namespace,
          });
        }
      }
    }
    if (blocks.isNotEmpty) {
      return _blocked(
        command,
        request,
        blocks,
        data: <String, Object?>{
          if (plan != null) ...<String, Object?>{
            'planId': plan.planId,
            'requests': [for (final item in plan.requests) item.toJson()],
            'groups': [for (final item in plan.groups) item.toJson()],
            'destinations': [
              for (final item in plan.destinations) item.toJson(),
            ],
          },
          'dryRun': request.dryRun,
        },
      );
    }
    final managedData = <Map<String, Object?>>[
      for (final item in managed)
        <String, Object?>{
          'name': item.name,
          'installationId': item.spec.sourceRecord.installationId,
          'kind': item.spec.sourceRecord.kind.wireName,
          if (item.spec.targetKind != null)
            'targetArtifactKind': item.spec.targetKind!.wireName,
          'sourceLocation': item.spec.sourceRecord.location,
          'targetLocation': item.spec.targetLocation,
          'backupIds': item.spec.sourceRecord.backupIds,
          'exposures': item.spec.sourceRecord.exposures.length,
          'derivedPrompts': item.spec.sourceRecord.derivedPrompts.length,
          if (item.conversionEntries.isNotEmpty)
            'fields': item.conversionEntries,
          if (item.conversion.isNotEmpty) 'conversion': item.conversion,
          'runtimeEquivalence': 'notVerified',
        },
    ];
    if (request.dryRun) {
      return SkillPromptTransferReport(
        command: command,
        outcome: 'planned',
        data: _data(request, plan, null, managed: managedData),
      );
    }
    TransferTransaction? transaction;
    if (plan != null) {
      transaction = await orchestration.commit(plan);
    }
    final managedTransactions = <String>[];
    for (var index = 0; index < managed.length; index++) {
      final item = managed[index];
      final evidence = _mover.move(
        item.spec,
        evidence: _evidence,
        planId:
            'managed-${request.sourceKind.name}-${item.name}-${request.from.wireName}-${request.fromScope.name}-${request.to.wireName}-${request.toScope.name}',
      );
      managedTransactions.add(evidence.transactionId);
      managedData[index]['transactionId'] = evidence.transactionId;
      managedData[index]['phase'] = evidence.phase;
      final movedConversion = evidence.payload['conversion'];
      if (movedConversion is Map) {
        managedData[index]['conversion'] = <String, Object?>{
          ...item.conversion,
          ...Map<String, Object?>.from(movedConversion),
        };
      }
      final movedTargetKind = evidence.payload['targetArtifactKind'];
      if (movedTargetKind is String) {
        managedData[index]['targetArtifactKind'] = movedTargetKind;
      }
    }
    return SkillPromptTransferReport(
      command: command,
      outcome: 'transferred',
      data: _data(
        request,
        plan,
        transaction,
        managed: managedData,
        managedTransactions: managedTransactions,
      ),
    );
  }

  Future<({List<Map<String, Object?>> blocks, _ManagedPlan? plan})>
  _planManaged(
    _SelectedOccurrence selected,
    InstallationRecord record,
    TransferRequest request, {
    required LifecycleContext sourceContext,
    required LifecycleContext targetContext,
  }) async {
    final view = selected.view;
    final sourceKind = request.sourceKind;
    final targetKind = request.targetKind;
    final targetProfile = TransferProfileCatalog.profileFor(request.to);
    final targetForm = targetKind == TransferResourceKind.prompt
        ? targetProfile.promptForm
        : null;
    final sourceForm = view.nativeForm;
    final verbatimSameKind =
        sourceKind == targetKind &&
        ((sourceKind == TransferResourceKind.skill && sourceForm == 'skill') ||
            (sourceKind == TransferResourceKind.prompt &&
                sourceForm == 'prompt-template' &&
                targetForm == TransferPromptForm.template));
    if (!verbatimSameKind &&
        (record.kind == ArtifactKind.skillLink || view.isLink)) {
      return (
        blocks: <Map<String, Object?>>[
          <String, Object?>{
            'code': 'LINK_CONVERSION_UNSUPPORTED',
            'severity': 'error',
            'name': selected.name,
            'occurrenceId': view.occurrenceId,
            'message':
                'Linked managed installations may only relocate without '
                'changing kind or native form.',
          },
        ],
        plan: null,
      );
    }
    final document = readTransferInstructionDocument(
      fs: fs,
      path: view.path,
      nativeForm: sourceForm,
    );
    if (document == null) {
      return (
        blocks: <Map<String, Object?>>[
          <String, Object?>{
            'code': 'SOURCE_MALFORMED',
            'severity': 'error',
            'name': selected.name,
            'occurrenceId': view.occurrenceId,
            'message':
                'The managed source document has invalid or missing '
                'frontmatter: ${view.path}',
          },
        ],
        plan: null,
      );
    }
    final semantics = await inspectTransferSourceSemantics(
      fs: fs,
      path: view.path,
      nativeForm: sourceForm,
      kind: sourceKind,
      harness: request.from,
      body: document.body,
    );
    final conversion = TransferConversionEngine.assess(
      sourceKind: sourceKind,
      targetKind: targetKind,
      sourceHarness: request.from,
      targetHarness: request.to,
      sourceForm: sourceForm,
      sourceFields: document.fields,
      sourceBody: document.body,
      name: selected.name,
      semantics: semantics,
    );
    if (conversion.blocked) {
      return (
        blocks: <Map<String, Object?>>[
          for (final block in conversion.blocks)
            <String, Object?>{
              ...block.toJson(),
              'severity': 'error',
              'name': selected.name,
              'occurrenceId': view.occurrenceId,
            },
        ],
        plan: null,
      );
    }
    final entries = <Map<String, Object?>>[
      for (final entry in conversion.entries) entry.toJson(),
    ];
    final needsRendering =
        conversion.renderedFiles.isNotEmpty ||
        conversion.removedEntries.isNotEmpty ||
        !verbatimSameKind;
    try {
      final ManagedTransferSpec spec;
      final conversionInfo = needsRendering
          ? <String, Object?>{
              'resourceKind': request.sourceKind.name,
              'targetResourceKind': targetKind.name,
              'entries': entries,
              'runtimeEquivalence': 'notVerified',
            }
          : const <String, Object?>{};
      if (!needsRendering) {
        spec = _managedSpec(
          record,
          request,
          sourceContext: sourceContext,
          targetContext: targetContext,
        );
      } else {
        final target = resolveManagedInstructionTarget(
          fs: fs,
          context: targetContext,
          harness: request.to,
          scope: request.toScope.lifecycleScope!,
          targetKind: targetKind,
          name: selected.name,
        );
        final payload = buildManagedConversionPayload(
          fs: fs,
          sourcePath: view.path,
          targetIsFile: target.isFile,
          renderedFiles: conversion.renderedFiles,
          removedEntries: conversion.removedEntries,
        );
        spec = ManagedTransferSpec(
          sourceRecord: record,
          kindLabel: request.sourceKind.name,
          targetScope: request.toScope.lifecycleScope!,
          targetLocation: target.location,
          targetNativeRoot: target.nativeRoot,
          targetNativeDestination: target.nativeDestination,
          targetNativeForm: target.nativeForm,
          targetNativeProfile: target.nativeProfile,
          targetValidatedProfiles: target.validatedProfiles,
          targetKnownConsumers: target.knownConsumers,
          sourceStateRoot: sourceContext.stateRoot(),
          targetStateRoot: targetContext.stateRoot(),
          targetKind: target.kind,
          targetPayload: payload,
          conversion: conversionInfo,
        );
      }
      _mover.validate(spec);
      return (
        blocks: const <Map<String, Object?>>[],
        plan: _ManagedPlan(
          name: selected.name,
          spec: spec,
          conversionEntries: entries,
          conversion: conversionInfo,
        ),
      );
    } on MambaException catch (error) {
      return (
        blocks: <Map<String, Object?>>[
          <String, Object?>{
            'code': error.exitCode == 4
                ? 'MANAGED_TRANSFER_REFUSED'
                : 'OWNERSHIP_UNVERIFIED',
            'severity': 'error',
            'name': selected.name,
            'occurrenceId': view.occurrenceId,
            'message': error.message,
          },
        ],
        plan: null,
      );
    }
  }

  ManagedTransferSpec _managedSpec(
    InstallationRecord record,
    TransferRequest request, {
    required LifecycleContext sourceContext,
    required LifecycleContext targetContext,
  }) {
    final targetHarness = request.to;
    final targetScope = request.toScope.lifecycleScope!;
    if (record.kind == ArtifactKind.promptTemplate) {
      if (request.sourceKind != TransferResourceKind.prompt ||
          request.targetKind != TransferResourceKind.prompt) {
        throw MambaException(
          'A managed prompt template can only transfer as a prompt.',
          exitCode: 4,
        );
      }
      final profile = TransferProfileCatalog.profileFor(targetHarness);
      if (profile.promptForm != TransferPromptForm.template) {
        throw MambaException(
          'A managed prompt template requires a template-form target.',
          exitCode: 4,
        );
      }
      final spec = HarnessCatalog.instance.facet(
        targetHarness,
        HarnessFacet.prompt,
      );
      final root = spec is PromptHarnessSpec
          ? spec.templateRoot(targetContext)
          : null;
      if (root == null) {
        throw MambaException(
          'The ${targetHarness.wireName} target has no Prompt template root.',
          exitCode: 4,
        );
      }
      return ManagedTransferSpec(
        sourceRecord: record,
        kindLabel: 'prompt',
        targetScope: targetScope,
        targetLocation: fs.path.join(root, '${record.name}.md'),
        targetNativeRoot: fs.path.normalize(root),
        targetNativeDestination: targetHarness.wireName,
        targetNativeForm: 'prompt-template',
        targetNativeProfile: targetHarness.wireName,
        targetValidatedProfiles: <String>[targetHarness.wireName],
        targetKnownConsumers: <String>[targetHarness.wireName],
        sourceStateRoot: sourceContext.stateRoot(),
        targetStateRoot: targetContext.stateRoot(),
      );
    }
    if (request.sourceKind != TransferResourceKind.skill ||
        request.targetKind != TransferResourceKind.skill) {
      throw MambaException(
        'Managed Skill installations can only transfer as Skills.',
        exitCode: 4,
      );
    }
    final spec = HarnessCatalog.instance.requireFacet(
      targetHarness,
      HarnessFacet.skill,
    ) as SkillHarnessSpec;
    final root = fs.path.normalize(
      record.kind == ArtifactKind.skillCanonical
          ? targetContext.sharedSkillsRoot()
          : spec.root(
              targetContext,
              userScope: targetScope == LifecycleScope.user,
            ),
    );
    final sharedRoot = fs.path.normalize(targetContext.sharedSkillsRoot());
    final destination = fs.path.equals(root, sharedRoot)
        ? 'shared'
        : targetHarness.wireName;
    final skillService = SkillLifecycleService(state: state, fileSystem: fs);
    String? derivedHarness(String path) {
      for (final harness in const <String>['claude', 'codex', 'pi']) {
        try {
          final derivedRoot = derivedPromptRoot(sourceContext, harness);
          if (fs.path.equals(
            fs.path.dirname(path),
            fs.path.normalize(derivedRoot),
          )) {
            return harness;
          }
        } on Object {
          // The harness is not prompt-capable in the catalog.
        }
      }
      return null;
    }

    return ManagedTransferSpec(
      sourceRecord: record,
      kindLabel: 'skill',
      targetScope: targetScope,
      targetLocation: fs.path.join(root, record.name),
      targetNativeRoot: root,
      targetNativeDestination: destination,
      targetNativeForm: record.nativeForm,
      targetNativeProfile: record.nativeProfile == null
          ? null
          : targetHarness.wireName,
      targetValidatedProfiles: <String>[targetHarness.wireName],
      targetKnownConsumers: <String>[targetHarness.wireName],
      sourceStateRoot: sourceContext.stateRoot(),
      targetStateRoot: targetContext.stateRoot(),
      exposureRoot: (harness) =>
          skillService.canonicalExposureRoot(targetContext, harness),
      derivedHarness: derivedHarness,
      derivedRoot: (harness) => derivedPromptRoot(targetContext, harness),
    );
  }

  Map<String, Object?> _data(
    TransferRequest request,
    TransferPlan? plan,
    TransferTransaction? transaction, {
    List<Map<String, Object?>> managed = const <Map<String, Object?>>[],
    List<String> managedTransactions = const <String>[],
  }) {
    final targetProfile = TransferProfileCatalog.profileFor(request.to);
    final transactionIds = <String>[
      if (transaction != null) transaction.transactionId,
      ...managedTransactions,
    ];
    final result = <String, Object?>{
      'kind': request.sourceKind.name,
      'targetKind': request.targetKind.name,
      'dryRun': request.dryRun,
      'names': request.names,
      'source': <String, Object?>{
        'harness': request.from.wireName,
        'scope': request.fromScope.name,
      },
      'target': <String, Object?>{
        'harness': request.to.wireName,
        'scope': request.toScope.name,
      },
    };
    final planJson = plan?.toJson();
    if (planJson != null) {
      result['requests'] = planJson['requests'];
      result['blocks'] = planJson['blocks'];
    }
    final transactionJson = transaction?.toJson();
    if (transactionJson != null) {
      // The schema-2 evidence fields are the report's top-level contract.
      // They already carry the complete group, destination, conversion,
      // publication, retirement, and staged-verification account.
      for (final entry in transactionJson.entries) {
        if (entry.key != 'schemaVersion') result[entry.key] = entry.value;
      }
    } else if (planJson != null) {
      result['planId'] = planJson['planId'];
      result['groups'] = planJson['groups'];
      result['destinations'] = planJson['destinations'];
    }
    if (transactionIds.isNotEmpty) {
      result['transactionId'] = transactionIds.length == 1
          ? transactionIds.single
          : transactionIds;
    }
    if (managed.isNotEmpty) result['managed'] = managed;
    result['runtimeEquivalence'] = 'notVerified';
    result['compatibility'] = <String, Object?>{
      'basis': 'latest-documentation-targeted',
      'targetBaseline': targetProfile.documentationBaseline,
      'compatibility': targetProfile.compatibility.name,
    };
    return result;
  }

  TransferReport _blocked(
    String command,
    TransferRequest request,
    List<Map<String, Object?>> blocks, {
    Map<String, Object?> data = const <String, Object?>{},
  }) => SkillPromptTransferReport(
    command: command,
    outcome: 'blocked',
    data: <String, Object?>{
      'kind': request.sourceKind.name,
      'targetKind': request.targetKind.name,
      'dryRun': request.dryRun,
      'names': request.names,
      'blocks': blocks,
      ...data,
    },
    diagnostics: blocks,
  );

  ({List<_SelectedOccurrence> selected, List<Map<String, Object?>> blocks})
  _resolve(
    TransferRequest request,
    TransferInventory inventory,
    LifecycleScope fromScope,
  ) {
    final selected = <_SelectedOccurrence>[];
    final blocks = <Map<String, Object?>>[];
    for (final name in request.names) {
      final candidates = inventory.occurrences
          .where(
            (view) =>
                view.kind == request.sourceKind &&
                view.harness == request.from &&
                view.scope == fromScope &&
                view.name == name,
          )
          .toList();
      if (candidates.isEmpty) {
        final nearby =
            inventory.occurrences
                .where(
                  (view) =>
                      view.kind == request.sourceKind &&
                      view.harness == request.from &&
                      view.scope == fromScope,
                )
                .map((view) => view.name)
                .toSet()
                .toList()
              ..sort();
        blocks.add(<String, Object?>{
          'code': 'NAME_NOT_FOUND',
          'severity': 'error',
          'name': name,
          'message':
              'No ${request.sourceKind.name} named $name was found for '
              '${request.from.wireName} ${fromScope.name} scope.',
          'availableNames': nearby,
        });
        continue;
      }
      if (candidates.length > 1) {
        blocks.add(<String, Object?>{
          'code': 'AMBIGUOUS_NAME',
          'severity': 'error',
          'name': name,
          'message':
              'Multiple ${request.sourceKind.name} occurrences match $name; '
              'transfer refuses to guess.',
          'candidates': <Map<String, Object?>>[
            for (final view in candidates)
              <String, Object?>{
                'occurrenceId': view.occurrenceId,
                'path': view.path,
                'harness': view.harness.wireName,
                'scope': view.scope.name,
                'kind': view.kind.name,
                'nativeForm': view.nativeForm,
                if (view.installationId != null)
                  'installationId': view.installationId,
                'managed': view.managed,
              },
          ],
        });
        continue;
      }
      selected.add(_SelectedOccurrence(name, candidates.single));
    }
    return (selected: selected, blocks: blocks);
  }
}

final class _SelectedOccurrence {
  const _SelectedOccurrence(this.name, this.view);

  final String name;
  final TransferOccurrenceView view;
}

final class _ManagedPlan {
  const _ManagedPlan({
    required this.name,
    required this.spec,
    this.conversionEntries = const <Map<String, Object?>>[],
    this.conversion = const <String, Object?>{},
  });

  final String name;
  final ManagedTransferSpec spec;
  final List<Map<String, Object?>> conversionEntries;
  final Map<String, Object?> conversion;
}
