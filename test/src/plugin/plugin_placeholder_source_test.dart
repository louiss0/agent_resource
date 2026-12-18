import 'dart:convert';

import 'package:agent_resource/src/plugin/plugin_package_emitter.dart';
import 'package:agent_resource/src/plugin/plugin_placeholder_source.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:test/test.dart';

const _builder = PluginPlaceholderSourceBuilder();
const _emitter = PluginPackageEmitter();

void main() {
  group('placeholder source construction', () {
    test('builds inert skill, agent, and MCP placeholders', () {
      final source = _builder.build(
        name: 'demo-plugin',
        target: PluginTarget.claude,
        description: 'A demo',
        skillNames: <String>['review'],
        agentNames: <String>['reviewer'],
        mcpNames: <String>['server'],
      );

      expect(source.metadata.name, 'demo-plugin');
      expect(source.metadata.description, 'A demo');
      expect(source.authoredSkills, hasLength(1));
      expect(source.agents, hasLength(1));
      expect(source.mcpServers, hasLength(1));

      final skill = source.authoredSkills.single;
      expect(skill.modelInvocable, isFalse);
      final skillBody = utf8.decode(skill.bodyBytes);
      expect(skillBody, contains('PLACEHOLDER'));
      expect(skillBody, contains('not executable'));

      final server = source.mcpServers.single;
      expect(server.command, 'placeholder-server-do-not-run');
      expect(server.env, isEmpty);
      expect(server.args, isEmpty);
    });

    test('placeholder MCP entries name no real executable or endpoint', () {
      final source = _builder.build(
        name: 'demo-plugin',
        target: PluginTarget.portable,
        mcpNames: <String>['server'],
      );
      final server = source.mcpServers.single;
      expect(server.url, isNull);
      expect(server.headers, isEmpty);
      expect(server.command, startsWith('placeholder-'));
      expect(server.command, endsWith('do-not-run'));
    });

    test('placeholder packages emit successfully for every target', () {
      for (final target in PluginTarget.values) {
        final source = _builder.build(
          name: target == PluginTarget.portable ? 'demo.plugin' : 'demo-plugin',
          target: target,
          skillNames: <String>['review'],
          mcpNames: <String>['server'],
        );
        final package = _emitter.emit(source, target);
        final paths = <String>[for (final file in package.files) file.path];
        expect(paths, contains('skills/review/SKILL.md'));
        expect(paths, isNot(contains('agents/reviewer.md')));
      }
    });

    test('omits a blank positional description', () {
      final source = _builder.build(
        name: 'demo-plugin',
        target: PluginTarget.portable,
        description: '',
        skillNames: <String>['review'],
      );
      expect(source.metadata.description, isNull);
    });

    test('refuses agents for the generic target', () {
      expect(
        () => _builder.build(
          name: 'demo.plugin',
          target: PluginTarget.portable,
          agentNames: <String>['reviewer'],
        ),
        throwsA(isA<ArgumentError>()),
      );
    });
  });
}
