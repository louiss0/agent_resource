import 'dart:convert';

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/src/plugin/portable_plugin_package_report.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:test/test.dart';

void main() {
  group('agent_resource pack discover --type plugin', () {
    late fslib.FileSystem fs;
    late fslib.Directory sandbox;
    late fslib.Directory project;
    late fslib.Directory home;
    late String sourceRoot;

    void writeText(String path, String content) => fs.file(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(content);

    setUp(() {
      fs = MemoryFileSystem(style: FileSystemStyle.posix);
      sandbox = fs.directory('/pack-plugin-discover')..createSync();
      fs.currentDirectory = sandbox;
      project = fs.directory(fs.path.join(sandbox.path, 'project'))
        ..createSync(recursive: true);
      home = fs.directory(fs.path.join(sandbox.path, 'home'))
        ..createSync(recursive: true);
      sourceRoot = fs.path.join(sandbox.path, 'source');
      writeText(fs.path.join(project.path, 'agent-resources.toml'), '''
schema_version = 1
[cli.install]
targets = ["claude"]
[packs."local/demo".source]
kind = "local"
path = "../source"
[packs."local/demo".update]
track = { kind = "local" }
''');
      writeText(
        fs.path.join(sourceRoot, 'review-kit', 'plugin.json'),
        jsonEncode(<String, Object?>{
          r'$schema': portablePluginManifestSchema,
          'name': 'review-kit',
        }),
      );
      writeText(
        fs.path.join(sourceRoot, 'broken-kit', 'plugin.json'),
        '{"name": "Not Valid"}',
      );
      writeText(
        fs.path.join(sourceRoot, 'skills', 'standalone', 'SKILL.md'),
        '---\nname: standalone\ndescription: A skill.\n---\n# standalone\n',
      );
    });

    List<String> invocation(String format) => <String>[
      'pack',
      'discover',
      'local/demo',
      '--type',
      'plugin',
      '--scope',
      'project',
      '--cwd',
      '${project.path}/',
      '--config',
      fs.path.join(project.path, 'agent-resources.toml'),
      '--project-root',
      '${project.path}/',
      '--home',
      '${home.path}/',
      '--state-dir',
      '/sandbox/state/',
      '--format',
      format,
    ];

    Future<String> run(String format) async {
      final result = await createExecutor(fileSystem: fs)
          .fake()
          .execute(invocation(format));
      expect(
        result,
        isA<MambaSuccessResult>().having(
          (value) => value.exitCode,
          'exit code',
          0,
        ),
        reason: result is MambaFailureResult ? result.message : null,
      );
      return (result as MambaSuccessResult).output!;
    }

    test('the JSON envelope lists only Plugin candidates with their '
        'package validation', () async {
      final envelope = jsonDecode(await run('json')) as Map<String, Object?>;

      expect(envelope['operation'], 'pack.discover');
      expect(envelope['outcome'], 'discovered');
      expect(envelope['types'], <String>['plugin']);
      final candidates = (envelope['candidates']! as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(candidates.map((candidate) => candidate['id']), [
        'broken-kit',
        'review-kit',
      ]);
      expect(candidates.map((candidate) => candidate['kind']).toSet(), {
        'plugin',
      });
      final broken = candidates.first['plugin']! as Map<String, Object?>;
      expect(broken['valid'], isFalse);
      expect(broken['root'], 'broken-kit');
      final brokenPackage = broken['package']! as Map<String, Object?>;
      expect(brokenPackage['diagnostics'], isNotEmpty);
      final review = candidates.last['plugin']! as Map<String, Object?>;
      expect(review['valid'], isTrue);
      expect(review['manifestName'], 'review-kit');
      expect(review['root'], 'review-kit');
    });

    test('the text report renders each Plugin candidate and its package '
        'diagnostics', () async {
      final output = await run('text');

      expect(
        output,
        contains(
          'plugin review-kit name=review-kit '
          'package=valid',
        ),
      );
      expect(output, contains('plugin broken-kit name=- package=invalid'));
      expect(output, contains('  package[PLUGIN_'));
      expect(output, isNot(contains('standalone')));
      expect(fs.directory('/sandbox/state').existsSync(), isFalse);
    });
  });
}
