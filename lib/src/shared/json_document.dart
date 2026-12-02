import 'dart:convert';

/// A source-preserving strict-JSON document editor.
///
/// Only approved member/value spans are replaced; every unrelated key, field,
/// newline style and byte is left unchanged. A whole document is never
/// regenerated over a shared file. Comments (JSONC) are not valid strict JSON
/// and are refused, as are duplicate keys, documents deeper than 64 levels,
/// and documents with more than 100000 nodes.
///
/// Blank text parses as an empty object document, so a missing file can be
/// treated as an empty object.
final class JsonDocument {
  JsonDocument._(this.text, this.root);

  /// The whole current source text.
  final String text;

  /// The root node of the parsed document.
  final JsonNode root;

  /// Parses [text] as one strict JSON object document. Blank text yields an
  /// empty object document.
  factory JsonDocument.parse(String text) {
    if (text.trim().isEmpty) {
      return JsonDocument._(
        '{}\n',
        JsonNode(0, 2, const <String, Object?>{}, const {}, const [], false),
      );
    }
    final parser = JsonAstParser(text);
    final node = parser.node(0);
    parser.space();
    if (parser.index != text.length) {
      throw const FormatException('Trailing JSON content.');
    }
    if (node.value is! Map<String, Object?>) {
      throw const FormatException('Expected a JSON object.');
    }
    return JsonDocument._(text, node);
  }

  /// Reads the value at [path], or `null` when any segment is missing.
  Object? valueAt(List<String> path) {
    var current = root.value;
    for (final part in path) {
      if (current is! Map || !current.containsKey(part)) return null;
      current = current[part];
    }
    return current;
  }

  /// Returns the object node at [path], or `null` when it is missing or is
  /// not an object.
  JsonNode? objectAt(List<String> path) {
    var node = root;
    for (final part in path) {
      if (node.value is! Map<String, Object?>) return null;
      final member = node.members[part];
      if (member == null) return null;
      node = member.value;
    }
    return node.value is Map<String, Object?> ? node : null;
  }

  /// Returns a new document with the value at [path] replaced by [value], or
  /// removed when [remove] is enabled. Missing intermediate objects are
  /// created; array values are edited by membership so that unrelated
  /// entries keep their original bytes.
  JsonDocument setValue(
    List<String> path,
    Object? value, {
    required bool remove,
  }) {
    final current = JsonDocument._(text, root);
    if (current.valueAt(path) == null && remove) return current;
    final parent = current.objectAt(path.sublist(0, path.length - 1));
    if (parent == null) {
      if (remove) return current;
      final insertion = path.first;
      final existing = current.valueAt([insertion]);
      final subtree = existing is Map<String, Object?>
          ? Map<String, Object?>.from(existing)
          : <String, Object?>{};
      var cursor = subtree;
      for (final part in path.skip(1).take(path.length - 2)) {
        final next = <String, Object?>{};
        cursor[part] = next;
        cursor = next;
      }
      cursor[path.last] = value;
      return current.setValue([insertion], subtree, remove: false);
    }
    final member = parent.members[path.last];
    if (member == null) {
      if (remove) return current;
      return current._insert(path, parent, value);
    }
    if (remove) {
      return current._remove(parent, member);
    }
    final target = member.value;
    if (target.value is List && value is List) {
      return current._membership(path, target, value as List<Object?>);
    }
    final updated =
        '${text.substring(0, target.start)}${jsonEncode(value)}${text.substring(target.end)}';
    return current._reparse(updated);
  }

  JsonDocument _insert(List<String> path, JsonNode parent, Object? value) {
    final member = '${jsonEncode(path.last)}: ${jsonEncode(value)}';
    final newline = text.contains('\r\n') ? '\r\n' : '\n';
    final close = parent.end - 1;
    final String insertion;
    if (parent.members.isEmpty) {
      insertion = parent.multiline ? '$newline  $member$newline' : member;
    } else {
      final first = parent.members.values.first;
      final prefix = text.substring(parent.start + 1, first.keyStart);
      final newlineIndex = prefix.lastIndexOf('\n');
      if (newlineIndex >= 0) {
        final indent = prefix.substring(newlineIndex + 1);
        insertion = ',$newline$indent$member';
      } else {
        insertion = ', $member';
      }
    }
    return _reparse(
      '${text.substring(0, close)}$insertion${text.substring(close)}',
    );
  }

  JsonDocument _remove(JsonNode parent, JsonMember member) {
    final members = parent.members.values.toList();
    final index = members.indexOf(member);
    final int start;
    final int end;
    if (index < members.length - 1) {
      start = member.memberStart;
      end = members[index + 1].memberStart;
    } else if (index > 0) {
      start = members[index - 1].value.end;
      end = member.value.end;
    } else {
      start = member.memberStart;
      end = member.value.end;
    }
    return _reparse('${text.substring(0, start)}${text.substring(end)}');
  }

  JsonDocument _membership(
    List<String> path,
    JsonNode array,
    List<Object?> desired,
  ) {
    final wanted = desired.map((item) => jsonEncode(item)).toSet();
    final existing = <String, JsonNode>{};
    for (final item in array.items) {
      existing[jsonEncode(item.value)] = item;
    }
    var updated = text;
    for (final entry in existing.entries) {
      if (wanted.contains(entry.key)) continue;
      final index = array.items.indexOf(entry.value);
      final items = array.items;
      final int start;
      final int end;
      if (index < items.length - 1) {
        start = entry.value.start;
        end = items[index + 1].start;
      } else if (index > 0) {
        start = items[index - 1].end;
        end = entry.value.end;
      } else {
        start = entry.value.start;
        end = entry.value.end;
      }
      updated = updated.substring(0, start) + updated.substring(end);
      return _reparse(updated).setValue(path, desired, remove: false);
    }
    for (final item in desired) {
      if (existing.containsKey(jsonEncode(item))) continue;
      final close = array.end - 1;
      final insertion = array.items.isEmpty
          ? jsonEncode(item)
          : ', ${jsonEncode(item)}';
      updated =
          updated.substring(0, close) + insertion + updated.substring(close);
      return _reparse(updated).setValue(path, desired, remove: false);
    }
    return _reparse(updated);
  }

  JsonDocument _reparse(String updated) => JsonDocument.parse(updated);
}

/// One node of a parsed JSON document, recording the exact source range so
/// that edits can patch spans instead of regenerating the document.
final class JsonNode {
  JsonNode(
    this.start,
    this.end,
    this.value,
    this.members,
    this.items,
    this.multiline,
  );

  /// Code-unit offset of the first character of this node in the source.
  final int start;

  /// Code-unit offset one past the last character of this node.
  final int end;

  /// The decoded value of this node.
  final Object? value;

  /// Object members by key, when this node is an object.
  final Map<String, JsonMember> members;

  /// Item nodes in source order, when this node is an array.
  final List<JsonNode> items;

  /// Whether the node spans multiple lines in the source.
  final bool multiline;
}

/// One object member, recording the key position and the member start so
/// that removals can patch exact spans.
final class JsonMember {
  JsonMember(this.key, this.keyStart, this.value, this.memberStart);

  /// The decoded member key.
  final String key;

  /// Code-unit offset of the opening quote of the key.
  final int keyStart;

  /// The member value node.
  final JsonNode value;

  /// Code-unit offset where the member begins, including leading trivia.
  final int memberStart;
}

/// A bounded, duplicate-key-aware, range-recording strict JSON parser.
final class JsonAstParser {
  JsonAstParser(this.source);

  /// The source being parsed.
  final String source;

  /// The current parse offset.
  var index = 0;

  /// The number of nodes parsed so far.
  var nodes = 0;

  /// Parses one node at the current offset.
  JsonNode node(int depth) {
    if (depth > 64) {
      throw const FormatException('JSON depth exceeds 64.');
    }
    if (++nodes > 100000) {
      throw const FormatException('JSON node budget exhausted.');
    }
    space();
    if (index >= source.length) {
      throw const FormatException('Unexpected JSON end.');
    }
    final char = source.codeUnitAt(index);
    if (char == 0x7B) return object(depth);
    if (char == 0x5B) return array(depth);
    final start = index;
    final value = _value();
    return JsonNode(start, index, value, const {}, const [], false);
  }

  /// Parses an object node at the current offset.
  JsonNode object(int depth) {
    final start = index++;
    final members = <String, JsonMember>{};
    space();
    if (take(0x7D)) {
      return JsonNode(
        start,
        index,
        const <String, Object?>{},
        members,
        const <JsonNode>[],
        source.substring(start, index).contains('\n'),
      );
    }
    var memberStart = index;
    while (true) {
      space();
      final keyStart = index;
      if (index >= source.length || source.codeUnitAt(index) != 0x22) {
        throw const FormatException('Expected an object key.');
      }
      final key = string();
      if (members.containsKey(key)) {
        throw FormatException('Duplicate JSON key: $key.');
      }
      space();
      if (!take(0x3A)) throw const FormatException('Expected colon.');
      final valueNode = node(depth + 1);
      members[key] = JsonMember(key, keyStart, valueNode, memberStart);
      space();
      if (take(0x7D)) {
        return JsonNode(
          start,
          index,
          _membersValue(members),
          members,
          const <JsonNode>[],
          source.substring(start, index).contains('\n'),
        );
      }
      if (!take(0x2C)) throw const FormatException('Expected object comma.');
      memberStart = index;
    }
  }

  /// Parses an array node at the current offset.
  JsonNode array(int depth) {
    final start = index++;
    final items = <JsonNode>[];
    space();
    if (take(0x5D)) {
      return JsonNode(
        start,
        index,
        <Object?>[],
        const <String, JsonMember>{},
        items,
        source.substring(start, index).contains('\n'),
      );
    }
    while (true) {
      items.add(node(depth + 1));
      space();
      if (take(0x5D)) {
        return JsonNode(
          start,
          index,
          [for (final item in items) item.value],
          const <String, JsonMember>{},
          items,
          source.substring(start, index).contains('\n'),
        );
      }
      if (!take(0x2C)) throw const FormatException('Expected array comma.');
    }
  }

  Map<String, Object?> _membersValue(Map<String, JsonMember> members) =>
      <String, Object?>{
        for (final entry in members.entries) entry.key: entry.value.value.value,
      };

  Object? _value() {
    if (index >= source.length) {
      throw const FormatException('Unexpected JSON end.');
    }
    final char = source.codeUnitAt(index);
    if (char == 0x22) return string();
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
    final match = RegExp(
      r'-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?',
    ).matchAsPrefix(source, index);
    if (match == null) throw const FormatException('Invalid JSON value.');
    index = match.end;
    return num.parse(match.group(0)!);
  }

  /// Parses a string at the current offset.
  String string() {
    final start = index++;
    while (index < source.length) {
      final char = source.codeUnitAt(index++);
      if (char == 0x22) {
        return jsonDecode(source.substring(start, index)) as String;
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

  /// Skips JSON whitespace.
  void space() {
    while (index < source.length &&
        const [0x20, 0x09, 0x0A, 0x0D].contains(source.codeUnitAt(index))) {
      index++;
    }
  }

  /// Consumes [char] when it is the current character.
  bool take(int char) {
    if (index < source.length && source.codeUnitAt(index) == char) {
      index++;
      return true;
    }
    return false;
  }
}
