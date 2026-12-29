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

void main() {
  group('skill authoring host integration', () {
    late FileSystem fs;
    late Directory source;
    late Directory project;
    late Directory home;
    late MambaExecutor<MambaExecutionResult> executor;

    setUp(() {
      fs = MemoryFileSystem(style: FileSystemStyle.posix);
      final sandbox = fs.directory('/sandbox')..createSync();
      project = fs.directory(fs.path.join(sandbox.path, 'project'))
        ..createSync();
      home = fs.directory(fs.path.join(sandbox.path, 'home'))..createSync();
      fs.directory(fs.path.join(sandbox.path, 'state')).createSync();
      source = fs.directory(fs.path.join(sandbox.path, 'source'))
        ..createSync(recursive: true);
      fs
          .file(fs.path.join(source.path, 'SKILL.md'))
          .writeAsStringSync(
            '---\nname: source\ndescription: Source.\n---\nBody.\n',
          );
      executor = createExecutor(
        fileSystem: fs,
        guided: GuidedAuthoringService(fileSystem: fs, terminal: () => false),
      ).fake();
    });

    test('prints a replayable guided clone command', () async {
      final interactive = createExecutor(
        fileSystem: fs,
        guided: GuidedAuthoringService(fileSystem: fs, terminal: () => true),
      ).fake();
      final result = await interactive.execute([
        'skill',
        'clone',
        '--profile',
        'claude',
        '--source',
        source.path,
        '--name',
        'copy',
        '--operation-dir',
        '${project.path}/',
        '--home',
        '${home.path}/',
      ]);
      expect(
        result,
        isA<MambaSuccessResult>(),
        reason: result is MambaFailureResult ? result.message : null,
      );
      final output = (result as MambaSuccessResult).output!;
      expect(output, contains('Explicit command ('));
      expect(output, contains('--source ${source.path}'));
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
  });
}
