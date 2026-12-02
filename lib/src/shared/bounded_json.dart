import 'dart:convert';

import 'package:mamba/mamba.dart';

/// The default maximum nesting depth a bounded parse accepts.
const defaultJsonDepthBudget = 32;

/// The default maximum node count a bounded parse accepts.
const defaultJsonNodeBudget = 100000;

/// A strict JSON value parser with depth and node budgets.
///
/// Unlike `jsonDecode`, the parser refuses documents that exceed the
/// configured budgets so that hostile or corrupt input cannot exhaust memory
/// or stack. Duplicate object keys are rejected when
/// [rejectDuplicateKeys] is enabled (the default); non-finite numbers are
/// rejected when [rejectNonFinite] is enabled (the default). The whole source
/// must be exactly one JSON value: trailing content is rejected.
final class BoundedJsonParser {
  BoundedJsonParser(
    this.source, {
    this.maxDepth = defaultJsonDepthBudget,
    this.maxNodes = defaultJsonNodeBudget,
    this.rejectDuplicateKeys = true,
    this.rejectNonFinite = true,
  });

  final String source;
  final int maxDepth;
  final int maxNodes;
  final bool rejectDuplicateKeys;
  final bool rejectNonFinite;
  var index = 0;
  var nodes = 0;

  /// Parses the whole source as one JSON value.
  Object? parse() {
    final value = _value(0);
    _space();
    if (index != source.length) {
      throw const FormatException('Trailing JSON content.');
    }
    return value;
  }

  Object? _value(int depth) {
    if (depth > maxDepth) {
      throw FormatException('JSON depth exceeds $maxDepth.');
    }
    if (++nodes > maxNodes) {
      throw FormatException('JSON node count exceeds $maxNodes.');
    }
    _space();
    if (index >= source.length) {
      throw const FormatException('Unexpected end of JSON.');
    }
    final char = source.codeUnitAt(index);
    if (char == 0x7B) return _map(depth);
    if (char == 0x5B) return _array(depth);
    if (char == 0x22) return _stringValue();
    if (source.startsWith('true', index)) {
      index += 4;
      return true;
    }
    if (source.startsWith('false', index)) {
      index += 5;
      return false;
    }
    if (source.startsWith('null', index)) {
      index += 4;
      return null;
    }
    return _number();
  }

  Map<String, Object?> _map(int depth) {
    index++;
    final result = <String, Object?>{};
    _space();
    if (_take(0x7D)) return result;
    while (true) {
      _space();
      if (index >= source.length || source.codeUnitAt(index) != 0x22) {
        throw const FormatException('Expected an object key.');
      }
      final key = _stringValue();
      if (rejectDuplicateKeys && result.containsKey(key)) {
        throw FormatException('Duplicate JSON key: $key.');
      }
      _space();
      if (!_take(0x3A)) throw const FormatException('Expected a colon.');
      result[key] = _value(depth + 1);
      _space();
      if (_take(0x7D)) return result;
      if (!_take(0x2C)) {
        throw const FormatException('Expected an object comma.');
      }
    }
  }

  List<Object?> _array(int depth) {
    index++;
    final result = <Object?>[];
    _space();
    if (_take(0x5D)) return result;
    while (true) {
      result.add(_value(depth + 1));
      _space();
      if (_take(0x5D)) return result;
      if (!_take(0x2C)) throw const FormatException('Expected an array comma.');
    }
  }

  String _stringValue() {
    final start = index;
    index++;
    while (index < source.length) {
      final char = source.codeUnitAt(index++);
      if (char == 0x22) {
        final raw = source.substring(start, index);
        return jsonDecode(raw) as String;
      }
      if (char == 0x5C) {
        if (index >= source.length) break;
        index++;
      } else if (char < 0x20) {
        throw const FormatException('Control character in JSON string.');
      }
    }
    throw const FormatException('Unterminated JSON string.');
  }

  num _number() {
    final match = RegExp(
      r'-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?',
    ).matchAsPrefix(source, index);
    if (match == null) throw const FormatException('Invalid JSON value.');
    index = match.end;
    final raw = match.group(0)!;
    final value = num.parse(raw);
    if (rejectNonFinite && value is double && !value.isFinite) {
      throw const FormatException('Non-finite JSON number.');
    }
    return value;
  }

  void _space() {
    while (index < source.length &&
        const [0x20, 0x09, 0x0A, 0x0D].contains(source.codeUnitAt(index))) {
      index++;
    }
  }

  bool _take(int char) {
    if (index < source.length && source.codeUnitAt(index) == char) {
      index++;
      return true;
    }
    return false;
  }
}

/// Parses [text] as one strict JSON object with bounded depth and node
/// budgets (64 levels, 100000 nodes, duplicate keys rejected).
///
/// Throws a [MambaException] when the value is not a JSON object and a
/// [FormatException] when the text is not valid strict JSON.
Map<String, Object?> parseStrictJsonObject(String text) {
  final value = parseStrictJson(text);
  if (value is! Map<String, Object?>) {
    throw MambaException('Expected a JSON object.');
  }
  return value;
}

/// Parses [text] as one strict JSON value with bounded depth and node
/// budgets (64 levels, 100000 nodes, duplicate keys rejected).
Object? parseStrictJson(String text) =>
    BoundedJsonParser(text, maxDepth: 64, rejectNonFinite: false).parse();
