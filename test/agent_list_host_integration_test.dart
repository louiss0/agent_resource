// ignore_for_file: unused_element
@Tags(['host-integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/src/services/agent_lifecycle_service.dart';
import 'package:file/file.dart' as fs;
import 'package:file/local.dart';
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:test/test.dart';

import 'support/trusted_temp.dart';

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

void main() {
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
          sandbox.fileSystem.path.join(sandbox.project.path, testCase.root),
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
          expect((occurrence['validation']! as Map)['status'], 'incomplete');
          expect(jsonEncode(report), isNot(contains('PRIVATE-INVALID')));
        });
      },
    );
  }

  test(
    'explicit linked native context is refused even when filtered out',
    () async {
      await _withLocalSandbox((sandbox) async {
        final target = sandbox.fileSystem.directory(
          sandbox.fileSystem.path.join(sandbox.root.path, 'target'),
        )..createSync();
        final linked = sandbox.fileSystem.link(
          sandbox.fileSystem.path.join(sandbox.root.path, 'linked-config'),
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
  test('aggregate metadata budget is independently enforced', () async {
    await _withLocalSandbox((sandbox) async {
      final agents = sandbox.fileSystem.directory(
        sandbox.fileSystem.path.join(sandbox.project.path, '.codex', 'agents'),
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

  test('deeper linked Pi candidates retain provider-specific form', () async {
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
      expect(jsonEncode(occurrence), isNot(contains('PRIVATE-PI-BODY')));
    });
  });
  test('linked candidates are visible and linked roots are refused', () async {
    await _withLocalSandbox((sandbox) async {
      final agents = sandbox.fileSystem.directory(
        sandbox.fileSystem.path.join(sandbox.project.path, '.claude', 'agents'),
      )..createSync(recursive: true);
      final target = _write(sandbox.root, 'target.md', _claude('target'));
      try {
        sandbox.fileSystem
            .link(sandbox.fileSystem.path.join(agents.path, 'linked.md'))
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
        sandbox.fileSystem.path.join(sandbox.root.path, 'actual-agents'),
      )..createSync();
      final linked = sandbox.fileSystem.link(
        sandbox.fileSystem.path.join(sandbox.project.path, '.claude', 'agents'),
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
  });

  test(
    'permission-denied required candidates are incomplete when supported',
    () async {
      if (Platform.isWindows) {
        markTestSkipped('portable permission setup is unavailable on Windows');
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
      final file = _write(sandbox.project, '.claude/agents/a.md', _claude());
      _write(sandbox.root, 'sentinel.txt', 'keep');
      final before = _snapshot(sandbox.root);
      _report(
        await _execute(sandbox, [..._projectArgs(sandbox), '--format', 'json']),
      );
      file.renameSync('${file.path}.renamed');
      sandbox.fileSystem.file('${file.path}.renamed').renameSync(file.path);
      file.writeAsStringSync('broken');
      _report(
        await _execute(sandbox, [..._projectArgs(sandbox), '--format', 'json']),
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
      final help = _expectSuccess(await _execute(sandbox, ['--help'])).output!;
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
            .having((v) => v.error.phase, 'phase', MambaExecutionPhase.run)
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
                .having((v) => v.error.phase, 'phase', MambaExecutionPhase.run)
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
}
