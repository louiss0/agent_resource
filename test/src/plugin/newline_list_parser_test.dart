import 'package:agent_resource/src/plugin/newline_list_parser.dart';
import 'package:test/test.dart';

void main() {
  group('parseNewlineList', () {
    test(
      'preserves order and inner commas and spaces while trimming entries',
      () {
        final parsed = parseNewlineList(
          '  first, with commas  \nsecond value\r\n  third  ',
        );

        expect(parsed.entries, <String>[
          'first, with commas',
          'second value',
          'third',
        ]);
        expect(parsed.duplicates, isEmpty);
      },
    );

    test('omits blank lines without cancelling or producing entries', () {
      final parsed = parseNewlineList('\n  \t \nalpha\n\nomega\n  ');

      expect(parsed.entries, <String>['alpha', 'omega']);
      expect(parsed.isBlank, isFalse);
      expect(parseNewlineList(' \n\t\r\n').isBlank, isTrue);
      expect(parseNewlineList(null).isBlank, isTrue);
    });

    test(
      'reports duplicates in first repeated order without dropping entries',
      () {
        final parsed = parseNewlineList('alpha\nbeta\nalpha\ngamma\nbeta');

        expect(parsed.entries, <String>[
          'alpha',
          'beta',
          'alpha',
          'gamma',
          'beta',
        ]);
        expect(parsed.duplicates, <String>['alpha', 'beta']);
        expect(parsed.hasDuplicates, isTrue);
      },
    );

    test('can compare path-derived names case-insensitively', () {
      final parsed = parseNewlineList(
        'Alpha\nalpha\nALPHA',
        caseSensitive: false,
      );

      expect(parsed.entries, <String>['Alpha', 'alpha', 'ALPHA']);
      expect(parsed.duplicates, <String>['alpha']);
    });
  });

  group('parseNewlineKeyValueList', () {
    test('splits on the first equals sign and preserves value text', () {
      final parsed = parseNewlineKeyValueList(
        'TOKEN=abc=def\nHEADER = value with spaces, and commas\nEMPTY=',
      );

      expect(parsed.entries, hasLength(3));
      expect(parsed.entries[0].key, 'TOKEN');
      expect(parsed.entries[0].value, 'abc=def');
      expect(parsed.entries[1].key, 'HEADER');
      expect(parsed.entries[1].value, 'value with spaces, and commas');
      expect(parsed.entries[2].value, isEmpty);
      expect(parsed.errors, isEmpty);
    });

    test(
      'reports malformed and blank-key lines with one-based line numbers',
      () {
        final parsed = parseNewlineKeyValueList('alpha\n=missing-key\nOK=yes');

        expect(parsed.entries.map((entry) => entry.key), <String>['OK']);
        expect(parsed.errors, hasLength(2));
        expect(parsed.errors[0].lineNumber, 1);
        expect(parsed.errors[1].lineNumber, 2);
      },
    );

    test('reports duplicate keys without dropping later entries', () {
      final parsed = parseNewlineKeyValueList('A=1\nB=2\nA=3');

      expect(parsed.entries, hasLength(3));
      expect(parsed.duplicateKeys, <String>['A']);
    });
  });
}
