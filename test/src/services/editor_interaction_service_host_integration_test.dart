@Tags(['host-integration'])
library;

import 'dart:io';

import 'package:agent_resource/src/authoring/authoring_inputs.dart';
import 'package:agent_resource/src/authoring/editor_process.dart';
import 'package:agent_resource/src/services/editor_interaction_service.dart';
import 'package:agent_resource/src/services/instruction_draft_service.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:file/memory.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/trusted_temp.dart';

void main() {
  group('editor interaction', () {
    late MemoryFileSystem fs;
    late LifecycleOptions options;
    late InstructionDraftService drafts;
    late List<EditorProcessRequest> requests;
    late List<EditorAcknowledgementRequest> acknowledgements;
    late List<EditorRecoveryRequest> recoveries;
    late EditorInteractionService service;

    const body = 'First line\nSecond line\n';

    EditorInteractionService buildService({
      EditorProcessRunner? processRunner,
      EditorPlatformLauncher? platformLauncher,
      EditorAcknowledgement? acknowledge,
      EditorRecoveryPrompt? recover,
      EditorSessionEnvironment? environment,
      EditorProgramResolver? executables,
      bool provideRecover = true,
    }) => EditorInteractionService(
      drafts: drafts,
      processRunner:
          processRunner ??
          (request) async {
            requests.add(request);
            return const EditorProcessOutcome(started: true, exitCode: 0);
          },
      platformLauncher: platformLauncher,
      environment:
          environment ??
          const EditorSessionEnvironment(hasTerminal: true, hasDisplay: true),
      acknowledge:
          acknowledge ??
          (request) async {
            acknowledgements.add(request);
            return true;
          },
      recover: provideRecover
          ? recover ??
                (request) async {
                  recoveries.add(request);
                  return const EditorRecoveryCancel();
                }
          : null,
      executables: executables ?? const _FakeResolver(),
      fileSystem: fs,
    );

    setUp(() {
      fs = MemoryFileSystem();
      fs.directory('/work/project').createSync(recursive: true);
      fs.directory('/home/user').createSync(recursive: true);
      options = LifecycleOptions(
        processWorkingDirectory: '/work/project',
        environment: const <String, String>{},
        scope: LifecycleScope.project,
        cwd: '/work/project',
        projectRoot: '/work/project',
        home: '/home/user',
      );
      drafts = InstructionDraftService(
        fileSystem: fs,
        state: LifecycleStateService(io: LifecycleIO(fs: fs)),
        privacy: (_) {},
        verifier: (_) {},
      );
      requests = <EditorProcessRequest>[];
      acknowledgements = <EditorAcknowledgementRequest>[];
      recoveries = <EditorRecoveryRequest>[];
      service = buildService();
    });

    Future<String> prepareDraft({String text = body}) async {
      final inputs = parseAuthoringInputs(
        operation: AuthoringOperation.create,
        kind: AuthoringKind.skill,
        profile: AuthoringProfile.claude,
        scope: LifecycleScope.project,
        bodyText: text,
        fields: const <String, Object?>{
          'name': 'demo',
          'description': 'Demo resource',
        },
      );
      final draft = await drafts.prepare(options, inputs);
      return draft.draftId;
    }

    group('editor interaction host integration', () {
      test('a batch launcher of the search path is not resolved', () async {
        final draftId = await prepareDraft();
        final directory = Directory(
          createTrustedTempPathSync('agent resource editor '),
        );
        addTearDown(() => directory.deleteSync(recursive: true));
        File('${directory.path}/helper.cmd').writeAsStringSync('@echo off\n');
        service = buildService(executables: EditorExecutableResolver());

        final searched = LifecycleOptions(
          processWorkingDirectory: '/work/project',
          environment: <String, String>{'PATH': directory.path},
          scope: LifecycleScope.project,
          cwd: '/work/project',
          projectRoot: '/work/project',
          home: '/home/user',
        );

        final outcome = await service.edit(
          searched,
          draftId,
          editorChoice: 'helper',
        );

        expect(outcome, isA<EditorEditCancelled>());
        expect((outcome as EditorEditCancelled).reason, contains('not found'));
        expect(requests, isEmpty);
      });
      test(
        'the launched program is the resolved program of the supplied search '
        'path',
        () async {
          final draftId = await prepareDraft();
          final directory = Directory(
            createTrustedTempPathSync('agent resource editor path '),
          );
          addTearDown(() => directory.deleteSync(recursive: true));
          // A posix search path completes no executable extension, so only
          // the platform's own program name is a candidate here.
          final program = p.join(
            directory.path,
            Platform.isWindows ? 'code.exe' : 'code',
          );
          File(program).writeAsBytesSync(<int>[1]);
          final searched = LifecycleOptions(
            processWorkingDirectory: '/work/project',
            environment: <String, String>{'PATH': directory.path},
            scope: LifecycleScope.project,
            cwd: '/work/project',
            projectRoot: '/work/project',
            home: '/home/user',
          );
          service = buildService(executables: EditorExecutableResolver());

          await service.edit(searched, draftId, editorChoice: 'code --wait');

          expect(requests.single.executable, program);
          expect(requests.single.environment['PATH'], directory.path);
          expect(
            requests.single.workingDirectory,
            searched.processWorkingDirectory,
          );
        },
      );
    });
  });
}

final class _FakeResolver implements EditorProgramResolver {
  const _FakeResolver();

  @override
  EditorExecutableResolution resolve(
    String executable, {
    required String workingDirectory,
    required Map<String, String> environment,
  }) => EditorExecutableResolution(
    requested: executable,
    resolvedPath: '/programs/$executable',
    isBatchLauncher: false,
  );
}
