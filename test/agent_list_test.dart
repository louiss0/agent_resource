import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/src/services/agent_lifecycle_service.dart';
import 'package:file/file.dart' as fs;
import 'package:file/local.dart';
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/compiled_cli_test_support.dart';
import 'support/process_fixture_lock.dart';
import 'support/process_test_support.dart';
import 'support/trusted_temp.dart';

late final String _entrypoint;
late final String _packageConfig;

typedef _Sandbox = ({
  fs.FileSystem fileSystem,
  fs.Directory root,
  fs.Directory project,
  fs.Directory work,
  fs.Directory home,
});

Future<T> _withMemorySandbox<T>(Future<T> Function(_Sandbox) body) async {
  final fileSystem = MemoryFileSystem(style: FileSystemStyle.posix);
  return _withSandbox(fileSystem.directory('/sandbox')..createSync(), body);
}

// Real links, permissions, handles, and child processes need a host filesystem.
Future<T> _withLocalSandbox<T>(Future<T> Function(_Sandbox) body) async {
  const fileSystem = LocalFileSystem();
  final root = fileSystem.directory(
    await createTrustedTempPath('agent-resource-list-'),
  );
  return _withSandbox(root, body);
}

Future<T> _withSandbox<T>(
  fs.Directory root,
  Future<T> Function(_Sandbox) body,
) async {
  final fileSystem = root.fileSystem;
  final sandbox = (
    fileSystem: fileSystem,
    root: root,
    project: fileSystem.directory(fileSystem.path.join(root.path, 'project')),
    work: fileSystem.directory(
      fileSystem.path.join(root.path, 'project', 'work'),
    ),
    home: fileSystem.directory(fileSystem.path.join(root.path, 'home')),
  );
  sandbox.project.createSync();
  sandbox.work.createSync();
  sandbox.home.createSync();
  try {
    return await body(sandbox);
  } finally {
    if (root.existsSync()) await root.delete(recursive: true);
  }
}

fs.File _write(fs.Directory sandbox, String relative, String content) {
  final file = sandbox.fileSystem.file(
    sandbox.fileSystem.path.join(sandbox.path, relative),
  );
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(content);
  return file;
}

bool _tryLink(Link link, String target, {bool directory = false}) {
  try {
    link.createSync(target);
    return true;
  } on FileSystemException {
    // Windows directory junctions have the same no-follow contract and do not
    // need the file-symlink privilege. Keep file-link skips explicit.
    if (directory && Platform.isWindows) {
      final result = Process.runSync('cmd', [
        '/c',
        'mklink',
        '/J',
        link.path,
        target,
      ]);
      return result.exitCode == 0;
    }
    return false;
  }
}

String _claude([String name = 'reviewer', String extra = '']) =>
    '---\nname: $name\ndescription: Reviews.\n$extra---\nPRIVATE-BODY\n';

String _codex([String name = 'reviewer']) =>
    'name = "$name"\ndescription = "Reviews."\n'
    'developer_instructions = "PRIVATE-CODEX-BODY"\n';

String _pi([String name = 'worker']) =>
    '---\nname: $name\ndescription: Works.\nmodel: kimi-coding/k3\n'
    'tools: read, grep, find, ls\n---\nPRIVATE-PI-BODY\n';

List<String> _projectArgs(_Sandbox sandbox) => [
  '--scan-dir',
  '${sandbox.work.path}${sandbox.fileSystem.path.separator}',
  '--project-root',
  '${sandbox.project.path}${sandbox.fileSystem.path.separator}',
];

Future<MambaExecutionResult> _execute(
  _Sandbox? sandbox,
  List<String> arguments,
) => createExecutor(
  agentLifecycle: sandbox == null
      ? null
      : AgentLifecycleService(fileSystem: sandbox.fileSystem),
).fake().execute(['agent', 'list', ...arguments]);

MambaSuccessResult _expectSuccess(MambaExecutionResult result) {
  expect(
    result,
    isA<MambaSuccessResult>()
        .having((value) => value.exitCode, 'exit code', 0)
        .having((value) => value.output, 'output', isNotNull),
    reason: result is MambaFailureResult ? result.message : null,
  );
  return result as MambaSuccessResult;
}

MambaFailureResult _expectFailure(
  MambaExecutionResult result, {
  required int exitCode,
  required Object message,
  MambaExecutionPhase phase = MambaExecutionPhase.run,
}) {
  expect(
    result,
    isA<MambaFailureResult>()
        .having((value) => value.exitCode, 'exit code', exitCode)
        .having((value) => value.message, 'message', isNotEmpty)
        .having((value) => value.output, 'output', isNull)
        .having((value) => value.error.phase, 'phase', phase)
        .having((value) => value.error.commandPath, 'command path', [
          'agent_resource',
          'agent',
          'list',
        ]),
  );
  final failure = result as MambaFailureResult;
  expect(failure.message, message);
  return failure;
}

Map<String, Object?> _report(MambaExecutionResult result) {
  final output = _expectSuccess(result).output!;
  final report = Map<String, Object?>.from(
    jsonDecode(output) as Map<Object?, Object?>,
  );
  // JSON success has no decorative prefix, suffix, or alternate formatting;
  // the report's complete encoded output is part of the command contract.
  expect(output, jsonEncode(report));
  return report;
}

Map<String, Object?> _data(Map<String, Object?> report) =>
    Map<String, Object?>.from(report['data']! as Map<Object?, Object?>);

List<Map<String, Object?>> _occurrences(Map<String, Object?> report) =>
    (_data(report)['occurrences']! as List<Object?>)
        .map(
          (value) => Map<String, Object?>.from(value as Map<Object?, Object?>),
        )
        .toList();

Map<String, Object?> _single(Map<String, Object?> report) {
  final occurrences = _occurrences(report);
  expect(occurrences, hasLength(1));
  return occurrences.single;
}

Map<String, Object?> _snapshot(fs.Directory root) {
  final fileSystem = root.fileSystem;
  final result = <String, Object?>{};
  for (final entity in root.listSync(recursive: true, followLinks: false)) {
    final relative = fileSystem.path.relative(entity.path, from: root.path);
    final type = fileSystem.typeSync(entity.path, followLinks: false);
    result[relative] = switch (type) {
      FileSystemEntityType.file => base64Encode(
        fileSystem.file(entity.path).readAsBytesSync(),
      ),
      FileSystemEntityType.directory => 'directory',
      FileSystemEntityType.link =>
        'link:${fileSystem.link(entity.path).targetSync()}',
      _ => 'other',
    };
  }
  return result;
}

Future<void> main() async {
  final projectRoot = _findProjectRoot();
  _packageConfig = p.join(
    projectRoot.path,
    '.dart_tool',
    'package_config.json',
  );
  _entrypoint = await compileTestCli(
    script: p.join(projectRoot.path, 'bin', 'agent_resource.dart'),
    packageConfig: _packageConfig,
  );

  group('agent_resource', () {
    test('root help keeps agent list under the agent group', () async {
      final output = _expectSuccess(
        await createExecutor().fake().execute(['--help']),
      ).output!;
      expect(output, contains('agent'));
      expect(output, isNot(contains('  list ')));
    });

    group('agent', () {
      group('list', () {
        test('help and parser behavior use the agent group', () async {
          final help = _expectSuccess(await _execute(null, ['--help'])).output!;
          for (final token in [
            '--scope',
            '--harness',
            '--project-root',
            '--read-root',
            'unmanaged',
          ]) {
            expect(help, contains(token), reason: token);
          }
          for (final testCase in [
            (arguments: ['unexpected'], diagnostic: 'unexpected'),
            (arguments: ['--scope', 'machine'], diagnostic: '--scope'),
            (arguments: ['--harness', 'other'], diagnostic: '--harness'),
            (arguments: ['--unknown'], diagnostic: 'unknown'),
            (
              arguments: ['--cwd', '/project/'],
              diagnostic: 'Unknown flag or option --cwd.',
            ),
            (
              arguments: ['--scan-dir', 'missing-separator'],
              diagnostic: 'Invalid path for --scan-dir.',
            ),
          ]) {
            _expectFailure(
              await _execute(null, testCase.arguments),
              exitCode: 1,
              message: contains(testCase.diagnostic),
              phase: MambaExecutionPhase.parse,
            );
          }
        });

        test('overlapping read roots are location-deduplicated', () async {
          await _withMemorySandbox((sandbox) async {
            _write(sandbox.project, '.claude/agents/a.md', _claude('same'));
            final args = [..._projectArgs(sandbox), '--format', 'json'];
            final original = _single(_report(await _execute(sandbox, args)));
            final report = _report(
              await _execute(sandbox, [
                ...args,
                '--read-root',
                '${sandbox.project.path}${sandbox.fileSystem.path.separator}',
                '--read-root',
                '${sandbox.project.path}${sandbox.fileSystem.path.separator}',
              ]),
            );
            expect(_single(report), original);
            expect(_data(report)['collisions'], isEmpty);
          });
        });

        test('filters and scope do not bypass explicit read-root validation', () async {
          await _withMemorySandbox((sandbox) async {
            for (final scope in ['project', 'user']) {
              _expectFailure(
                await _execute(sandbox, [
                  ..._projectArgs(sandbox),
                  '--harness',
                  'pi',
                  '--scope',
                  scope,
                  '--home',
                  '${sandbox.home.path}${sandbox.fileSystem.path.separator}',
                  '--read-root',
                  '${sandbox.fileSystem.path.join(sandbox.root.path, 'missing')}${sandbox.fileSystem.path.separator}',
                ]),
                exitCode: 1,
                message: contains('read root does not exist'),
              );
            }
          });
        });

        test(
          'global Codex agents settings are not role declarations',
          () async {
            await _withMemorySandbox((sandbox) async {
              _write(
                sandbox.project,
                '.codex/config.toml',
                '[agents]\nenabled = true\nmax_threads = 4\nmax_depth = 2\n'
                    '[agents.reviewer]\ndescription = "Reviews."\n',
              );
              final occurrence = _single(
                _report(
                  await _execute(sandbox, [
                    ..._projectArgs(sandbox),
                    '--format',
                    'json',
                  ]),
                ),
              );
              expect((occurrence['binding']! as Map)['roleKey'], 'reviewer');
            });
          },
        );

        test('automatic boundary search exhaustion is incomplete, not cwd fallback', () async {
          await _withMemorySandbox((sandbox) async {
            var current = sandbox.project;
            for (var i = 0; i < 64; i++) {
              current = sandbox.fileSystem.directory(
                sandbox.fileSystem.path.join(current.path, 'd'),
              );
            }
            current.createSync(recursive: true);
            _write(sandbox.project, '.git', 'gitdir: elsewhere');
            _expectFailure(
              await _execute(sandbox, [
                '--scan-dir',
                '${current.path}${sandbox.fileSystem.path.separator}',
                '--format',
                'json',
              ]),
              exitCode: 3,
              message: contains('64-step budget'),
            );
          });
        });

        test('coverage records actual ancestry and traversal depth', () async {
          await _withMemorySandbox((sandbox) async {
            _write(sandbox.project, '.claude/agents/a/b/deep.md', _claude());
            final coverage =
                _data(
                      _report(
                        await _execute(sandbox, [
                          ..._projectArgs(sandbox),
                          '--format',
                          'json',
                        ]),
                      ),
                    )['coverage']!
                    as Map;
            expect(coverage['ancestors'], 2);
            expect(coverage['depth'], 2);
          });
        });

        test('text includes every safe occurrence and coverage fact', () async {
          await _withMemorySandbox((sandbox) async {
            _write(
              sandbox.project,
              '.codex/config.toml',
              '[agents.reviewer]\ndescription = "Reviews."\nconfig_file = "roles/reviewer.toml"\n',
            );
            _write(
              sandbox.project,
              '.codex/roles/reviewer.toml',
              '# no private body\n',
            );
            final args = _projectArgs(sandbox);
            final report = _report(
              await _execute(sandbox, [...args, '--format', 'json']),
            );
            final text = _expectSuccess(await _execute(sandbox, args)).output!;
            // Every map key, scalar and null is represented in plain text.
            void check(Object? value) {
              if (value is Map) {
                for (final entry in value.entries) {
                  expect(text, contains('${entry.key}:'));
                  check(entry.value);
                }
              } else if (value is List) {
                for (final item in value) {
                  check(item);
                }
              } else {
                expect(text, contains('$value'));
              }
            }

            check(report['data']);
          });
        });

        test('intermediate native root and config links are refused', () async {
          for (final testCase in const [
            (harness: 'claude', root: '.claude', extension: 'md'),
            (harness: 'codex', root: '.codex', extension: 'toml'),
            (harness: 'pi', root: '.pi', extension: 'md'),
            (harness: 'antigravity', root: '.agents', extension: 'md'),
          ]) {
            await _withLocalSandbox((sandbox) async {
              final target = sandbox.fileSystem.directory(
                sandbox.fileSystem.path.join(sandbox.root.path, 'outside'),
              )..createSync();
              _write(target, 'agents/secret.${testCase.extension}', 'PRIVATE');
              final link = sandbox.fileSystem.link(
                sandbox.fileSystem.path.join(
                  sandbox.project.path,
                  testCase.root,
                ),
              );
              if (!_tryLink(link, target.path, directory: true)) {
                markTestSkipped('directory symlink creation is unavailable');
                return;
              }
              _expectFailure(
                await _execute(sandbox, [
                  ..._projectArgs(sandbox),
                  '--harness',
                  testCase.harness,
                  '--format',
                  'json',
                ]),
                exitCode: 4,
                message: contains('linked native'),
              );
            });
          }
        });

        for (final intermediate in [false, true]) {
          test(
            'bound ${intermediate ? 'intermediate' : 'file'} links are unsupported occurrences',
            () async {
              await _withLocalSandbox((sandbox) async {
                final target = _write(
                  sandbox.root,
                  'outside/secret.toml',
                  'PRIVATE-INVALID',
                );
                _write(
                  sandbox.project,
                  '.codex/config.toml',
                  '[agents.reviewer]\ndescription = "Reviews."\nconfig_file = "roles/reviewer.toml"\n',
                );
                final link = sandbox.fileSystem.link(
                  sandbox.fileSystem.path.join(
                    sandbox.project.path,
                    '.codex',
                    'roles',
                    intermediate ? '' : 'reviewer.toml',
                  ),
                );
                link.parent.createSync(recursive: true);
                if (!_tryLink(
                  link,
                  intermediate ? target.parent.path : target.path,
                  directory: intermediate,
                )) {
                  markTestSkipped('symlink creation is unavailable');
                  return;
                }
                final report = _report(
                  await _execute(sandbox, [
                    ..._projectArgs(sandbox),
                    '--harness',
                    'codex',
                    '--format',
                    'json',
                  ]),
                );
                final occurrence = _single(report);
                expect(occurrence['eligibility'], 'unsupported-link');
                expect(occurrence['form'], 'codex-config-bound-role');
                expect((occurrence['binding']! as Map)['roleKey'], 'reviewer');
                expect(
                  (occurrence['validation']! as Map)['status'],
                  'incomplete',
                );
                expect(jsonEncode(report), isNot(contains('PRIVATE-INVALID')));
              });
            },
          );
        }

        test('nested read-root overlap does not repeat traversal or metadata reads', () async {
          await _withMemorySandbox((sandbox) async {
            final nested = sandbox.fileSystem.directory(
              sandbox.fileSystem.path.join(
                sandbox.project.path,
                '.claude',
                'agents',
                'nested',
              ),
            );
            _write(nested, '.claude/agents/a.md', _claude());
            final args = [
              ..._projectArgs(sandbox),
              '--harness',
              'claude',
              '--format',
              'json',
            ];
            final original = _report(await _execute(sandbox, args));
            final repeated = _report(
              await _execute(sandbox, [
                ...args,
                '--read-root',
                '${nested.path}${sandbox.fileSystem.path.separator}',
              ]),
            );
            expect(_occurrences(repeated), _occurrences(original));
            final before = _data(original)['coverage']! as Map;
            final after = _data(repeated)['coverage']! as Map;
            for (final count in ['entries', 'directories', 'metadataBytes']) {
              expect(after[count], before[count], reason: count);
            }
          });
        });

        test(
          'same content at distinct locations and bound forms remains distinct',
          () async {
            await _withMemorySandbox((sandbox) async {
              _write(
                sandbox.project,
                '.claude/agents/a.md',
                _claude('duplicate'),
              );
              _write(
                sandbox.project,
                '.claude/agents/b.md',
                _claude('duplicate'),
              );
              _write(
                sandbox.project,
                '.codex/agents/a.toml',
                _codex('codex-duplicate'),
              );
              _write(
                sandbox.project,
                '.codex/config.toml',
                '[agents.reviewer]\nconfig_file = "agents/a.toml"\n',
              );
              final report = _report(
                await _execute(sandbox, [
                  ..._projectArgs(sandbox),
                  '--format',
                  'json',
                ]),
              );
              final occurrences = _occurrences(report);
              expect(occurrences, hasLength(4));
              expect(
                occurrences.map((v) => v['occurrenceId']).toSet(),
                hasLength(4),
              );
              expect(_data(report)['collisions'], hasLength(2));
            });
          },
        );

        test('all explicit directory overrides are validated before presentation filtering', () async {
          await _withMemorySandbox((sandbox) async {
            for (final option in [
              '--home',
              '--claude-config-dir',
              '--codex-home',
              '--pi-agent-dir',
              '--gemini-dir',
            ]) {
              _expectFailure(
                await _execute(sandbox, [
                  ..._projectArgs(sandbox),
                  '--harness',
                  'pi',
                  option,
                  '${sandbox.fileSystem.path.join(sandbox.root.path, 'missing')}${sandbox.fileSystem.path.separator}',
                ]),
                exitCode: 1,
                message: contains('does not exist'),
              );
            }
          });
        });

        test(
          'explicit linked native context is refused even when filtered out',
          () async {
            await _withLocalSandbox((sandbox) async {
              final target = sandbox.fileSystem.directory(
                sandbox.fileSystem.path.join(sandbox.root.path, 'target'),
              )..createSync();
              final linked = sandbox.fileSystem.link(
                sandbox.fileSystem.path.join(
                  sandbox.root.path,
                  'linked-config',
                ),
              );
              if (!_tryLink(linked, target.path, directory: true)) {
                markTestSkipped('directory links are unavailable');
                return;
              }
              _expectFailure(
                await _execute(sandbox, [
                  ..._projectArgs(sandbox),
                  '--harness',
                  'pi',
                  '--codex-home',
                  '${linked.path}${sandbox.fileSystem.path.separator}',
                ]),
                exitCode: 4,
                message: contains('linked native path'),
              );
            });
          },
        );

        test('empty project succeeds without consulting a home', () async {
          await _withMemorySandbox((sandbox) async {
            final report = _report(
              await _execute(sandbox, [
                ..._projectArgs(sandbox),
                '--format',
                'json',
              ]),
            );
            expect(report, {
              'schemaVersion': 1,
              'command': 'agent list',
              'outcome': 'inventoried',
              'data': anything,
              'diagnostics': anything,
            });
            final data = _data(report);
            expect(data.keys, {
              'scope',
              'verification',
              'occurrences',
              'collisions',
              'coverage',
            });
            expect(data['scope'], 'project');
            expect(data['occurrences'], isEmpty);
            final coverage = data['coverage']! as Map<Object?, Object?>;
            expect(coverage['status'], 'complete');
            expect(coverage['rootsAbsent'], greaterThan(0));
            expect(coverage['limits'], {
              'ancestors': 64,
              'depth': 16,
              'entries': 20000,
              'directories': 2000,
              'metadataBytes': 67108864,
            });
          });
        });

        test(
          'Claude and Codex project ancestors retain native identity',
          () async {
            await _withMemorySandbox((sandbox) async {
              _write(sandbox.project, '.git/keep', '');
              _write(
                sandbox.project,
                '.claude/agents/root.md',
                _claude('root'),
              );
              _write(
                sandbox.work,
                '.claude/agents/nested/near.md',
                _claude('near'),
              );
              _write(
                sandbox.project,
                '.codex/agents/root.toml',
                _codex('codex-root'),
              );
              _write(
                sandbox.work,
                '.codex/agents/near.toml',
                _codex('codex-near'),
              );
              final occurrences = _occurrences(
                _report(
                  await _execute(sandbox, [
                    ..._projectArgs(sandbox),
                    '--format',
                    'json',
                  ]),
                ),
              );
              expect(occurrences, hasLength(4));
              expect(occurrences.map((value) => value['form']).toSet(), {
                'claude-agent-file',
                'codex-agent-file',
              });
              expect(occurrences.map((value) => value['scope']).toSet(), {
                'project',
              });
              expect(occurrences.map((value) => value['management']).toSet(), {
                'unmanaged',
              });
              expect(
                occurrences.map((value) => value['modification']).toSet(),
                {'notVerified'},
              );
              for (final occurrence in occurrences) {
                expect(occurrence['occurrenceId'], hasLength(64));
                expect(occurrence['path'], isNot(contains('PRIVATE')));
                expect(jsonEncode(occurrence), isNot(contains('PRIVATE')));
              }
            });
          },
        );

        for (final markerType in ['file', 'directory']) {
          test('automatic project boundary uses a git $markerType', () async {
            await _withMemorySandbox((sandbox) async {
              if (markerType == 'file') {
                _write(sandbox.project, '.git', 'gitdir: elsewhere');
              } else {
                _write(sandbox.project, '.git/keep', '');
              }
              _write(
                sandbox.project,
                '.claude/agents/root.md',
                _claude('root'),
              );
              _write(
                sandbox.root,
                '.claude/agents/outside.md',
                _claude('outside'),
              );
              final occurrences = _occurrences(
                _report(
                  await _execute(sandbox, [
                    '--scan-dir',
                    '${sandbox.work.path}${sandbox.fileSystem.path.separator}',
                    '--format',
                    'json',
                  ]),
                ),
              );
              expect(occurrences, hasLength(1));
              expect(occurrences.single['path'], contains('root.md'));
            });
          });
        }

        test(
          'automatic project boundary falls back to cwd without git',
          () async {
            await _withMemorySandbox((sandbox) async {
              _write(
                sandbox.project,
                '.claude/agents/outside.md',
                _claude('outside'),
              );
              _write(sandbox.work, '.claude/agents/near.md', _claude('near'));
              final occurrences = _occurrences(
                _report(
                  await _execute(sandbox, [
                    '--scan-dir',
                    '${sandbox.work.path}${sandbox.fileSystem.path.separator}',
                    '--format',
                    'json',
                  ]),
                ),
              );
              expect(occurrences, hasLength(1));
              expect(occurrences.single['path'], contains('near.md'));
            });
          },
          timeout: const Timeout(Duration(seconds: 90)),
        );

        test(
          'Pi distinguishes native, shared, and deeper provider candidates',
          () async {
            await _withMemorySandbox((sandbox) async {
              _write(sandbox.project, '.pi/agents/direct.md', _pi('direct'));
              _write(sandbox.project, '.pi/agents/nested/deep.md', _pi('deep'));
              _write(
                sandbox.project,
                '.agents/agents/shared.md',
                _pi('shared'),
              );
              _write(
                sandbox.project,
                '.agents/agents/nested/deep-shared.md',
                _pi('deep-shared'),
              );
              final occurrences = _occurrences(
                _report(
                  await _execute(sandbox, [
                    ..._projectArgs(sandbox),
                    '--harness',
                    'pi',
                    '--format',
                    'json',
                  ]),
                ),
              );
              expect(occurrences, hasLength(4));
              expect(occurrences.map((value) => value['eligibility']).toSet(), {
                'native',
                'provider-specific',
              });
              final shared = occurrences.singleWhere(
                (value) =>
                    value['destination'] == 'shared' &&
                    value['eligibility'] == 'native',
              );
              expect(shared['path'], contains('.agents'));
              expect(
                occurrences.where(
                  (value) => value['form'] == 'pi-provider-specific-file',
                ),
                hasLength(2),
              );
            });
          },
        );

        test('user and all scopes honor explicit native context overrides', () async {
          await _withMemorySandbox((sandbox) async {
            _write(
              sandbox.root,
              'claude-config/agents/user.md',
              _claude('user-claude'),
            );
            _write(
              sandbox.root,
              'codex-home/agents/user.toml',
              _codex('user-codex'),
            );
            _write(sandbox.root, 'pi-home/agents/user.md', _pi('user-pi'));
            _write(
              sandbox.project,
              '.claude/agents/project.md',
              _claude('project'),
            );
            final args = [
              ..._projectArgs(sandbox),
              '--home',
              '${sandbox.home.path}${sandbox.fileSystem.path.separator}',
              '--claude-config-dir',
              '${sandbox.fileSystem.path.join(sandbox.root.path, 'claude-config')}${sandbox.fileSystem.path.separator}',
              '--codex-home',
              '${sandbox.fileSystem.path.join(sandbox.root.path, 'codex-home')}${sandbox.fileSystem.path.separator}',
              '--pi-agent-dir',
              '${sandbox.fileSystem.path.join(sandbox.root.path, 'pi-home')}${sandbox.fileSystem.path.separator}',
            ];
            final user = _occurrences(
              _report(
                await _execute(sandbox, [
                  ...args,
                  '--scope',
                  'user',
                  '--format',
                  'json',
                ]),
              ),
            );
            expect(user, hasLength(3));
            expect(user.map((value) => value['scope']).toSet(), {'user'});
            final all = _occurrences(
              _report(
                await _execute(sandbox, [
                  ...args,
                  '--scope',
                  'all',
                  '--format',
                  'json',
                ]),
              ),
            );
            expect(all, hasLength(4));
            expect(all.map((value) => value['scope']).toSet(), {
              'project',
              'user',
            });
            final filtered = _occurrences(
              _report(
                await _execute(sandbox, [
                  ...args,
                  '--scope',
                  'all',
                  '--harness',
                  'pi',
                  '--format',
                  'json',
                ]),
              ),
            );
            expect(filtered, hasLength(1));
            expect(filtered.single['harness'], 'pi');
          });
        });

        test(
          'missing user native roots are empty rather than errors',
          () async {
            await _withMemorySandbox((sandbox) async {
              final report = _report(
                await _execute(sandbox, [
                  ..._projectArgs(sandbox),
                  '--scope',
                  'user',
                  '--home',
                  '${sandbox.home.path}${sandbox.fileSystem.path.separator}',
                  '--format',
                  'json',
                ]),
              );
              expect(_occurrences(report), isEmpty);
            });
          },
        );

        test(
          'Codex declarations share one config parse and preserve bindings',
          () async {
            await _withMemorySandbox((sandbox) async {
              _write(
                sandbox.project,
                '.codex/config.toml',
                '[agents.first]\n'
                    'description = "First declaration."\n'
                    'config_file = "roles/first.toml"\n\n'
                    '[agents.metadata]\ndescription = "Metadata only."\n',
              );
              _write(
                sandbox.project,
                '.codex/roles/first.toml',
                'developer_instructions = "PRIVATE-BOUND"\n',
              );
              final occurrences = _occurrences(
                _report(
                  await _execute(sandbox, [
                    ..._projectArgs(sandbox),
                    '--format',
                    'json',
                  ]),
                ),
              );
              expect(occurrences, hasLength(2));
              final first = occurrences.singleWhere(
                (value) =>
                    (value['binding']! as Map<Object?, Object?>)['roleKey'] ==
                    'first',
              );
              final identity = first['identity']! as Map<Object?, Object?>;
              expect(identity['name'], {
                'declared': null,
                'resolved': 'first',
                'provenance': 'binding-fallback',
                'bindingHint': 'first',
              });
              final metadata = occurrences.singleWhere(
                (value) =>
                    (value['binding']! as Map<Object?, Object?>)['roleKey'] ==
                    'metadata',
              );
              expect(metadata['path'], endsWith('config.toml'));
              expect(jsonEncode(occurrences), isNot(contains('PRIVATE-BOUND')));
            });
          },
        );

        test('read roots add only Claude project occurrences', () async {
          await _withMemorySandbox((sandbox) async {
            final extra = sandbox.fileSystem.directory(
              sandbox.fileSystem.path.join(sandbox.root.path, 'extra'),
            )..createSync();
            _write(extra, '.claude/agents/extra.md', _claude('extra'));
            _write(extra, '.codex/agents/ignored.toml', _codex('ignored'));
            final occurrences = _occurrences(
              _report(
                await _execute(sandbox, [
                  ..._projectArgs(sandbox),
                  '--read-root',
                  '${extra.path}${sandbox.fileSystem.path.separator}',
                  '--format',
                  'json',
                ]),
              ),
            );
            expect(occurrences, hasLength(1));
            expect(occurrences.single['harness'], 'claude');
          });
        });

        test(
          'collisions are per target and Pi comparison ignores case',
          () async {
            await _withMemorySandbox((sandbox) async {
              _write(
                sandbox.project,
                '.claude/agents/same.md',
                _claude('same'),
              );
              _write(
                sandbox.project,
                '.codex/agents/same.toml',
                _codex('same'),
              );
              _write(sandbox.project, '.pi/agents/Worker.md', _pi('Worker'));
              _write(
                sandbox.project,
                '.agents/agents/worker.md',
                _pi('worker'),
              );
              final report = _report(
                await _execute(sandbox, [
                  ..._projectArgs(sandbox),
                  '--harness',
                  'pi',
                  '--format',
                  'json',
                ]),
              );
              expect(_occurrences(report), hasLength(2));
              final collisions = _data(report)['collisions']! as List<Object?>;
              expect(collisions, hasLength(1));
              final collision = collisions.single as Map<Object?, Object?>;
              expect(collision['harness'], 'pi');
              expect(collision['comparisonName'], 'worker');
              expect(collision['occurrenceIds'], hasLength(2));
            });
          },
        );

        test(
          'malformed candidates remain visible without filename identity',
          () async {
            await _withMemorySandbox((sandbox) async {
              _write(
                sandbox.project,
                '.claude/agents/broken.md',
                'not an agent',
              );
              final occurrence = _single(
                _report(
                  await _execute(sandbox, [
                    ..._projectArgs(sandbox),
                    '--format',
                    'json',
                  ]),
                ),
              );
              final validation =
                  occurrence['validation']! as Map<Object?, Object?>;
              expect(validation['status'], 'failed');
              final identity = occurrence['identity']! as Map<Object?, Object?>;
              expect(identity['name'], {
                'declared': null,
                'resolved': null,
                'provenance': 'unresolved',
              });
            });
          },
        );

        test(
          'verify never fabricates a baseline or unchanged result',
          () async {
            await _withMemorySandbox((sandbox) async {
              _write(sandbox.project, '.claude/agents/a.md', _claude());
              final report = _report(
                await _execute(sandbox, [
                  ..._projectArgs(sandbox),
                  '--verify',
                  '--format',
                  'json',
                ]),
              );
              expect(_data(report)['verification'], 'requested');
              expect(_single(report)['modification'], 'notVerified');
              expect(jsonEncode(report), isNot(contains('unchanged')));
            });
          },
        );

        test(
          'invalid project context and repeated adapter isolation are honest',
          () async {
            await _withMemorySandbox((sandbox) async {
              final outside = sandbox.fileSystem.directory(
                sandbox.fileSystem.path.join(sandbox.root.path, 'outside'),
              )..createSync();
              _expectFailure(
                await _execute(sandbox, [
                  '--scan-dir',
                  '${sandbox.work.path}${sandbox.fileSystem.path.separator}',
                  '--project-root',
                  '${outside.path}${sandbox.fileSystem.path.separator}',
                ]),
                exitCode: 1,
                message: contains('must contain'),
              );
              _write(sandbox.project, '.claude/agents/a.md', _claude());
              final adapter = createExecutor(
                agentLifecycle: AgentLifecycleService(
                  fileSystem: sandbox.fileSystem,
                ),
              ).fake();
              final first = _report(
                await adapter.execute([
                  'agent',
                  'list',
                  ..._projectArgs(sandbox),
                  '--format',
                  'json',
                ]),
              );
              expect(_occurrences(first), hasLength(1));
              final second = _report(
                await adapter.execute([
                  'agent',
                  'list',
                  ..._projectArgs(sandbox),
                  '--harness',
                  'pi',
                  '--format',
                  'json',
                ]),
              );
              expect(_occurrences(second), isEmpty);
            });
          },
        );

        test(
          'sixty-four ancestors are accepted and more are incomplete',
          () async {
            Future<void> exercise(int depth, {required int exitCode}) async {
              await _withMemorySandbox((sandbox) async {
                var current = sandbox.project;
                for (var index = 0; index < depth; index++) {
                  current = sandbox.fileSystem.directory(
                    sandbox.fileSystem.path.join(current.path, 'd'),
                  );
                }
                current.createSync(recursive: true);
                _write(sandbox.project, '.claude/agents/root.md', _claude());
                final result = await _execute(sandbox, [
                  '--scan-dir',
                  '${current.path}${sandbox.fileSystem.path.separator}',
                  '--project-root',
                  '${sandbox.project.path}${sandbox.fileSystem.path.separator}',
                  '--format',
                  'json',
                ]);
                if (exitCode == 0) {
                  _report(result);
                } else {
                  _expectFailure(
                    result,
                    exitCode: exitCode,
                    message: contains('64-step budget'),
                  );
                }
              });
            }

            await exercise(63, exitCode: 0);
            await exercise(64, exitCode: 3);
          },
        );

        test(
          'depth sixteen is accepted and deeper traversal is incomplete',
          () async {
            await _withMemorySandbox((sandbox) async {
              final root = sandbox.fileSystem.directory(
                sandbox.fileSystem.path.join(
                  sandbox.project.path,
                  '.claude',
                  'agents',
                ),
              );
              root.createSync(recursive: true);
              var current = root;
              for (var depth = 0; depth < 16; depth++) {
                current = sandbox.fileSystem.directory(
                  sandbox.fileSystem.path.join(current.path, 'd$depth'),
                );
              }
              _write(current, 'deep.md', _claude('deep'));
              _report(
                await _execute(sandbox, [
                  ..._projectArgs(sandbox),
                  '--format',
                  'json',
                ]),
              );
              sandbox.fileSystem
                  .directory(
                    sandbox.fileSystem.path.join(current.path, 'too-deep'),
                  )
                  .createSync();
              _expectFailure(
                await _execute(sandbox, _projectArgs(sandbox)),
                exitCode: 3,
                message: contains('depth-16 budget'),
              );
            });
          },
        );

        test(
          'directory and entry budgets fail without partial output',
          () async {
            await _withMemorySandbox((sandbox) async {
              final agents = sandbox.fileSystem.directory(
                sandbox.fileSystem.path.join(
                  sandbox.project.path,
                  '.claude',
                  'agents',
                ),
              )..createSync(recursive: true);
              for (var index = 0; index < 1999; index++) {
                sandbox.fileSystem
                    .directory(
                      sandbox.fileSystem.path.join(agents.path, 'd$index'),
                    )
                    .createSync();
              }
              final report = _report(
                await _execute(sandbox, [
                  ..._projectArgs(sandbox),
                  '--format',
                  'json',
                ]),
              );
              expect((_data(report)['coverage']! as Map)['directories'], 2000);
              sandbox.fileSystem
                  .directory(
                    sandbox.fileSystem.path.join(agents.path, 'overflow'),
                  )
                  .createSync();
              _expectFailure(
                await _execute(sandbox, _projectArgs(sandbox)),
                exitCode: 3,
                message: contains('2000-directory budget'),
              );
            });
            await _withMemorySandbox((sandbox) async {
              final agents = sandbox.fileSystem.directory(
                sandbox.fileSystem.path.join(
                  sandbox.project.path,
                  '.claude',
                  'agents',
                ),
              )..createSync(recursive: true);
              for (var index = 0; index < 20000; index++) {
                sandbox.fileSystem
                    .file(
                      sandbox.fileSystem.path.join(agents.path, 'f$index.txt'),
                    )
                    .writeAsStringSync('');
              }
              final report = _report(
                await _execute(sandbox, [
                  ..._projectArgs(sandbox),
                  '--format',
                  'json',
                ]),
              );
              expect((_data(report)['coverage']! as Map)['entries'], 20000);
              sandbox.fileSystem
                  .file(
                    sandbox.fileSystem.path.join(agents.path, 'overflow.txt'),
                  )
                  .writeAsStringSync('');
              _expectFailure(
                await _execute(sandbox, _projectArgs(sandbox)),
                exitCode: 3,
                message: contains('20000-entry budget'),
              );
            });
          },
          timeout: const Timeout(Duration(minutes: 2)),
        );

        test('aggregate metadata budget is independently enforced', () async {
          await _withLocalSandbox((sandbox) async {
            final agents = sandbox.fileSystem.directory(
              sandbox.fileSystem.path.join(
                sandbox.project.path,
                '.codex',
                'agents',
              ),
            )..createSync(recursive: true);
            for (var index = 0; index < 64; index++) {
              final file = sandbox.fileSystem.file(
                sandbox.fileSystem.path.join(agents.path, '$index.toml'),
              );
              final handle = file.openSync(mode: FileMode.write);
              handle.truncateSync(1048576);
              handle.closeSync();
            }
            _report(
              await _execute(sandbox, [
                ..._projectArgs(sandbox),
                '--harness',
                'codex',
                '--format',
                'json',
              ]),
            );
            final file = sandbox.fileSystem.file(
              sandbox.fileSystem.path.join(agents.path, 'overflow.toml'),
            );
            final handle = file.openSync(mode: FileMode.write);
            handle.truncateSync(1048576);
            handle.closeSync();
            _expectFailure(
              await _execute(sandbox, [
                ..._projectArgs(sandbox),
                '--harness',
                'codex',
              ]),
              exitCode: 3,
              message: contains('64 MiB metadata-read budget'),
            );
          });
        }, timeout: const Timeout(Duration(minutes: 2)));

        test(
          'malformed declaring config and over-cap candidates are incomplete',
          () async {
            await _withMemorySandbox((sandbox) async {
              _write(sandbox.project, '.codex/config.toml', '[agents');
              _expectFailure(
                await _execute(sandbox, _projectArgs(sandbox)),
                exitCode: 3,
                message: contains('TOML'),
              );
            });
            await _withLocalSandbox((sandbox) async {
              final file = _write(
                sandbox.project,
                '.claude/agents/large.md',
                _claude(),
              );
              final handle = file.openSync(mode: FileMode.append);
              handle.truncateSync(1048577);
              handle.closeSync();
              _expectFailure(
                await _execute(sandbox, _projectArgs(sandbox)),
                exitCode: 3,
                message: contains('1048576-byte budget'),
              );
              file.renameSync('${file.path}.closed');
            });
          },
        );

        test(
          'Pi-only inventory does not scan a Claude/Codex ancestor chain',
          () async {
            await _withMemorySandbox((sandbox) async {
              var current = sandbox.work;
              for (var index = 0; index < 64; index++) {
                current = sandbox.fileSystem.directory(
                  sandbox.fileSystem.path.join(current.path, 'deeper'),
                );
              }
              current.createSync(recursive: true);
              _write(sandbox.project, '.pi/agents/worker.md', _pi());
              final report = _report(
                await _execute(sandbox, [
                  '--scan-dir',
                  '${current.path}${sandbox.fileSystem.path.separator}',
                  '--project-root',
                  '${sandbox.project.path}${sandbox.fileSystem.path.separator}',
                  '--harness',
                  'pi',
                  '--format',
                  'json',
                ]),
              );
              expect(_single(report)['harness'], 'pi');
              expect(
                _data(report)['coverage'],
                isA<Map<Object?, Object?>>().having(
                  (coverage) => coverage['ancestors'],
                  'selected Pi boundary',
                  1,
                ),
              );
            });
          },
        );

        test(
          'deeper linked Pi candidates retain provider-specific form',
          () async {
            await _withLocalSandbox((sandbox) async {
              final agents = sandbox.fileSystem.directory(
                sandbox.fileSystem.path.join(
                  sandbox.project.path,
                  '.pi',
                  'agents',
                  'nested',
                ),
              )..createSync(recursive: true);
              final target = _write(sandbox.root, 'target.md', _pi('target'));
              if (!_tryLink(
                sandbox.fileSystem.link(
                  sandbox.fileSystem.path.join(agents.path, 'linked.md'),
                ),
                target.path,
              )) {
                markTestSkipped('file symlink creation is unavailable');
                return;
              }
              final occurrence = _single(
                _report(
                  await _execute(sandbox, [
                    ..._projectArgs(sandbox),
                    '--harness',
                    'pi',
                    '--format',
                    'json',
                  ]),
                ),
              );
              expect(occurrence['eligibility'], 'unsupported-link');
              expect(occurrence['form'], 'pi-provider-specific-file');
              expect(
                jsonEncode(occurrence),
                isNot(contains('PRIVATE-PI-BODY')),
              );
            });
          },
        );

        test(
          'linked candidates are visible and linked roots are refused',
          () async {
            await _withLocalSandbox((sandbox) async {
              final agents = sandbox.fileSystem.directory(
                sandbox.fileSystem.path.join(
                  sandbox.project.path,
                  '.claude',
                  'agents',
                ),
              )..createSync(recursive: true);
              final target = _write(
                sandbox.root,
                'target.md',
                _claude('target'),
              );
              try {
                sandbox.fileSystem
                    .link(
                      sandbox.fileSystem.path.join(agents.path, 'linked.md'),
                    )
                    .createSync(target.path);
              } on FileSystemException {
                markTestSkipped('file symlink creation is unavailable');
                return;
              }
              final occurrence = _single(
                _report(
                  await _execute(sandbox, [
                    ..._projectArgs(sandbox),
                    '--format',
                    'json',
                  ]),
                ),
              );
              expect(occurrence['eligibility'], 'unsupported-link');
              expect(occurrence['validation'], {
                'status': 'incomplete',
                'coverage': ['link-observation'],
                'diagnostics': anything,
              });
              expect(jsonEncode(occurrence), isNot(contains('PRIVATE-BODY')));
            });
            await _withLocalSandbox((sandbox) async {
              final actual = sandbox.fileSystem.directory(
                sandbox.fileSystem.path.join(
                  sandbox.root.path,
                  'actual-agents',
                ),
              )..createSync();
              final linked = sandbox.fileSystem.link(
                sandbox.fileSystem.path.join(
                  sandbox.project.path,
                  '.claude',
                  'agents',
                ),
              );
              linked.parent.createSync(recursive: true);
              try {
                linked.createSync(actual.path);
              } on FileSystemException {
                markTestSkipped('directory symlink creation is unavailable');
                return;
              }
              _expectFailure(
                await _execute(sandbox, _projectArgs(sandbox)),
                exitCode: 4,
                message: contains('linked native path'),
              );
            });
          },
        );

        test(
          'inert hook and MCP declarations do not execute or leak values',
          () async {
            await _withMemorySandbox((sandbox) async {
              _write(
                sandbox.project,
                '.claude/agents/inert.md',
                _claude(
                  'inert',
                  'hooks:\n  Stop:\n    command: "touch EXECUTED-MARKER"\n'
                      'mcpServers:\n  - private:\n      env:\n'
                      '        TOKEN: SECRET-INVENTORY-VALUE\n',
                ),
              );
              final report = _report(
                await _execute(sandbox, [
                  ..._projectArgs(sandbox),
                  '--format',
                  'json',
                ]),
              );
              expect(_occurrences(report), hasLength(1));
              expect(
                jsonEncode(report),
                isNot(contains('SECRET-INVENTORY-VALUE')),
              );
              expect(
                jsonEncode(report),
                isNot(contains('touch EXECUTED-MARKER')),
              );
              expect(
                sandbox.fileSystem
                    .file(
                      sandbox.fileSystem.path.join(
                        sandbox.project.path,
                        'EXECUTED-MARKER',
                      ),
                    )
                    .existsSync(),
                isFalse,
              );
            });
          },
        );

        test(
          'permission-denied required candidates are incomplete when supported',
          () async {
            if (Platform.isWindows) {
              markTestSkipped(
                'portable permission setup is unavailable on Windows',
              );
              return;
            }
            await _withLocalSandbox((sandbox) async {
              final file = _write(
                sandbox.project,
                '.claude/agents/denied.md',
                _claude(),
              );
              final changed = await Process.run('chmod', ['000', file.path]);
              if (changed.exitCode != 0) {
                markTestSkipped('chmod is unavailable');
                return;
              }
              try {
                _expectFailure(
                  await _execute(sandbox, _projectArgs(sandbox)),
                  exitCode: 3,
                  message: contains('definition'),
                );
              } finally {
                await Process.run('chmod', ['600', file.path]);
              }
            });
          },
        );

        test('success and failure preserve every sandbox entry and close handles', () async {
          await _withLocalSandbox((sandbox) async {
            final file = _write(
              sandbox.project,
              '.claude/agents/a.md',
              _claude(),
            );
            _write(sandbox.root, 'sentinel.txt', 'keep');
            final before = _snapshot(sandbox.root);
            _report(
              await _execute(sandbox, [
                ..._projectArgs(sandbox),
                '--format',
                'json',
              ]),
            );
            file.renameSync('${file.path}.renamed');
            sandbox.fileSystem
                .file('${file.path}.renamed')
                .renameSync(file.path);
            file.writeAsStringSync('broken');
            _report(
              await _execute(sandbox, [
                ..._projectArgs(sandbox),
                '--format',
                'json',
              ]),
            );
            _expectFailure(
              await _execute(sandbox, [
                '--scope',
                'user',
                ..._projectArgs(sandbox),
                '--home',
                '${sandbox.fileSystem.path.join(sandbox.root.path, 'missing-home')}${sandbox.fileSystem.path.separator}',
              ]),
              exitCode: 1,
              message: contains('home directory does not exist'),
            );
            final help = _expectSuccess(await _execute(sandbox, ['--help']))
                .output!;
            expect(
              help,
              allOf(
                contains('agent list'),
                contains('--scope'),
                contains('--project-root'),
              ),
            );
            final after = _snapshot(sandbox.root);
            expect(after.keys.toSet(), before.keys.toSet());
            expect(after['sentinel.txt'], before['sentinel.txt']);
          });
        });

        test(
          'production JSON and text inventory match explicit isolated context',
          () async {
            await withSerializedProcessFixture(() async {
              await _withLocalSandbox((sandbox) async {
                _write(sandbox.project, '.pi/agents/a.md', _pi('production'));
                final environment = isolatedEnvironment(sandbox.root);
                Future<CliProcessResult> run(List<String> arguments) =>
                    runDartScript(
                      script: _entrypoint,
                      packageConfig: _packageConfig,
                      arguments: ['agent', 'list', ...arguments],
                      workingDirectory: sandbox.work,
                      environment: environment,
                      timeout: const Duration(seconds: 120),
                    );
                final json = await run([
                  '--project-root',
                  '${sandbox.project.path}${sandbox.fileSystem.path.separator}',
                  '--format',
                  'json',
                ]);
                expect(json.exitCode, 0);
                expect(json.stderr, isEmpty);
                final report = Map<String, Object?>.from(
                  jsonDecode(json.stdout) as Map<Object?, Object?>,
                );
                expect(_single(report)['harness'], 'pi');
                expect(json.stdout, isNot(contains('PRIVATE-PI-BODY')));

                _write(
                  sandbox.home,
                  '.claude/agents/user.md',
                  _claude('home-user'),
                );
                final text = await run([
                  '--scope',
                  'user',
                  '--project-root',
                  '${sandbox.project.path}${sandbox.fileSystem.path.separator}',
                ]);
                expect(text.exitCode, 0, reason: text.stderr);
                expect(text.stderr, isEmpty);
                expect(text.stdout, contains('home-user'));
                expect(text.stdout, contains('agent list: inventoried'));

                _write(
                  sandbox.root,
                  'env-claude/agents/env.md',
                  _claude('env-claude'),
                );
                _write(
                  sandbox.root,
                  'env-codex/agents/env.toml',
                  _codex('env-codex'),
                );
                _write(sandbox.root, 'env-pi/agents/env.md', _pi('env-pi'));
                environment['CLAUDE_CONFIG_DIR'] = sandbox.fileSystem.path.join(
                  sandbox.root.path,
                  'env-claude',
                );
                environment['CODEX_HOME'] = sandbox.fileSystem.path.join(
                  sandbox.root.path,
                  'env-codex',
                );
                environment['PI_CODING_AGENT_DIR'] = sandbox.fileSystem.path
                    .join(sandbox.root.path, 'env-pi');
                final nativeEnvironment = await run([
                  '--scope',
                  'user',
                  '--format',
                  'json',
                  '--project-root',
                  '${sandbox.project.path}${sandbox.fileSystem.path.separator}',
                ]);
                expect(nativeEnvironment.exitCode, 0);
                expect(nativeEnvironment.stderr, isEmpty);
                final environmentReport = Map<String, Object?>.from(
                  jsonDecode(nativeEnvironment.stdout) as Map<Object?, Object?>,
                );
                final environmentOccurrences = _occurrences(environmentReport);
                expect(environmentOccurrences, hasLength(3));
                expect(
                  jsonEncode(environmentOccurrences),
                  allOf(
                    contains('env-claude'),
                    contains('env-codex'),
                    contains('env-pi'),
                    isNot(contains('home-user')),
                  ),
                );
              });
            });
          },
          timeout: const Timeout(Duration(minutes: 6)),
        );
      });

      group('inspect', () {
        test('global Codex agents settings are not selectable roles', () async {
          await _withLocalSandbox((sandbox) async {
            _write(
              sandbox.project,
              '.codex/config.toml',
              '[agents]\nenabled = true\nmax_threads = 4\nmax_depth = 2\n'
                  '[agents.reviewer]\ndescription = "Reviews."\n',
            );
            final request = _write(
              sandbox.root,
              'request.json',
              jsonEncode({
                'schemaVersion': 1,
                'operation': 'inspect',
                'source': {
                  'kind': 'codex-role',
                  'configFile': sandbox.fileSystem.path.join(
                    sandbox.project.path,
                    '.codex',
                    'config.toml',
                  ),
                  'roleKey': 'max_threads',
                },
                'context': {'workingDirectory': sandbox.work.path},
              }),
            );
            final selected = await createExecutor().fake().execute([
              'agent',
              'inspect',
              '--request',
              request.path,
              '--format',
              'json',
            ]);
            expect(
              selected,
              isA<MambaFailureResult>()
                  .having((v) => v.exitCode, 'status', 1)
                  .having((v) => v.message, 'message', contains('declares no'))
                  .having((v) => v.output, 'output', isNull)
                  .having(
                    (v) => v.error.phase,
                    'phase',
                    MambaExecutionPhase.run,
                  )
                  .having((v) => v.error.commandPath, 'path', [
                    'agent_resource',
                    'agent',
                    'inspect',
                  ]),
            );
          });
        });

        for (final intermediate in [false, true]) {
          test(
            '${intermediate ? 'intermediate' : 'file'} role definition links refuse inspection',
            () async {
              await _withLocalSandbox((sandbox) async {
                final target = _write(
                  sandbox.root,
                  'outside/secret.toml',
                  'PRIVATE-INVALID',
                );
                _write(
                  sandbox.project,
                  '.codex/config.toml',
                  '[agents.reviewer]\ndescription = "Reviews."\nconfig_file = "roles/reviewer.toml"\n',
                );
                final link = sandbox.fileSystem.link(
                  sandbox.fileSystem.path.join(
                    sandbox.project.path,
                    '.codex',
                    'roles',
                    intermediate ? '' : 'reviewer.toml',
                  ),
                );
                link.parent.createSync(recursive: true);
                if (!_tryLink(
                  link,
                  intermediate ? target.parent.path : target.path,
                  directory: intermediate,
                )) {
                  markTestSkipped('symlink creation is unavailable');
                  return;
                }
                final request = _write(
                  sandbox.root,
                  'linked-request.json',
                  jsonEncode({
                    'schemaVersion': 1,
                    'operation': 'inspect',
                    'source': {
                      'kind': 'codex-role',
                      'configFile': sandbox.fileSystem.path.join(
                        sandbox.project.path,
                        '.codex',
                        'config.toml',
                      ),
                      'roleKey': 'reviewer',
                    },
                    'context': {'workingDirectory': sandbox.work.path},
                  }),
                );
                final inspected = await createExecutor().fake().execute([
                  'agent',
                  'inspect',
                  '--request',
                  request.path,
                ]);
                expect(
                  inspected,
                  isA<MambaFailureResult>()
                      .having((v) => v.exitCode, 'status', 4)
                      .having(
                        (v) => v.message,
                        'message',
                        contains('linked role definition'),
                      )
                      .having((v) => v.output, 'output', isNull)
                      .having(
                        (v) => v.error.phase,
                        'phase',
                        MambaExecutionPhase.run,
                      )
                      .having((v) => v.error.commandPath, 'path', [
                        'agent_resource',
                        'agent',
                        'inspect',
                      ]),
                );
              });
            },
          );
        }
      });
    });
  });
}

Directory _findProjectRoot() {
  var current = Directory.current.absolute;
  while (true) {
    if (File(p.join(current.path, 'pubspec.yaml')).existsSync()) return current;
    final parent = current.parent;
    if (p.equals(parent.path, current.path)) {
      throw StateError('Could not locate package root.');
    }
    current = parent;
  }
}
