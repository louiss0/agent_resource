import 'dart:convert';

/// A versioned, kind-owned transfer report.
///
/// Skill/Prompt, Agent, and MCP reports share the stable outer envelope while
/// their operation data keeps the kind-specific schema owned by the invoked
/// source command. Text and JSON disclose the same facts; credential values
/// are redacted by the MCP adapter before they reach this type.
final class TransferReport {
  const TransferReport({
    required this.command,
    required this.outcome,
    required this.data,
    this.diagnostics = const <Map<String, Object?>>[],
  });

  final String command;
  final String outcome;
  final Map<String, Object?> data;
  final List<Map<String, Object?>> diagnostics;

  bool get failed => outcome == 'blocked' || outcome == 'refused';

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

    render(data, '');
    render(<String, Object?>{'diagnostics': diagnostics}, '');
    return buffer.toString();
  }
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
