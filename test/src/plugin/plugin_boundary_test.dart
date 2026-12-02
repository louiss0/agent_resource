import 'package:agent_resource/src/plugin/plugin_boundary.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  group('Plugin boundary detection', () {
    late fslib.FileSystem fs;
    const source = '/source';

    setUp(() {
      fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory(source).createSync();
    });

    String at(String relative) =>
        fs.path.joinAll([source, if (relative != '.') ...relative.split('/')]);

    void directory(String relative) =>
        fs.directory(at(relative)).createSync(recursive: true);

    void marker(String relative, {String content = 'not json'}) =>
        fs.file(fs.path.join(at(relative), pluginMarkerFileName))
          ..createSync(recursive: true)
          ..writeAsStringSync(content);

    String? enclosing(
      String relative, {
      List<String> declared = const <String>[],
    }) => enclosingPluginRoot(
      sourceRoot: source,
      relativePath: relative,
      fileSystem: fs,
      declaredRoots: declared,
    );

    test('any plugin.json entry is a marker without being parsed', () {
      marker('invalid', content: '{ not a manifest');
      fs
          .directory(fs.path.join(at('as-directory'), pluginMarkerFileName))
          .createSync(recursive: true);
      directory('linked');
      fs
          .link(fs.path.join(at('linked'), pluginMarkerFileName))
          .createSync('/missing/plugin.json');
      directory('plain');

      expect(hasPluginMarker(at('invalid'), fileSystem: fs), isTrue);
      expect(hasPluginMarker(at('as-directory'), fileSystem: fs), isTrue);
      expect(hasPluginMarker(at('linked'), fileSystem: fs), isTrue);
      expect(hasPluginMarker(at('plain'), fileSystem: fs), isFalse);
    });

    test('a marked directory encloses itself and its descendants', () {
      marker('plugins/kit');
      directory('plugins/kit/skills/inner');

      expect(enclosing('plugins/kit'), 'plugins/kit');
      expect(enclosing('plugins/kit/skills/inner'), 'plugins/kit');
      expect(enclosing('plugins/kit/agents/reviewer.md'), 'plugins/kit');
      expect(enclosing('plugins'), isNull);
    });

    test('a root marker encloses every Pack path', () {
      marker('.');

      expect(enclosing('.'), '.');
      expect(enclosing('skills/review'), '.');
    });

    test('the outermost marker wins', () {
      marker('kit');
      marker('kit/inner');

      expect(enclosing('kit/inner/skill'), 'kit');
    });

    test('a declared root encloses its descendants without a marker', () {
      expect(
        enclosing('plugins/kit/skill', declared: ['plugins/kit']),
        'plugins/kit',
      );
      expect(enclosing('plugins/kit-two', declared: ['plugins/kit']), isNull);
      expect(enclosing('anything', declared: ['.']), '.');
    });

    test('a declared root encloses its descendants without regard to case', () {
      expect(enclosing('.codex/config.toml', declared: ['.CODEX']), '.CODEX');
      expect(
        enclosing('plugins/kit/skill', declared: ['Plugins/Kit']),
        'Plugins/Kit',
      );
      expect(enclosing('plugins/kit-two', declared: ['Plugins/Kit']), isNull);
    });

    test('the walk never traverses a link', () {
      marker('real/kit');
      fs.link(at('alias')).createSync(at('real'));

      expect(enclosing('alias/kit/skill'), isNull);
      expect(enclosing('real/kit/skill'), 'real/kit');
    });

    String? contained(String relative) => containedPluginRoot(
      sourceRoot: source,
      relativePath: relative,
      fileSystem: fs,
    );

    test('the shallowest marker below a directory is its contained '
        'Plugin root', () {
      marker('skills/review/assets/kit');
      marker('skills/review/aardvark/deeper/kit');
      directory('skills/review/references');

      expect(contained('skills/review'), 'skills/review/assets/kit');
      expect(contained('skills'), 'skills/review/assets/kit');
      expect(contained('.'), 'skills/review/assets/kit');
    });

    test('a directory does not contain its own marker', () {
      marker('skills/review');

      expect(contained('skills/review'), isNull);
    });

    test('the contained walk never traverses a link', () {
      marker('elsewhere/kit');
      directory('skills/review');
      fs.link(at('skills/review/alias')).createSync(at('elsewhere'));

      expect(contained('skills/review'), isNull);
    });

    test('the contained walk never starts through a linked ancestor', () {
      marker('elsewhere/review/assets/kit');
      directory('skills');
      fs.link(at('skills/shared')).createSync(at('elsewhere'));

      expect(contained('skills/shared/review'), isNull);
      expect(contained('skills/shared'), isNull);
    });

    test('a file or missing path contains no Plugin root', () {
      fs.file(at('prompts/assistant.md')).createSync(recursive: true);

      expect(contained('prompts/assistant.md'), isNull);
      expect(contained('missing'), isNull);
    });

    test('a Pack without markers has no boundaries', () {
      directory('skills/review');

      expect(enclosing('.'), isNull);
      expect(enclosing('skills/review'), isNull);
      expect(enclosing('missing/path'), isNull);
    });
  });
}
