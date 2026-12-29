import 'package:agent_resource/src/diagnostics/app_diagnostics.dart';
import 'package:logsmith/logsmith.dart';
import 'package:agent_resource/src/installation/resource_catalog.dart';
import 'package:agent_resource/src/services/acquisition_service.dart';
import 'package:file/memory.dart';
import 'package:file/file.dart' as fs;
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  group('AcquisitionService memory filesystem', () {
    late MemoryFileSystem fileSystem;
    late fs.Directory sandbox;

    setUp(() {
      fileSystem = MemoryFileSystem(style: FileSystemStyle.posix);
      sandbox = fileSystem.directory('/sandbox')..createSync();
    });

    AcquisitionRequest request(
      String locator, {
      String? subpath,
      String? ref,
      AcquisitionSourceKind? sourceKind,
      Duration deadline = acquisitionDeadline,
    }) => AcquisitionRequest(
      locator: locator,
      cwd: sandbox.path,
      resourceType: CatalogResourceType.skill,
      subpath: subpath,
      ref: ref,
      sourceKind: sourceKind,
      deadline: deadline,
    );

    test(
      'selects a local collection root without scanning or cleanup',
      () async {
        final collection = fileSystem.directory(
          fileSystem.path.join(sandbox.path, 'collection'),
        )..createSync();
        fileSystem
            .file(fileSystem.path.join(collection.path, sourceConfigFileName))
            .writeAsStringSync('schema_version = 1\n');
        final nested = fileSystem.directory(
          fileSystem.path.join(collection.path, 'nested'),
        )..createSync();
        fileSystem
            .file(fileSystem.path.join(nested.path, 'sentinel.txt'))
            .writeAsStringSync('unchanged');

        final workspace = await AcquisitionService(fileSystem: fileSystem)
            .acquire(
              request(
                'collection',
                sourceKind: AcquisitionSourceKind.collection,
              ),
            );
        await workspace.close();

        expect(workspace.selectedRoot, collection.path);
        expect(workspace.provenance.kind, AcquisitionLocatorKind.local);
        expect(workspace.provenance.requestedLocator, 'collection');
        expect(workspace.provenance.durableLocalDirectory, isTrue);
        expect(workspace.provenance.temporary, isFalse);
        expect(nested.existsSync(), isTrue);
        expect(
          fileSystem
              .file(fileSystem.path.join(nested.path, 'sentinel.txt'))
              .readAsStringSync(),
          'unchanged',
        );
      },
    );

    test('captures a value-free acquisition envelope', () async {
      final records = <Record>[];
      final log = AppDiagnostics.capturing(records.add, verbosity: 1);
      fileSystem.directory('/sandbox/collection').createSync();
      final workspace = await AcquisitionService(
        fileSystem: fileSystem,
        log: log,
      ).acquire(request('collection'));
      await workspace.close();

      expect(records.map((record) => record.attrs['event']), [
        'acquisition.started',
        'acquisition.source.classified',
        'acquisition.local.validation_completed',
        'acquisition.completed',
      ]);
      expect(records.first.attrs['operation'], 'install');
      expect(records.first.attrs['source_kind'], 'unknown');
      expect(records.last.attrs['source_kind'], 'local');
      expect(records.last.attrs['duration_ms'], isNonNegative);
      expect(records.toString(), isNot(contains('sentinel')));
    });

    test('captures sanitized acquisition failure categories', () async {
      final records = <Record>[];
      final log = AppDiagnostics.capturing(records.add, verbosity: 1);

      await expectLater(
        AcquisitionService(
          fileSystem: fileSystem,
          log: log,
        ).acquire(request('./missing/private-source')),
        throwsA(isA<MambaException>()),
      );

      expect(records.map((record) => record.attrs['event']), [
        'acquisition.started',
        'acquisition.source.classified',
        'acquisition.local.validation_refused',
        'acquisition.failed',
      ]);
      expect(records.last.level, Level.error);
      expect(records.last.attrs['failure_category'], 'invalid_input');
      expect(records.last.attrs['duration_ms'], isNonNegative);
      expect(records.toString(), isNot(contains('private-source')));
    });

    test(
      'captures local staging and cleanup without resource content',
      () async {
        final records = <Record>[];
        final log = AppDiagnostics.capturing(records.add, verbosity: 2);
        final marker = fileSystem.file('/sandbox/private-resource.md')
          ..writeAsStringSync('secret resource body');
        final workspace = await AcquisitionService(
          fileSystem: fileSystem,
          log: log,
        ).acquire(request(marker.path));
        final staged = workspace.selectedFile!;
        await workspace.close();

        final stagedEvent = records.singleWhere(
          (record) =>
              record.attrs['event'] == 'acquisition.local.staging_completed',
        );
        expect(stagedEvent.level, Level.debug);
        expect(stagedEvent.attrs['bytes'], 'secret resource body'.length);
        expect(stagedEvent.attrs['duration_ms'], isNonNegative);
        expect(
          records
              .singleWhere(
                (record) =>
                    record.attrs['event'] == 'acquisition.cleanup.completed',
              )
              .attrs['location_kind'],
          'temporary',
        );
        expect(fileSystem.file(staged).existsSync(), isFalse);
        expect(records.toString(), isNot(contains('secret resource body')));
        expect(records.toString(), isNot(contains('private-resource')));
      },
    );

    test('applies an explicit subpath and refuses traversal', () async {
      fileSystem
          .directory(
            fileSystem.path.join(sandbox.path, 'repo', 'skills', 'review'),
          )
          .createSync(recursive: true);
      final workspace = await AcquisitionService(fileSystem: fileSystem)
          .acquire(request('repo', subpath: 'skills/review'));
      expect(
        workspace.selectedRoot,
        fileSystem.path.join(sandbox.path, 'repo', 'skills', 'review'),
      );
      await workspace.close();

      for (final subpath in [
        '../outside',
        '/absolute',
        r'..\outside',
        'missing',
      ]) {
        expect(
          () =>
              AcquisitionService(fileSystem: fileSystem)
                  .acquire(request('repo', subpath: subpath)),
          throwsA(isA<MambaException>()),
        );
      }
    });

    test('retains direct-file boundaries and refuses a subpath', () async {
      final marker = fileSystem.file(
        fileSystem.path.join(sandbox.path, 'SKILL.md'),
      )..writeAsStringSync('---\nname: review\ndescription: Reviews.\n---\n');
      final workspace = await AcquisitionService(fileSystem: fileSystem)
          .acquire(
            request(marker.path, sourceKind: AcquisitionSourceKind.resource),
          );
      expect(workspace.selectedFile, isNot(marker.path));
      expect(workspace.selectedRoot, isNot(sandbox.path));
      expect(workspace.provenance.directFile, isTrue);
      expect(workspace.provenance.durableLocalDirectory, isFalse);
      final staged = workspace.selectedFile!;
      await workspace.close();
      expect(marker.existsSync(), isTrue);
      expect(fileSystem.file(staged).existsSync(), isFalse);

      expect(
        () =>
            AcquisitionService(fileSystem: fileSystem)
                .acquire(request(marker.path, subpath: 'sibling')),
        throwsA(isA<MambaException>()),
      );
    });

    test(
      'prefers existing relative paths and explicit paths over shorthand',
      () async {
        final local = fileSystem.directory(
          fileSystem.path.join(sandbox.path, 'example', 'repository'),
        )..createSync(recursive: true);
        for (final locator in ['example/repository', './example/repository']) {
          final workspace = await AcquisitionService(fileSystem: fileSystem)
              .acquire(request(locator));
          expect(workspace.provenance.kind, AcquisitionLocatorKind.local);
          expect(workspace.selectedRoot, local.path);
          await workspace.close();
        }
        await expectLater(
          AcquisitionService(fileSystem: fileSystem)
              .acquire(request('./missing/repository')),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('does not exist'),
            ),
          ),
        );
      },
    );

    test('rejects refs for local sources before any writes', () {
      expect(
        () =>
            AcquisitionService(fileSystem: fileSystem)
                .acquire(request('.', ref: 'main')),
        throwsA(
          isA<MambaException>()
              .having((error) => error.exitCode, 'status', 1)
              .having((error) => error.message, 'message', contains('--ref')),
        ),
      );
      expect(
        fileSystem
            .directory(fileSystem.path.join(sandbox.path, '.agent-resource'))
            .existsSync(),
        isFalse,
      );
    });
  });
}
