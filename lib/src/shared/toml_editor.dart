import 'dart:convert';

import 'package:mamba/mamba.dart';
import 'package:toml/toml.dart';

/// Parses [text] as a TOML document, refusing invalid input with a
/// [MambaException] instead of a parser-specific error.
TomlDocument parseTomlDocumentStrict(String text) {
  try {
    final document = TomlDocument.parse(text);
    document.toMap();
    return document;
  } on Object catch (error) {
    throw MambaException(
      'The TOML parent document is invalid: $error',
      exitCode: 2,
    );
  }
}

/// Reads the value at a dotted [parts] path inside a decoded TOML map.
Object? tomlValueAt(Map<String, Object?> map, List<String> parts) {
  Object? current = map;
  for (final part in parts) {
    if (current is! Map) return null;
    if (!current.containsKey(part)) return null;
    current = current[part];
  }
  return current;
}

/// A narrow, source-preserving TOML editor.
///
/// The editor patches key/value spans and section ranges in place; unrelated
/// bytes, comments and newline style are left untouched, and a whole document
/// is never regenerated over a shared file. Shapes that cannot be edited
/// narrowly — multiline strings, arrays of tables, quoted or dotted keys,
/// inline tables and multiline arrays — are refused up front rather than
/// reformatted.
///
/// The editor is immutable: every operation returns a new editor over the
/// patched text. Construction validates the document once; chained operations
/// trust the patches of their predecessors.
final class NarrowTomlEditor {
  /// Validates [text] as narrow-editable TOML and opens it for editing.
  NarrowTomlEditor(this.text) {
    parseTomlDocumentStrict(text);
    _rejectUnsupportedToml(text);
  }

  NarrowTomlEditor._unchecked(this.text);

  /// The whole current source text.
  final String text;

  /// Replaces the value of [key] in [section] in place, preserving the key
  /// text and any inline comment, or inserts the assignment when the key is
  /// absent. A null [section] is the document root. A missing section is
  /// appended with its header.
  NarrowTomlEditor setValue(List<String>? section, String key, Object? value) {
    final newline = text.contains('\r\n') ? '\r\n' : '\n';
    final range = _findKey(text, section, key);
    if (range != null) {
      final encoded = tomlEncode(value);
      return NarrowTomlEditor._unchecked(
        '${text.substring(0, range.$3)}$encoded${text.substring(range.$4)}',
      );
    }
    final insertion = _sectionInsertion(text, section, newline);
    final header = insertion.$2
        ? (section == null ? '' : '[${section.join('.')}]$newline')
        : '';
    final line = '$header$key = ${tomlEncode(value)}$newline';
    return NarrowTomlEditor._unchecked(
      '${text.substring(0, insertion.$1)}$line${text.substring(insertion.$1)}',
    );
  }

  /// Removes the assignment of [key] in [section], line and newline included.
  /// A missing key is a no-op.
  NarrowTomlEditor removeKey(List<String>? section, String key) {
    final range = _findKey(text, section, key);
    if (range == null) return this;
    return NarrowTomlEditor._unchecked(
      text.substring(0, range.$1) + text.substring(range.$2),
    );
  }

  /// Removes one whole `[a.b]` section, header and body, up to the next
  /// header. A missing section is a no-op.
  NarrowTomlEditor removeSection(List<String> section) {
    final marker = '[${section.join('.')}]';
    var offset = 0;
    var start = -1;
    for (final line in text.split('\n')) {
      final trimmed = line.trim();
      if (start < 0 && trimmed == marker) {
        start = offset;
      } else if (start >= 0 && trimmed.startsWith('[')) {
        return NarrowTomlEditor._unchecked(
          '${text.substring(0, start)}${text.substring(offset)}',
        );
      }
      offset += line.length + 1;
    }
    return start < 0
        ? this
        : NarrowTomlEditor._unchecked(text.substring(0, start));
  }

  /// Whether [key] has an assignment inside [section].
  bool hasKey(List<String>? section, String key) =>
      _findKey(text, section, key) != null;
}

/// Encodes one value as narrow TOML: strings as basic strings, numbers and
/// booleans bare, lists inline, maps as inline tables.
String tomlEncode(Object? value) {
  if (value is String) return jsonEncode(value);
  if (value is num || value is bool) return '$value';
  if (value is List) return '[${value.map(tomlEncode).join(', ')}]';
  if (value is Map) {
    return '{ ${value.entries.map((entry) => '${jsonEncode(entry.key.toString())} = ${tomlEncode(entry.value)}').join(', ')} }';
  }
  throw MambaException('Unsupported TOML value type.', exitCode: 2);
}

// (lineStart,lineEnd,valueStart,valueEnd) for an existing key assignment.
(int, int, int, int)? _findKey(
  String source,
  List<String>? section,
  String key,
) {
  var currentSection = <String>[];
  var offset = 0;
  (int, int, int, int)? found;
  for (final line in source.split('\n')) {
    final raw = line.endsWith('\r') ? line.substring(0, line.length - 1) : line;
    final trimmed = raw.trim();
    if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
      final inner = trimmed.substring(1, trimmed.length - 1).trim();
      currentSection = inner.split('.').map((part) => part.trim()).toList();
    } else if (_sameSection(currentSection, section)) {
      final equals = raw.indexOf('=');
      if (equals > 0) {
        final rawKey = raw.substring(0, equals).trim();
        if (rawKey == key || rawKey == '"$key"') {
          final lineStart = offset;
          final lineEnd = offset + line.length + 1;
          final valueStart = () {
            var cursor = offset + equals + 1;
            while (cursor < offset + raw.length &&
                (raw[cursor - offset] == ' ' || raw[cursor - offset] == '\t')) {
              cursor++;
            }
            return cursor;
          }();
          var valueEnd = offset + raw.length;
          final comment = _tomlCommentStart(raw, equals + 1);
          if (comment >= 0) valueEnd = offset + comment;
          while (valueEnd > valueStart && raw[valueEnd - offset - 1] == ' ') {
            valueEnd--;
          }
          if (found != null) {
            throw MambaException(
              'The TOML unit ${section?.join('.') ?? ''}.$key is ambiguous.',
              exitCode: 4,
            );
          }
          found = (lineStart, lineEnd, valueStart, valueEnd);
        }
      }
    }
    offset += line.length + 1;
  }
  return found;
}

(int, bool) _sectionInsertion(
  String source,
  List<String>? section,
  String newline,
) {
  if (section == null) {
    final header = source.indexOf(RegExp(r'^\[', multiLine: true));
    return (header < 0 ? source.length : header, false);
  }
  final marker = '[${section.join('.')}]';
  final start = source.indexOf(marker);
  if (start < 0) {
    return (source.length, true);
  }
  final next = source.indexOf(
    RegExp(r'^\[', multiLine: true),
    start + marker.length,
  );
  final end = next < 0 ? source.length : next;
  return (end, false);
}

void _rejectUnsupportedToml(String text) {
  if (text.contains("'''") || text.contains(r'"""')) {
    throw MambaException(
      'Multiline TOML strings are not eligible for narrow editing.',
      exitCode: 4,
    );
  }
  for (final line in text.split('\n')) {
    final raw = line.endsWith('\r') ? line.substring(0, line.length - 1) : line;
    final trimmed = raw.trim();
    if (trimmed.startsWith('[[')) {
      throw MambaException(
        'TOML arrays of tables are not eligible for narrow editing.',
        exitCode: 4,
      );
    }
    if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
      final header = trimmed.substring(1, trimmed.length - 1);
      if (header.contains('"') || header.contains("'")) {
        throw MambaException(
          'Quoted TOML section keys are not eligible for narrow editing.',
          exitCode: 4,
        );
      }
      continue;
    }
    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
    final equals = raw.indexOf('=');
    if (equals <= 0) continue;
    final rawKey = raw.substring(0, equals).trim();
    if (rawKey.contains('.') ||
        rawKey.startsWith('"') ||
        rawKey.startsWith("'")) {
      throw MambaException(
        'Quoted or dotted TOML keys are not eligible for narrow editing.',
        exitCode: 4,
      );
    }
    final comment = _tomlCommentStart(raw, equals + 1);
    final value = raw
        .substring(equals + 1, comment < 0 ? raw.length : comment)
        .trim();
    if (value.startsWith('{')) {
      throw MambaException(
        'Inline TOML tables are not eligible for narrow editing.',
        exitCode: 4,
      );
    }
    if (value.startsWith('[') && !value.endsWith(']')) {
      throw MambaException(
        'Multiline TOML arrays are not eligible for narrow editing.',
        exitCode: 4,
      );
    }
  }
}

bool _sameSection(List<String> left, List<String>? right) {
  if (right == null) return left.isEmpty;
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i++) {
    if (left[i] != right[i]) return false;
  }
  return true;
}

int _tomlCommentStart(String line, int from) {
  var quoted = false;
  var escaped = false;
  for (var i = from; i < line.length; i++) {
    final char = line[i];
    if (quoted) {
      if (escaped) {
        escaped = false;
      } else if (char == r'\') {
        escaped = true;
      } else if (char == '"') {
        quoted = false;
      }
    } else if (char == '"') {
      quoted = true;
    } else if (char == '#') {
      return i;
    }
  }
  return -1;
}
