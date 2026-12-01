import 'package:agent_resource/src/pack/pack_configuration.dart';
import 'package:agent_resource/src/pack/pack_models.dart';
import 'package:agent_resource/src/plugin/plugin_catalog_source.dart';
import 'package:mamba/mamba.dart' show MambaException;
import 'package:test/test.dart';

void main() {
  group('resolvePluginCandidateSource', () {
    SourceCatalog catalogOf(String body) =>
        PackConfiguration.parse('schema_version = 1\n$body').catalog;

    test('a declared catalog yields exactly its Plugin roots', () {
      final source = resolvePluginCandidateSource(
        catalogOf(r'''
[[catalog.plugins]]
path = "plugins/review-kit"
[[catalog.plugins]]
path = "vendor/ship-kit"
'''),
      );

      expect(source, isA<DeclaredPluginRoots>());
      expect(
        (source as DeclaredPluginRoots).entries.map((entry) => entry.path),
        ['plugins/review-kit', 'vendor/ship-kit'],
      );
    });

    test('a declared catalog without Plugin entries yields no roots', () {
      for (final body in [
        '[[catalog.skills]]\npath = "skills/review"\n',
        '[catalog]\nplugins = []\n',
      ]) {
        final source = resolvePluginCandidateSource(catalogOf(body));

        expect(source, isA<DeclaredPluginRoots>(), reason: body);
        expect((source as DeclaredPluginRoots).entries, isEmpty);
      }
    });

    test('a declared catalog refuses a Plugin discovery-root override', () {
      final catalog = catalogOf('[catalog]\nplugins = []\n');

      expect(
        () => resolvePluginCandidateSource(catalog, discoveryRoot: 'plugins'),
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
                contains('declared Pack catalog'),
              ),
        ),
      );
    });

    test('without a declared catalog discovery starts at the source root', () {
      for (final catalog in [null, catalogOf('')]) {
        final source = resolvePluginCandidateSource(catalog);

        expect(source, isA<PluginDiscoveryRoot>());
        expect((source as PluginDiscoveryRoot).relativeRoot, '.');
      }
    });

    test('without a declared catalog the operator may choose the root', () {
      final source = resolvePluginCandidateSource(
        null,
        discoveryRoot: 'plugins',
      );

      expect((source as PluginDiscoveryRoot).relativeRoot, 'plugins');
    });
  });
}
