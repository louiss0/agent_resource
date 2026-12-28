@Tags(['production-process'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:file/local.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/compiled_cli_test_support.dart';
import 'support/process_test_support.dart';
import 'support/trusted_temp.dart';

/// Process-level coverage for `plugin scaffold`: real exit codes, the
/// stdout/stderr separation of the placeholder report, parser rejection of
/// every removed control, terminal-free `--no-interactive` publication and
/// nonterminal interactive refusal. The kernel is compiled once per suite.
Future<void> main() async {
  final project = const LocalFileSystem().currentDirectory.path;
  final packageConfig = p.join(project, '.dart_tool', 'package_config.json');
  final entrypoint = await compileTestCli(
    script: p.join(project, 'bin', 'agent_resource.dart'),
    packageConfig: packageConfig,
  );

  group('agent_resource plugin scaffold process', () {
    late Directory sandbox;

    setUp(() {
      sandbox = Directory(
        createTrustedTempPathSync('plugin_scaffold_process_'),
      );
    });

    tearDown(() {
      sandbox.deleteSync(recursive: true);
    });

    Future<CliProcessResult> invoke(List<String> args) => runDartScript(
      script: entrypoint,
      packageConfig: packageConfig,
      arguments: ['plugin', 'scaffold', ...args],
      workingDirectory: sandbox,
      environment: isolatedEnvironment(sandbox),
    );

    test('rejects removed scaffold controls before any write', () async {
      for (final removed in <List<String>>[
        const <String>['--mode', 'fresh'],
        const <String>['--name', 'demo'],
        const <String>['--format', 'json'],
        const <String>['--dry-run'],
        const <String>['--apply'],
        const <String>['--plan-id', 'x'],
        const <String>['--yes'],
        const <String>['--show-content'],
        const <String>['--unattended'],
        const <String>['--editor', 'code'],
      ]) {
        final result = await invoke(['demo', ...removed]);
        expect(
          result.exitCode,
          isNot(0),
          reason: '${removed.join(' ')} must be rejected',
        );
        expect(result.stderr, contains(removed.first));
        expect(
          Directory(p.join(sandbox.path, 'demo')).existsSync(),
          isFalse,
          reason: '${removed.join(' ')} must not write',
        );
      }
    });

    test('rejects the internal portable target spelling', () async {
      final result = await invoke([
        'demo',
        '--target',
        'portable',
        '--no-interactive',
        '--skill',
        'alpha',
      ]);
      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('generic'));
    });

    test('enforces --no-interactive requirements and conflicts', () async {
      final noTarget = await invoke([
        'demo',
        '--no-interactive',
        '--skill',
        'alpha',
      ]);
      expect(noTarget.exitCode, 1);
      expect(noTarget.stderr, contains('--target'));

      final noResources = await invoke([
        'demo',
        '--target',
        'generic',
        '--no-interactive',
      ]);
      expect(noResources.exitCode, 1);
      expect(noResources.stderr, contains('--skill'));

      final schema = await invoke([
        'demo',
        '--target',
        'generic',
        '--schema',
        '--skill',
        '{"name":"alpha","description":"Desc","body":"Body"}',
      ]);
      expect(schema.exitCode, 1);
      expect(schema.stderr, contains('--no-interactive'));

      final genericAgent = await invoke([
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--agent',
        'alpha',
      ]);
      expect(genericAgent.exitCode, 4);
      expect(genericAgent.stderr, contains('Agent'));
    });

    test(
      'publishes deterministic placeholder trees without a terminal',
      () async {
        // The process stdin is piped, so no terminal exists: this run proves
        // --no-interactive never needs one.
        final result = await invoke([
          'demo',
          'A demo package.',
          '--target',
          'generic',
          '--no-interactive',
          '--skill',
          'alpha',
          '--mcp',
          'omega',
        ]);
        expect(result.exitCode, 0, reason: result.stderr);
        expect(result.stdout, contains('placeholder'));
        expect(result.stdout, contains('may fail `plugin validate`'));

        final root = p.join(sandbox.path, 'demo');
        expect(File(p.join(root, 'plugin.json')).existsSync(), isTrue);
        expect(
          File(p.join(root, 'skills', 'alpha', 'SKILL.md')).existsSync(),
          isTrue,
        );
        expect(File(p.join(root, 'mcp.json')).existsSync(), isTrue);

        final manifest = jsonDecode(
          File(p.join(root, 'plugin.json')).readAsStringSync(),
        ) as Map<String, Object?>;
        expect(manifest['name'], 'demo');
        expect(manifest['description'], 'A demo package.');

        final skill = File(p.join(root, 'skills', 'alpha', 'SKILL.md'))
            .readAsStringSync();
        expect(skill, contains('PLACEHOLDER SKILL'));
        final mcp = File(p.join(root, 'mcp.json')).readAsStringSync();
        expect(mcp, contains('placeholder-omega-do-not-run'));

        // A second run into the occupied destination is refused and the
        // tree is never replaced.
        final occupied = await invoke([
          'demo',
          '--target',
          'generic',
          '--no-interactive',
          '--skill',
          'alpha',
        ]);
        expect(occupied.exitCode, 4);
        expect(occupied.stderr, contains('already exists'));
        expect(
          File(p.join(root, 'skills', 'alpha', 'SKILL.md')).readAsStringSync(),
          skill,
        );
      },
    );

    test('publishes claude and antigravity placeholder trees', () async {
      for (final target in ['claude', 'antigravity']) {
        final result = await invoke([
          'demo-$target',
          '--target',
          target,
          '--no-interactive',
          '--skill',
          'alpha',
          '--agent',
          'beta',
        ]);
        expect(result.exitCode, 0, reason: '$target: ${result.stderr}');
        final agent = File(
          p.join(sandbox.path, 'demo-$target', 'agents', 'beta.md'),
        );
        expect(agent.existsSync(), isTrue, reason: target);
        expect(agent.readAsStringSync(), contains('PLACEHOLDER AGENT'));
      }
      expect(
        File(
          p.join(sandbox.path, 'demo-claude', '.claude-plugin', 'plugin.json'),
        ).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(sandbox.path, 'demo-antigravity', 'mcp_config.json'))
            .existsSync(),
        isFalse,
        reason: 'no MCP entry was committed, so no MCP file is emitted',
      );
    });

    test('publishes an authored schema package without a terminal', () async {
      // The process stdin is piped, so no terminal exists: schema mode must
      // publish fully authored resources without one.
      const body = '  # Review\r\n\nKeep LF\nAnd CRLF\r\n  ';
      final skillJson = jsonEncode(<String, Object?>{
        'name': 'alpha',
        'description': 'Desc',
        'body': body,
        'modelInvocable': true,
      });
      final result = await invoke([
        'demo',
        'Authored package.',
        '--target',
        'generic',
        '--no-interactive',
        '--schema',
        '--skill',
        skillJson,
        '--mcp',
        '{"name":"omega","transport":"http","url":"https://example.com/mcp"}',
      ]);
      expect(result.exitCode, 0, reason: result.stderr);
      expect(result.stdout, contains('authored plugin package'));
      expect(result.stdout, isNot(contains('placeholder')));
      expect(result.stdout, isNot(contains(body)));

      final root = p.join(sandbox.path, 'demo');
      final skill = File(p.join(root, 'skills', 'alpha', 'SKILL.md'));
      expect(skill.existsSync(), isTrue);
      expect(skill.readAsStringSync(), endsWith(body));
      expect(File(p.join(root, 'mcp.json')).existsSync(), isTrue);

      // Schema input failures are usage errors on stderr with no writes.
      final malformed = await invoke([
        'bad',
        '--target',
        'generic',
        '--no-interactive',
        '--schema',
        '--skill',
        'alpha',
      ]);
      expect(malformed.exitCode, 4);
      expect(malformed.stderr, contains('--skill #1'));
      expect(Directory(p.join(sandbox.path, 'bad')).existsSync(), isFalse);

      // An occupied destination is refused and never replaced.
      final occupied = await invoke([
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--schema',
        '--skill',
        '{"name":"alpha","description":"Desc","body":"Body."}',
      ]);
      expect(occupied.exitCode, 4);
      expect(occupied.stderr, contains('already exists'));
      expect(skill.readAsStringSync(), endsWith(body));
    });

    test('publishes a schema package into the current directory without a terminal', () async {
      // The process stdin is piped, so no terminal exists: --cwd must merge
      // into the working directory without asking.
      File(p.join(sandbox.path, 'keep.txt')).writeAsStringSync('keep');
      File(p.join(sandbox.path, 'plugin.json')).writeAsStringSync('stale');

      final result = await invoke([
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--schema',
        '--skill',
        '{"name":"alpha","description":"Desc","body":"Exact body."}',
        '--cwd',
      ]);
      expect(result.exitCode, 0, reason: result.stderr);

      // The working directory itself is the plugin root: no demo/ child.
      expect(
        File(p.join(sandbox.path, 'skills', 'alpha', 'SKILL.md')).existsSync(),
        isTrue,
      );
      expect(Directory(p.join(sandbox.path, 'demo')).existsSync(), isFalse);
      final manifest = jsonDecode(
        File(p.join(sandbox.path, 'plugin.json')).readAsStringSync(),
      ) as Map<String, Object?>;
      expect(manifest['name'], 'demo');
      // Unrelated entries are preserved; nothing is deleted.
      expect(File(p.join(sandbox.path, 'keep.txt')).readAsStringSync(), 'keep');

      // --cwd and --parent cannot be combined.
      final conflict = await invoke([
        'demo2',
        '--target',
        'generic',
        '--no-interactive',
        '--skill',
        'alpha',
        '--cwd',
        '--parent',
        sandbox.path,
      ]);
      expect(conflict.exitCode, 4);
      expect(conflict.stderr, contains('cannot be used together'));
    });

    test('interactive invocation exits 4 without a terminal', () async {
      final result = await invoke(['demo', '--target', 'generic']);
      expect(result.exitCode, 4);
      expect(result.stderr, contains('terminal'));
      expect(Directory(p.join(sandbox.path, 'demo')).existsSync(), isFalse);
    });
  });
}
