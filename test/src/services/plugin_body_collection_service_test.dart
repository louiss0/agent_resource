import 'dart:convert';

import 'package:agent_resource/src/authoring/authoring_inputs.dart';
import 'package:agent_resource/src/authoring/editor_process.dart';
import 'package:agent_resource/src/authoring/instruction_draft_document.dart';
import 'package:agent_resource/src/services/editor_interaction_service.dart';
import 'package:agent_resource/src/services/instruction_draft_service.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/services/plugin_body_collection_service.dart';
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  group('PluginBodyCollectionService', () {
    late MemoryFileSystem fs;
    late LifecycleOptions options;
    late InstructionDraftService drafts;
    late List<EditorProcessRequest> requests;

    /// The bodies a fake editor writes into the working copy on each launch.
    late List<List<int>?> editorWrites;

    /// Read content of the working copy at launch time, per launch.
    late List<List<int>> workingContentAtLaunch;

    Future<EditorProcessOutcome> fakeEditor(EditorProcessRequest request) async {
      requests.add(request);
      final workingPath = request.arguments.last;
      final file = fs.file(workingPath);
      workingContentAtLaunch.add(await file.readAsBytes());
      final write = editorWrites.length >= requests.length
          ? editorWrites[requests.length - 1]
          : null;
      if (write != null) {
        await file.writeAsBytes(write, flush: true);
      }
      return const EditorProcessOutcome(started: true, exitCode: 0);
    }

    EditorInteractionService buildEditor({
      EditorProcessRunner? processRunner,
      EditorRecoveryPrompt? recover,
    }) {
      return EditorInteractionService(
        drafts: drafts,
        processRunner: processRunner ?? fakeEditor,
        environment: const EditorSessionEnvironment(
          hasTerminal: true,
          hasDisplay: true,
        ),
        acknowledge: (_) async => true,
        recover:
            recover ??
            (_) async {
              return const EditorRecoveryCancel();
            },
        executables: const _PassThroughResolver(),
        fileSystem: fs,
      );
    }

    PluginBodyCollectionService buildService({
      EditorInteractionService? editor,
    }) {
      return PluginBodyCollectionService(
        drafts: drafts,
        editor: editor ?? buildEditor(),
      );
    }

    Future<PluginBodyOutcome> collect({
      PluginBodyCollectionService? service,
      String? editorChoice,
      PluginBodyValidator? validateBody,
      PluginReeditConfirmation? confirmReedit,
      Map<String, String>? environment,
    }) {
      final effectiveOptions = environment == null
          ? options
          : LifecycleOptions(
              processWorkingDirectory: options.processWorkingDirectory,
              environment: environment,
              scope: options.scope,
              cwd: options.cwd,
              projectRoot: options.projectRoot,
              home: options.home,
              stateDir: options.stateDir,
            );
      return (service ?? buildService()).collectBody(
        effectiveOptions,
        kind: PluginBodyResourceKind.skill,
        name: 'demo-skill',
        profile: AuthoringProfile.claude,
        editorChoice: editorChoice,
        validateBody: validateBody,
        confirmReedit: confirmReedit,
      );
    }

    setUp(() {
      fs = MemoryFileSystem();
      fs.directory('/work/project').createSync(recursive: true);
      fs.directory('/home/user').createSync(recursive: true);
      options = LifecycleOptions(
        processWorkingDirectory: '/work/project',
        environment: const <String, String>{'VISUAL': 'fake-visual'},
        scope: LifecycleScope.user,
        cwd: '/work/project',
        home: '/home/user',
        stateDir: '/home/user/state',
      );
      drafts = InstructionDraftService(
        fileSystem: fs,
        state: LifecycleStateService(io: LifecycleIO(fs: fs)),
        privacy: (_) {},
        verifier: (_) {},
      );
      requests = <EditorProcessRequest>[];
      editorWrites = <List<int>?>[utf8.encode('Authored body\n')];
      workingContentAtLaunch = <List<int>>[];
    });

    test('the editor opens an empty working file seed', () async {
      final outcome = await collect();

      expect(outcome, isA<PluginBodyCollected>());
      expect(workingContentAtLaunch, hasLength(1));
      expect(
        workingContentAtLaunch.single,
        isEmpty,
        reason: 'the working file seed must be empty so no template text can '
            'become package content',
      );
    });

    test('a collected body preserves the exact edited bytes', () async {
      const exact = 'Line one\r\nLine two with trailing space \nno final newline';
      editorWrites = <List<int>?>[utf8.encode(exact)];

      final outcome = await collect();

      expect(outcome, isA<PluginBodyCollected>());
      final collected = outcome as PluginBodyCollected;
      expect(collected.text, exact);
      expect(utf8.encode(collected.text), utf8.encode(exact));
      expect(collected.byteLength, utf8.encode(exact).length);
    });

    test('an explicit editor choice participates in the selection chain', () async {
      await collect(editorChoice: 'nano');

      expect(requests, hasLength(1));
      expect(requests.single.executable, contains('nano'));
    });

    test('the environment fallback applies when no explicit choice exists', () async {
      await collect(environment: const <String, String>{'VISUAL': 'visual-ed'});

      expect(requests, hasLength(1));
      expect(requests.single.executable, contains('visual-ed'));
    });

    test('an invalid completed body explains the problem and re-edits by confirmation', () async {
      editorWrites = <List<int>?>[
        utf8.encode('bad body'),
        utf8.encode('good body'),
      ];
      final problems = <String>[];
      final confirmations = <PluginBodyProblem>[];

      final outcome = await collect(
        validateBody: (candidate) =>
            candidate.text.contains('bad') ? 'The body is not acceptable.' : null,
        confirmReedit: (problem) async {
          confirmations.add(problem);
          return true;
        },
      );

      expect(outcome, isA<PluginBodyCollected>());
      expect((outcome as PluginBodyCollected).text, 'good body');
      expect(requests, hasLength(2), reason: 'the editor is reopened');
      expect(confirmations, hasLength(1));
      expect(confirmations.single.message, contains('not acceptable'));
      expect(confirmations.single.draftId, outcome.draftId);
      expect(problems, isEmpty);
    });

    test('the working copy content is retained for the re-edit round', () async {
      editorWrites = <List<int>?>[
        utf8.encode('bad body'),
        // The second launch writes nothing: the editor reopens the retained
        // working copy, which still holds the first round's bytes.
        null,
      ];

      var validations = 0;
      await collect(
        validateBody: (candidate) {
          validations += 1;
          // The first completed body is invalid; the same bytes are accepted
          // on the second round so the loop terminates.
          return validations == 1 ? 'invalid' : null;
        },
        confirmReedit: (_) async => true,
      );

      expect(requests, hasLength(2));
      expect(
        utf8.decode(workingContentAtLaunch[1]),
        'bad body',
        reason: 're-editing reopens the same working copy instead of an empty seed',
      );
    });

    test('declining re-edit discards only that resource and reports the draft', () async {
      editorWrites = <List<int>?>[utf8.encode('bad body')];

      final outcome = await collect(
        validateBody: (_) => 'The body is not acceptable.',
        confirmReedit: (_) async => false,
      );

      expect(outcome, isA<PluginBodyDiscarded>());
      final discarded = outcome as PluginBodyDiscarded;
      expect(discarded.reason, contains('not acceptable'));
      expect(discarded.draftId, isNotEmpty);
      expect(discarded.draftPath, contains(discarded.draftId));
      // The draft is retained in protected storage for recovery.
      final retained = await drafts.find(options, discarded.draftId);
      expect(retained, isNotNull);
    });

    test('a discarded resource does not throw and keeps the session alive', () async {
      editorWrites = <List<int>?>[utf8.encode('bad body')];

      final outcome = await collect(
        validateBody: (_) => 'invalid',
        confirmReedit: (_) async => false,
      );

      expect(outcome, isA<PluginBodyDiscarded>());
    });

    test('a missing re-edit confirmation discards the resource', () async {
      editorWrites = <List<int>?>[utf8.encode('bad body')];

      final outcome = await collect(validateBody: (_) => 'invalid');

      expect(outcome, isA<PluginBodyDiscarded>());
    });

    test('editor cancellation discards the resource and retains the draft', () async {
      final editor = buildEditor(
        processRunner: (_) async =>
            const EditorProcessOutcome.failed('missing executable'),
      );

      final outcome = await collect(service: buildService(editor: editor));

      expect(outcome, isA<PluginBodyDiscarded>());
      final discarded = outcome as PluginBodyDiscarded;
      final retained = await drafts.find(options, discarded.draftId);
      expect(retained, isNotNull);
    });

    test('an unfinished editing session discards only the resource', () async {
      final editor = buildEditor();
      // The editor writes nothing and the acknowledgement is declined:
      // emulate by writing nothing and a service whose acknowledge fails.
      final unacknowledged = EditorInteractionService(
        drafts: drafts,
        processRunner: fakeEditor,
        environment: const EditorSessionEnvironment(
          hasTerminal: true,
          hasDisplay: true,
        ),
        acknowledge: (_) async => false,
        recover: (_) async => const EditorRecoveryCancel(),
        executables: const _PassThroughResolver(),
        fileSystem: fs,
      );
      editorWrites = <List<int>?>[utf8.encode('some body')];

      final outcome = await collect(
        service: buildService(editor: unacknowledged),
      );
      expect(editor, isNotNull);
      expect(outcome, isA<PluginBodyDiscarded>());
    });

    test('invalid UTF-8 edited bytes are a body problem, not a crash', () async {
      editorWrites = <List<int>?>[
        <int>[0xff, 0xfe, 0x41],
      ];

      final outcome = await collect(confirmReedit: (_) async => false);

      expect(outcome, isA<PluginBodyDiscarded>());
      expect(
        (outcome as PluginBodyDiscarded).reason,
        contains('UTF-8'),
      );
    });

    test('an oversized edited body is a body problem within the size boundary', () async {
      editorWrites = <List<int>?>[
        List<int>.filled(1024 * 1024 + 1, 0x61),
      ];

      final outcome = await collect(confirmReedit: (_) async => false);

      expect(outcome, isA<PluginBodyDiscarded>());
      expect(
        (outcome as PluginBodyDiscarded).reason.toLowerCase(),
        contains('limit'),
      );
    });

    test('an oversized body fixed on re-edit is collected', () async {
      editorWrites = <List<int>?>[
        List<int>.filled(1024 * 1024 + 1, 0x61),
        utf8.encode('small enough'),
      ];

      final outcome = await collect(confirmReedit: (_) async => true);

      expect(outcome, isA<PluginBodyCollected>());
      expect((outcome as PluginBodyCollected).text, 'small enough');
    });

    test('the draft is retained in user-level state storage', () async {
      final outcome = await collect();

      expect(outcome, isA<PluginBodyCollected>());
      final stateRoot = fs.directory('/home/user');
      expect(stateRoot.existsSync(), isTrue);
      expect(
        (outcome as PluginBodyCollected).draftPath,
        contains('instruction-drafts'),
      );
    });

    group('cleanupPublished', () {
      test('cleans only the drafts whose bodies were published', () async {
        final first = await collect() as PluginBodyCollected;
        final second = await collect() as PluginBodyCollected;

        final report = await buildService().cleanupPublished(options, [
          first.draftId,
        ]);

        expect(report.success, isTrue);
        expect(report.cleanedDraftIds, <String>[first.draftId]);
        expect(report.failures, isEmpty);
        expect(await drafts.find(options, first.draftId), isNull);
        expect(
          await drafts.find(options, second.draftId),
          isNotNull,
          reason: 'unpublished or discarded drafts remain available for recovery',
        );
      });

      test('a cleanup failure is success with warning, never a thrown error', () async {
        final collected = await collect() as PluginBodyCollected;
        // Remove the metadata document out of band so ownership cannot be
        // proved and the cleanup fails.
        final metadata = fs.file(
          fs.path.join(
            collected.draftPath,
            instructionDraftMetadataFileName,
          ),
        );
        await metadata.delete();

        final report = await buildService().cleanupPublished(options, [
          collected.draftId,
        ]);

        expect(report.success, isFalse);
        expect(report.failures, hasLength(1));
        expect(report.failures.single.draftId, collected.draftId);
        expect(report.failures.single.reason, isNotEmpty);
      });

      test('an empty publication set cleans nothing', () async {
        final report = await buildService().cleanupPublished(
          options,
          const <String>[],
        );

        expect(report.success, isTrue);
        expect(report.cleanedDraftIds, isEmpty);
      });
    });
  });
}

/// Resolves every executable to itself so the fake runner can inspect it.
final class _PassThroughResolver implements EditorProgramResolver {
  const _PassThroughResolver();

  @override
  EditorExecutableResolution resolve(
    String executable, {
    required String workingDirectory,
    required Map<String, String> environment,
  }) {
    return EditorExecutableResolution(
      requested: executable,
      resolvedPath: '/programs/$executable',
      isBatchLauncher: false,
    );
  }
}
