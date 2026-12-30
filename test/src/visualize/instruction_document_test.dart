import 'dart:convert';

import 'package:agent_resource/src/harness/harness_catalog.dart';
import 'package:agent_resource/src/services/token_visualization_service.dart';
import 'package:agent_resource/src/visualize/instruction_document.dart';
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  late MemoryFileSystem fs;
  late TokenVisualizationService service;

  setUp(() {
    fs = MemoryFileSystem.test(style: FileSystemStyle.posix);
    service = TokenVisualizationService(fileSystem: fs);
  });

  void writeFile(String path, String content) {
    fs.file(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  TokenVisualizationReport visualize(
    String path,
    InstructionResourceKind kind, {
    String? tokenizerProfile,
    bool showMetadata = false,
    String? harness,
  }) => service.visualize(
    TokenVisualizationRequest(
      path: path,
      command: '${kind.wireName} tokens',
      resourceKind: kind,
      tokenizerProfile: tokenizerProfile,
      showMetadata: showMetadata,
      harness: harness == null ? null : HarnessId.fromWire(harness),
    ),
  );

  group('strict per-kind resource-form resolution', () {
    test(
      'Skill directory resolves SKILL.md and excludes frontmatter bytes',
      () {
        const frontmatter =
            '---\n'
            'name: demo-skill\n'
            'description: A short café description\n'
            '---\n';
        const body = 'Follow these exact steps.\n';
        fs.directory('/skills/demo-skill').createSync(recursive: true);
        fs
            .file('/skills/demo-skill/SKILL.md')
            .writeAsStringSync('$frontmatter$body');

        final report = visualize(
          '/skills/demo-skill',
          InstructionResourceKind.skill,
        );

        expect(report.resourceKind, InstructionResourceKind.skill);
        expect(report.title, 'demo-skill');
        expect(report.command, 'skill tokens');
        expect(report.path, '/skills/demo-skill/SKILL.md');
        expect(report.scope, contains('body only'));
        expect(
          report.excludedFrontmatterBytes,
          utf8.encode(frontmatter).length,
        );
        expect(report.byteCount, utf8.encode(body).length);
        expect(report.bodyText, body);
        expect(report.metadata, isNull);
        expect(report.unknownMetadata, isNull);
        expect(report.tools, isNull);
      },
    );

    test('Skill accepts a direct SKILL.md file', () {
      fs.file('/skills/direct/SKILL.md')
        ..createSync(recursive: true)
        ..writeAsStringSync('---\nname: direct\n---\nBody.\n');

      final report = visualize(
        '/skills/direct/SKILL.md',
        InstructionResourceKind.skill,
      );
      expect(report.resourceKind, InstructionResourceKind.skill);
      expect(report.title, 'direct');
    });

    test('Skill rejects a directory without SKILL.md', () {
      fs.directory('/not-a-skill').createSync();
      expect(
        () => visualize('/not-a-skill', InstructionResourceKind.skill),
        throwsA(
          isA<TokenVisualizationException>().having(
            (e) => e.message,
            'message',
            contains('SKILL.md'),
          ),
        ),
      );
    });

    test('Skill rejects a non-SKILL.md file', () {
      writeFile('/skills/demo/README.md', '# hi\n');
      expect(
        () =>
            visualize('/skills/demo/README.md', InstructionResourceKind.skill),
        throwsA(isA<TokenVisualizationException>()),
      );
    });

    test('Prompt resolves a Markdown template with empty metadata', () {
      writeFile('/prompts/review.md', 'Check tests.\r\n');

      final report = visualize(
        '/prompts/review.md',
        InstructionResourceKind.prompt,
      );

      expect(report.resourceKind, InstructionResourceKind.prompt);
      expect(report.title, 'review');
      expect(report.bodyText, 'Check tests.\r\n');
      expect(report.excludedFrontmatterBytes, 0);
    });

    test(
      'Prompt resolves a skill-backed directory through the Prompt lens',
      () {
        fs.directory('/packages/demo').createSync(recursive: true);
        fs
            .file('/packages/demo/SKILL.md')
            .writeAsStringSync(
              '---\n'
              'name: demo\n'
              'description: Demo\n'
              'disable-model-invocation: true\n'
              '---\n'
              'Body.\n',
            );

        final report = visualize(
          '/packages/demo',
          InstructionResourceKind.prompt,
        );
        expect(report.resourceKind, InstructionResourceKind.prompt);
        expect(report.title, 'demo');
        expect(report.bodyText, 'Body.\n');
      },
    );

    test(
      'Prompt rejects a non-Markdown file and a directory without SKILL.md',
      () {
        writeFile('/prompts/data.txt', 'x\n');
        fs.directory('/empty-dir').createSync(recursive: true);

        expect(
          () => visualize('/prompts/data.txt', InstructionResourceKind.prompt),
          throwsA(isA<TokenVisualizationException>()),
        );
        expect(
          () => visualize('/empty-dir', InstructionResourceKind.prompt),
          throwsA(isA<TokenVisualizationException>()),
        );
      },
    );

    test('Agent resolves Markdown and TOML definitions', () {
      fs.file('/agents/helper.md')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '---\nname: helper\ndescription: Helps out\n---\nBe concise.\n',
        );
      fs
          .file('/agents/codex-agent.toml')
          .writeAsStringSync(
            'name = "codex-helper"\n'
            'description = "TOML agent"\n'
            'developer_instructions = "Do the work."\n',
          );

      final md = visualize('/agents/helper.md', InstructionResourceKind.agent);
      expect(md.resourceKind, InstructionResourceKind.agent);
      expect(md.title, 'helper');
      expect(md.bodyText, 'Be concise.\n');

      final toml = visualize(
        '/agents/codex-agent.toml',
        InstructionResourceKind.agent,
      );
      expect(toml.resourceKind, InstructionResourceKind.agent);
      expect(toml.title, 'codex-helper');
      expect(toml.bodyText, 'Do the work.');
      expect(toml.excludedFrontmatterBytes, greaterThan(0));
    });

    test('Agent rejects other file types and directories', () {
      writeFile('/agents/data.json', '{}\n');
      fs.directory('/agents/dir').createSync(recursive: true);
      expect(
        () => visualize('/agents/data.json', InstructionResourceKind.agent),
        throwsA(isA<TokenVisualizationException>()),
      );
      expect(
        () => visualize('/agents/dir', InstructionResourceKind.agent),
        throwsA(isA<TokenVisualizationException>()),
      );
    });

    test('Context resolves recognized filenames only', () {
      writeFile('/project/AGENTS.md', '# Project rules\nRun tests.\n');
      writeFile('/project/notes.md', '# Notes\n');

      final report = visualize(
        '/project/AGENTS.md',
        InstructionResourceKind.context,
      );
      expect(report.resourceKind, InstructionResourceKind.context);
      expect(report.title, 'AGENTS');
      expect(report.excludedFrontmatterBytes, 0);
      expect(report.scope, contains('body only'));

      expect(
        () => visualize('/project/notes.md', InstructionResourceKind.context),
        throwsA(isA<TokenVisualizationException>()),
      );
    });

    test('Context accepts legacy filenames through explicit paths', () {
      writeFile('/legacy/CODEX.md', '# Legacy\n');
      writeFile('/legacy/CONTEXT.md', '# Legacy\n');
      writeFile('/legacy/COPILOT.md', '# Legacy\n');
      for (final name in const ['CODEX.md', 'CONTEXT.md', 'COPILOT.md']) {
        final report = visualize(
          '/legacy/$name',
          InstructionResourceKind.context,
        );
        expect(report.resourceKind, InstructionResourceKind.context);
      }
    });

    test('Context accepts catalog variant filenames', () {
      for (final name in const [
        'CLAUDE.md',
        'CLAUDE.local.md',
        'AGENTS.override.md',
        'GEMINI.md',
      ]) {
        writeFile('/ctx/$name', '# Rules\n');
        final report = visualize('/ctx/$name', InstructionResourceKind.context);
        expect(
          report.resourceKind,
          InstructionResourceKind.context,
          reason: name,
        );
      }
    });
  });

  group('body separation and metadata', () {
    test('well-formed frontmatter is metadata, never tokenized', () {
      const frontmatter =
          '---\nname: demo\ndescription: Café desc\nextra: [1, 2]\n---\n';
      const body = 'Body text.\n';
      fs.directory('/skills/demo').createSync(recursive: true);
      fs.file('/skills/demo/SKILL.md').writeAsStringSync('$frontmatter$body');

      final report = visualize(
        '/skills/demo',
        InstructionResourceKind.skill,
        showMetadata: true,
      );

      expect(report.metadata, {
        'name': 'demo',
        'description': 'Café desc',
        'extra': [1, 2],
      });
      expect(report.excludedFrontmatterBytes, utf8.encode(frontmatter).length);
      expect(report.bodyText, body);
      expect(report.unknownMetadata, containsAll(<String>['extra']));
    });

    test('unterminated frontmatter is a strict error for Skill', () {
      fs.directory('/skills/bad').createSync(recursive: true);
      fs
          .file('/skills/bad/SKILL.md')
          .writeAsStringSync('---\nname: x\nBody.\n');
      expect(
        () => visualize('/skills/bad', InstructionResourceKind.skill),
        throwsA(
          isA<TokenVisualizationException>().having(
            (e) => e.message,
            'message',
            contains('frontmatter'),
          ),
        ),
      );
    });

    test('Context keeps malformed frontmatter-like text in the body', () {
      const content = '---\nname: [unclosed\n---\nBody.\n';
      fs.file('/AGENTS.md').writeAsStringSync(content);

      final report = visualize('/AGENTS.md', InstructionResourceKind.context);
      expect(report.bodyText, content);
      expect(report.excludedFrontmatterBytes, 0);
      expect(report.metadata, isNull);
    });

    test('Context excludes well-formed leading YAML mapping only', () {
      const content = '---\nkey: value\n---\nBody.\n';
      fs.file('/AGENTS.md').writeAsStringSync(content);

      final report = visualize('/AGENTS.md', InstructionResourceKind.context);
      expect(report.bodyText, 'Body.\n');
      expect(report.excludedFrontmatterBytes, greaterThan(0));
      expect(report.metadata, isNull);
    });

    test('Context keeps non-mapping frontmatter-like YAML in the body', () {
      const content = '---\njust a scalar\n---\nBody.\n';
      fs.file('/AGENTS.md').writeAsStringSync(content);

      final report = visualize('/AGENTS.md', InstructionResourceKind.context);
      expect(report.bodyText, content);
      expect(report.excludedFrontmatterBytes, 0);
    });

    test('TOML metadata excludes instruction fields', () {
      writeFile(
        '/agents/toml-agent.toml',
        'name = "t"\n'
            'description = "d"\n'
            'model = "gpt-5"\n'
            'developer_instructions = "Do it."\n'
            'sandbox_mode = "workspace-write"\n',
      );

      final report = visualize(
        '/agents/toml-agent.toml',
        InstructionResourceKind.agent,
        showMetadata: true,
      );

      expect(report.metadata, {
        'name': 't',
        'description': 'd',
        'model': 'gpt-5',
        'sandbox_mode': 'workspace-write',
      });
      expect(report.bodyText, 'Do it.');
      expect(report.unknownMetadata, isEmpty);
    });

    test('metadata is omitted without --show-metadata', () {
      fs.file('/agents/helper.md')
        ..createSync(recursive: true)
        ..writeAsStringSync('---\nname: h\nfoo: bar\n---\nBody.\n');

      final report = visualize(
        '/agents/helper.md',
        InstructionResourceKind.agent,
      );
      expect(report.metadata, isNull);
      expect(report.unknownMetadata, isNull);
      expect(report.tools, isNull);
    });

    test('unknown fields warn under harness lens and union', () {
      fs.file('/agents/helper.md')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '---\nname: h\ndescription: d\npermissionMode: plan\nweirdField: 1\n---\nBody.\n',
        );

      // Union: permissionMode is Claude-native so only weirdField warns.
      final union = visualize(
        '/agents/helper.md',
        InstructionResourceKind.agent,
        showMetadata: true,
      );
      expect(union.unknownMetadata, ['weirdField']);

      // Codex lens: permissionMode is not a Codex field either.
      final codex = visualize(
        '/agents/helper.md',
        InstructionResourceKind.agent,
        showMetadata: true,
        harness: 'codex',
      );
      expect(codex.unknownMetadata, ['permissionMode', 'weirdField']);
    });

    test('Agent tool declarations normalize into dedicated sections', () {
      fs.file('/agents/tools.md')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '---\n'
          'name: t\n'
          'description: d\n'
          'tools: Read, Grep,LS\n'
          'disallowedTools: Bash\n'
          'excludeTools:\n'
          '  - Write\n'
          '  - Edit\n'
          '---\n'
          'Body.\n',
        );

      final report = visualize(
        '/agents/tools.md',
        InstructionResourceKind.agent,
        showMetadata: true,
      );

      expect(report.tools, {
        'allowed': ['Grep', 'LS', 'Read'],
        'disallowed': ['Bash'],
        'excluded': ['Edit', 'Write'],
        'note':
            'Declared tool metadata only; not proof of runtime availability.',
      });
      // Native spellings are preserved in the complete metadata.
      expect(report.metadata!['tools'], 'Read, Grep,LS');
      expect(report.metadata!['disallowedTools'], 'Bash');
    });

    test('Skill metadata warnings follow the Prompt field contract', () {
      fs.directory('/skills/meta').createSync(recursive: true);
      fs
          .file('/skills/meta/SKILL.md')
          .writeAsStringSync(
            '---\nname: meta\ndescription: d\ncustomField: x\n---\nBody.\n',
          );

      final report = visualize(
        '/skills/meta',
        InstructionResourceKind.skill,
        showMetadata: true,
      );
      expect(report.unknownMetadata, ['customField']);
      expect(report.tools, isNull);
    });

    test('schema version 2 records the command lens and resolved path', () {
      fs.file('/agents/helper.md')
        ..createSync(recursive: true)
        ..writeAsStringSync('---\nname: h\ndescription: d\n---\nBody.\n');

      final json = visualize(
        '/agents/helper.md',
        InstructionResourceKind.agent,
        showMetadata: true,
      ).toJson();

      expect(json['schemaVersion'], 2);
      expect(json['command'], 'agent tokens');
      expect(json['path'], '/agents/helper.md');
      expect(json['resourceKind'], 'agent');
      expect(json['metadata'], isA<Map<String, Object?>>());
      expect(json['unknownMetadata'], isA<List<String>>());
      expect(json['tools'], isA<Map<String, Object?>>());
    });
  });
}
