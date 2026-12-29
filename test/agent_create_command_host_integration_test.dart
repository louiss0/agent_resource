@Tags(['host-integration'])
library;

import 'dart:convert';
import 'dart:io' show Platform, Process;

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/src/services/guided_authoring_service.dart';
import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:test/test.dart';

final class _Fixture {
  const _Fixture(this.fs, this.root, this.project, this.home, this.codex);

  final FileSystem fs;
  final Directory root;
  final Directory project;
  final Directory home;
  final Directory codex;
}

Future<_Fixture> _fixture() async {
  final fs = MemoryFileSystem(style: FileSystemStyle.posix);
  final root = fs.directory('/sandbox')..createSync();
  final project = fs.directory(fs.path.join(root.path, 'project'))
    ..createSync();
  final home = fs.directory(fs.path.join(root.path, 'home'))..createSync();
  final codex = fs.directory(fs.path.join(root.path, 'codex'))..createSync();
  return _Fixture(fs, root, project, home, codex);
}

List<String> _context(_Fixture fixture) => [
  '--scope',
  'project',
  '--operation-dir',
  '${fixture.project.path}${fixture.fs.path.separator}',
  '--project-root',
  '${fixture.project.path}${fixture.fs.path.separator}',
  '--home',
  '${fixture.home.path}${fixture.fs.path.separator}',
  '--codex-home',
  '${fixture.codex.path}${fixture.fs.path.separator}',
];

File _definition(_Fixture fixture) =>
    fixture.fs.file(
        fixture.fs.path.join(
          fixture.project.path,
          '.codex',
          'roles',
          'reviewer.toml',
        ),
      )
      ..createSync(recursive: true)
      ..writeAsStringSync(
        'name = "reviewer"\ndescription = "Reviews."\n'
        'developer_instructions = "Original."\n',
      );

File _config(_Fixture fixture) {
  final other = fixture.fs.file(
    fixture.fs.path.join(fixture.project.path, '.codex', 'roles', 'other.toml'),
  )..createSync(recursive: true);
  other.writeAsStringSync(
    'name = "other"\ndescription = "Other."\n'
    'developer_instructions = "Other body."\n',
  );
  return fixture.fs.file(
      fixture.fs.path.join(fixture.project.path, '.codex', 'config.toml'),
    )
    ..createSync(recursive: true)
    ..writeAsStringSync(
      '[agents.other]\ndescription = "Other."\nconfig_file = "roles/other.toml"\n',
    );
}

void main() {
  late _Fixture fixture;
  late MambaExecutor<MambaExecutionResult> executor;

  setUp(() async {
    fixture = await _fixture();
    executor = createExecutor(
      fileSystem: fixture.fs,
      guided: GuidedAuthoringService(
        fileSystem: fixture.fs,
        terminal: () => false,
        ask: (label) async => null,
        confirm: (summary) async => true,
      ),
    ).fake();
  });

  tearDown(() async {
    await fixture.root.delete(recursive: true);
  });

  test('prints a replayable guided bound-role command', () async {
    final definition = _definition(fixture);
    final config = _config(fixture);
    final interactive = createExecutor(
      fileSystem: fixture.fs,
      guided: GuidedAuthoringService(
        fileSystem: fixture.fs,
        terminal: () => true,
      ),
    ).fake();
    final result = await interactive.execute([
      'agent',
      'create',
      '--role-key',
      'reviewer',
      '--config-file',
      config.path,
      '--ownership',
      'both',
      '--definition-source',
      definition.path,
      '--ack-clients-stopped',
      ..._context(fixture),
    ]);
    expect(
      result,
      isA<MambaSuccessResult>(),
      reason: result is MambaFailureResult ? result.message : null,
    );
    final output = (result as MambaSuccessResult).output!;
    expect(output, contains('Explicit command ('));
    final command = output.split('\n').last.split('): ').last;
    final shell = await Process.run(
      Platform.isWindows ? 'powershell.exe' : 'sh',
      Platform.isWindows
          ? [
              '-NoProfile',
              '-Command',
              'function agent_resource { \$args | ConvertTo-Json -Compress }; $command',
            ]
          : ['-c', 'agent_resource() { printf "%s\\n" "\$@"; }; $command'],
    );
    expect(shell.exitCode, 0, reason: '${shell.stderr}');
    final args = Platform.isWindows
        ? (jsonDecode(shell.stdout as String) as List).cast<String>()
        : (shell.stdout as String).trimRight().split('\n');
    final replay = await executor.execute(args);
    expect(
      replay,
      isA<MambaSuccessResult>(),
      reason: replay is MambaFailureResult ? replay.message : null,
    );
  });
}
