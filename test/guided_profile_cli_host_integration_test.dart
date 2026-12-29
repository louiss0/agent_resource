@Tags(['host-integration'])
library;

import 'dart:convert';
import 'dart:io' show Platform, Process;

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/src/services/guided_authoring_service.dart';
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:mamba/mamba.dart' show ProcessedStandardInput;
import 'package:test/test.dart';

void main() {
  group('guided profile host integration', () {
    test('prints a replayable command including a guided field', () async {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/project').createSync();
      fs.directory('/home').createSync();
      fs.file('/project/body file.txt').writeAsStringSync('SECRET BODY');
      final result =
          await createExecutor(
            fileSystem: fs,
            guided: GuidedAuthoringService(
              fileSystem: fs,
              terminal: () => true,
              ask: (_) async => "Reviewer's work",
            ),
          ).fake().execute([
            'skill',
            'create',
            '--operation-dir',
            '/project/',
            '--home',
            '/home/',
            '--profile',
            'claude',
            '--name',
            'demo',
            '--body-file',
            '/project/body file.txt',
          ]);
      expect(
        result,
        isA<MambaSuccessResult>(),
        reason: result is MambaFailureResult ? result.message : null,
      );
      final output = (result as MambaSuccessResult).output!;
      expect(output, contains('Explicit command'));
      expect(output, isNot(contains('SECRET BODY')));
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
      expect(args, containsAllInOrder(['--description', "Reviewer's work"]));
      final replay = await createExecutor(
        fileSystem: fs,
        guided: GuidedAuthoringService(fileSystem: fs, terminal: () => false),
      ).fake().execute(args);
      expect(
        replay,
        isA<MambaSuccessResult>(),
        reason: replay is MambaFailureResult ? replay.message : null,
      );
    });
    test('guides the missing native profile', () async {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/project').createSync();
      fs.directory('/home').createSync();
      final questions = <String>[];
      final result =
          await createExecutor(
            fileSystem: fs,
            guided: GuidedAuthoringService(
              fileSystem: fs,
              terminal: () => true,
              ask: (question) async {
                questions.add(question);
                return 'claude';
              },
            ),
          ).fake().execute([
            'skill',
            'create',
            '--operation-dir',
            '/project/',
            '--home',
            '/home/',
            '--name',
            'demo',
            '--description',
            'Demo.',
            '--body-text',
            'Body.',
          ]);
      expect(
        result,
        isA<MambaSuccessResult>(),
        reason: result is MambaFailureResult ? result.message : null,
      );
      expect(questions.single, contains('claude'));
      expect(questions.single, contains('codex'));
      expect(questions.single, contains('pi'));
      expect(questions.single, contains('antigravity'));
      final output = (result as MambaSuccessResult).output!;
      expect(output, contains('planned'));
      expect(output, contains('--body-stdin'));
      expect(
        output,
        contains('provide the original instruction text on stdin'),
      );
      expect(output, isNot(contains('--body-text Body.')));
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
      final replay =
          await createExecutor(
                fileSystem: fs,
                guided: GuidedAuthoringService(
                  fileSystem: fs,
                  terminal: () => false,
                ),
              )
              .fake(standardInput: ProcessedStandardInput(utf8.encode('Body.')))
              .execute(args);
      expect(
        replay,
        isA<MambaSuccessResult>(),
        reason: replay is MambaFailureResult ? replay.message : null,
      );
    });
  });
}
