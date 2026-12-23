import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../mcp/mcp_redaction.dart';
import '../services/lifecycle_state_service.dart';
import 'transfer_file_mutation.dart';
import 'transfer_fingerprint.dart';
import 'transfer_mcp_adapter.dart';
import 'transfer_managed_mover.dart';
import 'transfer_orchestration_service.dart';
import 'transfer_report.dart';

/// Lists, inspects, and recovers transfers across every expanded kind.
///
/// Legacy Skill/Prompt schema-2 transactions continue to use the original
/// transfer engine's conservative recovery. Agent, managed, and MCP evidence
/// is verified against a fresh observation before any mutation; `rollback`
/// and `complete` build a fresh plan and mutate only with `--apply`.
final class TransferRecoveryCoordinator {
  TransferRecoveryCoordinator({
    required this.state,
    required this.options,
    this.fs = const local.LocalFileSystem(),
  }) : fingerprint = TransferFingerprint(fs: fs),
       orchestration = TransferOrchestrationService(
         state: state,
         options: options,
         fs: fs,
       ),
       mcp = TransferMcpAdapter(options: options, fs: fs),
       mover = TransferManagedInstallationMover(state: state, fs: fs);

  final LifecycleStateService state;
  final LifecycleOptions options;
  final fslib.FileSystem fs;
  final TransferFingerprint fingerprint;
  final TransferOrchestrationService orchestration;
  final TransferMcpAdapter mcp;
  final TransferManagedInstallationMover mover;

  List<_EvidenceEntry> _entries() {
    final entries = <_EvidenceEntry>[];
    final seen = <String>{};
    for (final root in _stateRoots()) {
      final directory = fs.directory(fs.path.join(root, 'transfers'));
      if (!directory.existsSync()) continue;
      for (final entity in directory.listSync(followLinks: false)) {
        if (fs.path.extension(entity.path) != '.json' ||
            fs.typeSync(entity.path, followLinks: false) !=
                fslib.FileSystemEntityType.file) {
          continue;
        }
        final Map<String, Object?> map;
        try {
          final decoded = jsonDecode(fs.file(entity.path).readAsStringSync());
          if (decoded is! Map) continue;
          map = Map<String, Object?>.from(decoded);
        } on Object catch (error) {
          throw MambaException(
            'Transfer evidence is corrupt: ${entity.path}: $error',
            exitCode: 6,
          );
        }
        if (map['schemaVersion'] == TransferEvidenceRecord.schemaVersion) {
          final record = TransferEvidenceRecord.fromJson(map);
          if (seen.add(record.transactionId)) {
            entries.add(_EvidenceEntry(root: root, expanded: record));
          }
        } else {
          try {
            final transaction = TransferTransaction.fromJson(map);
            if (seen.add(transaction.transactionId)) {
              entries.add(_EvidenceEntry(root: root, legacy: transaction));
            }
          } on Object catch (error) {
            throw MambaException(
              'Transfer evidence is corrupt: ${entity.path}: $error',
              exitCode: 6,
            );
          }
        }
      }
    }
    entries.sort((left, right) => left.createdAt.compareTo(right.createdAt));
    return entries;
  }

  List<String> _stateRoots() {
    final roots = <String>[];
    for (final scope in const [LifecycleScope.project, LifecycleScope.user]) {
      try {
        final context = LifecycleContext.resolve(
          options.copyWith(
            scope: scope,
            clearProjectRoot: scope == LifecycleScope.user,
          ),
          fileSystem: fs,
        );
        roots.add(context.stateRoot());
      } on MambaException {
        // A scope without a resolvable context contributes no evidence.
      }
    }
    return roots;
  }

  _EvidenceEntry _find(String transactionId) {
    if (!RegExp(r'^trx_[a-f0-9]{24}$').hasMatch(transactionId)) {
      throw MambaException('Invalid transfer transaction ID.', exitCode: 4);
    }
    for (final entry in _entries()) {
      if (entry.transactionId == transactionId) return entry;
    }
    throw MambaException(
      'Transfer transaction $transactionId was not found.',
      exitCode: 4,
    );
  }

  TransferReport list() {
    final entries = _entries();
    return TransferReport(
      command: 'transfer recovery',
      outcome: 'listed',
      data: <String, Object?>{
        'transactions': <Map<String, Object?>>[
          for (final entry in entries) entry.summary(),
        ],
      },
    );
  }

  TransferReport inspect(String transactionId) {
    final entry = _find(transactionId);
    return TransferReport(
      command: 'transfer recovery',
      outcome: 'inspected',
      data: <String, Object?>{'transaction': entry.inspectJson()},
    );
  }

  Future<TransferReport> rollback(
    String transactionId, {
    required bool apply,
  }) async {
    final entry = _find(transactionId);
    if (entry.legacy != null) {
      final transaction = entry.legacy!;
      if (!apply) {
        return TransferReport(
          command: 'transfer recovery',
          outcome: 'planned',
          data: <String, Object?>{
            'transactionId': transaction.transactionId,
            'kind': 'skill-prompt',
            'action': 'rollback',
            'phase': transaction.phase,
            'apply': false,
            'plan': transaction.toJson(),
          },
        );
      }
      final recovered = await orchestration.recover(
        transactionId,
        action: TransferRecoveryAction.rollback,
      );
      return TransferReport(
        command: 'transfer recovery',
        outcome: 'recovered',
        data: <String, Object?>{
          'transactionId': recovered.transactionId,
          'kind': 'skill-prompt',
          'action': 'rollback',
          'apply': true,
          'transaction': recovered.toJson(),
        },
      );
    }
    final record = entry.expanded!;
    if (record.kind == 'managed') {
      final store = _storeFor(record);
      if (!apply) {
        return TransferReport(
          command: 'transfer recovery',
          outcome: 'planned',
          data: mover.previewRollback(record, store),
        );
      }
      final recovered = mover.rollbackEvidence(record, store);
      return TransferReport(
        command: 'transfer recovery',
        outcome: 'recovered',
        data: <String, Object?>{
          'transactionId': recovered.transactionId,
          'kind': recovered.kind,
          'resourceKind': recovered.payload['resourceKind'],
          'action': 'rollback',
          'apply': true,
          'phase': recovered.phase,
          'transaction': _inspectRecord(recovered),
        },
      );
    }
    if (record.kind == 'mcp') {
      if (!apply) {
        return TransferReport(
          command: 'transfer recovery',
          outcome: 'planned',
          data: mcp.previewRollback(record),
        );
      }
      final recovered = mcp.rollbackEvidence(record);
      return TransferReport(
        command: 'transfer recovery',
        outcome: 'recovered',
        data: <String, Object?>{
          'transactionId': recovered.transactionId,
          'kind': recovered.kind,
          'action': 'rollback',
          'apply': true,
          'phase': recovered.phase,
          'transaction': _inspectRecord(recovered),
        },
      );
    }
    if (!apply) {
      return TransferReport(
        command: 'transfer recovery',
        outcome: 'planned',
        data: _previewFileRollback(record),
      );
    }
    final recovered = _applyFileRollback(record);
    return TransferReport(
      command: 'transfer recovery',
      outcome: 'recovered',
      data: <String, Object?>{
        'transactionId': recovered.transactionId,
        'kind': recovered.kind,
        'action': 'rollback',
        'apply': true,
        'phase': recovered.phase,
        'transaction': _inspectRecord(recovered),
      },
    );
  }

  Future<TransferReport> complete(
    String transactionId, {
    required bool apply,
  }) async {
    final entry = _find(transactionId);
    if (entry.legacy != null) {
      final transaction = entry.legacy!;
      if (!apply) {
        return TransferReport(
          command: 'transfer recovery',
          outcome: 'planned',
          data: <String, Object?>{
            'transactionId': transaction.transactionId,
            'kind': 'skill-prompt',
            'action': 'complete',
            'phase': transaction.phase,
            'apply': false,
            'plan': transaction.toJson(),
          },
        );
      }
      final recovered = await orchestration.recover(
        transactionId,
        action: TransferRecoveryAction.complete,
      );
      return TransferReport(
        command: 'transfer recovery',
        outcome: 'recovered',
        data: <String, Object?>{
          'transactionId': recovered.transactionId,
          'kind': 'skill-prompt',
          'action': 'complete',
          'apply': true,
          'transaction': recovered.toJson(),
        },
      );
    }
    final record = entry.expanded!;
    if (record.kind == 'managed') {
      final store = _storeFor(record);
      if (!apply) {
        return TransferReport(
          command: 'transfer recovery',
          outcome: 'planned',
          data: mover.previewComplete(record, store),
        );
      }
      final recovered = mover.completeEvidence(record, store);
      return TransferReport(
        command: 'transfer recovery',
        outcome: 'recovered',
        data: <String, Object?>{
          'transactionId': recovered.transactionId,
          'kind': recovered.kind,
          'resourceKind': recovered.payload['resourceKind'],
          'action': 'complete',
          'apply': true,
          'phase': recovered.phase,
          'transaction': _inspectRecord(recovered),
        },
      );
    }
    if (record.kind == 'mcp') {
      if (!apply) {
        return TransferReport(
          command: 'transfer recovery',
          outcome: 'planned',
          data: mcp.previewComplete(record),
        );
      }
      final recovered = mcp.completeEvidence(record);
      return TransferReport(
        command: 'transfer recovery',
        outcome: 'recovered',
        data: <String, Object?>{
          'transactionId': recovered.transactionId,
          'kind': recovered.kind,
          'action': 'complete',
          'apply': true,
          'phase': recovered.phase,
          'transaction': _inspectRecord(recovered),
        },
      );
    }
    if (!apply) {
      return TransferReport(
        command: 'transfer recovery',
        outcome: 'planned',
        data: _previewFileComplete(record),
      );
    }
    final recovered = _applyFileComplete(record);
    return TransferReport(
      command: 'transfer recovery',
      outcome: 'recovered',
      data: <String, Object?>{
        'transactionId': recovered.transactionId,
        'kind': recovered.kind,
        'action': 'complete',
        'apply': true,
        'phase': recovered.phase,
        'transaction': _inspectRecord(recovered),
      },
    );
  }

  Map<String, Object?> _inspectRecord(TransferEvidenceRecord record) =>
      <String, Object?>{
        'transactionId': record.transactionId,
        'planId': record.planId,
        'kind': record.kind,
        'phase': record.phase,
        'createdAt': record.createdAt,
        'payload': _redactedPayload(record),
        if (record.error != null) 'error': record.error,
      };

  Map<String, Object?> _redactedPayload(TransferEvidenceRecord record) {
    final payload = Map<String, Object?>.from(record.payload);
    if (record.kind == 'mcp') {
      final sourceEntry = payload['sourceEntry'];
      if (sourceEntry is Map) {
        payload['sourceEntry'] = McpRedaction.redactMap(
          Map<String, Object?>.from(sourceEntry),
        );
      }
      final proposed = payload['proposedEntry'];
      if (proposed is Map) {
        payload['proposedEntry'] = McpRedaction.redactMap(
          Map<String, Object?>.from(proposed),
        );
      }
      return payload;
    }
    final sources = payload['sources'];
    if (sources is List) {
      payload['sources'] = <Map<String, Object?>>[
        for (final source in sources)
          if (source is Map)
            <String, Object?>{
              for (final entry in source.entries)
                if (entry.key != 'replacement')
                  entry.key.toString(): entry.value,
            },
      ];
    }
    return payload;
  }

  _FileRecoveryPlan _filePlan(TransferEvidenceRecord record) {
    final payload = record.payload;
    final sources = <_FileSourcePlan>[];
    final targets = <_FileTargetPlan>[];
    final rawSources = payload['sources'];
    if (rawSources is! List) {
      throw MambaException('Transfer source evidence is invalid.', exitCode: 6);
    }
    for (final raw in rawSources) {
      if (raw is! Map) {
        throw MambaException(
          'Transfer source evidence is invalid.',
          exitCode: 6,
        );
      }
      final map = Map<String, Object?>.from(raw);
      final path = map['path'];
      final observation = map['observation'];
      if (path is! String || observation is! Map) {
        throw MambaException(
          'Transfer source evidence is invalid.',
          exitCode: 6,
        );
      }
      sources.add(
        _FileSourcePlan(
          path: path,
          observation: TransferSourceObservation.fromJson(observation),
          action: map['action'] == 'replace' ? 'replace' : 'retire',
          replacement: map['replacement'] as String?,
        ),
      );
    }
    final rawTargets = payload['targets'];
    if (rawTargets is! List) {
      throw MambaException('Transfer target evidence is invalid.', exitCode: 6);
    }
    final targetObservations = payload['targetObservations'];
    final sourceAfter = payload['sourceAfterObservations'];
    for (final raw in rawTargets) {
      if (raw is! Map) {
        throw MambaException(
          'Transfer target evidence is invalid.',
          exitCode: 6,
        );
      }
      final map = Map<String, Object?>.from(raw);
      final path = map['path'];
      if (path is! String) {
        throw MambaException(
          'Transfer target evidence is invalid.',
          exitCode: 6,
        );
      }
      final obsRaw = targetObservations is Map
          ? targetObservations[path]
          : null;
      if (obsRaw is! Map) {
        throw MambaException(
          'Transfer target observation evidence is missing.',
          exitCode: 6,
        );
      }
      targets.add(
        _FileTargetPlan(
          path: path,
          observation: TransferSourceObservation.fromJson(obsRaw),
        ),
      );
    }
    return _FileRecoveryPlan(
      sources: sources,
      targets: targets,
      stagingRoot: payload['stagingRoot'] as String?,
      publishedPaths: <String>{
        for (final path
            in (payload['publishedPaths'] as List<Object?>? ??
                const <Object?>[]))
          if (path is String) path,
      },
      sourceAfterObservations: sourceAfter is Map
          ? Map<String, Object?>.from(sourceAfter)
          : const <String, Object?>{},
    );
  }

  Map<String, Object?> _previewFileRollback(TransferEvidenceRecord record) {
    final plan = _filePlan(record);
    _validateFileRollback(plan);
    return <String, Object?>{
      'transactionId': record.transactionId,
      'kind': record.kind,
      'action': 'rollback',
      'phase': record.phase,
      'apply': false,
      'sources': <Map<String, Object?>>[
        for (final source in plan.sources)
          <String, Object?>{
            'path': source.path,
            'action': source.action,
            'restoreFromStaging': _needsRestore(source),
          },
      ],
      'targets': <Map<String, Object?>>[
        for (final target in plan.targets)
          <String, Object?>{'path': target.path},
      ],
    };
  }

  void _validateFileRollback(_FileRecoveryPlan plan) {
    for (final target in plan.targets) {
      final exists =
          fs.typeSync(target.path, followLinks: false) !=
          fslib.FileSystemEntityType.notFound;
      if (!exists) continue;
      if (!plan.publishedPaths.contains(target.path) ||
          !_matches(target.path, target.observation)) {
        throw MambaException(
          'The published target changed; rollback refuses: ${target.path}',
          exitCode: 6,
        );
      }
    }
    for (final source in plan.sources) {
      final exists =
          fs.typeSync(source.path, followLinks: false) !=
          fslib.FileSystemEntityType.notFound;
      if (source.action == 'retire') {
        if (exists) {
          if (!_matches(source.path, source.observation)) {
            throw MambaException(
              'The transfer source changed; rollback refuses: ${source.path}',
              exitCode: 6,
            );
          }
        } else if (!_stagedMatches(plan, source) &&
            !_restorableFromTarget(plan, source)) {
          throw MambaException(
            'Retired source payload cannot be verified; recovery refuses: '
            '${source.path}',
            exitCode: 6,
          );
        }
        continue;
      }
      if (exists) {
        final original = _matches(source.path, source.observation);
        final after = plan.sourceAfterObservations[source.path];
        final afterMatches =
            after is Map &&
            _matches(source.path, TransferSourceObservation.fromJson(after));
        if (!original && !afterMatches) {
          throw MambaException(
            'The replaced source changed; rollback refuses: ${source.path}',
            exitCode: 6,
          );
        }
        if (!original && !_stagedMatches(plan, source)) {
          throw MambaException(
            'Replaced source payload cannot be verified; recovery refuses: '
            '${source.path}',
            exitCode: 6,
          );
        }
      } else if (!_stagedMatches(plan, source)) {
        throw MambaException(
          'Replaced source payload cannot be verified; recovery refuses: '
          '${source.path}',
          exitCode: 6,
        );
      }
    }
  }

  bool _needsRestore(_FileSourcePlan source) {
    final exists =
        fs.typeSync(source.path, followLinks: false) !=
        fslib.FileSystemEntityType.notFound;
    if (!exists) return true;
    return !_matches(source.path, source.observation);
  }

  bool _restorableFromTarget(_FileRecoveryPlan plan, _FileSourcePlan source) {
    for (final target in plan.targets) {
      if (!_matches(target.path, target.observation)) continue;
      if (target.observation.fingerprint == source.observation.fingerprint &&
          target.observation.entityType == source.observation.entityType) {
        return true;
      }
    }
    return false;
  }

  bool _stagedMatches(_FileRecoveryPlan plan, _FileSourcePlan source) {
    final staging = plan.stagingRoot;
    if (staging == null) return false;
    final staged = fs.path.join(staging, 'src-${_key(source.path)}');
    if (fs.typeSync(staged, followLinks: false) ==
        fslib.FileSystemEntityType.notFound) {
      return false;
    }
    return _matches(staged, source.observation);
  }

  TransferEvidenceRecord _applyFileRollback(TransferEvidenceRecord record) {
    final plan = _filePlan(record);
    _validateFileRollback(plan);
    for (final source in plan.sources) {
      final exists =
          fs.typeSync(source.path, followLinks: false) !=
          fslib.FileSystemEntityType.notFound;
      final original = exists && _matches(source.path, source.observation);
      if (source.action == 'retire') {
        if (!exists) {
          final staged = plan.stagingRoot == null
              ? null
              : fs.path.join(plan.stagingRoot!, 'src-${_key(source.path)}');
          if (staged != null &&
              fs.typeSync(staged, followLinks: false) !=
                  fslib.FileSystemEntityType.notFound) {
            _copyEntity(staged, source.path);
          } else {
            final target = plan.targets.firstWhere(
              (item) =>
                  _matches(item.path, item.observation) &&
                  item.observation.fingerprint ==
                      source.observation.fingerprint,
            );
            _copyEntity(target.path, source.path);
          }
        } else if (!original) {
          throw MambaException(
            'The transfer source changed during rollback: ${source.path}',
            exitCode: 6,
          );
        }
      } else {
        if (!original) {
          final staged = fs.path.join(
            plan.stagingRoot!,
            'src-${_key(source.path)}',
          );
          _deleteEntity(source.path);
          _copyEntity(staged, source.path);
        }
      }
      if (!_matches(source.path, source.observation)) {
        throw MambaException(
          'Restored source failed fingerprint verification: ${source.path}',
          exitCode: 6,
        );
      }
    }
    for (final target in plan.targets.reversed) {
      if (fs.typeSync(target.path, followLinks: false) !=
          fslib.FileSystemEntityType.notFound) {
        _deleteEntity(target.path);
      }
    }
    final rolledBack = TransferEvidenceRecord(
      transactionId: record.transactionId,
      planId: record.planId,
      kind: record.kind,
      phase: 'rolled-back',
      createdAt: record.createdAt,
      payload: record.payload,
    );
    TransferEvidenceStore(
      fs: fs,
      stateRoot: fs.path.dirname(fs.path.dirname(recordPath(record))),
    ).write(rolledBack);
    _cleanupStaging(plan.stagingRoot);
    return rolledBack;
  }

  TransferEvidenceStore _storeFor(TransferEvidenceRecord record) {
    final path = recordPath(record);
    return TransferEvidenceStore(
      fs: fs,
      stateRoot: fs.path.dirname(fs.path.dirname(path)),
    );
  }

  String recordPath(TransferEvidenceRecord record) {
    for (final root in _stateRoots()) {
      final path = fs.path.join(
        root,
        'transfers',
        '${record.transactionId}.json',
      );
      if (fs.typeSync(path, followLinks: false) ==
          fslib.FileSystemEntityType.file) {
        return path;
      }
    }
    throw MambaException(
      'Transfer evidence path was not found for ${record.transactionId}.',
      exitCode: 6,
    );
  }

  Map<String, Object?> _previewFileComplete(TransferEvidenceRecord record) {
    final plan = _filePlan(record);
    _validateFileComplete(record, plan);
    return <String, Object?>{
      'transactionId': record.transactionId,
      'kind': record.kind,
      'action': 'complete',
      'phase': record.phase,
      'apply': false,
      'targets': <Map<String, Object?>>[
        for (final target in plan.targets)
          <String, Object?>{'path': target.path},
      ],
      'sources': <Map<String, Object?>>[
        for (final source in plan.sources)
          <String, Object?>{'path': source.path, 'action': source.action},
      ],
    };
  }

  void _validateFileComplete(
    TransferEvidenceRecord record,
    _FileRecoveryPlan plan,
  ) {
    if (const <String>{'committed', 'rolled-back'}.contains(record.phase)) {
      throw MambaException(
        'Transfer transaction ${record.transactionId} is already terminal.',
        exitCode: 4,
      );
    }
    if (!const <String>{
      'published',
      'retiring',
      'retired',
      'committed-cleanup-pending',
      'recovery-required',
    }.contains(record.phase)) {
      throw MambaException(
        'Transfer transaction ${record.transactionId} has not reached a '
        'provable completion phase.',
        exitCode: 4,
      );
    }
    for (final target in plan.targets) {
      if (!plan.publishedPaths.contains(target.path) ||
          !_matches(target.path, target.observation)) {
        throw MambaException(
          'Published transfer target cannot be verified: ${target.path}',
          exitCode: 6,
        );
      }
    }
    for (final source in plan.sources) {
      final exists =
          fs.typeSync(source.path, followLinks: false) !=
          fslib.FileSystemEntityType.notFound;
      if (source.action == 'retire') {
        if (exists) {
          throw MambaException(
            'Retired transfer source is still present: ${source.path}',
            exitCode: 6,
          );
        }
      } else {
        final after = plan.sourceAfterObservations[source.path];
        if (!exists ||
            after is! Map ||
            !_matches(source.path, TransferSourceObservation.fromJson(after))) {
          throw MambaException(
            'Replaced transfer source does not match the reviewed state: '
            '${source.path}',
            exitCode: 6,
          );
        }
      }
    }
  }

  TransferEvidenceRecord _applyFileComplete(TransferEvidenceRecord record) {
    final plan = _filePlan(record);
    _validateFileComplete(record, plan);
    final completed = TransferEvidenceRecord(
      transactionId: record.transactionId,
      planId: record.planId,
      kind: record.kind,
      phase: 'committed',
      createdAt: record.createdAt,
      payload: record.payload,
    );
    final path = recordPath(record);
    final root = fs.path.dirname(fs.path.dirname(path));
    TransferEvidenceStore(fs: fs, stateRoot: root).write(completed);
    _cleanupStaging(plan.stagingRoot);
    return completed;
  }

  void _cleanupStaging(String? stagingRoot) {
    if (stagingRoot == null) return;
    final normalized = fs.path.normalize(stagingRoot);
    final allowed = _stateRoots().any(
      (root) =>
          fs.path.isWithin(root, normalized) &&
          fs.path.basename(normalized).startsWith('transfer-staging-'),
    );
    if (!allowed) {
      throw MambaException(
        'Transfer staging evidence is outside the lifecycle state roots.',
        exitCode: 6,
      );
    }
    if (fs.typeSync(normalized, followLinks: false) !=
        fslib.FileSystemEntityType.notFound) {
      fs.directory(normalized).deleteSync(recursive: true);
    }
  }

  bool _matches(String path, TransferSourceObservation expected) {
    try {
      final current = fingerprint.observe(path);
      return current.fingerprint == expected.fingerprint &&
          current.entityType == expected.entityType;
    } on MambaException {
      return false;
    }
  }

  void _copyEntity(String source, String target) {
    final type = fs.typeSync(source, followLinks: false);
    switch (type) {
      case fslib.FileSystemEntityType.file:
        fs.directory(fs.path.dirname(target)).createSync(recursive: true);
        fs.file(source).copySync(target);
      case fslib.FileSystemEntityType.directory:
        fs.directory(target).createSync(recursive: true);
        for (final child in fs.directory(source).listSync(followLinks: false)) {
          _copyEntity(
            child.path,
            fs.path.join(target, fs.path.basename(child.path)),
          );
        }
      case fslib.FileSystemEntityType.link:
        fs.directory(fs.path.dirname(target)).createSync(recursive: true);
        fs.link(target).createSync(fs.link(source).targetSync());
      default:
        throw MambaException(
          'Transfer evidence payload is missing: $source',
          exitCode: 6,
        );
    }
  }

  void _deleteEntity(String path) {
    final type = fs.typeSync(path, followLinks: false);
    switch (type) {
      case fslib.FileSystemEntityType.directory:
        fs.directory(path).deleteSync(recursive: true);
      case fslib.FileSystemEntityType.file:
        fs.file(path).deleteSync();
      case fslib.FileSystemEntityType.link:
        fs.link(path).deleteSync();
      default:
        break;
    }
  }

  String _key(String path) =>
      crypto.sha256.convert(utf8.encode(path)).toString().substring(0, 16);
}

final class _EvidenceEntry {
  _EvidenceEntry({required this.root, this.legacy, this.expanded});

  final String root;
  final TransferTransaction? legacy;
  final TransferEvidenceRecord? expanded;

  String get transactionId => legacy?.transactionId ?? expanded!.transactionId;
  String get createdAt => legacy?.createdAt ?? expanded!.createdAt;

  Map<String, Object?> summary() => legacy != null
      ? <String, Object?>{
          'transactionId': legacy!.transactionId,
          'planId': legacy!.planId,
          'kind': 'skill-prompt',
          'phase': legacy!.phase,
          'createdAt': legacy!.createdAt,
        }
      : <String, Object?>{
          'transactionId': expanded!.transactionId,
          'planId': expanded!.planId,
          'kind': expanded!.kind,
          'phase': expanded!.phase,
          'createdAt': expanded!.createdAt,
        };

  Map<String, Object?> inspectJson() => legacy != null
      ? <String, Object?>{
          'transactionId': legacy!.transactionId,
          'planId': legacy!.planId,
          'kind': 'skill-prompt',
          'phase': legacy!.phase,
          'createdAt': legacy!.createdAt,
          'transaction': legacy!.toJson(),
        }
      : <String, Object?>{
          'transactionId': expanded!.transactionId,
          'planId': expanded!.planId,
          'kind': expanded!.kind,
          'phase': expanded!.phase,
          'createdAt': expanded!.createdAt,
          'payload': _redactExpanded(expanded!),
        };
}

Map<String, Object?> _redactExpanded(TransferEvidenceRecord record) {
  final payload = Map<String, Object?>.from(record.payload);
  if (record.kind == 'mcp') {
    final sourceEntry = payload['sourceEntry'];
    if (sourceEntry is Map) {
      payload['sourceEntry'] = McpRedaction.redactMap(
        Map<String, Object?>.from(sourceEntry),
      );
    }
    final proposed = payload['proposedEntry'];
    if (proposed is Map) {
      payload['proposedEntry'] = McpRedaction.redactMap(
        Map<String, Object?>.from(proposed),
      );
    }
    return payload;
  }
  final sources = payload['sources'];
  if (sources is List) {
    payload['sources'] = <Map<String, Object?>>[
      for (final source in sources)
        if (source is Map)
          <String, Object?>{
            for (final entry in source.entries)
              if (entry.key != 'replacement') entry.key.toString(): entry.value,
          },
    ];
  }
  return payload;
}

final class _FileSourcePlan {
  const _FileSourcePlan({
    required this.path,
    required this.observation,
    required this.action,
    this.replacement,
  });

  final String path;
  final TransferSourceObservation observation;
  final String action;
  final String? replacement;
}

final class _FileTargetPlan {
  const _FileTargetPlan({required this.path, required this.observation});

  final String path;
  final TransferSourceObservation observation;
}

final class _FileRecoveryPlan {
  const _FileRecoveryPlan({
    required this.sources,
    required this.targets,
    required this.stagingRoot,
    required this.publishedPaths,
    required this.sourceAfterObservations,
  });

  final List<_FileSourcePlan> sources;
  final List<_FileTargetPlan> targets;
  final String? stagingRoot;
  final Set<String> publishedPaths;
  final Map<String, Object?> sourceAfterObservations;
}
