import 'dart:convert';

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/src/agent_inspection.dart';
import 'package:agent_resource/src/services/agent_lifecycle_service.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/transfer/transfer_interaction.dart';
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

  String claudeAgent({String name = 'reviewer'}) =>
      '''---
name: $name
description: Reviews changes.
model: claude-sonnet
effort: high
tools: [Read, Grep]
---
Review correctness.
''';

  void writeAgent(String path, String content) {
    fs.file(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  test(
    'moves a standalone Agent to another scope and retires the source',
    () async {
      writeAgent('${project.path}/.claude/agents/reviewer.md', claudeAgent());
      final result = await exec([
        'transfer',
        'agent',
        '--name',
        'reviewer',
        '--from',
        'claude',
        '--from-scope',
        'project',
        '--to',
        'claude',
        '--to-scope',
        'user',
        '--format',
        'json',
        ...context(),
      ]);
      final report = jsonOf(result);
      expect(report['command'], 'transfer agent');
      expect(report['outcome'], 'transferred');
      final target = '${home.path}/.claude/agents/reviewer.md';
      expect(fs.file(target).existsSync(), isTrue);
      expect(
        fs.file(target).readAsStringSync(),
        contains('Review correctness.'),
      );
      expect(
        fs.typeSync('${project.path}/.claude/agents/reviewer.md'),
        fslib.FileSystemEntityType.notFound,
      );
    },
  );

  test('converts a Claude Agent to Codex with typed inputs', () async {
    writeAgent('${project.path}/.claude/agents/reviewer.md', claudeAgent());
    final result = await exec([
      'transfer',
      'agent',
      '--name',
      'reviewer',
      '--from',
      'claude',
      '--from-scope',
      'project',
      '--to',
      'codex',
      '--to-scope',
      'project',
      '--model',
      'openai/gpt-5',
      '--effort',
      'high',
      '--decision',
      'omit:tools',
      '--format',
      'json',
      ...context(),
    ]);
    final report = jsonOf(result);
    expect(report['schemaVersion'], 1);
    expect(report['outcome'], 'transferred', reason: report.toString());
    final fields = (report['data']! as Map)['fields']! as List;
    expect(fields, isNotEmpty);
    for (final rawField in fields) {
      final field = rawField! as Map;
      expect(
        field.keys,
        containsAll(<String>[
          'sourcePath',
          'targetPath',
          'sourceProfile',
          'outcome',
          'decision',
        ]),
      );
    }
    final target = '${project.path}/.codex/agents/reviewer.toml';
    expect(fs.file(target).existsSync(), isTrue);
    final content = fs.file(target).readAsStringSync();
    expect(content, contains('openai/gpt-5'));
    expect(content, contains('Review correctness.'));
    expect(
      fs.typeSync('${project.path}/.claude/agents/reviewer.md'),
      fslib.FileSystemEntityType.notFound,
    );
  });

  test('fails closed when a required Agent decision is missing', () async {
    writeAgent('${project.path}/.claude/agents/reviewer.md', claudeAgent());
    final result = await exec([
      'transfer',
      'agent',
      '--name',
      'reviewer',
      '--from',
      'claude',
      '--from-scope',
      'project',
      '--to',
      'codex',
      '--to-scope',
      'project',
      '--unattended',
      '--format',
      'json',
      ...context(),
    ]);
    expect(result, isA<MambaFailureResult>());
    final message = (result as MambaFailureResult).message;
    expect(message, contains('CONVERSION_DECISION_REQUIRED'));
    expect(
      fs.file('${project.path}/.claude/agents/reviewer.md').existsSync(),
      isTrue,
    );
  });

  test('converts a Skill to an Agent', () async {
    final dir = fs.directory('${project.path}/.claude/skills/review')
      ..createSync(recursive: true);
    fs
        .file('${dir.path}/SKILL.md')
        .writeAsStringSync(
          '---\nname: review\ndescription: Reviews changes.\n---\n'
          'Review correctness.\n',
        );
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
      'claude',
      '--to-scope',
      'user',
      '--as',
      'agent',
      '--format',
      'json',
      ...context(),
    ]);
    final report = jsonOf(result);
    expect(report['schemaVersion'], 2);
    expect(report['command'], 'transfer skill');
    expect(report.containsKey('data'), isFalse);
    expect(report['outcome'], 'transferred', reason: report.toString());
    expect(report['groups'], isA<List<Object?>>());
    expect(report['destinations'], isA<List<Object?>>());
    expect(report['conversion'], isA<Map<String, Object?>>());
    final conversion = report['conversion']! as Map;
    expect(conversion['items'], isA<List<Object?>>());
    final target = '${home.path}/.claude/agents/review.md';
    expect(fs.file(target).existsSync(), isTrue);
    expect(fs.file(target).readAsStringSync(), contains('Review correctness.'));
    expect(
      fs.typeSync('${project.path}/.claude/skills/review'),
      fslib.FileSystemEntityType.notFound,
    );
  });

  test('converts an Agent to a Skill', () async {
    writeAgent('${project.path}/.claude/agents/reviewer.md', '''---
name: reviewer
description: Reviews changes.
---
Review correctness.
''');
    final result = await exec([
      'transfer',
      'agent',
      '--name',
      'reviewer',
      '--from',
      'claude',
      '--from-scope',
      'project',
      '--to',
      'claude',
      '--to-scope',
      'user',
      '--as',
      'skill',
      '--format',
      'json',
      ...context(),
    ]);
    final report = jsonOf(result);
    expect(report['outcome'], 'transferred', reason: report.toString());
    final target = '${home.path}/.claude/skills/reviewer/SKILL.md';
    expect(fs.file(target).existsSync(), isTrue);
    expect(fs.file(target).readAsStringSync(), contains('name: "reviewer"'));
    expect(
      fs.typeSync('${project.path}/.claude/agents/reviewer.md'),
      fslib.FileSystemEntityType.notFound,
    );
  });

  test('moves a managed Agent installation as one whole unit', () async {
    final sourceFile = fs.file('/sandbox/managed-reviewer.md')
      ..writeAsStringSync(claudeAgent(name: 'managed-reviewer'));
    final state = LifecycleStateService(io: LifecycleIO(fs: fs));
    final agentService = AgentLifecycleService(state: state, fileSystem: fs);
    final options = LifecycleOptions(
      processWorkingDirectory: project.path,
      scope: LifecycleScope.project,
      cwd: project.path,
      projectRoot: project.path,
      home: home.path,
      stateDir: stateDir.path,
      approved: true,
    );
    final installed = await agentService.install(
      AgentInstallInput(
        options: options,
        source: sourceFile.path,
        harness: AgentHarness.claude,
        output: '.claude/agents/managed-reviewer.md',
      ),
    );
    final installationId = installed.data['installationId']! as String;
    final result = await exec([
      'transfer',
      'agent',
      '--name',
      'managed-reviewer',
      '--from',
      'claude',
      '--from-scope',
      'project',
      '--to',
      'claude',
      '--to-scope',
      'user',
      '--format',
      'json',
      ...context(),
    ]);
    final report = jsonOf(result);
    expect(report['outcome'], 'transferred', reason: report.toString());
    expect(
      fs.file('${home.path}/.claude/agents/managed-reviewer.md').existsSync(),
      isTrue,
    );
    expect(
      fs.typeSync('${project.path}/.claude/agents/managed-reviewer.md'),
      fslib.FileSystemEntityType.notFound,
    );
    final sourceContext = LifecycleContext.resolve(options, fileSystem: fs);
    final targetContext = LifecycleContext.resolve(
      options.copyWith(scope: LifecycleScope.user),
      fileSystem: fs,
    );
    expect(
      state
          .records(targetContext)
          .any(
            (record) =>
                record.installationId == installationId &&
                record.lifecycle == 'live',
          ),
      isTrue,
    );
    expect(
      state
          .records(sourceContext)
          .where((record) => record.installationId == installationId)
          .every((record) => record.lifecycle == 'removed'),
      isTrue,
    );
  });

  test(
    'prompts for missing conversion decisions on an interactive TTY',
    () async {
      writeAgent('${project.path}/.claude/agents/reviewer.md', claudeAgent());
      final executor = createExecutor(
        fileSystem: fs,
        transferInteraction: _AutoDecisionInteraction(),
      ).fake();
      final result = await executor.execute([
        'transfer',
        'agent',
        '--name',
        'reviewer',
        '--from',
        'claude',
        '--from-scope',
        'project',
        '--to',
        'codex',
        '--to-scope',
        'project',
        ...context(),
      ]);
      expect(
        result,
        isA<MambaSuccessResult>(),
        reason: result is MambaFailureResult ? result.message : null,
      );
      expect(
        fs.file('${project.path}/.codex/agents/reviewer.toml').existsSync(),
        isTrue,
      );
    },
  );

  test('JSON output never prompts even when a terminal is available', () async {
    writeAgent('${project.path}/.claude/agents/reviewer.md', claudeAgent());
    final executor = createExecutor(
      fileSystem: fs,
      transferInteraction: _AutoDecisionInteraction(),
    ).fake();
    final result = await executor.execute([
      'transfer',
      'agent',
      '--name',
      'reviewer',
      '--from',
      'claude',
      '--from-scope',
      'project',
      '--to',
      'codex',
      '--to-scope',
      'project',
      '--format',
      'json',
      ...context(),
    ]);
    expect(result, isA<MambaFailureResult>());
  });

  test('rolls back a completed Agent transfer from evidence', () async {
    writeAgent('${project.path}/.claude/agents/reviewer.md', claudeAgent());
    final report = jsonOf(
      await exec([
        'transfer',
        'agent',
        '--name',
        'reviewer',
        '--from',
        'claude',
        '--from-scope',
        'project',
        '--to',
        'claude',
        '--to-scope',
        'user',
        '--format',
        'json',
        ...context(),
      ]),
    );
    final transactionId = (report['data']! as Map)['transactionId']! as String;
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
    expect(
      fs.file('${project.path}/.claude/agents/reviewer.md').existsSync(),
      isTrue,
    );
    expect(
      fs.typeSync('${home.path}/.claude/agents/reviewer.md'),
      fslib.FileSystemEntityType.notFound,
    );
  });

  test('moves a Codex config-bound role and preserves parent config', () async {
    final codex = fs.directory('${project.path}/.codex')
      ..createSync(recursive: true);
    fs.file('${codex.path}/config.toml').writeAsStringSync('''
model = "o3"

[agents.release-bound]
description = "Bound role fixture."
config_file = "roles/release-bound.toml"
''');
    fs
        .file('${codex.path}/roles/release-bound.toml')
        .parent
        .createSync(recursive: true);
    fs
        .file('${codex.path}/roles/release-bound.toml')
        .writeAsStringSync(
          'name = "release-bound"\n'
          'description = "Bound role fixture."\n'
          'developer_instructions = "Bound role instructions."\n',
        );
    fs
        .file('${home.path}/.codex/config.toml')
        .parent
        .createSync(recursive: true);
    fs
        .file('${home.path}/.codex/config.toml')
        .writeAsStringSync('model = "keep-me"\n');
    final result = await exec([
      'transfer',
      'agent',
      '--name',
      'release-bound',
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
    final report = jsonOf(result);
    expect(report['outcome'], 'transferred', reason: report.toString());
    final sourceConfig = fs
        .file('${codex.path}/config.toml')
        .readAsStringSync();
    expect(sourceConfig, contains('model = "o3"'));
    expect(sourceConfig, isNot(contains('[agents.release-bound]')));
    final targetConfig = fs
        .file('${home.path}/.codex/config.toml')
        .readAsStringSync();
    expect(targetConfig, contains('model = "keep-me"'));
    expect(targetConfig, contains('[agents.release-bound]'));
    expect(
      fs.file('${home.path}/.codex/roles/release-bound.toml').existsSync(),
      isTrue,
    );
    expect(
      fs.file('${codex.path}/roles/release-bound.toml').existsSync(),
      isFalse,
    );
  });

  test('moves two roles sharing one Codex config in one batch', () async {
    final codex = fs.directory('${project.path}/.codex')
      ..createSync(recursive: true);
    writeAgent('${codex.path}/config.toml', '''
model = "o3"

[agents.role-a]
description = "Role A."
config_file = "roles/role-a.toml"

[agents.role-b]
description = "Role B."
config_file = "roles/role-b.toml"
''');
    for (final role in const ['role-a', 'role-b']) {
      writeAgent(
        '${codex.path}/roles/$role.toml',
        'name = "$role"\n'
            'description = "Bound $role fixture."\n'
            'developer_instructions = "$role instructions."\n',
      );
    }
    writeAgent('${home.path}/.codex/config.toml', 'model = "keep-me"\n');

    final result = await exec([
      'transfer',
      'agent',
      '--name',
      'role-a',
      '--name',
      'role-b',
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

    final report = jsonOf(result);
    expect(report['outcome'], 'transferred', reason: report.toString());
    expect((report['data']! as Map)['transactionId'], isA<String>());
    final sourceConfig = fs
        .file('${codex.path}/config.toml')
        .readAsStringSync();
    expect(sourceConfig, contains('model = "o3"'));
    expect(sourceConfig, isNot(contains('[agents.role-a]')));
    expect(sourceConfig, isNot(contains('[agents.role-b]')));
    final targetConfig = fs
        .file('${home.path}/.codex/config.toml')
        .readAsStringSync();
    expect(targetConfig, contains('model = "keep-me"'));
    expect(targetConfig, contains('[agents.role-a]'));
    expect(targetConfig, contains('[agents.role-b]'));
    for (final role in const ['role-a', 'role-b']) {
      expect(
        fs.file('${home.path}/.codex/roles/$role.toml').existsSync(),
        isTrue,
      );
      expect(fs.file('${codex.path}/roles/$role.toml').existsSync(), isFalse);
    }
  });

  test('rejects contradictory conversion inputs before any write', () async {
    writeAgent('${project.path}/.claude/agents/reviewer.md', claudeAgent());
    final target = '${home.path}/.claude/agents/reviewer.md';
    final base = <String>[
      'transfer',
      'agent',
      '--name',
      'reviewer',
      '--from',
      'claude',
      '--from-scope',
      'project',
      '--to',
      'claude',
      '--to-scope',
      'user',
      '--format',
      'json',
    ];
    for (final inputs in const [
      <String>['--decision', 'omit:model', '--decision', 'map:model'],
      <String>['--model', 'claude-opus', '--set', 'model="claude-opus"'],
    ]) {
      final result = await exec([...base, ...inputs, ...context()]);
      expect(result, isA<MambaFailureResult>());
      expect(
        (result as MambaFailureResult).message,
        contains('Contradictory Agent conversion inputs'),
      );
      expect(
        fs.file('${project.path}/.claude/agents/reviewer.md').existsSync(),
        isTrue,
      );
      expect(fs.file(target).existsSync(), isFalse);
    }
  });

  test('rejects an unknown decision token before any write', () async {
    writeAgent('${project.path}/.claude/agents/reviewer.md', claudeAgent());
    final result = await exec([
      'transfer',
      'agent',
      '--name',
      'reviewer',
      '--from',
      'claude',
      '--from-scope',
      'project',
      '--to',
      'claude',
      '--to-scope',
      'user',
      '--decision',
      'bogus',
      '--format',
      'json',
      ...context(),
    ]);
    expect(result, isA<MambaFailureResult>());
    expect(
      (result as MambaFailureResult).message,
      contains('Unknown --decision token'),
    );
    expect(
      fs.file('${project.path}/.claude/agents/reviewer.md').existsSync(),
      isTrue,
    );
    expect(
      fs.file('${home.path}/.claude/agents/reviewer.md').existsSync(),
      isFalse,
    );
  });

  test('rejects an unused decision before any write', () async {
    writeAgent('${project.path}/.claude/agents/reviewer.md', claudeAgent());
    final result = await exec([
      'transfer',
      'agent',
      '--name',
      'reviewer',
      '--from',
      'claude',
      '--from-scope',
      'project',
      '--to',
      'codex',
      '--to-scope',
      'project',
      '--model',
      'openai/gpt-5',
      '--effort',
      'high',
      '--decision',
      'omit:tools',
      '--decision',
      'omit:nonexistent',
      '--format',
      'json',
      ...context(),
    ]);
    expect(result, isA<MambaFailureResult>());
    expect(
      (result as MambaFailureResult).message,
      contains('UNUSED_CONVERSION_INPUT'),
    );
    expect(
      fs.file('${project.path}/.claude/agents/reviewer.md').existsSync(),
      isTrue,
    );
    expect(
      fs.file('${project.path}/.codex/agents/reviewer.toml').existsSync(),
      isFalse,
    );
  });

  test('rejects a decision that does not apply to every batch item', () async {
    writeAgent(
      '${project.path}/.claude/agents/with-tools.md',
      claudeAgent(name: 'with-tools'),
    );
    writeAgent(
      '${project.path}/.claude/agents/without-tools.md',
      claudeAgent(name: 'without-tools')
          .replaceAll('tools: [Read, Grep]\n', ''),
    );
    final result = await exec([
      'transfer',
      'agent',
      '--name',
      'with-tools',
      '--name',
      'without-tools',
      '--from',
      'claude',
      '--from-scope',
      'project',
      '--to',
      'codex',
      '--to-scope',
      'project',
      '--model',
      'openai/gpt-5',
      '--effort',
      'high',
      '--decision',
      'omit:tools',
      '--format',
      'json',
      ...context(),
    ]);
    expect(result, isA<MambaFailureResult>());
    expect(
      (result as MambaFailureResult).message,
      contains('INAPPLICABLE_CONVERSION_INPUT'),
    );
    for (final name in const ['with-tools', 'without-tools']) {
      expect(
        fs.file('${project.path}/.claude/agents/$name.md').existsSync(),
        isTrue,
      );
      expect(
        fs.file('${project.path}/.codex/agents/$name.toml').existsSync(),
        isFalse,
      );
    }
  });

  test('rejects effort for an Agent target without an effort field', () async {
    writeAgent('${project.path}/.claude/agents/reviewer.md', '''---
name: reviewer
description: Reviews changes.
---
Review correctness.
''');
    final result = await exec([
      'transfer',
      'agent',
      '--name',
      'reviewer',
      '--from',
      'claude',
      '--from-scope',
      'project',
      '--to',
      'antigravity',
      '--to-scope',
      'project',
      '--effort',
      'high',
      '--format',
      'json',
      ...context(),
    ]);
    expect(result, isA<MambaFailureResult>());
    final message = (result as MambaFailureResult).message;
    expect(message, contains('UNREPRESENTABLE_FIELD'));
    expect(message, contains('no effort field'));
    expect(
      fs.file('${project.path}/.claude/agents/reviewer.md').existsSync(),
      isTrue,
    );
  });

  test('rejects an unrepresentable model for an instruction target', () async {
    writeAgent('${project.path}/.claude/agents/reviewer.md', '''---
name: reviewer
description: Reviews changes.
---
Review correctness.
''');
    final result = await exec([
      'transfer',
      'agent',
      '--name',
      'reviewer',
      '--from',
      'claude',
      '--from-scope',
      'project',
      '--to',
      'claude',
      '--to-scope',
      'user',
      '--as',
      'skill',
      '--model',
      'claude-opus',
      '--format',
      'json',
      ...context(),
    ]);
    expect(result, isA<MambaFailureResult>());
    expect(
      (result as MambaFailureResult).message,
      contains('UNREPRESENTABLE_FIELD'),
    );
    expect(
      fs.file('${project.path}/.claude/agents/reviewer.md').existsSync(),
      isTrue,
    );
    expect(
      fs.file('${home.path}/.claude/skills/reviewer/SKILL.md').existsSync(),
      isFalse,
    );
  });

  test(
    'rejects reference mappings for Agent to instruction conversion',
    () async {
      writeAgent('${project.path}/.claude/agents/reviewer.md', '''---
name: reviewer
description: Reviews changes.
---
Review correctness.
''');
      final result = await exec([
        'transfer',
        'agent',
        '--name',
        'reviewer',
        '--from',
        'claude',
        '--from-scope',
        'project',
        '--to',
        'claude',
        '--to-scope',
        'user',
        '--as',
        'skill',
        '--reference',
        'skill:source=target',
        '--format',
        'json',
        ...context(),
      ]);
      expect(result, isA<MambaFailureResult>());
      expect(
        (result as MambaFailureResult).message,
        contains('UNSUPPORTED_CONVERSION_INPUT'),
      );
      expect(
        fs.file('${project.path}/.claude/agents/reviewer.md').existsSync(),
        isTrue,
      );
      expect(
        fs.file('${home.path}/.claude/skills/reviewer/SKILL.md').existsSync(),
        isFalse,
      );
    },
  );
}

final class _AutoDecisionInteraction implements TransferInteraction {
  @override
  bool get available => true;

  @override
  Future<String?> ask(String prompt) async {
    final match = RegExp(r'(?:decision|value) for ([^ (]+)').firstMatch(prompt);
    final field = match?.group(1) ?? 'field';
    if (field == 'tools' || field == 'allowed-tools') {
      return 'omit:$field';
    }
    if (field == 'model') return 'openai/gpt-5';
    if (field == 'effort') return 'high';
    return 'map:$field';
  }
}
