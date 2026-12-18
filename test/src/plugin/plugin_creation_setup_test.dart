import 'package:agent_resource/src/plugin/plugin_creation_setup.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:test/test.dart';

void main() {
  group('PluginCreationSetup', () {
    test('orders resources Skills then Agents then MCP with committed entries first', () {
      final setup = PluginCreationSetup(
        packageName: 'demo',
        target: PluginTarget.claude,
        parent: '/workspace',
        destination: '/workspace/demo',
        skillNames: const <String>['flag-skill', 'extra-skill'],
        agentNames: const <String>['flag-agent', 'extra-agent'],
        mcpServerNames: const <String>['flag-mcp', 'extra-mcp'],
        committedSkillCount: 1,
        committedAgentCount: 1,
        committedMcpServerCount: 1,
      );

      expect(
        setup.resourcesInAuthoringOrder.map(
          (resource) =>
              '${resource.type.name}:${resource.name}:${resource.committed}',
        ),
        <String>[
          'skill:flag-skill:true',
          'skill:extra-skill:false',
          'agent:flag-agent:true',
          'agent:extra-agent:false',
          'mcpServer:flag-mcp:true',
          'mcpServer:extra-mcp:false',
        ],
      );
    });

    test('portable is the generic user-facing target and hides agents', () {
      expect(pluginCreationTargetLabel(PluginTarget.portable), 'Generic');
      expect(pluginCreationTargetLabel(PluginTarget.claude), 'Claude');
      expect(
        pluginCreationTargetLabel(PluginTarget.antigravity),
        'Antigravity',
      );
      expect(
        pluginCreationTargetSupportsAgents(PluginTarget.portable),
        isFalse,
      );
      expect(pluginCreationTargetSupportsAgents(PluginTarget.claude), isTrue);
      expect(
        pluginCreationTargetSupportsAgents(PluginTarget.antigravity),
        isTrue,
      );
    });
  });
}
