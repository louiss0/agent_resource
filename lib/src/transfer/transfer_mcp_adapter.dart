import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../harness/harness_catalog.dart';
import '../mcp/mcp_conversion_account.dart';
import '../mcp/mcp_native.dart';
import '../mcp/mcp_native_editor.dart';
import '../mcp/mcp_ownership_ledger.dart';
import '../mcp/mcp_redaction.dart';
import '../mcp/mcp_types.dart';
import '../services/lifecycle_state_service.dart';
import '../services/mcp_validation_service.dart';
import 'transfer_file_mutation.dart';
import 'transfer_profile.dart';
import 'transfer_report.dart';
import 'transfer_request.dart';

/// The MCP transfer adapter.
///
/// MCP registrations are named entries inside shared native configuration
/// files. Transfer is always entry-only: unrelated entries and configuration
/// survive byte-for-byte where the native editor can patch narrowly, and a
/// fresh observation of the containing file is required before publication
/// and retirement. Literal credential values and OAuth/provider state are
/// never copied; re-authentication may be required.
final class TransferMcpAdapter {
  TransferMcpAdapter({
    required this.options,
    this.fs = const local.LocalFileSystem(),
    McpValidationService? validation,
    TransferEvidenceStore? evidence,
  }) : validation = validation ?? McpValidationService(fileSystem: fs),
       evidence =
           evidence ??
           TransferEvidenceStore(
             fs: fs,
             stateRoot: LifecycleContext.resolve(
               options.copyWith(scope: LifecycleScope.project),
               fileSystem: fs,
             ).stateRoot(),
           );

  final LifecycleOptions options;
  final fslib.FileSystem fs;
  final McpValidationService validation;
  final TransferEvidenceStore evidence;

  static const McpNativeResolver _resolver = McpNativeResolver();

  Future<TransferReport> execute(TransferRequest request) async {
    const command = 'transfer mcp';
    final context = McpNativeResolver.resolveLifecycleContext(
      fs,
      environment: options.environment,
      cwd: options.cwd,
      projectRoot: options.projectRoot,
      home: options.home,
      claudeConfigDir: options.claudeConfigDir,
      codexHome: options.codexHome,
      piAgentDir: options.piAgentDir,
      geminiDir: options.geminiDir,
      stateDir: options.stateDir,
    );
    final sourceHarness = McpHarness.fromWire(request.from.wireName);
    final targetHarness = McpHarness.fromWire(request.to.wireName);
    final sourceScope = McpScope.fromWire(request.fromScope.name);
    final targetScope = McpScope.fromWire(request.toScope.name);
    if (!McpNativeResolver.supports(sourceHarness, sourceScope)) {
      return _blocked(command, request, <Map<String, Object?>>[
        <String, Object?>{
          'code': 'NAMESPACE_UNAVAILABLE',
          'severity': 'error',
          'message':
              'The ${sourceHarness.wireName} harness has no '
              '${sourceScope.wireName} MCP scope.',
        },
      ]);
    }
    if (!McpNativeResolver.supports(targetHarness, targetScope)) {
      return _blocked(command, request, <Map<String, Object?>>[
        <String, Object?>{
          'code': 'NAMESPACE_UNAVAILABLE',
          'severity': 'error',
          'message':
              'The ${targetHarness.wireName} harness has no '
              '${targetScope.wireName} MCP scope.',
        },
      ]);
    }
    final ledger = McpOwnershipLedger(
      fs: fs,
      stateRoot: context.stateRoot(LifecycleScope.user),
    );
    final records = ledger.read();
    final sourceLocations = _resolver.resolve(
      context,
      harness: sourceHarness,
      scope: sourceScope,
    );
    final targetLocations = _resolver.resolve(
      context,
      harness: targetHarness,
      scope: targetScope,
    );
    if (sourceLocations.isEmpty) {
      return _blocked(command, request, <Map<String, Object?>>[
        <String, Object?>{
          'code': 'NAMESPACE_UNAVAILABLE',
          'severity': 'error',
          'message': 'No source MCP configuration location is available.',
        },
      ]);
    }
    if (targetLocations.length != 1) {
      return _blocked(command, request, <Map<String, Object?>>[
        <String, Object?>{
          'code': 'NAMESPACE_UNAVAILABLE',
          'severity': 'error',
          'message': 'No unambiguous target MCP configuration location.',
        },
      ]);
    }
    final targetLocation = targetLocations.single;
    final blocks = <Map<String, Object?>>[];
    final planned = <_PlannedMcpTransfer>[];
    final diagnostics = <Map<String, Object?>>[];

    for (final name in request.names) {
      final candidates = <_McpCandidate>[];
      for (final location in sourceLocations) {
        Map<String, Map<String, Object?>> entries;
        try {
          entries = McpNativeReader(fs).read(location);
        } on MambaException catch (error) {
          blocks.add(<String, Object?>{
            'code': 'SOURCE_UNREADABLE',
            'severity': 'error',
            'name': name,
            'message': error.message,
          });
          continue;
        }
        final identity = McpRegistrationIdentity(
          harness: sourceHarness,
          scope: sourceScope,
          location: location.path,
          name: name,
        );
        final record = records[identity.storageKey];
        if (entries.containsKey(name)) {
          candidates.add(
            _McpCandidate(
              location: location,
              identity: identity,
              entry: entries[name]!,
              record: record,
              present: true,
            ),
          );
        } else if (record != null) {
          candidates.add(
            _McpCandidate(
              location: location,
              identity: identity,
              entry: const <String, Object?>{},
              record: record,
              present: false,
            ),
          );
        }
      }
      if (candidates.isEmpty) {
        blocks.add(<String, Object?>{
          'code': 'NAME_NOT_FOUND',
          'severity': 'error',
          'name': name,
          'message':
              'No MCP registration named $name was found for '
              '${sourceHarness.wireName} ${sourceScope.wireName} scope.',
        });
        continue;
      }
      if (candidates.length > 1) {
        blocks.add(<String, Object?>{
          'code': 'AMBIGUOUS_NAME',
          'severity': 'error',
          'name': name,
          'message':
              'Multiple MCP registrations match $name; transfer refuses to '
              'guess.',
          'candidates': <Map<String, Object?>>[
            for (final candidate in candidates)
              <String, Object?>{
                ...candidate.identity.toJson(),
                'present': candidate.present,
                'ownership': _ownership(candidate, records),
              },
          ],
        });
        continue;
      }
      final candidate = candidates.single;
      if (!candidate.present) {
        blocks.add(<String, Object?>{
          'code': 'OWNERSHIP_UNVERIFIED',
          'severity': 'error',
          'name': name,
          'message':
              'The MCP registration has a management record but no live '
              'native entry; ownership is unverified and transfer refuses.',
        });
        continue;
      }
      final ownership = _ownership(candidate, records);
      if (ownership == McpOwnership.ownershipUnverified) {
        blocks.add(<String, Object?>{
          'code': 'OWNERSHIP_UNVERIFIED',
          'severity': 'error',
          'name': name,
          'message':
              'The managed MCP registration baseline drifted; ownership is '
              'unverified and transfer refuses.',
        });
        continue;
      }
      final sourceIdentity = candidate.identity;
      final targetIdentity = McpRegistrationIdentity(
        harness: targetHarness,
        scope: targetScope,
        location: targetLocation.path,
        name: name,
      );
      if (sourceIdentity == targetIdentity) {
        blocks.add(<String, Object?>{
          'code': 'NOOP_DESTINATION',
          'severity': 'error',
          'name': name,
          'message':
              'The source and destination MCP registration are identical.',
        });
        continue;
      }
      final targetRecord = records[targetIdentity.storageKey];
      Map<String, Map<String, Object?>> targetEntries;
      try {
        targetEntries = McpNativeReader(fs).read(targetLocation);
      } on MambaException catch (error) {
        blocks.add(<String, Object?>{
          'code': 'TARGET_UNREADABLE',
          'severity': 'error',
          'name': name,
          'message': error.message,
        });
        continue;
      }
      if (targetEntries.containsKey(name)) {
        blocks.add(<String, Object?>{
          'code': 'TARGET_OCCUPIED',
          'severity': 'error',
          'name': name,
          'message':
              'An MCP registration named $name already exists at the target '
              'harness and scope.',
        });
        continue;
      }
      if (targetRecord != null) {
        blocks.add(<String, Object?>{
          'code': 'TARGET_MANAGED',
          'severity': 'error',
          'name': name,
          'message':
              'The target MCP identity has stale management evidence; '
              'ownership is unverified and transfer refuses.',
        });
        continue;
      }
      final sourceSpec = HarnessCatalog.instance.mcpSpec(sourceHarness);
      final targetSpec = HarnessCatalog.instance.mcpSpec(targetHarness);
      final transport = sourceSpec.declaredTransport(candidate.entry);
      if (transport == null) {
        blocks.add(<String, Object?>{
          'code': 'INVALID_MCP_TRANSPORT',
          'severity': 'error',
          'name': name,
          'message':
              'An MCP registration must declare exactly one transport: '
              'command (stdio) or url (http).',
        });
        continue;
      }
      final omitFields = request.omitFields.toSet();
      final McpCanonicalRegistration canonical;
      final McpExportResult mapped;
      try {
        canonical = sourceSpec.importNative(
          McpImportRequest(
            fields: candidate.entry,
            scope: sourceScope,
            transport: transport,
            omitFields: omitFields,
          ),
        );
        mapped = targetSpec.exportCanonical(
          McpExportRequest(canonical: canonical, omitFields: omitFields),
        );
      } on MambaException catch (error) {
        blocks.add(<String, Object?>{
          'code': 'MCP_CONVERSION_REFUSED',
          'severity': 'error',
          'name': name,
          'message': error.message,
        });
        continue;
      }
      final refused = mapped.fields
          .where(
            (field) => field['outcome'] == McpFieldOutcome.refused.toJson(),
          )
          .toList();
      if (refused.isNotEmpty) {
        blocks.add(<String, Object?>{
          'code': 'MCP_CONVERSION_UNREPRESENTABLE',
          'severity': 'error',
          'name': name,
          'message':
              'Fields with no target equivalent require an explicit '
              '--omit-field decision before transfer.',
          'fields': refused,
        });
        continue;
      }
      final report = validation.validate(
        harness: targetHarness,
        fields: mapped.proposed,
        scope: targetScope,
        server: name,
      );
      if (!report.valid) {
        blocks.add(<String, Object?>{
          'code': 'TARGET_VALIDATION_FAILED',
          'severity': 'error',
          'name': name,
          'message': 'The target MCP entry failed static validation.',
          'validation': report.toJson(),
        });
        continue;
      }
      final sourceText = readMcpNativeText(fs, candidate.location.path) ?? '';
      final targetText = readMcpNativeText(fs, targetLocation.path) ?? '';
      final sourceDigest = mcpCanonicalDigest(candidate.entry);
      final proposedDigest = mcpCanonicalDigest(mapped.proposed);
      final planId =
          'mcp-transfer-${sha256.convert(utf8.encode(jsonEncode(<String, Object?>{'source': sourceIdentity.storageKey, 'target': targetIdentity.storageKey, 'sourceText': _textDigest(sourceText), 'targetText': _textDigest(targetText), 'sourceEntry': sourceDigest, 'proposed': mapped.proposed, 'fields': mapped.fields, 'credentialRefusals': mapped.credentialRefusals, 'omitFields': request.omitFields.toList()..sort()}))).toString()}';
      final reauthenticationRequired =
          mapped.credentialRefusals.isNotEmpty ||
          _hasCredentialState(candidate.entry);
      final item = _PlannedMcpTransfer(
        name: name,
        planId: planId,
        source: candidate,
        sourceOwnership: ownership,
        target: targetIdentity,
        targetLocation: targetLocation,
        sourceLocation: candidate.location,
        sourceText: sourceText,
        targetText: targetText,
        sourceDigest: sourceDigest,
        proposed: mapped.proposed,
        proposedDigest: proposedDigest,
        fields: mapped.fields,
        credentialRefusals: mapped.credentialRefusals,
        reauthenticationRequired: reauthenticationRequired,
        sameFile: fs.path.equals(candidate.location.path, targetLocation.path),
        managedSource: ownership == McpOwnership.managed,
      );
      planned.add(item);
      diagnostics.addAll(<Map<String, Object?>>[
        const <String, Object?>{
          'code': 'MCP_CONVERSION_CREDENTIAL_POLICY',
          'severity': 'info',
          'message':
              'Credential and OAuth state fields are never copied during '
              'transfer.',
        },
        const <String, Object?>{
          'code': 'MCP_CONVERSION_STATIC_REVIEW_ONLY',
          'severity': 'info',
          'message':
              'Transfer changes configuration only; no server is launched, '
              'connected to, or authenticated, and runtime activation is not '
              'verified.',
        },
        if (item.reauthenticationRequired)
          <String, Object?>{
            'code': 'REAUTHENTICATION_MAY_BE_REQUIRED',
            'severity': 'warning',
            'message':
                'The target harness may require re-authentication or manual '
                'credential configuration; a configuration transfer is not '
                'authentication.',
          },
        if (sourceScope != targetScope)
          <String, Object?>{
            'code': 'MCP_CONVERSION_SCOPE_CHANGE',
            'severity': 'info',
            'message': 'The target scope differs from the source scope.',
          },
      ]);
    }
    if (blocks.isNotEmpty) {
      return _blocked(command, request, blocks);
    }
    final itemData = <Map<String, Object?>>[
      for (final item in planned) item.toJson(),
    ];
    if (request.dryRun) {
      return TransferReport(
        command: command,
        outcome: 'planned',
        data: _data(request, itemData, null),
        diagnostics: diagnostics,
      );
    }
    final transactions = <String>[];
    final workingTexts = <String, String>{};
    for (final item in planned) {
      workingTexts[item.sourceLocation.path] = item.sourceText;
      workingTexts[item.targetLocation.path] = item.targetText;
    }
    // The batch is all-or-nothing: every item is written and validated
    // before any item commits, and a failure anywhere rolls the already
    // written items back to the exact reviewed bytes. Multi-file writes can
    // never be truly atomic, so the guarantee is honest best-effort: either
    // the command reports every item transferred, or it restores every
    // shared file it touched and only recovery-required evidence remains
    // when the restoration itself fails.
    final preExisting = <String, bool>{
      for (final path in workingTexts.keys)
        path:
            fs.typeSync(path, followLinks: false) ==
            fslib.FileSystemEntityType.file,
    };
    final staged = <_StagedMcpWrite>[];
    try {
      for (final item in planned) {
        _writeItem(item, workingTexts, staged);
      }
      for (final write in staged) {
        _finalizeItem(write);
        transactions.add(write.record.transactionId);
      }
    } on Exception catch (error) {
      if (staged.isEmpty) rethrow;
      if (_rollbackBatch(staged, preExisting)) {
        throw MambaException(
          'The MCP transfer failed and the reviewed shared-file state was '
          'restored; evidence was persisted: $error',
          exitCode: 5,
        );
      }
      throw MambaException(
        'The MCP transfer failed and recovery is required; evidence was '
        'persisted: $error',
        exitCode: 6,
      );
    }
    return TransferReport(
      command: command,
      outcome: 'transferred',
      data: _data(
        request,
        itemData,
        transactions.length == 1 ? transactions.single : transactions,
      ),
      diagnostics: diagnostics,
    );
  }

  McpOwnership _ownership(
    _McpCandidate candidate,
    Map<String, McpRegistrationRecord> records,
  ) {
    final record = candidate.record;
    if (record == null) return McpOwnership.unmanaged;
    if (!candidate.present) return McpOwnership.ownershipUnverified;
    return record.baselineDigest == mcpCanonicalDigest(candidate.entry)
        ? McpOwnership.managed
        : McpOwnership.ownershipUnverified;
  }

  /// Validates one item against the chained batch state, persists the
  /// prepared evidence, writes the shared files, and advances the evidence
  /// to published. The item joins [staged] as soon as its evidence exists,
  /// before any file write, so a failing batch can roll it back.
  void _writeItem(
    _PlannedMcpTransfer item,
    Map<String, String> workingTexts,
    List<_StagedMcpWrite> staged,
  ) {
    // Re-observe every shared file and ownership baseline immediately before
    // the write; external drift invalidates the reviewed plan. Texts already
    // changed by an earlier item in the same reviewed batch are expected.
    final sourceTextNow = readMcpNativeText(fs, item.sourceLocation.path) ?? '';
    final targetTextNow = readMcpNativeText(fs, item.targetLocation.path) ?? '';
    final expectedSource =
        workingTexts[item.sourceLocation.path] ?? item.sourceText;
    final expectedTarget =
        workingTexts[item.targetLocation.path] ?? item.targetText;
    if (_textDigest(sourceTextNow) != _textDigest(expectedSource) ||
        _textDigest(targetTextNow) != _textDigest(expectedTarget)) {
      throw MambaException(
        'The shared MCP configuration changed after review; re-review the '
        'plan. Nothing was written.',
        exitCode: 4,
      );
    }
    final sourceEntries = McpNativeReader(fs).read(item.sourceLocation);
    if (!sourceEntries.containsKey(item.name) ||
        mcpCanonicalDigest(sourceEntries[item.name]!) != item.sourceDigest) {
      throw MambaException(
        'The source MCP entry changed after review; nothing was written.',
        exitCode: 4,
      );
    }
    if (McpNativeReader(fs).read(item.targetLocation).containsKey(item.name)) {
      throw MambaException(
        'The target MCP entry appeared after review; nothing was written.',
        exitCode: 4,
      );
    }
    final transactionId =
        'trx_${sha256.convert(utf8.encode('${item.planId}:${DateTime.now().microsecondsSinceEpoch}')).toString().substring(0, 24)}';
    final createdAt = DateTime.now().toUtc().toIso8601String();
    // The edited texts are deterministic and already computable in memory, so
    // the post-write digests are persisted before any write begins. Recovery
    // can then distinguish a pending write from an applied one even when an
    // interruption strands the evidence at the prepared phase.
    final newTexts = _editedTexts(item, workingTexts);
    final payload = <String, Object?>{
      'name': item.name,
      'source': <String, Object?>{
        'identity': item.source.identity.toJson(),
        'location': _locationJson(item.sourceLocation),
        'textDigest': _textDigest(sourceTextNow),
      },
      'target': <String, Object?>{
        'identity': item.target.toJson(),
        'location': _locationJson(item.targetLocation),
        'textDigest': _textDigest(targetTextNow),
      },
      'sourceEntry': item.source.entry,
      'proposedEntry': item.proposed,
      'sourceEntryDigest': item.sourceDigest,
      'proposedEntryDigest': item.proposedDigest,
      'sourceAfterTextDigest': _textDigest(
        newTexts[item.sourceLocation.path] ?? '',
      ),
      'targetAfterTextDigest': _textDigest(
        newTexts[item.targetLocation.path] ?? '',
      ),
      'sameFile': item.sameFile,
      'managedSource': item.managedSource,
      'sourceRecord': item.source.record?.toJson(),
      'reauthenticationRequired': item.reauthenticationRequired,
    };
    final prepared = TransferEvidenceRecord(
      transactionId: transactionId,
      planId: item.planId,
      kind: 'mcp',
      phase: 'prepared',
      createdAt: createdAt,
      payload: payload,
    );
    evidence.write(prepared);
    final write = _StagedMcpWrite(
      item: item,
      record: prepared,
      previousTexts: <String, String>{
        for (final path in newTexts.keys) path: workingTexts[path] ?? '',
      },
      newTexts: newTexts,
    );
    staged.add(write);
    for (final entry in newTexts.entries) {
      fs.directory(fs.path.dirname(entry.key)).createSync(recursive: true);
      fs.file(entry.key).writeAsStringSync(entry.value);
      workingTexts[entry.key] = entry.value;
    }
    write.record = TransferEvidenceRecord(
      transactionId: transactionId,
      planId: item.planId,
      kind: 'mcp',
      phase: 'published',
      createdAt: createdAt,
      payload: payload,
    );
    evidence.write(write.record);
  }

  /// Commits one fully written item: managed ownership evidence moves and
  /// the durable record reaches its terminal committed phase.
  void _finalizeItem(_StagedMcpWrite write) {
    _updateLedger(write.item);
    write.record = TransferEvidenceRecord(
      transactionId: write.record.transactionId,
      planId: write.record.planId,
      kind: 'mcp',
      phase: 'committed',
      createdAt: write.record.createdAt,
      payload: write.record.payload,
    );
    evidence.write(write.record);
  }

  /// Rolls a failed batch back to the exact reviewed bytes in reverse write
  /// order. Entry-level inverse edits are not byte-for-byte reversible, so
  /// each item's pre-write chained text is restored from memory before its
  /// evidence rollback runs; the rollback then validates byte-for-byte,
  /// mutates nothing, reverses managed ownership, and reaches the terminal
  /// rolled-back phase. A file matching no digest the batch itself produced
  /// drifted externally and is never clobbered; its items require recovery.
  bool _rollbackBatch(
    List<_StagedMcpWrite> staged,
    Map<String, bool> preExisting,
  ) {
    final known = <String, Set<String>>{};
    for (final write in staged) {
      for (final entry in write.newTexts.entries) {
        (known[entry.key] ??= <String>{})
          ..add(_textDigest(write.previousTexts[entry.key] ?? ''))
          ..add(_textDigest(entry.value));
      }
    }
    var restored = true;
    for (final write in staged.reversed) {
      try {
        for (final entry in write.previousTexts.entries) {
          final path = entry.key;
          final current = readMcpNativeText(fs, path) ?? '';
          if (!(known[path] ?? const <String>{}).contains(
            _textDigest(current),
          )) {
            throw MambaException(
              'The shared MCP file changed during the transfer; rollback '
              'refuses to clobber it: $path',
              exitCode: 6,
            );
          }
        }
        for (final entry in write.previousTexts.entries) {
          final path = entry.key;
          if (entry.value.isEmpty && preExisting[path] == false) {
            if (fs.typeSync(path, followLinks: false) ==
                fslib.FileSystemEntityType.file) {
              fs.file(path).deleteSync();
            }
          } else {
            fs.directory(fs.path.dirname(path)).createSync(recursive: true);
            fs.file(path).writeAsStringSync(entry.value);
          }
        }
        rollbackEvidence(write.record);
      } on Exception catch (error) {
        restored = false;
        try {
          evidence.write(
            TransferEvidenceRecord(
              transactionId: write.record.transactionId,
              planId: write.record.planId,
              kind: 'mcp',
              phase: 'recovery-required',
              createdAt: write.record.createdAt,
              payload: write.record.payload,
              error: error.toString(),
            ),
          );
        } on Exception {
          // The evidence store itself is unavailable; the original batch
          // failure already carries everything there is to report.
        }
      }
    }
    return restored;
  }

  void _updateLedger(_PlannedMcpTransfer item) {
    if (!item.managedSource) return;
    final context = McpNativeResolver.resolveLifecycleContext(
      fs,
      environment: options.environment,
      cwd: options.cwd,
      projectRoot: options.projectRoot,
      home: options.home,
      claudeConfigDir: options.claudeConfigDir,
      codexHome: options.codexHome,
      piAgentDir: options.piAgentDir,
      geminiDir: options.geminiDir,
      stateDir: options.stateDir,
    );
    final ledger = McpOwnershipLedger(
      fs: fs,
      stateRoot: context.stateRoot(LifecycleScope.user),
    );
    ledger.remove(item.source.identity.storageKey);
    ledger.upsert(
      McpRegistrationRecord(
        identity: item.target,
        baselineDigest: item.proposedDigest,
      ),
    );
  }

  Map<String, String> _editedTexts(
    _PlannedMcpTransfer item,
    Map<String, String> workingTexts,
  ) {
    const editor = McpNativeEditor();
    if (item.sameFile) {
      final path = item.sourceLocation.path;
      var text = workingTexts[path] ?? item.sourceText;
      text = editor.apply(
        format: item.sourceLocation.format,
        name: item.name,
        text: text,
        mutation: const McpRemoveEntry(),
        section: item.sourceLocation.section,
        projectKey: item.sourceLocation.projectKey,
      );
      text = editor.apply(
        format: item.targetLocation.format,
        name: item.name,
        text: text,
        mutation: McpInsertEntry(item.proposed),
        section: item.targetLocation.section,
        projectKey: item.targetLocation.projectKey,
      );
      return <String, String>{path: text};
    }
    final targetText = editor.apply(
      format: item.targetLocation.format,
      name: item.name,
      text: workingTexts[item.targetLocation.path] ?? item.targetText,
      mutation: McpInsertEntry(item.proposed),
      section: item.targetLocation.section,
      projectKey: item.targetLocation.projectKey,
    );
    final sourceText = editor.apply(
      format: item.sourceLocation.format,
      name: item.name,
      text: workingTexts[item.sourceLocation.path] ?? item.sourceText,
      mutation: const McpRemoveEntry(),
      section: item.sourceLocation.section,
      projectKey: item.sourceLocation.projectKey,
    );
    return <String, String>{
      item.targetLocation.path: targetText,
      item.sourceLocation.path: sourceText,
    };
  }

  /// Verifies each shared file against the durable digests and reports which
  /// writes already reached disk. A file is fresh when its digest matches
  /// either the reviewed pre-write digest (the write is still pending) or
  /// the post-write digest persisted before the write began; anything else is
  /// genuine external drift and refuses as stale evidence.
  ({bool sourceWritten, bool targetWritten}) _requireFreshSharedFiles(
    TransferEvidenceRecord record,
    Map<String, Object?> source,
    Map<String, Object?> target,
    String sourceText,
    String targetText,
  ) {
    final payload = record.payload;
    return (
      sourceWritten: _sharedFileWritten(
        text: sourceText,
        preDigest: source['textDigest'],
        afterDigest: payload['sourceAfterTextDigest'],
        label: 'source',
      ),
      targetWritten: _sharedFileWritten(
        text: targetText,
        preDigest: target['textDigest'],
        afterDigest: payload['targetAfterTextDigest'],
        label: 'target',
      ),
    );
  }

  bool _sharedFileWritten({
    required String text,
    required Object? preDigest,
    required Object? afterDigest,
    required String label,
  }) {
    final digest = _textDigest(text);
    if (afterDigest is String && digest == afterDigest) return true;
    if (digest == preDigest) return false;
    throw MambaException(
      'The shared MCP $label file changed since the reviewed plan; '
      'recovery refuses stale evidence.',
      exitCode: 6,
    );
  }

  /// Builds a fresh read-only rollback plan and refuses stale evidence.
  Map<String, Object?> previewRollback(TransferEvidenceRecord record) {
    _validateRollback(record);
    return <String, Object?>{
      'transactionId': record.transactionId,
      'kind': record.kind,
      'action': 'rollback',
      'phase': record.phase,
      'apply': false,
      'source': _redactedIdentity(record.payload['source']),
      'target': _redactedIdentity(record.payload['target']),
      'name': record.payload['name'],
    };
  }

  /// Builds a fresh read-only completion plan and refuses stale evidence.
  Map<String, Object?> previewComplete(TransferEvidenceRecord record) {
    _validateComplete(record);
    return <String, Object?>{
      'transactionId': record.transactionId,
      'kind': record.kind,
      'action': 'complete',
      'phase': record.phase,
      'apply': false,
      'source': _redactedIdentity(record.payload['source']),
      'target': _redactedIdentity(record.payload['target']),
      'name': record.payload['name'],
    };
  }

  _RollbackState _validateRollback(TransferEvidenceRecord record) {
    final payload = record.payload;
    final source = Map<String, Object?>.from(payload['source']! as Map);
    final target = Map<String, Object?>.from(payload['target']! as Map);
    final sourceLocation = _locationFromJson(
      Map<String, Object?>.from(source['location']! as Map),
    );
    final targetLocation = _locationFromJson(
      Map<String, Object?>.from(target['location']! as Map),
    );
    final name = payload['name']! as String;
    final sourceEntry = Map<String, Object?>.from(
      payload['sourceEntry']! as Map,
    );
    final sourceDigest = payload['sourceEntryDigest']! as String;
    final proposedDigest = payload['proposedEntryDigest']! as String;
    final sameFile = payload['sameFile'] == true;
    final sourceText = readMcpNativeText(fs, sourceLocation.path) ?? '';
    final targetText = sameFile
        ? sourceText
        : (readMcpNativeText(fs, targetLocation.path) ?? '');
    final sourceEntries = McpNativeReader(fs).read(sourceLocation);
    final targetEntries = McpNativeReader(fs).read(targetLocation);
    _requireFreshSharedFiles(record, source, target, sourceText, targetText);
    if (targetEntries.containsKey(name) &&
        mcpCanonicalDigest(targetEntries[name]!) != proposedDigest) {
      throw MambaException(
        'The published MCP target changed; rollback refuses to overwrite it.',
        exitCode: 6,
      );
    }
    if (sourceEntries.containsKey(name) &&
        mcpCanonicalDigest(sourceEntries[name]!) != sourceDigest) {
      throw MambaException(
        'The retired MCP source changed; rollback refuses to overwrite it.',
        exitCode: 6,
      );
    }
    return _RollbackState(
      sourceLocation: sourceLocation,
      targetLocation: targetLocation,
      name: name,
      sourceEntry: sourceEntry,
      sourceText: sourceText,
      targetText: targetText,
      sourceEntries: sourceEntries,
      targetEntries: targetEntries,
    );
  }

  _CompleteState _validateComplete(TransferEvidenceRecord record) {
    final payload = record.payload;
    final source = Map<String, Object?>.from(payload['source']! as Map);
    final target = Map<String, Object?>.from(payload['target']! as Map);
    final sourceLocation = _locationFromJson(
      Map<String, Object?>.from(source['location']! as Map),
    );
    final targetLocation = _locationFromJson(
      Map<String, Object?>.from(target['location']! as Map),
    );
    final name = payload['name']! as String;
    final proposedDigest = payload['proposedEntryDigest']! as String;
    if (const <String>{'committed', 'rolled-back'}.contains(record.phase)) {
      throw MambaException(
        'Transfer transaction ${record.transactionId} is already terminal.',
        exitCode: 4,
      );
    }
    final sameFile = payload['sameFile'] == true;
    final sourceText = readMcpNativeText(fs, sourceLocation.path) ?? '';
    final targetText = sameFile
        ? sourceText
        : (readMcpNativeText(fs, targetLocation.path) ?? '');
    // The whole-file digests determine the exact content of every shared
    // file, so a file still matching its pre-write digest simply has a
    // pending write that completion finishes; a file already matching its
    // post-write digest is done.
    final states = _requireFreshSharedFiles(
      record,
      source,
      target,
      sourceText,
      targetText,
    );
    return _CompleteState(
      sourceLocation: sourceLocation,
      targetLocation: targetLocation,
      name: name,
      proposedDigest: proposedDigest,
      proposedEntry: Map<String, Object?>.from(
        payload['proposedEntry']! as Map,
      ),
      targetIdentity: McpRegistrationIdentity.fromJson(
        Map<String, Object?>.from(target['identity']! as Map),
      ),
      sameFile: sameFile,
      sourceText: sourceText,
      targetText: targetText,
      sourceWritten: states.sourceWritten,
      targetWritten: states.targetWritten,
      sourceAfterTextDigest: payload['sourceAfterTextDigest'] as String?,
      targetAfterTextDigest: payload['targetAfterTextDigest'] as String?,
    );
  }

  /// Rolls back one MCP transfer from durable evidence using entry-only edits
  /// after fresh-state verification.
  TransferEvidenceRecord rollbackEvidence(TransferEvidenceRecord record) {
    final checked = _validateRollback(record);
    final payload = record.payload;
    final sourceLocation = checked.sourceLocation;
    final targetLocation = checked.targetLocation;
    final name = checked.name;
    final sourceEntry = checked.sourceEntry;
    final sameFile = payload['sameFile'] == true;
    final sourceText = checked.sourceText;
    final targetText = checked.targetText;
    final sourceEntries = checked.sourceEntries;
    final targetEntries = checked.targetEntries;
    final source = Map<String, Object?>.from(payload['source']! as Map);
    final target = Map<String, Object?>.from(payload['target']! as Map);
    final sourceDigest = payload['sourceEntryDigest']! as String;
    const editor = McpNativeEditor();
    if (sameFile) {
      var text = targetText;
      if (targetEntries.containsKey(name)) {
        text = editor.apply(
          format: targetLocation.format,
          name: name,
          text: text,
          mutation: const McpRemoveEntry(),
          section: targetLocation.section,
          projectKey: targetLocation.projectKey,
        );
      }
      if (!sourceEntries.containsKey(name)) {
        text = editor.apply(
          format: sourceLocation.format,
          name: name,
          text: text,
          mutation: McpInsertEntry(sourceEntry),
          section: sourceLocation.section,
          projectKey: sourceLocation.projectKey,
        );
      }
      fs.file(sourceLocation.path).writeAsStringSync(text);
    } else {
      if (targetEntries.containsKey(name)) {
        final text = editor.apply(
          format: targetLocation.format,
          name: name,
          text: targetText,
          mutation: const McpRemoveEntry(),
          section: targetLocation.section,
          projectKey: targetLocation.projectKey,
        );
        fs.file(targetLocation.path).writeAsStringSync(text);
      }
      if (!sourceEntries.containsKey(name)) {
        final text = editor.apply(
          format: sourceLocation.format,
          name: name,
          text: sourceText,
          mutation: McpInsertEntry(sourceEntry),
          section: sourceLocation.section,
          projectKey: sourceLocation.projectKey,
        );
        fs.file(sourceLocation.path).writeAsStringSync(text);
      }
    }
    if (payload['managedSource'] == true) {
      final context = McpNativeResolver.resolveLifecycleContext(
        fs,
        environment: options.environment,
        cwd: options.cwd,
        projectRoot: options.projectRoot,
        home: options.home,
        claudeConfigDir: options.claudeConfigDir,
        codexHome: options.codexHome,
        piAgentDir: options.piAgentDir,
        geminiDir: options.geminiDir,
        stateDir: options.stateDir,
      );
      final ledger = McpOwnershipLedger(
        fs: fs,
        stateRoot: context.stateRoot(LifecycleScope.user),
      );
      final sourceIdentity = McpRegistrationIdentity.fromJson(
        Map<String, Object?>.from(source['identity']! as Map),
      );
      final targetIdentity = McpRegistrationIdentity.fromJson(
        Map<String, Object?>.from(target['identity']! as Map),
      );
      ledger.remove(targetIdentity.storageKey);
      final sourceRecord = payload['sourceRecord'];
      if (sourceRecord is Map) {
        ledger.upsert(
          McpRegistrationRecord.fromJson(
            Map<String, Object?>.from(sourceRecord),
          ),
        );
      } else {
        ledger.upsert(
          McpRegistrationRecord(
            identity: sourceIdentity,
            baselineDigest: sourceDigest,
          ),
        );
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
    evidence.write(rolledBack);
    return rolledBack;
  }

  /// Completes one published or interrupted MCP transfer after fresh-state
  /// verification. Files still matching their pre-write digest have their
  /// pending edit applied; files already matching their post-write digest
  /// are done.
  TransferEvidenceRecord completeEvidence(TransferEvidenceRecord record) {
    final checked = _validateComplete(record);
    final payload = record.payload;
    final proposedDigest = checked.proposedDigest;
    const editor = McpNativeEditor();
    final writes = <String, String>{};
    if (checked.sameFile) {
      if (!checked.sourceWritten) {
        var text = checked.sourceText;
        text = editor.apply(
          format: checked.sourceLocation.format,
          name: checked.name,
          text: text,
          mutation: const McpRemoveEntry(),
          section: checked.sourceLocation.section,
          projectKey: checked.sourceLocation.projectKey,
        );
        text = editor.apply(
          format: checked.targetLocation.format,
          name: checked.name,
          text: text,
          mutation: McpInsertEntry(checked.proposedEntry),
          section: checked.targetLocation.section,
          projectKey: checked.targetLocation.projectKey,
        );
        _verifyCompletedText(
          text,
          checked.sourceAfterTextDigest,
          checked.sourceLocation.path,
        );
        writes[checked.sourceLocation.path] = text;
      }
    } else {
      if (!checked.targetWritten) {
        final text = editor.apply(
          format: checked.targetLocation.format,
          name: checked.name,
          text: checked.targetText,
          mutation: McpInsertEntry(checked.proposedEntry),
          section: checked.targetLocation.section,
          projectKey: checked.targetLocation.projectKey,
        );
        _verifyCompletedText(
          text,
          checked.targetAfterTextDigest,
          checked.targetLocation.path,
        );
        writes[checked.targetLocation.path] = text;
      }
      if (!checked.sourceWritten) {
        final text = editor.apply(
          format: checked.sourceLocation.format,
          name: checked.name,
          text: checked.sourceText,
          mutation: const McpRemoveEntry(),
          section: checked.sourceLocation.section,
          projectKey: checked.sourceLocation.projectKey,
        );
        _verifyCompletedText(
          text,
          checked.sourceAfterTextDigest,
          checked.sourceLocation.path,
        );
        writes[checked.sourceLocation.path] = text;
      }
    }
    for (final entry in writes.entries) {
      fs.directory(fs.path.dirname(entry.key)).createSync(recursive: true);
      fs.file(entry.key).writeAsStringSync(entry.value);
    }
    if (payload['managedSource'] == true) {
      final context = McpNativeResolver.resolveLifecycleContext(
        fs,
        environment: options.environment,
        cwd: options.cwd,
        projectRoot: options.projectRoot,
        home: options.home,
        claudeConfigDir: options.claudeConfigDir,
        codexHome: options.codexHome,
        piAgentDir: options.piAgentDir,
        geminiDir: options.geminiDir,
        stateDir: options.stateDir,
      );
      final ledger = McpOwnershipLedger(
        fs: fs,
        stateRoot: context.stateRoot(LifecycleScope.user),
      );
      ledger.upsert(
        McpRegistrationRecord(
          identity: checked.targetIdentity,
          baselineDigest: proposedDigest,
        ),
      );
    }
    final completed = TransferEvidenceRecord(
      transactionId: record.transactionId,
      planId: record.planId,
      kind: record.kind,
      phase: 'committed',
      createdAt: record.createdAt,
      payload: payload,
    );
    evidence.write(completed);
    return completed;
  }

  Map<String, Object?> _data(
    TransferRequest request,
    List<Map<String, Object?>> items,
    Object? transactionId,
  ) => <String, Object?>{
    'kind': 'mcp',
    'targetKind': 'mcp',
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
    'items': items,
    if (transactionId != null) 'transactionId': transactionId,
    'runtimeEquivalence': 'notVerified',
    'compatibility': <String, Object?>{
      'basis': 'latest-documentation-targeted',
      'targetBaseline': TransferProfileCatalog.profileFor(request.to)
          .documentationBaseline,
    },
  };

  TransferReport _blocked(
    String command,
    TransferRequest request,
    List<Map<String, Object?>> blocks,
  ) => TransferReport(
    command: command,
    outcome: 'blocked',
    data: <String, Object?>{
      'kind': 'mcp',
      'targetKind': 'mcp',
      'dryRun': request.dryRun,
      'names': request.names,
      'blocks': blocks,
    },
    diagnostics: blocks,
  );
}

final class _McpCandidate {
  const _McpCandidate({
    required this.location,
    required this.identity,
    required this.entry,
    required this.record,
    required this.present,
  });

  final McpNativeLocation location;
  final McpRegistrationIdentity identity;
  final Map<String, Object?> entry;
  final McpRegistrationRecord? record;
  final bool present;
}

/// One batch item whose evidence exists and whose shared-file writes are
/// either pending, partial, or complete. [previousTexts] holds the exact
/// chained pre-write bytes of every touched file so a batch rollback can
/// restore them byte-for-byte.
final class _StagedMcpWrite {
  _StagedMcpWrite({
    required this.item,
    required this.record,
    required this.previousTexts,
    required this.newTexts,
  });

  final _PlannedMcpTransfer item;
  TransferEvidenceRecord record;
  final Map<String, String> previousTexts;
  final Map<String, String> newTexts;
}

final class _PlannedMcpTransfer {
  const _PlannedMcpTransfer({
    required this.name,
    required this.planId,
    required this.source,
    required this.sourceOwnership,
    required this.target,
    required this.targetLocation,
    required this.sourceLocation,
    required this.sourceText,
    required this.targetText,
    required this.sourceDigest,
    required this.proposed,
    required this.proposedDigest,
    required this.fields,
    required this.credentialRefusals,
    required this.reauthenticationRequired,
    required this.sameFile,
    required this.managedSource,
  });

  final String name;
  final String planId;
  final _McpCandidate source;
  final McpOwnership sourceOwnership;
  final McpRegistrationIdentity target;
  final McpNativeLocation targetLocation;
  final McpNativeLocation sourceLocation;
  final String sourceText;
  final String targetText;
  final String sourceDigest;
  final Map<String, Object?> proposed;
  final String proposedDigest;
  final List<Map<String, Object?>> fields;
  final List<Map<String, Object?>> credentialRefusals;
  final bool reauthenticationRequired;
  final bool sameFile;
  final bool managedSource;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'planId': planId,
    'sourceHarness': source.identity.harness.wireName,
    'sourceScope': source.identity.scope.wireName,
    'sourceLocation': source.identity.location,
    'sourceOwnership': sourceOwnership.wireName,
    'targetHarness': target.harness.wireName,
    'targetScope': target.scope.wireName,
    'targetLocation': target.location,
    'fields': fields,
    'credentialRefusals': credentialRefusals,
    'reauthenticationRequired': reauthenticationRequired,
    'proposedEntry': McpRedaction.redactMap(proposed),
    'runtimeEquivalence': 'notVerified',
  };
}

Map<String, Object?> _locationJson(McpNativeLocation location) =>
    <String, Object?>{
      'harness': location.harness.wireName,
      'scope': location.scope.wireName,
      'path': location.path,
      'format': location.format.name,
      'section': location.section.name,
      if (location.projectKey != null) 'projectKey': location.projectKey,
    };

McpNativeLocation _locationFromJson(Map<String, Object?> json) =>
    McpNativeLocation(
      harness: McpHarness.fromWire(json['harness']! as String),
      scope: McpScope.fromWire(json['scope']! as String),
      path: json['path']! as String,
      format: McpNativeFormat.values.byName(json['format']! as String),
      section: McpNativeSection.values.byName(json['section']! as String),
      projectKey: json['projectKey'] as String?,
    );

String _textDigest(String text) => sha256.convert(utf8.encode(text)).toString();

/// The completed edit is deterministic, so it must reproduce the post-write
/// digest persisted before the original write began; a mismatch means the
/// evidence and the editor disagree and completion refuses before writing.
void _verifyCompletedText(String text, String? afterDigest, String path) {
  if (afterDigest != null && _textDigest(text) != afterDigest) {
    throw MambaException(
      'The completed MCP edit does not match the reviewed outcome; '
      'completion refuses: $path',
      exitCode: 6,
    );
  }
}

bool _hasCredentialState(Map<String, Object?> entry) {
  for (final key in entry.keys) {
    if (mcpCredentialPolicyFields.contains(key)) return true;
  }
  for (final mapKey in const <String>['env', 'headers', 'http_headers']) {
    final value = entry[mapKey];
    if (value is Map) {
      for (final item in value.values) {
        if (item is String && !McpRedaction.isReference(item)) return true;
      }
    }
  }
  return false;
}

Map<String, Object?> _redactedIdentity(Object? value) {
  if (value is! Map) return const <String, Object?>{};
  final map = Map<String, Object?>.from(value);
  final location = map['location'];
  if (location is Map) {
    map['location'] = <String, Object?>{
      'path': location['path'],
      'section': location['section'],
    };
  }
  return map;
}

final class _RollbackState {
  const _RollbackState({
    required this.sourceLocation,
    required this.targetLocation,
    required this.name,
    required this.sourceEntry,
    required this.sourceText,
    required this.targetText,
    required this.sourceEntries,
    required this.targetEntries,
  });

  final McpNativeLocation sourceLocation;
  final McpNativeLocation targetLocation;
  final String name;
  final Map<String, Object?> sourceEntry;
  final String sourceText;
  final String targetText;
  final Map<String, Map<String, Object?>> sourceEntries;
  final Map<String, Map<String, Object?>> targetEntries;
}

final class _CompleteState {
  const _CompleteState({
    required this.sourceLocation,
    required this.targetLocation,
    required this.name,
    required this.proposedDigest,
    required this.proposedEntry,
    required this.targetIdentity,
    required this.sameFile,
    required this.sourceText,
    required this.targetText,
    required this.sourceWritten,
    required this.targetWritten,
    required this.sourceAfterTextDigest,
    required this.targetAfterTextDigest,
  });

  final McpNativeLocation sourceLocation;
  final McpNativeLocation targetLocation;
  final String name;
  final String proposedDigest;
  final Map<String, Object?> proposedEntry;
  final McpRegistrationIdentity targetIdentity;
  final bool sameFile;
  final String sourceText;
  final String targetText;
  final bool sourceWritten;
  final bool targetWritten;
  final String? sourceAfterTextDigest;
  final String? targetAfterTextDigest;
}
