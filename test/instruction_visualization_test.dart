import 'dart:convert';

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/src/visualize/instruction_commands.dart';
import 'package:agent_resource/src/visualize/instruction_discovery.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:test/test.dart';

void main() {
  group('instruction visualization commands', () {
    late fslib.FileSystem fs;

    const project = '/project';
    const home = '/home';
    const state = '/state';

    Future<MambaExecutionResult> exec(
      List<String> tokens, {
      InstructionCandidatePicker? picker,
      bool Function()? hasTerminal,
    }) => createExecutor(
      fileSystem: fs,
      contextHasTerminal: hasTerminal,
      instructionCandidatePicker: picker,
    ).fake().execute(tokens);

    List<String> scoped(List<String> tokens) => <String>[
      ...tokens,
      '--scan-dir',
      '$project/',
      '--project-root',
      '$project/',
      '--home',
      '$home/',
      '--state-dir',
      '$state/',
    ];

    void write(String path, String content) {
      final file = fs.file(path)..parent.createSync(recursive: true);
      file.writeAsStringSync(content);
    }

    void writeSkill(String dir, {String? name}) {
      write(
        '$dir/SKILL.md',
        '---\n'
            'name: ${name ?? dir.split('/').last}\n'
            'description: A test skill.\n'
            '---\n\n'
            '# Skill body\n\n'
            'Do the skill thing.\n',
      );
    }

    setUp(() {
      fs = MemoryFileSystem(style: FileSystemStyle.posix);
      for (final directory in [project, home, state]) {
        fs.directory(directory).createSync(recursive: true);
      }
    });

    group('skill tokens', () {
      test('tokenizes an explicit path with --as-path', () async {
        writeSkill('$project/.agents/skills/demo-skill');
        final result = await exec(
          scoped(<String>[
            'skill',
            'tokens',
            '$project/.agents/skills/demo-skill',
            '--as-path',
          ]),
        );
        expect(result, isA<MambaSuccessResult>());
        final output = (result as MambaSuccessResult).output!;
        expect(output, contains('kind: skill'));
        expect(output, contains('tokenizer: openai:cl100k_base'));
        expect(output, contains('counts:'));
      });

      test('skills invalid for every consumer are not discovered', () async {
        // A declared name that differs from the directory fails native
        // Skill validity, so name discovery must not surface it.
        writeSkill('$project/.agents/skills/dir-name', name: 'other-name');
        final result = await exec(
          scoped(<String>['skill', 'tokens', 'other-name']),
        );
        expect(result, isA<MambaFailureResult>());
        final failure = result as MambaFailureResult;
        expect(failure.exitCode, 4);
        expect(failure.message, contains('other-name'));
      });

      test('resolves a skill by directory fallback name', () async {
        writeSkill('$project/.agents/skills/fallback-skill');
        final result = await exec(
          scoped(<String>['skill', 'tokens', 'fallback-skill']),
        );
        expect(result, isA<MambaSuccessResult>());
      });

      test('name matching is exact and case-sensitive', () async {
        writeSkill('$project/.agents/skills/demo-skill');
        final result = await exec(
          scoped(<String>['skill', 'tokens', 'Demo-Skill']),
        );
        expect(result, isA<MambaFailureResult>());
        final failure = result as MambaFailureResult;
        expect(failure.exitCode, 4);
        expect(failure.message, contains('Demo-Skill'));
      });

      test('unknown name exits 4 with a not-found message', () async {
        final result = await exec(
          scoped(<String>['skill', 'tokens', 'missing-skill']),
        );
        expect(result, isA<MambaFailureResult>());
        final failure = result as MambaFailureResult;
        expect(failure.exitCode, 4);
        expect(failure.message, contains('missing-skill'));
      });

      test('--as-path rejects --scope and --harness', () async {
        writeSkill('$project/.agents/skills/demo-skill');
        for (final extra in [
          <String>['--scope', 'project'],
          <String>['--harness', 'claude'],
        ]) {
          final result = await exec(
            scoped(<String>[
              'skill',
              'tokens',
              '$project/.agents/skills/demo-skill',
              '--as-path',
              ...extra,
            ]),
          );
          expect(result, isA<MambaFailureResult>());
          final failure = result as MambaFailureResult;
          expect(failure.exitCode, 1);
          expect(failure.message, contains('--as-path'));
        }
      });

      test('non-interactive omitted positional fails', () async {
        writeSkill('$project/.agents/skills/demo-skill');
        final result = await exec(scoped(<String>['skill', 'tokens']));
        expect(result, isA<MambaFailureResult>());
        expect((result as MambaFailureResult).message, contains('interactive'));
      });

      test('empty discovery prints a success notification', () async {
        final result = await exec(
          scoped(<String>['skill', 'tokens', '--scope', 'user']),
          hasTerminal: () => true,
        );
        expect(result, isA<MambaSuccessResult>());
        expect(
          (result as MambaSuccessResult).output,
          contains('No skill resources found'),
        );
      });

      test('multiple matches are ambiguous without a terminal', () async {
        writeSkill('$project/.agents/skills/shared');
        writeSkill('$home/.claude/skills/shared');
        final result = await exec(
          scoped(<String>['skill', 'tokens', 'shared']),
        );
        expect(result, isA<MambaFailureResult>());
        final failure = result as MambaFailureResult;
        expect(failure.exitCode, 4);
        expect(failure.message, contains('/project/'));
        expect(failure.message, contains('/home/'));
      });

      test('picker resolves a multi-match interactively', () async {
        writeSkill('$project/.agents/skills/shared');
        writeSkill('$home/.claude/skills/shared');
        InstructionCandidate? picked;
        final result = await exec(
          scoped(<String>['skill', 'tokens', 'shared']),
          hasTerminal: () => true,
          picker: (candidates) async {
            picked = candidates.firstWhere(
              (candidate) => candidate.scope == 'user',
            );
            return picked;
          },
        );
        expect(result, isA<MambaSuccessResult>());
        expect(picked, isNotNull);
        expect((result as MambaSuccessResult).output, contains('/home/'));
      });

      test('cancelling the picker exits 7', () async {
        writeSkill('$project/.agents/skills/shared');
        writeSkill('$home/.claude/skills/shared');
        final result = await exec(
          scoped(<String>['skill', 'tokens', 'shared']),
          hasTerminal: () => true,
          picker: (candidates) async => null,
        );
        expect(result, isA<MambaFailureResult>());
        final failure = result as MambaFailureResult;
        expect(failure.exitCode, 7);
        expect(failure.message, contains('cancelled'));
      });

      test('JSON emits the schema-version-2 report', () async {
        writeSkill('$project/.agents/skills/demo-skill');
        final result = await exec(
          scoped(<String>['skill', 'tokens', 'demo-skill', '--format', 'json']),
        );
        expect(result, isA<MambaSuccessResult>());
        final json = jsonDecode(
          (result as MambaSuccessResult).output!,
        ) as Map<String, dynamic>;
        expect(json['schemaVersion'], 2);
        expect(json['command'], 'skill tokens');
        expect(json['resourceKind'], 'skill');
        expect(json['tokenizer']['basis'], 'exact local');
        expect(json.containsKey('metadata'), isFalse);
        expect(json['counts']['tokens'], greaterThan(0));
      });

      test('--show-metadata exposes parsed metadata in JSON', () async {
        writeSkill('$project/.agents/skills/demo-skill');
        final result = await exec(
          scoped(<String>[
            'skill',
            'tokens',
            'demo-skill',
            '--format',
            'json',
            '--show-metadata',
          ]),
        );
        expect(result, isA<MambaSuccessResult>());
        final json = jsonDecode(
          (result as MambaSuccessResult).output!,
        ) as Map<String, dynamic>;
        expect(json['metadata'], isA<Map<String, dynamic>>());
      });

      test('view refuses without an interactive terminal', () async {
        writeSkill('$project/.agents/skills/demo-skill');
        final result = await exec(
          scoped(<String>[
            'skill',
            'view',
            '$project/.agents/skills/demo-skill',
            '--as-path',
          ]),
          hasTerminal: () => false,
        );
        expect(result, isA<MambaFailureResult>());
        final failure = result as MambaFailureResult;
        expect(failure.exitCode, 4);
        expect(failure.message, contains('interactive terminal'));
      });
    });

    group('prompt tokens', () {
      test('resolves a prompt template by filename stem', () async {
        write(
          '$project/.pi/prompts/review.md',
          'Review the change carefully.\n',
        );
        final result = await exec(
          scoped(<String>['prompt', 'tokens', 'review', '--harness', 'pi']),
        );
        expect(result, isA<MambaSuccessResult>());
        expect((result as MambaSuccessResult).output, contains('kind: prompt'));
      });

      test('--harness antigravity is refused for prompts', () async {
        final result = await exec(
          scoped(<String>[
            'prompt',
            'tokens',
            'review',
            '--harness',
            'antigravity',
          ]),
        );
        expect(result, isA<MambaFailureResult>());
        final failure = result as MambaFailureResult;
        expect(failure.exitCode, 4);
        expect(failure.message, contains('antigravity'));
      });
    });

    group('agent tokens', () {
      test('tokenizes an explicit agent path', () async {
        write(
          '$project/agents/helper.toml',
          'name = "helper"\n'
              'description = "Helps."\n'
              'instructions = "Assist the user."\n',
        );
        final result = await exec(
          scoped(<String>[
            'agent',
            'tokens',
            '$project/agents/helper.toml',
            '--as-path',
          ]),
        );
        expect(result, isA<MambaSuccessResult>());
        expect((result as MambaSuccessResult).output, contains('kind: agent'));
      });

      test('resolves an agent by declared name through discovery', () async {
        write(
          '$project/.claude/agents/helper.md',
          '---\n'
              'name: helper-agent\n'
              'description: Helps.\n'
              '---\n\n'
              'Assist the user.\n',
        );
        final result = await exec(
          scoped(<String>['agent', 'tokens', 'helper-agent']),
        );
        expect(result, isA<MambaSuccessResult>());
        expect((result as MambaSuccessResult).output, contains('kind: agent'));
      });
    });

    group('context tokens', () {
      test('tokenizes an explicit context path', () async {
        write('$project/AGENTS.md', 'Project rules.\n');
        final result = await exec(
          scoped(<String>['context', 'tokens', '$project/AGENTS.md']),
        );
        expect(result, isA<MambaSuccessResult>());
        expect(
          (result as MambaSuccessResult).output,
          contains('kind: context'),
        );
      });

      test('rejects --show-metadata and --as-path', () async {
        write('$project/AGENTS.md', 'Project rules.\n');
        for (final flag in ['--show-metadata', '--as-path']) {
          final result = await exec(
            scoped(<String>['context', 'tokens', '$project/AGENTS.md', flag]),
          );
          expect(result, isA<MambaFailureResult>());
          expect((result as MambaFailureResult).message, contains(flag));
        }
      });

      test('rejects discovery filters with an explicit path', () async {
        write('$project/AGENTS.md', 'Project rules.\n');
        final result = await exec(
          scoped(<String>[
            'context',
            'tokens',
            '$project/AGENTS.md',
            '--scope',
            'project',
          ]),
        );
        expect(result, isA<MambaFailureResult>());
        final failure = result as MambaFailureResult;
        expect(failure.exitCode, 1);
        expect(failure.message, contains('--scope'));
      });

      test('discovers context files by bounded project scan', () async {
        write('$project/AGENTS.md', 'Root rules.\n');
        write('$project/packages/app/CLAUDE.md', 'Nested rules.\n');
        write('$project/node_modules/dep/AGENTS.md', 'Ignored.\n');
        final seen = <String>[];
        final result = await exec(
          scoped(<String>['context', 'tokens']),
          hasTerminal: () => true,
          picker: (candidates) async {
            seen.addAll(candidates.map((candidate) => candidate.path));
            return candidates.first;
          },
        );
        expect(result, isA<MambaSuccessResult>());
        expect(
          seen.any((path) => path.endsWith('node_modules/dep/AGENTS.md')),
          isFalse,
        );
      });
    });

    group('command surface', () {
      test('the removed visualize group is gone', () async {
        final result = await exec(<String>['visualize', 'tokens', 'x']);
        expect(result, isA<MambaFailureResult>());
        expect((result as MambaFailureResult).message, contains('visualize'));
      });

      test('all four groups register tokens and view', () async {
        for (final group in ['skill', 'prompt', 'agent', 'context']) {
          for (final verb in ['tokens', 'view']) {
            final result = await exec(<String>[group, verb, '--help']);
            expect(
              result,
              isA<MambaSuccessResult>(),
              reason: '$group $verb --help',
            );
          }
        }
      });
    });
  });
}
