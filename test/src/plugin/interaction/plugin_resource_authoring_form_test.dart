import 'dart:convert';

import 'package:agent_resource/src/mcp/mcp_types.dart';
import 'package:agent_resource/src/plugin/interaction/plugin_resource_authoring_form.dart';
import 'package:agent_resource/src/plugin/plugin_creation_setup.dart';
import 'package:agent_resource/src/plugin/plugin_resource_authoring.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:file/memory.dart';
import 'package:nocterm/nocterm.dart' hide isEmpty;
import 'package:noctua/noctua.dart';
import 'package:test/test.dart';

void main() {
  late MemoryFileSystem fileSystem;
  late PluginResourceAuthoring service;

  setUp(() {
    fileSystem = MemoryFileSystem(style: FileSystemStyle.posix);
    fileSystem.directory('/workspace').createSync(recursive: true);
    fileSystem.currentDirectory = fileSystem.directory('/workspace');
    service = PluginResourceAuthoring(fileSystem: fileSystem);
  });

  PluginCreationSetup setupFor(
    PluginTarget target, {
    List<String> skills = const <String>['flag-skill', 'extra-skill'],
    List<String> agents = const <String>['flag-agent', 'extra-agent'],
    List<String> mcps = const <String>['flag-mcp', 'extra-mcp'],
  }) {
    return PluginCreationSetup(
      packageName: 'demo-plugin',
      target: target,
      parent: '/workspace',
      destination: '/workspace/demo-plugin',
      skillNames: skills,
      agentNames: agents,
      mcpServerNames: mcps,
      committedSkillCount: skills.isEmpty ? 0 : 1,
      committedAgentCount: agents.isEmpty ? 0 : 1,
      committedMcpServerCount: mcps.isEmpty ? 0 : 1,
    );
  }

  PluginResourceAuthoringForm formsFor(PluginCreationSetup setup) =>
      PluginResourceAuthoringForm(setup: setup, service: service);

  group('generated sequencing', () {
    test('orders strict global Skills then Agents then MCP, committed entries first in setup order', () {
      final steps = formsFor(setupFor(PluginTarget.claude)).buildSteps();

      expect(
        steps.map(
          (step) => '${step.type.name}:${step.resourceName}:${step.part.name}',
        ),
        <String>[
          'skill:flag-skill:single',
          'skill:extra-skill:single',
          'agent:flag-agent:single',
          'agent:extra-agent:single',
          'mcpServer:flag-mcp:transport',
          'mcpServer:flag-mcp:details',
          'mcpServer:extra-mcp:transport',
          'mcpServer:extra-mcp:details',
        ],
      );
    });

    test('Generic hides every generated Agent step', () {
      final steps = formsFor(setupFor(PluginTarget.portable)).buildSteps();

      expect(
        steps.where((step) => step.type == PluginCreationResourceType.agent),
        isEmpty,
      );
      expect(steps.first.resourceName, 'flag-skill');
      expect(
        steps.where(
          (step) => step.type == PluginCreationResourceType.mcpServer,
        ),
        hasLength(4),
      );
    });
  });

  group('skill field set', () {
    test('orders fixed name, required description, required multiline body, file pickers, then checkbox default false', () {
      final step = formsFor(setupFor(PluginTarget.claude)).buildSteps().first;
      final form = step.buildForm(const <Object?>[], (_) => null);

      expect(form, isA<PaginatedForm>());
      expect(form.fieldSets.single.name, 'Skill flag-skill');
      final children = form.fieldSets.single.children;
      expect(
        children.whereType<FormNote>().any(
          (note) => note.text.contains('Skill name: flag-skill'),
        ),
        isTrue,
        reason: 'the committed name is fixed text, not an editable input',
      );
      expect(
        children.whereType<StatefulFormField>().map((field) => field.label),
        <String>[
          pluginSkillDescriptionLabel('flag-skill'),
          pluginSkillBodyLabel('flag-skill'),
          pluginSkillScriptsLabel('flag-skill'),
          pluginSkillReferencesLabel('flag-skill'),
          pluginSkillAssetsLabel('flag-skill'),
          pluginSkillModelInvocableLabel('flag-skill'),
        ],
      );
      expect(
        children.whereType<TextInput>().single.label,
        pluginSkillDescriptionLabel('flag-skill'),
      );
      expect(
        children.whereType<MultilineTextInput>().single.label,
        pluginSkillBodyLabel('flag-skill'),
      );
      final pickers = children.whereType<MultiFilePickerField>().toList();
      expect(
        pickers.every(
          (picker) => picker.selectionKind == FileSelectionKind.file,
        ),
        isTrue,
      );
      expect(children.last, isA<CheckboxField>());
      expect((children.last as CheckboxField).initialValue, isFalse);
    });

    test('maps invalid domain answers to label-targeted ValidationIssues', () {
      final step = formsFor(setupFor(PluginTarget.claude)).buildSteps().first;
      final form = step.buildForm(const <Object?>[], (_) => null);

      final result = form.validate!(<String, Object?>{
        pluginSkillDescriptionLabel('flag-skill'): '',
        pluginSkillBodyLabel('flag-skill'): '  ',
        pluginSkillScriptsLabel('flag-skill'): const <FilePathValue>[],
        pluginSkillReferencesLabel('flag-skill'): const <FilePathValue>[],
        pluginSkillAssetsLabel('flag-skill'): const <FilePathValue>[],
        pluginSkillModelInvocableLabel('flag-skill'): false,
      });

      final failure = result as ValidationFailure;
      expect(
        failure.issues.map((issue) => issue.label),
        containsAll(<String>[
          pluginSkillDescriptionLabel('flag-skill'),
          pluginSkillBodyLabel('flag-skill'),
        ]),
      );
    });

    test('extracts FilePathValue selections and interprets an emitter-compatible PluginAuthoredSkill', () {
      fileSystem.file('/workspace/run.sh').writeAsStringSync('echo hi');
      final step = formsFor(setupFor(PluginTarget.claude)).buildSteps().first;
      step.buildForm(const <Object?>[], (_) => null);

      final value = step.interpret(<String, Object?>{
        pluginSkillDescriptionLabel('flag-skill'): 'Review code',
        pluginSkillBodyLabel('flag-skill'): '  Skill body.\r\nLine 2.\n',
        pluginSkillScriptsLabel('flag-skill'): const <FilePathValue>[
          FilePathValue(
            '/workspace/run.sh',
            expectedKind: FileSelectionKind.file,
          ),
        ],
        pluginSkillReferencesLabel('flag-skill'): const <FilePathValue>[],
        pluginSkillAssetsLabel('flag-skill'): const <FilePathValue>[],
        pluginSkillModelInvocableLabel('flag-skill'): true,
      }) as PluginAuthoredSkill;

      expect(value.description, 'Review code');
      expect(value.modelInvocable, isTrue);
      expect(value.scriptFiles.single.basename, 'run.sh');
      expect(utf8.decode(value.bodyBytes), '  Skill body.\r\nLine 2.\n');
    });
  });

  group('agent field set', () {
    test('orders fixed name, required description, newline tools, then required multiline body', () {
      final step = formsFor(setupFor(PluginTarget.claude)).buildSteps()[2];
      final form = step.buildForm(const <Object?>[], (_) => null);
      final children = form.fieldSets.single.children;

      expect(form.fieldSets.single.name, 'Agent flag-agent');
      expect(
        children.whereType<FormNote>().any(
          (note) => note.text.contains('Agent name: flag-agent'),
        ),
        isTrue,
      );
      expect(
        children.whereType<StatefulFormField>().map((field) => field.label),
        <String>[
          pluginAgentDescriptionLabel('flag-agent'),
          pluginAgentToolsLabel('flag-agent'),
          pluginAgentBodyLabel('flag-agent'),
        ],
      );
      expect(
        children.whereType<TextInput>().single.label,
        pluginAgentDescriptionLabel('flag-agent'),
      );
      expect(
        children.whereType<MultilineTextInput>().map((field) => field.label),
        <String>[
          pluginAgentToolsLabel('flag-agent'),
          pluginAgentBodyLabel('flag-agent'),
        ],
      );
    });
  });

  group('MCP field sets', () {
    test('transport comes first with deterministic stdio then streamable HTTP choices', () {
      final step = formsFor(setupFor(PluginTarget.claude)).buildSteps()[4];
      final form = step.buildForm(const <Object?>[], (_) => null);
      final select = form.fieldSets.single.children
          .whereType<Select<McpTransport>>()
          .single;

      expect(form.fieldSets.single.name, 'MCP flag-mcp transport');
      expect(select.label, pluginMcpTransportLabel('flag-mcp'));
      expect(select.options.map((option) => option.value), <McpTransport>[
        McpTransport.stdio,
        McpTransport.http,
      ]);
      expect(select.options.map((option) => option.label), <String>[
        'stdio',
        'streamable HTTP',
      ]);
    });

    test('constructs only stdio fields after stdio and only HTTP fields after HTTP', () {
      final steps = formsFor(setupFor(PluginTarget.claude)).buildSteps();
      final details = steps[5];

      final stdio = details.buildForm(<Object?>[
        McpTransport.stdio,
      ], (_) => null);
      expect(stdio.fieldSets.single.name, 'MCP flag-mcp stdio');
      expect(
        stdio.fieldSets.single.children.whereType<StatefulFormField>().map(
          (field) => field.label,
        ),
        containsAllInOrder(<String>[
          pluginMcpCommandLabel('flag-mcp'),
          pluginMcpArgsLabel('flag-mcp'),
          pluginMcpEnvLabel('flag-mcp'),
        ]),
      );
      expect(
        stdio.fieldSets.single.children.whereType<StatefulFormField>().map(
          (field) => field.label,
        ),
        isNot(contains(pluginMcpUrlLabel('flag-mcp'))),
      );

      final http = details.buildForm(<Object?>[McpTransport.http], (_) => null);
      expect(http.fieldSets.single.name, 'MCP flag-mcp HTTP');
      expect(
        http.fieldSets.single.children.whereType<StatefulFormField>().map(
          (field) => field.label,
        ),
        <String>[
          pluginMcpUrlLabel('flag-mcp'),
          pluginMcpHeadersLabel('flag-mcp'),
        ],
      );
    });

    test(
      'hides cwd for Claude but shows it for portable and Antigravity stdio',
      () {
        for (final target in PluginTarget.values) {
          final steps = formsFor(setupFor(target)).buildSteps();
          final detail = steps.firstWhere(
            (step) =>
                step.type == PluginCreationResourceType.mcpServer &&
                step.part == PluginResourceAuthoringStepPart.details,
          );
          final form = detail.buildForm(<Object?>[
            McpTransport.stdio,
          ], (_) => null);
          final labels = form.fieldSets.single.children
              .whereType<StatefulFormField>()
              .map((field) => field.label)
              .toList();
          expect(
            labels.contains(pluginMcpCwdLabel('flag-mcp')),
            target != PluginTarget.claude,
            reason: target.name,
          );
        }
      },
    );

    test('correlates fixed transport into detail success values without a hidden field', () async {
      final steps = formsFor(setupFor(PluginTarget.claude)).buildSteps();
      final detail = steps.firstWhere(
        (step) =>
            step.type == PluginCreationResourceType.mcpServer &&
            step.part == PluginResourceAuthoringStepPart.details,
      );
      Map<String, Object?>? captured;
      final form = detail.buildForm(<Object?>[McpTransport.http], (values) {
        captured = Map<String, Object?>.of(values);
        return null;
      });

      expect(
        form.fieldSets.single.children.whereType<StatefulFormField>().map(
          (field) => field.label,
        ),
        isNot(contains(pluginMcpTransportLabel('flag-mcp'))),
      );
      await form.onSuccess(<String, Object?>{
        pluginMcpUrlLabel('flag-mcp'): 'https://example.com/mcp',
        pluginMcpHeadersLabel('flag-mcp'): '',
      });

      expect(captured, isNotNull);
      expect(captured![pluginMcpTransportLabel('flag-mcp')], McpTransport.http);
      expect(detail.interpret(captured!), isA<PluginMcpServer>());
    });

    test(
      'interprets transport-specific submissions into the canonical MCP model',
      () {
        final steps = formsFor(setupFor(PluginTarget.antigravity)).buildSteps();
        final detail = steps.firstWhere(
          (step) =>
              step.type == PluginCreationResourceType.mcpServer &&
              step.part == PluginResourceAuthoringStepPart.details,
        );

        final server = detail.interpretWithTransport(<String, Object?>{
          pluginMcpCommandLabel('flag-mcp'): 'server',
          pluginMcpArgsLabel('flag-mcp'): '--one, two\n--two',
          pluginMcpEnvLabel('flag-mcp'): 'A=1\nEMPTY=',
          pluginMcpCwdLabel('flag-mcp'): '/workspace',
        }, transport: McpTransport.stdio) as PluginMcpServer;

        expect(server.transport, McpTransport.stdio);
        expect(server.args, <String>['--one, two', '--two']);
        expect(server.env, <String, String>{'A': '1', 'EMPTY': ''});
        expect(server.cwd, '/workspace');
      },
    );
  });

  group('Nocterm validation state evidence', () {
    test('a validation failure preserves answers and exposes a focus action for the invalid label', () async {
      await testNocterm(
        'resource validation feedback',
        size: const Size(100, 40),
        (tester) async {
          final controller = FormController();
          final step = formsFor(setupFor(PluginTarget.claude)).buildSteps()[2];
          await tester.pumpComponent(
            step.buildFormWithController(
              const <Object?>[],
              (_) => null,
              controller: controller,
            ),
          );

          await tester.enterText('Kept answer');
          await tester.sendTab();
          await tester.enterText('Read');
          await tester.sendEnter();
          await tester.enterText('Read');
          await tester.sendTab();
          await tester.enterText('Review changes.');
          await tester.sendTab();
          await tester.sendEnter();
          await tester.pump(const Duration(milliseconds: 50));

          expect(
            controller.snapshot()[pluginAgentDescriptionLabel('flag-agent')],
            'Kept answer',
          );
          expect(
            controller.snapshot()[pluginAgentToolsLabel('flag-agent')],
            contains('Read'),
          );
          expect(
            tester.terminalState.containsText(
              '[ Focus ${pluginAgentToolsLabel('flag-agent')} ]',
            ),
            isTrue,
            reason: tester.terminalState.getText(),
          );
        },
      );
    });

    test('Enter inside Skill body field inserts a newline and exact multiline content round-trips', () async {
      await testNocterm(
        'skill multiline body enter',
        size: const Size(100, 40),
        (tester) async {
          Map<String, Object?>? submitted;
          final step = formsFor(setupFor(PluginTarget.claude))
              .buildSteps()
              .first;
          await tester.pumpComponent(
            step.buildForm(const <Object?>[], (values) {
              submitted = Map<String, Object?>.of(values);
              return null;
            }),
          );

          await tester.enterText('Reviews code.');
          await tester.sendTab();
          await tester.enterText('# Heading');
          await tester.sendEnter();
          await tester.enterText('Line two.');
          // Move past body, 3 pickers, and checkbox to Submit.
          await tester.sendTab();
          await tester.sendTab();
          await tester.sendTab();
          await tester.sendTab();
          await tester.sendTab();
          await tester.sendEnter();
          await tester.pump(const Duration(milliseconds: 50));

          expect(submitted, isNotNull);
          expect(
            submitted![pluginSkillBodyLabel('flag-skill')],
            '# Heading\nLine two.',
          );
          final skill = step.interpret(submitted!) as PluginAuthoredSkill;
          expect(utf8.decode(skill.bodyBytes), '# Heading\nLine two.');
        },
      );
    });

    test(
      'blank and oversized body validation focuses the body input',
      () async {
        await testNocterm('body validation focus', size: const Size(100, 40), (
          tester,
        ) async {
          final smallService = PluginResourceAuthoring(
            fileSystem: fileSystem,
            maxInstructionBodyBytes: 5,
          );
          final smallForm = PluginResourceAuthoringForm(
            setup: setupFor(PluginTarget.claude),
            service: smallService,
          );
          final step = smallForm.buildSteps().first;
          await tester.pumpComponent(
            step.buildForm(const <Object?>[], (_) => null),
          );

          await tester.enterText('Reviews code.');
          await tester.sendTab();
          await tester.enterText('123456');
          await tester.sendTab();
          await tester.sendTab();
          await tester.sendTab();
          await tester.sendTab();
          await tester.sendTab();
          await tester.sendEnter();
          await tester.pump(const Duration(milliseconds: 50));

          expect(
            tester.terminalState.containsText(
              '[ Focus ${pluginSkillBodyLabel('flag-skill')} ]',
            ),
            isTrue,
            reason: tester.terminalState.getText(),
          );
        });
      },
    );
  });
}
