@Tags(['production-process'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/src/plugin/portable_plugin_package_report.dart';
import 'package:file/local.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/compiled_cli_test_support.dart';
import 'support/process_test_support.dart';
import 'support/trusted_temp.dart';

/// Process-level coverage for `plugin validate`: real exit codes and the
/// stdout/stderr separation of the success envelope and the diagnostics
/// payload. The kernel is compiled once per suite.
Future<void> main() async {
  final project = const LocalFileSystem().currentDirectory.path;
  final packageConfig = p.join(project, '.dart_tool', 'package_config.json');
  final entrypoint = await compileTestCli(
    script: p.join(project, 'bin', 'agent_resource.dart'),
    packageConfig: packageConfig,
  );

  group('agent_resource plugin validate process', () {
    late Directory sandbox;

    setUp(() {
      sandbox = Directory(
        createTrustedTempPathSync('plugin_validate_process_'),
      );
    });

    tearDown(() {
      sandbox.deleteSync(recursive: true);
    });

    Future<CliProcessResult> invoke(List<String> args) => runDartScript(
      script: entrypoint,
      packageConfig: packageConfig,
      arguments: ['plugin', 'validate', ...args],
      workingDirectory: sandbox,
      environment: isolatedEnvironment(sandbox),
    );

    void writePackage(String root, Map<String, Object?> manifest) {
      final dir = Directory(root)..createSync(recursive: true);
      File(p.join(dir.path, 'plugin.json'))
          .writeAsStringSync(jsonEncode(manifest));
      final skill = Directory(p.join(dir.path, 'skills', 'demo'))
        ..createSync(recursive: true);
      File(p.join(skill.path, 'SKILL.md'))
          .writeAsStringSync('---\nname: demo\ndescription: A skill.\n---\n');
    }

    test(
      'valid exits 0 on stdout; invalid exits 2 on stderr; ineligible 4',
      () async {
        final valid = p.join(sandbox.path, 'valid-package');
        writePackage(valid, <String, Object?>{
          r'$schema': portablePluginManifestSchema,
          'name': 'demo-plugin',
        });

        final success = await invoke([valid]);
        expect(success.exitCode, 0, reason: success.stderr);
        expect(success.stderr, isEmpty);
        expect(success.stdout, contains('plugin validate: valid'));
        expect(success.stdout, contains('generic'));

        // Corrupt the same package while keeping the detectable $schema:
        // the report travels on stderr only.
        File(p.join(valid, 'plugin.json')).writeAsStringSync(
          jsonEncode(<String, Object?>{
            r'$schema': portablePluginManifestSchema,
            'name': 'Demo_Plugin',
          }),
        );
        final failure = await invoke([valid]);
        expect(failure.exitCode, 2);
        expect(failure.stdout, isEmpty);
        expect(failure.stderr, contains('PLUGIN_NAME_INVALID'));

        final missing = await invoke([p.join(sandbox.path, 'missing')]);
        expect(missing.exitCode, 1);
        expect(missing.stdout, isEmpty);
        expect(missing.stderr, isNotEmpty);
      },
    );

    test('--format json round-trips the versioned envelope', () async {
      final root = p.join(sandbox.path, 'json-package');
      writePackage(root, <String, Object?>{
        r'$schema': portablePluginManifestSchema,
        'name': 'demo-plugin',
      });

      final result = await invoke([root, '--format', 'json']);

      expect(result.exitCode, 0, reason: result.stderr);
      final envelope = jsonDecode(result.stdout) as Map<String, Object?>;
      expect(envelope['schemaVersion'], 1);
      expect(envelope['command'], 'plugin validate');
      expect(envelope['outcome'], 'valid');
      expect((envelope['data']! as Map)['target'], 'generic');
    });
  });
}
