import 'dart:convert';

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/services/skill_lifecycle_service.dart';
import 'package:agent_resource/src/transfer/transfer_discovery.dart';
import 'package:agent_resource/src/transfer/transfer_orchestration_service.dart';
import 'package:agent_resource/src/transfer/transfer_profile.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:test/test.dart';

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

  void skill(String root, String name, {String extra = ''}) {
    final dir = fs.directory('$root/$name')..createSync(recursive: true);
    fs
        .file('${dir.path}/SKILL.md')
        .writeAsStringSync(
          '---\nname: $name\ndescription: Test skill.$extra\n---\nBody.\n',
        );
  }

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

  test('shows help for the expanded transfer surface', () async {
    final result = await exec(['transfer', '--help']);
    expect(result, isA<MambaSuccessResult>());
    final output = (result as MambaSuccessResult).output!;
    expect(output, contains('Transfer Skills, Prompts, Agents, and MCP'));
    for (final kind in const ['skill', 'prompt', 'agent', 'mcp']) {
      expect(output, contains(kind));
    }
    expect(output, contains('recovery'));
  });

  test('rejects removed modal flags with migration guidance', () async {
    final cases = <List<String>>[
      <String>['transfer', '--move', 'x=y'],
      <String>['transfer', '--harness-version', 'claude=2.0.0'],
      <String>['transfer', '--recovery', 'list'],
      <String>['transfer', '--apply'],
      <String>['transfer', '--unattended'],
      <String>['transfer', 'skill', '--name', 'x', '--apply'],
    ];
    for (final args in cases) {
      final result = await exec(args);
      expect(
        result,
        isA<MambaFailureResult>().having(
          (value) => value.exitCode,
          'exit code',
          4,
        ),
        reason: args.join(' '),
      );
    }
  });

  test('plans a direct skill transfer without writing', () async {
    skill('${project.path}/.claude/skills', 'review');
    final result = await exec([
      'transfer',
      'skill',
      '--name',
      'review',
      '--from',
      'claude',
      '--from-scope',
      'project',
      '--to',
      'codex',
      '--to-scope',
      'user',
      '--dry-run',
      '--format',
      'json',
      ...context(),
    ]);
    final report = jsonOf(result);
    expect(report['schemaVersion'], 2);
    expect(report['command'], 'transfer skill');
    expect(report['outcome'], 'planned');
    expect(report.containsKey('data'), isFalse);
    expect(report['planId'], isA<String>());
    expect(report['groups'], isA<List<Object?>>());
    expect(report['destinations'], isA<List<Object?>>());
    expect(
      fs.typeSync('${project.path}/.claude/skills/review'),
      fslib.FileSystemEntityType.directory,
    );
    expect(
      fs.typeSync('${home.path}/.codex/skills/review'),
      fslib.FileSystemEntityType.notFound,
    );
  });

  test('moves a skill and retires the source', () async {
    skill('${project.path}/.claude/skills', 'review');
    final result = await exec([
      'transfer',
      'skill',
      '--name',
      'review',
      '--from',
      'claude',
      '--from-scope',
      'project',
      '--to',
      'codex',
      '--to-scope',
      'user',
      '--format',
      'json',
      ...context(),
    ]);
    final report = jsonOf(result);
    expect(report['outcome'], 'transferred');
    expect(
      fs.file('${home.path}/.codex/skills/review/SKILL.md').existsSync(),
      isTrue,
    );
    expect(
      fs.typeSync('${project.path}/.claude/skills/review'),
      fslib.FileSystemEntityType.notFound,
    );
  });

  test(
    'blocks the entire batch before writing when one name is missing',
    () async {
      skill('${project.path}/.claude/skills', 'first');
      final result = await exec([
        'transfer',
        'skill',
        '--name',
        'first',
        '--name',
        'missing',
        '--from',
        'claude',
        '--from-scope',
        'project',
        '--to',
        'codex',
        '--to-scope',
        'user',
        '--format',
        'json',
        ...context(),
      ]);
      expect(result, isA<MambaFailureResult>());
      final message = (result as MambaFailureResult).message;
      expect(message, contains('NAME_NOT_FOUND'));
      expect(
        fs.typeSync('${project.path}/.claude/skills/first'),
        fslib.FileSystemEntityType.directory,
      );
      expect(
        fs.typeSync('${home.path}/.codex/skills/first'),
        fslib.FileSystemEntityType.notFound,
      );
    },
  );

  test('refuses duplicate logical names with candidate identities', () async {
    skill('${project.path}/.codex/skills', 'dup');
    skill('${project.path}/.agents/skills', 'dup');
    final result = await exec([
      'transfer',
      'skill',
      '--name',
      'dup',
      '--from',
      'codex',
      '--from-scope',
      'project',
      '--to',
      'codex',
      '--to-scope',
      'user',
      '--format',
      'json',
      ...context(),
    ]);
    expect(result, isA<MambaFailureResult>());
    final message = (result as MambaFailureResult).message;
    expect(message, contains('AMBIGUOUS_NAME'));
    expect(message, contains('candidates'));
  });

  test('refuses local scope for non-MCP transfer', () async {
    final result = await exec([
      'transfer',
      'skill',
      '--name',
      'x',
      '--from',
      'claude',
      '--from-scope',
      'local',
      '--to',
      'codex',
      '--to-scope',
      'user',
      ...context(),
    ]);
    expect(result, isA<MambaFailureResult>());
    expect(
      (result as MambaFailureResult).message,
      contains('local scope is defined only for MCP'),
    );
  });

  test('moves a managed Skill installation as one whole unit', () async {
    final sourceDir = fs.directory('/sandbox/source-skill')
      ..createSync(recursive: true);
    fs
        .file('${sourceDir.path}/SKILL.md')
        .writeAsStringSync(
          '---\nname: managed-review\ndescription: Managed skill.\n---\nBody.\n',
        );
    final state = LifecycleStateService(io: LifecycleIO(fs: fs));
    final skillService = SkillLifecycleService(state: state, fileSystem: fs);
    final options = LifecycleOptions(
      processWorkingDirectory: project.path,
      scope: LifecycleScope.project,
      cwd: project.path,
      projectRoot: project.path,
      home: home.path,
      stateDir: stateDir.path,
      approved: true,
    );
    final installed = await skillService.install(
      SkillInstallInput(
        options: options,
        source: sourceDir.path,
        destination: SkillDestination.claude,
        harnesses: const <SkillHarness>[SkillHarness.claude],
      ),
    );
    final installationId = installed.data['installationId']! as String;
    final result = await exec([
      'transfer',
      'skill',
      '--name',
      'managed-review',
      '--from',
      'claude',
      '--from-scope',
      'project',
      '--to',
      'codex',
      '--to-scope',
      'user',
      '--format',
      'json',
      ...context(),
    ]);
    final report = jsonOf(result);
    expect(report['outcome'], 'transferred', reason: report.toString());
    expect(
      fs
          .file('${home.path}/.codex/skills/managed-review/SKILL.md')
          .existsSync(),
      isTrue,
    );
    expect(
      fs.typeSync('${project.path}/.claude/skills/managed-review'),
      fslib.FileSystemEntityType.notFound,
    );
    final sourceContext = LifecycleContext.resolve(options, fileSystem: fs);
    final targetOptions = options.copyWith(scope: LifecycleScope.user);
    final targetContext = LifecycleContext.resolve(
      targetOptions,
      fileSystem: fs,
    );
    final targetRecords = state.records(targetContext);
    expect(
      targetRecords.any(
        (record) =>
            record.installationId == installationId &&
            record.lifecycle == 'live' &&
            record.location.endsWith('managed-review'),
      ),
      isTrue,
    );
    final sourceRecords = state.records(sourceContext);
    expect(
      sourceRecords
          .where((record) => record.installationId == installationId)
          .every((record) => record.lifecycle == 'removed'),
      isTrue,
    );
  });

  test(
    'board inventory includes Agent and MCP entries in separate families',
    () async {
      skill('${project.path}/.claude/skills', 'review');
      fs
          .file('${project.path}/.claude/agents/reviewer.md')
          .parent
          .createSync(recursive: true);
      fs
          .file('${project.path}/.claude/agents/reviewer.md')
          .writeAsStringSync(
            '---\nname: reviewer\ndescription: Reviews.\n---\nBody.\n',
          );
      fs
          .file('${project.path}/.mcp.json')
          .writeAsStringSync(
            jsonEncode(<String, Object?>{
              'mcpServers': <String, Object?>{
                'svc': <String, Object?>{'type': 'stdio', 'command': 'node'},
              },
            }),
          );
      TransferInventory? captured;
      final executor = createExecutor(
        fileSystem: fs,
        contextHasTerminal: () => false,
        transferInteractiveLane: (inventory) async {
          captured = inventory;
          return null;
        },
      ).fake();
      final result = await executor.execute(['transfer', ...context()]);
      expect(result, isA<MambaFailureResult>());
      expect(captured, isNotNull);
      final kinds = captured!.occurrences.map((view) => view.kind).toSet();
      expect(kinds, contains(TransferResourceKind.skill));
      expect(kinds, contains(TransferResourceKind.agent));
      expect(kinds, contains(TransferResourceKind.mcp));
    },
  );

  test('board submission routes Agent requests to the coordinator', () async {
    fs
        .file('${project.path}/.claude/agents/reviewer.md')
        .parent
        .createSync(recursive: true);
    fs
        .file('${project.path}/.claude/agents/reviewer.md')
        .writeAsStringSync(
          '---\nname: reviewer\ndescription: Reviews.\n---\nBody.\n',
        );
    final executor = createExecutor(
      fileSystem: fs,
      contextHasTerminal: () => false,
      transferInteractiveLane: (inventory) async {
        final view = inventory.occurrences.singleWhere(
          (item) => item.kind == TransferResourceKind.agent,
        );
        return <TransferMoveRequest>[
          TransferMoveRequest(
            occurrenceId: view.occurrenceId,
            destinationNamespace: 'user/claude/agent',
          ),
        ];
      },
    ).fake();
    final result = await executor.execute(['transfer', ...context()]);
    expect(
      result,
      isA<MambaSuccessResult>(),
      reason: result is MambaFailureResult ? result.message : null,
    );
    expect(
      fs.file('${home.path}/.claude/agents/reviewer.md').existsSync(),
      isTrue,
    );
  });

  test('board asks and applies missing Agent conversion decisions', () async {
    fs
        .file('${project.path}/.claude/agents/reviewer.md')
        .parent
        .createSync(recursive: true);
    fs
        .file('${project.path}/.claude/agents/reviewer.md')
        .writeAsStringSync(
          '---\nname: reviewer\ndescription: Reviews.\ntools: [Read]\n---\nBody.\n',
        );
    var prompts = 0;
    final executor = createExecutor(
      fileSystem: fs,
      contextHasTerminal: () => true,
      transferDecisionPrompt: (prompt) async {
        prompts++;
        expect(prompt, contains('tools'));
        return 'omit';
      },
      transferInteractiveLane: (inventory) async {
        final view = inventory.occurrences.singleWhere(
          (item) => item.kind == TransferResourceKind.agent,
        );
        return <TransferMoveRequest>[
          TransferMoveRequest(
            occurrenceId: view.occurrenceId,
            destinationNamespace: 'user/claude/skill',
          ),
        ];
      },
    ).fake();
    final result = await executor.execute(['transfer', ...context()]);
    expect(
      result,
      isA<MambaSuccessResult>(),
      reason: result is MambaFailureResult ? result.message : null,
    );
    expect(prompts, 1);
    expect(
      fs.file('${home.path}/.claude/skills/reviewer/SKILL.md').existsSync(),
      isTrue,
    );
    expect(
      fs.file('${project.path}/.claude/agents/reviewer.md').existsSync(),
      isFalse,
    );
  });

  test(
    'board routes Skill to Agent conversion through the coordinator',
    () async {
      skill('${project.path}/.claude/skills', 'review');
      final executor = createExecutor(
        fileSystem: fs,
        contextHasTerminal: () => false,
        transferInteractiveLane: (inventory) async {
          final view = inventory.occurrences.singleWhere(
            (item) => item.kind == TransferResourceKind.skill,
          );
          return <TransferMoveRequest>[
            TransferMoveRequest(
              occurrenceId: view.occurrenceId,
              destinationNamespace: 'user/claude/agent',
            ),
          ];
        },
      ).fake();
      final result = await executor.execute(['transfer', ...context()]);
      expect(
        result,
        isA<MambaSuccessResult>(),
        reason: result is MambaFailureResult ? result.message : null,
      );
      expect(
        fs.file('${home.path}/.claude/agents/review.md').existsSync(),
        isTrue,
      );
    },
  );

  test('board carries reviewed MCP omission decisions', () async {
    fs
        .file('${project.path}/.codex/config.toml')
        .parent
        .createSync(recursive: true);
    fs.file('${project.path}/.codex/config.toml').writeAsStringSync('''
[mcp_servers.svc]
command = "node"
enabled = true
''');
    final executor = createExecutor(
      fileSystem: fs,
      contextHasTerminal: () => false,
      transferInteractiveLane: (inventory) async {
        final view = inventory.occurrences.singleWhere(
          (item) => item.kind == TransferResourceKind.mcp,
        );
        return <TransferMoveRequest>[
          TransferMoveRequest(
            occurrenceId: view.occurrenceId,
            destinationNamespace: 'project/claude/mcp',
            omitFields: const <String>['enabled'],
          ),
        ];
      },
    ).fake();
    final result = await executor.execute(['transfer', ...context()]);
    expect(
      result,
      isA<MambaSuccessResult>(),
      reason: result is MambaFailureResult ? result.message : null,
    );
    final target = jsonDecode(
      fs.file('${project.path}/.mcp.json').readAsStringSync(),
    ) as Map<String, Object?>;
    expect((target['mcpServers']! as Map).containsKey('svc'), isTrue);
  });

  test(
    'board scope filter limits visible occurrences without changing discovery',
    () async {
      skill('${project.path}/.claude/skills', 'project-skill');
      skill('${home.path}/.claude/skills', 'user-skill');
      TransferInventory? captured;
      final executor = createExecutor(
        fileSystem: fs,
        contextHasTerminal: () => false,
        transferInteractiveLane: (inventory) async {
          captured = inventory;
          return null;
        },
      ).fake();
      final result = await executor.execute([
        'transfer',
        '--scope',
        'user',
        ...context(),
      ]);
      expect(result, isA<MambaFailureResult>());
      expect(captured, isNotNull);
      final names = captured!.occurrences.map((view) => view.name).toSet();
      expect(names, contains('user-skill'));
      expect(names, isNot(contains('project-skill')));
      expect(captured!.coverage['visibleScope'], 'user');
      expect(captured!.namespaces, hasLength(2 * 4 * 4));
    },
  );

  test('lists transfer recovery evidence through the hierarchy', () async {
    final result = await exec([
      'transfer',
      'recovery',
      'list',
      '--format',
      'json',
      ...context(),
    ]);
    final report = jsonOf(result);
    expect(report['command'], 'transfer recovery');
    expect(report['outcome'], 'listed');
    expect((report['data']! as Map)['transactions'], isEmpty);
  });
}
