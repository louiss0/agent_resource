import 'package:agent_resource/src/plugin/interaction/noctua_form_session_adapter.dart';
import 'package:agent_resource/src/plugin/interaction/plugin_scaffold_setup_form.dart';
import 'package:agent_resource/src/plugin/plugin_creation_setup.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/services/plugin_scaffold_setup_service.dart';
import 'package:file/memory.dart';
import 'package:nocterm/nocterm.dart' hide isEmpty;
import 'package:noctua/noctua.dart';
import 'package:test/test.dart';

void main() {
  late MemoryFileSystem fileSystem;
  late PluginScaffoldSetupService service;

  setUp(() {
    fileSystem = MemoryFileSystem(style: FileSystemStyle.posix);
    fileSystem.directory('/workspace').createSync(recursive: true);
    fileSystem.currentDirectory = fileSystem.directory('/workspace');
    service = PluginScaffoldSetupService(fileSystem: fileSystem);
  });

  PluginScaffoldSetupSeed seed({
    PluginTarget? target,
    String? parent,
    bool explicitParent = false,
    bool cwd = false,
    List<String> skills = const <String>['flag-skill'],
    List<String> agents = const <String>[],
    List<String> mcps = const <String>[],
  }) {
    return PluginScaffoldSetupSeed(
      packageName: 'demo-plugin',
      target: target,
      parent: parent,
      explicitParent: explicitParent,
      cwd: cwd,
      committedSkillNames: skills,
      committedAgentNames: agents,
      committedMcpServerNames: mcps,
    );
  }

  PluginScaffoldSetupForm formFor(PluginScaffoldSetupSeed seed) {
    return PluginScaffoldSetupForm(seed: seed, service: service);
  }

  group('structure', () {
    test('is a PaginatedForm with Package before Resource commitments', () {
      final form = formFor(seed()).build(onSuccess: (_) => null);

      expect(form, isA<PaginatedForm>());
      expect(form.fieldSets.map((fieldSet) => fieldSet.name), <String>[
        'Package',
        'Resource commitments',
      ]);
      expect(form.submitLabel, 'Finish setup');
    });

    test(
      'uses stable labels and deterministic target ordering with Generic first',
      () {
        final form = formFor(seed()).build(onSuccess: (_) => null);
        final packageChildren = form.fieldSets[0].children;
        final target = packageChildren.whereType<Select<PluginTarget>>().single;
        final parent = packageChildren.whereType<TextInput>().single;
        final resourceChildren = form.fieldSets[1].children;
        final multilineLabels = resourceChildren
            .whereType<MultilineTextInput>()
            .map((field) => field.label)
            .toList();

        expect(target.label, setupTargetLabel);
        expect(target.options.map((option) => option.label), <String>[
          'Generic',
          'Claude',
          'Antigravity',
        ]);
        expect(target.options.map((option) => option.value), <PluginTarget>[
          PluginTarget.portable,
          PluginTarget.claude,
          PluginTarget.antigravity,
        ]);
        expect(parent.label, setupParentLabel);
        expect(parent.initialValue, '/workspace');
        expect(
          multilineLabels,
          containsAllInOrder(<String>[
            setupAdditionalSkillNamesLabel,
            setupAdditionalMcpNamesLabel,
          ]),
        );
      },
    );

    test('renders fixed positional package and pre-answered target and parent as text', () {
      final form = formFor(
        seed(
          target: PluginTarget.claude,
          parent: '/workspace',
          explicitParent: true,
        ),
      ).build(onSuccess: (_) => null);
      final packageChildren = form.fieldSets[0].children;
      final notes = packageChildren.whereType<FormNote>().toList();

      expect(packageChildren.whereType<Select<PluginTarget>>(), isEmpty);
      expect(packageChildren.whereType<TextInput>(), isEmpty);
      expect(
        notes.any((note) => note.text.contains('demo-plugin')),
        isTrue,
        reason: 'the positional package name is fixed text',
      );
      expect(
        notes.any((note) => note.text.contains('Claude')),
        isTrue,
        reason: 'the pre-answered target is fixed text',
      );
      expect(
        notes.any((note) => note.text.contains('/workspace/demo-plugin')),
        isTrue,
        reason: 'the destination is derived fixed text',
      );
    });

    test(
      'renders a fixed --cwd plugin directory as text with no parent field',
      () {
        final form = formFor(
          seed(target: PluginTarget.claude, cwd: true),
        ).build(onSuccess: (_) => null);
        final packageChildren = form.fieldSets[0].children;
        final notes = packageChildren.whereType<FormNote>().toList();

        expect(packageChildren.whereType<TextInput>(), isEmpty);
        expect(
          notes.any(
            (note) =>
                note.text.startsWith('Plugin directory:') &&
                note.text.contains('/workspace'),
          ),
          isTrue,
          reason: 'the current directory is fixed text',
        );
        expect(
          notes.any(
            (note) =>
                note.text.startsWith('Destination:') &&
                note.text.contains('/workspace'),
          ),
          isTrue,
          reason: 'the destination is the current directory itself',
        );
        expect(
          notes.any((note) => note.text.contains('/workspace/demo-plugin')),
          isFalse,
          reason: 'no <name>/ child folder is derived',
        );
      },
    );

    test('renders committed resource names as fixed text in flag order, never editable fields', () {
      final form = formFor(
        seed(
          target: PluginTarget.claude,
          skills: const <String>['skill-one', 'skill two'],
          agents: const <String>['agent-one'],
          mcps: const <String>['mcp one', 'mcp-two'],
        ),
      ).build(onSuccess: (_) => null);
      final resourceChildren = form.fieldSets[1].children;
      final notes = resourceChildren.whereType<FormNote>().toList();
      final committed = notes.firstWhere(
        (note) => note.label == 'Committed resource names',
      );

      expect(committed.text, contains('Skills: skill-one, skill two'));
      expect(committed.text, contains('Agents: agent-one'));
      expect(committed.text, contains('MCP: mcp one, mcp-two'));
      expect(
        resourceChildren.whereType<StatefulFormField>().map(
          (field) => field.label,
        ),
        isNot(contains('skill-one')),
      );
    });

    test(
      'renders the additional Agent field for Claude and hides it for Generic',
      () async {
        await testNocterm('setup generic hides agents', (tester) async {
          final controller = FormController();
          await tester.pumpComponent(
            formFor(seed(target: PluginTarget.portable))
                .build(onSuccess: (_) => null, controller: controller),
          );
          expect(controller.hasField(setupAdditionalAgentNamesLabel), isFalse);
        });

        await testNocterm('setup claude shows agents', (tester) async {
          final controller = FormController();
          await tester.pumpComponent(
            formFor(seed(target: PluginTarget.claude))
                .build(onSuccess: (_) => null, controller: controller),
          );
          expect(controller.hasField(setupAdditionalAgentNamesLabel), isTrue);
        });
      },
    );

    test('selecting Generic dynamically removes the Agent field without cancelling answers', () async {
      await testNocterm('setup dynamic generic hiding', (tester) async {
        final controller = FormController();
        await tester.pumpComponent(
          formFor(seed()).build(onSuccess: (_) => null, controller: controller),
        );

        expect(controller.hasField(setupAdditionalAgentNamesLabel), isTrue);
        await tester.sendEnter(); // Generic is first and becomes selected.
        await tester.pump();

        expect(controller.snapshot()[setupTargetLabel], PluginTarget.portable);
        expect(controller.hasField(setupAdditionalAgentNamesLabel), isFalse);
        expect(controller.hasField(setupAdditionalSkillNamesLabel), isTrue);
        expect(controller.hasField(setupAdditionalMcpNamesLabel), isTrue);
      });
    });
  });

  group('validation and interpretation', () {
    test('maps domain failures to label-targeted ValidationIssues', () {
      final form = formFor(
        seed(target: PluginTarget.claude, skills: const <String>[]),
      ).build(onSuccess: (_) => null);

      final result = form.validate!(<String, Object?>{
        setupParentLabel: '/missing',
        setupAdditionalSkillNamesLabel: '',
        setupAdditionalAgentNamesLabel: '',
        setupAdditionalMcpNamesLabel: '',
      });

      expect(result, isA<ValidationFailure>());
      final failure = result as ValidationFailure;
      expect(
        failure.issues.map((issue) => issue.label),
        containsAll(<String>[setupParentLabel, setupAdditionalSkillNamesLabel]),
      );
      expect(failure.issues.every((issue) => issue.label != null), isTrue);
    });

    test('blank optional lists mean absent and never cancellation', () {
      final setupForm = formFor(seed(target: PluginTarget.claude));
      final result = setupForm.resolveSubmission(<String, Object?>{
        setupParentLabel: '',
        setupAdditionalSkillNamesLabel: ' \n\t',
        setupAdditionalAgentNamesLabel: '',
        setupAdditionalMcpNamesLabel: '',
      });

      final accepted = result as PluginScaffoldSetupAccepted;
      expect(accepted.setup.parent, '/workspace');
      expect(accepted.setup.skillNames, <String>['flag-skill']);
      expect(accepted.setup.agentNames, isEmpty);
      expect(accepted.setup.mcpServerNames, isEmpty);
    });

    test('interprets a fixed submission by trimming scalars and parsing newline lists', () {
      final setupForm = formFor(seed(target: PluginTarget.claude));

      final setup = setupForm.interpretSubmission(<String, Object?>{
        setupParentLabel: ' /workspace ',
        setupAdditionalSkillNamesLabel: 'extra, skill\nsecond skill',
        setupAdditionalAgentNamesLabel: 'agent one',
        setupAdditionalMcpNamesLabel: 'mcp one',
      });

      expect(setup.parent, '/workspace');
      expect(setup.skillNames, <String>[
        'flag-skill',
        'extra, skill',
        'second skill',
      ]);
      expect(setup.agentNames, <String>['agent one']);
      expect(setup.mcpServerNames, <String>['mcp one']);
    });

    test('pre-answered values are fixed seeds when labels are absent from the submission', () {
      final setupForm = formFor(
        seed(target: PluginTarget.antigravity, parent: '/workspace'),
      );

      final setup = setupForm.interpretSubmission(<String, Object?>{
        setupAdditionalSkillNamesLabel: '',
        setupAdditionalAgentNamesLabel: 'agent one',
        setupAdditionalMcpNamesLabel: '',
      });

      expect(setup.target, PluginTarget.antigravity);
      expect(setup.parent, '/workspace');
    });

    test('a fixed --cwd submission resolves the plugin directory itself', () {
      final setupForm = formFor(
        seed(target: PluginTarget.claude, cwd: true),
      );

      final setup = setupForm.interpretSubmission(<String, Object?>{
        setupAdditionalSkillNamesLabel: '',
        setupAdditionalAgentNamesLabel: '',
        setupAdditionalMcpNamesLabel: '',
      });

      expect(setup.pluginDirectory, '/workspace');
      expect(setup.parent, isNull);
      expect(setup.destination, '/workspace');
    });
  });

  group('Nocterm harness evidence', () {
    for (final useCtrlC in <bool>[false, true]) {
      test(
        useCtrlC
            ? 'Ctrl+C cancels the actual setup PaginatedForm'
            : 'Escape cancels the actual setup PaginatedForm',
        () async {
          await testNocterm('setup form cancellation', (tester) async {
            var cancelled = false;
            await tester.pumpComponent(
              FormCancellationScope(
                onCancel: () => cancelled = true,
                shutdown: () {},
                child: formFor(seed(target: PluginTarget.claude))
                    .build(onSuccess: (_) => null),
              ),
            );

            if (useCtrlC) {
              await tester.sendKeyEvent(
                const KeyboardEvent(
                  logicalKey: LogicalKey.keyC,
                  modifiers: ModifierKeys(ctrl: true),
                ),
              );
            } else {
              await tester.sendEscape();
            }
            await tester.pump();

            expect(cancelled, isTrue);
          });
        },
      );
    }

    test('submission order is stable and validation feedback exposes a focus action while preserving answers', () async {
      await testNocterm(
        'setup validation feedback',
        size: const Size(100, 40),
        (tester) async {
          final controller = FormController();
          final form = formFor(
            seed(target: PluginTarget.claude, skills: const <String>[]),
          ).build(onSuccess: (_) => null, controller: controller);
          await tester.pumpComponent(form);

          expect(controller.snapshot().keys.toList(), <String>[
            setupParentLabel,
            setupAdditionalSkillNamesLabel,
            setupAdditionalAgentNamesLabel,
            setupAdditionalMcpNamesLabel,
          ]);

          await tester.enterText('/missing');
          await tester.sendTab();
          await tester.sendTab();
          await tester.sendTab();
          await tester.sendEnter(); // move to Resource commitments
          await tester.pump();
          expect(
            tester.terminalState.containsText('Step 2/2: Resource commitments'),
            isTrue,
          );

          // additional skills -> additional agents -> additional MCP -> Back -> Finish setup.
          await tester.sendTab();
          await tester.sendTab();
          await tester.sendTab();
          await tester.sendTab();
          await tester.sendEnter();
          await tester.pump(const Duration(milliseconds: 50));

          final output = tester.terminalState.getText();
          expect(output, contains('$setupParentLabel:'));
          expect(output, contains('[ Focus $setupParentLabel ]'));
          expect(output, contains('[ Focus $setupAdditionalSkillNamesLabel ]'));
          expect(controller.snapshot()[setupParentLabel], '/workspace/missing');

          final focus = tester.terminalState
              .findText('[ Focus $setupParentLabel ]')
              .first;
          await tester.tap(focus.x + 2, focus.y);
          await tester.pump();
          expect(
            tester.terminalState.containsText('Step 1/2: Package'),
            isTrue,
          );
        },
      );
    });
  });
}
