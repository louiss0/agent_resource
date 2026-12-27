import 'dart:convert';

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/src/agent_inspection.dart';
import 'package:agent_resource/src/lifecycle/ledger_store.dart';
import 'package:agent_resource/src/services/agent_lifecycle_service.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/services/skill_lifecycle_service.dart';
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

  LifecycleOptions options() => LifecycleOptions(
    processWorkingDirectory: project.path,
    scope: LifecycleScope.project,
    cwd: project.path,
    projectRoot: project.path,
    home: home.path,
    stateDir: stateDir.path,
    approved: true,
  );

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

  Future<String> installManagedSkill(
    String name, {
    String description = 'Managed skill.',
    String body = 'Skill body.',
    String extraFrontmatter = '',
  }) async {
    final source = fs.directory('/sandbox/source-$name')
      ..createSync(recursive: true);
    fs
        .file('${source.path}/SKILL.md')
        .writeAsStringSync(
          '---\nname: $name\ndescription: $description\n'
          '$extraFrontmatter---\n$body\n',
        );
    final state = LifecycleStateService(io: LifecycleIO(fs: fs));
    final service = SkillLifecycleService(state: state, fileSystem: fs);
    final installed = await service.install(
      SkillInstallInput(
        options: options(),
        source: source.path,
        destination: SkillDestination.claude,
        harnesses: const <SkillHarness>[SkillHarness.claude],
      ),
    );
    return installed.data['installationId']! as String;
  }

  Future<String> installManagedAgent(
    String name, {
    String description = 'Reviews changes.',
    String body = 'Review correctness.',
    String extraFrontmatter = '',
  }) async {
    final source = fs.file('/sandbox/$name.md')
      ..writeAsStringSync(
        '---\nname: $name\ndescription: $description\n'
        '$extraFrontmatter---\n$body\n',
      );
    final state = LifecycleStateService(io: LifecycleIO(fs: fs));
    final service = AgentLifecycleService(state: state, fileSystem: fs);
    final installed = await service.install(
      AgentInstallInput(
        options: options(),
        source: source.path,
        harness: AgentHarness.claude,
      ),
    );
    return installed.data['installationId']! as String;
  }

  String seedManagedPromptTemplate(
    String name, {
    String description = 'Managed prompt.',
    String body = 'Prompt body.',
  }) {
    final root = '${project.path}/.pi/prompts';
    final file = fs.file('$root/$name.md')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '---\nname: $name\ndescription: $description\n---\n$body\n',
      );
    final state = LifecycleStateService(io: LifecycleIO(fs: fs));
    final resolved = LifecycleContext.resolve(options(), fileSystem: fs);
    final record = InstallationRecord(
      installationId: 'ins_0123456789abcdef0123456789abcdef',
      kind: ArtifactKind.promptTemplate,
      scope: LifecycleScope.project,
      nativeDestination: 'pi',
      nativeForm: 'prompt-template',
      location: file.path,
      nativeRoot: root,
      name: name,
      nativeProfile: 'pi',
      validatedProfiles: const <String>['pi'],
      knownConsumers: const <String>['pi'],
      baseline: state.baselineFor(file.path, ArtifactKind.promptTemplate),
      lifecycle: 'live',
      origin: const <String, Object?>{'status': 'unknown'},
      backupIds: const <String>[],
      transactionId: null,
    );
    LedgerStore(state.io).writeAll(resolved.stateRoot(), <InstallationRecord>[
      record,
    ], preserveUnknownKeys: true);
    return record.installationId;
  }

  List<InstallationRecord> liveRecords(LifecycleScope scope) {
    final state = LifecycleStateService(io: LifecycleIO(fs: fs));
    final resolved = LifecycleContext.resolve(
      options().copyWith(scope: scope),
      fileSystem: fs,
    );
    return state
        .records(resolved)
        .where((record) => record.lifecycle == 'live')
        .toList();
  }

  void refreshManagedBaselines() {
    final state = LifecycleStateService(io: LifecycleIO(fs: fs));
    final resolved = LifecycleContext.resolve(options(), fileSystem: fs);
    final ledger = LedgerStore(state.io);
    final records = ledger.read(resolved.stateRoot());
    ledger.writeAll(resolved.stateRoot(), <InstallationRecord>[
      for (final record in records)
        record.copyWith(
          baseline: state.baselineFor(record.location, record.kind),
        ),
    ], preserveUnknownKeys: true);
  }

  test('converts a managed Agent to a managed Skill', () async {
    final id = await installManagedAgent('reviewer');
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
        '--as',
        'skill',
        '--format',
        'json',
        ...context(),
      ]),
    );
    expect(report['outcome'], 'transferred', reason: report.toString());
    final target = '${home.path}/.claude/skills/reviewer/SKILL.md';
    expect(fs.file(target).existsSync(), isTrue);
    expect(fs.file(target).readAsStringSync(), contains('Review correctness.'));
    expect(
      fs.typeSync('${project.path}/.claude/agents/reviewer.md'),
      fslib.FileSystemEntityType.notFound,
    );
    final records = liveRecords(LifecycleScope.user);
    final record = records.singleWhere((item) => item.installationId == id);
    expect(record.kind, ArtifactKind.skillCopy);
    expect(record.nativeForm, 'skill-copy');
    expect(record.origin['conversionLineageId'], isA<String>());
    expect(record.origin['convertedFromKind'], 'agent-file');
    final items = (report['data']! as Map)['items']! as List;
    expect(items, hasLength(1));
    expect((items.single as Map)['targetArtifactKind'], 'skill-copy');
    expect((items.single as Map)['conversion'], isA<Map<String, Object?>>());
  });

  test('converts a managed Agent to a skill-backed Prompt', () async {
    await installManagedAgent('reviewer');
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
        '--as',
        'prompt',
        '--format',
        'json',
        ...context(),
      ]),
    );
    expect(report['outcome'], 'transferred', reason: report.toString());
    final target = '${home.path}/.claude/skills/reviewer/SKILL.md';
    expect(fs.file(target).existsSync(), isTrue);
    expect(
      fs.file(target).readAsStringSync(),
      contains('disable-model-invocation: true'),
    );
  });

  test('converts a managed Agent to a Pi Prompt template', () async {
    await installManagedAgent('reviewer');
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
        'pi',
        '--to-scope',
        'user',
        '--as',
        'prompt',
        '--format',
        'json',
        ...context(),
      ]),
    );
    expect(report['outcome'], 'transferred', reason: report.toString());
    final target = '${home.path}/.pi/agent/prompts/reviewer.md';
    expect(fs.file(target).existsSync(), isTrue);
    final records = liveRecords(LifecycleScope.user);
    expect(records.single.kind, ArtifactKind.promptTemplate);
    expect(records.single.nativeForm, 'prompt-template');
  });

  test('moves a managed Skill across harnesses within one scope', () async {
    await installManagedSkill('review');
    final report = jsonOf(
      await exec([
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
        'project',
        '--format',
        'json',
        ...context(),
      ]),
    );
    expect(report['outcome'], 'transferred', reason: report.toString());
    expect(
      fs.file('${project.path}/.codex/skills/review/SKILL.md').existsSync(),
      isTrue,
    );
    expect(
      fs.typeSync('${project.path}/.claude/skills/review'),
      fslib.FileSystemEntityType.notFound,
    );
    final records = liveRecords(LifecycleScope.project);
    expect(records, hasLength(1));
    expect(records.single.nativeDestination, 'codex');
  });

  test('converts a managed Skill to a Prompt', () async {
    await installManagedSkill('review');
    final report = jsonOf(
      await exec([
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
        '--as',
        'prompt',
        '--format',
        'json',
        ...context(),
      ]),
    );
    expect(report['outcome'], 'transferred', reason: report.toString());
    final target = '${home.path}/.codex/skills/review/SKILL.md';
    expect(fs.file(target).existsSync(), isTrue);
    final content = fs.file(target).readAsStringSync();
    expect(content, contains('disable-model-invocation: true'));
    expect(
      fs
          .file('${home.path}/.codex/skills/review/agents/openai.yaml')
          .existsSync(),
      isTrue,
    );
  });

  test('converts a managed Pi Prompt template to a Skill', () async {
    final id = seedManagedPromptTemplate('review');
    final report = jsonOf(
      await exec([
        'transfer',
        'prompt',
        '--name',
        'review',
        '--from',
        'pi',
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
      ]),
    );
    expect(report['outcome'], 'transferred', reason: report.toString());
    final target = '${home.path}/.claude/skills/review/SKILL.md';
    expect(fs.file(target).existsSync(), isTrue);
    expect(fs.file(target).readAsStringSync(), contains('Prompt body.'));
    expect(
      fs.typeSync('${project.path}/.pi/prompts/review.md'),
      fslib.FileSystemEntityType.notFound,
    );
    final record = liveRecords(LifecycleScope.user).single;
    expect(record.installationId, id);
    expect(record.kind, ArtifactKind.skillCopy);
  });

  test('converts a managed Pi Prompt template to an Agent', () async {
    seedManagedPromptTemplate('review');
    final report = jsonOf(
      await exec([
        'transfer',
        'prompt',
        '--name',
        'review',
        '--from',
        'pi',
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
      ]),
    );
    expect(report['outcome'], 'transferred', reason: report.toString());
    final target = '${home.path}/.claude/agents/review.md';
    expect(fs.file(target).existsSync(), isTrue);
    expect(fs.file(target).readAsStringSync(), contains('Prompt body.'));
    expect(
      fs.typeSync('${project.path}/.pi/prompts/review.md'),
      fslib.FileSystemEntityType.notFound,
    );
    expect(
      liveRecords(LifecycleScope.user).single.kind,
      ArtifactKind.agentFile,
    );
  });

  test('converts a managed Skill to an Agent', () async {
    await installManagedSkill('review');
    final report = jsonOf(
      await exec([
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
      ]),
    );
    expect(report['outcome'], 'transferred', reason: report.toString());
    final target = '${home.path}/.claude/agents/review.md';
    expect(fs.file(target).existsSync(), isTrue);
    expect(fs.file(target).readAsStringSync(), contains('Skill body.'));
    expect(
      fs.typeSync('${project.path}/.claude/skills/review'),
      fslib.FileSystemEntityType.notFound,
    );
    final record = liveRecords(LifecycleScope.user).single;
    expect(record.kind, ArtifactKind.agentFile);
    expect(record.nativeProfile, 'claude');
  });

  test(
    'blocks a managed conversion with bundled resources before writing',
    () async {
      await installManagedSkill('review');
      fs
          .file('${project.path}/.claude/skills/review/references/notes.txt')
          .createSync(recursive: true);
      fs
          .file('${project.path}/.claude/skills/review/references/notes.txt')
          .writeAsStringSync('owned member');
      // Refresh the managed baseline after adding the bundled resource so the
      // ownership preflight accepts the source.
      refreshManagedBaselines();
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
      expect(result, isA<MambaFailureResult>());
      expect(
        (result as MambaFailureResult).message,
        contains('UNREPRESENTABLE_RESOURCE'),
      );
      expect(
        fs.directory('${project.path}/.claude/skills/review').existsSync(),
        isTrue,
      );
      expect(
        fs.typeSync('${home.path}/.claude/agents/review.md'),
        fslib.FileSystemEntityType.notFound,
      );
    },
  );

  test('rolls back a managed cross-kind conversion from evidence', () async {
    final id = await installManagedAgent('reviewer');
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
        '--as',
        'skill',
        '--format',
        'json',
        ...context(),
      ]),
    );
    final transactionId = (report['data']! as Map)['transactionId']! as String;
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
    final source = '${project.path}/.claude/agents/reviewer.md';
    expect(fs.file(source).existsSync(), isTrue);
    expect(fs.file(source).readAsStringSync(), contains('Review correctness.'));
    expect(
      fs.typeSync('${home.path}/.claude/skills/reviewer'),
      fslib.FileSystemEntityType.notFound,
    );
    final projectRecord = liveRecords(LifecycleScope.project).single;
    expect(projectRecord.installationId, id);
    expect(projectRecord.kind, ArtifactKind.agentFile);
    expect(liveRecords(LifecycleScope.user), isEmpty);
  });

  test('converts a managed Skill to a Prompt in place', () async {
    final id = await installManagedSkill('review');
    final path = '${project.path}/.claude/skills/review/SKILL.md';
    final report = jsonOf(
      await exec([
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
        'project',
        '--as',
        'prompt',
        '--format',
        'json',
        ...context(),
      ]),
    );
    expect(report['outcome'], 'transferred', reason: report.toString());
    expect(fs.file(path).existsSync(), isTrue);
    expect(
      fs.file(path).readAsStringSync(),
      contains('disable-model-invocation: true'),
    );
    final record = liveRecords(LifecycleScope.project).single;
    expect(record.installationId, id);
    expect(record.kind, ArtifactKind.skillCopy);
    expect(record.origin['conversionLineageId'], isA<String>());
  });

  test('rolls back an in-place managed conversion', () async {
    await installManagedSkill('review');
    final path = '${project.path}/.claude/skills/review/SKILL.md';
    final original = fs.file(path).readAsStringSync();
    final report = jsonOf(
      await exec([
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
        'project',
        '--as',
        'prompt',
        '--format',
        'json',
        ...context(),
      ]),
    );
    final transactionId = report['transactionId']! as String;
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
    expect(fs.file(path).readAsStringSync(), original);
    final record = liveRecords(LifecycleScope.project).single;
    expect(record.origin['conversionLineageId'], isNull);
  });

  test('converts a managed Skill to a Pi Prompt template', () async {
    await installManagedSkill('review');
    final report = jsonOf(
      await exec([
        'transfer',
        'skill',
        '--name',
        'review',
        '--from',
        'claude',
        '--from-scope',
        'project',
        '--to',
        'pi',
        '--to-scope',
        'user',
        '--as',
        'prompt',
        '--format',
        'json',
        ...context(),
      ]),
    );
    expect(report['outcome'], 'transferred', reason: report.toString());
    final target = '${home.path}/.pi/agent/prompts/review.md';
    expect(fs.file(target).existsSync(), isTrue);
    expect(fs.file(target).readAsStringSync(), contains('Skill body.'));
    expect(
      fs.typeSync('${project.path}/.claude/skills/review'),
      fslib.FileSystemEntityType.notFound,
    );
    expect(
      liveRecords(LifecycleScope.user).single.kind,
      ArtifactKind.promptTemplate,
    );
  });

  test('converts a managed skill-backed Prompt across harnesses', () async {
    await installManagedSkill(
      'review',
      extraFrontmatter: 'disable-model-invocation: true\n',
    );
    final report = jsonOf(
      await exec([
        'transfer',
        'prompt',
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
      ]),
    );
    expect(report['outcome'], 'transferred', reason: report.toString());
    final target = '${home.path}/.codex/skills/review';
    expect(fs.file('$target/SKILL.md').existsSync(), isTrue);
    expect(fs.file('$target/agents/openai.yaml').existsSync(), isTrue);
    expect(
      fs.typeSync('${project.path}/.claude/skills/review'),
      fslib.FileSystemEntityType.notFound,
    );
  });

  test('converts a managed Agent to another harness Agent', () async {
    await installManagedAgent('reviewer');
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
        'codex',
        '--to-scope',
        'user',
        '--format',
        'json',
        ...context(),
      ]),
    );
    expect(report['outcome'], 'transferred', reason: report.toString());
    final target = '${home.path}/.codex/agents/reviewer.toml';
    expect(fs.file(target).existsSync(), isTrue);
    expect(fs.file(target).readAsStringSync(), contains('Review correctness.'));
    expect(
      fs.typeSync('${project.path}/.claude/agents/reviewer.md'),
      fslib.FileSystemEntityType.notFound,
    );
    final record = liveRecords(LifecycleScope.user).single;
    expect(record.kind, ArtifactKind.agentFile);
    expect(record.nativeForm, 'codex-agent-file');
    expect(record.nativeProfile, 'codex');
  });

  test(
    'fails closed when a managed Agent conversion lacks a decision',
    () async {
      await installManagedAgent(
        'reviewer',
        extraFrontmatter: 'tools: [Read, Grep]\n',
      );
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
        '--unattended',
        '--format',
        'json',
        ...context(),
      ]);
      expect(result, isA<MambaFailureResult>());
      expect(
        (result as MambaFailureResult).message,
        contains('CONVERSION_DECISION_REQUIRED'),
      );
      expect(
        fs.file('${project.path}/.claude/agents/reviewer.md').existsSync(),
        isTrue,
      );
      expect(
        fs.typeSync('${home.path}/.claude/skills/reviewer'),
        fslib.FileSystemEntityType.notFound,
      );
    },
  );

  test('dry-run plans a managed conversion without writing', () async {
    await installManagedAgent('reviewer');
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
        '--as',
        'skill',
        '--dry-run',
        '--format',
        'json',
        ...context(),
      ]),
    );
    expect(report['outcome'], 'planned');
    expect(
      fs.file('${project.path}/.claude/agents/reviewer.md').existsSync(),
      isTrue,
    );
    expect(
      fs.typeSync('${home.path}/.claude/skills/reviewer'),
      fslib.FileSystemEntityType.notFound,
    );
    expect(
      liveRecords(LifecycleScope.project).single.kind,
      ArtifactKind.agentFile,
    );
    expect(liveRecords(LifecycleScope.user), isEmpty);
  });
}
