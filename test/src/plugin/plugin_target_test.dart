import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/plugin/portable_plugin_package_report.dart';
import 'package:test/test.dart';

void main() {
  group('PluginTargetDescriptor', () {
    test('pins the portable package shape', () {
      final descriptor = PluginTargetDescriptor.of(PluginTarget.portable);

      expect(descriptor.target, PluginTarget.portable);
      expect(descriptor.manifestPath, 'plugin.json');
      expect(descriptor.manifestSchema, portablePluginManifestSchema);
      expect(descriptor.mcpFileName, 'mcp.json');
      expect(descriptor.mcpSchema, portablePluginMcpSchema);
      expect(
        descriptor.manifestFields,
        containsAll(<String>{
          r'$schema',
          'name',
          'version',
          'description',
          'homepage',
          'repository',
          'license',
          'author',
          'keywords',
          'extensions',
        }),
      );
      expect(descriptor.mcpFields, <String>{r'$schema', 'mcpServers'});
      expect(descriptor.harnessExclusiveFields, isEmpty);
      expect(descriptor.harnessExclusiveDirectories, isEmpty);
    });

    test('pins the claude package shape', () {
      final descriptor = PluginTargetDescriptor.of(PluginTarget.claude);

      expect(descriptor.target, PluginTarget.claude);
      expect(descriptor.manifestPath, '.claude-plugin/plugin.json');
      expect(
        descriptor.manifestSchema,
        'https://json.schemastore.org/claude-code-plugin-manifest.json',
      );
      expect(descriptor.mcpFileName, '.mcp.json');
      expect(descriptor.mcpSchema, isNull);
      expect(
        descriptor.manifestFields,
        containsAll(<String>{
          r'$schema',
          'name',
          'version',
          'description',
          'author',
          'homepage',
          'repository',
          'license',
          'keywords',
          'userConfig',
          'commands',
          'agents',
          'hooks',
          'defaultEnabled',
          'engines',
          'dependencies',
          'mcpServers',
          'skills',
        }),
      );
      expect(descriptor.mcpFields, <String>{'mcpServers'});
      expect(descriptor.harnessExclusiveFields, <String>{
        'userConfig',
        'commands',
        'agents',
        'hooks',
        'defaultEnabled',
        'engines',
        'dependencies',
      });
      expect(descriptor.harnessExclusiveDirectories, <String>{
        'commands',
        'agents',
        'hooks',
      });
    });

    test('pins the antigravity package shape', () {
      final descriptor = PluginTargetDescriptor.of(PluginTarget.antigravity);

      expect(descriptor.target, PluginTarget.antigravity);
      expect(descriptor.manifestPath, 'plugin.json');
      expect(
        descriptor.manifestSchema,
        'https://antigravity.google/schemas/v1/plugin.json',
      );
      expect(descriptor.mcpFileName, 'mcp_config.json');
      expect(descriptor.mcpSchema, isNull);
      expect(descriptor.manifestFields, <String>{
        r'$schema',
        'name',
        'displayName',
        'description',
        'version',
        'disabled',
        'logo',
        'suggestedPrompts',
        'skills',
        'author',
        'homepage',
        'repository',
        'license',
        'keywords',
        'extensions',
      });
      expect(descriptor.mcpFields, <String>{'mcpServers'});
      expect(descriptor.harnessExclusiveFields, <String>{
        'displayName',
        'logo',
        'suggestedPrompts',
        'disabled',
      });
      expect(descriptor.harnessExclusiveDirectories, <String>{
        'rules',
        'hooks',
      });
    });
  });

  group('nameError', () {
    final portable = PluginTargetDescriptor.of(PluginTarget.portable);
    final claude = PluginTargetDescriptor.of(PluginTarget.claude);
    final antigravity = PluginTargetDescriptor.of(PluginTarget.antigravity);

    test('portable accepts its documented grammar', () {
      for (final name in <String>[
        'a',
        'demo-plugin',
        'demo.plugin',
        'plugin-1.2.3',
        'x' * 64,
      ]) {
        expect(portable.nameError(name), isNull, reason: name);
      }
    });

    test('portable rejects names outside its documented grammar', () {
      for (final name in <String>[
        '',
        'Demo',
        'demo_plugin',
        '-demo',
        'demo-',
        '.demo',
        'demo.',
        'demo--plugin',
        'demo..plugin',
        'demo plugin',
        'x' * 65,
      ]) {
        expect(portable.nameError(name), isNotNull, reason: name);
      }
    });

    test('claude and antigravity accept strict kebab-case', () {
      for (final descriptor in <PluginTargetDescriptor>[claude, antigravity]) {
        for (final name in <String>[
          'a',
          'demo-plugin',
          'plugin-1-2-3',
          'x' * 64,
        ]) {
          expect(descriptor.nameError(name), isNull, reason: name);
        }
      }
    });

    test('claude and antigravity reject non-kebab-case names', () {
      for (final descriptor in <PluginTargetDescriptor>[claude, antigravity]) {
        for (final name in <String>[
          '',
          'Demo-Plugin',
          'demo_plugin',
          'demo.plugin',
          'demo--plugin',
          '-demo',
          'demo-',
          'demo plugin',
          'demo/plugin',
        ]) {
          expect(descriptor.nameError(name), isNotNull, reason: name);
        }
      }
    });

    test('antigravity enforces the documented 1-64 character bound', () {
      expect(antigravity.nameError('x' * 64), isNull);
      expect(antigravity.nameError('x' * 65), isNotNull);
    });

    test('claude publishes no length bound', () {
      // The manifest reference constrains characters only; no length limit
      // is documented, so only the kebab-case grammar applies.
      expect(claude.nameError('x' * 65), isNull);
    });
  });
}
