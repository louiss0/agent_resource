import 'package:agent_resource/src/shared/toml_editor.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  group('NarrowTomlEditor', () {
    test('replaces a root key value in place and preserves comments', () {
      final editor = NarrowTomlEditor('model = "o3"  # keep me\n');
      final updated = editor.setValue(null, 'model', 'o4');
      expect(updated.text, 'model = "o4"  # keep me\n');
    });

    test('inserts a missing root key before the first header', () {
      final editor = NarrowTomlEditor('[agents.alpha]\nmodel = "o3"\n');
      final updated = editor.setValue(null, 'model', 'o4');
      expect(updated.text, startsWith('model = "o4"\n[agents.alpha]'));
    });

    test('replaces a section key in place', () {
      final editor = NarrowTomlEditor('[agents.alpha]\nmodel = "o3"\n');
      final updated = editor.setValue(['agents', 'alpha'], 'model', 'o4');
      expect(updated.text, '[agents.alpha]\nmodel = "o4"\n');
    });

    test('inserts a missing key at the end of its section', () {
      final editor = NarrowTomlEditor(
        '[agents.alpha]\nmodel = "o3"\n\n[agents.beta]\n',
      );
      final updated = editor.setValue(['agents', 'alpha'], 'mode', 'fast');
      expect(
        tomlValueAt(parseTomlDocumentStrict(updated.text).toMap(), [
          'agents',
          'alpha',
          'mode',
        ]),
        'fast',
      );
      expect(
        updated.text.indexOf('mode = "fast"'),
        lessThan(updated.text.indexOf('[agents.beta]')),
      );
    });

    test('appends a missing section with its header', () {
      final editor = NarrowTomlEditor('model = "o3"\n');
      final updated = editor.setValue(['agents', 'alpha'], 'model', 'o4');
      expect(updated.text, 'model = "o3"\n[agents.alpha]\nmodel = "o4"\n');
    });

    test('removes a key line entirely', () {
      final editor = NarrowTomlEditor('a = 1\nb = 2\n');
      final updated = editor.removeKey(null, 'a');
      expect(updated.text, 'b = 2\n');
    });

    test('a missing key removal is a no-op', () {
      final editor = NarrowTomlEditor('a = 1\n');
      expect(editor.removeKey(null, 'missing').text, 'a = 1\n');
    });

    test('removes a whole section up to the next header', () {
      final editor = NarrowTomlEditor(
        '[agents.alpha]\nmodel = "o3"\n\n[agents.beta]\nmodel = "o4"\n',
      );
      final updated = editor.removeSection(['agents', 'alpha']);
      expect(updated.text, '[agents.beta]\nmodel = "o4"\n');
    });

    test('refuses documents with duplicate keys at construction', () {
      expect(
        () => NarrowTomlEditor('a = 1\na = 2\n'),
        throwsA(isA<MambaException>()),
      );
    });

    test('refuses multiline strings at construction', () {
      expect(
        () => NarrowTomlEditor('a = """x"""\n'),
        throwsA(isA<MambaException>()),
      );
    });

    test('refuses arrays of tables at construction', () {
      expect(
        () => NarrowTomlEditor('[[agents]]\n'),
        throwsA(isA<MambaException>()),
      );
    });

    test('preserves CRLF newline style on insertion', () {
      final editor = NarrowTomlEditor('[agents.alpha]\r\nmodel = "o3"\r\n');
      final updated = editor.setValue(['agents', 'alpha'], 'mode', 'fast');
      expect(updated.text, contains('mode = "fast"\r\n'));
    });
  });

  group('tomlEncode', () {
    test('encodes scalars, lists and inline tables', () {
      expect(tomlEncode('x'), '"x"');
      expect(tomlEncode(3), '3');
      expect(tomlEncode(true), 'true');
      expect(tomlEncode(['a', 1]), '["a", 1]');
      expect(tomlEncode({'k': 'v'}), '{ "k" = "v" }');
    });
  });

  group('tomlValueAt', () {
    test('walks nested maps', () {
      expect(
        tomlValueAt(
          {
            'a': {
              'b': {'c': 1},
            },
          },
          ['a', 'b', 'c'],
        ),
        1,
      );
      expect(tomlValueAt({'a': 1}, ['missing']), isNull);
    });
  });
}
