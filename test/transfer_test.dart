import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/transfer/transfer_discovery.dart';
import 'package:agent_resource/src/transfer/transfer_orchestration_service.dart';
import 'package:agent_resource/transfer.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:test/test.dart';

void main() {
  late fslib.FileSystem fs;
  late fslib.Directory project;
  late fslib.Directory home;
  late LifecycleStateService state;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    project = fs.directory('/sandbox/project')..createSync(recursive: true);
    home = fs.directory('/sandbox/home')..createSync(recursive: true);
    fs.directory('${project.path}/.git').createSync();
    fs.directory('/sandbox/state').createSync();
    state = LifecycleStateService(io: LifecycleIO(fs: fs));
  });

  TransferCommand command() =>
      TransferCommand(state: state, fileSystem: fs, hasTerminal: () => false);

  List<String> context() => [
    '--operation-dir',
    '${project.path}/',
    '--project-root',
    '${project.path}/',
    '--home',
    '${home.path}/',
    '--state-dir',
    '/sandbox/state/',
  ];

  test('shows help without constructing an operation context', () async {
    final result = await Executor('test', 'Test.', '1.0.0', [
      command(),
    ]).fake().execute(['transfer', '--help']);

    expect(
      result,
      isA<MambaSuccessResult>()
          .having((value) => value.exitCode, 'exit code', 0)
          .having(
            (value) => value.output?.contains('Move Skills'),
            'help includes transfer description',
            true,
          ),
    );
  });

  test('prints a body-free JSON inventory in unattended mode', () async {
    final skill = fs.directory('${project.path}/.claude/skills/review')
      ..createSync(recursive: true);
    fs
        .file('${skill.path}/SKILL.md')
        .writeAsStringSync(
          '---\nname: review\ndescription: Review changes.\n---\nRead the diff.\n',
        );

    final result = await Executor('test', 'Test.', '1.0.0', [command()])
        .fake()
        .execute([
          'transfer',
          '--unattended',
          '--format',
          'json',
          ...context(),
        ]);

    expect(result, isA<MambaSuccessResult>());
    final output = (result as MambaSuccessResult).output!;
    expect(output, contains('"command":"transfer"'));
    expect(output, contains('"name":"review"'));
    expect(output, isNot(contains('Read the diff.')));
  });

  test('plans an explicit move without mutating the source', () async {
    final skill = fs.directory('${project.path}/.claude/skills/review')
      ..createSync(recursive: true);
    fs
        .file('${skill.path}/SKILL.md')
        .writeAsStringSync(
          '---\nname: review\ndescription: Review changes.\n---\nRead the diff.\n',
        );
    final options = LifecycleOptions(
      processWorkingDirectory: project.path,
      scope: LifecycleScope.project,
      cwd: project.path,
      projectRoot: project.path,
      home: home.path,
      stateDir: '/sandbox/state',
    );
    final service = TransferOrchestrationService(
      state: state,
      options: options,
      fs: fs,
    );
    final inventory = await service.discovery.discover(
      TransferDiscoveryInput(
        options: options,
        harnessVersions: const {'claude': '2.0.0'},
      ),
    );
    final occurrence = inventory.occurrences.singleWhere(
      (item) => item.name == 'review' && item.harness.wireName == 'claude',
    );

    final result = await Executor('test', 'Test.', '1.0.0', [command()])
        .fake()
        .execute([
          'transfer',
          '--move',
          '${occurrence.occurrenceId}=user/claude/skill',
          '--harness-version',
          'claude=2.0.0',
          '--format',
          'json',
          ...context(),
        ]);

    expect(result, isA<MambaSuccessResult>());
    final output = (result as MambaSuccessResult).output!;
    expect(output, contains('"status":"ready"'));
    expect(fs.typeSync(skill.path), fslib.FileSystemEntityType.directory);
  });

  test('lists transfer recovery evidence without mutating state', () async {
    final result = await Executor('test', 'Test.', '1.0.0', [command()])
        .fake()
        .execute([
          'transfer',
          '--recovery',
          'list',
          '--format',
          'json',
          ...context(),
        ]);

    expect(result, isA<MambaSuccessResult>());
    expect(
      (result as MambaSuccessResult).output,
      contains('"status":"listed"'),
    );
  });

  test('rejects malformed move syntax before discovery', () async {
    final result = await Executor('test', 'Test.', '1.0.0', [
      command(),
    ]).fake().execute(['transfer', '--move', 'not-a-request']);

    expect(
      result,
      isA<MambaFailureResult>()
          .having((value) => value.exitCode, 'exit code', 4)
          .having(
            (value) => value.message,
            'message',
            contains('<occurrence-id>=<scope>/<harness>/<kind>'),
          ),
    );
  });
}
