import 'dart:io';

import 'package:path/path.dart' as p;

/// The shared document validators every lifecycle management record and the
/// transaction journal parse through. Each validator either returns the
/// validated value or throws a [FormatException]; nothing here performs IO,
/// so the module stays importable by the record model, the ledger and backup
/// stores, and the journal without pulling in the engine facade.

/// Validates that [value] is a json object, labelled by [label] in failures.
Map<String, Object?> requireObject(Object? value, String label) {
  if (value is! Map<String, Object?>) {
    throw FormatException('$label must be an object.');
  }
  return value;
}

/// Validates that [value] is a json array, labelled by [label] in failures.
List<Object?> requireList(Object? value, String label) {
  if (value is! List<Object?>) {
    throw FormatException('$label must be an array.');
  }
  return value;
}

/// Reads a nonempty string field [key] from [map].
String requireString(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value is! String || value.isEmpty) {
    throw FormatException('$key must be a nonempty string.');
  }
  return value;
}

/// Reads an optional string field [key] from [map].
String? requireNullableString(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value != null && value is! String) {
    throw FormatException('$key must be a string or null.');
  }
  return value as String?;
}

/// Reads an integer field [key] from [map].
int requireInteger(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value is! int) throw FormatException('$key must be an integer.');
  return value;
}

/// Validates that [value] is a non-negative integer.
int requireNonNegativeValue(Object? value) {
  if (value is! int || value < 0) {
    throw const FormatException('Expected a non-negative integer.');
  }
  return value;
}

/// Reads a non-negative integer field [key] from [map].
int requireNonNegativeInteger(Map<String, Object?> map, String key) {
  final value = requireInteger(map, key);
  if (value < 0) throw FormatException('$key must not be negative.');
  return value;
}

/// Reads a boolean field [key] from [map].
bool requireBool(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value is! bool) throw FormatException('$key must be a boolean.');
  return value;
}

/// Validates that [value] is one of [choices].
String requireEnumValue(String value, List<String> choices) {
  if (!choices.contains(value)) {
    throw FormatException('Unsupported value: $value.');
  }
  return value;
}

/// Validates that [value] is null or a lowercase SHA-256 hex digest.
String? requireDigest(Object? value) {
  if (value == null) return null;
  if (value is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(value)) {
    throw const FormatException('Invalid SHA-256 digest.');
  }
  return value;
}

/// Validates that [value] is a hex identifier carrying [prefix].
String requireId(String value, String prefix) {
  if (!RegExp('^${prefix}_[a-f0-9]{32}\$').hasMatch(value)) {
    throw FormatException('Invalid $prefix identifier.');
  }
  return value;
}

/// Validates that [value] is null or a hex identifier carrying [prefix].
String? requireNullableId(Object? value, String prefix) =>
    value == null ? null : requireId(value is String ? value : '', prefix);

/// Validates that [value] is an array of strings.
List<String> requireStringList(Object? value) {
  final list = requireList(value, 'string list');
  if (list.any((item) => item is! String)) {
    throw const FormatException('Expected a string array.');
  }
  return List<String>.unmodifiable(list.cast<String>());
}

/// Validates that [value] is a normalized absolute path free of terminal
/// control characters.
String requireAbsolutePath(String value) {
  rejectTerminalControls(value);
  final path = p.posix.isAbsolute(value) ? p.posix : p.context;
  if (!path.isAbsolute(value) || path.normalize(value) != value) {
    throw const FormatException('Expected a normalized absolute path.');
  }
  return value;
}

/// Validates that [value] is a normalized relative path that never escapes
/// its root.
String requireRelativePath(String value) {
  rejectTerminalControls(value);
  final path = value.contains('\\') ? p.context : p.posix;
  if (value.isEmpty ||
      path.isAbsolute(value) ||
      path.normalize(value) != value ||
      path.split(value).any((part) => part == '..')) {
    throw FormatException('Invalid baseline relative path: $value');
  }
  return value;
}

/// Rejects terminal control characters in filesystem paths.
void rejectTerminalControls(String value) {
  if (value.codeUnits.any((unit) => unit < 0x20 || unit == 0x7F)) {
    throw const FormatException(
      'Filesystem paths must not contain control characters.',
    );
  }
}

/// Returns the normalized identity key used for one filesystem path.
///
/// Windows filesystem authority is case-insensitive, so keys are lowercase
/// there; every other platform preserves case. The helper is shared by the
/// ledger store and the engine so both sides detect exactly the same overlap.
String pathKey(String path) =>
    Platform.isWindows ? p.normalize(path).toLowerCase() : p.normalize(path);

/// Replaces terminal control characters with question marks so untrusted
/// document text never escapes into the terminal.
Object? terminalSafe(Object? value) {
  if (value is! String) return value;
  final buffer = StringBuffer();
  for (final unit in value.codeUnits) {
    buffer.writeCharCode(unit < 0x20 || unit == 0x7F ? 0x3F : unit);
  }
  return buffer.toString();
}
