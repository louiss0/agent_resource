import 'package:agent_resource/src/shared/bounded_json.dart';
import 'package:test/test.dart';

void main() {
  group('BoundedJsonParser', () {
    test('parses a complete document with nested values', () {
      final value = BoundedJsonParser(
        '{"a": [1, 2.5, true, null], "b": {"c": "x"}}',
      ).parse();
      expect(value, {
        'a': [1, 2.5, true, null],
        'b': {'c': 'x'},
      });
    });

    test('rejects trailing content', () {
      expect(
        () => BoundedJsonParser('{} {}').parse(),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('Trailing'),
          ),
        ),
      );
    });

    test('rejects duplicate keys by default', () {
      expect(
        () => BoundedJsonParser('{"a": 1, "a": 2}').parse(),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('Duplicate'),
          ),
        ),
      );
    });

    test('allows duplicate keys when lenient', () {
      final value = BoundedJsonParser(
        '{"a": 1, "a": 2}',
        rejectDuplicateKeys: false,
      ).parse();
      expect(value, {'a': 2});
    });

    test('rejects documents deeper than the budget', () {
      final nested = '[' * 40 + ']' * 40;
      expect(
        () => BoundedJsonParser(nested).parse(),
        throwsA(isA<FormatException>()),
      );
    });

    test('honours a custom depth budget', () {
      final value = BoundedJsonParser(
        '[' * 40 + ']' * 40,
        maxDepth: 64,
      ).parse();
      expect(value, isA<List<Object?>>());
    });

    test('rejects non-finite numbers by default', () {
      expect(
        () => BoundedJsonParser('1e999').parse(),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('Non-finite'),
          ),
        ),
      );
    });

    test('rejects control characters in strings', () {
      expect(
        () => BoundedJsonParser('"ab"').parse(),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects unterminated strings', () {
      expect(() => BoundedJsonParser('"abc').parse(), throwsFormatException);
    });

    test('parses escapes through the standard decoder', () {
      final value = BoundedJsonParser(r'"a\nbé"').parse();
      expect(value, 'a\nbé');
    });
  });

  group('parseStrictJsonObject', () {
    test('returns the object for a valid document', () {
      expect(parseStrictJsonObject('{"a": 1}'), {'a': 1});
    });

    test('accepts deeper nesting than the default budget', () {
      final nested = '[' * 40 + ']' * 40;
      expect(parseStrictJson(nested), isA<List<Object?>>());
    });

    test('refuses non-object values', () {
      expect(
        () => parseStrictJsonObject('[1]'),
        throwsA(
          isA<Object>().having(
            (error) => error.toString(),
            'message',
            contains('Expected a JSON object'),
          ),
        ),
      );
    });
  });
}
