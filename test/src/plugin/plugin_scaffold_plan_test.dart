import 'dart:convert';

import 'package:agent_resource/src/mcp/mcp_types.dart';
import 'package:agent_resource/src/plugin/plugin_package_emitter.dart';
import 'package:agent_resource/src/plugin/plugin_package_source.dart';
import 'package:agent_resource/src/plugin/plugin_scaffold_plan.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/plugin/remote_snapshot_document.dart';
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

  /// One reviewed remote snapshot manifest for plan tests.
  RemoteSnapshotDocument snapshot({
    String? snapshotId,
    String? resolvedCommit,
  }) => RemoteSnapshotDocument(
    snapshotId: snapshotId ?? 'prs_0123456789abcdef0123456789abcdef',
    createdAt: '2026-01-01T00:00:00.000Z',
    expiresAt: '2026-01-01T12:00:00.000Z',
    source: <String, Object?>{
      'provider': 'github',
      'profile': 'github.com',
      'deployment': 'github.com',
      'repository': <String, Object?>{'id': '42', 'path': 'acme/widgets'},
      'selector': <String, Object?>{'kind': 'branch', 'name': 'main'},
      'resolvedCommit':
          resolvedCommit ?? 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    },
    content: RemoteStagedContent(
      files: <String, RemoteStagedFileDigest>{
        'SKILL.md': RemoteStagedFileDigest(sha256: 'b' * 64, byteLength: 12),
      },
      directories: const <String>[],
      totalBytes: 12,
    ),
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

    test('remote snapshot observations fold into the plan identity', () {
      final package = emit();
      PluginScaffoldPlan build({
        List<RemoteSnapshotDocument> remote = const [],
      }) => PluginScaffoldPlan.build(
        destination: '/out/demo-plugin',
        target: PluginTarget.portable,
        package: package,
        remoteSnapshots: remote,
      );

      final withoutRemote = build();
      final withRemote = build(remote: <RemoteSnapshotDocument>[snapshot()]);
      final replanned = build(remote: <RemoteSnapshotDocument>[snapshot()]);

      expect(withRemote.planId, isNot(equals(withoutRemote.planId)));
      expect(replanned.planId, equals(withRemote.planId));

      // An advanced remote pin is a different reviewed snapshot.
      final advanced = build(
        remote: <RemoteSnapshotDocument>[snapshot(resolvedCommit: 'c' * 40)],
      );
      expect(advanced.planId, isNot(equals(withRemote.planId)));

      // A different snapshot identity over the same pin is also drift.
      final otherId = build(
        remote: <RemoteSnapshotDocument>[
          snapshot(snapshotId: 'prs_fedcba9876543210fedcba9876543210'),
        ],
      );
      expect(otherId.planId, isNot(equals(withRemote.planId)));
    });

    test('remote observations carry the snapshot id, digest and source', () {
      final plan = PluginScaffoldPlan.build(
        destination: '/out/demo-plugin',
        target: PluginTarget.portable,
        package: emit(),
        remoteSnapshots: <RemoteSnapshotDocument>[snapshot()],
      );

      expect(plan.remote, hasLength(1));
      final observation = plan.remote.single;
      expect(observation.snapshotId, 'prs_0123456789abcdef0123456789abcdef');
      expect(observation.digest, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(observation.source['resolvedCommit'], 'a' * 40);
    });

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
