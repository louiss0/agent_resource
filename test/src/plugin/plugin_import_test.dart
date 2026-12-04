import 'dart:convert';

import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/services/plugin_scaffold_service.dart';
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  late MemoryFileSystem fs;
  late List<String> questions;
  late List<String> confirmations;
  late List<String?> answers;
  late List<bool> confirmAnswers;
  late PluginScaffoldService service;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/sandbox/project').createSync(recursive: true);
    fs.currentDirectory = '/sandbox/project';
    questions = <String>[];
    confirmations = <String>[];
    answers = <String?>[];
    confirmAnswers = <bool>[];
    service = PluginScaffoldService(
      fileSystem: fs,
      terminal: () => true,
      ask: (label) async {
        questions.add(label);
        return answers.isEmpty ? null : answers.removeAt(0);
      },
      confirm: (label) async {
        confirmations.add(label);
        return confirmAnswers.isEmpty ? false : confirmAnswers.removeAt(0);
      },
    );
  });

  void writeSkill(String root, String name) {
    fs.directory('$root/$name').createSync(recursive: true);
    fs
        .file('$root/$name/SKILL.md')
        .writeAsStringSync(
          '---\nname: $name\ndescription: The $name skill.\n---\n',
        );
    fs.directory('$root/$name/references').createSync(recursive: true);
    fs.file('$root/$name/references/api.md').writeAsStringSync('# API\n');
  }

  PluginScaffoldRequest request({bool showContent = false}) =>
      PluginScaffoldRequest(
        target: PluginTarget.portable,
        name: 'demo-plugin',
        parent: '/sandbox/project',
        showContent: showContent,
      );

  Map<String, Object?> sourcesOf(PluginScaffoldOutcome outcome) =>
      outcome.data['sources']! as Map<String, Object?>;

  Map<String, Object?> importReportOf(PluginScaffoldOutcome outcome) =>
      sourcesOf(outcome)['imports']! as Map<String, Object?>;

  List<Map<String, Object?>> reportComponents(PluginScaffoldOutcome outcome) =>
      <Map<String, Object?>>[
        for (final component in importReportOf(outcome)['components']! as List)
          component! as Map<String, Object?>,
      ];

  test('imports a selected local Skill through the guided flow', () async {
    writeSkill('/sandbox/imports', 'reviewer');
    fs
        .file('/sandbox/imports/reviewer/notes.md')
        .writeAsStringSync('# Notes\n');
    fs
        .file('/sandbox/imports/reviewer/draft.md')
        .writeAsStringSync('# Draft\n');
    // Component decision, source kind, source path, selection identity.
    answers.addAll(<String?>[
      'imports',
      'skill',
      '/sandbox/imports',
      'skill:src1:reviewer',
    ]);
    confirmAnswers.addAll(<bool>[
      true, // add a local import source
      true, // import Skills from the source
      false, // refuse the additional draft.md path
      true, // include the additional notes.md path
      false, // no more sources
      false, // no optional metadata
    ]);

    final outcome = await service.scaffold(request());

    expect(sourcesOf(outcome)['decision'], 'imports');
    final components = reportComponents(outcome);
    expect(components, hasLength(1));
    final component = components.single;
    expect(component['kind'], 'skill');
    expect(component['name'], 'reviewer');
    expect(component['outcome'], 'imported');
    expect(component['identity'], 'skill:src1:reviewer');
    final fields = <Map<String, Object?>>[
      for (final field in component['fields']! as List)
        field! as Map<String, Object?>,
    ];
    expect(
      fields.any(
        (field) =>
            field['sourcePath'] == 'notes.md' &&
            field['decision'] == 'operator:approve:notes.md',
      ),
      isTrue,
    );
    expect(
      fields.any(
        (field) =>
            field['sourcePath'] == 'draft.md' &&
            field['decision'] == 'operator:refuse:draft.md',
      ),
      isTrue,
    );
    expect(
      fields.any(
        (field) =>
            field['sourcePath'] == 'references/api.md' &&
            field['decision'] == 'portable-tree',
      ),
      isTrue,
    );
    // The merged tree is exact: the preserved portable tree and the
    // approved additional path appear byte-for-byte; the refused path
    // appears nowhere.
    final files = <String, List<int>>{
      for (final file in outcome.plan.package.files) file.path: file.bytes,
    };
    expect(files.keys.toList()..sort(), <String>[
      'plugin.json',
      'skills/reviewer/SKILL.md',
      'skills/reviewer/notes.md',
      'skills/reviewer/references/api.md',
    ]);
    expect(
      utf8.decode(files['skills/reviewer/SKILL.md']!),
      '---\nname: reviewer\ndescription: The reviewer skill.\n---\n',
    );
    expect(utf8.decode(files['skills/reviewer/notes.md']!), '# Notes\n');
    expect(utf8.decode(files['skills/reviewer/references/api.md']!), '# API\n');
    expect(files.containsKey('skills/reviewer/draft.md'), isFalse);
    final paths = outcome.plan.files.map((file) => file.path).toList();
    expect(
      paths,
      containsAll(<String>[
        'plugin.json',
        'skills/reviewer/SKILL.md',
        'skills/reviewer/notes.md',
        'skills/reviewer/references/api.md',
      ]),
    );
    expect(outcome.plan.imports, isNotNull);
    expect(outcome.plan.imports!['report'], isA<Map<String, Object?>>());
  });

  test('an unselected additional path is omitted after review', () async {
    writeSkill('/sandbox/imports', 'reviewer');
    fs
        .file('/sandbox/imports/reviewer/notes.md')
        .writeAsStringSync('# Notes\n');
    answers.addAll(<String?>[
      'imports',
      'skill',
      '/sandbox/imports',
      'skill:src1:reviewer',
    ]);
    confirmAnswers.addAll(<bool>[
      true, // add a local import source
      true, // import Skills from the source
      false, // refuse the additional notes.md path
      false, // no more sources
      false, // no optional metadata
    ]);

    final outcome = await service.scaffold(request());

    // The preserved tree is exact: only the portable files survive, each
    // byte-identical to the source.
    final files = <String, List<int>>{
      for (final file in outcome.plan.package.files) file.path: file.bytes,
    };
    expect(files.keys.toList()..sort(), <String>[
      'plugin.json',
      'skills/reviewer/SKILL.md',
      'skills/reviewer/references/api.md',
    ]);
    expect(
      utf8.decode(files['skills/reviewer/SKILL.md']!),
      '---\nname: reviewer\ndescription: The reviewer skill.\n---\n',
    );
    expect(utf8.decode(files['skills/reviewer/references/api.md']!), '# API\n');
    final paths = outcome.plan.files.map((file) => file.path).toList();
    expect(paths, contains('skills/reviewer/SKILL.md'));
    expect(paths, isNot(contains('skills/reviewer/notes.md')));
    final component = reportComponents(outcome).single;
    expect(
      (component['dependencies']! as Map<String, Object?>)['leftBehind'],
      contains('notes.md'),
    );
  });

  test('an unknown selection identity is refused', () async {
    writeSkill('/sandbox/imports', 'reviewer');
    answers.addAll(<String?>[
      'imports',
      'skill',
      '/sandbox/imports',
      'skill:src1:nope',
    ]);
    confirmAnswers.addAll(<bool>[
      true, // add a local import source
      true, // import Skills from the source
    ]);

    await expectLater(
      service.scaffold(request()),
      throwsA(
        isA<MambaException>()
            .having((error) => error.exitCode, 'exit code', 2)
            .having(
              (error) => error.message,
              'message',
              contains('Unknown Skill identity'),
            ),
      ),
    );
  });

  test('a fresh Skill claiming an imported name is a merge conflict', () async {
    writeSkill('/sandbox/imports', 'reviewer');
    answers.addAll(<String?>[
      'both',
      'skill',
      '/sandbox/imports',
      'skill:src1:reviewer',
      // Fresh Skill collection.
      'reviewer',
      '---\nname: reviewer\ndescription: Fresh.\n---\n',
    ]);
    confirmAnswers.addAll(<bool>[
      true, // add a local import source
      true, // import Skills from the source
      false, // no more sources
      true, // add a fresh Skill
      false, // no more files in the Skill
      false, // no more Skills
      false, // no MCP server
      false, // no optional metadata
    ]);

    await expectLater(
      service.scaffold(request()),
      throwsA(
        isA<MambaException>()
            .having((error) => error.exitCode, 'exit code', 2)
            .having(
              (error) => error.message,
              'message',
              contains('claimed by more than one selection'),
            ),
      ),
    );
  });

  test('MCP imports never carry literal credential values', () async {
    fs.directory('/sandbox/mcp').createSync(recursive: true);
    fs
        .file('/sandbox/mcp/.mcp.json')
        .writeAsStringSync(
          '{"mcpServers": {"local-tools": {'
          '"command": "node", "args": ["server.js"], '
          '"env": {"API_TOKEN": "s3cr3t-value"}'
          '}}}',
        );
    answers.addAll(<String?>[
      'imports',
      'mcp',
      '/sandbox/mcp/.mcp.json',
      'claude',
      'mcp:src1:main:local-tools',
    ]);
    confirmAnswers.addAll(<bool>[
      true, // add a local import source
      true, // import MCP entries from the source
      false, // no more sources
      false, // no optional metadata
    ]);

    final outcome = await service.scaffold(request(showContent: true));

    final reportJson = jsonEncode(importReportOf(outcome));
    expect(reportJson, contains('policy-omitted'));
    expect(reportJson, isNot(contains('s3cr3t-value')));
    final mcpFile = outcome.plan.package.files.firstWhere(
      (file) => file.path == 'mcp.json',
    );
    final emitted = utf8.decode(mcpFile.bytes);
    expect(emitted, contains('local-tools'));
    expect(emitted, isNot(contains('s3cr3t-value')));
    final display = outcome.displayContent!.values.join('\n');
    expect(display, isNot(contains('s3cr3t-value')));
  });

  test('an unknown MCP source profile is refused', () async {
    answers.addAll(<String?>[
      'imports',
      'mcp',
      '/sandbox/mcp/.mcp.json',
      'bogus',
    ]);
    confirmAnswers.add(true); // add a local import source

    await expectLater(
      service.scaffold(request()),
      throwsA(
        isA<MambaException>().having(
          (error) => error.message,
          'message',
          contains('Unknown MCP source profile'),
        ),
      ),
    );
  });
}
