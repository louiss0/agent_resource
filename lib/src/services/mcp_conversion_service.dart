import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:logsmith/logsmith.dart';
import 'package:mamba/mamba.dart';

import '../diagnostics/app_diagnostics.dart';

import '../conversion/conversion_evidence.dart' show ConversionIdentity;
import '../harness/harness_catalog.dart';
import '../mcp/mcp_conversion_account.dart';
import '../mcp/mcp_conversion_lineage.dart';
import '../mcp/mcp_envelope.dart';
import '../mcp/mcp_native.dart';
import '../mcp/mcp_native_editor.dart';
import '../mcp/mcp_ownership_ledger.dart';
import '../mcp/mcp_types.dart';
import 'lifecycle_state_service.dart';
import 'mcp_diagnostics.dart';
import 'mcp_validation_service.dart';

/// One named MCP registration conversion request. Selection is by name plus
/// an explicit source harness and scope; occurrences and paths are never
/// selectors. The target harness is explicit and the target scope defaults to
/// the preserved source scope.
final class McpConversionRequest {
  McpConversionRequest({
    required this.environment,
    required this.harness,
    required this.scope,
    required this.name,
    required this.targetHarness,
    this.targetScope,
    this.omitFields = const <String>[],
    this.dryRun = false,
    this.apply = false,
    this.yes = false,
    this.interactive = false,
    this.planId,
    this.cwd,
    this.projectRoot,
    this.home,
    this.claudeConfigDir,
    this.codexHome,
    this.piAgentDir,
    this.geminiDir,
    this.stateDir,
    LifecycleRootOverrides? roots,
  }) : roots =
           roots ??
           LifecycleRootOverrides(
             cwd: cwd,
             projectRoot: projectRoot,
             home: home,
             claudeConfigDir: claudeConfigDir,
             codexHome: codexHome,
             piAgentDir: piAgentDir,
             geminiDir: geminiDir,
             stateDir: stateDir,
           );

  final Map<String, String> environment;
  final McpHarness harness;
  final McpScope scope;
  final String name;
  final McpHarness targetHarness;
  final McpScope? targetScope;

  /// Field paths explicitly reviewed as safe to omit. A fresh plan identity
  /// is derived from this set; changing an omission invalidates the plan.
  final List<String> omitFields;

  final bool dryRun;
  final bool apply;
  final bool yes;
  final bool interactive;
  final String? planId;

  final String? cwd;
  final String? projectRoot;
  final String? home;
  final String? claudeConfigDir;
  final String? codexHome;
  final String? piAgentDir;
  final String? geminiDir;
  final String? stateDir;

  /// The same overrides as one value for services that thread them onward.
  final LifecycleRootOverrides roots;
}

/// The injectable, scriptable review seam. Production prints the complete
/// redacted plan and asks for confirmation; tests inject a scripted answer.
typedef McpConversionApproval = Future<bool> Function(
  String completePlanPreview,
);

final class _Prepared {
  const _Prepared(
    this.request,
    this.source,
    this.target,
    this.scope,
    this.transport,
    this.proposed,
    this.fields,
    this.credentialRefusals,
    this.diagnostics,
    this.planId,
    this.lineage,
    this.planEnvelope,
    this.sourceText,
  );

  final McpConversionRequest request;
  final McpRegistrationIdentity source;
  final McpRegistrationIdentity target;
  final McpScope scope;
  final McpTransport transport;
  final Map<String, Object?> proposed;
  final List<Map<String, Object?>> fields;
  final List<Map<String, Object?>> credentialRefusals;
  final List<McpConversionDiagnostic> diagnostics;
  final String planId;
  final McpConversionLineageRecord lineage;
  final McpEnvelope planEnvelope;
  final String sourceText;
}

/// Reviewed MCP conversion across all six ordered directions (stories
/// 26-32, 44). Transport and scope are preserved; unrepresentable fields are
/// refused by default; credential material is never copied; the source entry
/// stays managed and byte-for-byte unchanged. Every write is an entry-only
/// patch after a fresh reviewed plan identity and shared per-harness Zema
/// validation. Nothing here launches, connects to, or authenticates a server.
interface class McpConversionService {
  McpConversionService({
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    McpValidationService? validation,
    this.approve,
    AppDiagnostics? log,
  }) : fs = fileSystem,
       validation =
           validation ?? McpValidationService(fileSystem: fileSystem, log: log),
       _log = mcpDiagnostics(log);

  final fslib.FileSystem fs;
  final McpValidationService validation;
  final McpConversionApproval? approve;
  final AppDiagnostics _log;

  static const McpNativeResolver _resolver = McpNativeResolver();

  /// Read-only reviewed plan. Throws a value-free refusal diagnostic when a
  /// field cannot be represented and no explicit omission was reviewed.
  McpEnvelope plan(McpConversionRequest request) {
    _log.info(
      'MCP conversion plan requested',
      attrs: {'event': 'mcp.conversion.started', ..._attrs(request)},
    );
    try {
      return _prepare(request).planEnvelope;
    } on Object catch (error) {
      _conversionFailure(request, error);
      rethrow;
    }
  }

  Map<String, Object?> _attrs(McpConversionRequest request) =>
      mcpDiagnosticAttrs(
          harness: request.harness,
          scope: request.scope,
          server: request.name,
          operation: 'convert',
          planId: request.planId,
        )
        ..['target_harness'] = request.targetHarness.wireName
        ..['target_scope'] = (request.targetScope ?? request.scope).wireName;

  void _conversionFailure(McpConversionRequest request, Object error) {
    final refused = error is MambaException;
    final record = refused ? _log.warning : _log.failure;
    record(
      'MCP conversion ${refused ? 'refused' : 'failed'}',
      attrs: {
        'event': refused ? 'mcp.conversion.refused' : 'mcp.conversion.failed',
        ..._attrs(request),
        'failure_category': mcpFailureCategory(error),
      },
    );
  }

  /// Dry-run returns the plan. Apply requires a reviewed plan identity in
  /// unattended mode, or an interactive review followed by a fresh plan.
  Future<McpEnvelope> execute(McpConversionRequest request) async {
    final started = Stopwatch()..start();
    final attrs = _attrs(request);
    _log.info(
      'MCP conversion started',
      attrs: {
        'event': 'mcp.conversion.started',
        ...attrs,
        'dry_run': request.dryRun || !request.apply,
      },
    );
    try {
      final result = await _execute(request, attrs, started);
      _log.success(
        'MCP conversion completed',
        attrs: {
          'event': request.apply && !request.dryRun
              ? 'mcp.conversion.committed'
              : 'mcp.conversion.plan_disclosed',
          ...attrs,
          'plan_id': result.data['planId'],
          'transport': result.data['transport'],
          'outcome': request.apply && !request.dryRun ? 'converted' : 'planned',
          'duration_ms': started.elapsedMilliseconds,
        },
      );
      return result;
    } on Object catch (error) {
      _conversionFailure(request, error);
      rethrow;
    }
  }

  Future<McpEnvelope> _execute(
    McpConversionRequest request,
    Map<String, Object?> attrs,
    Stopwatch started,
  ) async {
    final first = _prepare(request);
    if (request.dryRun || !request.apply) return first.planEnvelope;

    if (request.planId != null && request.planId != first.planId) {
      throw MambaException(
        'Stale or mismatched --plan-id: the source entry, shared file, target '
        'or decisions changed since the plan was reviewed. Nothing was '
        'written.',
        exitCode: 4,
      );
    }

    final interactive = !request.yes || request.interactive;
    if (interactive) {
      final review = approve;
      final approved =
          review != null && await review(first.planEnvelope.renderText());
      _log.info(
        'MCP conversion approval decided',
        attrs: {
          'event': 'mcp.conversion.approval_decided',
          ...attrs,
          'plan_id': first.planId,
          'transport': first.transport.wireName,
          'approved': approved,
        },
      );
      if (!approved) {
        throw MambaException(
          'Operation cancelled; everything is unchanged.',
          exitCode: 7,
        );
      }
      // Re-derive the plan after review. A source or shared-file change during
      // the review produces a fresh, different identity and is refused.
      final fresh = _prepare(request);
      if (fresh.planId != first.planId) {
        throw MambaException(
          'The native source or shared file changed after review; re-review '
          'the plan. Nothing was written.',
          exitCode: 4,
        );
      }
      return _apply(fresh);
    }

    if (request.planId == null) {
      _log.info(
        'MCP conversion approval decided',
        attrs: {
          'event': 'mcp.conversion.approval_decided',
          ...attrs,
          'plan_id': first.planId,
          'transport': first.transport.wireName,
          'approved': false,
        },
      );
      throw MambaException(
        'Unattended conversion requires a reviewed --plan-id from '
        '--dry-run; no file was written.',
        exitCode: 4,
      );
    }
    _log.info(
      'MCP conversion approval decided',
      attrs: {
        'event': 'mcp.conversion.approval_decided',
        ...attrs,
        'plan_id': first.planId,
        'transport': first.transport.wireName,
        'approved': true,
      },
    );
    return _apply(first);
  }

  LifecycleContext _context(McpConversionRequest request) =>
      McpNativeResolver.resolveLifecycleContext(
        fs,
        environment: request.environment,
        cwd: request.roots.cwd,
        projectRoot: request.roots.projectRoot,
        home: request.roots.home,
        claudeConfigDir: request.roots.claudeConfigDir,
        codexHome: request.roots.codexHome,
        piAgentDir: request.roots.piAgentDir,
        geminiDir: request.roots.geminiDir,
        stateDir: request.roots.stateDir,
      );

  _Prepared _prepare(McpConversionRequest request) {
    final context = _context(request);

    if (request.harness == request.targetHarness) {
      throw MambaException(
        'Conversion requires different source and target harnesses; use '
        'mcp replace to edit a registration in place.',
        exitCode: 2,
      );
    }
    if (!McpNativeResolver.supports(request.harness, request.scope)) {
      throw MambaException(
        'The ${request.harness.wireName} harness has no '
        '${request.scope.wireName} MCP scope.',
        exitCode: 2,
      );
    }
    final scope = request.targetScope ?? request.scope;
    if (!McpNativeResolver.supports(request.targetHarness, scope)) {
      throw MambaException(
        'The ${request.targetHarness.wireName} harness has no '
        '${scope.wireName} MCP scope; changing scope is a separate reviewed '
        '--target-scope decision.',
        exitCode: 2,
      );
    }
    final sourceSpec = HarnessCatalog.instance.mcpSpec(request.harness);
    final targetSpec = HarnessCatalog.instance.mcpSpec(request.targetHarness);
    if (targetSpec.inspectOnlyScopes.contains(scope)) {
      throw MambaException(
        targetSpec.inspectOnlyDiagnostic ??
            'The target MCP scope is inspect-only.',
        exitCode: 2,
      );
    }

    final sourceLocation = _oneLocation(
      context,
      request.harness,
      request.scope,
    );
    final targetLocation = _oneLocation(context, request.targetHarness, scope);
    final sourceText = readMcpNativeText(fs, sourceLocation.path) ?? '';
    final targetText = readMcpNativeText(fs, targetLocation.path) ?? '';
    final sourceEntry = McpNativeReader(fs).read(sourceLocation)[request.name];
    if (sourceEntry == null) {
      throw MambaException(
        'No MCP registration was found for the selected harness, scope, '
        'and name.',
        exitCode: 2,
      );
    }
    if (McpNativeReader(fs).read(targetLocation).containsKey(request.name)) {
      throw MambaException(
        'An MCP registration named ${request.name} already exists at the '
        'target harness and scope. Reviewed replacement is required; nothing '
        'was written.',
        exitCode: 4,
      );
    }

    final source = McpRegistrationIdentity(
      harness: request.harness,
      scope: request.scope,
      location: sourceLocation.path,
      name: request.name,
    );
    final target = McpRegistrationIdentity(
      harness: request.targetHarness,
      scope: scope,
      location: targetLocation.path,
      name: request.name,
    );
    final ledger = McpOwnershipLedger(
      fs: fs,
      stateRoot: context.stateRoot(LifecycleScope.user),
    );
    final records = ledger.read();
    final sourceRecord = records[source.storageKey];
    if (sourceRecord == null) {
      throw MambaException(
        'The source MCP registration is not managed; adopt it before '
        'converting so lineage remains attached to an owned entry.',
        exitCode: 2,
      );
    }
    if (sourceRecord.baselineDigest != mcpCanonicalDigest(sourceEntry)) {
      throw MambaException(
        'The managed MCP source drifted externally; re-review the baseline '
        'before conversion.',
        exitCode: 4,
      );
    }

    final transport = sourceSpec.declaredTransport(sourceEntry);
    if (transport == null) {
      throw MambaException(
        'An MCP registration must declare exactly one transport: command '
        '(stdio) or url (http).',
        exitCode: 2,
      );
    }
    final omitted = request.omitFields.toSet();
    final canonical = sourceSpec.importNative(
      McpImportRequest(
        fields: sourceEntry,
        scope: request.scope,
        transport: transport,
        omitFields: omitted,
      ),
    );
    final mapped = targetSpec.exportCanonical(
      McpExportRequest(canonical: canonical, omitFields: omitted),
    );
    final proposed = mapped.proposed;
    final fields = mapped.fields;
    final credentialRefusals = mapped.credentialRefusals;
    final diagnostics = <McpConversionDiagnostic>[
      ...mapped.diagnostics,
      const McpConversionDiagnostic(
        code: 'MCP_CONVERSION_CREDENTIAL_POLICY',
        field: 'credential-policy',
      ),
      const McpConversionDiagnostic(
        code: 'MCP_CONVERSION_STATIC_REVIEW_ONLY',
        field: 'registration',
      ),
      if (scope != request.scope)
        const McpConversionDiagnostic(
          code: 'MCP_CONVERSION_SCOPE_CHANGE',
          field: 'scope',
        ),
    ];
    diagnostics.sort((a, b) {
      final code = a.code.compareTo(b.code);
      return code != 0 ? code : a.field.compareTo(b.field);
    });

    final refusals = fields.where(
      (field) => field['outcome'] == McpFieldOutcome.refused.toJson(),
    );
    final planId =
        'mcp-convert-${mcpCanonicalDigest(<String, Object?>{'source': source.storageKey, 'sourceBytes': _digest(sourceText), 'sourceEntry': mcpCanonicalDigest(sourceEntry), 'sourceBaseline': sourceRecord.baselineDigest, 'target': target.storageKey, 'targetBytes': _digest(targetText), 'transport': transport.wireName, 'scopeChanged': scope != request.scope, 'provenance': canonical.toJson(), 'proposed': proposed, 'fields': fields, 'credentialRefusals': credentialRefusals, 'omitFields': _sorted(request.omitFields)})}';

    final lineage = McpConversionLineageRecord(
      identity: ConversionIdentity(
        lineageId: mcpConversionLineageId(
          source: source,
          target: target,
          planId: planId,
        ),
        convertedFromId: source.storageKey,
      ),
      sourceIdentity: source,
      targetIdentity: target,
      planId: planId,
    );

    final data = <String, Object?>{
      'planId': planId,
      'name': request.name,
      'sourceHarness': request.harness.wireName,
      'sourceScope': request.scope.wireName,
      'sourceLocation': source.location,
      'targetHarness': request.targetHarness.wireName,
      'targetScope': scope.wireName,
      'targetLocation': target.location,
      'transport': transport.wireName,
      'sourcePreserved': true,
      'sourceManaged': true,
      'writes': false,
      'nativeWritten': false,
      'reviewRequired': true,
      'scopeChanged': scope != request.scope,
      'createsFile': targetText.isEmpty,
      'proposedEntry': proposed,
      'provenance': canonical.toJson(),
      'fields': fields,
      'credentialRefusals': credentialRefusals,
      'lineage': lineage.toJson(),
      'validation': <String, Object?>{'valid': true},
      'claim': 'static configuration review only; no server is launched',
    };

    if (refusals.isNotEmpty) {
      _log.warning(
        'MCP conversion compatibility refused',
        attrs: {
          'event': 'mcp.conversion.compatibility_refused',
          ..._attrs(request),
          'transport': transport.wireName,
          'plan_id': planId,
          'outcome': 'unrepresentable',
          'refused_fields': refusals.length,
          'field_account_count': fields.length,
          'credential_refusal_count': credentialRefusals.length,
        },
      );
      throw MambaException(
        McpEnvelope(
          command: 'mcp.convert.plan',
          outcome: 'refused',
          data: data,
          diagnostics: <Map<String, Object?>>[
            for (final diagnostic in diagnostics) diagnostic.toJson(),
          ],
        ).renderText(),
        exitCode: 2,
      );
    }

    final report = validation.validate(
      harness: request.targetHarness,
      fields: proposed,
      scope: scope,
    );
    _log.info(
      'MCP conversion compatibility checked',
      attrs: {
        'event': 'mcp.conversion.compatibility_checked',
        ..._attrs(request),
        'transport': transport.wireName,
        'plan_id': planId,
        'outcome': 'representable',
        'field_account_count': fields.length,
        'credential_refusal_count': credentialRefusals.length,
        'credential_references': mcpHasCredentialReferences(proposed),
      },
    );
    if (!report.valid) {
      throw MambaException(
        'MCP conversion target failed static validation; nothing was '
        'written.\n${report.renderText()}',
        exitCode: 2,
      );
    }
    data['validation'] = <String, Object?>{
      'valid': true,
      'profile': report.profile,
    };

    return _Prepared(
      request,
      source,
      target,
      scope,
      transport,
      proposed,
      fields,
      credentialRefusals,
      diagnostics,
      planId,
      lineage,
      McpEnvelope(
        command: 'mcp.convert.plan',
        outcome: 'planned',
        data: data,
        diagnostics: <Map<String, Object?>>[
          for (final diagnostic in diagnostics) diagnostic.toJson(),
        ],
      ),
      sourceText,
    );
  }

  McpEnvelope _apply(_Prepared prepared) {
    // Final guard: any shared-file or managed-state change after review
    // invalidates the plan before the single entry-only write.
    final again = _prepare(prepared.request);
    if (again.planId != prepared.planId) {
      throw MambaException(
        'The native source or target changed before publication; re-review '
        'the plan. Nothing was written.',
        exitCode: 4,
      );
    }
    final context = _context(prepared.request);
    final stateRoot = context.stateRoot(LifecycleScope.user);
    final location = _oneLocation(
      context,
      prepared.request.targetHarness,
      prepared.scope,
    );
    final newText = const McpNativeEditor().apply(
      format: location.format,
      name: prepared.request.name,
      text: readMcpNativeText(fs, location.path) ?? '',
      mutation: McpInsertEntry(prepared.proposed),
    );
    final targetFile = fs.file(location.path);
    targetFile.parent.createSync(recursive: true);
    targetFile.writeAsStringSync(newText);

    McpOwnershipLedger(fs: fs, stateRoot: stateRoot).upsert(
      McpRegistrationRecord(
        identity: prepared.target,
        baselineDigest: mcpCanonicalDigest(prepared.proposed),
      ),
    );
    McpConversionLineageStore(
      fs: fs,
      stateRoot: stateRoot,
    ).upsert(prepared.lineage);

    final data = Map<String, Object?>.from(prepared.planEnvelope.data)
      ..['writes'] = true
      ..['nativeWritten'] = true
      ..['sourceBytesUnchanged'] =
          readMcpNativeText(fs, prepared.source.location) ==
          prepared.sourceText;
    return McpEnvelope(
      command: 'mcp.convert',
      outcome: 'converted',
      data: data,
      diagnostics: <Map<String, Object?>>[
        for (final diagnostic in prepared.diagnostics) diagnostic.toJson(),
      ],
    );
  }

  McpNativeLocation _oneLocation(
    LifecycleContext context,
    McpHarness harness,
    McpScope scope,
  ) {
    final locations = _resolver.resolve(
      context,
      harness: harness,
      scope: scope,
    );
    if (locations.length != 1) {
      throw MambaException(
        'Could not resolve exactly one native MCP location for the selection.',
        exitCode: 2,
      );
    }
    return locations.single;
  }

  static String _digest(String text) => mcpCanonicalDigest(text);

  static List<String> _sorted(Iterable<String> values) =>
      List<String>.unmodifiable(values.toList()..sort());
}
