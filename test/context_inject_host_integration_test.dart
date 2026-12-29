@Tags(['host-integration'])
library;

import 'dart:convert';
import 'dart:io' show Platform, Process;

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/context_inject.dart';
import 'package:agent_resource/src/context/context_types.dart';
import 'package:agent_resource/src/services/context_injection_service.dart';
import 'package:agent_resource/src/services/context_template_service.dart';
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:test/test.dart';

import 'support/context_test_support.dart';

void main() {
  final fs = MemoryFileSystem(style: FileSystemStyle.posix);
  for (final directory in [
    '/sandbox/project',
    '/sandbox/home',
    '/sandbox/state',
  ]) {
    fs.directory(directory).createSync(recursive: true);
  }
  const templateDir = '/sandbox/state/context-templates';
  List<String> command(List<String> extra) =>
      contextCommandArgs('inject', extra, includeInjectRoots: true);
  void writeTemplate(String name, String content) {
    fs.file('$templateDir/$name.md')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  Future<MambaExecutionResult> execWith(
    ContextInjectCommand injected,
    List<String> extra,
  ) => createExecutor(
    fileSystem: fs,
    contextInject: injected,
  ).fake().execute(command(extra));

  final injection = ContextInjectionService(fileSystem: fs);
  final templates = ContextTemplateService(fileSystem: fs);
  test('prints a quoted explicit command without template content', () async {
    writeTemplate('styles', 'PRIVATE_CREDENTIAL_CONTENT\n');
    fs.directory("/sandbox/project/it's here").createSync();
    final injected = ContextInjectCommand(
      injection,
      templates,
      selectHarnesses: () async => [ContextHarness.pi],
      selectTemplate: (_) async => 'styles',
      hasTerminal: () => true,
    );
    final result = await execWith(injected, [
      '--interactive',
      '--folder',
      "it's here",
    ]);
    expect(
      result,
      isA<MambaSuccessResult>(),
      reason: result is MambaFailureResult ? result.message : null,
    );
    final output = (result as MambaSuccessResult).output!;
    expect(output, contains('Explicit command ('));
    expect(output, contains('--scope project'));
    expect(output, contains('--harness pi'));
    expect(
      output,
      contains(
        Platform.isWindows
            ? "--folder 'it''s here'"
            : "--folder 'it'\\''s here'",
      ),
    );
    expect(output, isNot(contains('PRIVATE_CREDENTIAL_CONTENT')));
    final commandLine = output.split('\n').last.split('): ').last;
    final shell = await Process.run(
      Platform.isWindows ? 'powershell.exe' : 'sh',
      Platform.isWindows
          ? [
              '-NoProfile',
              '-Command',
              'function agent_resource { \$args | ConvertTo-Json -Compress }; $commandLine',
            ]
          : ['-c', 'agent_resource() { printf "%s\\n" "\$@"; }; $commandLine'],
    );
    expect(shell.exitCode, 0, reason: '${shell.stderr}');
    final List<String> arguments;
    if (Platform.isWindows) {
      arguments = (jsonDecode(shell.stdout as String) as List).cast<String>();
    } else {
      arguments = (shell.stdout as String).trimRight().split('\n');
    }
    expect(arguments, containsAllInOrder(['--folder', "it's here"]));
    final replay = await createExecutor(
      fileSystem: fs,
      contextInject: injected,
    ).fake().execute(arguments);
    expect(
      replay,
      isA<MambaSuccessResult>(),
      reason: replay is MambaFailureResult ? replay.message : null,
    );
    expect(
      (replay as MambaSuccessResult).output,
      contains("/sandbox/project/it's here/AGENTS.md"),
    );
  });
}
