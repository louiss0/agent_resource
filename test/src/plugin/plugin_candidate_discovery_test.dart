import 'dart:convert';

import 'package:agent_resource/src/pack/pack_configuration.dart';
import 'package:agent_resource/src/pack/pack_models.dart';
import 'package:agent_resource/src/plugin/plugin_candidate_discovery.dart';
import 'package:agent_resource/src/plugin/plugin_catalog_source.dart';
import 'package:agent_resource/src/plugin/plugin_selection.dart';
import 'package:agent_resource/src/plugin/portable_plugin_package_report.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart' show MambaException;
import 'package:test/test.dart';

void main() {
  group('PluginCandidateDiscovery', () {
    late fslib.FileSystem fs;
    late String source;
    late PluginCandidateDiscovery discovery;

    setUp(() {
      fs = MemoryFileSystem(style: FileSystemStyle.posix);
      source = '/source';
      fs.directory(source).createSync();
      discovery = PluginCandidateDiscovery(fileSystem: fs);
    });

    String at(String relative) =>
        relative == '.' ? source : fs.path.join(source, relative);

    void writePlugin(String relative, {String? name}) {
      fs.file(fs.path.join(at(relative), 'plugin.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            r'$schema': portablePluginManifestSchema,
            'name': name ?? fs.path.basename(at(relative)),
          }),
        );
    }

    List<String> roots(List<PluginCandidate> candidates) => [
      for (final candidate in candidates) candidate.root,
    ];

    test('the source root manifest is the single candidate', () {
      writePlugin('.', name: 'root-kit');
      writePlugin('nested-kit');

      final candidates = discovery.discover(
        source,
        const PluginDiscoveryRoot('.'),
      );

      expect(roots(candidates), ['.']);
      expect(candidates.single.manifestName, 'root-kit');
      expect(candidates.single.path, source);
      expect(candidates.single.valid, isTrue);
    });

    test('without a root manifest only immediate children are inspected', () {
      writePlugin('review-kit');
      writePlugin('ship-kit');
      writePlugin('group/deep-kit');
      fs.directory(at('empty')).createSync();
      fs.file(at('README.md')).writeAsStringSync('# Pack');

      final candidates = discovery.discover(
        source,
        const PluginDiscoveryRoot('.'),
      );

      expect(roots(candidates), ['review-kit', 'ship-kit']);
      expect(candidates.map((candidate) => candidate.manifestName), [
        'review-kit',
        'ship-kit',
      ]);
    });

    test('an operator-chosen subdirectory is the only discovery root', () {
      writePlugin('outside-kit');
      writePlugin('plugins/review-kit');
      writePlugin('plugins/group/deep-kit');

      final candidates = discovery.discover(
        source,
        const PluginDiscoveryRoot('plugins'),
      );

      expect(roots(candidates), ['plugins/review-kit']);
    });

    test('a chosen subdirectory with its own manifest is one candidate', () {
      writePlugin('plugins', name: 'collection');
      writePlugin('plugins/review-kit');

      final candidates = discovery.discover(
        source,
        const PluginDiscoveryRoot('plugins'),
      );

      expect(roots(candidates), ['plugins']);
      expect(candidates.single.manifestName, 'collection');
    });

    test('linked children are never traversed', () {
      writePlugin('real/linked-target');
      fs.link(at('linked-kit')).createSync(at('real/linked-target'));
      writePlugin('review-kit');

      final candidates = discovery.discover(
        source,
        const PluginDiscoveryRoot('.'),
      );

      expect(roots(candidates), ['review-kit']);
    });

    test('a linked discovery root refuses', () {
      writePlugin('real/review-kit');
      fs.link(at('plugins')).createSync(at('real'));

      expect(
        () => discovery.discover(source, const PluginDiscoveryRoot('plugins')),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exitCode',
            PackProcessStatus.invalidInput.code,
          ),
        ),
      );
    });

    test('a missing chosen discovery root refuses', () {
      expect(
        () => discovery.discover(source, const PluginDiscoveryRoot('plugins')),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('Plugin discovery root'),
          ),
        ),
      );
    });

    test('an invalid manifest is still inventoried with its diagnostics', () {
      fs.file(fs.path.join(at('broken-kit'), 'plugin.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('{not json');
      writePlugin('review-kit');

      final candidates = discovery.discover(
        source,
        const PluginDiscoveryRoot('.'),
      );

      expect(roots(candidates), ['broken-kit', 'review-kit']);
      final broken = candidates.first;
      expect(broken.valid, isFalse);
      expect(broken.manifestName, isNull);
      expect(broken.report.diagnostics, isNotEmpty);
      expect(candidates.last.valid, isTrue);
    });

    test('declared catalog roots are the whole inventory', () {
      writePlugin('vendor/review-kit');
      writePlugin('ship-kit');

      final candidates = discovery.discover(
        source,
        const DeclaredPluginRoots([
          PluginCatalogEntry('vendor/review-kit'),
          PluginCatalogEntry('missing-kit'),
        ]),
      );

      expect(roots(candidates), ['missing-kit', 'vendor/review-kit']);
      expect(candidates.first.valid, isFalse);
      expect(candidates.last.manifestName, 'review-kit');
    });

    test('a declared root through a link is an invalid candidate', () {
      writePlugin('real/review-kit');
      fs.link(at('vendor')).createSync(at('real'));

      final candidates = discovery.discover(
        source,
        const DeclaredPluginRoots([PluginCatalogEntry('vendor/review-kit')]),
      );

      final linked = candidates.single;
      expect(linked.root, 'vendor/review-kit');
      expect(linked.valid, isFalse);
      expect(linked.manifestName, isNull, reason: 'never read through links');
      expect(
        [for (final diagnostic in linked.report.diagnostics) diagnostic.code],
        ['PLUGIN_ROOT_LINK'],
      );
      expect(
        linked.report.diagnostics.single.message,
        contains('linked alias'),
      );
    });

    test('a linked unselected declared root does not block a selection', () {
      writePlugin('good');
      writePlugin('real/review-kit');
      fs.link(at('vendor')).createSync(at('real'));

      final candidates = discovery.discover(
        source,
        const DeclaredPluginRoots([
          PluginCatalogEntry('good'),
          PluginCatalogEntry('vendor/review-kit'),
        ]),
      );

      expect(roots(candidates), ['good', 'vendor/review-kit']);
      expect(roots(resolvePluginSelection(candidates, ['good'])), ['good']);
      expect(
        () => resolvePluginSelection(candidates, ['vendor/review-kit']),
        throwsA(isA<MambaException>()),
      );
    });

    test('a chosen discovery root inside a Plugin boundary refuses', () {
      writePlugin('kit');
      writePlugin('kit/plugins/inner');

      expect(
        () => discovery.discover(
          source,
          const PluginDiscoveryRoot('kit/plugins'),
        ),
        throwsA(
          isA<MambaException>()
              .having(
                (error) => error.exitCode,
                'exitCode',
                PackProcessStatus.invalidInput.code,
              )
              .having(
                (error) => error.message,
                'message',
                allOf(contains('"kit"'), contains('inside the Plugin')),
              ),
        ),
      );
    });

    test('a source root Plugin encloses a chosen discovery root', () {
      writePlugin('.', name: 'root-kit');
      writePlugin('plugins/inner');

      expect(
        () => discovery.discover(source, const PluginDiscoveryRoot('plugins')),
        throwsA(isA<MambaException>()),
      );
    });

    test('discovery writes nothing', () {
      writePlugin('review-kit');
      fs.file(fs.path.join(at('broken-kit'), 'plugin.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('[]');
      List<String> snapshot() => [
        for (final entity
            in fs.directory('/').listSync(recursive: true, followLinks: false))
          entity.path,
      ]..sort();
      final before = snapshot();

      discovery.discover(source, const PluginDiscoveryRoot('.'));

      expect(snapshot(), before);
    });
  });
}
