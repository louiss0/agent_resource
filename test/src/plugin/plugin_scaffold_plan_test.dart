import 'dart:convert';

import 'package:agent_resource/src/mcp/mcp_types.dart';
import 'package:agent_resource/src/plugin/plugin_package_emitter.dart';
import 'package:agent_resource/src/plugin/plugin_package_source.dart';
import 'package:agent_resource/src/plugin/plugin_scaffold_plan.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:test/test.dart';

void main() {
  PluginEmittedPackage emit({
    PluginTarget target = PluginTarget.portable,
    String name = 'demo-plugin',
    List<PluginMcpServer> servers = const <PluginMcpServer>[],
  }) => const PluginPackageEmitter().emit(
    PluginPackageSource(
      metadata: PluginMetadata(name: name),
      mcpServers: servers,
    ),
    target,
  );

  group('PluginScaffoldPlan', () {
    test(
      'plan identity is a stable digest of destination, target and bytes',
      () {
        final package = emit();
        final first = PluginScaffoldPlan.build(
          destination: '/out/demo-plugin',
          target: PluginTarget.portable,
          package: package,
        );
        final second = PluginScaffoldPlan.build(
          destination: '/out/demo-plugin',
          target: PluginTarget.portable,
          package: emit(),
        );

        expect(
          first.planId,
          matches(RegExp(r'^plugin-scaffold-[0-9a-f]{64}$')),
        );
        expect(second.planId, equals(first.planId));

        final moved = PluginScaffoldPlan.build(
          destination: '/elsewhere/demo-plugin',
          target: PluginTarget.portable,
          package: package,
        );
        expect(moved.planId, isNot(equals(first.planId)));

        final retargeted = PluginScaffoldPlan.build(
          destination: '/out/demo-plugin',
          target: PluginTarget.claude,
          package: emit(target: PluginTarget.claude),
        );
        expect(retargeted.planId, isNot(equals(first.planId)));
      },
    );

    test('file observations carry path, byte length and sha256', () {
      final plan = PluginScaffoldPlan.build(
        destination: '/out/demo-plugin',
        target: PluginTarget.portable,
        package: emit(),
      );

      expect(plan.files, hasLength(1));
      final observation = plan.files.single;
      expect(observation.path, 'plugin.json');
      expect(observation.byteLength, greaterThan(0));
      expect(observation.sha256, matches(RegExp(r'^[0-9a-f]{64}$')));
    });

    test('displayContent is byte-exact except redacted MCP secrets', () {
      final plan = PluginScaffoldPlan.build(
        destination: '/out/demo-plugin',
        target: PluginTarget.portable,
        package: emit(
          servers: <PluginMcpServer>[
            PluginMcpServer(
              name: 'tools',
              transport: McpTransport.stdio,
              command: 'node',
              env: const <String, String>{'API_TOKEN': 's3cr3t'},
            ),
            PluginMcpServer(
              name: 'remote',
              transport: McpTransport.http,
              url: 'https://mcp.example.com',
              headers: const <String, String>{'Authorization': 'Bearer xyz'},
            ),
          ],
        ),
      );

      final content = plan.displayContent;
      expect(content.keys, containsAll(<String>['plugin.json', 'mcp.json']));
      expect(content['plugin.json'], contains('"name": "demo-plugin"'));

      final mcp = content['mcp.json']!;
      expect(mcp, isNot(contains('s3cr3t')));
      expect(mcp, isNot(contains('Bearer xyz')));
      expect(mcp, contains('API_TOKEN'));
      expect(mcp, contains('Authorization'));
      expect(mcp, contains('redacted'));
      // The emitted bytes themselves still carry the configured values.
      final emitted = utf8.decode(
        plan.package.files.firstWhere((f) => f.path == 'mcp.json').bytes,
      );
      expect(emitted, contains('s3cr3t'));
      expect(emitted, contains('Bearer xyz'));
    });
  });
}
