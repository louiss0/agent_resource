import 'package:agent_resource/src/shared/json_document.dart';
import 'package:test/test.dart';

void main() {
  group('JsonDocument.parse', () {
    test('parses an object document', () {
      final document = JsonDocument.parse('{"a": 1}\n');
      expect(document.valueAt(['a']), 1);
    });

    test('treats blank text as an empty object document', () {
      final document = JsonDocument.parse('  \n');
      expect(document.valueAt(['a']), isNull);
      expect(document.text, '{}\n');
    });

    test('refuses a non-object root', () {
      expect(() => JsonDocument.parse('[1]'), throwsFormatException);
    });

    test('refuses trailing content', () {
      expect(() => JsonDocument.parse('{} {}'), throwsFormatException);
    });

    test('refuses duplicate keys', () {
      expect(
        () => JsonDocument.parse('{"a": 1, "a": 2}'),
        throwsFormatException,
      );
    });
  });

  group('JsonDocument.setValue', () {
    test('replaces a scalar span and preserves unrelated bytes', () {
      const before = '{\n  "a": 1,\n  "b": 2\n}\n';
      final document = JsonDocument.parse(
        before,
      ).setValue(['a'], 42, remove: false);
      expect(document.text, '{\n  "a": 42,\n  "b": 2\n}\n');
    });

    test('inserts a member into an empty object document', () {
      final document = JsonDocument.parse(
        '',
      ).setValue(['a'], 1, remove: false);
      expect(document.valueAt(['a']), 1);
    });

    test('creates missing intermediate objects', () {
      final document = JsonDocument.parse(
        '{}\n',
      ).setValue(['a', 'b', 'c'], 1, remove: false);
      expect(document.valueAt(['a', 'b', 'c']), 1);
    });

    test('removes a member without touching siblings', () {
      const before = '{"a": 1, "b": 2}';
      final document = JsonDocument.parse(
        before,
      ).setValue(['a'], null, remove: true);
      expect(document.text, '{ "b": 2}');
    });

    test('escapes inserted keys with jsonEncode', () {
      final document = JsonDocument.parse(
        '{}\n',
      ).setValue(['a.b'], 1, remove: false);
      expect(document.text, contains('"a.b"'));
      expect(document.valueAt(['a.b']), 1);
    });

    test('edits arrays by membership, keeping unrelated entries', () {
      const before = '{"items": ["a", "b"]}';
      final document = JsonDocument.parse(
        before,
      ).setValue(['items'], ['a', 'b', 'c'], remove: false);
      expect(document.valueAt(['items']), ['a', 'b', 'c']);
      expect(document.text, contains('"a", "b"'));
    });

    test('removes array entries by membership', () {
      const before = '{"items": ["a", "b"]}';
      final document = JsonDocument.parse(
        before,
      ).setValue(['items'], ['a'], remove: false);
      expect(document.valueAt(['items']), ['a']);
    });

    test('inserts into a multiline parent with matching indent', () {
      const before = '{\n  "a": {\n    "x": 1\n  }\n}\n';
      final document = JsonDocument.parse(
        before,
      ).setValue(['a', 'y'], 2, remove: false);
      expect(document.valueAt(['a', 'y']), 2);
      expect(document.text, contains('\n    "y"'));
    });
  });
}
