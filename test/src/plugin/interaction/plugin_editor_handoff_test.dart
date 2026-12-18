import 'dart:convert';

import 'package:agent_resource/src/authoring/authoring_inputs.dart';
import 'package:agent_resource/src/authoring/editor_process.dart';
import 'package:agent_resource/src/plugin/interaction/noctua_form_session_adapter.dart';
import 'package:agent_resource/src/plugin/interaction/plugin_editor_handoff.dart';
import 'package:agent_resource/src/services/editor_interaction_service.dart';
import 'package:agent_resource/src/services/instruction_draft_service.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/services/plugin_body_collection_service.dart';
import 'package:file/memory.dart';
import 'package:noctua/noctua.dart';
import 'package:test/test.dart';

void main() {
  group('PluginEditorHandoff', () {
    late MemoryFileSystem fs;
    late LifecycleOptions options;
    late InstructionDraftService drafts;
    late List<String> output;
    late List<String> events;
    late List<List<int>?> editorWrites;

    void writeLine(String line) {
      output.add(line);
      events.add('write');
    }

    Future<EditorProcessOutcome> fakeEditor(EditorProcessRequest request) async {
      events.add('launch');
      final workingPath = request.arguments.last;
      final file = fs.file(workingPath);
      final index = events.where((event) => event == 'launch').length - 1;
      final write = index < editorWrites.length ? editorWrites[index] : null;
      if (write != null) {
        await file.writeAsBytes(write, flush: true);
      }
      return const EditorProcessOutcome(started: true, exitCode: 0);
    }

    PluginEditorHandoff buildHandoff({
      PluginReeditConfirmation? reeditConfirmation,
      NoctuaFormSessionAdapter? forms,
    }) {
      final editor = EditorInteractionService(
        drafts: drafts,
        processRunner: fakeEditor,
        environment: const EditorSessionEnvironment(
          hasTerminal: true,
          hasDisplay: true,
        ),
        acknowledge: (_) async => true,
        recover: (_) async => const EditorRecoveryCancel(),
        executables: const _PassThroughResolver(),
        fileSystem: fs,
      );
      return PluginEditorHandoff(
        service: PluginBodyCollectionService(drafts: drafts, editor: editor),
        forms: forms,
        write: writeLine,
        reeditConfirmation: reeditConfirmation,
      );
    }

    Future<PluginBodyOutcome> collect(
      PluginEditorHandoff handoff, {
      PluginBodyValidator? validateBody,
    }) {
      return handoff.collectBody(
        options,
        kind: PluginBodyResourceKind.skill,
        name: 'demo-skill',
        profile: AuthoringProfile.claude,
        editorChoice: 'nano',
        validateBody: validateBody,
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
      output = <String>[];
      events = <String>[];
      editorWrites = <List<int>?>[utf8.encode('Authored body\n')];
    });

    test('prints resource-specific guidance before the editor launch', () async {
      await collect(buildHandoff());

      final firstLaunch = events.indexOf('launch');
      final firstWrite = events.indexOf('write');
      expect(firstWrite, isNonNegative);
      expect(firstWrite, lessThan(firstLaunch));
    });

    test('the guidance names the resource and stays outside the working file', () async {
      final outcome = await collect(buildHandoff());

      final guidance = output.join('\n');
      expect(guidance, contains('demo-skill'));
      expect(guidance, contains('skill'));
      expect(
        outcome,
        isA<PluginBodyCollected>().having(
          (collected) => collected.text,
          'text',
          'Authored body\n',
        ),
        reason: 'guidance is printed in the terminal and never enters the '
            'edited body bytes',
      );
    });

    test('a discarded resource prints the protected draft id and path', () async {
      editorWrites = <List<int>?>[utf8.encode('bad body')];

      final outcome = await collect(
        buildHandoff(reeditConfirmation: (_) async => false),
        validateBody: (_) => 'The body is not acceptable.',
      );

      expect(outcome, isA<PluginBodyDiscarded>());
      final discarded = outcome as PluginBodyDiscarded;
      final printed = output.join('\n');
      expect(printed, contains(discarded.draftId));
      expect(printed, contains(discarded.draftPath));
    });

    test('an invalid body explains the problem before the re-edit confirmation', () async {
      editorWrites = <List<int>?>[utf8.encode('bad'), utf8.encode('good')];
      final problemsSeen = <String>[];

      final outcome = await collect(
        buildHandoff(
          reeditConfirmation: (problem) async {
            problemsSeen.add(problem.message);
            events.add('confirm');
            return true;
          },
        ),
        validateBody: (candidate) =>
            candidate.text == 'bad' ? 'The body is not acceptable.' : null,
      );

      expect(outcome, isA<PluginBodyCollected>());
      expect(problemsSeen.single, contains('not acceptable'));
      // The confirmation happens after the first launch and before the
      // second one: no editor output interleaves with the form rendering
      // because the editor episode has fully ended.
      final launches = <int>[];
      final confirms = <int>[];
      for (var i = 0; i < events.length; i++) {
        if (events[i] == 'launch') launches.add(i);
        if (events[i] == 'confirm') confirms.add(i);
      }
      expect(launches, hasLength(2));
      expect(confirms, hasLength(1));
      expect(confirms.single, greaterThan(launches.first));
      expect(confirms.single, lessThan(launches.last));
    });

    group('re-edit confirmation form', () {
      test('is a small single form with a default-yes confirmation', () {
        final handoff = buildHandoff();
        const problem = PluginBodyProblem(
          draftId: 'draft-1',
          path: '/drafts/draft-1/working.txt',
          message: 'The body is not acceptable.',
        );

        final form = handoff.buildReeditForm(problem, (_) => null);

        expect(form, isA<SingleForm>());
        final confirm = form.children.whereType<ConfirmField>().single;
        expect(confirm.label, pluginReeditConfirmLabel);
        expect(confirm.initialValue, confirm.affirmativeWord);
      });

      test('the form explains the problem in fixed text', () {
        final handoff = buildHandoff();
        const problem = PluginBodyProblem(
          draftId: 'draft-1',
          path: '/drafts/draft-1/working.txt',
          message: 'The body is not acceptable.',
        );

        final form = handoff.buildReeditForm(problem, (_) => null);

        final notes = form.children
            .whereType<FormNote>()
            .map((note) => note.text)
            .join('\n');
        expect(notes, contains('not acceptable'));
      });

      test('the affirmative answer is interpreted as re-edit consent', () {
        expect(
          PluginEditorHandoff.interpretReeditSubmission(const <String, Object?>{
            pluginReeditConfirmLabel: 'yes',
          }),
          isTrue,
        );
        expect(
          PluginEditorHandoff.interpretReeditSubmission(const <String, Object?>{
            pluginReeditConfirmLabel: 'no',
          }),
          isFalse,
        );
      });

      test('a cancelled confirmation form declines the re-edit', () async {
        final handoff = buildHandoff(
          forms: NoctuaFormSessionAdapter(
            hasTerminal: () => true,
            runApplication: (component) async {
              (component as FormCancellationScope).requestCancellation();
            },
            shutdown: () {},
          ),
        );
        const problem = PluginBodyProblem(
          draftId: 'draft-1',
          path: '/drafts/draft-1/working.txt',
          message: 'problem',
        );

        final decision = await handoff.confirmReeditWithForm(problem);

        expect(decision, isFalse);
      });

      test('the production confirmation runs through the form adapter', () async {
        var ranForm = false;
        final handoff = buildHandoff(
          forms: NoctuaFormSessionAdapter(
            hasTerminal: () => true,
            runApplication: (_) async {
              ranForm = true;
            },
            shutdown: () {},
          ),
        );
        const problem = PluginBodyProblem(
          draftId: 'draft-1',
          path: '/drafts/draft-1/working.txt',
          message: 'problem',
        );

        // The injected application never submits, so the session is
        // incomplete and the handoff declines the re-edit safely.
        final decision = await handoff.confirmReeditWithForm(problem);

        expect(ranForm, isTrue);
        expect(decision, isFalse);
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
