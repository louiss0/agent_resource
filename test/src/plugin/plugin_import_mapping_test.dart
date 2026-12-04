import 'dart:convert';

import 'package:agent_resource/src/mcp/mcp_types.dart';
import 'package:agent_resource/src/plugin/plugin_import_inventory.dart';
import 'package:agent_resource/src/plugin/plugin_import_mapping.dart';
import 'package:agent_resource/src/plugin/plugin_import_model.dart';
import 'package:agent_resource/src/plugin/plugin_package_emitter.dart';
import 'package:agent_resource/src/plugin/plugin_package_source.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

/// The spec §8 golden evidence for the import mapping contract: one native
/// fixture per documented source profile (claude, codex, pi, antigravity),
/// each mapped through the E/O/R matrix and emitted for every package
/// target, plus the safety refusals every mapping layer owes.
void main() {
  late MemoryFileSystem fs;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/sources').createSync(recursive: true);
  });

  void write(String path, String content) {
    fs.directory(fs.path.dirname(path)).createSync(recursive: true);
    fs.file(path).writeAsStringSync(content);
  }

  PluginImportSource mcpSource(McpHarness profile, String path) =>
      PluginImportSource(
        id: 'src1',
        form: PluginImportSourceForm.mcpFile,
        path: path,
        profile: profile,
      );

  Future<PluginImportInventory> inventoryOf(PluginImportSource source) =>
      PluginImportInventoryEngine(fileSystem: fs).inventory(source);

  Future<PluginMcpImportResult> mapMcp(
    PluginMcpInventoryEntry entry,
    PluginImportSource source,
    PluginTarget target, {
    Future<bool> Function(String label)? confirm,
    List<String>? asked,
  }) => mapPluginMcpImport(
    entry: entry,
    source: source,
    target: target,
    fileSystem: fs,
    confirm: (label) async {
      asked?.add(label);
      return confirm == null ? true : confirm(label);
    },
  );

  /// Emits [result]'s server and supporting files for [target] and returns
  /// the target's MCP file entry for [serverName] as a decoded map.
  Map<String, Object?> emittedEntry(
    PluginMcpImportResult result,
    PluginTarget target,
    String serverName,
  ) {
    final package = const PluginPackageEmitter().emit(
      PluginPackageSource(
        metadata: const PluginMetadata(name: 'demo-plugin'),
        mcpServers: <PluginMcpServer>[
          if (result.server != null) result.server!,
        ],
        supportingFiles: result.supportingFiles,
      ),
      target,
    );
    final mcpPath = PluginTargetDescriptor.of(target).mcpFileName;
    final file = package.files.firstWhere((file) => file.path == mcpPath);
    final document =
        jsonDecode(utf8.decode(file.bytes))! as Map<String, Object?>;
    return (document['mcpServers']! as Map<String, Object?>)[serverName]!
        as Map<String, Object?>;
  }

  /// The shared stdio expectations: the `./`-relative command was relocated
  /// into `mcp/<key>/`, literal env values were policy-omitted, portable
  /// placeholders carried, and `cwd` — when the profile documents one — was
  /// omitted only after the operator approved.
  void expectStdioMapping(
    PluginMcpImportResult result,
    PluginTarget target, {
    required bool cwdReviewed,
    String reason = '',
  }) {
    expect(result.report.outcome, 'imported', reason: reason);
    final server = result.server!;
    expect(server.name, 'local-tools', reason: reason);
    expect(server.transport, McpTransport.stdio, reason: reason);
    expect(server.command, './mcp/local-tools/bin/tool', reason: reason);
    expect(server.args, <String>['--serve', 'fast'], reason: reason);
    expect(server.env, <String, String>{
      'ROOT_DIR': r'${PLUGIN_ROOT}/data',
    }, reason: reason);
    expect(server.cwd, isNull, reason: reason);
    expect(result.supportingFiles, hasLength(1), reason: reason);
    expect(
      result.supportingFiles.single.path,
      'mcp/local-tools/bin/tool',
      reason: reason,
    );
    expect(
      utf8.decode(result.supportingFiles.single.bytes),
      '#!/bin/sh\nexit 0\n',
      reason: reason,
    );
    final rows = <String, PluginImportFieldRecord>{
      for (final row in result.report.fields) row.sourcePath: row,
    };
    expect(
      rows['command']!.outcome,
      PluginImportFieldOutcome.translated,
      reason: reason,
    );
    expect(rows['command']!.reason, 'bundled-path-relocated', reason: reason);
    expect(
      rows['env.TOKEN']!.outcome,
      PluginImportFieldOutcome.policyOmitted,
      reason: reason,
    );
    expect(
      rows['env.ROOT_DIR']!.outcome,
      PluginImportFieldOutcome.represented,
      reason: reason,
    );
    if (cwdReviewed) {
      expect(
        rows['cwd']!.outcome,
        PluginImportFieldOutcome.omittedAfterReview,
        reason: reason,
      );
      expect(rows['cwd']!.decision, 'operator:approve', reason: reason);
      expect(result.report.approvals, contains('omit:cwd'), reason: reason);
      expect(
        result.report.dependencies.leftBehind,
        contains('cwd'),
        reason: reason,
      );
    }
    expect(
      result.report.approvals,
      contains('relocate:mcp/local-tools/bin/tool'),
      reason: reason,
    );
    // The emitted package entry follows the target's documented shape.
    expect(
      emittedEntry(result, target, 'local-tools'),
      <String, Object?>{
        if (target != PluginTarget.antigravity) 'type': 'stdio',
        'command': './mcp/local-tools/bin/tool',
        'args': <String>['--serve', 'fast'],
        'env': <String, String>{'ROOT_DIR': r'${PLUGIN_ROOT}/data'},
      },
      reason: reason,
    );
    // Credential hygiene: the literal env value reaches no report or byte.
    expect(
      jsonEncode(result.report.toJson()),
      isNot(contains('literal-secret-value')),
      reason: reason,
    );
  }

  /// The shared http expectations: the endpoint is carried under the
  /// target's key (`url`, or `serverUrl` for antigravity), the `type`
  /// member follows each target's transport spelling, and the literal
  /// header value is policy-omitted.
  void expectHttpMapping(
    PluginMcpImportResult result,
    PluginTarget target, {
    required String sourceEndpointPath,
    required bool sourceDeclaresType,
    String reason = '',
  }) {
    expect(result.report.outcome, 'imported', reason: reason);
    final server = result.server!;
    expect(server.name, 'web', reason: reason);
    expect(server.transport, McpTransport.http, reason: reason);
    expect(server.url, 'https://api.example.com/mcp', reason: reason);
    expect(server.headers, isEmpty, reason: reason);
    expect(result.supportingFiles, isEmpty, reason: reason);
    final rows = <String, PluginImportFieldRecord>{
      for (final row in result.report.fields) row.sourcePath: row,
    };
    final endpointRow = rows[sourceEndpointPath]!;
    if (target == PluginTarget.antigravity) {
      expect(
        endpointRow.outcome,
        sourceEndpointPath == 'serverUrl'
            ? PluginImportFieldOutcome.represented
            : PluginImportFieldOutcome.translated,
        reason: reason,
      );
      expect(endpointRow.targetPath, 'serverUrl', reason: reason);
    } else {
      expect(
        endpointRow.outcome,
        sourceEndpointPath == 'url'
            ? PluginImportFieldOutcome.represented
            : PluginImportFieldOutcome.translated,
        reason: reason,
      );
      expect(endpointRow.targetPath, 'url', reason: reason);
    }
    if (sourceDeclaresType) {
      final typeRow = rows['type']!;
      switch (target) {
        case PluginTarget.portable:
          expect(typeRow.outcome, PluginImportFieldOutcome.translated);
          expect(typeRow.decision, 'native:http-type');
        case PluginTarget.claude:
          expect(typeRow.outcome, PluginImportFieldOutcome.represented);
        case PluginTarget.antigravity:
          expect(typeRow.outcome, PluginImportFieldOutcome.policyOmitted);
          expect(typeRow.decision, 'policy:target-has-no-type-member');
      }
    } else {
      expect(rows.containsKey('type'), isFalse, reason: reason);
    }
    expect(
      result.report.fields.any(
        (row) =>
            row.outcome == PluginImportFieldOutcome.policyOmitted &&
            row.sourcePath.endsWith('X-Key'),
      ),
      isTrue,
      reason: reason,
    );
    expect(
      emittedEntry(result, target, 'web'),
      switch (target) {
        PluginTarget.portable => <String, Object?>{
          'type': 'streamable-http',
          'url': 'https://api.example.com/mcp',
        },
        PluginTarget.claude => <String, Object?>{
          'type': 'http',
          'url': 'https://api.example.com/mcp',
        },
        PluginTarget.antigravity => <String, Object?>{
          'serverUrl': 'https://api.example.com/mcp',
        },
      },
      reason: reason,
    );
    expect(
      jsonEncode(result.report.toJson()),
      isNot(contains('literal-header-secret')),
      reason: reason,
    );
  }

  /// The native documents shared by the per-profile fixtures: one stdio
  /// entry whose `./`-relative command relocates, one http entry, and —
  /// for the profiles whose field matrix documents it — a `cwd` member.
  const claudeDocument = '''
{"mcpServers": {
  "local-tools": {
    "type": "stdio",
    "command": "./bin/tool",
    "args": ["--serve", "fast"],
    "env": {"TOKEN": "literal-secret-value",
            "ROOT_DIR": "\${PLUGIN_ROOT}/data"}
  },
  "web": {
    "type": "http",
    "url": "https://api.example.com/mcp",
    "headers": {"X-Key": "literal-header-secret"}
  }
},
"projects": {
  "/work/project": {
    "mcpServers": {
      "local-tool": {"type": "stdio", "command": "helper"}
    }
  }
}}
''';

  const codexDocument = '''
[mcp_servers.local-tools]
type = "stdio"
command = "./bin/tool"
args = ["--serve", "fast"]
cwd = "/work/dir"
env = { TOKEN = "literal-secret-value",
        ROOT_DIR = "\${PLUGIN_ROOT}/data" }

[mcp_servers.web]
type = "http"
url = "https://api.example.com/mcp"
http_headers = { "X-Key" = "literal-header-secret" }
''';

  const piDocument = '''
{"mcpServers": {
  "local-tools": {
    "type": "stdio",
    "command": "./bin/tool",
    "args": ["--serve", "fast"],
    "env": {"TOKEN": "literal-secret-value",
            "ROOT_DIR": "\${PLUGIN_ROOT}/data"},
    "cwd": "/work/dir"
  },
  "web": {
    "type": "http",
    "url": "https://api.example.com/mcp",
    "headers": {"X-Key": "literal-header-secret"}
  }
}}
''';

  const antigravityDocument = '''
{"mcpServers": {
  "local-tools": {
    "command": "./bin/tool",
    "args": ["--serve", "fast"],
    "env": {"TOKEN": "literal-secret-value",
            "ROOT_DIR": "\${PLUGIN_ROOT}/data"},
    "cwd": "/work/dir"
  },
  "web": {
    "serverUrl": "https://api.example.com/mcp",
    "headers": {"X-Key": "literal-header-secret"}
  }
}}
''';

  /// Stages the `./bin/tool` command dependency the fixtures reference.
  void stageCommandDependency() {
    write('/sources/bin/tool', '#!/bin/sh\nexit 0\n');
  }

  group('MCP import mapping per source profile', () {
    test('claude profile equivalents map and emit per target', () async {
      write('/sources/.mcp.json', claudeDocument);
      stageCommandDependency();
      final source = mcpSource(McpHarness.claude, '/sources/.mcp.json');
      final inventory = await inventoryOf(source);
      // Claude projects entries are inventoried under their local document
      // identity.
      expect(
        inventory.mcpEntries.map((entry) => entry.identity),
        containsAll(<String>[
          'mcp:src1:main:local-tools',
          'mcp:src1:main:web',
          'mcp:src1:local:/work/project:local-tool',
        ]),
      );
      final entries = <String, PluginMcpInventoryEntry>{
        for (final entry in inventory.mcpEntries) entry.key: entry,
      };
      for (final target in PluginTarget.values) {
        final reason = 'target ${target.name}';
        // Claude's field matrix has no cwd member: nothing to review.
        final stdio = await mapMcp(
          entries['local-tools']!,
          source,
          target,
        );
        expectStdioMapping(stdio, target, cwdReviewed: false, reason: reason);
        final http = await mapMcp(entries['web']!, source, target);
        expectHttpMapping(
          http,
          target,
          sourceEndpointPath: 'url',
          sourceDeclaresType: true,
          reason: reason,
        );
      }
    });

    test('codex profile equivalents map and emit per target', () async {
      write('/sources/config.toml', codexDocument);
      stageCommandDependency();
      final source = mcpSource(McpHarness.codex, '/sources/config.toml');
      final inventory = await inventoryOf(source);
      final entries = <String, PluginMcpInventoryEntry>{
        for (final entry in inventory.mcpEntries) entry.key: entry,
      };
      for (final target in PluginTarget.values) {
        final reason = 'target ${target.name}';
        final stdio = await mapMcp(
          entries['local-tools']!,
          source,
          target,
        );
        expectStdioMapping(stdio, target, cwdReviewed: true, reason: reason);
        final http = await mapMcp(entries['web']!, source, target);
        expectHttpMapping(
          http,
          target,
          sourceEndpointPath: 'url',
          sourceDeclaresType: true,
          reason: reason,
        );
      }
    });

    test('pi profile equivalents map and emit per target', () async {
      write('/sources/mcp.json', piDocument);
      stageCommandDependency();
      final source = mcpSource(McpHarness.pi, '/sources/mcp.json');
      final inventory = await inventoryOf(source);
      final entries = <String, PluginMcpInventoryEntry>{
        for (final entry in inventory.mcpEntries) entry.key: entry,
      };
      for (final target in PluginTarget.values) {
        final reason = 'target ${target.name}';
        final stdio = await mapMcp(
          entries['local-tools']!,
          source,
          target,
        );
        expectStdioMapping(stdio, target, cwdReviewed: true, reason: reason);
        final http = await mapMcp(entries['web']!, source, target);
        expectHttpMapping(
          http,
          target,
          sourceEndpointPath: 'url',
          sourceDeclaresType: true,
          reason: reason,
        );
      }
    });

    test('antigravity profile equivalents map and emit per target', () async {
      write('/sources/mcp_config.json', antigravityDocument);
      stageCommandDependency();
      final source = mcpSource(
        McpHarness.antigravity,
        '/sources/mcp_config.json',
      );
      final inventory = await inventoryOf(source);
      final entries = <String, PluginMcpInventoryEntry>{
        for (final entry in inventory.mcpEntries) entry.key: entry,
      };
      for (final target in PluginTarget.values) {
        final reason = 'target ${target.name}';
        final stdio = await mapMcp(
          entries['local-tools']!,
          source,
          target,
        );
        expectStdioMapping(stdio, target, cwdReviewed: true, reason: reason);
        final http = await mapMcp(entries['web']!, source, target);
        expectHttpMapping(
          http,
          target,
          sourceEndpointPath: 'serverUrl',
          sourceDeclaresType: false,
          reason: reason,
        );
      }
    });
  });

  group('MCP import mapping refusals and reviews', () {
    test('refusing the cwd omission refuses the whole entry', () async {
      write('/sources/mcp.json', piDocument);
      stageCommandDependency();
      final source = mcpSource(McpHarness.pi, '/sources/mcp.json');
      final inventory = await inventoryOf(source);
      final entry = inventory.mcpEntries.firstWhere(
        (candidate) => candidate.key == 'local-tools',
      );
      final asked = <String>[];
      final result = await mapMcp(
        entry,
        source,
        PluginTarget.portable,
        confirm: (label) async => !label.contains('working directory'),
        asked: asked,
      );

      expect(result.server, isNull);
      expect(result.report.outcome, 'refused');
      expect(
        result.report.refusals,
        contains('cwd: operator-refused-cwd-omission'),
      );
      expect(
        result.report.fields.any(
          (row) =>
              row.sourcePath == 'cwd' &&
              row.outcome == PluginImportFieldOutcome.refused &&
              row.reason == 'operator-refused-cwd-omission',
        ),
        isTrue,
      );
      // The relocation review ran first and was approved; the refused cwd
      // stopped the entry before publication.
      expect(asked, hasLength(2));
      expect(asked.last, contains('working directory'));
    });

    test('declining the relocation refuses the entry', () async {
      write('/sources/.mcp.json', claudeDocument);
      stageCommandDependency();
      final source = mcpSource(McpHarness.claude, '/sources/.mcp.json');
      final inventory = await inventoryOf(source);
      final entry = inventory.mcpEntries.firstWhere(
        (candidate) => candidate.key == 'local-tools',
      );
      final result = await mapMcp(
        entry,
        source,
        PluginTarget.portable,
        confirm: (_) async => false,
      );

      expect(result.server, isNull);
      expect(result.report.outcome, 'refused');
      expect(
        result.report.refusals,
        contains('command: operator-declined-relocation'),
      );
    });

    test('a ./ command escaping the source refuses without asking', () async {
      write(
        '/sources/.mcp.json',
        '{"mcpServers": {"evil": {'
        '"type": "stdio", "command": "./../escape"}}}',
      );
      final source = mcpSource(McpHarness.claude, '/sources/.mcp.json');
      final inventory = await inventoryOf(source);
      final asked = <String>[];
      final result = await mapMcp(
        inventory.mcpEntries.single,
        source,
        PluginTarget.portable,
        asked: asked,
      );

      expect(result.server, isNull);
      expect(result.report.outcome, 'refused');
      expect(
        result.report.refusals,
        contains('command: command-path-escapes-the-source'),
      );
      // Unconditional refusals are never questions.
      expect(asked, isEmpty);
    });

    test('a ./ command dependency that is a link refuses without asking', () async {
      write('/sources/.mcp.json', claudeDocument);
      fs.directory('/sources/bin').createSync(recursive: true);
      fs.link('/sources/bin/tool').createSync('/etc/hostname');
      final source = mcpSource(McpHarness.claude, '/sources/.mcp.json');
      final inventory = await inventoryOf(source);
      final entry = inventory.mcpEntries.firstWhere(
        (candidate) => candidate.key == 'local-tools',
      );
      final asked = <String>[];
      final result = await mapMcp(
        entry,
        source,
        PluginTarget.portable,
        asked: asked,
      );

      expect(result.server, isNull);
      expect(result.report.outcome, 'refused');
      expect(
        result.report.refusals,
        contains('command: command-dependency-is-a-link'),
      );
      expect(asked, isEmpty);
    });

    test('a missing ./ command dependency refuses without asking', () async {
      write('/sources/.mcp.json', claudeDocument);
      final source = mcpSource(McpHarness.claude, '/sources/.mcp.json');
      final inventory = await inventoryOf(source);
      final entry = inventory.mcpEntries.firstWhere(
        (candidate) => candidate.key == 'local-tools',
      );
      final result = await mapMcp(
        entry,
        source,
        PluginTarget.portable,
      );

      expect(result.server, isNull);
      expect(result.report.outcome, 'refused');
      expect(
        result.report.refusals,
        contains('command: unresolved-required-path-dependency'),
      );
    });

    test('credential and reference material refuses without asking', () async {
      write(
        '/sources/.mcp.json',
        '{"mcpServers": {'
        '"bad-env": {"type": "stdio", "command": "node",'
        ' "env": {"REF": "\${HOME}"}},'
        '"bad-endpoint": {"type": "http",'
        ' "url": "https://user:pw@example.com/mcp"}}}',
      );
      final source = mcpSource(McpHarness.claude, '/sources/.mcp.json');
      final inventory = await inventoryOf(source);
      final asked = <String>[];
      final entries = <String, PluginMcpInventoryEntry>{
        for (final entry in inventory.mcpEntries) entry.key: entry,
      };
      final envResult = await mapMcp(
        entries['bad-env']!,
        source,
        PluginTarget.portable,
        asked: asked,
      );
      expect(envResult.server, isNull);
      expect(envResult.report.outcome, 'refused');
      expect(
        envResult.report.refusals,
        contains('env.REF: environment-reference-has-no-portable-meaning'),
      );

      final endpointResult = await mapMcp(
        entries['bad-endpoint']!,
        source,
        PluginTarget.portable,
        asked: asked,
      );
      expect(endpointResult.server, isNull);
      expect(endpointResult.report.outcome, 'refused');
      expect(
        endpointResult.report.refusals,
        contains(
          'url: endpoint-carries-query-userinfo-or-fragment-material',
        ),
      );
      expect(asked, isEmpty);
    });

    test('codex env_vars forwarding refuses the entry unconditionally', () async {
      write(
        '/sources/config.toml',
        '[mcp_servers.forwarded]\n'
        'command = "node"\n'
        'env_vars = ["API_TOKEN"]\n',
      );
      final source = mcpSource(McpHarness.codex, '/sources/config.toml');
      final inventory = await inventoryOf(source);
      final asked = <String>[];
      final result = await mapMcp(
        inventory.mcpEntries.single,
        source,
        PluginTarget.portable,
        asked: asked,
      );

      expect(result.server, isNull);
      expect(result.report.outcome, 'refused');
      expect(
        result.report.refusals,
        contains(
          'env_vars: native-reference-forwarding-has-no-portable-meaning',
        ),
      );
      expect(asked, isEmpty);
    });

    test(
      'codex env_http_headers forwarding refuses the entry unconditionally',
      () async {
        write(
          '/sources/config.toml',
          '[mcp_servers.forwarded]\n'
          'type = "http"\n'
          'url = "https://example.com/mcp"\n'
          'env_http_headers = { "Authorization" = "API_TOKEN" }\n',
        );
        final source = mcpSource(McpHarness.codex, '/sources/config.toml');
        final inventory = await inventoryOf(source);
        final asked = <String>[];
        final result = await mapMcp(
          inventory.mcpEntries.single,
          source,
          PluginTarget.portable,
          asked: asked,
        );

        expect(result.server, isNull);
        expect(result.report.outcome, 'refused');
        expect(
          result.report.refusals,
          contains(
            'env_http_headers: '
            'native-reference-forwarding-has-no-portable-meaning',
          ),
        );
        expect(asked, isEmpty);
      },
    );

    test(
      'adversarial env values carry only portable placeholders',
      () async {
        write(
          '/sources/mcp.json',
          '{"mcpServers": {"local-tools": {'
          '"type": "stdio", "command": "node",'
          ' "env": {'
          '"ROOT": "\${PLUGIN_ROOT}",'
          ' "DATA": "\${PLUGIN_DATA}/state",'
          ' "MARKER": "<redacted>",'
          ' "MULTILINE": "line1\\nline2",'
          ' "UNICODE": "key-\u{1F511}-value"}}}}',
        );
        final source = mcpSource(McpHarness.pi, '/sources/mcp.json');
        final inventory = await inventoryOf(source);
        final result = await mapMcp(
          inventory.mcpEntries.single,
          source,
          PluginTarget.portable,
        );

        expect(result.server, isNotNull);
        expect(result.server!.env, <String, String>{
          'ROOT': r'${PLUGIN_ROOT}',
          'DATA': r'${PLUGIN_DATA}/state',
        });
        final emitted = emittedEntry(result, PluginTarget.portable, 'local-tools');
        expect(emitted['env'], <String, String>{
          'ROOT': r'${PLUGIN_ROOT}',
          'DATA': r'${PLUGIN_DATA}/state',
        });
        final reportJson = jsonEncode(result.report.toJson());
        for (final value in <String>[
          'line1',
          'line2',
          '<redacted>',
          '🔑',
        ]) {
          expect(reportJson, isNot(contains(value)), reason: value);
        }
        // The three literal values were policy-omitted, never asked about.
        expect(
          result.report.fields.where(
            (row) => row.outcome == PluginImportFieldOutcome.policyOmitted,
          ),
          hasLength(3), // MARKER, MULTILINE, UNICODE
        );
      },
    );
  });

  group('Skill import mapping safety', () {
    PluginImportSource skillSource(String path) => PluginImportSource(
      id: 'src1',
      form: PluginImportSourceForm.skillDirectory,
      path: path,
    );

    PluginSkillInventoryEntry entryFor(String directory) =>
        PluginSkillInventoryEntry(
          identity: 'skill:src1:reviewer',
          sourceId: 'src1',
          relativePath: 'reviewer',
          packageName: 'reviewer',
          directory: directory,
          eligible: true,
        );

    test('a linked entry inside the Skill tree refuses the import', () async {
      write('/sources/reviewer/SKILL.md', '---\nname: reviewer\n---\n');
      write('/sources/reviewer/references/api.md', '# API\n');
      fs
          .link('/sources/reviewer/references/secret.md')
          .createSync('/etc/hostname');
      final source = skillSource('/sources/reviewer');

      final result = await mapPluginSkillImport(
        entry: entryFor('/sources/reviewer'),
        source: source,
        fileSystem: fs,
        confirm: (_) async => true,
      );

      expect(result.skill, isNull);
      expect(result.report.outcome, 'refused');
      expect(
        result.report.refusals.single,
        contains('link or special entry'),
      );
    });

    test('an oversize Skill file refuses the import', () async {
      write('/sources/reviewer/SKILL.md', '---\nname: reviewer\n---\n');
      final big = fs.file('/sources/reviewer/references/big.bin');
      big.createSync(recursive: true);
      big.writeAsBytesSync(
        List<int>.filled(pluginImportMaxFileBytes + 1, 0),
      );

      final result = await mapPluginSkillImport(
        entry: entryFor('/sources/reviewer'),
        source: skillSource('/sources/reviewer'),
        fileSystem: fs,
        confirm: (_) async => true,
      );

      expect(result.skill, isNull);
      expect(result.report.outcome, 'refused');
      expect(
        result.report.refusals.single,
        contains('exceeds the file-size budget'),
      );
    });

    test('a Skill tree beyond the depth budget refuses the import', () async {
      write('/sources/reviewer/SKILL.md', '---\nname: reviewer\n---\n');
      // pluginImportMaxDepth is 16: seventeen nested directories exceed it.
      var directory = '/sources/reviewer';
      for (var index = 0; index <= pluginImportMaxDepth; index++) {
        directory = '$directory/d$index';
        fs.directory(directory).createSync(recursive: true);
      }
      fs.file('$directory/leaf.txt').writeAsStringSync('x');

      final result = await mapPluginSkillImport(
        entry: entryFor('/sources/reviewer'),
        source: skillSource('/sources/reviewer'),
        fileSystem: fs,
        confirm: (_) async => true,
      );

      expect(result.skill, isNull);
      expect(result.report.outcome, 'refused');
      expect(
        result.report.refusals.single,
        contains('exceeds the depth-$pluginImportMaxDepth budget'),
      );
    });

    test('inventory refuses a linked Skill source directory', () async {
      fs.directory('/sources/real-skill').createSync(recursive: true);
      fs.link('/sources/linked-skill').createSync('/sources/real-skill');

      await expectLater(
        inventoryOf(skillSource('/sources/linked-skill')),
        throwsA(
          isA<MambaException>()
              .having((error) => error.exitCode, 'exit code', 2)
              .having((error) => error.message, 'message', contains('link')),
        ),
      );
    });

    test('inventory refuses a linked MCP file', () async {
      fs.directory('/real').createSync(recursive: true);
      write('/real/mcp.json', '{}');
      fs.link('/sources/mcp.json').createSync('/real/mcp.json');
      final source = PluginImportSource(
        id: 'src1',
        form: PluginImportSourceForm.mcpFile,
        path: '/sources/mcp.json',
        profile: McpHarness.pi,
      );

      await expectLater(
        inventoryOf(source),
        throwsA(
          isA<MambaException>()
              .having((error) => error.exitCode, 'exit code', 2)
              .having((error) => error.message, 'message', contains('link')),
        ),
      );
    });

    test('inventory refuses an MCP document over the entry budget', () async {
      final servers = StringBuffer('{"mcpServers": {');
      for (var index = 0; index <= pluginImportMaxResources; index++) {
        if (index > 0) servers.write(',');
        servers.write('"s$index": {"command": "node"}');
      }
      servers.write('}}');
      write('/sources/mcp.json', servers.toString());
      final source = mcpSource(McpHarness.pi, '/sources/mcp.json');

      await expectLater(
        inventoryOf(source),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('$pluginImportMaxResources-entry budget'),
          ),
        ),
      );
    });

    test('inventory refuses a TOML document over the depth budget', () async {
      // maxMcpNativeDepth is 32: a dotted key nested deeper refuses.
      final deepKey = '${List<String>.filled(40, 'a').join('.')}.leaf';
      write(
        '/sources/config.toml',
        '[mcp_servers.deep]\n'
        'command = "node"\n'
        '$deepKey = 1\n',
      );
      final source = mcpSource(McpHarness.codex, '/sources/config.toml');

      await expectLater(
        inventoryOf(source),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('depth or node budget'),
          ),
        ),
      );
    });
  });

  group('merge contract', () {
    PluginImportMergeInput input({
      List<PluginSkill> skills = const <PluginSkill>[],
      List<PluginMcpServer> servers = const <PluginMcpServer>[],
      List<PluginSupportingFile> files = const <PluginSupportingFile>[],
    }) => PluginImportMergeInput(
      skills: skills,
      mcpServers: servers,
      supportingFiles: files,
    );

    test('refuses unsafe, reserved and colliding supporting paths', () {
      for (final path in <String>[
        '../escape.txt',
        'skills/x.txt',
        'plugin.json',
        'mcp.json',
        '.mcp.json',
        'mcp_config.json',
        '.claude-plugin/x',
        'a//b',
        'a/./b',
        'a/../b',
      ]) {
        expect(
          () => mergePluginComponents(const PluginImportMergeInput(), <PluginImportMergeInput>[
            input(files: <PluginSupportingFile>[
              PluginSupportingFile(path: path, bytes: utf8.encode('x')),
            ]),
          ]),
          throwsA(isA<MambaException>()),
          reason: path,
        );
      }
      expect(
        () => mergePluginComponents(const PluginImportMergeInput(), <PluginImportMergeInput>[
          input(files: <PluginSupportingFile>[
            PluginSupportingFile(path: 'mcp/a/x', bytes: utf8.encode('x')),
            PluginSupportingFile(path: 'mcp/a/x', bytes: utf8.encode('y')),
          ]),
        ]),
        throwsA(isA<MambaException>()),
        reason: 'duplicate supporting path',
      );
    });

    test('refuses duplicate Skill and server names across selections', () {
      PluginSkill skill(String name) => PluginSkill(
        name: name,
        files: <String, List<int>>{'SKILL.md': utf8.encode('# $name\n')},
      );
      PluginMcpServer server(String name) => PluginMcpServer(
        name: name,
        transport: McpTransport.http,
        url: 'https://example.com/mcp',
      );
      expect(
        () => mergePluginComponents(
          const PluginImportMergeInput(),
          <PluginImportMergeInput>[input(skills: <PluginSkill>[skill('same')])],
        ),
        returnsNormally,
      );
      expect(
        () => mergePluginComponents(
          input(skills: <PluginSkill>[skill('same')]),
          <PluginImportMergeInput>[
            input(skills: <PluginSkill>[skill('same')]),
          ],
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('claimed by more than one selection'),
          ),
        ),
      );
      expect(
        () => mergePluginComponents(
          input(servers: <PluginMcpServer>[server('same')]),
          <PluginImportMergeInput>[
            input(servers: <PluginMcpServer>[server('same')]),
          ],
        ),
        throwsA(isA<MambaException>()),
      );
    });
  });
}
