import 'package:mamba/mamba.dart';

import '../diagnostics/app_diagnostics.dart';
import '../mcp/mcp_types.dart';

/// Value-free operational metadata shared by the MCP diagnostic seams.
Map<String, Object?> mcpDiagnosticAttrs({
  McpHarness? harness,
  McpScope? scope,
  String? server,
  String? transport,
  String? operation,
  String? planId,
}) => <String, Object?>{
  'harness': ?harness?.wireName,
  'scope': ?scope?.wireName,
  'server': ?server,
  'transport': ?transport,
  'operation': ?operation,
  'plan_id': ?planId,
};

/// Maps existing refusal exit codes to stable, application-owned categories.
/// Exception messages and exception objects never enter the diagnostic stream.
String mcpFailureCategory(Object error) => switch (error) {
  MambaException(:final exitCode) => switch (exitCode) {
    2 => 'invalid_input',
    3 => 'constraint',
    4 => 'ownership',
    6 => 'cleanup_pending',
    7 => 'cancelled',
    _ => 'operational',
  },
  _ => 'operational',
};

/// Reports whether credential-bearing collections contain references. Values
/// are deliberately neither returned nor serialized.
bool mcpHasCredentialReferences(Map<String, Object?> fields) {
  bool visit(Object? value) {
    if (value is Map) {
      for (final entry in value.entries) {
        if (entry.key is String &&
            const {
              'env',
              'env_vars',
              'headers',
              'env_http_headers',
              'auth',
            }.contains(entry.key) &&
            entry.value is Map &&
            (entry.value as Map).isNotEmpty) {
          return true;
        }
        if (visit(entry.value)) return true;
      }
    } else if (value is List) {
      for (final item in value) {
        if (visit(item)) return true;
      }
    }
    return false;
  }

  return visit(fields);
}

AppDiagnostics mcpDiagnostics(AppDiagnostics? log) =>
    log ?? AppDiagnostics.sharedSilent;
