@Tags(['production-process'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/agent_resource.dart';
import 'package:mamba/executor.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/compiled_cli_test_support.dart';
import 'support/process_test_support.dart';
import 'support/trusted_temp.dart';

late final String _entrypoint;
late final String _packageConfig;

final class _Sandbox {
  _Sandbox(this.root)
    : work = Directory('${root.path}${Platform.pathSeparator}work'),
      home = Directory('${root.path}${Platform.pathSeparator}home'),
      config = Directory('${root.path}${Platform.pathSeparator}config'),
      temp = Directory('${root.path}${Platform.pathSeparator}temp') {
    work.createSync(recursive: true);
    home.createSync(recursive: true);
    config.createSync(recursive: true);
    temp.createSync(recursive: true);
    Directory('${config.path}${Platform.pathSeparator}nested').createSync();
    File('${work.path}${Platform.pathSeparator}sentinel.txt')
        .writeAsStringSync('do not change');
    File(
      '${config.path}${Platform.pathSeparator}nested${Platform.pathSeparator}config.json',
    ).writeAsStringSync('{"sentinel":true}');
  }

  final Directory root;
  final Directory work;
  final Directory home;
  final Directory config;
  final Directory temp;

  Map<String, String> snapshot() {
    final entries = <String, String>{'.': 'directory'};

    void visit(Directory directory) {
      for (final entity in directory.listSync(followLinks: false)) {
        final relative = _relativePath(root.path, entity.path);
        final type = FileSystemEntity.typeSync(entity.path, followLinks: false);
        entries[relative] = switch (type) {
          FileSystemEntityType.file =>
            'file:${base64Encode(File(entity.path).readAsBytesSync())}',
          FileSystemEntityType.directory => 'directory',
          FileSystemEntityType.link => 'link:${Link(entity.path).targetSync()}',
          FileSystemEntityType.notFound => 'not-found',
          _ => 'other',
        };
        if (type == FileSystemEntityType.directory) {
          visit(Directory(entity.path));
        }
      }
    }

    visit(root);
    final keys = entries.keys.toList()..sort();
    return <String, String>{for (final key in keys) key: entries[key]!};
  }
}

Future<T> _withSandbox<T>(Future<T> Function(_Sandbox) body) async {
  final root = Directory(await createTrustedTempPath('agent-resource-cli-'));
  final sandbox = _Sandbox(root);
  try {
    return await body(sandbox);
  } finally {
    await root.delete(recursive: true);
  }
}

Future<MambaSuccessResult> _fakeSuccess(
  List<String> arguments, {
  Executor? executor,
}) async {
  final result = await (executor ?? createExecutor()).fake().execute(arguments);
  return switch (result) {
    MambaSuccessResult success => success,
    MambaFailureResult failure => fail(
      'Expected success for ${arguments.join(' ')}, got ${failure.message}',
    ),
  };
}

Future<CliProcessResult> _runCli(
  _Sandbox sandbox,
  List<String> arguments, {
  Duration timeout = const Duration(seconds: 60),
  String? standardInput,
}) => runDartScript(
  script: _entrypoint,
  packageConfig: _packageConfig,
  arguments: arguments,
  workingDirectory: sandbox.work,
  environment: isolatedEnvironment(sandbox.root),
  timeout: timeout,
  standardInput: standardInput,
);

String _normalizePresentation(String value) => value
    .replaceAll(RegExp(r'\x1B\[[0-9;]*m'), '')
    .replaceFirst(RegExp(r'(?:\r\n|\r|\n)+$'), '');

bool _containsToken(String text, String token) =>
    RegExp(r'(?<![A-Za-z0-9_-])' + RegExp.escape(token) + r'(?![A-Za-z0-9_-])')
        .hasMatch(text);

String _relativePath(String root, String child) {
  final normalizedRoot = root.replaceAll('\\', '/');
  final normalizedChild = child.replaceAll('\\', '/');
  final prefix = normalizedRoot.endsWith('/')
      ? normalizedRoot
      : '$normalizedRoot/';
  return normalizedChild.startsWith(prefix)
      ? normalizedChild.substring(prefix.length)
      : normalizedChild;
}

Future<void> main() async {
  final projectRoot = _findProjectRoot();
  _packageConfig = File(
    '${projectRoot.path}${Platform.pathSeparator}.dart_tool${Platform.pathSeparator}package_config.json',
  ).absolute.path;
  _entrypoint = await compileTestCli(
    script: p.join(projectRoot.path, 'bin', 'agent_resource.dart'),
    packageConfig: _packageConfig,
  );

  group('agent_resource', () {
    test('production version output matches the fake adapter', () async {
      await _withSandbox((sandbox) async {
        final process = await _runCli(sandbox, ['--version']);
        final fake = await _fakeSuccess(['--version']);
        expect(fake.exitCode, 0);
        expect(
          fake.output,
          allOf(isNotNull, isNotEmpty, contains(applicationVersion)),
        );

        expect(process.exitCode, 0);
        expect(process.stderr, isEmpty);
        expect(
          _normalizePresentation(process.stdout),
          equals(_normalizePresentation(fake.output!)),
        );
      });
    });

    test('production help exits zero on stdout with empty stderr', () async {
      await _withSandbox((sandbox) async {
        final result = await _runCli(sandbox, ['--help']);

        expect(result.exitCode, 0);
        expect(result.stdout, isNotEmpty);
        expect(result.stderr, isEmpty);
      });
    });

    test('production version exits zero on stdout with empty stderr', () async {
      await _withSandbox((sandbox) async {
        final result = await _runCli(sandbox, ['--version']);

        expect(result.exitCode, 0);
        expect(result.stdout, contains(applicationVersion));
        expect(result.stderr, isEmpty);
      });
    });

    final rejectedProcessCases =
        <({String name, List<String> arguments, String token})>[
          (
            name: 'unknown command',
            arguments: ['unsupported-command'],
            token: 'unsupported-command',
          ),
          (
            name: 'unknown option',
            arguments: ['--unsupported'],
            token: '--unsupported',
          ),
        ];
    for (final testCase in rejectedProcessCases) {
      test('${testCase.name} uses stderr and a nonzero exit status', () async {
        await _withSandbox((sandbox) async {
          final result = await _runCli(sandbox, testCase.arguments);

          expect(result.exitCode, isNot(0));
          expect(result.stdout, isEmpty);
          expect(_containsToken(result.stderr, testCase.token), isTrue);
        });
      });
    }

    test('production failures retain normal Mamba stderr coloring', () async {
      await _withSandbox((sandbox) async {
        final result = await _runCli(sandbox, ['unsupported-command']);
        expect(result.exitCode, isNot(0));
        expect(result.stdout, isEmpty);
        expect(result.stderr, contains('\x1B[31m'));
        expect(result.stderr, contains('unsupported-command'));
      });
    });

    test('verbose acquisition diagnostics stay on stderr', () async {
      await _withSandbox((sandbox) async {
        final source = Directory(p.join(sandbox.root.path, 'verbose-skill'))
          ..createSync();
        File(p.join(source.path, 'SKILL.md')).writeAsStringSync(
          '---\nname: review\ndescription: Reviews.\n---\nBody.\n',
        );
        final project = p.join(sandbox.work.path, 'verbose-project');
        Directory(project).createSync();

        final result = await _runCli(sandbox, [
          'pack',
          'install',
          source.path,
          '--type',
          'skill',
          '--target',
          'claude',
          '--method',
          'copy',
          '--scope',
          'project',
          '--operation-dir',
          '$project${Platform.pathSeparator}',
          '--project-root',
          '$project${Platform.pathSeparator}',
          '--home',
          '${sandbox.home.path}${Platform.pathSeparator}',
          '--format',
          'json',
          '--yes',
          '-V',
        ]);

        expect(result.exitCode, 0, reason: result.stderr);
        final envelope = jsonDecode(result.stdout) as Map<String, Object?>;
        expect(envelope['operation'], 'pack.install');
        expect(envelope['outcome'], 'completed');
        expect(result.stderr, contains('acquisition.started'));
        expect(result.stderr, contains('acquisition.completed'));
        expect(result.stderr, isNot(contains('Body.')));
        for (final line in const LineSplitter().convert(result.stderr)) {
          expect(line, isNot(contains('\n')));
          expect(line, isNot(contains('\r')));
        }
      });
    }, timeout: const Timeout(Duration(minutes: 2)));

    test(
      'the informational and rejected sequence does not mutate sentinels',
      () async {
        await _withSandbox((sandbox) async {
          final before = sandbox.snapshot();
          final invocations = <List<String>>[
            const [],
            ['--help'],
            ['-h'],
            ['--version'],
            ['-v'],
            ['unsupported-command'],
            ['--unsupported'],
          ];
          final results = <CliProcessResult>[];
          for (final arguments in invocations) {
            results.add(await _runCli(sandbox, arguments));
          }

          expect(results[0].exitCode, 0);
          expect(results[1].exitCode, 0);
          expect(results[2].exitCode, 0);
          expect(results[3].exitCode, 0);
          expect(results[4].exitCode, 0);
          expect(results[5].exitCode, isNot(0));
          expect(results[6].exitCode, isNot(0));
          expect(results[5].stdout, isEmpty);
          expect(results[6].stdout, isEmpty);
          expect(sandbox.snapshot(), equals(before));
        });
      },
      // Seven sequential subprocesses each have a 20-second deadline.
      timeout: const Timeout(Duration(minutes: 3)),
    );

    test(
      'production prompt conversion list is registered and read-only',
      () async {
        await _withSandbox((sandbox) async {
          final separator = Platform.pathSeparator;
          final state = Directory(p.join(sandbox.temp.path, 'state'))
            ..createSync(recursive: true);
          final before = sandbox.snapshot();

          final result = await _runCli(sandbox, [
            'prompt',
            'conversion',
            'list',
            '--scope',
            'project',
            '--project-dir',
            '${sandbox.work.path}$separator',
            '--project-root',
            '${sandbox.work.path}$separator',
            '--home',
            '${sandbox.home.path}$separator',
            '--state-dir',
            '${state.path}$separator',
            '--format',
            'json',
          ]);

          expect(
            result.exitCode,
            0,
            reason: 'stdout=${result.stdout} stderr=${result.stderr}',
          );
          expect(result.stderr, isEmpty);
          final envelope = jsonDecode(result.stdout) as Map<String, Object?>;
          expect(envelope['command'], 'prompt conversion list');
          expect(envelope['outcome'], 'listed');
          expect(
            (envelope['data']! as Map<String, Object?>)['transactions'],
            isEmpty,
          );
          expect(sandbox.snapshot(), equals(before));
        });
      },
    );

    test(
      'production lifecycle smoke preserves streams, bytes, and approval gates',
      () async {
        await _withSandbox((sandbox) async {
          final separator = Platform.pathSeparator;
          final skill = Directory(p.join(sandbox.root.path, 'skill-source'))
            ..createSync();
          final skillMarker = File(p.join(skill.path, 'SKILL.md'))
            ..writeAsStringSync(
              '---\nname: review\ndescription: Reviews.\n---\nBody.\n',
            );
          final originalSkillBytes = skillMarker.readAsBytesSync();
          final contextArgs = [
            '--scope',
            'project',
            '--operation-dir',
            '${sandbox.work.path}$separator',
            '--project-root',
            '${sandbox.work.path}$separator',
            '--home',
            '${sandbox.home.path}$separator',
            '--format',
            'json',
          ];
          final installed = await _runCli(sandbox, [
            'pack',
            'install',
            skill.path,
            '--type',
            'skill',
            '--target',
            'claude',
            '--method',
            'copy',
            ...contextArgs,
            '--yes',
          ]);
          expect(installed.exitCode, 0, reason: installed.stderr);
          expect(installed.stderr, isEmpty);
          final envelope = jsonDecode(installed.stdout) as Map<String, Object?>;
          expect(envelope['operation'], 'pack.install');
          expect(envelope['outcome'], 'completed');
          expect(skillMarker.readAsBytesSync(), originalSkillBytes);
          final liveMarker = File(
            p.join(
              sandbox.work.path,
              '.claude',
              'skills',
              'review',
              'SKILL.md',
            ),
          );
          expect(liveMarker.readAsBytesSync(), originalSkillBytes);

          final refused = await _runCli(sandbox, [
            'pack',
            'remove',
            skill.path,
            '--type',
            'skill',
            ...contextArgs,
          ]);
          expect(refused.exitCode, isNot(0));
          expect(refused.stdout, isEmpty);
          expect(liveMarker.existsSync(), isTrue);

          final cancelled = await _runCli(sandbox, [
            'pack',
            'remove',
            skill.path,
            '--type',
            'skill',
            ...contextArgs,
          ], standardInput: 'n\n');
          expect(cancelled.exitCode, isNot(0));
          // Raw-key prompts never read redirected stdin. Without a usable
          // terminal approval fails closed after the read-only preview.
          // No resource or management mutation is permitted by declining.
          expect(cancelled.stdout, isEmpty);
          expect(liveMarker.existsSync(), isTrue);

          final agentPack = Directory(p.join(sandbox.root.path, 'agent-pack'))
            ..createSync();
          final agent = File(p.join(agentPack.path, 'agents', 'reviewer.md'))
            ..createSync(recursive: true);
          agent.writeAsStringSync(
            '---\nname: reviewer\ndescription: Reviews.\n---\nAgent body.\n',
          );
          final agentInstalled = await _runCli(sandbox, [
            'pack',
            'install',
            agentPack.path,
            '--type',
            'agent',
            '--target',
            'claude',
            ...contextArgs,
            '--yes',
          ]);
          expect(agentInstalled.exitCode, 0, reason: agentInstalled.stderr);
          expect(agentInstalled.stderr, isEmpty);
          expect(
            File(p.join(sandbox.work.path, '.claude', 'agents', 'reviewer.md'))
                .readAsBytesSync(),
            agent.readAsBytesSync(),
          );
          expect(
            File(p.join(sandbox.work.path, 'sentinel.txt')).readAsStringSync(),
            'do not change',
          );
        });
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'production pack lifecycle qualifies JSON, statuses, and dry-run',
      () async {
        await _withSandbox((sandbox) async {
          final separator = Platform.pathSeparator;
          final source = Directory(p.join(sandbox.root.path, 'pack'))
            ..createSync();
          File(p.join(source.path, 'agent-resources.toml'))
              .writeAsStringSync('''
schema_version = 1
[[catalog.skills]]
path = "skills/review"
''');
          final skill = Directory(p.join(source.path, 'skills', 'review'))
            ..createSync(recursive: true);
          File(p.join(skill.path, 'SKILL.md')).writeAsStringSync(
            '---\nname: review\ndescription: Reviews.\n---\nBody.\n',
          );
          final project = p.join(sandbox.work.path, 'project');
          Directory(project).createSync();
          File(p.join(project, 'agent-resources.toml')).writeAsStringSync('''
schema_version = 1
[cli.install]
targets = ["codex"]
skill_method = "copy"
[packs."local/demo".source]
kind = "local"
path = "../../pack"
[packs."local/demo".update]
track = { kind = "local" }
''');
          final context = [
            '--scope',
            'project',
            '--operation-dir',
            '$project$separator',
            '--project-root',
            '$project$separator',
            '--home',
            '${sandbox.home.path}$separator',
          ];
          final before = sandbox.snapshot();

          final validated = await _runCli(sandbox, [
            'config',
            'validate',
            ...context,
            '--format',
            'json',
          ]);
          expect(validated.exitCode, 0, reason: validated.stderr);
          expect(validated.stderr, isEmpty);
          final validation =
              jsonDecode(validated.stdout) as Map<String, Object?>;
          expect(validation['schemaVersion'], 1);
          expect(validation['operation'], 'config.validate');
          expect(validation['outcome'], 'valid');

          final dryRun = await _runCli(sandbox, [
            'pack',
            'install',
            'local/demo',
            ...context,
            '--dry-run',
            '--format',
            'json',
          ]);
          expect(dryRun.exitCode, 0, reason: dryRun.stderr);
          final preview = jsonDecode(dryRun.stdout) as Map<String, Object?>;
          expect(preview['outcome'], 'preview');
          expect(preview['dryRun'], isTrue);

          final missingScope = await _runCli(sandbox, [
            'pack',
            'install',
            'local/demo',
            '--operation-dir',
            '$project$separator',
            '--project-root',
            '$project$separator',
            '--home',
            '${sandbox.home.path}$separator',
            '--format',
            'json',
          ]);
          expect(missingScope.exitCode, 2);
          expect(missingScope.stdout, isEmpty);
          expect(missingScope.stderr, contains('--scope'));

          final rejected = await _runCli(sandbox, [
            'pack',
            'install',
            'local/demo',
            ...context,
            '--type',
            'skill',
            '--only',
            'missing',
            '--yes',
            '--format',
            'json',
          ]);
          expect(rejected.exitCode, 2);
          expect(rejected.stdout, isEmpty);
          expect(rejected.stderr, contains('missing'));

          expect(sandbox.snapshot(), equals(before));
        });
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );

    test('timeout kills the child, drains streams, and permits cleanup', () async {
      late String rootPath;
      await _withSandbox((sandbox) async {
        rootPath = sandbox.root.path;
        final fixture =
            File(
              '${sandbox.root.path}${Platform.pathSeparator}timeout_fixture.dart',
            )..writeAsStringSync('''
import 'dart:async';
import 'dart:io';

Future<void> main() async {
  stdout.write('before-timeout');
  stderr.write('diagnostic');
  await Future<void>.delayed(const Duration(minutes: 5));
}
''');

        late CliProcessTimeout timeout;
        try {
          await runDartScript(
            script: fixture.path,
            packageConfig: _packageConfig,
            arguments: const [],
            workingDirectory: sandbox.work,
            environment: isolatedEnvironment(sandbox.root),
            timeout: const Duration(seconds: 5),
          );
          fail('the fixture unexpectedly exited before the timeout');
        } on CliProcessTimeout catch (error) {
          timeout = error;
        }

        expect(timeout.stdout, contains('before-timeout'));
        expect(timeout.stderr, contains('diagnostic'));
      });
      expect(Directory(rootPath).existsSync(), isFalse);
    });
  });
}

Directory _findProjectRoot() {
  var candidate = Directory.current.absolute;
  while (true) {
    if (File('${candidate.path}${Platform.pathSeparator}pubspec.yaml')
        .existsSync()) {
      return candidate;
    }
    final parent = candidate.parent;
    if (parent.path == candidate.path) {
      throw StateError(
        'Could not locate the package root from ${Directory.current.path}.',
      );
    }
    candidate = parent;
  }
}
