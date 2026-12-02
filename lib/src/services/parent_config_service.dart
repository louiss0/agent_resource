import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../harness/harness_id.dart';
import '../shared/bounded_json.dart';
import '../shared/toml_editor.dart';
import '../shared/json_document.dart';
import 'lifecycle_state_service.dart';

const parentDocumentLimit = 8 * 1024 * 1024;
const parentDepthLimit = 64;
const parentNodeLimit = 100000;
const parentPlanFileLimit = 16;
const parentPlanAggregateLimit = 32 * 1024 * 1024;

/// A change unit targets an MCP registration when its root is a native MCP
/// servers container. Only the unit key is classified: MCP names that appear
/// as values inside ordinary parent settings (permission rules, free text)
/// are not MCP units and remain ordinary parent configuration.
bool isMcpParentUnit(String unit) {
  final root = unit.split('.').first;
  return root == 'mcpServers' || root == 'mcp_servers';
}

/// Deterministic refusal shown when a retired MCP unit is sent to
/// `agent config`. Points callers at the singular `mcp` command group.
const mcpParentRetirementMessage =
    'MCP registrations are no longer managed by `agent config`. '
    'Use the singular `mcp` command group instead '
    '(for example: mcp list, mcp register, mcp replace).';

enum ParentHarness implements HarnessWireNamed {
  claude,
  codex,
  pi;

  @override
  String get wireName => name;
}

enum ParentLayer { user, project, profile }

enum ParentOperation { inspect, plan, apply }

enum ParentAction { set, add, remove }

final class ParentChange {
  const new({required this.unit, required this.action, required this.value});

  final String unit;
  final ParentAction action;
  final Object? value;

  Map<String, Object?> canonical() => <String, Object?>{
    'unit': unit,
    'action': action.name,
    'value': value,
  };
}

final class ParentRequest {
  const new({
    required this.operation,
    required this.harness,
    required this.scope,
    required this.layer,
    required this.file,
    required this.changes,
    this.profile,
    this.planId,
    this.clientsStopped = false,
    this.adopt = false,
    this.affected = const <String>[],
  });

  final ParentOperation operation;
  final ParentHarness harness;
  final LifecycleScope scope;
  final ParentLayer layer;
  final String file;
  final List<ParentChange> changes;
  final String? profile;
  final String? planId;
  final bool clientsStopped;
  final bool adopt;
  final List<String> affected;
}

final class ParentResult {
  const new({
    required this.command,
    required this.outcome,
    required this.data,
    this.diagnostics = const <Map<String, Object?>>[],
  });

  final String command;
  final String outcome;
  final Map<String, Object?> data;
  final List<Map<String, Object?>> diagnostics;

  Map<String, Object?> envelope() => <String, Object?>{
    'schemaVersion': 1,
    'command': command,
    'outcome': outcome,
    'data': data,
    'diagnostics': diagnostics,
  };

  String renderText() {
    final buffer = StringBuffer()..writeln('$command: $outcome');
    void render(Object? value, String indent) {
      if (value is Map) {
        for (final entry in value.entries) {
          if (entry.value is Map || entry.value is List) {
            buffer.writeln('$indent${entry.key}:');
            render(entry.value, '$indent  ');
          } else {
            buffer.writeln('$indent${entry.key}: ${entry.value}');
          }
        }
      } else if (value is List) {
        if (value.isEmpty) buffer.writeln('$indent[]');
        for (final item in value) {
          buffer.writeln('$indent-');
          render(item, '$indent  ');
        }
      } else {
        buffer.writeln('$indent$value');
      }
    }

    render(data, '');
    return buffer.toString();
  }
}

interface class ParentConfigService {
  ParentConfigService({
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
  }) : fs = fileSystem,
       io = LifecycleIO(fs: fileSystem);

  final fslib.FileSystem fs;
  final LifecycleIO io;

  Future<ParentResult> inspect({
    required ParentRequest request,
    required LifecycleOptions options,
  }) async {
    _rejectMcpParentUnits(request.changes);
    final context = _ParentContext.resolve(request, options, fs);
    final source = _readSource(context);
    if (context.harness == ParentHarness.pi) {
      return ParentResult(
        command: 'agent config inspect',
        outcome: 'inspected',
        data: <String, Object?>{
          'harness': context.harness.name,
          'scope': context.scope.name,
          'layer': context.layer.name,
          'file': context.file,
          'exists': source != null,
          'eligibility': 'report-only',
          'authority': 'provider-specific',
          'fingerprint': source?.digest,
          'selectedUnits': const <Object?>[],
          'runtime': 'notVerified',
          'writes': false,
        },
      );
    }
    final authority = _inspectionAuthority(context.file);
    final selected = <Map<String, Object?>>[];
    for (final change in request.changes) {
      _validateChange(context.harness, change);
      final value = _selectedUnit(context, source, change.unit);
      selected.add(<String, Object?>{
        'unit': change.unit,
        ..._redactedUnit(change.unit, value),
      });
    }
    return ParentResult(
      command: 'agent config inspect',
      outcome: 'inspected',
      data: <String, Object?>{
        'harness': context.harness.name,
        'scope': context.scope.name,
        'layer': context.layer.name,
        'profile': context.profile,
        'file': context.file,
        'exists': source != null,
        'eligibility': authority == 'ordinary-user-file'
            ? 'eligible'
            : 'inspect-only',
        'authority': authority,
        'fingerprint': source?.digest,
        'selectedUnits': selected,
        'runtime': 'notVerified',
        'writes': false,
      },
    );
  }

  Future<ParentResult> plan({
    required ParentRequest request,
    required LifecycleOptions options,
  }) async {
    _rejectMcpParentUnits(request.changes);
    if (request.changes.isEmpty) {
      throw MambaException('A parent plan requires at least one change.');
    }
    if (request.harness == ParentHarness.pi) {
      throw MambaException(
        'Common Pi parent settings are report-only; no parent writes are supported.',
        exitCode: 4,
      );
    }
    final context = _ParentContext.resolve(request, options, fs);
    final source = _readSource(context);
    final records = _readRecords(context.stateRoot);
    _checkOwnership(context, records, request);
    final planned = <Map<String, Object?>>[];
    final proposed = <String, Object?>{};
    for (final change in request.changes) {
      _validateChange(context.harness, change);
      final before = _selectedUnit(context, source, change.unit);
      if (before != null &&
          !request.adopt &&
          !_currentlyOwned(records, context, change.unit)) {
        throw MambaException(
          'Existing unit ${change.unit} requires explicit adoption before management.',
          exitCode: 4,
        );
      }
      _requireImpactDecision(request, change);
      final after = _applyIntent(before, change, context);
      planned.add(<String, Object?>{
        'unit': change.unit,
        'action': change.action.name,
        'before': _redactedUnit(change.unit, before),
        'after': _redactedUnit(change.unit, after),
        'ownership': request.adopt ? 'adopt' : 'managed',
        if (change.action == ParentAction.remove)
          'exposed': _exposedAfterRemoval(context.harness, change.unit),
        'conflict': false,
      });
      proposed[change.unit] = after;
    }
    final candidate = _patch(context, source, request.changes, proposed);
    _validateCandidate(context, candidate, proposed);
    final planId = _planId(context, source, request, planned);
    return ParentResult(
      command: 'agent config plan',
      outcome: 'planned',
      data: <String, Object?>{
        'planId': planId,
        'harness': context.harness.name,
        'scope': context.scope.name,
        'layer': context.layer.name,
        'profile': context.profile,
        'file': context.file,
        'sourceFingerprint': source?.digest,
        'candidateFingerprint': sha256.convert(candidate).toString(),
        'changes': planned,
        'knownAffected': request.affected,
        'impacts': _impacts(context, request),
        'backupExpected': source != null,
        'approvalRequired': true,
        'clientsStoppedAcknowledgementRequired': true,
        'writes': false,
      },
    );
  }

  Future<ParentResult> apply({
    required ParentRequest request,
    required LifecycleOptions options,
  }) async {
    _rejectMcpParentUnits(request.changes);
    if (request.harness == ParentHarness.pi) {
      throw MambaException(
        'Common Pi parent settings are report-only; no parent writes are supported.',
        exitCode: 4,
      );
    }
    if (!request.clientsStopped) {
      throw MambaException(
        'Parent configuration apply requires --clients-stopped acknowledgement.',
        exitCode: 4,
      );
    }
    if (!options.approved) {
      throw MambaException(
        'Parent configuration apply requires explicit approval.',
        exitCode: 4,
      );
    }
    if (request.planId == null || request.planId!.isEmpty) {
      throw MambaException('Parent apply requires the reviewed --plan ID.');
    }
    final planRequest = ParentRequest(
      operation: ParentOperation.plan,
      harness: request.harness,
      scope: request.scope,
      layer: request.layer,
      file: request.file,
      profile: request.profile,
      changes: request.changes,
      adopt: request.adopt,
      affected: request.affected,
    );
    final context = _ParentContext.resolve(request, options, fs);
    final current = _readSource(context);
    final records = _readRecords(context.stateRoot);
    _checkOwnership(context, records, request);
    final reconstructed = await plan(request: planRequest, options: options);
    final expectedPlanId = reconstructed.data['planId'];
    if (expectedPlanId != request.planId) {
      throw MambaException(
        'The plan ID does not match current source, context, changes, and decisions.',
        exitCode: 4,
      );
    }
    final candidate = _patch(
      context,
      current,
      request.changes,
      <String, Object?>{
        for (final change in request.changes)
          change.unit: _applyIntent(
            _selectedUnit(context, current, change.unit),
            change,
            context,
          ),
      },
    );
    return _serialized(
      options,
      _mutationPaths(context, request.changes, current?.bytes, candidate),
      () async {
        final source = _readSource(context);
        if (source?.digest != current?.digest) {
          throw MambaException(
            'The parent document changed after planning; no automatic rebase exists.',
            exitCode: 4,
          );
        }
        final backup = source == null
            ? null
            : _createBackup(
                context,
                source,
                request,
                currentUnits: _unitEvidence(
                  context,
                  source,
                  request.changes.map((change) => change.unit).toSet(),
                ),
              );
        final parentId = _matchingParentId(context);
        final transactionId = _newId('ptr');
        final transaction = fs.path.join(
          context.stateRoot,
          'parent-transactions',
          '$transactionId.json',
        );
        final staged = _stagingPath(context, transactionId);
        var liveChanged = false;
        try {
          _privateDirectory(context.stateRoot);
          _privateDirectory(fs.path.dirname(transaction));
          _privateDirectory(fs.path.dirname(staged));
          io.write(staged, candidate);
          _validateCandidate(
            context,
            io.read(staged, parentDocumentLimit),
            <String, Object?>{
              for (final change in request.changes)
                change.unit: _unitValueFromText(
                  context,
                  candidate,
                  change.unit,
                ),
            },
          );
          _writeJson(transaction, <String, Object?>{
            'schemaVersion': 1,
            'transactionId': transactionId,
            'parentId': parentId,
            'operation': 'config-apply',
            'file': context.file,
            'scope': context.scope.name,
            'backupId': backup?.backupId,
            'sourceFingerprint': source?.digest,
            'candidateFingerprint': sha256.convert(candidate).toString(),
            'phase': 'prepared',
          });
          if (io.type(context.file, followLinks: false) !=
              FileSystemEntityType.notFound) {
            final quarantine = _quarantinePath(context, transactionId);
            _privateDirectory(fs.path.dirname(quarantine));
            io.rename(context.file, quarantine);
            liveChanged = true;
          }
          io.createDirectory(fs.path.dirname(context.file));
          io.rename(staged, context.file);
          _advance(transaction, 'published');
          final published = io.read(context.file, parentDocumentLimit);
          if (sha256.convert(published).toString() !=
              sha256.convert(candidate).toString()) {
            throw MambaException('Published parent bytes did not verify.');
          }
          final now = _readSource(context)!;
          final evidence = _unitEvidence(
            context,
            now,
            request.changes.map((change) => change.unit).toSet(),
          );
          final record = <String, Object?>{
            'schemaVersion': 1,
            'parentId': parentId,
            'harness': context.harness.name,
            'scope': context.scope.name,
            'layer': context.layer.name,
            'profile': context.profile,
            'file': context.file,
            'fingerprint': now.digest,
            'units': evidence,
            'backupIds': [if (backup != null) backup.backupId],
            'lifecycle': 'live',
          };
          _upsertRecord(context.stateRoot, record);
          _advance(transaction, 'committedCleanupPending');
          final quarantine = _quarantinePath(context, transactionId);
          if (io.type(quarantine, followLinks: false) !=
              FileSystemEntityType.notFound) {
            io.delete(quarantine);
          }
          _advance(transaction, 'committed');
          return ParentResult(
            command: 'agent config apply',
            outcome: 'applied',
            data: <String, Object?>{
              'planId': request.planId,
              'parentId': parentId,
              'transactionId': transactionId,
              'backupId': backup?.backupId,
              'file': context.file,
              'sourceFingerprint': now.digest,
              'clientsStopped': true,
              'runtime': 'notVerified',
              'backupRetained': backup != null,
            },
          );
        } catch (error) {
          final quarantine = _quarantinePath(context, transactionId);
          if (!liveChanged) {
            if (error is MambaException) rethrow;
            throw MambaException(
              'Parent apply failed before live changes; evidence $transaction. $error',
            );
          }
          try {
            if (io.type(context.file, followLinks: false) !=
                FileSystemEntityType.notFound) {
              final failed = '$quarantine.failed-new';
              io.rename(context.file, failed);
            }
            if (io.type(quarantine, followLinks: false) !=
                FileSystemEntityType.notFound) {
              io.rename(quarantine, context.file);
            }
            _advance(transaction, 'failedRestored');
            throw MambaException(
              'Parent apply failed and the prior document was restored: $error',
              exitCode: 5,
            );
          } on MambaException {
            rethrow;
          } on Object {
            _advance(transaction, 'recoveryRequired');
            throw MambaException(
              'Parent apply requires recovery; evidence $transaction. $error',
              exitCode: 6,
            );
          }
        }
      },
    );
  }

  List<Map<String, Object?>> records(LifecycleOptions options) =>
      _readRecords(_optionsContext(options, fs).stateRoot);

  Future<ParentResult> backupList(LifecycleOptions options) async {
    final context = _optionsContext(options, fs);
    final backups = _readBackups(context.stateRoot)
        .where((backup) => backup['retention'] == 'retained')
        .map((backup) {
          final units = (backup['units']! as List<Object?>)
              .cast<Map<String, Object?>>()
              .map(
                (unit) => <String, Object?>{
                  'unit': unit['unit'],
                  'present': unit['present'],
                  ..._redactedUnit(unit['unit']! as String, unit['value']),
                  'digest': unit['digest'],
                },
              )
              .toList();
          return <String, Object?>{
            ...backup,
            'units': units,
            'restorePlanId': _restorePlanId(
              backup['backupId']! as String,
              _readPath(backup['file']! as String),
              (backup['units']! as List<Object?>).cast<Map<String, Object?>>(),
            ),
          };
        })
        .toList();
    return ParentResult(
      command: 'agent backup list',
      outcome: 'inventoried',
      data: <String, Object?>{
        'scope': options.scope.name,
        'parentBackups': backups,
      },
    );
  }

  bool hasBackup(LifecycleOptions options, String backupId) {
    final state = _optionsContext(options, fs).stateRoot;
    return _readBackups(state).any((backup) => backup['backupId'] == backupId);
  }

  String restorePlanId(LifecycleOptions options, String backupId) {
    final context = _optionsContext(options, fs);
    final backup = _backupRecord(context.stateRoot, backupId);
    final source = _readPath(backup['file']! as String);
    final units = (backup['units']! as List<Object?>)
        .cast<Map<String, Object?>>();
    return _restorePlanId(backupId, source, units);
  }

  Future<ParentResult> restore({
    required LifecycleOptions options,
    required String backupId,
    required String planId,
    required bool clientsStopped,
  }) async {
    if (options.dryRun) {
      final context = _optionsContext(options, fs);
      final backup = _backupRecord(context.stateRoot, backupId);
      final source = _readPath(backup['file']! as String);
      final units = (backup['units']! as List<Object?>)
          .cast<Map<String, Object?>>();
      return ParentResult(
        command: 'agent backup restore',
        outcome: 'planned',
        data: <String, Object?>{
          'backupId': backupId,
          'file': backup['file'],
          'restorePlanId': _restorePlanId(backupId, source, units),
          'units': [
            for (final unit in units)
              <String, Object?>{
                'unit': unit['unit'],
                'present': unit['present'],
              },
          ],
          'clientsStoppedAcknowledgementRequired': true,
          'writes': false,
        },
      );
    }
    if (!options.approved) {
      throw MambaException(
        'Parent backup restore requires approval.',
        exitCode: 4,
      );
    }
    if (!clientsStopped) {
      throw MambaException(
        'Parent backup restore requires --clients-stopped acknowledgement.',
        exitCode: 4,
      );
    }
    final context = _optionsContext(options, fs);
    final backup = _backupRecord(context.stateRoot, backupId);
    final file = backup['file']! as String;
    final scope = LifecycleScope.values.byName(backup['scope']! as String);
    if (scope != context.scope) {
      throw MambaException('The backup belongs to another scope.', exitCode: 4);
    }
    final currentSource = _readPath(file);
    final units = (backup['units']! as List<Object?>)
        .cast<Map<String, Object?>>();
    final currentId = _restorePlanId(backupId, currentSource, units);
    if (currentId != planId) {
      throw MambaException(
        'The restore plan ID does not match the current document and evidence.',
        exitCode: 4,
      );
    }
    final changes = <ParentChange>[];
    for (final unit in units) {
      changes.add(
        unit['present'] == true
            ? ParentChange(
                unit: unit['unit']! as String,
                action: ParentAction.set,
                value: unit['value'],
              )
            : ParentChange(
                unit: unit['unit']! as String,
                action: ParentAction.remove,
                value: null,
              ),
      );
    }
    final record = _recordForBackup(context.stateRoot, backupId);
    final contextRequest = ParentRequest(
      operation: ParentOperation.apply,
      harness: ParentHarness.values.byName(record['harness']! as String),
      scope: scope,
      layer: ParentLayer.values.byName(record['layer']! as String),
      profile: record['profile'] as String?,
      file: file,
      changes: changes,
      adopt: true,
    );
    final resolved = _ParentContext.resolve(contextRequest, options, fs);
    if (currentSource == null) {
      throw MambaException(
        'The managed parent document is missing; restore cannot verify selected units.',
        exitCode: 4,
      );
    }
    _verifyCurrentManagedUnits(resolved, currentSource, record, changes);
    final candidate = _patch(
      resolved,
      currentSource,
      changes,
      <String, Object?>{
        for (final change in changes)
          change.unit: change.action == ParentAction.remove
              ? null
              : change.value,
      },
    );
    _validateCandidate(resolved, candidate, <String, Object?>{
      for (final change in changes) change.unit: change.value,
    });
    final actionPlan = _restorePlanId(backupId, currentSource, units);
    if (actionPlan != planId) {
      throw MambaException(
        'Restore plan changed before publication.',
        exitCode: 4,
      );
    }
    return _serialized(
      options,
      _mutationPaths(resolved, changes, currentSource.bytes, candidate),
      () async {
        if (_readPath(file)?.digest != currentSource.digest) {
          throw MambaException(
            'The parent document changed before restore.',
            exitCode: 4,
          );
        }
        final outgoing = _createBackup(
          resolved,
          currentSource,
          contextRequest,
          currentUnits: _unitEvidence(
            resolved,
            currentSource,
            changes.map((change) => change.unit).toSet(),
          ),
        );
        final transactionId = _newId('ptr');
        final staged = _stagingPath(resolved, transactionId);
        final transaction = fs.path.join(
          context.stateRoot,
          'parent-transactions',
          '$transactionId.json',
        );
        _privateDirectory(fs.path.dirname(staged));
        _privateDirectory(fs.path.dirname(transaction));
        io.write(staged, candidate);
        _writeJson(transaction, <String, Object?>{
          'schemaVersion': 1,
          'transactionId': transactionId,
          'operation': 'config-restore',
          'file': file,
          'backupId': backupId,
          'sourceFingerprint': currentSource.digest,
          'phase': 'prepared',
        });
        final quarantine = _quarantinePath(resolved, transactionId);
        _privateDirectory(fs.path.dirname(quarantine));
        io.rename(file, quarantine);
        io.createDirectory(fs.path.dirname(file));
        io.rename(staged, file);
        _advance(transaction, 'published');
        final now = _readPath(file)!;
        final record = _recordForBackup(context.stateRoot, backupId);
        record['fingerprint'] = now.digest;
        record['units'] = _unitEvidence(
          resolved,
          now,
          changes.map((change) => change.unit).toSet(),
        );
        record['backupIds'] = <String>{
          ...(record['backupIds']! as List<Object?>).cast<String>(),
          outgoing.backupId,
        }.toList();
        _upsertRecord(context.stateRoot, record);
        _advance(transaction, 'committedCleanupPending');
        if (io.type(quarantine, followLinks: false) !=
            FileSystemEntityType.notFound) {
          io.delete(quarantine);
        }
        _advance(transaction, 'committed');
        return ParentResult(
          command: 'agent backup restore',
          outcome: 'restored',
          data: <String, Object?>{
            'backupId': backupId,
            'outgoingBackupId': outgoing.backupId,
            'parentId': record['parentId'],
            'file': file,
            'clientsStopped': true,
          },
        );
      },
    );
  }

  Future<ParentResult> cleanup({
    required LifecycleOptions options,
    required String backupId,
  }) async {
    if (options.dryRun) {
      final context = _optionsContext(options, fs);
      final backup = _backupRecord(context.stateRoot, backupId);
      return ParentResult(
        command: 'agent backup cleanup',
        outcome: 'planned',
        data: <String, Object?>{
          'backupId': backupId,
          'integrity': _backupIntegrity(backup),
          'secureErasure': false,
          'writes': false,
        },
      );
    }
    if (!options.approved) {
      throw MambaException(
        'Parent backup cleanup requires approval.',
        exitCode: 4,
      );
    }
    final context = _optionsContext(options, fs);
    final backup = _backupRecord(context.stateRoot, backupId);
    if (backup['retention'] != 'retained') {
      throw MambaException('The parent backup is not retained.', exitCode: 4);
    }
    if (_backupIntegrity(backup) != 'unchanged') {
      throw MambaException('The parent backup record changed.', exitCode: 4);
    }
    return _serialized(
      options,
      [backup['file']! as String, fs.path.dirname(backup['file']! as String)],
      () async {
        final current = _backupRecord(context.stateRoot, backupId);
        if (current['retention'] != 'retained' ||
            _backupIntegrity(current) != 'unchanged') {
          throw MambaException(
            'The parent backup changed before cleanup.',
            exitCode: 4,
          );
        }
        current['retention'] = 'cleaned';
        _writeJson(
          fs.path.join(
            context.stateRoot,
            'parent-backups',
            backupId,
            'backup.json',
          ),
          current,
        );
        final record = _recordForBackup(context.stateRoot, backupId);
        record['backupIds'] = (record['backupIds']! as List<Object?>)
            .cast<String>()
            .where((id) => id != backupId)
            .toList();
        _upsertRecord(context.stateRoot, record);
        return ParentResult(
          command: 'agent backup cleanup',
          outcome: 'cleaned',
          data: <String, Object?>{
            'backupId': backupId,
            'retention': 'cleaned',
            'secureErasure': false,
          },
        );
      },
    );
  }

  // --- Reading, planning, patching ---------------------------------------

  ParentSource? _readSource(_ParentContext context) {
    if (context.harness == ParentHarness.pi) {
      return _readOpaquePath(context.file);
    }
    return _readPath(context.file);
  }

  ParentSource? _readOpaquePath(String file) {
    final type = io.type(file, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file) {
      throw MambaException(
        'The parent source is not a regular file.',
        exitCode: 4,
      );
    }
    final bytes = io.read(file, parentDocumentLimit);
    if (bytes.length > parentDocumentLimit) {
      throw MambaException('The parent document exceeds 8 MiB.', exitCode: 3);
    }
    return ParentSource(
      bytes: bytes,
      text: '',
      digest: sha256.convert(bytes).toString(),
    );
  }

  ParentSource? _readPath(String file) {
    final type = io.type(file, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file) {
      throw MambaException(
        'The parent source is not a regular file.',
        exitCode: 4,
      );
    }
    final bytes = io.read(file, parentDocumentLimit);
    if (bytes.length > parentDocumentLimit) {
      throw MambaException('The parent document exceeds 8 MiB.', exitCode: 3);
    }
    final text = utf8.decode(bytes, allowMalformed: false);
    _structureLimit(text);
    final digest = sha256.convert(bytes).toString();
    return ParentSource(bytes: bytes, text: text, digest: digest);
  }

  void _structureLimit(String text) {
    var depth = 0;
    var nodes = 0;
    var quoted = false;
    var escaped = false;
    for (final unit in text.codeUnits) {
      if (quoted) {
        if (escaped) {
          escaped = false;
        } else if (unit == 0x5C) {
          escaped = true;
        } else if (unit == 0x22) {
          quoted = false;
        }
        continue;
      }
      if (unit == 0x22) quoted = true;
      if (unit == 0x7B || unit == 0x5B) {
        depth++;
        if (depth > parentDepthLimit) {
          throw MambaException(
            'Parent document parse depth exceeds 64.',
            exitCode: 3,
          );
        }
      } else if (unit == 0x7D || unit == 0x5D) {
        depth--;
      }
      if (unit == 0x2C || unit == 0x3A) {
        nodes++;
        if (nodes > parentNodeLimit) {
          throw MambaException(
            'Parent document node budget exhausted.',
            exitCode: 3,
          );
        }
      }
    }
  }

  Object? _selectedUnit(
    _ParentContext context,
    ParentSource? source,
    String unit,
  ) {
    if (source == null) return null;
    return _unitValueFromText(context, source.bytes, unit);
  }

  Object? _unitValueFromText(
    _ParentContext context,
    List<int> bytes,
    String unit,
  ) {
    if (context.harness == ParentHarness.claude) {
      final document = JsonDocument.parse(utf8.decode(bytes));
      return document.valueAt(unit.split('.'));
    }
    final map = parseTomlDocumentStrict(utf8.decode(bytes)).toMap();
    return tomlValueAt(map, unit.split('.'));
  }

  Object? _applyIntent(
    Object? before,
    ParentChange change,
    _ParentContext context,
  ) {
    final isArray = _isMembershipUnit(context.harness, change.unit);
    switch (change.action) {
      case ParentAction.set:
        if (isArray) {
          throw MambaException(
            'Membership unit ${change.unit} requires add or remove.',
            exitCode: 4,
          );
        }
        _validateUnitValue(context.harness, change.unit, change.value);
        return change.value;
      case ParentAction.add:
        if (!isArray) {
          throw MambaException(
            'Unit ${change.unit} does not support membership actions.',
            exitCode: 4,
          );
        }
        if (change.value == null || change.value is! String) {
          throw MambaException(
            'Membership changes require a string value.',
            exitCode: 4,
          );
        }
        final current = before is List
            ? before.cast<Object?>().toList()
            : <Object?>[];
        if (!current.contains(change.value)) current.add(change.value);
        return current;
      case ParentAction.remove:
        if (!isArray) return null;
        if (change.value == null || change.value is! String) {
          throw MambaException(
            'Membership changes require a string value.',
            exitCode: 4,
          );
        }
        final current = before is List
            ? before.cast<Object?>().toList()
            : <Object?>[];
        current.remove(change.value);
        return current;
    }
  }

  List<int> _patch(
    _ParentContext context,
    ParentSource? source,
    List<ParentChange> changes,
    Map<String, Object?> proposed,
  ) {
    var text =
        source?.text ?? (context.harness == ParentHarness.claude ? '{}\n' : '');
    if (context.harness == ParentHarness.claude) {
      var document = JsonDocument.parse(text);
      for (final change in changes) {
        document = document.setValue(
          change.unit.split('.'),
          proposed[change.unit],
          remove: change.action == ParentAction.remove,
        );
      }
      text = document.text;
    } else {
      text = _applyTomlChanges(text, changes, proposed);
    }
    final bytes = utf8.encode(text);
    if (bytes.length > parentDocumentLimit) {
      throw MambaException(
        'The proposed parent document exceeds 8 MiB.',
        exitCode: 3,
      );
    }
    return bytes;
  }

  void _validateCandidate(
    _ParentContext context,
    List<int> bytes,
    Map<String, Object?> proposed,
  ) {
    final text = utf8.decode(bytes, allowMalformed: false);
    _structureLimit(text);
    if (context.harness == ParentHarness.claude) {
      final document = JsonDocument.parse(text);
      for (final entry in proposed.entries) {
        final actual = document.valueAt(entry.key.split('.'));
        if (jsonEncode(actual) != jsonEncode(entry.value)) {
          throw MambaException(
            'The proposed JSON candidate did not preserve ${entry.key}.',
            exitCode: 2,
          );
        }
      }
    } else {
      final map = parseTomlDocumentStrict(text).toMap();
      for (final entry in proposed.entries) {
        final actual = tomlValueAt(map, entry.key.split('.'));
        if (jsonEncode(actual) != jsonEncode(entry.value)) {
          throw MambaException(
            'The proposed TOML candidate did not preserve ${entry.key}.',
            exitCode: 2,
          );
        }
      }
    }
  }

  // MCP registrations are retired as `agent config` write targets. Fail
  // closed on every inspect/plan/apply request before any context resolution,
  // ownership check, backup, or native-file read can occur.
  void _rejectMcpParentUnits(List<ParentChange> changes) {
    for (final change in changes) {
      if (isMcpParentUnit(change.unit)) {
        throw MambaException(
          '$mcpParentRetirementMessage Refused MCP parent unit: ${change.unit}',
          exitCode: 4,
        );
      }
    }
  }

  void _validateChange(ParentHarness harness, ParentChange change) {
    final unit = change.unit;
    if (unit.isEmpty ||
        unit.split('.').any((part) => part.isEmpty || part == '*')) {
      throw MambaException('A parent unit must be a concrete dotted key.');
    }
    _validateUnitName(harness, unit);
    if (harness == ParentHarness.codex &&
        unit.startsWith('agents.') &&
        unit.split('.').length == 2 &&
        change.action != ParentAction.remove) {
      throw MambaException(
        'A whole Codex role entry supports only reviewed removal.',
        exitCode: 4,
      );
    }
    if (!_isMembershipUnit(harness, unit) &&
        change.action != ParentAction.set &&
        change.action != ParentAction.remove) {
      throw MambaException(
        'Scalar/map unit $unit does not support ${change.action.name}.',
      );
    }
    if (change.action != ParentAction.remove) {
      _validateUnitValue(harness, unit, change.value);
    }
    if (_containsCredentialLiteral(unit, change.value)) {
      throw MambaException(
        'New credential literals are unsupported; use an evidenced reference.',
        exitCode: 4,
      );
    }
  }

  void _validateUnitName(ParentHarness harness, String unit) {
    final parts = unit.split('.');
    const claudeScalars = <String>{
      'model',
      'effortLevel',
      'permissions.defaultMode',
      'sandbox.enabled',
      'sandbox.failIfUnavailable',
      'sandbox.autoAllowBashIfSandboxed',
      'sandbox.allowUnsandboxedCommands',
      'sandbox.network.allowUnixSockets',
      'sandbox.network.allowLocalBinding',
    };
    const claudeArrays = <String>{
      'permissions.allow',
      'permissions.deny',
      'permissions.ask',
      'permissions.additionalDirectories',
      'sandbox.excludedCommands',
      'sandbox.filesystem.allowWrite',
      'sandbox.filesystem.denyWrite',
      'sandbox.filesystem.allowRead',
      'sandbox.filesystem.denyRead',
      'sandbox.network.allowedDomains',
      'sandbox.network.deniedDomains',
    };
    const codexScalars = <String>{
      'approval_policy',
      'sandbox_mode',
      'model',
      'model_provider',
      'default_permissions',
      'model_reasoning_effort',
      'model_verbosity',
      'approvals_reviewer',
    };
    const codexArrays = <String>{};
    final scalars = harness == ParentHarness.claude
        ? claudeScalars
        : codexScalars;
    final arrays = harness == ParentHarness.claude ? claudeArrays : codexArrays;
    if (scalars.contains(unit) || arrays.contains(unit)) return;
    if (harness == ParentHarness.claude) {
      if (parts.length == 2 && parts[0] == 'env') return;
    } else {
      if (unit.startsWith('agents.') && parts.length == 2) return;
      if (unit.startsWith('agents.') &&
          parts.length == 3 &&
          (parts[2] == 'description' || parts[2] == 'config_file')) {
        return;
      }
      if (unit.startsWith('model_providers.') && parts.length == 2) return;
      if (unit.startsWith('permissions.') && parts.length == 2) return;
    }
    throw MambaException(
      'Unsupported ${harness.name} parent unit: $unit',
      exitCode: 4,
    );
  }

  bool _isMembershipUnit(ParentHarness harness, String unit) {
    if (harness == ParentHarness.claude) {
      return const {
        'permissions.allow',
        'permissions.deny',
        'permissions.ask',
        'permissions.additionalDirectories',
        'sandbox.excludedCommands',
        'sandbox.filesystem.allowWrite',
        'sandbox.filesystem.denyWrite',
        'sandbox.filesystem.allowRead',
        'sandbox.filesystem.denyRead',
        'sandbox.network.allowedDomains',
        'sandbox.network.deniedDomains',
      }.contains(unit);
    }
    // Codex parent arrays owned by MCP registrations were retired; the
    // remaining Codex parent units are scalar/map only.
    return false;
  }

  void _validateUnitValue(ParentHarness harness, String unit, Object? value) {
    final boolUnit = const {
      'sandbox.enabled',
      'sandbox.failIfUnavailable',
      'sandbox.autoAllowBashIfSandboxed',
      'sandbox.allowUnsandboxedCommands',
      'sandbox.network.allowUnixSockets',
      'sandbox.network.allowLocalBinding',
    }.contains(unit);
    if (boolUnit && value is! bool) {
      throw MambaException('$unit requires a boolean value.', exitCode: 2);
    }
    if (const {
          'approval_policy',
          'sandbox_mode',
          'default_permissions',
        }.contains(unit) &&
        value is! String) {
      throw MambaException('$unit requires a string value.', exitCode: 2);
    }
    if (unit == 'sandbox_mode') {
      const supported = {'read-only', 'workspace-write', 'danger-full-access'};
      if (!supported.contains(value)) {
        throw MambaException('Unsupported Codex sandbox mode.', exitCode: 2);
      }
    }
    if (unit == 'approval_policy' &&
        value is String &&
        !const {'on-request', 'never'}.contains(value)) {
      throw MambaException('Unsupported Codex approval policy.', exitCode: 2);
    }
    if (unit.endsWith('.args') && value is! List) {
      throw MambaException('$unit requires an array value.', exitCode: 2);
    }
  }

  bool _containsCredentialLiteral(String unit, Object? value) {
    if (value == null) return false;
    final lower = unit.toLowerCase();
    final sensitiveUnit =
        lower.contains('token') ||
        lower.contains('secret') ||
        lower.contains('password') ||
        lower.contains('apikey') ||
        lower.contains('api_key') ||
        lower.contains('authorization') ||
        unit.startsWith('env.') &&
            RegExp(
              r'KEY|TOKEN|SECRET|PASSWORD',
              caseSensitive: false,
            ).hasMatch(unit.substring(4));
    String? sensitiveKey;
    Object? inspect = value;
    if (value is Map) {
      for (final entry in value.entries) {
        if (RegExp(
          r'token|secret|password|api[_-]?key|authorization|header',
          caseSensitive: false,
        ).hasMatch(entry.key.toString())) {
          sensitiveKey = entry.key.toString();
          inspect = entry.value;
          break;
        }
      }
    }
    if (!sensitiveUnit && sensitiveKey == null) return false;
    if (inspect is String) {
      return !(inspect.startsWith(r'${') || inspect.startsWith('env:'));
    }
    return inspect != null;
  }

  Map<String, Object?> _redactedUnit(String unit, Object? value) {
    if (_containsCredentialLiteral(unit, value)) {
      return <String, Object?>{'redacted': true};
    }
    return <String, Object?>{'value': value};
  }

  List<Map<String, Object?>> _unitEvidence(
    _ParentContext context,
    ParentSource source,
    Set<String> units,
  ) => [
    for (final unit in units)
      <String, Object?>{
        'unit': unit,
        'present': _selectedUnit(context, source, unit) != null,
        'value':
            _containsCredentialLiteral(
              unit,
              _selectedUnit(context, source, unit),
            )
            ? null
            : _selectedUnit(context, source, unit),
        'digest': _selectedUnit(context, source, unit) == null
            ? null
            : sha256
                  .convert(
                    utf8.encode(
                      jsonEncode(_selectedUnit(context, source, unit)),
                    ),
                  )
                  .toString(),
      },
  ];

  String _planId(
    _ParentContext context,
    ParentSource? source,
    ParentRequest request,
    List<Map<String, Object?>> changes,
  ) => sha256
      .convert(
        utf8.encode(
          jsonEncode(<String, Object?>{
            'schemaVersion': 1,
            'operation': 'plan',
            'request': <String, Object?>{
              'harness': request.harness.name,
              'scope': request.scope.name,
              'layer': request.layer.name,
              'profile': request.profile,
              'file': context.file,
              'adopt': request.adopt,
              'affected': request.affected,
              'changes': [
                for (final change in request.changes) change.canonical(),
              ],
            },
            'context': <String, Object?>{
              'cwd': context.cwd,
              'projectRoot': context.projectRoot,
              'home': context.home,
              'claudeRoot': context.claudeRoot,
              'codexRoot': context.codexRoot,
            },
            'source': source?.digest,
            'changes': changes,
            'impacts': _impacts(context, request),
          }),
        ),
      )
      .toString();

  String _restorePlanId(
    String backupId,
    ParentSource? source,
    List<Map<String, Object?>> units,
  ) => sha256
      .convert(
        utf8.encode(
          jsonEncode(<String, Object?>{
            'operation': 'restore',
            'backupId': backupId,
            'source': source?.digest,
            'units': units,
          }),
        ),
      )
      .toString();

  List<String> _impacts(_ParentContext context, ParentRequest request) {
    final result = <String>[];
    for (final change in request.changes) {
      if (change.unit == 'approval_policy' ||
          change.unit == 'sandbox_mode' ||
          change.unit == 'default_permissions') {
        result.add(
          'Changing ${change.unit} may restrict or broaden existing child Agents; '
          'runtime enforcement remains unverified.',
        );
      }
      if (change.unit == 'model_provider' &&
          context.scope == LifecycleScope.project) {
        result.add(
          'Codex ignores project model_provider settings; plan a user source instead.',
        );
      }
      if (change.unit.startsWith('agents.')) {
        result.add(
          'Removing a registration does not delete its referenced definition or other roles.',
        );
      }
    }
    return result;
  }

  void _verifyCurrentManagedUnits(
    _ParentContext context,
    ParentSource? source,
    Map<String, Object?> record,
    List<ParentChange> changes,
  ) {
    final expected = <String, Map<String, Object?>>{
      for (final unit
          in (record['units']! as List<Object?>).cast<Map<String, Object?>>())
        unit['unit']! as String: unit,
    };
    for (final change in changes) {
      final current = _unitEvidence(context, source!, {change.unit}).single;
      final prior = expected[change.unit];
      if (prior == null ||
          current['present'] != prior['present'] ||
          current['digest'] != prior['digest']) {
        throw MambaException(
          'The selected unit ${change.unit} changed after its managed baseline; restore refuses to overwrite it.',
          exitCode: 4,
        );
      }
    }
  }

  bool _currentlyOwned(
    List<Map<String, Object?>> records,
    _ParentContext context,
    String selected,
  ) {
    for (final record in records) {
      if (record['file'] != context.file ||
          record['parentId'] != _matchingParentId(context)) {
        continue;
      }
      final units = (record['units']! as List<Object?>)
          .cast<Map<String, Object?>>();
      if (units.any(
        (unit) =>
            unit['unit'] == selected ||
            (unit['unit']! as String).startsWith('$selected.'),
      )) {
        return true;
      }
    }
    return false;
  }

  void _requireImpactDecision(ParentRequest request, ParentChange change) {
    final impactful =
        const {
          'approval_policy',
          'sandbox_mode',
          'default_permissions',
        }.contains(change.unit) ||
        (change.action == ParentAction.remove &&
            change.unit.startsWith('agents.'));
    if (impactful && !request.affected.contains(change.unit)) {
      throw MambaException(
        'The ${change.unit} change requires a specific affected-association decision.',
        exitCode: 4,
      );
    }
  }

  Map<String, Object?> _exposedAfterRemoval(
    ParentHarness harness,
    String unit,
  ) {
    final defaults = <String, Object?>{
      'approval_policy': 'on-request',
      'sandbox_mode': 'read-only',
      'permissions.defaultMode': 'default',
    };
    final fallback = defaults[unit];
    return fallback == null
        ? <String, Object?>{
            'kind': 'lower-layer-or-default',
            'status': 'unverified',
          }
        : <String, Object?>{'kind': 'native-default', 'value': fallback};
  }

  String _inspectionAuthority(String file) {
    final normalized = fs.path.normalize(file).toLowerCase();
    if (fs.path.basename(normalized) == 'auth.json' ||
        fs.path.basename(normalized) == 'requirements.toml' ||
        normalized.contains('managed') ||
        normalized.contains('program files') ||
        normalized.startsWith('/etc/')) {
      return 'managed-system-or-session';
    }
    return 'ordinary-user-file';
  }

  void _checkOwnership(
    _ParentContext context,
    List<Map<String, Object?>> records,
    ParentRequest request,
  ) {
    for (final record in records) {
      if (record['file'] != context.file) continue;
      final sameRecord = record['parentId'] == _matchingParentId(context);
      final owned = (record['units']! as List<Object?>)
          .cast<Map<String, Object?>>()
          .map((unit) => unit['unit']! as String)
          .toSet();
      for (final change in request.changes) {
        for (final other in owned) {
          final exact = change.unit == other;
          final overlap =
              exact ||
              change.unit.startsWith('$other.') ||
              other.startsWith('${change.unit}.');
          if (!overlap) continue;
          if (!sameRecord) {
            throw MambaException(
              'Unit ${change.unit} conflicts with another selected-unit owner.',
              exitCode: 4,
            );
          }
          if (request.adopt && !exact) {
            final reviewedContainerRemoval =
                change.action == ParentAction.remove &&
                other.startsWith('${change.unit}.');
            if (!reviewedContainerRemoval) {
              throw MambaException(
                'Adoption must select an exact existing unit, not an overlapping parent/child.',
                exitCode: 4,
              );
            }
          }
          if (!request.adopt && !exact) {
            final reviewedContainerRemoval =
                change.action == ParentAction.remove &&
                other.startsWith('${change.unit}.');
            if (!reviewedContainerRemoval) {
              throw MambaException(
                'Units ${change.unit} and $other overlap within one document.',
                exitCode: 4,
              );
            }
          }
        }
      }
    }
  }

  String _matchingParentId(_ParentContext context) => sha256
      .convert(utf8.encode('${context.scope.name}\n${context.file}'))
      .toString();

  // --- Ledger and backups ------------------------------------------------

  List<Map<String, Object?>> _readRecords(String state) {
    final file = fs.path.join(state, 'parent-units.json');
    if (io.type(file, followLinks: false) == FileSystemEntityType.notFound) {
      return <Map<String, Object?>>[];
    }
    final document = parseStrictJson(
      utf8.decode(io.read(file, parentDocumentLimit)),
    ) as Map<String, Object?>;
    if (document['schemaVersion'] != 1) {
      throw MambaException('Unsupported parent-unit ledger.', exitCode: 4);
    }
    return (document['records']! as List<Object?>).cast<Map<String, Object?>>();
  }

  void _upsertRecord(String state, Map<String, Object?> record) {
    final records = _readRecords(state);
    final index = records.indexWhere(
      (current) => current['parentId'] == record['parentId'],
    );
    if (index < 0) {
      records.add(record);
    } else {
      final existing = records[index];
      final merged = <String, Map<String, Object?>>{
        for (final unit
            in (existing['units']! as List<Object?>)
                .cast<Map<String, Object?>>())
          unit['unit']! as String: unit,
        for (final unit
            in (record['units']! as List<Object?>).cast<Map<String, Object?>>())
          unit['unit']! as String: unit,
      };
      record['units'] = merged.values.toList();
      record['backupIds'] = <String>{
        ...(existing['backupIds']! as List<Object?>).cast<String>(),
        ...(record['backupIds']! as List<Object?>).cast<String>(),
      }.toList();
      records[index] = record;
    }
    _writeJson(fs.path.join(state, 'parent-units.json'), <String, Object?>{
      'schemaVersion': 1,
      'records': records,
    });
  }

  _ParentBackup _createBackup(
    _ParentContext context,
    ParentSource source,
    ParentRequest request, {
    required List<Map<String, Object?>> currentUnits,
  }) {
    final id = _newId('pbk');
    final directory = fs.path.join(context.stateRoot, 'parent-backups', id);
    _privateDirectory(directory);
    final units = [
      for (final unit in currentUnits)
        <String, Object?>{
          'unit': unit['unit'],
          'present':
              _selectedUnit(context, source, unit['unit']! as String) != null,
          'value': _selectedUnit(context, source, unit['unit']! as String),
          'digest':
              _selectedUnit(context, source, unit['unit']! as String) == null
              ? null
              : sha256
                    .convert(
                      utf8.encode(
                        jsonEncode(
                          _selectedUnit(
                            context,
                            source,
                            unit['unit']! as String,
                          ),
                        ),
                      ),
                    )
                    .toString(),
        },
    ];
    final record = <String, Object?>{
      'schemaVersion': 1,
      'backupId': id,
      'parentId': _matchingParentId(context),
      'scope': context.scope.name,
      'harness': context.harness.name,
      'layer': context.layer.name,
      'profile': context.profile,
      'file': context.file,
      'sourceFingerprint': source.digest,
      'units': units,
      'retention': 'retained',
    };
    record['artifactDigest'] = _backupDigest(record);
    _writeJson(fs.path.join(directory, 'backup.json'), record);
    return _ParentBackup(id, record);
  }

  String _backupDigest(Map<String, Object?> record) => sha256
      .convert(
        utf8.encode(
          jsonEncode(<String, Object?>{
            'backupId': record['backupId'],
            'parentId': record['parentId'],
            'scope': record['scope'],
            'harness': record['harness'],
            'layer': record['layer'],
            'profile': record['profile'],
            'file': record['file'],
            'sourceFingerprint': record['sourceFingerprint'],
            'units': record['units'],
          }),
        ),
      )
      .toString();

  String _backupIntegrity(Map<String, Object?> record) =>
      _backupDigest(record) == record['artifactDigest']
      ? 'unchanged'
      : 'changed';

  List<Map<String, Object?>> _readBackups(String state) {
    final root = fs.path.join(state, 'parent-backups');
    if (io.type(root, followLinks: false) == FileSystemEntityType.notFound) {
      return <Map<String, Object?>>[];
    }
    final result = <Map<String, Object?>>[];
    for (final entity in io.list(root)) {
      if (io.type(entity.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        continue;
      }
      final metadata = fs.path.join(entity.path, 'backup.json');
      if (io.type(metadata, followLinks: false) != FileSystemEntityType.file) {
        throw MambaException('Parent backup metadata is missing.', exitCode: 4);
      }
      final record = parseStrictJson(
        utf8.decode(io.read(metadata, parentDocumentLimit)),
      ) as Map<String, Object?>;
      result.add(record);
    }
    return result;
  }

  Map<String, Object?> _backupRecord(String state, String id) {
    final record = _readBackups(state)
        .where((backup) => backup['backupId'] == id);
    if (record.length != 1) {
      throw MambaException(
        'No parent backup $id exists in this scope.',
        exitCode: 4,
      );
    }
    return record.single;
  }

  Map<String, Object?> _recordForBackup(String state, String id) {
    final backup = _backupRecord(state, id);
    final records = _readRecords(state)
        .where((record) => record['parentId'] == backup['parentId']);
    if (records.length != 1) {
      throw MambaException('The backup parent record is missing.', exitCode: 4);
    }
    return records.single;
  }

  // --- Filesystem/private/coordination -----------------------------------

  String _stagingPath(_ParentContext context, String transactionId) =>
      fs.path.join(
        fs.path.dirname(context.file),
        '.agent-resource-parent',
        'staging',
        transactionId,
        'candidate',
      );

  String _quarantinePath(_ParentContext context, String transactionId) =>
      fs.path.join(
        fs.path.dirname(context.file),
        '.agent-resource-parent',
        'quarantine',
        transactionId,
        'original',
      );

  void _privateDirectory(String path) {
    if (io.type(path, followLinks: false) == FileSystemEntityType.notFound) {
      io.createDirectory(path);
    }
    if (io.type(path, followLinks: false) != FileSystemEntityType.directory) {
      throw MambaException(
        'Private parent storage is not a directory.',
        exitCode: 4,
      );
    }
    if (fs is! local.LocalFileSystem) return;
    if (Platform.isWindows) {
      final username = Platform.environment['USERNAME'];
      if (username == null || username.trim().isEmpty) {
        throw MambaException(
          'Cannot establish a private Windows owner for parent storage.',
          exitCode: 4,
        );
      }
      final ProcessResult result;
      try {
        result = Process.runSync('icacls', [
          path,
          '/inheritance:r',
          '/grant:r',
          '$username:(OI)(CI)F',
          'SYSTEM:(OI)(CI)F',
          'Administrators:(OI)(CI)F',
        ]);
      } on ProcessException catch (error) {
        throw MambaException(
          'Could not establish private parent storage: ${error.message}',
          exitCode: 4,
        );
      }
      if (result.exitCode != 0) {
        throw MambaException(
          'Could not establish private parent storage before writing sensitive bytes.',
          exitCode: 4,
        );
      }
    } else {
      final ProcessResult result;
      try {
        result = Process.runSync('chmod', ['700', path]);
      } on ProcessException catch (error) {
        throw MambaException(
          'Could not establish private parent storage: ${error.message}',
          exitCode: 4,
        );
      }
      if (result.exitCode != 0 || FileStat.statSync(path).mode & 0x3F != 0) {
        throw MambaException(
          'Could not establish private parent storage before writing sensitive bytes.',
          exitCode: 4,
        );
      }
    }
  }

  Future<T> _serialized<T>(
    LifecycleOptions options,
    Iterable<String> paths,
    Future<T> Function() body,
  ) => LifecycleStateService(io: io).runMutation(
    context: LifecycleContext.resolve(options, fileSystem: fs),
    locations: paths,
    body: body,
  );

  Set<String> _mutationPaths(
    _ParentContext context,
    List<ParentChange> changes,
    List<int>? before,
    List<int> after,
  ) {
    final paths = <String>{context.file};
    for (final change in changes) {
      if (!change.unit.startsWith('agents.') ||
          change.unit.split('.').length < 3) {
        // Parent defaults affect every definition inheriting from this layer.
        paths.add(fs.path.dirname(context.file));
        continue;
      }
      final role = change.unit.split('.').take(2).join('.');
      for (final bytes in [?before, after]) {
        final reference = _unitValueFromText(
          context,
          bytes,
          '$role.config_file',
        );
        if (reference is String) {
          paths.add(
            fs.path.normalize(
              fs.path.join(fs.path.dirname(context.file), reference),
            ),
          );
        }
      }
    }
    return paths;
  }

  void _writeJson(String path, Object? value) {
    final bytes = utf8.encode(jsonEncode(value));
    if (bytes.length > parentDocumentLimit) {
      throw MambaException(
        'Parent management document exceeds 8 MiB.',
        exitCode: 3,
      );
    }
    _privateDirectory(fs.path.dirname(path));
    final temporary = '$path.${_newId('tmp')}.tmp';
    io.write(temporary, bytes);
    io.rename(temporary, path);
  }

  void _advance(String path, String phase) {
    final current = parseStrictJson(
      utf8.decode(io.read(path, parentDocumentLimit)),
    ) as Map<String, Object?>;
    current['phase'] = phase;
    _writeJson(path, current);
  }

  static String _newId(String prefix) {
    final bytes = List<int>.generate(16, (_) => Random.secure().nextInt(256));
    return '${prefix}_${bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()}';
  }
}

ParentRequest parseParentRequest(
  String requestFile,
  String workingDirectory, {
  fslib.FileSystem fs = const local.LocalFileSystem(),
}) {
  final path = fs.path.normalize(
    fs.path.isAbsolute(requestFile)
        ? requestFile
        : fs.path.join(workingDirectory, requestFile),
  );
  final file = fs.file(path);
  if (!file.existsSync()) {
    throw MambaException('Parent request does not exist: $path');
  }
  final bytes = file.readAsBytesSync();
  if (bytes.length > parentDocumentLimit) {
    throw MambaException('Parent request exceeds 8 MiB.', exitCode: 3);
  }
  final Map<String, Object?> map;
  try {
    final parsed = parseStrictJson(utf8.decode(bytes, allowMalformed: false));
    if (parsed is! Map<String, Object?>) {
      throw const FormatException('A parent request must be a JSON object.');
    }
    map = parsed;
  } on FormatException catch (error) {
    throw MambaException('Invalid parent request: ${error.message}');
  }
  const allowed = <String>{
    'schemaVersion',
    'operation',
    'source',
    'changes',
    'planId',
    'clientsStopped',
    'affected',
  };
  for (final key in map.keys) {
    if (!allowed.contains(key)) {
      throw MambaException('Unknown parent request field: $key');
    }
  }
  if (map['schemaVersion'] != 1) {
    throw MambaException('Parent request schemaVersion must be 1.');
  }
  final operationName = map['operation'];
  if (operationName is! String) {
    throw MambaException('Parent request operation must be a string.');
  }
  final operation = ParentOperation.values.where(
    (value) => value.name == operationName,
  );
  if (operation.length != 1) {
    throw MambaException(
      'Unsupported parent request operation: $operationName',
    );
  }
  final source = map['source'];
  if (source is! Map<String, Object?>) {
    throw MambaException('Parent request source must be an object.');
  }
  const sourceKeys = <String>{
    'harness',
    'scope',
    'layer',
    'file',
    'profile',
    'adopt',
  };
  for (final key in source.keys) {
    if (!sourceKeys.contains(key)) {
      throw MambaException('Unknown parent source field: $key');
    }
  }
  ParentHarness harnessFrom(String? value) {
    final matches = ParentHarness.values.where((item) => item.name == value);
    if (matches.length != 1) {
      throw MambaException(
        'Parent source harness must be claude, codex, or pi.',
      );
    }
    return matches.single;
  }

  LifecycleScope scopeFrom(Object? value) {
    final matches = LifecycleScope.values.where((item) => item.name == value);
    if (matches.length != 1 || matches.single == LifecycleScope.all) {
      throw MambaException('Parent source scope must be user or project.');
    }
    return matches.single;
  }

  ParentLayer layerFrom(Object? value) {
    final matches = ParentLayer.values.where((item) => item.name == value);
    if (matches.length != 1) {
      throw MambaException('Parent source layer is unsupported.');
    }
    return matches.single;
  }

  final requestFileValue = source['file'];
  if (requestFileValue is! String || requestFileValue.trim().isEmpty) {
    throw MambaException('Parent source file must be a nonblank string.');
  }
  final changes = <ParentChange>[];
  final rawChanges = map['changes'];
  if (rawChanges != null) {
    if (rawChanges is! List<Object?>) {
      throw MambaException('Parent request changes must be an array.');
    }
    for (final raw in rawChanges) {
      if (raw is! Map<String, Object?>) {
        throw MambaException('Each parent change must be an object.');
      }
      const changeKeys = <String>{'unit', 'action', 'value'};
      for (final key in raw.keys) {
        if (!changeKeys.contains(key)) {
          throw MambaException('Unknown parent change field: $key');
        }
      }
      final unit = raw['unit'];
      final action = raw['action'];
      if (unit is! String || action is! String) {
        throw MambaException('Parent change unit/action must be strings.');
      }
      final actions = ParentAction.values.where((item) => item.name == action);
      if (actions.length != 1) {
        throw MambaException('Unsupported parent change action: $action');
      }
      changes.add(
        ParentChange(unit: unit, action: actions.single, value: raw['value']),
      );
    }
  }
  final planId = map['planId'];
  if (planId != null && planId is! String) {
    throw MambaException('Parent request planId must be a string.');
  }
  final clientsStopped = map['clientsStopped'];
  if (clientsStopped != null && clientsStopped is! bool) {
    throw MambaException('Parent clientsStopped must be a boolean.');
  }
  final affected = map['affected'];
  if (affected != null && affected is! List<Object?>) {
    throw MambaException('Parent affected decisions must be an array.');
  }
  final adopt = source['adopt'];
  if (adopt != null && adopt is! bool) {
    throw MambaException('Parent source adopt must be a boolean.');
  }
  final profile = source['profile'];
  if (profile != null && (profile is! String || profile.trim().isEmpty)) {
    throw MambaException('Parent source profile must be a nonblank string.');
  }
  return ParentRequest(
    operation: operation.single,
    harness: harnessFrom(source['harness'] as String?),
    scope: scopeFrom(source['scope']),
    layer: layerFrom(source['layer']),
    file: requestFileValue,
    profile: profile as String?,
    changes: changes,
    planId: planId as String?,
    clientsStopped: clientsStopped == true,
    adopt: adopt == true,
    affected: affected == null
        ? const <String>[]
        : (affected as List<Object?>).cast<String>().toList(),
  );
}

final class _ParentBackup {
  const _ParentBackup(this.backupId, this.record);
  final String backupId;
  final Map<String, Object?> record;
}

final class ParentSource {
  const ParentSource({
    required this.bytes,
    required this.text,
    required this.digest,
  });
  final List<int> bytes;
  final String text;
  final String digest;
}

final class _ParentContext {
  const _ParentContext({
    required this.harness,
    required this.scope,
    required this.layer,
    required this.file,
    required this.stateRoot,
    required this.cwd,
    required this.projectRoot,
    required this.home,
    required this.claudeRoot,
    required this.codexRoot,
    this.profile,
  });

  factory _ParentContext.resolve(
    ParentRequest request,
    LifecycleOptions options,
    fslib.FileSystem fs,
  ) {
    if (options.scope == LifecycleScope.all || options.scope != request.scope) {
      throw MambaException(
        'The request scope must match one explicit mutation scope.',
        exitCode: 4,
      );
    }
    final lifecycle = LifecycleContext.resolve(options, fileSystem: fs);
    final file = lifecycle.resolvePath(request.file);
    final claudeRoot = lifecycle.claudeConfigRoot();
    final codexRoot = lifecycle.codexRoot();
    final projectRoot = lifecycle.projectRoot;
    final home = lifecycle.requireHome();
    if (request.operation == ParentOperation.inspect) {
      final reserved = <String>[
        fs.path.join(projectRoot, '.agent-resource'),
        fs.path.join(home, '.agent-resource'),
      ];
      if (reserved.any(
        (path) => fs.path.equals(path, file) || fs.path.isWithin(path, file),
      )) {
        throw MambaException(
          'Reserved management state cannot be inspected as parent configuration.',
          exitCode: 4,
        );
      }
      return _ParentContext(
        harness: request.harness,
        scope: request.scope,
        layer: request.layer,
        profile: request.profile,
        file: file,
        stateRoot: lifecycle.stateRoot(),
        cwd: lifecycle.cwd,
        projectRoot: projectRoot,
        home: home,
        claudeRoot: claudeRoot,
        codexRoot: codexRoot,
      );
    }
    final inferred = _inferLayer(
      fs,
      request,
      file,
      claudeRoot,
      codexRoot,
      projectRoot,
      home,
    );
    if (inferred != request.layer) {
      throw MambaException(
        'The request layer does not match the selected native source.',
        exitCode: 4,
      );
    }
    _requireEligible(
      fs,
      file,
      request,
      projectRoot,
      home,
      claudeRoot,
      codexRoot,
    );
    return _ParentContext(
      harness: request.harness,
      scope: request.scope,
      layer: request.layer,
      profile: request.profile,
      file: file,
      stateRoot: lifecycle.stateRoot(),
      cwd: lifecycle.cwd,
      projectRoot: projectRoot,
      home: home,
      claudeRoot: claudeRoot,
      codexRoot: codexRoot,
    );
  }

  final ParentHarness harness;
  final LifecycleScope scope;
  final ParentLayer layer;
  final String? profile;
  final String file;
  final String stateRoot;
  final String cwd;
  final String projectRoot;
  final String home;
  final String claudeRoot;
  final String codexRoot;
}

_ParentContext _optionsContext(LifecycleOptions options, fslib.FileSystem fs) {
  final context = LifecycleContext.resolve(options, fileSystem: fs);
  return _ParentContext(
    harness: ParentHarness.claude,
    scope: options.scope,
    layer: ParentLayer.user,
    file: fs.path.join(context.claudeConfigRoot(), 'settings.json'),
    stateRoot: context.stateRoot(),
    cwd: context.cwd,
    projectRoot: context.projectRoot,
    home: context.requireHome(),
    claudeRoot: context.claudeConfigRoot(),
    codexRoot: context.codexRoot(),
  );
}

ParentLayer _inferLayer(
  fslib.FileSystem fs,
  ParentRequest request,
  String file,
  String claudeRoot,
  String codexRoot,
  String projectRoot,
  String home,
) {
  final normalized = fs.path.normalize(file);
  if (request.harness == ParentHarness.claude) {
    if (fs.path.equals(normalized, fs.path.join(claudeRoot, 'settings.json'))) {
      return ParentLayer.user;
    }
    if (fs.path.equals(
      normalized,
      fs.path.join(projectRoot, '.claude', 'settings.json'),
    )) {
      return ParentLayer.project;
    }
  } else {
    if (fs.path.equals(normalized, fs.path.join(codexRoot, 'config.toml'))) {
      return ParentLayer.user;
    }
    if (request.profile != null &&
        fs.path.equals(
          normalized,
          fs.path.join(codexRoot, '${request.profile}.config.toml'),
        )) {
      return ParentLayer.profile;
    }
    if (fs.path.equals(
      normalized,
      fs.path.join(projectRoot, '.codex', 'config.toml'),
    )) {
      return ParentLayer.project;
    }
  }
  throw MambaException(
    'The selected file is not an eligible native parent source for this scope.',
    exitCode: 4,
  );
}

void _requireEligible(
  fslib.FileSystem fs,
  String file,
  ParentRequest request,
  String projectRoot,
  String home,
  String claudeRoot,
  String codexRoot,
) {
  final normalized = fs.path.normalize(file);
  final reserved = <String>[
    fs.path.join(projectRoot, '.agent-resource'),
    fs.path.join(home, '.agent-resource'),
  ];
  if (reserved.any(
    (path) =>
        fs.path.equals(path, normalized) || fs.path.isWithin(path, normalized),
  )) {
    throw MambaException(
      'Reserved management state cannot be acquired as parent configuration.',
      exitCode: 4,
    );
  }
  if (fs.path.basename(normalized) == 'auth.json' ||
      fs.path.basename(normalized) == 'requirements.toml' ||
      normalized.toLowerCase().contains('managed') ||
      normalized.toLowerCase().contains('program files') ||
      normalized.startsWith('/etc/')) {
    throw MambaException(
      'Managed, authentication, and system-enforced sources are inspect-only.',
      exitCode: 4,
    );
  }
  if (request.harness == ParentHarness.codex &&
      request.scope == LifecycleScope.project &&
      normalized == fs.path.join(projectRoot, '.codex', 'config.toml')) {
    // Project provider keys are explicitly ineffective in Codex.
    for (final change in request.changes) {
      if (change.unit == 'model_provider' ||
          change.unit.startsWith('model_providers.')) {
        throw MambaException(
          'Codex ignores project provider settings; plan a user source instead.',
          exitCode: 4,
        );
      }
    }
  }
}

/// Applies parent changes to a TOML document through the shared narrow
/// editor: `agents.<name>` removals retire the whole section, every other
/// change patches or inserts one key in place.
String _applyTomlChanges(
  String text,
  List<ParentChange> changes,
  Map<String, Object?> proposed,
) {
  final newline = text.contains('\r\n') ? '\r\n' : '\n';
  var editor = NarrowTomlEditor(text);
  var result = text;
  for (final change in changes) {
    final parts = change.unit.split('.');
    if (parts.length == 2 &&
        parts[0] == 'agents' &&
        change.action == ParentAction.remove) {
      editor = editor.removeSection(parts);
      result = editor.text;
      continue;
    }
    final value = proposed[change.unit];
    final section = parts.length == 1
        ? null
        : parts.sublist(0, parts.length - 1);
    final key = parts.last;
    if (change.action == ParentAction.remove) {
      editor = editor.removeKey(section, key);
    } else {
      editor = editor.setValue(section, key, value);
    }
    result = editor.text;
  }
  if (result.isNotEmpty && !result.endsWith('\n') && text.endsWith('\n')) {
    result += newline;
  }
  return result;
}
