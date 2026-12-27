import 'dart:convert';

import '../mcp/mcp_redaction.dart';

/// The common behavior of one versioned transfer report.
///
/// The concrete report type is selected by the source-kind adapter. Recovery
/// retains the generic schema-1 shape, Agent transfer uses the lifecycle
/// conversion envelope, MCP transfer uses the centrally redacted MCP
/// envelope, and Skill/Prompt transfer promotes the schema-2 transfer
/// evidence fields instead of hiding them under a least-common-denominator
/// `data` object.
abstract class TransferReport {
  factory TransferReport({
    required String command,
    required String outcome,
    required Map<String, Object?> data,
    List<Map<String, Object?>> diagnostics,
  }) = GenericTransferReport;

  const TransferReport._({
    required this.command,
    required this.outcome,
    required this.data,
    this.diagnostics = const <Map<String, Object?>>[],
  });

  final String command;
  final String outcome;

  /// The kind-owned operation facts used to construct the report envelope.
  ///
  /// Envelope shapes that natively contain `data` serialize this value under
  /// that key. The schema-2 Skill/Prompt report promotes these facts to the
  /// top level instead.
  final Map<String, Object?> data;
  final List<Map<String, Object?>> diagnostics;

  bool get failed => outcome == 'blocked' || outcome == 'refused';

  /// The versioned JSON contract owned by the concrete report type.
  Map<String, Object?> envelope();

  /// The operation facts rendered in text. This deliberately mirrors the
  /// JSON operation payload rather than the transport envelope keys.
  Map<String, Object?> textBody();

  String renderText() {
    final buffer = StringBuffer()..writeln('$command: $outcome');
    void render(Object? value, String indent) {
      if (value is Map) {
        for (final entry in value.entries) {
          if (entry.value is Map || entry.value is List) {
            buffer.writeln('$indent${entry.key}:');
            render(entry.value, '$indent  ');
          } else {
            buffer.writeln(
              '$indent${entry.key}: ${_terminalSafe(entry.value)}',
            );
          }
        }
      } else if (value is List) {
        if (value.isEmpty) buffer.writeln('$indent[]');
        for (final item in value) {
          buffer.writeln('$indent-');
          render(item, '$indent  ');
        }
      } else {
        buffer.writeln('$indent${_terminalSafe(value)}');
      }
    }

    render(textBody(), '');
    render(<String, Object?>{'diagnostics': textDiagnostics()}, '');
    return buffer.toString();
  }

  /// The diagnostics disclosed by [renderText]. MCP overrides this together
  /// with its JSON envelope so both surfaces pass through central redaction.
  List<Map<String, Object?>> textDiagnostics() => diagnostics;
}

/// The generic transfer report retained by the common recovery hierarchy.
final class GenericTransferReport extends TransferReport {
  const GenericTransferReport({
    required super.command,
    required super.outcome,
    required super.data,
    super.diagnostics,
  }) : super._();

  @override
  Map<String, Object?> envelope() => <String, Object?>{
    'schemaVersion': 1,
    'command': command,
    'outcome': outcome,
    'data': data,
    'diagnostics': diagnostics,
  };

  @override
  Map<String, Object?> textBody() => data;
}

/// The schema-2 report owned by `transfer skill` and `transfer prompt`.
///
/// Its top level evolves the original Skill/Prompt transfer evidence shape:
/// plan and transaction identity, groups, destinations, publication and
/// retirement evidence are siblings of `command` and `outcome`, not nested
/// operation data. Cross-kind target details remain inside the destination
/// or item accounts so the source command's outer schema stays stable.
final class SkillPromptTransferReport extends TransferReport {
  const SkillPromptTransferReport({
    required super.command,
    required super.outcome,
    required super.data,
    super.diagnostics,
  }) : super._();

  static const int schemaVersion = 2;

  @override
  Map<String, Object?> envelope() => <String, Object?>{
    'schemaVersion': schemaVersion,
    ...data,
    'command': command,
    'outcome': outcome,
    'diagnostics': diagnostics,
  };

  @override
  Map<String, Object?> textBody() => data;
}

/// The Agent conversion/lifecycle-shaped report owned by `transfer agent`.
/// Skill/Prompt source commands keep their schema-2 outer envelope even when
/// this adapter family performs the target-side Agent conversion work.
final class AgentTransferReport extends TransferReport {
  const AgentTransferReport({
    required super.command,
    required super.outcome,
    required super.data,
    super.diagnostics,
  }) : super._();

  static const int schemaVersion = 1;

  @override
  Map<String, Object?> envelope() => <String, Object?>{
    'schemaVersion': schemaVersion,
    'command': command,
    'outcome': outcome,
    'data': data,
    'diagnostics': diagnostics,
  };

  @override
  Map<String, Object?> textBody() => data;
}

/// The versioned MCP envelope used by `transfer mcp`.
///
/// Redaction is centralized here, matching [McpEnvelope]: raw adapter data
/// may pass through this object internally, but neither JSON nor text can
/// disclose credential-shaped values or unsanitized endpoint values.
final class McpTransferReport extends TransferReport {
  const McpTransferReport({
    required super.command,
    required super.outcome,
    required super.data,
    super.diagnostics,
  }) : super._();

  static const int schemaVersion = 1;

  Map<String, Object?> _redactedData() => McpRedaction.redactMap(data);

  List<Map<String, Object?>> _redactedDiagnostics() => <Map<String, Object?>>[
    for (final diagnostic in diagnostics) McpRedaction.redactMap(diagnostic),
  ];

  @override
  Map<String, Object?> envelope() => <String, Object?>{
    'schemaVersion': schemaVersion,
    'command': command,
    'outcome': outcome,
    'data': _redactedData(),
    'diagnostics': _redactedDiagnostics(),
  };

  @override
  Map<String, Object?> textBody() => _redactedData();

  @override
  List<Map<String, Object?>> textDiagnostics() => _redactedDiagnostics();
}

String renderTransferReport(
  TransferReport report,
  TransferOutputFormat format,
) => switch (format) {
  TransferOutputFormat.json => jsonEncode(report.envelope()),
  TransferOutputFormat.text => report.renderText(),
};

enum TransferOutputFormat {
  text,
  json;

  static TransferOutputFormat fromWire(String value) => values.firstWhere(
    (format) => format.name == value,
    orElse: () =>
        throw FormatException('Unknown transfer output format: $value'),
  );
}

Object? _terminalSafe(Object? value) {
  if (value is! String) return value;
  final buffer = StringBuffer();
  for (final unit in value.codeUnits) {
    buffer.writeCharCode(unit < 0x20 || unit == 0x7F ? 0x3F : unit);
  }
  return buffer.toString();
}

/// Builds the standard refused report with stable diagnostics.
TransferReport refusedTransferReport({
  required String command,
  required List<Map<String, Object?>> diagnostics,
  Map<String, Object?> data = const <String, Object?>{},
}) => TransferReport(
  command: command,
  outcome: 'refused',
  data: data,
  diagnostics: diagnostics,
);
