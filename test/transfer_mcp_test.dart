import 'dart:convert';

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/src/mcp/mcp_native.dart';
import 'package:agent_resource/src/mcp/mcp_ownership_ledger.dart';
import 'package:agent_resource/src/mcp/mcp_types.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:test/test.dart';
import 'package:toml/toml.dart';

void main() {
  late fslib.FileSystem fs;
  late fslib.Directory project;
  late fslib.Directory home;
  late fslib.Directory stateDir;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    project = fs.directory('/sandbox/project')..createSync(recursive: true);
    home = fs.directory('/sandbox/home')..createSync(recursive: true);
    stateDir = fs.directory('/sandbox/state')..createSync(recursive: true);
    fs.directory('${project.path}/.git').createSync();
  });

  List<String> context() => <String>[
    '--operation-dir',
    '${project.path}/',
    '--project-root',
    '${project.path}/',
    '--home',
    '${home.path}/',
    '--state-dir',
    '${stateDir.path}/',
  ];

  Future<MambaExecutionResult> exec(List<String> args) => createExecutor(
    fileSystem: fs,
    contextHasTerminal: () => false,
  ).fake().execute(args);

  Map<String, Object?> jsonOf(MambaExecutionResult result) {
    expect(
      result,
      isA<MambaSuccessResult>(),
      reason: result is MambaFailureResult ? result.message : null,
    );
    return jsonDecode((result as MambaSuccessResult).output!)
        as Map<String, Object?>;
  }

  void writeFile(String path, String content) {
    fs.file(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  List<String> mcpArgs({
    required String name,
    required String from,
    required String fromScope,
    required String to,
    required String toScope,
    List<String> extra = const <String>[],
  }) => <String>[
    'transfer',
    'mcp',
    '--name',
    name,
    '--from',
    from,
    '--from-scope',
    fromScope,
    '--to',
    to,
    '--to-scope',
    toScope,
    ...extra,
    '--format',
    'json',
    ...context(),
  ];

  test('moves an unmanaged MCP entry entry-only across harnesses', () async {
    writeFile(
      '${project.path}/.mcp.json',
      jsonEncode(<String, Object?>{
        'mcpServers': <String, Object?>{
          'svc': <String, Object?>{
            'type': 'stdio',
            'command': 'node',
            'args': <Object?>['server.js'],
            'env': <String, Object?>{'TOKEN': r'${TOKEN}'},
          },
        },
        'unrelatedTopLevel': 'keep-me',
      }),
    );
    writeFile('${project.path}/.codex/config.toml', 'model = "o3"\n');
    final result = await exec(
      mcpArgs(
        name: 'svc',
        from: 'claude',
        fromScope: 'project',
        to: 'codex',
        toScope: 'project',
      ),
    );
    final report = jsonOf(result);
    expect(report['command'], 'transfer mcp');
    expect(report['outcome'], 'transferred', reason: report.toString());
    final source = jsonDecode(
      fs.file('${project.path}/.mcp.json').readAsStringSync(),
    ) as Map<String, Object?>;
    expect(source['unrelatedTopLevel'], 'keep-me');
    expect((source['mcpServers']! as Map).containsKey('svc'), isFalse);
    final targetText = fs
        .file('${project.path}/.codex/config.toml')
        .readAsStringSync();
    expect(targetText, contains('model = "o3"'));
    final target = TomlDocument.parse(targetText).toMap();
    final servers = target['mcp_servers']! as Map;
    expect(servers.containsKey('svc'), isTrue);
    final entry = servers['svc']! as Map;
    expect(entry['command'], 'node');
    expect(entry['env_vars'], <Object?>['TOKEN']);
  });

  test(
    'never copies literal secrets and discloses re-authentication',
    () async {
      const secret = 'LITERAL-SUPER-SECRET';
      writeFile(
        '${project.path}/.mcp.json',
        jsonEncode(<String, Object?>{
          'mcpServers': <String, Object?>{
            'svc': <String, Object?>{
              'type': 'stdio',
              'command': 'node',
              'env': <String, Object?>{'TOKEN': secret},
            },
          },
        }),
      );
      final result = await exec(
        mcpArgs(
          name: 'svc',
          from: 'claude',
          fromScope: 'project',
          to: 'pi',
          toScope: 'user',
        ),
      );
      final report = jsonOf(result);
      expect(report['outcome'], 'transferred', reason: report.toString());
      expect(jsonEncode(report), isNot(contains(secret)));
      final targetText = fs
          .file('${home.path}/.pi/agent/mcp.json')
          .readAsStringSync();
      expect(targetText, isNot(contains(secret)));
      final diagnostics = report['diagnostics']! as List;
      expect(
        diagnostics.any(
          (item) => (item as Map)['code'] == 'REAUTHENTICATION_MAY_BE_REQUIRED',
        ),
        isTrue,
      );
    },
  );

  test('refuses unrepresentable fields unless explicitly omitted', () async {
    writeFile('${project.path}/.codex/config.toml', '''
[mcp_servers.svc]
command = "node"
args = ["server.js"]
enabled = true
''');
    final refused = await exec(
      mcpArgs(
        name: 'svc',
        from: 'codex',
        fromScope: 'project',
        to: 'claude',
        toScope: 'project',
      ),
    );
    expect(refused, isA<MambaFailureResult>());
    expect(
      (refused as MambaFailureResult).message,
      contains('MCP_CONVERSION_UNREPRESENTABLE'),
    );
    expect(fs.file('${project.path}/.mcp.json').existsSync(), isFalse);
    final accepted = await exec(
      mcpArgs(
        name: 'svc',
        from: 'codex',
        fromScope: 'project',
        to: 'claude',
        toScope: 'project',
        extra: const <String>['--omit-field', 'enabled'],
      ),
    );
    final report = jsonOf(accepted);
    expect(report['outcome'], 'transferred', reason: report.toString());
    final target = jsonDecode(
      fs.file('${project.path}/.mcp.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final entry = (target['mcpServers']! as Map)['svc']! as Map;
    expect(entry.containsKey('enabled'), isFalse);
    expect(entry['command'], 'node');
  });

  test('supports the Claude local scope in the shared home file', () async {
    writeFile(
      '${project.path}/.mcp.json',
      jsonEncode(<String, Object?>{
        'mcpServers': <String, Object?>{
          'svc': <String, Object?>{'type': 'stdio', 'command': 'node'},
        },
      }),
    );
    writeFile(
      '${home.path}/.claude.json',
      jsonEncode(<String, Object?>{
        'unrelatedTopLevel': 'keep-me',
        'projects': <String, Object?>{
          project.path: <String, Object?>{'mcpServers': <String, Object?>{}},
        },
      }),
    );
    final result = await exec(
      mcpArgs(
        name: 'svc',
        from: 'claude',
        fromScope: 'project',
        to: 'claude',
        toScope: 'local',
      ),
    );
    final report = jsonOf(result);
    expect(report['outcome'], 'transferred', reason: report.toString());
    final target = jsonDecode(
      fs.file('${home.path}/.claude.json').readAsStringSync(),
    ) as Map<String, Object?>;
    expect(target['unrelatedTopLevel'], 'keep-me');
    final projectEntry = (target['projects']! as Map)[project.path]! as Map;
    final servers = projectEntry['mcpServers']! as Map;
    expect(servers.containsKey('svc'), isTrue);
  });

  test('moves managed ownership evidence to the target identity', () async {
    const entry = <String, Object?>{
      'type': 'stdio',
      'command': 'node',
      'args': <Object?>['server.js'],
    };
    writeFile(
      '${project.path}/.mcp.json',
      jsonEncode(<String, Object?>{
        'mcpServers': <String, Object?>{'svc': entry},
      }),
    );
    final ledger = McpOwnershipLedger(fs: fs, stateRoot: stateDir.path);
    ledger.upsert(
      McpRegistrationRecord(
        identity: McpRegistrationIdentity(
          harness: McpHarness.claude,
          scope: McpScope.project,
          location: '${project.path}/.mcp.json',
          name: 'svc',
        ),
        baselineDigest: mcpCanonicalDigest(entry),
      ),
    );
    final result = await exec(
      mcpArgs(
        name: 'svc',
        from: 'claude',
        fromScope: 'project',
        to: 'codex',
        toScope: 'project',
      ),
    );
    final report = jsonOf(result);
    expect(report['outcome'], 'transferred', reason: report.toString());
    final records = ledger.read();
    final sourceKey = McpRegistrationIdentity(
      harness: McpHarness.claude,
      scope: McpScope.project,
      location: '${project.path}/.mcp.json',
      name: 'svc',
    ).storageKey;
    expect(records.containsKey(sourceKey), isFalse);
    final targetKey = McpRegistrationIdentity(
      harness: McpHarness.codex,
      scope: McpScope.project,
      location: '${project.path}/.codex/config.toml',
      name: 'svc',
    ).storageKey;
    expect(records.containsKey(targetKey), isTrue);
  });

  test(
    'recovery rollback restores the source and removes the target',
    () async {
      writeFile(
        '${project.path}/.mcp.json',
        jsonEncode(<String, Object?>{
          'mcpServers': <String, Object?>{
            'svc': <String, Object?>{'type': 'stdio', 'command': 'node'},
          },
        }),
      );
      final result = await exec(
        mcpArgs(
          name: 'svc',
          from: 'claude',
          fromScope: 'project',
          to: 'codex',
          toScope: 'project',
        ),
      );
      final report = jsonOf(result);
      final transactionId =
          (report['data']! as Map)['transactionId']! as String;
      final planned = jsonOf(
        await exec([
          'transfer',
          'recovery',
          'rollback',
          '--transaction-id',
          transactionId,
          '--format',
          'json',
          ...context(),
        ]),
      );
      expect(planned['outcome'], 'planned');
      final recovered = jsonOf(
        await exec([
          'transfer',
          'recovery',
          'rollback',
          '--transaction-id',
          transactionId,
          '--apply',
          '--format',
          'json',
          ...context(),
        ]),
      );
      expect(recovered['outcome'], 'recovered');
      final source = jsonDecode(
        fs.file('${project.path}/.mcp.json').readAsStringSync(),
      ) as Map<String, Object?>;
      expect((source['mcpServers']! as Map).containsKey('svc'), isTrue);
      final targetText = fs
          .file('${project.path}/.codex/config.toml')
          .readAsStringSync();
      expect(targetText, isNot(contains('svc')));
    },
  );

  test('recovery refuses stale evidence after the target changed', () async {
    writeFile(
      '${project.path}/.mcp.json',
      jsonEncode(<String, Object?>{
        'mcpServers': <String, Object?>{
          'svc': <String, Object?>{'type': 'stdio', 'command': 'node'},
        },
      }),
    );
    final report = jsonOf(
      await exec(
        mcpArgs(
          name: 'svc',
          from: 'claude',
          fromScope: 'project',
          to: 'codex',
          toScope: 'project',
        ),
      ),
    );
    final transactionId = (report['data']! as Map)['transactionId']! as String;
    writeFile(
      '${project.path}/.codex/config.toml',
      '${fs.file('${project.path}/.codex/config.toml').readAsStringSync()}\n# changed\n',
    );
    final result = await exec([
      'transfer',
      'recovery',
      'rollback',
      '--transaction-id',
      transactionId,
      '--apply',
      '--format',
      'json',
      ...context(),
    ]);
    expect(result, isA<MambaFailureResult>());
  });
}
