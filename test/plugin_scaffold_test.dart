import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/src/lifecycle/management_documents.dart';
import 'package:agent_resource/src/services/plugin_publication_service.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/services/plugin_scaffold_service.dart';
import 'package:file/file.dart' show FileSystemEntityType;
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:test/test.dart';

import 'support/memory_no_replace_move.dart';

void main() {
  late MemoryFileSystem fs;
  late List<String> questions;
  late List<String> confirmations;
  late List<String?> answers;
  late List<bool> confirmAnswers;
  late List<String> reviews;
  late bool terminal;
  late MemoryNoReplaceMove move;
  late MambaExecutor<MambaExecutionResult> executor;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/sandbox/project').createSync(recursive: true);
    fs.currentDirectory = '/sandbox/project';
    questions = <String>[];
    confirmations = <String>[];
    answers = <String?>[];
    confirmAnswers = <bool>[];
    reviews = <String>[];
    terminal = true;
    move = MemoryNoReplaceMove(fs);
    executor = createExecutor(
      fileSystem: fs,
      pluginScaffold: PluginScaffoldService(
        fileSystem: fs,
        terminal: () => terminal,
        ask: (label) async {
          questions.add(label);
          return answers.isEmpty ? null : answers.removeAt(0);
        },
        confirm: (summary) async {
          confirmations.add(summary);
          return confirmAnswers.isEmpty ? false : confirmAnswers.removeAt(0);
        },
        presentReview: reviews.add,
        publication: PluginPublicationService(
          fileSystem: fs,
          io: LifecycleIO(fs: fs),
          move: move,
        ),
      ),
    ).fake();
  });

  MambaSuccessResult expectSuccess(MambaExecutionResult result) {
    expect(
      result,
      isA<MambaSuccessResult>().having(
        (value) => value.exitCode,
        'exit code',
        0,
      ),
      reason: result is MambaFailureResult ? result.message : null,
    );
    return result as MambaSuccessResult;
  }

  MambaFailureResult expectFailure(
    MambaExecutionResult result, {
    int? exitCode,
    String? message,
  }) {
    expect(result, isA<MambaFailureResult>());
    final failure = result as MambaFailureResult;
    if (exitCode != null) {
      expect(failure.exitCode, exitCode, reason: failure.message);
    } else {
      expect(failure.exitCode, isNonZero);
    }
    if (message != null) {
      expect(failure.message, contains(message));
    }
    return failure;
  }

  /// The stable plan identity reported by a successful text run.
  String? planIdOf(String output) =>
      RegExp(r'planId: (plugin-scaffold-[0-9a-f]{64})')
          .firstMatch(output)
          ?.group(1);

  /// Every filesystem entity path under the sandbox, for write detection.
  Map<String, String> snapshot() {
    final result = <String, String>{};
    for (final entity
        in fs
            .directory('/sandbox')
            .listSync(recursive: true, followLinks: false)) {
      result[entity.path] = fs.typeSync(entity.path).toString();
    }
    return result;
  }

  /// Answers the minimal fresh-authoring session: every optional section
  /// declined, and the publication offer declined so the run stays a
  /// reviewed plan.
  void scriptMinimalSession({bool publish = false}) {
    // Component decision plus every opt-in gate declined.
    answers.addAll(<String?>['fresh']);
    confirmAnswers.addAll(<bool>[false, false, false, publish]);
  }

  group('plugin scaffold', () {
    test('is registered under plugin and exposes the spec surface', () async {
      final group = expectSuccess(await executor.execute(['plugin', '--help']));
      expect(group.output, contains('scaffold'));

      final help = expectSuccess(
        await executor.execute(['plugin', 'scaffold', '--help']),
      );
      for (final token in [
        '--target',
        '--name',
        '--parent',
        '--plan-id',
        '--format',
        '--dry-run',
        '--apply',
        '--yes',
        '--show-content',
      ]) {
        expect(help.output, contains(token), reason: token);
      }
    });

    test('requires a usable terminal and writes nothing', () async {
      terminal = false;
      final before = snapshot();

      final result = await executor.execute(['plugin', 'scaffold']);

      expectFailure(result, exitCode: 4, message: 'terminal');
      expect(questions, isEmpty);
      expect(confirmations, isEmpty);
      expect(snapshot(), equals(before));
    });

    test(
      'rejects positional and request-file style input at parse time',
      () async {
        // There is no request-file input and no positional contract: a
        // request document path is an unexpected argument, never a plan.
        for (final args in <List<String>>[
          const <String>['request.json'],
          const <String>['/tmp/plugin-request.json'],
          const <String>['--request', 'request.json'],
        ]) {
          final result = await executor.execute([
            'plugin',
            'scaffold',
            ...args,
          ]);

          expect(
            result,
            isA<MambaFailureResult>()
                .having(
                  (value) => value.error.phase,
                  'phase',
                  MambaExecutionPhase.parse,
                )
                .having((value) => value.output, 'output', isNull),
            reason: args.join(' '),
          );
        }
        expect(questions, isEmpty);
        expect(confirmations, isEmpty);
      },
    );

    test('asks the required questions in spec order', () async {
      answers.addAll(<String?>['portable', 'demo-plugin', 'fresh']);
      confirmAnswers.addAll(<bool>[true, false, false, false]);

      final result = expectSuccess(
        await executor.execute(['plugin', 'scaffold']),
      );

      expect(result.output, contains('plugin scaffold: planned'));
      expect(result.output, contains('portable'));
      expect(result.output, contains('/sandbox/project/demo-plugin'));
      expect(planIdOf(result.output!), isNotNull);

      // Required questions: target, manifest name, component decision.
      // The parent directory is a confirmation offering the cwd default.
      expect(questions, hasLength(3));
      expect(questions[0], contains('portable'));
      expect(questions[0], contains('claude'));
      expect(questions[0], contains('antigravity'));
      expect(questions[1], contains('name'));
      expect(questions[2], contains('fresh'));
      expect(questions[2], contains('imports'));
      expect(questions[2], contains('both'));

      expect(confirmations, hasLength(5));
      expect(confirmations[0], contains('/sandbox/project'));
      expect(confirmations[1], contains('Skill'));
      expect(confirmations[2], contains('MCP'));
      expect(confirmations[3], contains('metadata'));
      // The final confirmation is the value-free publication review.
      expect(confirmations[4], contains('Publish'));
      expect(confirmations[4], contains(planIdOf(result.output!)!));
    });

    test('pre-answer flags skip their questions only', () async {
      answers.add('fresh');
      confirmAnswers.addAll(<bool>[false, false, false]);

      final result = expectSuccess(
        await executor.execute([
          'plugin',
          'scaffold',
          '--target',
          'portable',
          '--name',
          'demo-plugin',
          '--parent',
          '/sandbox/project',
        ]),
      );

      expect(result.output, contains('planned'));
      // Only the component decision remains a free-text question.
      expect(questions, hasLength(1));
      expect(questions.single, contains('fresh'));
      // The parent confirmation is skipped by --parent as well; the
      // remaining gates plus the publication review are confirmed.
      expect(confirmations, hasLength(4));
      expect(
        confirmations
            .take(3)
            .every((label) => !label.contains('/sandbox/project')),
        isTrue,
      );
      expect(confirmations.last, contains('Publish'));
      expect(confirmations.last, contains('/sandbox/project/demo-plugin'));
    });

    test(
      'rejects an invalid pre-answer name against the target rule',
      () async {
        // "demo.plugin" is valid portable but not antigravity kebab-case.
        final result = await executor.execute([
          'plugin',
          'scaffold',
          '--target',
          'antigravity',
          '--name',
          'demo.plugin',
        ]);

        final failure = expectFailure(result, exitCode: 2);
        expect(failure.message, contains('kebab-case'));
        expect(questions, isEmpty);
        expect(confirmations, isEmpty);
      },
    );

    test('rejects a typed name invalid for the selected target', () async {
      answers.addAll(<String?>['antigravity', 'demo.plugin']);

      final result = await executor.execute(['plugin', 'scaffold']);

      final failure = expectFailure(result, exitCode: 2);
      expect(failure.message, contains('kebab-case'));
      expect(questions, hasLength(2));
    });

    test('a blank answer cancels with status 7 at the first prompt', () async {
      answers.add(null);

      final result = await executor.execute(['plugin', 'scaffold']);

      expectFailure(result, exitCode: 7);
      expect(questions, hasLength(1));
    });

    test('a blank answer cancels with status 7 mid-flow', () async {
      answers.addAll(<String?>['portable', 'demo-plugin']);
      confirmAnswers.add(true); // accept the cwd parent default
      // The component-decision question then receives no answer.

      final result = await executor.execute(['plugin', 'scaffold']);

      expectFailure(result, exitCode: 7);
      expect(questions, hasLength(3));
      expect(confirmations, hasLength(1));
    });

    test('--dry-run prints the plan and reports no writes', () async {
      scriptMinimalSession();
      final before = snapshot();

      final result = expectSuccess(
        await executor.execute([
          'plugin',
          'scaffold',
          '--target',
          'portable',
          '--name',
          'demo-plugin',
          '--parent',
          '/sandbox/project',
          '--dry-run',
        ]),
      );

      expect(result.output, contains('plugin scaffold: planned'));
      expect(result.output, contains('dryRun: true'));
      expect(planIdOf(result.output!), isNotNull);
      expect(result.output, contains('plugin.json'));
      expect(result.output, contains('sha256'));
      // Planning writes nothing: the destination is never created.
      expect(snapshot(), equals(before));
      expect(
        fs.directory('/sandbox/project/demo-plugin').existsSync(),
        isFalse,
      );
    });

    test('plan identity is stable across identical runs', () async {
      List<String> args() => [
        'plugin',
        'scaffold',
        '--target',
        'portable',
        '--name',
        'demo-plugin',
        '--parent',
        '/sandbox/project',
      ];

      Future<String> run() async {
        scriptMinimalSession();
        final result = expectSuccess(await executor.execute(args()));
        return planIdOf(result.output!)!;
      }

      final first = await run();
      final second = await run();
      expect(second, equals(first));

      // A different authored name is a different plan.
      answers.add('fresh');
      confirmAnswers.addAll(<bool>[false, false, false]);
      final renamed = expectSuccess(
        await executor.execute([...args(), '--name', 'other-plugin']),
      );
      expect(planIdOf(renamed.output!), isNot(equals(first)));
    });

    test('--show-content includes the proposed manifest bytes', () async {
      scriptMinimalSession();

      final result = expectSuccess(
        await executor.execute([
          'plugin',
          'scaffold',
          '--target',
          'portable',
          '--name',
          'demo-plugin',
          '--parent',
          '/sandbox/project',
          '--show-content',
        ]),
      );

      expect(
        result.output,
        contains('https://agent-plugins.org/schemas/1.0.0/plugin.schema.json'),
      );
      expect(result.output, contains('"name": "demo-plugin"'));
    });

    test('conflicting and unpaired flags are refused', () async {
      // --apply and --dry-run cannot be supplied together.
      expectFailure(
        await executor.execute([
          'plugin',
          'scaffold',
          '--apply',
          '--dry-run',
          '--plan-id',
          'plugin-scaffold-abc',
        ]),
        message: 'conflicts',
      );

      // --apply and --plan-id are a pair: either alone is a usage error.
      expectFailure(
        await executor.execute(['plugin', 'scaffold', '--apply']),
        exitCode: 4,
      );
      expectFailure(
        await executor.execute([
          'plugin',
          'scaffold',
          '--plan-id',
          'plugin-scaffold-abc',
        ]),
        exitCode: 4,
      );
    });

    test('review then --apply --plan-id publishes the reviewed plan', () async {
      // First invocation: plan and review, publication declined.
      scriptMinimalSession();
      final planned = expectSuccess(
        await executor.execute([
          'plugin',
          'scaffold',
          '--target',
          'portable',
          '--name',
          'demo-plugin',
          '--parent',
          '/sandbox/project',
        ]),
      );
      final planId = planIdOf(planned.output!)!;
      expect(planned.output, contains('publication: declined'));

      // Later invocation: the same guided answers replan to the reviewed
      // identity; --yes skips only the final confirmation.
      questions.clear();
      confirmations.clear();
      reviews.clear();
      scriptMinimalSession();
      final applied = expectSuccess(
        await executor.execute([
          'plugin',
          'scaffold',
          '--target',
          'portable',
          '--name',
          'demo-plugin',
          '--parent',
          '/sandbox/project',
          '--apply',
          '--plan-id',
          planId,
          '--yes',
        ]),
      );

      expect(applied.output, contains('plugin scaffold: published'));
      expect(applied.output, contains('receiptId:'));
      expect(
        fs.file('/sandbox/project/demo-plugin/plugin.json').existsSync(),
        isTrue,
      );
      // --yes skipped the publication confirmation but still disclosed
      // the review; every content gate ran.
      expect(confirmations, hasLength(3));
      expect(
        confirmations.every((label) => !label.contains('Publish')),
        isTrue,
      );
      expect(reviews, hasLength(1));
      expect(reviews.single, contains('Publish the reviewed plugin package?'));
      expect(reviews.single, contains(planId));
    });

    test('a stale --plan-id is refused with the current identity', () async {
      scriptMinimalSession();
      final planned = expectSuccess(
        await executor.execute([
          'plugin',
          'scaffold',
          '--target',
          'portable',
          '--name',
          'demo-plugin',
          '--parent',
          '/sandbox/project',
        ]),
      );
      final planId = planIdOf(planned.output!)!;

      questions.clear();
      confirmations.clear();
      scriptMinimalSession();
      final applied = await executor.execute([
        'plugin',
        'scaffold',
        '--target',
        'portable',
        '--name',
        'demo-plugin',
        '--parent',
        '/sandbox/project',
        '--apply',
        '--plan-id',
        'plugin-scaffold-${'0' * 64}',
        '--yes',
      ]);

      final failure = expectFailure(applied, exitCode: 4);
      expect(failure.message, contains('stale'));
      expect(failure.message, contains(planId));
    });

    test('confirming the review publishes the package', () async {
      scriptMinimalSession(publish: true);

      final result = expectSuccess(
        await executor.execute([
          'plugin',
          'scaffold',
          '--target',
          'portable',
          '--name',
          'demo-plugin',
          '--parent',
          '/sandbox/project',
        ]),
      );

      expect(result.output, contains('plugin scaffold: published'));
      expect(result.output, contains('receiptId:'));
      expect(
        fs.file('/sandbox/project/demo-plugin/plugin.json').existsSync(),
        isTrue,
      );
    });

    test('publishes the exact minimal tree for every target', () async {
      // Golden-tree evidence at the CLI surface: a name-only scaffold
      // publishes exactly one manifest file per target — the canonical
      // schema, the kebab name, and nothing else.
      const expected = <PluginTarget, ({String manifest, String body})>{
        PluginTarget.portable: (
          manifest: 'plugin.json',
          body:
              '{\n'
              '  "\$schema": "https://agent-plugins.org/schemas/1.0.0/'
              'plugin.schema.json",\n'
              '  "name": "demo-plugin"\n'
              '}\n',
        ),
        PluginTarget.claude: (
          manifest: '.claude-plugin/plugin.json',
          body:
              '{\n'
              '  "\$schema": "https://json.schemastore.org/'
              'claude-code-plugin-manifest.json",\n'
              '  "name": "demo-plugin"\n'
              '}\n',
        ),
        PluginTarget.antigravity: (
          manifest: 'plugin.json',
          body:
              '{\n'
              '  "\$schema": "https://antigravity.google/schemas/v1/'
              'plugin.json",\n'
              '  "name": "demo-plugin"\n'
              '}\n',
        ),
      };
      for (final target in PluginTarget.values) {
        final parent = '/sandbox/project/pkg-${target.name}';
        fs.directory(parent).createSync(recursive: true);
        questions.clear();
        confirmations.clear();
        answers.clear();
        confirmAnswers.clear();
        scriptMinimalSession(publish: true);

        final result = expectSuccess(
          await executor.execute([
            'plugin',
            'scaffold',
            '--target',
            target.name,
            '--name',
            'demo-plugin',
            '--parent',
            parent,
          ]),
        );

        expect(
          result.output,
          contains('plugin scaffold: published'),
          reason: target.name,
        );
        final root = '$parent/demo-plugin';
        final files = <String>[
          for (final entity
              in fs
                  .directory(root)
                  .listSync(recursive: true, followLinks: false))
            if (fs.typeSync(entity.path, followLinks: false) ==
                FileSystemEntityType.file)
              fs.path.relative(entity.path, from: root),
        ]..sort();
        expect(files, <String>[
          expected[target]!.manifest,
        ], reason: target.name);
        expect(
          fs.file('$root/${expected[target]!.manifest}').readAsStringSync(),
          expected[target]!.body,
          reason: target.name,
        );
      }
    });

    test('--yes on a plan run confirms publication and publishes', () async {
      scriptMinimalSession();

      final result = expectSuccess(
        await executor.execute([
          'plugin',
          'scaffold',
          '--target',
          'portable',
          '--name',
          'demo-plugin',
          '--parent',
          '/sandbox/project',
          '--yes',
        ]),
      );

      // --yes skipped the review confirmation but the review itself was
      // still disclosed before publication.
      expect(result.output, contains('plugin scaffold: published'));
      expect(
        confirmations.every((label) => !label.contains('Publish')),
        isTrue,
      );
      expect(reviews, hasLength(1));
      expect(reviews.single, contains('Publish the reviewed plugin package?'));
      expect(reviews.single, contains('plan: plugin-scaffold-'));
    });

    test('an uncertain placement is a recovery-required failure', () async {
      move.behavior = MemoryMoveBehavior.moveThenThrow;
      scriptMinimalSession(publish: true);

      final result = await executor.execute([
        'plugin',
        'scaffold',
        '--target',
        'portable',
        '--name',
        'demo-plugin',
        '--parent',
        '/sandbox/project',
      ]);

      final failure = expectFailure(result, exitCode: 1);
      expect(failure.message, contains('recovery-required'));
      expect(failure.message, contains('uncertain'));
      // The placed tree is preserved for reviewed recovery and no
      // success is claimed.
      expect(
        fs.file('/sandbox/project/demo-plugin/plugin.json').existsSync(),
        isTrue,
      );
    });

    test('--format json conflicts with the interactive flow', () async {
      expectFailure(
        await executor.execute(['plugin', 'scaffold', '--format', 'json']),
        exitCode: 4,
        message: 'json',
      );
      expect(questions, isEmpty);
    });

    test('--yes never answers a content question', () async {
      // No scripted answers: --yes must not satisfy the component decision.
      final result = await executor.execute([
        'plugin',
        'scaffold',
        '--target',
        'portable',
        '--name',
        'demo-plugin',
        '--parent',
        '/sandbox/project',
        '--yes',
      ]);

      expectFailure(result, exitCode: 7);
      expect(questions, isNotEmpty);
    });

    test('planning writes nothing anywhere', () async {
      scriptMinimalSession();
      final before = snapshot();

      expectSuccess(
        await executor.execute([
          'plugin',
          'scaffold',
          '--target',
          'portable',
          '--name',
          'demo-plugin',
          '--parent',
          '/sandbox/project',
        ]),
      );

      expect(snapshot(), equals(before));
    });

    test('collects a fresh Skill, an MCP server and metadata', () async {
      answers.addAll(<String?>[
        'antigravity',
        'demo-plugin',
        'fresh',
        // Skill name, SKILL.md, extra file path, extra file content.
        'reviewer',
        '# Reviewer skill',
        'references/api.md',
        '# API',
        // MCP server name, transport, command, args.
        'local-tools',
        'stdio',
        'node',
        'server.js, --verbose',
        // env name, env value.
        'API_TOKEN',
        's3cr3t-value',
        // version, description, author name, author email, keywords.
        '1.0.0',
        'A demo plugin.',
        'Ada Lovelace',
        'ada@example.com',
        'demo, tools',
      ]);
      confirmAnswers.addAll(<bool>[
        true, // use the cwd parent default
        true, // add a Skill
        true, // add a file to the Skill
        false, // no more files
        false, // no more Skills
        true, // add an MCP server
        true, // add arguments
        true, // set environment variables
        false, // no more env vars
        false, // no working directory
        false, // no more MCP servers
        true, // add optional metadata
        true, // set version
        true, // set description
        true, // set author
        true, // set author email
        false, // no author URL
        false, // no homepage
        false, // no repository
        false, // no license
        true, // set keywords
      ]);

      final result = expectSuccess(
        await executor.execute(['plugin', 'scaffold', '--show-content']),
      );

      expect(result.output, contains('plugin scaffold: planned'));
      expect(result.output, contains('antigravity'));
      expect(result.output, contains('mcp_config.json'));
      expect(result.output, contains('skills/reviewer/SKILL.md'));
      expect(result.output, contains('skills/reviewer/references/api.md'));
      // The emitted manifest carries the authored metadata.
      expect(result.output, contains('"version": "1.0.0"'));
      expect(result.output, contains('"name": "demo-plugin"'));
      // Environment values are never disclosed, even with --show-content.
      expect(result.output, isNot(contains('s3cr3t-value')));
      expect(result.output, contains('redacted'));
    });

    test(
      'rejects a Skill file path below the mandatory SKILL.md file',
      () async {
        answers.addAll(<String?>[
          'portable',
          'demo-plugin',
          'fresh',
          // Skill name, SKILL.md, then a path beneath the SKILL.md file.
          'reviewer',
          '# Reviewer skill',
          'SKILL.md/extra.md',
        ]);
        confirmAnswers.addAll(<bool>[
          true, // use the cwd parent default
          true, // add a Skill
          true, // add a file to the Skill
        ]);

        final result = await executor.execute(['plugin', 'scaffold']);

        final failure = expectFailure(result, exitCode: 2);
        expect(failure.message, contains('conflicts'));
        expect(failure.message, contains('SKILL.md'));
      },
    );

    test('rejects a Skill file path above a declared file', () async {
      answers.addAll(<String?>[
        'portable',
        'demo-plugin',
        'fresh',
        // Skill name, SKILL.md, a nested file, then its parent as a file.
        'reviewer',
        '# Reviewer skill',
        'references/guide.md',
        '# Guide',
        'references',
      ]);
      confirmAnswers.addAll(<bool>[
        true, // use the cwd parent default
        true, // add a Skill
        true, // add a file to the Skill
        true, // add another file to the Skill
      ]);

      final result = await executor.execute(['plugin', 'scaffold']);

      final failure = expectFailure(result, exitCode: 2);
      expect(failure.message, contains('conflicts'));
      expect(failure.message, contains('references/guide.md'));
    });

    test('imports and both run the local import flow', () async {
      // 'imports' with no admitted sources plans a manifest-only package;
      // 'both' layers declined fresh sections on top of the same flow.
      for (final decision in ['imports', 'both']) {
        questions.clear();
        confirmations.clear();
        answers.addAll(<String?>['portable', 'demo-plugin', decision]);
        confirmAnswers.addAll(
          decision == 'imports'
              ? <bool>[
                  true, // accept the cwd parent default
                  false, // no local import source
                  false, // no optional metadata
                ]
              : <bool>[
                  true, // accept the cwd parent default
                  false, // no local import source
                  false, // no fresh Skill
                  false, // no fresh MCP server
                  false, // no optional metadata
                ],
        );

        final result = expectSuccess(
          await executor.execute(['plugin', 'scaffold']),
        );

        expect(result.output, contains('plugin scaffold: planned'));
      }
    });

    test('unsupported settings are explained as deferred', () async {
      scriptMinimalSession();

      final result = expectSuccess(
        await executor.execute([
          'plugin',
          'scaffold',
          '--target',
          'portable',
          '--name',
          'demo-plugin',
          '--parent',
          '/sandbox/project',
        ]),
      );

      expect(result.output, contains('deferred'));
      expect(result.output, contains('hooks'));
    });
  });
}
