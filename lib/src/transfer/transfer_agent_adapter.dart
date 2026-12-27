import 'dart:io' show FileSystemEntityType;

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';
import 'package:toml/toml.dart';

import '../agent_inspection.dart';
import '../agent_inventory.dart';
import '../harness/harness_catalog.dart';
import '../services/agent_authoring_service.dart';
import '../services/agent_conversion_service.dart';
import '../services/agent_lifecycle_service.dart';
import '../services/lifecycle_state_service.dart';
import '../shared/toml_editor.dart';
import 'transfer_agent_conversion.dart';
import 'transfer_discovery.dart';
import 'transfer_file_mutation.dart';
import 'transfer_managed_mover.dart';
import 'transfer_managed_payload.dart';
import 'transfer_fingerprint.dart';
import 'transfer_interaction.dart';
import 'transfer_occurrence.dart';
import 'transfer_profile.dart';
import 'transfer_report.dart';
import 'transfer_request.dart';

/// The Agent transfer adapter.
///
/// It resolves Agent definitions (standalone native files, Codex
/// config-bound roles, and managed installations) and delegates conversion to
/// the existing Agent inspection, authoring, and conversion services. It also
/// handles Skill/Prompt sources targeting an Agent.
final class TransferAgentAdapter {
  TransferAgentAdapter({
    required this.state,
    required this.options,
    this.fs = const local.LocalFileSystem(),
    this.interaction = const UnavailableTransferInteraction(),
    AgentLifecycleService? lifecycle,
    AgentAuthoringService? authoring,
    AgentConversionService? conversion,
    TransferFingerprint? fingerprint,
    TransferEvidenceStore? evidence,
  }) : lifecycle =
           lifecycle ?? AgentLifecycleService(state: state, fileSystem: fs),
       authoring = authoring ?? AgentAuthoringService(fileSystem: fs),
       conversion =
           conversion ??
           AgentConversionService(fileSystem: fs, authoring: authoring),
       fingerprint = fingerprint ?? TransferFingerprint(fs: fs),
       evidence =
           evidence ??
           TransferEvidenceStore(
             fs: fs,
             stateRoot: LifecycleContext.resolve(
               options.copyWith(scope: LifecycleScope.project),
               fileSystem: fs,
             ).stateRoot(),
           );

  final LifecycleStateService state;
  final LifecycleOptions options;
  final fslib.FileSystem fs;
  final TransferInteraction interaction;
  final AgentLifecycleService lifecycle;
  final AgentAuthoringService authoring;
  final AgentConversionService conversion;
  final TransferFingerprint fingerprint;
  final TransferEvidenceStore evidence;
  late final TransferManagedInstallationMover _mover =
      TransferManagedInstallationMover(state: state, fs: fs);

  Future<TransferReport> execute(TransferRequest request) async {
    final command = 'transfer ${request.sourceKind.name}';
    if (request.sourceKind == TransferResourceKind.agent) {
      return _executeFromAgent(command, request);
    }
    return _executeToAgent(command, request);
  }

  Future<TransferReport> _executeFromAgent(
    String command,
    TransferRequest request,
  ) async {
    final inventory = await _agentInventory();
    final fromScope = request.fromScope.lifecycleScope!;
    final resolution = _resolveAgents(request, inventory, fromScope);
    if (resolution.blocks.isNotEmpty) {
      return _blocked(command, request, resolution.blocks);
    }
    final managed = resolution.selected
        .where((item) => item.occurrence['management'] == 'managed')
        .toList();
    final unmanagedSelected = resolution.selected
        .where((item) => item.occurrence['management'] != 'managed')
        .toList();
    final sourceContext = LifecycleContext.resolve(
      options.copyWith(
        scope: fromScope,
        clearProjectRoot: fromScope == LifecycleScope.user,
      ),
      fileSystem: fs,
    );
    if (managed.isNotEmpty) {
      if (unmanagedSelected.isNotEmpty) {
        return _blocked(command, request, <Map<String, Object?>>[
          <String, Object?>{
            'code': 'MIXED_OWNERSHIP_BATCH_UNSUPPORTED',
            'severity': 'error',
            'message':
                'A batch cannot mix managed and unmanaged Agent '
                'installations; run separate invocations.',
          },
        ]);
      }
      return _executeManagedAgents(command, request, managed, sourceContext);
    }
    final prepared = <_PreparedAgent>[];
    final blocks = <Map<String, Object?>>[];
    for (final item in resolution.selected) {
      final occurrence = item.occurrence;
      if (occurrence['eligibility'] != 'native') {
        blocks.add(<String, Object?>{
          'code': 'SOURCE_UNSUPPORTED',
          'severity': 'error',
          'name': item.name,
          'message':
              'The selected Agent occurrence is not a native transferable '
              'definition: ${occurrence['eligibility']}.',
        });
        continue;
      }
      final AgentInspectionReport inspection;
      try {
        inspection = _inspectOccurrence(
          occurrence,
          request.from,
          sourceContext,
        );
      } on MambaException catch (error) {
        blocks.add(<String, Object?>{
          'code': 'SOURCE_UNREADABLE',
          'severity': 'error',
          'name': item.name,
          'message': error.message,
        });
        continue;
      }
      if (inspection.hasErrors || !inspection.ready) {
        blocks.add(<String, Object?>{
          'code': 'SOURCE_VALIDATION_FAILED',
          'severity': 'error',
          'name': item.name,
          'message':
              'The source must pass native inspection before conversion.',
          'diagnostics': <Map<String, Object?>>[
            for (final diagnostic in inspection.diagnostics)
              diagnostic.toJson(),
          ],
        });
        continue;
      }
      prepared.add(
        _PreparedAgent(
          name: item.name,
          occurrence: occurrence,
          inspection: inspection,
        ),
      );
    }
    if (blocks.isNotEmpty) return _blocked(command, request, blocks);

    final targetContext = LifecycleContext.resolve(
      options.copyWith(
        scope: request.toScope.lifecycleScope,
        clearProjectRoot: request.toScope == TransferScope.user,
      ),
      fileSystem: fs,
    );
    final targetHarness = AgentHarness.values.singleWhere(
      (value) => value.name == request.to.wireName,
    );
    final items = <Map<String, Object?>>[];
    final diagnostics = <Map<String, Object?>>[];
    final mutations = <_PreparedMutation>[];
    final consumptions = <String, TransferInputConsumption>{};
    final boundRoles = _BoundRoleBatchState(fs);
    for (final item in prepared) {
      final occurrence = item.occurrence;
      final binding = occurrence['binding'];
      final isBound = binding is Map && binding['configFile'] is String;
      final bindingMap = binding is Map
          ? Map<String, Object?>.from(binding)
          : null;
      if (request.targetKind == TransferResourceKind.agent) {
        final result = await _planAgentTarget(
          item,
          request,
          targetContext,
          targetHarness,
          isBound: isBound,
          binding: bindingMap,
          boundRoles: boundRoles,
        );
        diagnostics.addAll(result.blocks);
        if (result.blocks.isNotEmpty) {
          items.add(<String, Object?>{
            'name': item.name,
            'blocks': result.blocks,
          });
          continue;
        }
        items.add(result.item);
        mutations.add(result.mutation!);
        consumptions[item.name] = result.consumption;
      } else {
        final conversion = await _agentToInstructionWithInteraction(
          inspection: item.inspection,
          itemName: item.name,
          request: request,
          command: command,
        );
        if (conversion.blocked) {
          diagnostics.addAll(conversion.blocks);
          items.add(<String, Object?>{
            'name': item.name,
            'fields': conversion.entries,
            'blocks': conversion.blocks,
          });
          continue;
        }
        final targetPath = _instructionTargetPath(
          request,
          targetContext,
          item.name,
        );
        final collision = _targetCollision(targetPath);
        if (collision != null) {
          diagnostics.add(collision);
          items.add(<String, Object?>{
            'name': item.name,
            'blocks': <Map<String, Object?>>[collision],
          });
          continue;
        }
        final sources = _sourceActions(
          item,
          isBound: isBound,
          binding: bindingMap,
          boundRoles: boundRoles,
        );
        mutations.add(
          _PreparedMutation(
            itemName: item.name,
            target: TransferFileTarget(
              path: targetPath,
              files: conversion.files,
            ),
            sources: sources,
            conversion: <String, Object?>{
              'entries': conversion.entries,
              'outputPath': targetPath,
              'runtimeEquivalence': 'notVerified',
            },
          ),
        );
        consumptions[item.name] = conversion.consumption;
        items.add(<String, Object?>{
          'name': item.name,
          'outputPath': targetPath,
          'fields': conversion.entries,
          'renderedFiles': conversion.files.keys.toList()..sort(),
          'runtimeEquivalence': 'notVerified',
        });
      }
    }
    if (diagnostics.any((diagnostic) => diagnostic['severity'] == 'error')) {
      return _blocked(
        command,
        request,
        diagnostics,
        data: <String, Object?>{'items': items},
      );
    }
    final inputBlocks = _sharedInputConsumptionBlocks(request, consumptions);
    if (inputBlocks.isNotEmpty) {
      return _blocked(
        command,
        request,
        inputBlocks,
        data: <String, Object?>{'items': items},
      );
    }
    if (request.dryRun) {
      return _reportForRequest(
        request,
        command: command,
        outcome: 'planned',
        data: _data(request, items, transactionId: null),
      );
    }
    final published = await _publishAll(
      request,
      mutations,
      boundRoles: boundRoles,
    );
    return _reportForRequest(
      request,
      command: command,
      outcome: 'transferred',
      data: _data(
        request,
        items,
        transactionId: published.length == 1
            ? published.single.transactionId
            : published.map((item) => item.transactionId).toList(),
      ),
    );
  }

  Future<TransferReport> _executeManagedAgents(
    String command,
    TransferRequest request,
    List<_SelectedAgent> selected,
    LifecycleContext sourceContext,
  ) async {
    final targetContext = LifecycleContext.resolve(
      options.copyWith(
        scope: request.toScope.lifecycleScope,
        clearProjectRoot: request.toScope == TransferScope.user,
      ),
      fileSystem: fs,
    );
    final targetHarness = AgentHarness.values.singleWhere(
      (value) => value.name == request.to.wireName,
    );
    final agentSpec = HarnessCatalog.instance.agentSpecById(request.to);
    final targetRoot = lifecycle.installRoot(targetContext, targetHarness);
    final blocks = <Map<String, Object?>>[];
    final items = <Map<String, Object?>>[];
    final plans = <_ManagedAgentPlan>[];
    final consumptions = <String, TransferInputConsumption>{};
    for (final item in selected) {
      final occurrence = item.occurrence;
      final installationId = occurrence['installationId'] as String?;
      if (installationId == null) {
        final block = <String, Object?>{
          'code': 'OWNERSHIP_UNVERIFIED',
          'severity': 'error',
          'name': item.name,
          'message': 'The managed Agent identity is unverified.',
        };
        blocks.add(block);
        items.add(<String, Object?>{
          'name': item.name,
          'blocks': <Object?>[block],
        });
        continue;
      }
      final InstallationRecord record;
      try {
        record = state.recordById(sourceContext, installationId);
      } on Exception {
        final block = <String, Object?>{
          'code': 'OWNERSHIP_UNVERIFIED',
          'severity': 'error',
          'name': item.name,
          'message': 'The managed Agent record could not be read.',
        };
        blocks.add(block);
        items.add(<String, Object?>{
          'name': item.name,
          'blocks': <Object?>[block],
        });
        continue;
      }
      if (record.kind != ArtifactKind.agentFile ||
          record.nativeDestination == 'codex-bound') {
        final block = <String, Object?>{
          'code': 'MANAGED_AGENT_FORM_UNSUPPORTED',
          'severity': 'error',
          'name': item.name,
          'message':
              'Managed config-bound Agent roles are not transferable as a '
              'whole installation in this surface.',
        };
        blocks.add(block);
        items.add(<String, Object?>{
          'name': item.name,
          'blocks': <Object?>[block],
        });
        continue;
      }
      final isSameKindRelocation =
          request.targetKind == TransferResourceKind.agent &&
          request.from == request.to;
      if (isSameKindRelocation) {
        if (request.hasAgentInputs) {
          final block = <String, Object?>{
            'code': 'UNUSED_CONVERSION_INPUT',
            'severity': 'error',
            'name': item.name,
            'message':
                'Managed Agent installations move as whole same-kind units '
                'and cannot consume Agent conversion inputs.',
          };
          blocks.add(block);
          items.add(<String, Object?>{
            'name': item.name,
            'blocks': <Object?>[block],
          });
          consumptions[item.name] = TransferInputConsumption.empty;
          continue;
        }
        final targetLocation = fs.path.join(
          targetRoot,
          agentSpec.installationFileName(
            '${record.name}${agentSpec.definitionExtension}',
            record.name,
            fs.path,
          ),
        );
        final targetNativeDestination =
            record.nativeDestination == 'shared' &&
                request.to == HarnessId.pi &&
                request.toScope == TransferScope.project
            ? 'shared'
            : 'native';
        final managedSpec = ManagedTransferSpec(
          sourceRecord: record,
          kindLabel: 'agent',
          targetScope: request.toScope.lifecycleScope!,
          targetLocation: targetLocation,
          targetNativeRoot: fs.path.normalize(targetRoot),
          targetNativeDestination: targetNativeDestination,
          targetNativeForm: '${targetHarness.wireName}-agent-file',
          targetNativeProfile: targetHarness.wireName,
          targetValidatedProfiles: <String>[targetHarness.wireName],
          targetKnownConsumers: <String>[targetHarness.wireName],
          sourceStateRoot: sourceContext.stateRoot(),
          targetStateRoot: targetContext.stateRoot(),
        );
        try {
          _mover.validate(managedSpec);
          final reportItem = <String, Object?>{
            'name': item.name,
            'installationId': record.installationId,
            'sourceLocation': record.location,
            'targetLocation': targetLocation,
            'backupIds': record.backupIds,
            'runtimeEquivalence': 'notVerified',
          };
          items.add(reportItem);
          plans.add(
            _ManagedAgentPlan(
              name: item.name,
              spec: managedSpec,
              item: reportItem,
            ),
          );
          consumptions[item.name] = TransferInputConsumption.empty;
        } on MambaException catch (error) {
          final block = <String, Object?>{
            'code': 'MANAGED_TRANSFER_REFUSED',
            'severity': 'error',
            'name': item.name,
            'message': error.message,
          };
          blocks.add(block);
          items.add(<String, Object?>{
            'name': item.name,
            'blocks': <Object?>[block],
          });
          consumptions[item.name] = TransferInputConsumption.empty;
        }
        continue;
      }

      final AgentInspectionReport inspection;
      try {
        inspection = _inspectOccurrence(
          occurrence,
          request.from,
          sourceContext,
        );
      } on MambaException catch (error) {
        final block = <String, Object?>{
          'code': 'SOURCE_UNREADABLE',
          'severity': 'error',
          'name': item.name,
          'message': error.message,
        };
        blocks.add(block);
        items.add(<String, Object?>{
          'name': item.name,
          'blocks': <Object?>[block],
        });
        continue;
      }
      if (inspection.hasErrors || !inspection.ready) {
        final block = <String, Object?>{
          'code': 'SOURCE_VALIDATION_FAILED',
          'severity': 'error',
          'name': item.name,
          'message':
              'The source must pass native inspection before conversion.',
          'diagnostics': <Map<String, Object?>>[
            for (final diagnostic in inspection.diagnostics)
              diagnostic.toJson(),
          ],
        };
        blocks.add(block);
        items.add(<String, Object?>{
          'name': item.name,
          'blocks': <Object?>[block],
        });
        continue;
      }

      if (request.targetKind == TransferResourceKind.agent) {
        if (request.agent.effort != null && agentSpec.effortKey == null) {
          final block = <String, Object?>{
            'code': 'UNREPRESENTABLE_FIELD',
            'severity': 'error',
            'name': item.name,
            'field': 'effort',
            'message':
                'The ${request.to.wireName} Agent target has no effort field '
                'for --effort.',
          };
          blocks.add(block);
          items.add(<String, Object?>{
            'name': item.name,
            'blocks': <Object?>[block],
          });
          consumptions[item.name] = TransferInputConsumption.empty;
          continue;
        }
        final targetPath = fs.path.join(
          targetRoot,
          agentSpec.installationFileName(
            '${record.name}${agentSpec.definitionExtension}',
            record.name,
            fs.path,
          ),
        );
        final planned = await _planAgentConversionWithInteraction(
          source: <String, Object?>{
            'kind': 'native-file',
            'path': record.location,
            'harness': request.from.wireName,
          },
          targetPath: targetPath,
          targetContext: targetContext,
          request: request,
          inspection: inspection,
          command: command,
        );
        final data = planned.planned.result.data;
        final fields = (data['fields'] as List<Object?>? ?? const <Object?>[])
            .cast<Map<String, Object?>>();
        if (data['ready'] != true) {
          final conversionBlocks = <Map<String, Object?>>[];
          for (final diagnostic in planned.planned.result.diagnostics) {
            if (diagnostic['severity'] != 'error') continue;
            conversionBlocks.add(<String, Object?>{
              'code': diagnostic['code'] ?? 'CONVERSION_BLOCKED',
              'severity': 'error',
              'name': item.name,
              'message': diagnostic['message'] ?? 'Conversion is not ready.',
              if (diagnostic['field'] != null) 'field': diagnostic['field'],
            });
          }
          if (conversionBlocks.isEmpty) {
            conversionBlocks.add(<String, Object?>{
              'code': 'CONVERSION_BLOCKED',
              'severity': 'error',
              'name': item.name,
              'message': 'Agent conversion is not ready.',
            });
          }
          blocks.addAll(conversionBlocks);
          items.add(<String, Object?>{
            'name': item.name,
            'fields': fields,
            'planId': data['planId'],
            'blocks': conversionBlocks,
          });
          consumptions[item.name] = transferAgentConversionConsumption(
            inspection: inspection,
            inputs: request.agent,
            decisions: planned.decisions,
            fields: fields,
          );
          continue;
        }
        final consumption = transferAgentConversionConsumption(
          inspection: inspection,
          inputs: request.agent,
          decisions: planned.decisions,
          fields: fields,
        );
        final conversionInfo = <String, Object?>{
          'resourceKind': request.sourceKind.name,
          'targetResourceKind': request.targetKind.name,
          'entries': fields,
          'planId': data['planId'],
          'sourceProfile': data['sourceProfile'],
          'targetProfile': data['targetProfile'],
          'runtimeEquivalence': 'notVerified',
        };
        final targetNativeDestination =
            record.nativeDestination == 'shared' &&
                request.to == HarnessId.pi &&
                request.toScope == TransferScope.project
            ? 'shared'
            : 'native';
        final managedSpec = ManagedTransferSpec(
          sourceRecord: record,
          kindLabel: 'agent',
          targetScope: request.toScope.lifecycleScope!,
          targetLocation: targetPath,
          targetNativeRoot: fs.path.normalize(targetRoot),
          targetNativeDestination: targetNativeDestination,
          targetNativeForm: '${targetHarness.wireName}-agent-file',
          targetNativeProfile: targetHarness.wireName,
          targetValidatedProfiles: <String>[targetHarness.wireName],
          targetKnownConsumers: <String>[targetHarness.wireName],
          sourceStateRoot: sourceContext.stateRoot(),
          targetStateRoot: targetContext.stateRoot(),
          targetKind: ArtifactKind.agentFile,
          targetPayload: <String, String>{
            '': planned.planned.authoring.content,
          },
          conversion: conversionInfo,
        );
        try {
          _mover.validate(managedSpec);
          final reportItem = <String, Object?>{
            'name': item.name,
            'installationId': record.installationId,
            'sourceLocation': record.location,
            'targetLocation': targetPath,
            'outputPath': targetPath,
            'targetArtifactKind': ArtifactKind.agentFile.wireName,
            'backupIds': record.backupIds,
            'fields': fields,
            'planId': data['planId'],
            'sourceProfile': data['sourceProfile'],
            'targetProfile': data['targetProfile'],
            'conversion': conversionInfo,
            'runtimeEquivalence': 'notVerified',
          };
          items.add(reportItem);
          plans.add(
            _ManagedAgentPlan(
              name: item.name,
              spec: managedSpec,
              item: reportItem,
              conversion: conversionInfo,
            ),
          );
          consumptions[item.name] = consumption;
        } on MambaException catch (error) {
          final block = <String, Object?>{
            'code': 'MANAGED_TRANSFER_REFUSED',
            'severity': 'error',
            'name': item.name,
            'message': error.message,
          };
          blocks.add(block);
          items.add(<String, Object?>{
            'name': item.name,
            'fields': fields,
            'planId': data['planId'],
            'blocks': <Object?>[block],
          });
          consumptions[item.name] = consumption;
        }
        continue;
      }

      final conversion = await _agentToInstructionWithInteraction(
        inspection: inspection,
        itemName: item.name,
        request: request,
        command: command,
      );
      if (conversion.blocked) {
        blocks.addAll(<Map<String, Object?>>[
          for (final block in conversion.blocks)
            <String, Object?>{...block, 'name': item.name},
        ]);
        items.add(<String, Object?>{
          'name': item.name,
          'fields': conversion.entries,
          'blocks': conversion.blocks,
        });
        consumptions[item.name] = conversion.consumption;
        continue;
      }
      try {
        final target = resolveManagedInstructionTarget(
          fs: fs,
          context: targetContext,
          harness: request.to,
          scope: request.toScope.lifecycleScope!,
          targetKind: request.targetKind,
          name: item.name,
        );
        final Map<String, String> payload;
        if (target.isFile) {
          payload = <String, String>{
            '': singleManagedFileTargetContent(conversion.files),
          };
        } else {
          payload = Map<String, String>.from(conversion.files);
        }
        final conversionInfo = <String, Object?>{
          'resourceKind': request.sourceKind.name,
          'targetResourceKind': request.targetKind.name,
          'entries': conversion.entries,
          'runtimeEquivalence': 'notVerified',
        };
        final managedSpec = ManagedTransferSpec(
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
        _mover.validate(managedSpec);
        final reportItem = <String, Object?>{
          'name': item.name,
          'installationId': record.installationId,
          'sourceLocation': record.location,
          'targetLocation': target.location,
          'outputPath': target.location,
          'targetArtifactKind': target.kind.wireName,
          'backupIds': record.backupIds,
          'fields': conversion.entries,
          'conversion': conversionInfo,
          'runtimeEquivalence': 'notVerified',
        };
        items.add(reportItem);
        plans.add(
          _ManagedAgentPlan(
            name: item.name,
            spec: managedSpec,
            item: reportItem,
            conversion: conversionInfo,
          ),
        );
        consumptions[item.name] = conversion.consumption;
      } on MambaException catch (error) {
        final block = <String, Object?>{
          'code': 'MANAGED_TRANSFER_REFUSED',
          'severity': 'error',
          'name': item.name,
          'message': error.message,
        };
        blocks.add(block);
        items.add(<String, Object?>{
          'name': item.name,
          'fields': conversion.entries,
          'blocks': <Object?>[block],
        });
        consumptions[item.name] = conversion.consumption;
      }
    }
    if (blocks.isNotEmpty) {
      return _blocked(
        command,
        request,
        blocks,
        data: <String, Object?>{'items': items},
      );
    }
    final inputBlocks = _sharedInputConsumptionBlocks(request, consumptions);
    if (inputBlocks.isNotEmpty) {
      return _blocked(
        command,
        request,
        inputBlocks,
        data: <String, Object?>{'items': items},
      );
    }
    if (request.dryRun) {
      return _reportForRequest(
        request,
        command: command,
        outcome: 'planned',
        data: _data(request, items, transactionId: null),
      );
    }
    final transactions = <String>[];
    for (final plan in plans) {
      final evidenceRecord = _mover.move(
        plan.spec,
        evidence: evidence,
        planId:
            'managed-agent-${plan.name}-${request.from.wireName}-${request.fromScope.name}-${request.to.wireName}-${request.toScope.name}',
      );
      transactions.add(evidenceRecord.transactionId);
      plan.item['transactionId'] = evidenceRecord.transactionId;
      plan.item['phase'] = evidenceRecord.phase;
      final movedConversion = evidenceRecord.payload['conversion'];
      if (movedConversion is Map) {
        plan.item['conversion'] = <String, Object?>{
          ...plan.conversion,
          ...Map<String, Object?>.from(movedConversion),
        };
      }
      final movedTargetKind = evidenceRecord.payload['targetArtifactKind'];
      if (movedTargetKind is String) {
        plan.item['targetArtifactKind'] = movedTargetKind;
      }
    }
    return _reportForRequest(
      request,
      command: command,
      outcome: 'transferred',
      data: _data(
        request,
        items,
        transactionId: transactions.length == 1
            ? transactions.single
            : transactions,
      ),
    );
  }

  Future<TransferReport> _executeToAgent(
    String command,
    TransferRequest request,
  ) async {
    final discovery = TransferDiscoveryService(state: state, fs: fs);
    final inventory = await discovery.discover(
      TransferDiscoveryInput(options: options),
    );
    final fromScope = request.fromScope.lifecycleScope!;
    final resolution = _resolveInstructions(request, inventory, fromScope);
    if (resolution.blocks.isNotEmpty) {
      return _blocked(command, request, resolution.blocks);
    }
    final sourceContext = LifecycleContext.resolve(
      options.copyWith(
        scope: fromScope,
        clearProjectRoot: fromScope == LifecycleScope.user,
      ),
      fileSystem: fs,
    );
    final targetContext = LifecycleContext.resolve(
      options.copyWith(
        scope: request.toScope.lifecycleScope,
        clearProjectRoot: request.toScope == TransferScope.user,
      ),
      fileSystem: fs,
    );
    final targetOptions = options.copyWith(
      scope: request.toScope.lifecycleScope,
      clearProjectRoot: request.toScope == TransferScope.user,
    );
    final targetHarness = AgentHarness.values.singleWhere(
      (value) => value.name == request.to.wireName,
    );
    final agentSpec = HarnessCatalog.instance.agentSpecById(request.to);
    final targetRoot = lifecycle.installRoot(targetContext, targetHarness);
    final items = <Map<String, Object?>>[];
    final diagnostics = <Map<String, Object?>>[];
    final mutations = <_PreparedMutation>[];
    final managedPlans = <_ManagedAgentPlan>[];
    final consumptions = <String, TransferInputConsumption>{};
    for (final selected in resolution.selected) {
      final view = selected.view;
      final document = readTransferInstructionDocument(
        fs: fs,
        path: view.path,
        nativeForm: view.nativeForm,
      );
      if (document == null) {
        final block = <String, Object?>{
          'code': 'SOURCE_MALFORMED',
          'severity': 'error',
          'name': selected.name,
          'message':
              'The source document has invalid or missing frontmatter: '
              '${view.path}',
        };
        diagnostics.add(block);
        items.add(<String, Object?>{
          'name': selected.name,
          'blocks': <Object?>[block],
        });
        continue;
      }
      final outputPath = fs.path.join(
        targetRoot,
        agentSpec.installationFileName(
          '${selected.name}${agentSpec.definitionExtension}',
          selected.name,
          fs.path,
        ),
      );
      final conversion = await _instructionToAgentWithInteraction(
        sourceFields: document.fields,
        sourceBody: document.body,
        sourceKind: request.sourceKind,
        name: selected.name,
        request: request,
        targetOptions: targetOptions,
        outputPath: outputPath,
        command: command,
      );
      if (conversion.blocked) {
        diagnostics.addAll(conversion.blocks);
        items.add(<String, Object?>{
          'name': selected.name,
          'fields': conversion.entries,
          'blocks': conversion.blocks,
        });
        consumptions[selected.name] = conversion.consumption;
        continue;
      }
      if (view.managed) {
        final installationId = view.installationId;
        if (installationId == null) {
          final block = <String, Object?>{
            'code': 'OWNERSHIP_UNVERIFIED',
            'severity': 'error',
            'name': selected.name,
            'message':
                'The selected occurrence has management evidence without a '
                'verifiable installation identity; transfer refuses rather '
                'than guessing managed or unmanaged ownership.',
          };
          diagnostics.add(block);
          items.add(<String, Object?>{
            'name': selected.name,
            'fields': conversion.entries,
            'blocks': <Object?>[block],
          });
          consumptions[selected.name] = conversion.consumption;
          continue;
        }
        final InstallationRecord record;
        try {
          record = state.recordById(sourceContext, installationId);
        } on Exception {
          final block = <String, Object?>{
            'code': 'OWNERSHIP_UNVERIFIED',
            'severity': 'error',
            'name': selected.name,
            'message':
                'The managed installation record could not be read; ownership '
                'is unverified and transfer refuses.',
          };
          diagnostics.add(block);
          items.add(<String, Object?>{
            'name': selected.name,
            'fields': conversion.entries,
            'blocks': <Object?>[block],
          });
          consumptions[selected.name] = conversion.consumption;
          continue;
        }
        if (record.kind == ArtifactKind.skillLink || view.isLink) {
          final block = <String, Object?>{
            'code': 'LINK_CONVERSION_UNSUPPORTED',
            'severity': 'error',
            'name': selected.name,
            'message':
                'Linked managed installations may only relocate without '
                'changing kind or native form.',
          };
          diagnostics.add(block);
          items.add(<String, Object?>{
            'name': selected.name,
            'fields': conversion.entries,
            'blocks': <Object?>[block],
          });
          consumptions[selected.name] = conversion.consumption;
          continue;
        }
        if (fs.typeSync(view.path, followLinks: false) ==
            FileSystemEntityType.directory) {
          final extras = await allTransferInstructionEntries(
            fs: fs,
            path: view.path,
          );
          if (extras.isNotEmpty) {
            final block = <String, Object?>{
              'code': 'UNREPRESENTABLE_RESOURCE',
              'severity': 'error',
              'name': selected.name,
              'entries': extras,
              'message':
                  'The managed source bundles resources an Agent file cannot '
                  'represent: ${extras.join(', ')}.',
            };
            diagnostics.add(block);
            items.add(<String, Object?>{
              'name': selected.name,
              'fields': conversion.entries,
              'blocks': <Object?>[block],
            });
            consumptions[selected.name] = conversion.consumption;
            continue;
          }
        }
        final conversionInfo = <String, Object?>{
          'resourceKind': request.sourceKind.name,
          'targetResourceKind': request.targetKind.name,
          'entries': conversion.entries,
          'planId': conversion.planId,
          'runtimeEquivalence': 'notVerified',
        };
        final managedSpec = ManagedTransferSpec(
          sourceRecord: record,
          kindLabel: request.sourceKind.name,
          targetScope: request.toScope.lifecycleScope!,
          targetLocation: outputPath,
          targetNativeRoot: fs.path.normalize(targetRoot),
          targetNativeDestination: 'native',
          targetNativeForm: '${targetHarness.wireName}-agent-file',
          targetNativeProfile: targetHarness.wireName,
          targetValidatedProfiles: <String>[targetHarness.wireName],
          targetKnownConsumers: <String>[targetHarness.wireName],
          sourceStateRoot: sourceContext.stateRoot(),
          targetStateRoot: targetContext.stateRoot(),
          targetKind: ArtifactKind.agentFile,
          targetPayload: <String, String>{'': conversion.files['']!},
          conversion: conversionInfo,
        );
        try {
          _mover.validate(managedSpec);
          final reportItem = <String, Object?>{
            'name': selected.name,
            'sourcePath': view.path,
            'outputPath': outputPath,
            'installationId': record.installationId,
            'targetArtifactKind': ArtifactKind.agentFile.wireName,
            'fields': conversion.entries,
            'planId': conversion.planId,
            'conversion': conversionInfo,
            'runtimeEquivalence': 'notVerified',
          };
          items.add(reportItem);
          managedPlans.add(
            _ManagedAgentPlan(
              name: selected.name,
              spec: managedSpec,
              item: reportItem,
              conversion: conversionInfo,
            ),
          );
          consumptions[selected.name] = conversion.consumption;
        } on MambaException catch (error) {
          final block = <String, Object?>{
            'code': 'MANAGED_TRANSFER_REFUSED',
            'severity': 'error',
            'name': selected.name,
            'message': error.message,
          };
          diagnostics.add(block);
          items.add(<String, Object?>{
            'name': selected.name,
            'fields': conversion.entries,
            'blocks': <Object?>[block],
          });
          consumptions[selected.name] = conversion.consumption;
        }
        continue;
      }
      final collision = _targetCollision(outputPath);
      if (collision != null) {
        diagnostics.add(collision);
        items.add(<String, Object?>{
          'name': selected.name,
          'blocks': <Map<String, Object?>>[collision],
        });
        continue;
      }
      mutations.add(
        _PreparedMutation(
          itemName: selected.name,
          target: TransferFileTarget(path: outputPath, files: conversion.files),
          sources: <TransferFileSource>[
            TransferFileSource(
              path: view.path,
              observation: fingerprint.observe(view.path),
            ),
          ],
          conversion: <String, Object?>{
            'entries': conversion.entries,
            'outputPath': outputPath,
            'planId': conversion.planId,
            'runtimeEquivalence': 'notVerified',
            ...conversion.extra,
          },
        ),
      );
      consumptions[selected.name] = conversion.consumption;
      items.add(<String, Object?>{
        'name': selected.name,
        'sourcePath': view.path,
        'outputPath': outputPath,
        'fields': conversion.entries,
        'planId': conversion.planId,
        'runtimeEquivalence': 'notVerified',
      });
    }
    if (diagnostics.any((diagnostic) => diagnostic['severity'] == 'error')) {
      return _blocked(
        command,
        request,
        diagnostics,
        data: <String, Object?>{'items': items},
      );
    }
    final inputBlocks = _sharedInputConsumptionBlocks(request, consumptions);
    if (inputBlocks.isNotEmpty) {
      return _blocked(
        command,
        request,
        inputBlocks,
        data: <String, Object?>{'items': items},
      );
    }
    if (request.dryRun) {
      return _reportForRequest(
        request,
        command: command,
        outcome: 'planned',
        data: _data(request, items, transactionId: null),
      );
    }
    final published = mutations.isEmpty
        ? const <TransferFileMutationResult>[]
        : await _publishAll(request, mutations);
    final transactions = <String>[
      for (final result in published) result.transactionId,
    ];
    for (final plan in managedPlans) {
      final evidenceRecord = _mover.move(
        plan.spec,
        evidence: evidence,
        planId:
            'managed-${request.sourceKind.name}-${plan.name}-${request.from.wireName}-${request.fromScope.name}-${request.to.wireName}-${request.toScope.name}',
      );
      transactions.add(evidenceRecord.transactionId);
      plan.item['transactionId'] = evidenceRecord.transactionId;
      plan.item['phase'] = evidenceRecord.phase;
      final movedConversion = evidenceRecord.payload['conversion'];
      if (movedConversion is Map) {
        plan.item['conversion'] = <String, Object?>{
          ...plan.conversion,
          ...Map<String, Object?>.from(movedConversion),
        };
      }
      final movedTargetKind = evidenceRecord.payload['targetArtifactKind'];
      if (movedTargetKind is String) {
        plan.item['targetArtifactKind'] = movedTargetKind;
      }
    }
    return _reportForRequest(
      request,
      command: command,
      outcome: 'transferred',
      data: _data(
        request,
        items,
        transactionId: transactions.length == 1
            ? transactions.single
            : transactions,
      ),
    );
  }

  Future<TransferConversionOutcome> _agentToInstructionWithInteraction({
    required AgentInspectionReport inspection,
    required String itemName,
    required TransferRequest request,
    required String command,
  }) async {
    final decisions = <String>[...request.agent.decisions];
    TransferConversionOutcome conversion;
    for (var attempt = 0; ; attempt++) {
      conversion = TransferAgentConversionEngine.agentToInstruction(
        inspection: inspection,
        targetKind: request.targetKind,
        targetHarness: request.to,
        name: itemName,
        inputs: request.agent,
        decisions: decisions,
      );
      if (!conversion.blocked ||
          request.nonInteractive ||
          !interaction.available ||
          attempt >= 12) {
        break;
      }
      final missing = conversion.blocks
          .where(
            (block) =>
                block['code'] == 'CONVERSION_DECISION_REQUIRED' &&
                block['field'] is String,
          )
          .toList();
      if (missing.isEmpty) break;
      for (final block in missing) {
        decisions.add(
          await _askDecision(block['field']! as String, command, request),
        );
      }
    }
    return conversion;
  }

  Future<TransferConversionOutcome> _instructionToAgentWithInteraction({
    required Map<String, Object?> sourceFields,
    required String sourceBody,
    required TransferResourceKind sourceKind,
    required String name,
    required TransferRequest request,
    required LifecycleOptions targetOptions,
    required String outputPath,
    required String command,
  }) async {
    final decisions = <String>[...request.agent.decisions];
    TransferConversionOutcome conversion;
    for (var attempt = 0; ; attempt++) {
      conversion = await TransferAgentConversionEngine.instructionToAgent(
        sourceFields: sourceFields,
        sourceBody: sourceBody,
        sourceKind: sourceKind,
        name: name,
        targetHarness: request.to,
        inputs: request.agent,
        decisions: decisions,
        options: targetOptions,
        authoring: authoring,
        outputPath: outputPath,
      );
      if (!conversion.blocked ||
          request.nonInteractive ||
          !interaction.available ||
          attempt >= 12) {
        break;
      }
      final missing = conversion.blocks
          .where(
            (block) =>
                block['code'] == 'CONVERSION_DECISION_REQUIRED' &&
                block['field'] is String,
          )
          .toList();
      if (missing.isEmpty) break;
      for (final block in missing) {
        decisions.add(
          await _askDecision(block['field']! as String, command, request),
        );
      }
    }
    return conversion;
  }

  Future<({ConversionPlan planned, Set<String> decisions})>
  _planAgentConversionWithInteraction({
    required Map<String, Object?> source,
    required String targetPath,
    required LifecycleContext targetContext,
    required TransferRequest request,
    required AgentInspectionReport inspection,
    required String command,
  }) async {
    final definition = <String, Object?>{};
    if (request.agent.model != null) definition['model'] = request.agent.model;
    if (request.agent.tools.isNotEmpty) {
      definition['tools'] = request.agent.tools;
    }
    if (request.agent.effort != null) {
      final key = HarnessCatalog.instance.agentSpecById(request.to).effortKey;
      if (key != null) definition[key] = request.agent.effort;
    }
    definition.addAll(request.agent.sets);
    final decisions = <String>{...request.agent.decisions};
    decisions.addAll(
      expandTransferWildcardDecisions(
        request.agent.decisions,
        inspection.nativeFields.keys,
      ),
    );
    if (request.agent.model != null) decisions.add('map:model');
    if (request.agent.tools.isNotEmpty) decisions.add('map:tools');
    if (request.agent.effort != null) decisions.add('map:effort');
    final targetOptions = options.copyWith(
      scope: request.toScope.lifecycleScope,
      clearProjectRoot: request.toScope == TransferScope.user,
    );
    var currentDecisions = <String>{...decisions};
    ConversionPlan planned;
    for (var attempt = 0; ; attempt++) {
      final conversionRequest = ConversionRequest(
        source: source,
        target: <String, Object?>{
          'harness': request.to.wireName,
          'output': targetPath,
        },
        context: targetContext.cwd,
        definition: definition,
        decisions: currentDecisions,
        references: request.agent.references,
      );
      planned = await conversion.plan(
        conversionRequest,
        targetOptions,
        showInstructions: false,
      );
      if (planned.result.data['ready'] == true ||
          request.nonInteractive ||
          !interaction.available ||
          attempt >= 12) {
        break;
      }
      final missing = planned.result.diagnostics
          .where(
            (diagnostic) =>
                diagnostic['code'] == 'CONVERSION_DECISION_REQUIRED' &&
                diagnostic['field'] is String,
          )
          .map((diagnostic) => diagnostic['field']! as String)
          .toSet()
          .toList();
      if (missing.isEmpty) break;
      final effortKey = HarnessCatalog.instance
          .agentSpecById(request.to)
          .effortKey;
      for (final field in missing) {
        final raw = await requireTransferDecision(
          field: field,
          prompt: 'Target value for $field (or omit:$field):',
          interaction: interaction,
          nonInteractive: request.nonInteractive,
          command: command,
        );
        final answer = raw.trim();
        if (RegExp(r'^(omit|map|inherit|widen|field|reference):')
            .hasMatch(answer)) {
          currentDecisions.add(answer);
          continue;
        }
        if (field == 'model') {
          definition['model'] = answer;
          currentDecisions.add('map:model');
        } else if (field == 'effort' ||
            (effortKey != null && field == effortKey)) {
          definition[effortKey ?? 'effort'] = answer;
          currentDecisions.add('map:effort');
        } else if (field == 'tools') {
          definition['tools'] = answer
              .split(',')
              .map((item) => item.trim())
              .where((item) => item.isNotEmpty)
              .toList();
          currentDecisions.add('map:tools');
        } else {
          currentDecisions.add('map:$field');
        }
      }
    }
    return (planned: planned, decisions: currentDecisions);
  }

  Future<
    ({
      Map<String, Object?> item,
      List<Map<String, Object?>> blocks,
      _PreparedMutation? mutation,
      TransferInputConsumption consumption,
    })
  >
  _planAgentTarget(
    _PreparedAgent item,
    TransferRequest request,
    LifecycleContext targetContext,
    AgentHarness targetHarness, {
    required bool isBound,
    required Map<String, Object?>? binding,
    required _BoundRoleBatchState boundRoles,
  }) async {
    final occurrence = item.occurrence;
    final targetPath = fs.path.join(
      lifecycle.installRoot(targetContext, targetHarness),
      HarnessCatalog.instance
          .agentSpecById(request.to)
          .installationFileName(
            '${item.name}${HarnessCatalog.instance.agentSpecById(request.to).definitionExtension}',
            item.name,
            fs.path,
          ),
    );
    final collision = _targetCollision(targetPath);
    if (collision != null) {
      return (
        item: <String, Object?>{'name': item.name},
        blocks: <Map<String, Object?>>[collision],
        mutation: null,
        consumption: TransferInputConsumption.empty,
      );
    }
    if (request.from == request.to) {
      if (isBound) {
        return _planBoundRoleMove(
          item,
          request,
          targetContext,
          targetPath,
          boundRoles,
        );
      }
      final sourcePath = occurrence['path']! as String;
      if (fs.path.equals(sourcePath, targetPath)) {
        return (
          item: <String, Object?>{'name': item.name},
          blocks: <Map<String, Object?>>[
            <String, Object?>{
              'code': 'NOOP_DESTINATION',
              'severity': 'error',
              'name': item.name,
              'message': 'The destination resolves to the source path.',
            },
          ],
          mutation: null,
          consumption: TransferInputConsumption.empty,
        );
      }
      final content = fs.file(sourcePath).readAsStringSync();
      return (
        item: <String, Object?>{
          'name': item.name,
          'outputPath': targetPath,
          'fields': <Map<String, Object?>>[
            <String, Object?>{'field': 'agent', 'outcome': 'inherited'},
          ],
          'runtimeEquivalence': 'notVerified',
        },
        blocks: const <Map<String, Object?>>[],
        mutation: _PreparedMutation(
          itemName: item.name,
          target: TransferFileTarget(
            path: targetPath,
            files: <String, String>{'': content},
          ),
          sources: <TransferFileSource>[
            TransferFileSource(
              path: sourcePath,
              observation: fingerprint.observe(sourcePath),
            ),
          ],
          conversion: <String, Object?>{
            'entries': <Map<String, Object?>>[
              <String, Object?>{'field': 'agent', 'outcome': 'inherited'},
            ],
            'outputPath': targetPath,
            'runtimeEquivalence': 'notVerified',
          },
        ),
        consumption: TransferInputConsumption.empty,
      );
    }
    return _planAgentConversion(
      item,
      request,
      targetContext,
      targetPath,
      boundRoles,
    );
  }

  Future<
    ({
      Map<String, Object?> item,
      List<Map<String, Object?>> blocks,
      _PreparedMutation? mutation,
      TransferInputConsumption consumption,
    })
  >
  _planBoundRoleMove(
    _PreparedAgent item,
    TransferRequest request,
    LifecycleContext targetContext,
    String targetDefinitionPath,
    _BoundRoleBatchState boundRoles,
  ) async {
    final binding = Map<String, Object?>.from(
      item.occurrence['binding']! as Map,
    );
    final configFile = binding['configFile']! as String;
    final roleKey = binding['roleKey']! as String;
    final sourceConfigText = boundRoles.read(configFile);
    final sourceConfig = TomlDocument.parse(sourceConfigText).toMap();
    final agents = sourceConfig['agents'];
    final declaration = agents is Map ? agents[roleKey] : null;
    if (declaration is! Map) {
      return (
        item: <String, Object?>{'name': item.name},
        blocks: <Map<String, Object?>>[
          <String, Object?>{
            'code': 'SOURCE_UNREADABLE',
            'severity': 'error',
            'name': item.name,
            'message': 'The Codex role declaration is missing.',
          },
        ],
        mutation: null,
        consumption: TransferInputConsumption.empty,
      );
    }
    final targetConfigPath = fs.path.join(
      request.toScope == TransferScope.user
          ? targetContext.codexRoot()
          : fs.path.join(targetContext.projectRoot, '.codex'),
      'config.toml',
    );
    if (fs.path.equals(configFile, targetConfigPath)) {
      return (
        item: <String, Object?>{'name': item.name},
        blocks: <Map<String, Object?>>[
          <String, Object?>{
            'code': 'NOOP_DESTINATION',
            'severity': 'error',
            'name': item.name,
            'message': 'The destination config resolves to the source config.',
          },
        ],
        mutation: null,
        consumption: TransferInputConsumption.empty,
      );
    }
    final targetConfigText = boundRoles.read(targetConfigPath);
    final targetConfig = targetConfigText.trim().isEmpty
        ? <String, Object?>{}
        : TomlDocument.parse(targetConfigText).toMap();
    final targetAgents = targetConfig['agents'];
    if (targetAgents is Map && targetAgents.containsKey(roleKey)) {
      return (
        item: <String, Object?>{'name': item.name},
        blocks: <Map<String, Object?>>[
          <String, Object?>{
            'code': 'TARGET_OCCUPIED',
            'severity': 'error',
            'name': item.name,
            'message':
                'The target Codex configuration already declares role '
                '$roleKey.',
          },
        ],
        mutation: null,
        consumption: TransferInputConsumption.empty,
      );
    }
    final targets = <TransferFileTarget>[];
    final sourceConfigNew = NarrowTomlEditor(sourceConfigText)
        .removeSection(<String>['agents', roleKey])
        .text;
    var targetConfigNew = targetConfigText;
    var targetEditor = targetConfigNew.trim().isEmpty
        ? NarrowTomlEditor('')
        : NarrowTomlEditor(targetConfigNew);
    String? targetDefinitionContent;
    final sourceDefinition = item.inspection.definitionFile;
    final configFileValue = declaration['config_file'];
    if (configFileValue is String && configFileValue.isNotEmpty) {
      final sourceDefinitionPath = fs.path.isAbsolute(configFileValue)
          ? fs.path.normalize(configFileValue)
          : fs.path.normalize(
              fs.path.join(fs.path.dirname(configFile), configFileValue),
            );
      if (fs.typeSync(sourceDefinitionPath) == FileSystemEntityType.file) {
        targetDefinitionContent = fs
            .file(sourceDefinitionPath)
            .readAsStringSync();
        final relative = fs.path.isAbsolute(configFileValue)
            ? fs.path.basename(sourceDefinitionPath)
            : configFileValue;
        targetEditor = targetEditor.setValue(
          <String>['agents', roleKey],
          'config_file',
          relative,
        );
        targets.add(
          TransferFileTarget(
            path: fs.path.join(fs.path.dirname(targetConfigPath), relative),
            files: <String, String>{'': targetDefinitionContent},
          ),
        );
      }
    }
    for (final entry in declaration.entries) {
      if (entry.key == 'config_file') continue;
      targetEditor = targetEditor.setValue(
        <String>['agents', roleKey],
        entry.key.toString(),
        entry.value,
      );
    }
    targetConfigNew = targetEditor.text;
    boundRoles.write(configFile, sourceConfigNew);
    boundRoles.write(targetConfigPath, targetConfigNew);
    targets.insert(
      0,
      TransferFileTarget(
        path: targetConfigPath,
        files: <String, String>{'': targetConfigNew},
        replaceExisting: true,
      ),
    );
    final sources = <TransferFileSource>[
      TransferFileSource(
        path: configFile,
        observation: fingerprint.observe(configFile),
        action: TransferSourceAction.replace,
        replacement: sourceConfigNew,
      ),
      if (sourceDefinition != null &&
          !fs.path.equals(sourceDefinition, configFile) &&
          fs.typeSync(sourceDefinition) == FileSystemEntityType.file)
        TransferFileSource(
          path: sourceDefinition,
          observation: fingerprint.observe(sourceDefinition),
        ),
    ];
    return (
      item: <String, Object?>{
        'name': item.name,
        'outputPath': targetConfigPath,
        'targetDefinition': targetDefinitionPath,
        'fields': <Map<String, Object?>>[
          <String, Object?>{'field': 'role:$roleKey', 'outcome': 'represented'},
        ],
        'runtimeEquivalence': 'notVerified',
      },
      blocks: const <Map<String, Object?>>[],
      mutation: _PreparedMutation(
        itemName: item.name,
        targets: targets,
        target: targets.first,
        sources: sources,
        conversion: <String, Object?>{
          'entries': <Map<String, Object?>>[
            <String, Object?>{
              'field': 'role:$roleKey',
              'outcome': 'represented',
            },
          ],
          'outputPath': targetConfigPath,
          'runtimeEquivalence': 'notVerified',
        },
      ),
      consumption: TransferInputConsumption.empty,
    );
  }

  Future<
    ({
      Map<String, Object?> item,
      List<Map<String, Object?>> blocks,
      _PreparedMutation? mutation,
      TransferInputConsumption consumption,
    })
  >
  _planAgentConversion(
    _PreparedAgent item,
    TransferRequest request,
    LifecycleContext targetContext,
    String targetPath,
    _BoundRoleBatchState boundRoles,
  ) async {
    final occurrence = item.occurrence;
    final binding = occurrence['binding'];
    final source = binding is Map && binding['configFile'] is String
        ? <String, Object?>{
            'kind': 'codex-role',
            'configFile': binding['configFile'],
            'roleKey': binding['roleKey'],
          }
        : <String, Object?>{
            'kind': 'native-file',
            'path': occurrence['path'],
            'harness': request.from.wireName,
          };
    final targetEffortKey = HarnessCatalog.instance
        .agentSpecById(request.to)
        .effortKey;
    if (request.agent.effort != null && targetEffortKey == null) {
      final block = <String, Object?>{
        'code': 'UNREPRESENTABLE_FIELD',
        'severity': 'error',
        'field': 'effort',
        'message':
            'The ${request.to.wireName} Agent target has no effort field '
            'for --effort.',
      };
      return (
        item: <String, Object?>{
          'name': item.name,
          'outputPath': targetPath,
          'blocks': <Map<String, Object?>>[block],
        },
        blocks: <Map<String, Object?>>[block],
        mutation: null,
        consumption: TransferInputConsumption.empty,
      );
    }
    final plannedResult = await _planAgentConversionWithInteraction(
      source: source,
      targetPath: targetPath,
      targetContext: targetContext,
      request: request,
      inspection: item.inspection,
      command: 'transfer ${request.sourceKind.name}',
    );
    final planned = plannedResult.planned;
    final currentDecisions = plannedResult.decisions;
    final data = planned.result.data;
    final ready = data['ready'] == true;
    final fields = (data['fields'] as List<Object?>? ?? const <Object?>[])
        .cast<Map<String, Object?>>();
    if (!ready) {
      final blocks = <Map<String, Object?>>[];
      for (final diagnostic in planned.result.diagnostics) {
        if (diagnostic['severity'] != 'error') continue;
        blocks.add(<String, Object?>{
          'code': diagnostic['code'] ?? 'CONVERSION_BLOCKED',
          'severity': 'error',
          'message': diagnostic['message'] ?? 'Conversion is not ready.',
          if (diagnostic['field'] != null) 'field': diagnostic['field'],
        });
      }
      if (blocks.isEmpty) {
        blocks.add(<String, Object?>{
          'code': 'CONVERSION_BLOCKED',
          'severity': 'error',
          'message': 'Agent conversion is not ready.',
        });
      }
      return (
        item: <String, Object?>{
          'name': item.name,
          'outputPath': targetPath,
          'fields': fields,
          'planId': data['planId'],
        },
        blocks: blocks,
        mutation: null,
        consumption: TransferInputConsumption.empty,
      );
    }
    final sources = _sourceActions(
      item,
      isBound: binding is Map && binding['configFile'] is String,
      binding: binding is Map ? Map<String, Object?>.from(binding) : null,
      boundRoles: boundRoles,
    );
    final consumption = transferAgentConversionConsumption(
      inspection: item.inspection,
      inputs: request.agent,
      decisions: currentDecisions,
      fields: fields,
    );
    return (
      item: <String, Object?>{
        'name': item.name,
        'outputPath': targetPath,
        'fields': fields,
        'planId': data['planId'],
        'sourceProfile': data['sourceProfile'],
        'targetProfile': data['targetProfile'],
        'runtimeEquivalence': 'notVerified',
      },
      blocks: const <Map<String, Object?>>[],
      mutation: _PreparedMutation(
        itemName: item.name,
        target: TransferFileTarget(
          path: targetPath,
          files: <String, String>{'': planned.authoring.content},
        ),
        sources: sources,
        conversion: <String, Object?>{
          'entries': fields,
          'outputPath': targetPath,
          'planId': data['planId'],
          'sourceProfile': data['sourceProfile'],
          'targetProfile': data['targetProfile'],
          'runtimeEquivalence': 'notVerified',
        },
      ),
      consumption: consumption,
    );
  }

  List<TransferFileSource> _sourceActions(
    _PreparedAgent item, {
    required bool isBound,
    required Map<String, Object?>? binding,
    _BoundRoleBatchState? boundRoles,
  }) {
    final occurrence = item.occurrence;
    final sources = <TransferFileSource>[];
    if (isBound && binding != null) {
      final configFile = binding['configFile']! as String;
      final roleKey = binding['roleKey']! as String;
      final text =
          boundRoles?.read(configFile) ??
          fs.file(configFile).readAsStringSync();
      final replacement = NarrowTomlEditor(text)
          .removeSection(<String>['agents', roleKey])
          .text;
      boundRoles?.write(configFile, replacement);
      sources.add(
        TransferFileSource(
          path: configFile,
          observation: fingerprint.observe(configFile),
          action: TransferSourceAction.replace,
          replacement: replacement,
        ),
      );
      final definition = item.inspection.definitionFile;
      if (definition != null &&
          !fs.path.equals(definition, configFile) &&
          fs.typeSync(definition) == FileSystemEntityType.file) {
        sources.add(
          TransferFileSource(
            path: definition,
            observation: fingerprint.observe(definition),
          ),
        );
      }
      return sources;
    }
    final path = occurrence['path']! as String;
    sources.add(
      TransferFileSource(path: path, observation: fingerprint.observe(path)),
    );
    return sources;
  }

  AgentInspectionReport _inspectOccurrence(
    Map<String, Object?> occurrence,
    HarnessId harness,
    LifecycleContext context,
  ) {
    final binding = occurrence['binding'];
    if (binding is Map && binding['configFile'] is String) {
      return inspectCodexBoundRole(
        configFile: binding['configFile']! as String,
        roleKey: binding['roleKey']! as String,
        workingDirectory: context.cwd,
        fileSystem: fs,
      );
    }
    return inspectNativeAgent(
      AgentInspectionInput(
        nativeFile: occurrence['path']! as String,
        harness: AgentHarness.values.singleWhere(
          (value) => value.name == harness.wireName,
        ),
        cwd: context.cwd,
      ),
      operation: AgentOperation.inspect,
      fileSystem: fs,
    );
  }

  Future<AgentInventoryReport> _agentInventory() async {
    final input = AgentInventoryInput(
      processWorkingDirectory: options.processWorkingDirectory,
      environment: options.environment,
      scope: AgentScope.all,
      cwd: options.cwd,
      projectRoot: options.projectRoot,
      home: options.home,
      claudeConfigDir: options.claudeConfigDir,
      codexHome: options.codexHome,
      piAgentDir: options.piAgentDir,
      geminiDir: options.geminiDir,
      readRoots: options.readRoots,
      stateDir: options.stateDir,
    );
    final report = await listNativeAgents(input, fileSystem: fs);
    return lifecycle.managementAware(report, input);
  }

  ({List<_SelectedAgent> selected, List<Map<String, Object?>> blocks})
  _resolveAgents(
    TransferRequest request,
    AgentInventoryReport inventory,
    LifecycleScope fromScope,
  ) {
    final selected = <_SelectedAgent>[];
    final blocks = <Map<String, Object?>>[];
    for (final name in request.names) {
      final candidates = inventory.occurrences
          .where(
            (occurrence) =>
                occurrence['scope'] == fromScope.name &&
                occurrence['harness'] == request.from.wireName &&
                _occurrenceName(occurrence) == name,
          )
          .toList();
      if (candidates.isEmpty) {
        blocks.add(<String, Object?>{
          'code': 'NAME_NOT_FOUND',
          'severity': 'error',
          'name': name,
          'message':
              'No Agent named $name was found for ${request.from.wireName} '
              '${fromScope.name} scope.',
        });
        continue;
      }
      if (candidates.length > 1) {
        blocks.add(<String, Object?>{
          'code': 'AMBIGUOUS_NAME',
          'severity': 'error',
          'name': name,
          'message':
              'Multiple Agent occurrences match $name; transfer refuses to '
              'guess.',
          'candidates': <Map<String, Object?>>[
            for (final occurrence in candidates)
              <String, Object?>{
                'occurrenceId': occurrence['occurrenceId'],
                'path': occurrence['path'],
                'harness': occurrence['harness'],
                'scope': occurrence['scope'],
                'form': occurrence['form'],
                'management': occurrence['management'],
                if (occurrence['binding'] != null)
                  'binding': occurrence['binding'],
              },
          ],
        });
        continue;
      }
      final occurrence = candidates.single;
      if (occurrence['management'] == 'ownershipUnverified') {
        blocks.add(<String, Object?>{
          'code': 'OWNERSHIP_UNVERIFIED',
          'severity': 'error',
          'name': name,
          'message':
              'The Agent ownership could not be verified; transfer refuses '
              'rather than treating it as managed or unmanaged.',
        });
        continue;
      }
      selected.add(_SelectedAgent(name, occurrence));
    }
    return (selected: selected, blocks: blocks);
  }

  ({List<_SelectedInstruction> selected, List<Map<String, Object?>> blocks})
  _resolveInstructions(
    TransferRequest request,
    TransferInventory inventory,
    LifecycleScope fromScope,
  ) {
    final selected = <_SelectedInstruction>[];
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
        blocks.add(<String, Object?>{
          'code': 'NAME_NOT_FOUND',
          'severity': 'error',
          'name': name,
          'message':
              'No ${request.sourceKind.name} named $name was found for '
              '${request.from.wireName} ${fromScope.name} scope.',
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
              },
          ],
        });
        continue;
      }
      selected.add(_SelectedInstruction(name, candidates.single));
    }
    return (selected: selected, blocks: blocks);
  }

  String _normalizeDecision(String raw, String field) {
    final answer = raw.trim();
    final lower = answer.toLowerCase();
    if (lower == 'o' || lower == 'omit' || lower == 'skip') {
      return 'omit:$field';
    }
    if (lower == 'm' || lower == 'map') return 'map:$field';
    if (lower == 'i' || lower == 'inherit') return 'inherit:$field';
    if (lower == 'w' || lower == 'widen') return 'widen:$field';
    if (RegExp(r'^(omit|map|inherit|widen|field|reference):')
        .hasMatch(answer)) {
      return answer;
    }
    return 'omit:$field';
  }

  Future<String> _askDecision(
    String field,
    String command,
    TransferRequest request,
  ) async {
    final answer = await requireTransferDecision(
      field: field,
      prompt: 'Conversion decision for $field (omit:$field or map:$field):',
      interaction: interaction,
      nonInteractive: request.nonInteractive,
      command: command,
    );
    return _normalizeDecision(answer, field);
  }

  String _instructionTargetPath(
    TransferRequest request,
    LifecycleContext targetContext,
    String name,
  ) {
    final path = fs.path;
    if (request.targetKind == TransferResourceKind.skill) {
      return path.join(
        (HarnessCatalog.instance.requireFacet(
          request.to,
          HarnessFacet.skill,
        ) as SkillHarnessSpec).root(
          targetContext,
          userScope: request.toScope == TransferScope.user,
        ),
        name,
      );
    }
    final profile = TransferProfileCatalog.profileFor(request.to);
    if (profile.promptForm == TransferPromptForm.skillBacked) {
      return path.join(
        (HarnessCatalog.instance.requireFacet(
          request.to,
          HarnessFacet.skill,
        ) as SkillHarnessSpec).root(
          targetContext,
          userScope: request.toScope == TransferScope.user,
        ),
        name,
      );
    }
    final spec = HarnessCatalog.instance.facet(request.to, HarnessFacet.prompt);
    if (spec is! PromptHarnessSpec) {
      throw MambaException(
        'The ${request.to.wireName} target has no Prompt template root.',
        exitCode: 4,
      );
    }
    return path.join(spec.templateRoot(targetContext)!, '$name.md');
  }

  Map<String, Object?>? _targetCollision(String targetPath) {
    if (fs.typeSync(targetPath, followLinks: false) !=
        FileSystemEntityType.notFound) {
      return <String, Object?>{
        'code': 'TARGET_OCCUPIED',
        'severity': 'error',
        'message': 'The destination already exists: $targetPath',
      };
    }
    for (final scope in const [LifecycleScope.project, LifecycleScope.user]) {
      final context = LifecycleContext.resolve(
        options.copyWith(
          scope: scope,
          clearProjectRoot: scope == LifecycleScope.user,
        ),
        fileSystem: fs,
      );
      for (final record in state.records(context)) {
        if (record.lifecycle == 'live' &&
            fs.path.equals(record.location, targetPath)) {
          return <String, Object?>{
            'code': 'TARGET_MANAGED',
            'severity': 'error',
            'message':
                'The destination is already managed by installation '
                '${record.installationId}.',
          };
        }
      }
    }
    return null;
  }

  List<Map<String, Object?>> _sharedInputConsumptionBlocks(
    TransferRequest request,
    Map<String, TransferInputConsumption> consumptions,
  ) {
    if (!request.hasAgentInputs) return const <Map<String, Object?>>[];
    final blocks = <Map<String, Object?>>[];
    void check(
      String input,
      bool Function(TransferInputConsumption consumption) consumed,
    ) {
      final missing = <String>[
        for (final name in request.names)
          if (!consumed(consumptions[name] ?? TransferInputConsumption.empty))
            name,
      ];
      if (missing.isEmpty) return;
      final unused = missing.length == request.names.length;
      blocks.add(<String, Object?>{
        'code': unused
            ? 'UNUSED_CONVERSION_INPUT'
            : 'INAPPLICABLE_CONVERSION_INPUT',
        'severity': 'error',
        'input': input,
        'message': unused
            ? 'The shared Agent conversion input $input was not consumed by '
                  'any resource in the batch; remove it or split the batch.'
            : 'The shared Agent conversion input $input is not applicable to '
                  '${missing.join(', ')}; every shared input must apply to '
                  'every resource in the batch.',
        if (!unused) 'names': missing,
      });
    }

    final seenDecisions = <String>{};
    for (final token in request.agent.decisions) {
      if (!seenDecisions.add(token)) continue;
      check(
        '--decision $token',
        (consumption) => consumption.decisions.contains(token),
      );
    }
    for (final field in request.agent.sets.keys) {
      check('--set $field', (consumption) => consumption.sets.contains(field));
    }
    for (final key in request.agent.references.keys) {
      check(
        '--reference $key',
        (consumption) => consumption.references.contains(key),
      );
    }
    if (request.agent.model != null) {
      check('--model', (consumption) => consumption.model);
    }
    if (request.agent.tools.isNotEmpty) {
      check('--tools', (consumption) => consumption.tools);
    }
    if (request.agent.effort != null) {
      check('--effort', (consumption) => consumption.effort);
    }
    return blocks;
  }

  Future<List<TransferFileMutationResult>> _publishAll(
    TransferRequest request,
    List<_PreparedMutation> mutations, {
    _BoundRoleBatchState? boundRoles,
  }) async {
    if (mutations.isEmpty) {
      throw StateError('A transfer batch must contain at least one mutation.');
    }
    bool sameFiles(Map<String, String> left, Map<String, String> right) {
      if (left.length != right.length) return false;
      for (final entry in left.entries) {
        if (!right.containsKey(entry.key) || right[entry.key] != entry.value) {
          return false;
        }
      }
      return true;
    }

    final sourcesByPath = <String, TransferFileSource>{};
    final targetsByPath = <String, TransferFileTarget>{};
    for (final mutation in mutations) {
      for (final source in mutation.sources) {
        var replacement = source.replacement;
        if (source.action == TransferSourceAction.replace) {
          replacement = boundRoles?.finalText(source.path) ?? replacement;
        }
        final normalized = TransferFileSource(
          path: source.path,
          observation: source.observation,
          action: source.action,
          replacement: replacement,
        );
        final key = fs.path.normalize(source.path);
        final existing = sourcesByPath[key];
        if (existing == null) {
          sourcesByPath[key] = normalized;
        } else if (existing.action != normalized.action ||
            existing.replacement != normalized.replacement) {
          throw MambaException(
            'The transfer batch has inconsistent source actions for '
            '${source.path}; nothing was written.',
            exitCode: 4,
          );
        }
      }
      for (final target in mutation.targets) {
        var files = target.files;
        final finalText = boundRoles?.finalText(target.path);
        if (target.replaceExisting && finalText != null) {
          files = <String, String>{'': finalText};
        }
        final normalized = TransferFileTarget(
          path: target.path,
          files: files,
          replaceExisting: target.replaceExisting,
        );
        final key = fs.path.normalize(target.path);
        final existing = targetsByPath[key];
        if (existing == null) {
          targetsByPath[key] = normalized;
          continue;
        }
        if (existing.replaceExisting == normalized.replaceExisting &&
            sameFiles(existing.files, normalized.files)) {
          continue;
        }
        if (existing.replaceExisting &&
            normalized.replaceExisting &&
            finalText != null) {
          targetsByPath[key] = normalized;
          continue;
        }
        throw MambaException(
          'The transfer batch has conflicting target writes for '
          '${target.path}; nothing was written.',
          exitCode: 4,
        );
      }
    }
    for (final entry in targetsByPath.entries) {
      final source = sourcesByPath[entry.key];
      if (source == null) continue;
      if (source.action == TransferSourceAction.retire) {
        throw MambaException(
          'The transfer batch cannot retire and write the same path '
          '${entry.value.path}; nothing was written.',
          exitCode: 4,
        );
      }
      final targetText = entry.value.files.length == 1
          ? entry.value.files['']
          : null;
      if (targetText == null || source.replacement != targetText) {
        throw MambaException(
          'The transfer batch has inconsistent shared-file writes for '
          '${entry.value.path}; nothing was written.',
          exitCode: 4,
        );
      }
    }

    final publisher = TransferFilePublisher(fs: fs, evidence: evidence);
    final result = await publisher.publish(
      kind: request.sourceKind.name,
      planId:
          'transfer-${request.sourceKind.name}-${request.names.join(',')}-batch',
      sources: sourcesByPath.values.toList(),
      targets: targetsByPath.values.toList(),
      payload: <String, Object?>{
        'items': <Map<String, Object?>>[
          for (final mutation in mutations)
            <String, Object?>{
              'item': mutation.itemName,
              'conversion': mutation.conversion,
            },
        ],
      },
    );
    return <TransferFileMutationResult>[result];
  }

  TransferReport _reportForRequest(
    TransferRequest request, {
    required String command,
    required String outcome,
    required Map<String, Object?> data,
    List<Map<String, Object?>> diagnostics = const <Map<String, Object?>>[],
  }) {
    if (request.sourceKind == TransferResourceKind.skill ||
        request.sourceKind == TransferResourceKind.prompt) {
      return SkillPromptTransferReport(
        command: command,
        outcome: outcome,
        data: _instructionSourceOperationData(request, data),
        diagnostics: diagnostics,
      );
    }
    return AgentTransferReport(
      command: command,
      outcome: outcome,
      data: data,
      diagnostics: diagnostics,
    );
  }

  /// Preserves the schema-2 Skill/Prompt transfer envelope for conversions
  /// whose conversion work is delegated to this adapter. The detailed Agent
  /// conversion account remains nested under `conversion`; it must not replace
  /// the source command's operation evidence shape.
  Map<String, Object?> _instructionSourceOperationData(
    TransferRequest request,
    Map<String, Object?> data,
  ) {
    final items = _mapList(data['items']);
    final groups = <Map<String, Object?>>[
      for (final item in items)
        if (item['sourcePath'] is String)
          <String, Object?>{
            'path': item['sourcePath'],
            'occurrenceIds': const <Object?>[],
            'retainedOccurrenceIds': const <Object?>[],
          },
    ];
    final destinations = <Map<String, Object?>>[
      for (final item in items)
        if (item['outputPath'] is String || item['targetLocation'] is String)
          <String, Object?>{
            'namespace':
                '${request.toScope.name}/${request.to.wireName}/${request.targetKind.name}',
            'targetPath': item['outputPath'] ?? item['targetLocation'],
            'occurrenceIds': const <Object?>[],
            'conversions': <Map<String, Object?>>[
              <String, Object?>{
                'entries': item['fields'] ?? const <Object?>[],
                'blocks': item['blocks'] ?? const <Object?>[],
                'renderedFiles': const <Object?>[],
              },
            ],
          },
    ];
    final firstPlanId = items
        .map((item) => item['planId'])
        .whereType<String>()
        .firstOrNull;
    return <String, Object?>{
      'kind': request.sourceKind.name,
      'targetKind': request.targetKind.name,
      'dryRun': request.dryRun,
      'names': request.names,
      'source': data['source'],
      'target': data['target'],
      'planId':
          firstPlanId ??
          'transfer-${request.sourceKind.name}-${request.names.join(',')}-batch',
      'groups': groups,
      'destinations': destinations,
      if (data['blocks'] is List) 'blocks': data['blocks'],
      'conversion': <String, Object?>{
        'items': items,
        'fields': data['fields'] ?? const <Object?>[],
        'runtimeEquivalence': data['runtimeEquivalence'],
        'compatibility': data['compatibility'],
      },
      if (data.containsKey('transactionId')) ...<String, Object?>{
        'transactionId': data['transactionId'],
        'phase': 'committed',
      },
    };
  }

  Map<String, Object?> _data(
    TransferRequest request,
    List<Map<String, Object?>> items, {
    required Object? transactionId,
  }) {
    final normalizedItems = _normalizedItems(request, items);
    final fields = <Map<String, Object?>>[
      for (final item in normalizedItems)
        for (final field in _mapList(item['fields']))
          <String, Object?>{
            ...field,
            if (normalizedItems.length > 1 && item['name'] is String)
              'resource': item['name'],
          },
    ];
    return <String, Object?>{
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
      'items': normalizedItems,
      'fields': fields,
      'ready': true,
      'sourcePreserved': false,
      'transactionId': ?transactionId,
      'runtimeEquivalence': 'notVerified',
      'compatibility': <String, Object?>{
        'basis': 'latest-documentation-targeted',
        'targetBaseline': TransferProfileCatalog.profileFor(request.to)
            .documentationBaseline,
      },
    };
  }

  TransferReport _blocked(
    String command,
    TransferRequest request,
    List<Map<String, Object?>> blocks, {
    Map<String, Object?> data = const <String, Object?>{},
  }) {
    final normalized = Map<String, Object?>.of(data);
    if (normalized['items'] is List) {
      normalized['items'] = _normalizedItems(
        request,
        _mapList(normalized['items']),
      );
    }
    return _reportForRequest(
      request,
      command: command,
      outcome: 'blocked',
      data: <String, Object?>{
        'kind': request.sourceKind.name,
        'targetKind': request.targetKind.name,
        'dryRun': request.dryRun,
        'names': request.names,
        'blocks': blocks,
        ...normalized,
      },
      diagnostics: blocks,
    );
  }

  List<Map<String, Object?>> _normalizedItems(
    TransferRequest request,
    List<Map<String, Object?>> items,
  ) => <Map<String, Object?>>[
    for (final item in items)
      <String, Object?>{
        ...item,
        if (item.containsKey('fields'))
          'fields': _normalizedFieldAccounts(
            request,
            item['fields'],
            sourceProfile: item['sourceProfile'] as String?,
          ),
      },
  ];

  List<Map<String, Object?>> _normalizedFieldAccounts(
    TransferRequest request,
    Object? rawFields, {
    String? sourceProfile,
  }) {
    final result = <Map<String, Object?>>[];
    for (final raw in _mapList(rawFields)) {
      final entry = Map<String, Object?>.of(raw);
      final legacyField = entry.remove('field');
      final sourcePath = entry['sourcePath'] ?? legacyField;
      final outcome = entry['outcome'];
      final detail = entry['detail'];
      final normalized = <String, Object?>{
        'sourcePath': sourcePath,
        'targetPath': entry.containsKey('targetPath')
            ? entry['targetPath']
            : _inferredTransferTargetPath(request, sourcePath),
        'sourceProfile':
            entry['sourceProfile'] ??
            sourceProfile ??
            '${request.from.wireName}-transfer-source',
        'outcome': outcome,
        'decision': entry.containsKey('decision')
            ? entry['decision']
            : _inferredTransferDecision(sourcePath, detail),
      };
      for (final extra in entry.entries) {
        if (!normalized.containsKey(extra.key)) {
          normalized[extra.key] = extra.value;
        }
      }
      result.add(normalized);
    }
    return List<Map<String, Object?>>.unmodifiable(result);
  }

  Object? _inferredTransferTargetPath(
    TransferRequest request,
    Object? sourcePath,
  ) {
    if (sourcePath is! String || sourcePath.startsWith('reference:')) {
      return null;
    }
    if (sourcePath == 'instructions') return null;
    if (request.targetKind == TransferResourceKind.agent) {
      if (sourcePath == 'allowed-tools') return 'tools';
      if (sourcePath == 'effort' ||
          sourcePath == 'thinking' ||
          sourcePath == 'model_reasoning_effort') {
        return HarnessCatalog.instance.agentSpecById(request.to).effortKey ??
            sourcePath;
      }
      return sourcePath;
    }
    if (sourcePath == 'tools') return 'allowed-tools';
    return sourcePath;
  }

  Object? _inferredTransferDecision(Object? sourcePath, Object? detail) {
    if (sourcePath is! String || detail is! String) return null;
    if (detail.contains('--model')) return 'map:model';
    if (detail.contains('--tools')) return 'map:tools';
    if (detail.contains('--effort')) return 'map:effort';
    if (detail.contains('--set')) return 'map:$sourcePath';
    if (detail.contains('explicitly omitted') ||
        detail.contains('explicit association removal')) {
      return sourcePath.startsWith('reference:')
          ? '$sourcePath:remove'
          : 'omit:$sourcePath';
    }
    if (detail.contains('explicit conversion decision')) {
      return 'map:$sourcePath';
    }
    return null;
  }
}

List<Map<String, Object?>> _mapList(Object? value) {
  if (value is! List) return const <Map<String, Object?>>[];
  return <Map<String, Object?>>[
    for (final item in value)
      if (item is Map) Map<String, Object?>.from(item),
  ];
}

String? _occurrenceName(Map<String, Object?> occurrence) {
  final identity = occurrence['identity'];
  if (identity is Map) {
    final name = identity['name'];
    if (name is Map) {
      final resolved = name['resolved'];
      if (resolved is String && resolved.isNotEmpty) return resolved;
    }
  }
  final targetName = occurrence['targetName'];
  if (targetName is String && targetName.isNotEmpty) return targetName;
  return null;
}

/// The accumulated shared-config text for one reviewed bound-role batch.
final class _BoundRoleBatchState {
  _BoundRoleBatchState(this.fs);

  final fslib.FileSystem fs;
  final Map<String, String> _workingTexts = <String, String>{};

  String read(String path) {
    final key = fs.path.normalize(path);
    return _workingTexts.putIfAbsent(
      key,
      () => fs.typeSync(path) == FileSystemEntityType.file
          ? fs.file(path).readAsStringSync()
          : '',
    );
  }

  void write(String path, String text) {
    _workingTexts[fs.path.normalize(path)] = text;
  }

  String? finalText(String path) => _workingTexts[fs.path.normalize(path)];
}

final class _SelectedAgent {
  const _SelectedAgent(this.name, this.occurrence);

  final String name;
  final Map<String, Object?> occurrence;
}

final class _PreparedAgent {
  const _PreparedAgent({
    required this.name,
    required this.occurrence,
    required this.inspection,
  });

  final String name;
  final Map<String, Object?> occurrence;
  final AgentInspectionReport inspection;
}

final class _SelectedInstruction {
  const _SelectedInstruction(this.name, this.view);

  final String name;
  final TransferOccurrenceView view;
}

final class _ManagedAgentPlan {
  const _ManagedAgentPlan({
    required this.name,
    required this.spec,
    required this.item,
    this.conversion = const <String, Object?>{},
  });

  final String name;
  final ManagedTransferSpec spec;
  final Map<String, Object?> item;
  final Map<String, Object?> conversion;
}

final class _PreparedMutation {
  _PreparedMutation({
    required this.itemName,
    TransferFileTarget? target,
    List<TransferFileTarget>? targets,
    required this.sources,
    required this.conversion,
  }) : targets = targets ?? <TransferFileTarget>[target!],
       target = target ?? targets!.first;

  final String itemName;
  final TransferFileTarget target;
  final List<TransferFileTarget> targets;
  final List<TransferFileSource> sources;
  final Map<String, Object?> conversion;
}
