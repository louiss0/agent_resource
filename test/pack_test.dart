import 'dart:convert';

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/src/services/pack_lifecycle_service.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:test/test.dart';

import 'pack_action_test.dart' show RecordingPackService;

void main() {
  group('agent_resource', () {
    group('pack', () {
      test('help lists canonical actions without effects', () async {
        final service = RecordingPackService();
        final result = await createExecutor(packLifecycle: service)
            .fake()
            .execute(['pack', '--help']);
        expect(
          result,
          isA<MambaSuccessResult>().having(
            (v) => v.output,
            'output',
            allOf(
              contains('install'),
              contains('validate'),
              contains('source'),
            ),
          ),
        );
        expect(service.requests, isEmpty);
      });
      final declarationCases = [
        (
          name: 'remove requires --only',
          arguments: ['pack', 'remove', 'owner/repo'],
          token: '--only',
        ),
        (
          name: 'rollback requires --snapshot',
          arguments: ['pack', 'rollback', 'owner/repo', '--only', 'reviewer'],
          token: '--snapshot',
        ),
        (
          name: 'source associate requires --only',
          arguments: ['pack', 'source', 'associate', 'owner/repo'],
          token: '--only',
        ),
        (
          name: 'source change requires --to',
          arguments: ['pack', 'source', 'change', 'owner/repo'],
          token: '--to',
        ),
        (
          name: 'validate does not register --yes',
          arguments: ['pack', 'validate', 'owner/repo', '--yes'],
          token: '--yes',
        ),
        (
          name: 'validate does not register mutation options',
          arguments: ['pack', 'validate', 'owner/repo', '--target', 'codex'],
          token: '--target',
        ),
        (
          name: 'method uses typed choices',
          arguments: ['pack', 'install', 'owner/repo', '--method', 'symlink'],
          token: '--method',
        ),
        (
          name: 'bump uses typed choices',
          arguments: ['pack', 'update', 'owner/repo', '--bump', 'majorish'],
          token: '--bump',
        ),
      ];
      for (final testCase in declarationCases) {
        test(testCase.name, () async {
          final service = RecordingPackService();
          final result = await createExecutor(packLifecycle: service)
              .fake()
              .execute(testCase.arguments);

          expect(
            result,
            isA<MambaFailureResult>()
                .having((value) => value.exitCode, 'exit code', isNonZero)
                .having(
                  (value) => value.message,
                  'message',
                  contains(testCase.token),
                )
                .having((value) => value.output, 'output', isNull)
                .having(
                  (value) => value.error.phase,
                  'phase',
                  MambaExecutionPhase.parse,
                ),
          );
          expect(service.requests, isEmpty);
        });
      }
      for (final operation in [
        'install',
        'update',
        'remove',
        'rollback',
        'cleanup',
        'validate',
      ]) {
        group(operation, () {
          test(
            'passes the selected type and preserves the item filter',
            () async {
              final service = RecordingPackService();
              await createExecutor(packLifecycle: service).fake().execute([
                'pack',
                operation,
                'owner/repo',
                '--type',
                'skill',
                '--only',
                'reviewer',
                if (operation == 'rollback') ...['--snapshot', 'snapshot-ref'],
                if (operation != 'validate') '--yes',
              ]);
              expect(service.requests.single.resourceTypes, [
                PackResourceType.skill,
              ]);
              expect(service.requests.single.only, ['reviewer']);
              expect(service.requests.single.includeNew, isFalse);
            },
          );
          if (operation != 'rollback') {
            test('rejects --only without a --type selection', () async {
              final service = RecordingPackService();
              final result = await createExecutor(packLifecycle: service)
                  .fake()
                  .execute([
                    'pack',
                    operation,
                    'owner/repo',
                    '--only',
                    'reviewer',
                    if (operation != 'validate') '--yes',
                  ]);
              expect(
                result,
                isA<MambaFailureResult>().having(
                  (value) => value.message,
                  'message',
                  contains('--only requires exactly one --type selection.'),
                ),
              );
              expect(service.requests, isEmpty);
            });
          }
        });
      }
      group('update', () {
        test('accepts explicit type and include-new', () async {
          final service = RecordingPackService();
          await createExecutor(packLifecycle: service).fake().execute([
            'pack',
            'update',
            'owner/repo',
            '--type',
            'agent',
            '--include-new',
          ]);
          expect(service.requests.single.resourceTypes, [
            PackResourceType.agent,
          ]);
          expect(service.requests.single.includeNew, isTrue);
        });
        test('rejects conflicting selections before effects', () async {
          final service = RecordingPackService();
          final result = await createExecutor(packLifecycle: service)
              .fake()
              .execute([
                'pack',
                'update',
                'owner/repo',
                '--include-new',
                '--skip-new',
              ]);
          expect(
            result,
            isA<MambaFailureResult>().having(
              (v) => v.message,
              'message',
              contains('--include-new'),
            ),
          );
          expect(service.requests, isEmpty);
        });
        test('rejects invalid type before effects', () async {
          final service = RecordingPackService();
          final result = await createExecutor(packLifecycle: service)
              .fake()
              .execute(['pack', 'update', 'owner/repo', '--type', 'other']);
          expect(result, isA<MambaFailureResult>());
          expect(service.requests, isEmpty);
        });
      });
      group('install', () {
        test(
          'routes the prompt kind of an explicit Prompt selection',
          () async {
            final service = RecordingPackService();
            await createExecutor(packLifecycle: service).fake().execute([
              'pack',
              'install',
              'owner/repo',
              '--type',
              'prompt',
              '--only',
              'reviewer',
              '--yes',
            ]);
            expect(service.requests.single.resourceTypes, [
              PackResourceType.prompt,
            ]);
            expect(service.requests.single.only, ['reviewer']);
          },
        );
      });
      group('discover', () {
        test('reports the discovered candidates without effects', () async {
          final service = RecordingPackService();
          final result = await createExecutor(packLifecycle: service)
              .fake()
              .execute([
                'pack',
                'discover',
                'owner/repo',
                '--type',
                'prompt',
                '--target',
                'pi',
              ]);
          expect(result, isA<MambaSuccessResult>());
          expect(service.requests, isEmpty);
          expect(service.discoveries.single.pack, 'owner/repo');
          expect(service.discoveries.single.types, [PackResourceType.prompt]);
          expect(service.discoveries.single.target, 'pi');
        });
        test('reports the JSON envelope of the discovery', () async {
          final service = RecordingPackService();
          final result = await createExecutor(packLifecycle: service)
              .fake()
              .execute(['pack', 'discover', 'owner/repo', '--format', 'json']);
          final output = (result as MambaSuccessResult).output;
          final document = jsonDecode(output!) as Map;
          expect(document['operation'], 'pack.discover');
          expect(document['outcome'], 'discovered');
          expect(document['candidates'], isEmpty);
        });
        test('rejects an invalid type before effects', () async {
          final service = RecordingPackService();
          final result = await createExecutor(packLifecycle: service)
              .fake()
              .execute(['pack', 'discover', 'owner/repo', '--type', 'other']);
          expect(result, isA<MambaFailureResult>());
          expect(service.discoveries, isEmpty);
        });
        test('selects Plugins only for an explicit --type plugin', () async {
          final service = RecordingPackService();
          final executor = createExecutor(packLifecycle: service).fake();
          final typed = await executor.execute([
            'pack',
            'discover',
            'owner/repo',
            '--type',
            'plugin',
          ]);
          final untyped = await executor.execute([
            'pack',
            'discover',
            'owner/repo',
          ]);
          expect(typed, isA<MambaSuccessResult>());
          expect(untyped, isA<MambaSuccessResult>());
          expect(service.requests, isEmpty);
          expect(service.discoveries.map((request) => request.types), [
            [PackResourceType.plugin],
            isEmpty,
          ]);
        });
        test('pack install --type plugin maps repeatable targets and the '
            'activation approval flags', () async {
          final service = RecordingPackService();
          final result = await createExecutor(packLifecycle: service)
              .fake()
              .execute([
                'pack',
                'install',
                'owner/repo',
                '--type',
                'plugin',
                '--only',
                'review-kit',
                '--target',
                'codex',
                '--target',
                'claude',
                '--client-install',
                '--ack-clients-stopped',
                '--ack-shared-activation',
                '--allow-incompatible-targets',
                '--reviewed-plan',
                'plan_v1_abc',
                '--yes',
              ]);
          expect(result, isA<MambaSuccessResult>());
          final request = service.requests.single;
          expect(request.resourceTypes, [PackResourceType.plugin]);
          expect(request.only, ['review-kit']);
          expect(request.targets, ['codex', 'claude']);
          expect(request.clientInstall, isTrue);
          expect(request.ackClientsStopped, isTrue);
          expect(request.ackSharedActivation, isTrue);
          expect(request.allowIncompatibleTargets, isTrue);
          expect(request.reviewedPlan, 'plan_v1_abc');
          expect(request.yes, isTrue);
          expect(request.pluginReview, isNotNull);
        });
        test(
          'pack install --type plugin defaults every approval to off',
          () async {
            final service = RecordingPackService();
            await createExecutor(packLifecycle: service).fake().execute([
              'pack',
              'install',
              'owner/repo',
              '--type',
              'plugin',
              '--only',
              'review-kit',
              '--target',
              'antigravity',
              '--dry-run',
            ]);
            final request = service.requests.single;
            expect(request.targets, ['antigravity']);
            expect(request.clientInstall, isFalse);
            expect(request.ackClientsStopped, isFalse);
            expect(request.ackSharedActivation, isFalse);
            expect(request.allowIncompatibleTargets, isFalse);
            expect(request.reviewedPlan, isNull);
            expect(request.dryRun, isTrue);
          },
        );
        test('other --target uses keep a single harness', () async {
          final service = RecordingPackService();
          final single = await createExecutor(packLifecycle: service)
              .fake()
              .execute([
                'pack',
                'install',
                'owner/repo',
                '--target',
                'claude',
                '--yes',
              ]);
          expect(single, isA<MambaSuccessResult>());
          expect(service.requests.single.target, 'claude');
          expect(service.requests.single.targets, isEmpty);
          final repeated = await createExecutor(packLifecycle: service)
              .fake()
              .execute([
                'pack',
                'install',
                'owner/repo',
                '--target',
                'claude',
                '--target',
                'codex',
                '--yes',
              ]);
          expect(
            repeated,
            isA<MambaFailureResult>().having(
              (value) => value.message,
              'message',
              contains('repeat it only with --type plugin'),
            ),
          );
          expect(service.requests, hasLength(1));
        });
        for (final flag in const [
          '--client-install',
          '--ack-clients-stopped',
          '--ack-shared-activation',
          '--allow-incompatible-targets',
        ]) {
          test('pack install refuses Plugin-only $flag without --type '
              'plugin', () async {
            final service = RecordingPackService();
            final result = await createExecutor(packLifecycle: service)
                .fake()
                .execute(['pack', 'install', 'owner/repo', flag, '--yes']);
            expect(
              result,
              isA<MambaFailureResult>().having(
                (value) => value.message,
                'message',
                allOf(contains(flag), contains('--type plugin')),
              ),
            );
            expect(service.requests, isEmpty);
          });
        }
        for (final type in const ['skill', 'agent', 'prompt']) {
          test('pack install --type $type refuses a --reviewed-plan it would '
              'never check', () async {
            final service = RecordingPackService();
            final result = await createExecutor(packLifecycle: service)
                .fake()
                .execute([
                  'pack',
                  'install',
                  'owner/repo',
                  '--type',
                  type,
                  '--reviewed-plan',
                  'plan_v1_stale',
                  '--yes',
                ]);
            expect(
              result,
              isA<MambaFailureResult>().having(
                (value) => value.message,
                'message',
                allOf(contains('--reviewed-plan'), contains('--type plugin')),
              ),
            );
            expect(service.requests, isEmpty);
          });
        }
        for (final option in const [
          ['--method', 'copy'],
          ['--include-new'],
          ['--save-policy'],
          ['--no-save'],
          ['--local-edits'],
          ['--keep-local', 'skills/a'],
          ['--replace-local', 'skills/a'],
          ['--approve-removal', 'skills/a'],
          ['--allow-folder', 'skills/a'],
          ['--approve-mcp-collision', 'server'],
        ]) {
          test('pack install --type plugin refuses ${option.first}', () async {
            final service = RecordingPackService();
            final result = await createExecutor(packLifecycle: service)
                .fake()
                .execute([
                  'pack',
                  'install',
                  'owner/repo',
                  '--type',
                  'plugin',
                  '--only',
                  'review-kit',
                  '--target',
                  'codex',
                  ...option,
                  '--yes',
                ]);
            expect(
              result,
              isA<MambaFailureResult>().having(
                (value) => value.message,
                'message',
                allOf(contains(option.first), contains('--type plugin')),
              ),
            );
            expect(service.requests, isEmpty);
          });
        }
        test('pack install --type plugin refuses --harness', () async {
          final service = RecordingPackService();
          final result = await createExecutor(packLifecycle: service)
              .fake()
              .execute([
                'pack',
                'install',
                'owner/repo',
                '--type',
                'plugin',
                '--only',
                'review-kit',
                '--harness',
                'codex',
                '--yes',
              ]);
          expect(result, isA<MambaFailureResult>());
          expect(service.requests, isEmpty);
        });
        test('activation flags exist only on pack install', () async {
          final service = RecordingPackService();
          final result = await createExecutor(packLifecycle: service)
              .fake()
              .execute([
                'pack',
                'update',
                'owner/repo',
                '--client-install',
                '--yes',
              ]);
          expect(result, isA<MambaFailureResult>());
          expect(service.requests, isEmpty);
        });
      });
      group('source', () {
        for (final operation in ['associate', 'change']) {
          group(operation, () {
            test('passes selected kinds', () async {
              final service = RecordingPackService();
              await createExecutor(packLifecycle: service).fake().execute([
                'pack',
                'source',
                operation,
                'owner/repo',
                if (operation == 'associate') ...['--only', 'reviewer'],
                if (operation == 'change') ...['--to', 'owner/other'],
                '--type',
                'skill',
                if (operation != 'associate') ...['--type', 'agent'],
              ]);
              expect(
                service.requests.single.resourceTypes,
                operation == 'associate'
                    ? [PackResourceType.skill]
                    : [PackResourceType.skill, PackResourceType.agent],
              );
            });
          });
        }
      });
      group('MCP opt-in (story 33)', () {
        test('excludes MCP from the default resource types', () async {
          final service = RecordingPackService();
          await createExecutor(packLifecycle: service)
              .fake()
              .execute(['pack', 'install', 'owner/repo', '--yes']);
          expect(service.requests.single.resourceTypes, [
            PackResourceType.skill,
            PackResourceType.agent,
          ]);
          expect(
            service.requests.single.resourceTypes,
            isNot(contains(PackResourceType.mcp)),
          );
        });

        test('selects MCP through an explicit --type mcp', () async {
          final service = RecordingPackService();
          final result = await createExecutor(packLifecycle: service)
              .fake()
              .execute([
                'pack',
                'install',
                'owner/repo',
                '--type',
                'mcp',
                '--yes',
              ]);
          expect(result, isA<MambaSuccessResult>());
          expect(service.requests.single.resourceTypes, [PackResourceType.mcp]);
        });

        test('selects MCP for pack validate and update', () async {
          for (final operation in ['validate', 'update']) {
            final service = RecordingPackService();
            await createExecutor(packLifecycle: service).fake().execute([
              'pack',
              operation,
              'owner/repo',
              '--type',
              'mcp',
              if (operation == 'update') '--yes',
            ]);
            expect(service.requests.single.resourceTypes, [
              PackResourceType.mcp,
            ]);
          }
        });

        test('selects MCP for pack discover --type mcp', () async {
          final service = RecordingPackService();
          final result = await createExecutor(packLifecycle: service)
              .fake()
              .execute(['pack', 'discover', 'owner/repo', '--type', 'mcp']);
          expect(result, isA<MambaSuccessResult>());
          expect(service.requests, isEmpty);
          expect(service.discoveries.single.types, [PackResourceType.mcp]);
        });
      });

      group('lifecycle', () {
        late fslib.FileSystem fs;
        late fslib.Directory sandbox;
        late fslib.Directory project;
        late fslib.Directory home;
        late fslib.File skillFile;
        late fslib.File agentFile;

        setUp(() {
          fs = MemoryFileSystem(style: FileSystemStyle.posix);
          sandbox = fs.directory('/pack-command-test')..createSync();
          fs.currentDirectory = sandbox;
          project = fs.directory(fs.path.join(sandbox.path, 'project'))
            ..createSync(recursive: true);
          home = fs.directory(fs.path.join(sandbox.path, 'home'))
            ..createSync(recursive: true);
          fs.file(fs.path.join(sandbox.path, 'source', 'agent-resources.toml'))
            ..createSync(recursive: true)
            ..writeAsStringSync('''
schema_version = 1
[[catalog.skills]]
path = "skills/reviewer"
[[catalog.agents]]
path = "agents/writer.md"
profile = "claude"
''');
          skillFile =
              fs.file(
                  fs.path.join(
                    sandbox.path,
                    'source',
                    'skills',
                    'reviewer',
                    'SKILL.md',
                  ),
                )
                ..createSync(recursive: true)
                ..writeAsStringSync('''
---
name: reviewer
description: Reviews code.
---
# Reviewer
''');
          agentFile =
              fs.file(
                  fs.path.join(sandbox.path, 'source', 'agents', 'writer.md'),
                )
                ..createSync(recursive: true)
                ..writeAsStringSync('''
---
name: writer
description: Writes code.
---
Write changes.
''');
          fs
              .file(fs.path.join(project.path, 'agent-resources.toml'))
              .writeAsStringSync('''
schema_version = 1
[cli.install]
targets = ["codex"]
skill_method = "copy"
[packs."local/demo".source]
kind = "local"
path = "../source"
[packs."local/demo".update]
track = { kind = "local" }
''');
        });

        tearDown(() {
          if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
        });

        bool projectFileExists(String relative) => fs
            .file(fs.path.joinAll([project.path, ...relative.split('/')]))
            .existsSync();

        bool projectDirectoryExists(String relative) => fs
            .directory(fs.path.joinAll([project.path, ...relative.split('/')]))
            .existsSync();

        List<String> invocation(String operation) => [
          'pack',
          operation,
          'local/demo',
          '--scope',
          'project',
          '--cwd',
          '${project.path}${fs.path.separator}',
          '--project-root',
          '${project.path}${fs.path.separator}',
          '--home',
          '${home.path}${fs.path.separator}',
          '--format',
          'json',
          '--yes',
        ];

        Future<Map<String, Object?>> runSuccessfully(
          List<String> arguments,
        ) async {
          final result = await createExecutor(fileSystem: fs)
              .fake()
              .execute(arguments);
          expect(
            result,
            isA<MambaSuccessResult>().having(
              (value) => value.exitCode,
              'exit code',
              0,
            ),
            reason: result is MambaFailureResult
                ? '${result.message}\n$arguments'
                : null,
          );
          return jsonDecode((result as MambaSuccessResult).output!)
              as Map<String, Object?>;
        }

        test('installs both resource types through the real service', () async {
          final envelope = await runSuccessfully(invocation('install'));

          expect(envelope['operation'], 'pack.install');
          expect(envelope['outcome'], 'completed');
          final resources = envelope['resources']! as List<Object?>;
          expect(
            resources.map((value) => (value! as Map<String, Object?>)['type']),
            containsAll(['skill', 'agent']),
          );
          expect(projectFileExists('.agents/skills/reviewer/SKILL.md'), isTrue);
          expect(projectFileExists('.claude/agents/writer.md'), isTrue);
        });

        test('installs only Agents when explicitly selected', () async {
          final envelope = await runSuccessfully([
            ...invocation('install'),
            '--type',
            'agent',
          ]);

          final resources = envelope['resources']! as List<Object?>;
          expect(resources, hasLength(1));
          expect((resources.single! as Map<String, Object?>)['type'], 'agent');
          expect(skillFile.existsSync(), isTrue);
          expect(projectDirectoryExists('.agents/skills'), isFalse);
          expect(projectFileExists('.claude/agents/writer.md'), isTrue);
        });

        test('routes a native name to its declared type', () async {
          final envelope = await runSuccessfully([
            ...invocation('install'),
            '--type',
            'agent',
            '--only',
            'writer',
          ]);

          final resources = envelope['resources']! as List<Object?>;
          expect(resources, hasLength(1));
          expect((resources.single! as Map<String, Object?>)['name'], 'writer');
          expect(projectDirectoryExists('.agents/skills'), isFalse);
          expect(projectFileExists('.claude/agents/writer.md'), isTrue);
        });

        test('refuses unknown invocation controls without an ordinary Skill fallback', () async {
          final unknown = fs.directory(
            fs.path.join(sandbox.path, 'source', 'skills', 'unknown'),
          )..createSync(recursive: true);
          fs.file(fs.path.join(unknown.path, 'SKILL.md')).writeAsStringSync('''
---
name: unknown
description: A malformed invocation control.
---
# Unknown
''');
          final agents = fs.directory(fs.path.join(unknown.path, 'agents'))
            ..createSync(recursive: true);
          fs.file(fs.path.join(agents.path, 'openai.yaml')).writeAsStringSync(
            '''
interface:
  display_name: Demo
unsupported_field: value
''',
          );
          fs
              .file(
                fs.path.join(sandbox.path, 'source', 'agent-resources.toml'),
              )
              .writeAsStringSync('''
schema_version = 1
[[catalog.skills]]
path = "skills/reviewer"
[[catalog.skills]]
path = "skills/unknown"
[[catalog.agents]]
path = "agents/writer.md"
profile = "claude"
''');

          final result = await createExecutor(fileSystem: fs).fake().execute([
            ...invocation('install'),
            '--type',
            'skill',
            '--only',
            'unknown',
            '--target',
            'codex',
          ]);

          expect(
            result,
            isA<MambaFailureResult>().having(
              (value) => value.message,
              'message',
              contains('unknown invocation controls'),
            ),
          );
          expect(projectFileExists('.agents/skills/unknown/SKILL.md'), isFalse);
        });

        test('removes selected names once per declared type', () async {
          await runSuccessfully(invocation('install'));

          final skillsEnvelope = await runSuccessfully([
            ...invocation('remove'),
            '--type',
            'skill',
            '--only',
            'reviewer',
          ]);
          final agentsEnvelope = await runSuccessfully([
            ...invocation('remove'),
            '--type',
            'agent',
            '--only',
            'writer',
          ]);

          expect(skillsEnvelope['operation'], 'pack.remove');
          expect(agentsEnvelope['operation'], 'pack.remove');
          expect(
            projectFileExists('.agents/skills/reviewer/SKILL.md'),
            isFalse,
          );
          expect(projectFileExists('.claude/agents/writer.md'), isFalse);
        });

        test('rejects an untyped selection across both types', () async {
          agentFile.writeAsStringSync('''
---
name: reviewer
description: Reviews code.
---
Review changes.
''');
          await runSuccessfully(invocation('install'));

          final result = await createExecutor(fileSystem: fs)
              .fake()
              .execute([...invocation('remove'), '--only', 'reviewer']);

          expect(
            result,
            isA<MambaFailureResult>().having(
              (value) => value.message,
              'message',
              contains('--only requires exactly one --type selection.'),
            ),
          );
          expect(projectFileExists('.agents/skills/reviewer/SKILL.md'), isTrue);
          expect(projectFileExists('.claude/agents/writer.md'), isTrue);
        });
      });
    });
  });
}
