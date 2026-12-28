import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/src/mcp/mcp_types.dart';
import 'package:agent_resource/src/plugin/plugin_package_emitter.dart';
import 'package:agent_resource/src/plugin/plugin_package_source.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/plugin/portable_plugin_package_report.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/local.dart';
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/trusted_temp.dart';

const _claudeSchema =
    'https://json.schemastore.org/claude-code-plugin-manifest.json';
const _antigravitySchema = 'https://antigravity.google/schemas/v1/plugin.json';

void _writeText(fslib.FileSystem fs, String path, String content) {
  fs.directory(fs.path.dirname(path)).createSync(recursive: true);
  fs.file(path).writeAsStringSync(content);
}

void _writeJson(fslib.FileSystem fs, String path, Object? value) =>
    _writeText(fs, path, jsonEncode(value));

void _writeBytes(fslib.FileSystem fs, String path, List<int> bytes) {
  fs.directory(fs.path.dirname(path)).createSync(recursive: true);
  fs.file(path).writeAsBytesSync(bytes);
}

/// The authored core shared by every golden round-trip package: full
/// metadata, one Skill with an approved sidecar, and one stdio plus one
/// remote MCP server.
PluginPackageSource _source({String name = 'demo-plugin'}) =>
    PluginPackageSource(
      metadata: PluginMetadata(
        name: name,
        version: '1.2.0',
        description: 'A demo plugin.',
        author: const PluginAuthor(
          name: 'Ada Lovelace',
          email: 'ada@example.com',
        ),
        homepage: 'https://example.com/docs',
        repository: 'https://github.com/example/demo',
        license: 'MIT',
        keywords: const <String>['demo', 'tools'],
      ),
      skills: <PluginSkill>[
        PluginSkill(
          name: 'reviewer',
          files: <String, List<int>>{
            'SKILL.md': utf8.encode(
              '---\nname: reviewer\ndescription: Reviews code.\n---\n'
              '# Reviewer\n',
            ),
            'references/api.md': utf8.encode('# API\n'),
          },
        ),
      ],
      mcpServers: <PluginMcpServer>[
        PluginMcpServer(
          name: 'local-tools',
          transport: McpTransport.stdio,
          command: 'node',
          args: const <String>['server.js'],
        ),
        PluginMcpServer(
          name: 'web',
          transport: McpTransport.http,
          url: 'https://example.com/mcp',
        ),
      ],
    );

/// Emits [source] for [target] and writes the exact package tree under
/// `/<name>` inside [fs]; returns the package root path.
String _emitPackage(
  fslib.FileSystem fs, {
  required PluginTarget target,
  PluginPackageSource? source,
  String name = 'demo-plugin',
}) {
  final root = '/sandbox/project/$name-${target.name}';
  final package = const PluginPackageEmitter().emit(
    source ?? _source(name: name),
    target,
  );
  for (final file in package.files) {
    _writeBytes(fs, '$root/${file.path}', file.bytes);
  }
  return root;
}

/// A snapshot of every path, type and file content under [root], for
/// read-only assertions.
Map<String, String> _snapshot(fslib.FileSystem fs, String root) => {
  for (final entity
      in fs.directory(root).listSync(recursive: true, followLinks: false))
    entity.path: switch (fs.typeSync(entity.path, followLinks: false)) {
      FileSystemEntityType.file =>
        'file:${fs.file(entity.path).readAsStringSync()}',
      FileSystemEntityType.directory => 'directory',
      _ => 'link:${fs.link(entity.path).targetSync()}',
    },
};

void main() {
  late MemoryFileSystem fs;
  late MambaExecutor<MambaExecutionResult> executor;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/sandbox/project').createSync(recursive: true);
    fs.currentDirectory = '/sandbox/project';
    executor = createExecutor(fileSystem: fs).fake();
  });

  Future<MambaExecutionResult> run(List<String> args) =>
      executor.execute(['plugin', 'validate', ...args]);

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

  group('plugin validate', () {
    test('is registered under plugin and exposes the spec surface', () async {
      final group = expectSuccess(await executor.execute(['plugin', '--help']));
      expect(group.output, contains('validate'));

      final help = expectSuccess(await run(['--help']));
      for (final token in ['package-directory', '--target', '--format']) {
        expect(help.output, contains(token), reason: token);
      }
      // The help discloses the read-only, no-runtime-claims boundary.
      expect(help.output, contains('read-only'));
      expect(help.output, contains('runtime'));
    });

    test('rejects malformed invocations at parse time', () async {
      for (final args in <List<String>>[
        const <String>[],
        const <String>['/packages/demo-plugin', 'extra'],
        const <String>['/packages/demo-plugin', '--target', 'bogus'],
        const <String>['/packages/demo-plugin', '--target', 'portable'],
        const <String>['/packages/demo-plugin', '--format', 'yaml'],
        const <String>['--unknown'],
      ]) {
        final result = await run(args);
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
    });

    group('eligibility refusals', () {
      test('refuses a missing package root with status 1', () async {
        final result = await run(['/sandbox/missing']);

        expectFailure(result, exitCode: 1, message: 'missing');
        expect(
          (result as MambaFailureResult).error.phase,
          MambaExecutionPhase.run,
        );
      });

      test('refuses a file package root with status 1', () async {
        _writeText(fs, '/sandbox/project/not-a-dir', 'x');

        final result = await run(['/sandbox/project/not-a-dir']);

        expectFailure(result, exitCode: 1, message: 'not a directory');
      });

      test('refuses a blank package directory with status 1', () async {
        final result = await run(['   ']);

        expectFailure(result, exitCode: 1);
      });

      test('refuses a directory without any target marker', () async {
        fs.directory('/sandbox/project/plain').createSync();

        final result = await run(['/sandbox/project/plain']);

        expectFailure(result, exitCode: 1, message: 'marker');
      });

      test('refuses ambiguous detection naming --target', () async {
        final root = _emitPackage(fs, target: PluginTarget.portable);
        fs.directory('$root/.claude-plugin').createSync();

        final result = await run([root]);

        expectFailure(result, exitCode: 1, message: '--target');
      });

      test('refuses undetected target naming --target', () async {
        _writeJson(fs, '/sandbox/project/odd/plugin.json', <String, Object?>{
          r'$schema': 'https://example.com/other.schema.json',
          'name': 'odd',
        });

        final result = await run(['/sandbox/project/odd']);

        expectFailure(result, exitCode: 1, message: '--target');
      });

      test('an explicit --target still requires an eligible root', () async {
        final result = await run(['/sandbox/missing', '--target', 'generic']);

        expectFailure(result, exitCode: 1);
      });
    });

    group('verdicts', () {
      test('validates an intact detected portable package', () async {
        final root = _emitPackage(fs, target: PluginTarget.portable);

        final result = expectSuccess(await run([root]));

        expect(result.output, contains('plugin validate: valid'));
        expect(result.output, contains('target: generic (detected)'));
        expect(result.output, contains('manifestName: demo-plugin'));
        expect(result.output, contains('skills: 1'));
        expect(result.output, contains('skills/reviewer'));
        expect(result.output, contains('mcpServers: 2'));
        expect(result.output, contains('diagnostics: none'));
      });

      test('detects claude and antigravity without --target', () async {
        for (final target in <PluginTarget>[
          PluginTarget.claude,
          PluginTarget.antigravity,
        ]) {
          final root = _emitPackage(fs, target: target);

          final result = expectSuccess(await run([root]));

          expect(
            result.output,
            contains('target: ${target.spelling} (detected)'),
            reason: target.name,
          );
        }
      });

      test('displays inventoried agents in text and json reports', () async {
        final root = _emitPackage(fs, target: PluginTarget.claude);
        _writeText(
          fs,
          '$root/agents/review/security.md',
          '---\nname: audit\ndescription: Audits changes.\n---\nBody.\n',
        );

        final text = expectSuccess(await run([root]));
        expect(text.output, contains('agents: 1'));
        expect(text.output, contains('agents/review/security.md'));

        final jsonResult = expectSuccess(await run([root, '--format', 'json']));
        final envelope = jsonDecode(jsonResult.output!) as Map<String, Object?>;
        final agents =
            (envelope['data']! as Map<String, Object?>)['agents']! as List;
        expect(agents.single, <String, Object?>{
          'name': 'review:audit',
          'path': 'agents/review/security.md',
          'layout': 'nested',
        });
      });

      test('honors an explicit --target over detection', () async {
        final root = _emitPackage(fs, target: PluginTarget.claude);

        final result = expectSuccess(await run([root, '--target', 'claude']));

        expect(result.output, contains('target: claude'));
        expect(result.output, isNot(contains('(detected)')));
      });

      test(
        'a mismatched explicit --target is a verdict, not a guess',
        () async {
          // The claude package carries .claude-plugin/, so the root is
          // eligible; validating it as portable reports manifest diagnostics.
          final root = _emitPackage(fs, target: PluginTarget.claude);

          final failure = expectFailure(
            await run([root, '--target', 'generic']),
            exitCode: 2,
          );

          expect(failure.message, contains('PLUGIN_MANIFEST_MISSING'));
        },
      );

      test(
        'reports every diagnostic and exits 2 on an invalid package',
        () async {
          final root = _emitPackage(fs, target: PluginTarget.portable);
          // Corrupt the emitted manifest while keeping the detectable
          // $schema: an invalid name plus an unknown top-level field.
          _writeJson(fs, '$root/plugin.json', <String, Object?>{
            r'$schema': portablePluginManifestSchema,
            'name': 'Demo_Plugin',
            'bogus': 1,
          });

          final failure = expectFailure(await run([root]), exitCode: 2);

          expect(failure.message, contains('plugin validate: invalid'));
          expect(failure.message, contains('PLUGIN_NAME_INVALID'));
          expect(failure.message, contains('PLUGIN_MANIFEST_UNKNOWN_FIELD'));
          // Diagnostics carry their package-relative path.
          expect(failure.message, contains('plugin.json'));
          // The failure payload travels on stderr: no stdout output.
          expect((failure).output, isNull);
        },
      );

      test('--format json emits the versioned envelope', () async {
        final root = _emitPackage(fs, target: PluginTarget.antigravity);

        final result = expectSuccess(await run([root, '--format', 'json']));

        final envelope = jsonDecode(result.output!) as Map<String, Object?>;
        expect(envelope['schemaVersion'], 1);
        expect(envelope['command'], 'plugin validate');
        expect(envelope['outcome'], 'valid');
        final data = envelope['data']! as Map<String, Object?>;
        expect(data['target'], 'antigravity');
        expect(data['targetSource'], 'detected');
        expect(data['valid'], isTrue);
        expect(data['manifestName'], 'demo-plugin');
        expect((data['skills']! as List), hasLength(1));
        expect(data['mcp'], <String, Object?>{
          'state': 'nonEmpty',
          'servers': <String>['local-tools', 'web'],
        });
        expect(data['diagnostics'], isEmpty);
        final diagnostics = envelope['diagnostics']! as List;
        expect(diagnostics.single, containsPair('severity', 'info'));
      });

      test('--format json failure carries the same envelope payload', () async {
        final root = _emitPackage(fs, target: PluginTarget.portable);
        _writeJson(fs, '$root/plugin.json', <String, Object?>{
          r'$schema': portablePluginManifestSchema,
          'name': 'Demo_Plugin',
        });

        final failure = expectFailure(
          await run([root, '--format', 'json']),
          exitCode: 2,
        );

        final envelope = jsonDecode(failure.message) as Map<String, Object?>;
        expect(envelope['outcome'], 'invalid');
        final data = envelope['data']! as Map<String, Object?>;
        expect(data['valid'], isFalse);
        final diagnostics = data['diagnostics']! as List;
        expect(
          diagnostics.map((d) => (d as Map)['code']),
          contains('PLUGIN_NAME_INVALID'),
        );
      });

      test('resolves a relative package directory from the cwd', () async {
        _emitPackage(fs, target: PluginTarget.portable);

        final result = expectSuccess(await run(['demo-plugin-portable']));

        expect(result.output, contains('target: generic'));
      });

      test('accepts a trailing path separator on the root', () async {
        final root = _emitPackage(fs, target: PluginTarget.portable);

        final result = expectSuccess(await run(['$root/']));

        expect(result.output, contains('plugin validate: valid'));
      });

      test('validation writes nothing inside or outside the package', () async {
        final root = _emitPackage(fs, target: PluginTarget.claude);
        _writeText(
          fs,
          '$root/agents/reviewer.md',
          '---\nname: reviewer\ndescription: Reviews changes.\n---\nBody.\n',
        );
        final before = _snapshot(fs, root);
        final sandboxBefore = _snapshot(fs, '/sandbox');

        expectSuccess(await run([root]));
        expectSuccess(await run([root, '--format', 'json']));

        expect(_snapshot(fs, root), before);
        expect(_snapshot(fs, '/sandbox'), sandboxBefore);
      });

      test(
        'a warning-only package still exits 0 and lists the warning',
        () async {
          final root = _emitPackage(
            fs,
            target: PluginTarget.portable,
            source: PluginPackageSource(
              metadata: const PluginMetadata(name: 'demo-plugin'),
            ),
          );
          // A skills/ child without SKILL.md is an advisory, not an error.
          _writeText(fs, '$root/skills/not-a-skill/notes.txt', 'x');

          final result = expectSuccess(await run([root]));

          expect(result.output, contains('PLUGIN_SKILL_MARKER_MISSING'));
          expect(result.output, contains('[warning]'));
        },
      );
    });
  });

  group('golden round-trip', () {
    for (final target in PluginTarget.values) {
      test(
        'emitted ${target.name} package validates intact and detects',
        () async {
          final root = _emitPackage(fs, target: target);

          // Explicit target: zero diagnostics, exit 0.
          final explicit = expectSuccess(
            await run([root, '--target', target.spelling]),
          );
          expect(explicit.output, contains('plugin validate: valid'));
          expect(explicit.output, contains('diagnostics: none'));

          // Detection selects the same target without --target.
          final detected = expectSuccess(await run([root]));
          expect(
            detected.output,
            contains('target: ${target.spelling} (detected)'),
          );
        },
      );

      test(
        'minimal name-only ${target.name} package validates intact',
        () async {
          final root = _emitPackage(
            fs,
            target: target,
            source: PluginPackageSource(
              metadata: PluginMetadata(name: 'solo-${target.name}'),
            ),
            name: 'solo-${target.name}',
          );

          final result = expectSuccess(await run([root]));

          expect(result.output, contains('plugin validate: valid'));
          expect(result.output, contains('manifestName: solo-${target.name}'));
          expect(result.output, contains('skills: 0'));
          expect(result.output, contains('mcpServers: 0'));
        },
      );
    }

    test('corrupted golden variants produce their diagnostic codes', () async {
      // Each corrupted variant is run with --format json so the exact,
      // ordered diagnostic code list is asserted — not just presence.
      Future<List<Object?>> diagnosticCodes(
        String root,
        List<String> args,
      ) async {
        final failure = expectFailure(
          await run([root, '--format', 'json', ...args]),
          exitCode: 2,
        );
        final envelope = jsonDecode(failure.message) as Map<String, Object?>;
        expect(envelope['outcome'], 'invalid');
        final data = envelope['data']! as Map<String, Object?>;
        expect(data['valid'], isFalse);
        return (data['diagnostics']! as List)
            .map((d) => (d as Map<String, Object?>)['code'])
            .toList();
      }

      // A manifest without $schema is undetectable, so the explicit
      // --target is what reaches the validator verdict.
      final portable = _emitPackage(fs, target: PluginTarget.portable);
      _writeJson(fs, '$portable/plugin.json', <String, Object?>{
        'name': 'demo-plugin',
      });
      expect(
        await diagnosticCodes(portable, const <String>['--target', 'generic']),
        <Object?>['PLUGIN_SCHEMA_MISSING'],
      );

      final claude = _emitPackage(fs, target: PluginTarget.claude);
      _writeJson(fs, '$claude/.claude-plugin/plugin.json', <String, Object?>{
        r'$schema': _claudeSchema,
        'name': 'Not_Kebab',
      });
      expect(await diagnosticCodes(claude, const <String>[]), <Object?>[
        'PLUGIN_NAME_INVALID',
      ]);

      final antigravity = _emitPackage(fs, target: PluginTarget.antigravity);
      _writeJson(fs, '$antigravity/plugin.json', <String, Object?>{
        r'$schema': _antigravitySchema,
        'name': 'demo.plugin',
      });
      expect(await diagnosticCodes(antigravity, const <String>[]), <Object?>[
        'PLUGIN_NAME_INVALID',
      ]);
    });
  });

  group('linked roots', () {
    // Links need the real filesystem; MemoryFileSystem link semantics are
    // covered by the detection unit tests.
    late String sandbox;
    late LocalFileSystem localFs;
    late MambaExecutor<MambaExecutionResult> localExecutor;

    setUp(() {
      sandbox = createTrustedTempPathSync('plugin_validate_cli_');
      localFs = const LocalFileSystem();
      localExecutor = createExecutor(fileSystem: localFs).fake();
    });

    tearDown(() {
      Directory(sandbox).deleteSync(recursive: true);
    });

    test('a linked package root is a usage refusal, not a verdict', () async {
      final target = p.join(sandbox, 'real-package');
      Directory(target).createSync();
      File(p.join(target, 'plugin.json'))
          .writeAsStringSync('{"name": "demo-plugin"}');
      final alias = p.join(sandbox, 'linked-package');
      Link(alias).createSync(target);

      final result = await localExecutor.execute(['plugin', 'validate', alias]);

      expectFailure(result, exitCode: 1, message: 'link');
    });
  }, tags: ['host-integration']);
}
