import 'dart:convert';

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

  group('resource-aware body-only resolution (#259)', () {
    test('Skill directory resolves SKILL.md and excludes frontmatter bytes', () {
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

      final report = service.visualize(
        const TokenVisualizationRequest(path: '/skills/demo-skill'),
      );

      expect(report.resourceKind, InstructionResourceKind.skill);
      expect(report.title, 'demo-skill');
      expect(report.description, 'A short café description');
      expect(report.descriptionChars, 'A short café description'.runes.length);
      expect(report.scope, contains('body only'));
      expect(report.excludedFrontmatterBytes, utf8.encode(frontmatter).length);
      expect(report.byteCount, utf8.encode(body).length);
      expect(report.bodyText, body);

      // Provably matches body-only tokenization with zero frontmatter tokens.
      fs.file('/body-only.txt').writeAsStringSync(body);
      final bodyOnly = service.visualize(
        const TokenVisualizationRequest(
          path: '/body-only.txt',
          resourceKind: InstructionResourceKind.raw,
        ),
      );
      expect(report.tokenCount, bodyOnly.tokenCount);
      expect(
        report.tokens.map((t) => t.id).toList(),
        bodyOnly.tokens.map((t) => t.id).toList(),
      );
    });

    test('Prompt and Agent markdown files resolve with body-only scope', () {
      fs.file('/prompts/review.md')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '---\nname: review\ndescription: Review diffs\n---\nCheck tests.\r\n',
        );
      fs.file('/agents/helper.md')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '---\nname: helper\ndescription: Helps out\n---\nBe concise.\n',
        );

      final prompt = service.visualize(
        const TokenVisualizationRequest(path: '/prompts/review.md'),
      );
      final agent = service.visualize(
        const TokenVisualizationRequest(path: '/agents/helper.md'),
      );

      expect(prompt.resourceKind, InstructionResourceKind.prompt);
      expect(prompt.title, 'review');
      expect(prompt.bodyText, 'Check tests.\r\n');
      expect(prompt.scope, contains('body only'));

      expect(agent.resourceKind, InstructionResourceKind.agent);
      expect(agent.title, 'helper');
      expect(agent.bodyText, 'Be concise.\n');
    });

    test('TOML Agent definition extracts developer_instructions only', () {
      fs.file('/agents/codex-agent.toml')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'name = "codex-helper"\n'
          'description = "TOML agent"\n'
          'developer_instructions = "Do the work."\n',
        );

      final report = service.visualize(
        const TokenVisualizationRequest(path: '/agents/codex-agent.toml'),
      );

      expect(report.resourceKind, InstructionResourceKind.agent);
      expect(report.title, 'codex-helper');
      expect(report.descriptionChars, 'TOML agent'.length);
      expect(report.bodyText, 'Do the work.');
      expect(report.excludedFrontmatterBytes, greaterThan(0));
    });

    test('Context file resolves AGENTS.md body without frontmatter', () {
      fs.file('/AGENTS.md').writeAsStringSync('# Project rules\nRun tests.\n');

      final report = service.visualize(
        const TokenVisualizationRequest(path: '/AGENTS.md'),
      );

      expect(report.resourceKind, InstructionResourceKind.context);
      expect(report.title, 'AGENTS.md');
      expect(report.description, isNull);
      expect(report.descriptionChars, isNull);
      expect(report.excludedFrontmatterBytes, 0);
      expect(report.scope, contains('body only'));
    });

    test('ambiguous Markdown file errors with guidance instead of guessing', () {
      fs.file('/random.md').writeAsStringSync('# Ambiguous\n');

      expect(
        () => service.visualize(
          const TokenVisualizationRequest(path: '/random.md'),
        ),
        throwsA(
          isA<TokenVisualizationException>().having(
            (e) => e.message,
            'message',
            allOf(contains('Ambiguous'), contains('--kind')),
          ),
        ),
      );
    });

    test('directory without SKILL.md errors with guidance', () {
      fs.directory('/not-a-skill').createSync();

      expect(
        () => service.visualize(
          const TokenVisualizationRequest(path: '/not-a-skill'),
        ),
        throwsA(
          isA<TokenVisualizationException>().having(
            (e) => e.message,
            'message',
            contains('SKILL.md'),
          ),
        ),
      );
    });
  });
}
