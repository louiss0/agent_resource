import 'dart:convert';

import 'package:agent_resource/src/pack/pack_models.dart';
import 'package:agent_resource/src/plugin/portable_plugin_package_report.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/services/pack_lifecycle_service.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  group('PackLifecycleService Plugin discovery', () {
    late fslib.FileSystem fs;
    late fslib.Directory sandbox;
    late fslib.Directory project;
    late fslib.Directory home;
    late fslib.Directory source;

    void writeConfig({String discovery = ''}) {
      fs
          .file(fs.path.join(project.path, 'agent-resources.toml'))
          .writeAsStringSync('''
schema_version = 1
[cli.install]
targets = ["claude"]
[packs."local/demo".source]
kind = "local"
path = "../source"
[packs."local/demo".update]
track = { kind = "local" }
$discovery''');
    }

    setUp(() {
      fs = MemoryFileSystem(style: FileSystemStyle.posix);
      sandbox = fs.directory('/sandbox')..createSync();
      project = fs.directory(fs.path.join(sandbox.path, 'project'))
        ..createSync();
      home = fs.directory(fs.path.join(sandbox.path, 'home'))..createSync();
      source = fs.directory(fs.path.join(sandbox.path, 'source'))..createSync();
      writeConfig();
    });

    tearDown(() {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });

    PackDiscoveryRequest request({
      List<PackResourceType> types = const [PackResourceType.plugin],
    }) => PackDiscoveryRequest(
      pack: 'local/demo',
      types: types,
      processWorkingDirectory: sandbox.path,
      environment: {
        'HOME': home.path,
        'USERPROFILE': home.path,
        'APPDATA': fs.path.join(home.path, 'AppData', 'Roaming'),
        'LOCALAPPDATA': fs.path.join(home.path, 'AppData', 'Local'),
      },
      scope: LifecycleScope.project,
      cwd: project.path,
      projectRoot: project.path,
      home: home.path,
    );

    String at(String relative) =>
        fs.path.joinAll([source.path, ...relative.split('/')]);

    void writePlugin(String relative, {String? name}) {
      fs.file(fs.path.join(at(relative), 'plugin.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            r'$schema': portablePluginManifestSchema,
            'name': name ?? fs.path.basename(at(relative)),
          }),
        );
    }

    void writeBrokenPlugin(String relative) {
      fs.file(fs.path.join(at(relative), 'plugin.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('{"name": "Not Valid"}');
    }

    void writeSkill(String relative) {
      final name = fs.path.basename(at(relative));
      fs.file(fs.path.join(at(relative), 'SKILL.md'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '---\nname: $name\ndescription: A skill.\n---\n# $name\n',
        );
    }

    void writeCatalog(String content) {
      fs
          .file(fs.path.join(source.path, 'agent-resources.toml'))
          .writeAsStringSync(content);
    }

    List<String> snapshot() => [
      for (final entity in sandbox.listSync(
        recursive: true,
        followLinks: false,
      ))
        entity is fslib.File
            ? '${entity.path}:${entity.readAsStringSync()}'
            : entity.path,
    ]..sort();

    test(
      'catalog-less discovery inventories root children without writes',
      () async {
        writePlugin('review-kit');
        writePlugin('ship-kit');
        writeBrokenPlugin('broken-kit');
        writePlugin('group/deep-kit');
        writeSkill('skills/standalone');
        final service = PackLifecycleService.withDependencies(fileSystem: fs);
        final before = snapshot();

        final report = await service.discover(request());

        expect(snapshot(), before);
        expect(report.types, ['plugin']);
        expect(report.candidates.map((candidate) => candidate.id), [
          'broken-kit',
          'review-kit',
          'ship-kit',
        ]);
        expect(
          report.candidates.map((candidate) => candidate.kind.name).toSet(),
          {'plugin'},
        );
        final review = report.candidates[1];
        expect(review.path, at('review-kit'));
        expect(review.plugin!.manifestName, 'review-kit');
        expect(review.plugin!.valid, isTrue);
        final broken = report.candidates.first;
        expect(broken.plugin!.valid, isFalse);
        expect(broken.plugin!.manifestName, isNull);
      },
    );

    test('the operator-chosen discovery root bounds the inventory', () async {
      writeConfig(
        discovery: '''
[packs."local/demo".discovery]
plugins_directory = "vendor"
''',
      );
      writePlugin('review-kit');
      writePlugin('vendor/ship-kit');
      final service = PackLifecycleService.withDependencies(fileSystem: fs);

      final report = await service.discover(request());

      expect(report.candidates.map((candidate) => candidate.id), [
        'vendor/ship-kit',
      ]);
    });

    test('a declared Plugin catalog is the whole inventory', () async {
      writeCatalog('''
schema_version = 1
[[catalog.plugins]]
path = "vendor/review-kit"
''');
      writePlugin('vendor/review-kit');
      writePlugin('ship-kit');
      final service = PackLifecycleService.withDependencies(fileSystem: fs);

      final report = await service.discover(request());

      expect(report.candidates.map((candidate) => candidate.id), [
        'vendor/review-kit',
      ]);
    });

    test('a declared catalog refuses a chosen discovery root', () async {
      writeConfig(
        discovery: '''
[packs."local/demo".discovery]
plugins_directory = "vendor"
''',
      );
      writeCatalog('''
schema_version = 1
[catalog]
plugins = []
''');
      final service = PackLifecycleService.withDependencies(fileSystem: fs);

      await expectLater(
        service.discover(request()),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('declared Pack catalog'),
          ),
        ),
      );
    });

    test('untyped discovery never selects Plugins', () async {
      writePlugin('review-kit');
      final service = PackLifecycleService.withDependencies(fileSystem: fs);

      final report = await service.discover(request(types: const []));

      expect(
        packDefaultResourceTypes,
        isNot(contains(PackResourceType.plugin)),
      );
      expect(report.types, isNot(contains('plugin')));
      expect(
        report.candidates.where((candidate) => candidate.plugin != null),
        isEmpty,
      );
    });

    test('Plugin discovery refuses to combine with other types', () async {
      writePlugin('review-kit');
      final service = PackLifecycleService.withDependencies(fileSystem: fs);

      await expectLater(
        service.discover(
          request(
            types: const [PackResourceType.plugin, PackResourceType.skill],
          ),
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exitCode',
            PackProcessStatus.invalidInput.code,
          ),
        ),
      );
    });

    test(
      'Plugin lifecycle operations beyond install are not available yet',
      () async {
        writePlugin('review-kit');
        final service = PackLifecycleService.withDependencies(fileSystem: fs);
        final before = snapshot();

        await expectLater(
          service.execute(
            PackLifecycleRequest(
              operation: PackOperation.update,
              resourceType: PackResourceType.plugin,
              resourceTypes: const [PackResourceType.plugin],
              pack: 'local/demo',
              processWorkingDirectory: sandbox.path,
              scope: LifecycleScope.project,
              cwd: project.path,
              projectRoot: project.path,
              home: home.path,
              yes: true,
            ),
          ),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('pack discover --type plugin'),
            ),
          ),
        );
        expect(snapshot(), before);
      },
    );

    test('the JSON report carries the root, name and validation', () async {
      writePlugin('review-kit');
      writeBrokenPlugin('broken-kit');
      final service = PackLifecycleService.withDependencies(fileSystem: fs);

      final report = await service.discover(request());
      final document =
          jsonDecode(jsonEncode(report.toJson())) as Map<String, Object?>;

      expect(document['operation'], 'pack.discover');
      expect(document['types'], ['plugin']);
      final candidates = (document['candidates'] as List)
          .cast<Map<String, Object?>>();
      expect(candidates.map((candidate) => candidate['id']), [
        'broken-kit',
        'review-kit',
      ]);
      final review = candidates.last;
      expect(review['kind'], 'plugin');
      expect(review['form'], 'portablePlugin');
      final plugin = review['plugin'] as Map<String, Object?>;
      expect(plugin['root'], 'review-kit');
      expect(plugin['manifestName'], 'review-kit');
      expect(plugin['valid'], isTrue);
      expect((plugin['package'] as Map)['specificationVersion'], '1.0.0');
      final broken = candidates.first['plugin'] as Map<String, Object?>;
      expect(broken['valid'], isFalse);
      expect((broken['package'] as Map)['diagnostics'], isNotEmpty);
      expect(document['summary'], containsPair('total', 2));
    });

    test('the text report names each root, name and validation', () async {
      writePlugin('review-kit');
      writeBrokenPlugin('broken-kit');
      final service = PackLifecycleService.withDependencies(fileSystem: fs);

      final report = await service.discover(request());
      final lines = report.renderText().split('\n');

      expect(lines, contains('  types: plugin'));
      expect(
        lines,
        contains('plugin review-kit name=review-kit package=valid'),
      );
      expect(lines, contains('plugin broken-kit name=- package=invalid'));
      expect(lines.where((line) => line.startsWith('  package[')), isNotEmpty);
      expect(lines.last, 'summary: 2 candidate(s)');
    });
  });
}
