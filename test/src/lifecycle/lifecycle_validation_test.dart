import 'package:agent_resource/src/lifecycle/lifecycle_validation.dart';
import 'package:test/test.dart';

void main() {
  group('requireObject', () {
    test('returns a string-keyed map', () {
      final map = <String, Object?>{'a': 1};
      expect(requireObject(map, 'document'), same(map));
    });

    test('rejects non-objects with the label in the message', () {
      expect(
        () => requireObject(<Object?>[], 'transaction'),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'transaction must be an object.',
          ),
        ),
      );
    });
  });

  group('requireList', () {
    test('returns a list', () {
      final list = <Object?>[1, 2];
      expect(requireList(list, 'entries'), same(list));
    });

    test('rejects non-arrays', () {
      expect(
        () => requireList('x', 'entries'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('requireString', () {
    test('reads a nonempty string field', () {
      expect(requireString(<String, Object?>{'name': 'abc'}, 'name'), 'abc');
    });

    test('rejects missing, empty, and non-string fields', () {
      for (final value in <Object?>[null, '', 4]) {
        expect(
          () => requireString(<String, Object?>{'name': value}, 'name'),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              'name must be a nonempty string.',
            ),
          ),
        );
      }
    });
  });

  group('requireNullableString', () {
    test('accepts null and strings, rejects other values', () {
      expect(requireNullableString(<String, Object?>{}, 'k'), isNull);
      expect(requireNullableString(<String, Object?>{'k': 'v'}, 'k'), 'v');
      expect(
        () => requireNullableString(<String, Object?>{'k': 3}, 'k'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('integer validators', () {
    test('requireInteger accepts ints only', () {
      expect(requireInteger(<String, Object?>{'k': 3}, 'k'), 3);
      expect(
        () => requireInteger(<String, Object?>{'k': 3.5}, 'k'),
        throwsA(isA<FormatException>()),
      );
    });

    test('requireNonNegativeInteger rejects negatives', () {
      expect(requireNonNegativeInteger(<String, Object?>{'k': 0}, 'k'), 0);
      expect(
        () => requireNonNegativeInteger(<String, Object?>{'k': -1}, 'k'),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'k must not be negative.',
          ),
        ),
      );
    });

    test('requireNonNegativeValue rejects non-ints and negatives', () {
      expect(requireNonNegativeValue(7), 7);
      expect(
        () => requireNonNegativeValue(-1),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => requireNonNegativeValue('7'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('requireBool', () {
    test('accepts booleans only', () {
      expect(requireBool(<String, Object?>{'k': true}, 'k'), isTrue);
      expect(
        () => requireBool(<String, Object?>{'k': 1}, 'k'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('requireEnumValue', () {
    test('accepts listed values and rejects others', () {
      expect(requireEnumValue('live', const ['live', 'removed']), 'live');
      expect(
        () => requireEnumValue('dead', const ['live', 'removed']),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Unsupported value: dead.',
          ),
        ),
      );
    });
  });

  group('requireDigest', () {
    final digest = 'a' * 64;

    test('accepts null and lowercase sha256 hex', () {
      expect(requireDigest(null), isNull);
      expect(requireDigest(digest), digest);
    });

    test('rejects malformed digests', () {
      for (final value in <Object?>['xyz', 'A' * 64, 42]) {
        expect(() => requireDigest(value), throwsA(isA<FormatException>()));
      }
    });
  });

  group('id validators', () {
    final id = 'ins_${'f' * 32}';

    test('requireId accepts prefixed hex ids', () {
      expect(requireId(id, 'ins'), id);
    });

    test('requireId rejects malformed ids', () {
      for (final bad in <String>[
        'bak_${'f' * 32}',
        'ins_${'f' * 31}',
        'ins_${'g' * 32}',
      ]) {
        expect(
          () => requireId(bad, 'ins'),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              'Invalid ins identifier.',
            ),
          ),
        );
      }
    });

    test('requireNullableId accepts null and validates present ids', () {
      expect(requireNullableId(null, 'trx'), isNull);
      expect(requireNullableId('trx_${'a' * 32}', 'trx'), 'trx_${'a' * 32}');
      expect(
        () => requireNullableId(42, 'trx'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('requireStringList', () {
    test('returns an unmodifiable string list', () {
      final result = requireStringList(<Object?>['a', 'b']);
      expect(result, <String>['a', 'b']);
      expect(() => result.add('c'), throwsUnsupportedError);
    });

    test('rejects arrays with non-string entries', () {
      expect(
        () => requireStringList(<Object?>['a', 2]),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('requireAbsolutePath', () {
    test('accepts normalized absolute posix paths', () {
      expect(requireAbsolutePath('/a/b/c'), '/a/b/c');
    });

    test('rejects relative and non-normalized paths', () {
      for (final bad in <String>['a/b', '/a/./b', '/a//b']) {
        expect(() => requireAbsolutePath(bad), throwsA(isA<FormatException>()));
      }
    });

    test('rejects control characters', () {
      expect(
        () => requireAbsolutePath('/a/b\u0007'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('requireRelativePath', () {
    test('accepts normalized relative posix paths', () {
      expect(requireRelativePath('a/b.txt'), 'a/b.txt');
    });

    test('rejects absolute, parent-ed, empty, and non-normalized paths', () {
      for (final bad in <String>['', '/a', '../a', 'a/../b', 'a/./b']) {
        expect(() => requireRelativePath(bad), throwsA(isA<FormatException>()));
      }
    });
  });

  group('rejectTerminalControls', () {
    test('accepts ordinary text and rejects control characters', () {
      expect(() => rejectTerminalControls('plain text'), returnsNormally);
      expect(
        () => rejectTerminalControls('bad\u007F'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => rejectTerminalControls('bad\n'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('terminalSafe', () {
    test('passes non-strings through unchanged', () {
      expect(terminalSafe(42), 42);
      expect(terminalSafe(null), isNull);
    });

    test('replaces control characters with question marks', () {
      expect(terminalSafe('a\nb\u007Fc'), 'a?b?c');
      expect(terminalSafe('clean'), 'clean');
    });
  });
}
