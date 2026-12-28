import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/src/diagnostics/app_diagnostics.dart';
import 'package:logsmith/logsmith.dart';
import 'package:agent_resource/src/installation/resource_catalog.dart';
import 'package:archive/archive.dart';
import 'package:agent_resource/src/services/acquisition_service.dart';
import 'package:crypto/crypto.dart';
import 'package:file/memory.dart';
import 'package:file/file.dart' as fs;
import 'package:mamba/mamba.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/trusted_temp.dart';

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

  group('AcquisitionService host integration', () {
    late Directory sandbox;

    setUp(() async {
      sandbox = Directory(await createTrustedTempPath('acquisition-local-'));
    });

    tearDown(() async {
      if (sandbox.existsSync()) await sandbox.delete(recursive: true);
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

    test('does not follow a Git HTTPS downgrade to plaintext', () async {
      final fixture = await _GitFixture.create(sandbox);
      File(p.join(fixture.repository.path, 'SKILL.md'))
          .writeAsStringSync('---\nname: review\ndescription: Fixture.\n---\n');
      fixture
        ..run(['add', 'SKILL.md'])
        ..run(['commit', '-m', 'fixture'])
        ..publish();
      await fixture.serve();
      addTearDown(fixture.dispose);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var plaintextRequests = 0;
      server.listen((request) {
        plaintextRequests++;
        request.response.statusCode = HttpStatus.notFound;
        request.response.close();
      });
      addTearDown(server.close);
      final redirect = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      redirect.listen((request) {
        final target = Uri.parse(
          'http://127.0.0.1:${server.port}${request.uri.path}',
        ).replace(query: request.uri.query);
        request.response.redirect(target, status: HttpStatus.found);
      });
      addTearDown(redirect.close);

      await expectLater(
        AcquisitionService().acquire(
          request('https://localhost:${redirect.port}/repo.git'),
        ),
        throwsA(isA<MambaException>()),
      );
      expect(plaintextRequests, 0);
    }, timeout: const Timeout(Duration(seconds: 30)));

    test(
      'materializes an immutable Git revision without running source helpers',
      () async {
        final fixture = await _GitFixture.create(sandbox);
        final marker = p.join(sandbox.path, 'source-hook-ran');
        File(p.join(fixture.repository.path, '.git', 'hooks', 'post-checkout'))
            .writeAsStringSync('#!/bin/sh\ntouch "$marker"\n');
        File(p.join(fixture.repository.path, '.gitattributes'))
            .writeAsStringSync('*.txt filter=source\n');
        File(p.join(fixture.repository.path, 'review.txt'))
            .writeAsStringSync('selected revision\n');
        fixture
          ..run(<String>['add', '.'])
          ..run(<String>['commit', '-m', 'selected']);
        final commit = fixture.run(<String>['rev-parse', 'HEAD']).trim();
        File(p.join(fixture.repository.path, 'review.txt'))
            .writeAsStringSync('wrong revision\n');
        fixture
          ..run(<String>['add', '.'])
          ..run(<String>['commit', '-m', 'later']);
        fixture.run(<String>['config', 'core.hooksPath', 'hooks']);
        fixture.run(<String>[
          'config',
          'filter.source.clean',
          'touch "$marker"',
        ]);
        fixture.run(<String>[
          'config',
          'filter.source.smudge',
          'touch "$marker"',
        ]);
        fixture.run(<String>['config', 'filter.source.required', 'true']);
        fixture.publish();
        await fixture.serve();
        addTearDown(fixture.dispose);

        final records = <Record>[];
        final log = AppDiagnostics.capturing(records.add, verbosity: 2);
        final workspace = await AcquisitionService(log: log)
            .acquire(request(fixture.locator, ref: commit));
        addTearDown(workspace.close);

        expect(
          File(p.join(workspace.selectedRoot, 'review.txt')).readAsStringSync(),
          'selected revision\n',
        );
        expect(workspace.provenance.kind, AcquisitionLocatorKind.git);
        expect(workspace.provenance.requestedRef, commit);
        expect(workspace.provenance.resolvedCommit, commit);
        expect(workspace.provenance.temporary, isTrue);
        expect(File(marker).existsSync(), isFalse);
        expect(
          Directory(p.join(workspace.selectedRoot, '.git')).existsSync(),
          isFalse,
        );
        final events = records.map((record) => record.attrs['event']).toList();
        expect(
          events,
          containsAllInOrder([
            'acquisition.git.staging_started',
            'acquisition.git.fetch_completed',
            'acquisition.git.commit_resolved',
            'acquisition.git.archive_completed',
            'acquisition.archive.extraction_completed',
            'acquisition.git.validation_completed',
            'acquisition.selection.completed',
          ]),
        );
        final extraction = records.singleWhere(
          (record) =>
              record.attrs['event'] ==
              'acquisition.archive.extraction_completed',
        );
        expect(extraction.attrs['bytes'], isNonNegative);
        expect(extraction.attrs['omitted_entries'], 0);
        expect(records.toString(), isNot(contains('selected revision')));
        expect(records.toString(), isNot(contains('--depth=1')));

        await expectLater(
          AcquisitionService(log: log)
              .acquire(request(fixture.locator, ref: 'missing-ref')),
          throwsA(isA<MambaException>()),
        );
        final failure = records.singleWhere(
          (record) => record.attrs['event'] == 'acquisition.git.fetch_failed',
        );
        expect(failure.attrs['phase'], 'fetch');
        expect(failure.attrs['failure_category'], 'process_exit');
        expect(failure.attrs['exit_code'], isNot(0));
        expect(failure.attrs['duration_ms'], isNonNegative);
        expect(
          records.map((record) => record.attrs['event']),
          contains('acquisition.cleanup.completed'),
        );
      },
      timeout: const Timeout(Duration(seconds: 30)),
    );

    test(
      'omits Git symlinks and records their source-relative paths',
      () async {
        final fixture = await _GitFixture.create(sandbox);
        File(p.join(fixture.repository.path, 'ordinary.txt'))
            .writeAsStringSync('safe');
        fixture.run(['add', 'ordinary.txt']);
        final blob = fixture.run(['hash-object', '-w', 'ordinary.txt']).trim();
        fixture.run([
          'update-index',
          '--add',
          '--cacheinfo',
          '120000,$blob,AGENTS.md',
        ]);
        fixture.run([
          'update-index',
          '--add',
          '--cacheinfo',
          '120000,$blob,skills/review/link',
        ]);
        fixture.run(['commit', '-m', 'links']);
        fixture.publish();
        await fixture.serve();
        addTearDown(fixture.dispose);

        final workspace = await AcquisitionService().acquire(
          request(fixture.locator),
        );
        addTearDown(workspace.close);
        expect(
          workspace.omittedLinkPaths,
          unorderedEquals(['AGENTS.md', 'skills/review/link']),
        );
        expect(
          FileSystemEntity.typeSync(
            p.join(workspace.selectedRoot, 'AGENTS.md'),
            followLinks: false,
          ),
          FileSystemEntityType.notFound,
        );
        expect(
          FileSystemEntity.typeSync(
            p.join(workspace.selectedRoot, 'skills', 'review', 'link'),
            followLinks: false,
          ),
          FileSystemEntityType.notFound,
        );
        expect(
          File(p.join(workspace.selectedRoot, 'ordinary.txt'))
              .readAsStringSync(),
          'safe',
        );
      },
      timeout: const Timeout(Duration(seconds: 30)),
    );

    test(
      'downloads one bounded direct file with sanitized digest provenance',
      () async {
        final bytes = utf8.encode('name: review\n');
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) {
          request.response
            ..statusCode = HttpStatus.ok
            ..add(bytes)
            ..close();
        });
        final uri = Uri.parse(
          'http://127.0.0.1:${server.port}/catalog.toml?token=redacted#private',
        );

        final workspace = await AcquisitionService().acquire(
          request(uri.toString(), sourceKind: AcquisitionSourceKind.collection),
        );
        addTearDown(workspace.close);

        expect(workspace.selectedFile, isNotNull);
        expect(await File(workspace.selectedFile!).readAsBytes(), bytes);
        expect(workspace.provenance.kind, AcquisitionLocatorKind.http);
        expect(workspace.provenance.directFile, isTrue);
        expect(
          workspace.provenance.downloadDigest,
          sha256.convert(bytes).toString(),
        );
        expect(
          workspace.provenance.requestedLocator,
          isNot(contains('redacted')),
        );
        expect(
          workspace.provenance.requestedLocator,
          isNot(contains('private')),
        );
        expect(
          () => workspace.resolveOffering(_offering('entry', 'skills/review')),
          throwsA(isA<MambaException>()),
        );
      },
    );

    test(
      'decodes gzip HTTP content encoding before validating bytes',
      () async {
        final bytes = utf8.encode('name: review\n');
        final compressed = GZipEncoder().encode(bytes);
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) {
          request.response
            ..headers.set(HttpHeaders.contentEncodingHeader, 'gzip')
            ..add(compressed)
            ..close();
        });

        final workspace = await AcquisitionService().acquire(
          request(
            'http://127.0.0.1:${server.port}/SKILL.md',
            sourceKind: AcquisitionSourceKind.resource,
          ),
        );
        addTearDown(workspace.close);

        expect(workspace.selectedFile, isNotNull);
        expect(await File(workspace.selectedFile!).readAsBytes(), bytes);
        expect(
          workspace.provenance.downloadDigest,
          sha256.convert(bytes).toString(),
        );
      },
    );

    test(
      'extracts a bounded archive and applies its selected subpath',
      () async {
        final archive = Archive()
          ..add(ArchiveFile.directory('package/skills'))
          ..add(
            ArchiveFile.stream(
              'package/skills/review.txt',
              InputMemoryStream(utf8.encode('reviewed')),
            ),
          );
        final bytes = ZipEncoder().encode(archive);
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) {
          request.response
            ..add(bytes)
            ..close();
        });

        final workspace = await AcquisitionService().acquire(
          request(
            'http://127.0.0.1:${server.port}/source.zip',
            subpath: 'package/skills',
          ),
        );
        final root = workspace.selectedRoot;
        expect(File(p.join(root, 'review.txt')).readAsStringSync(), 'reviewed');
        expect(workspace.provenance.kind, AcquisitionLocatorKind.archive);
        expect(
          workspace.provenance.downloadDigest,
          sha256.convert(bytes).toString(),
        );
        expect(workspace.provenance.directFile, isFalse);
        await workspace.close();
        expect(Directory(root).existsSync(), isFalse);
      },
    );

    test('uses the resolved archive format after a redirect', () async {
      final bytes = ZipEncoder().encode(
        Archive()..add(ArchiveFile.string('package/review.txt', 'redirected')),
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) {
        if (request.uri.path == '/download') {
          request.response
            ..statusCode = HttpStatus.found
            ..headers.set(HttpHeaders.locationHeader, '/source.zip')
            ..close();
          return;
        }
        request.response
          ..add(bytes)
          ..close();
      });

      final workspace = await AcquisitionService().acquire(
        request('http://127.0.0.1:${server.port}/download'),
      );
      addTearDown(workspace.close);
      expect(
        File(p.join(workspace.selectedRoot, 'package', 'review.txt'))
            .readAsStringSync(),
        'redirected',
      );
    });

    test('extracts tar.gz and rejects linked archive entries', () async {
      final linked = Archive()
        ..add(
          ArchiveFile.string('package/link', '../outside')
            ..symbolicLink = '../outside'
            ..mode = 0xa1ff,
        );
      final linkedBytes = ZipEncoder().encode(linked);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) {
        request.response
          ..add(linkedBytes)
          ..close();
      });
      await expectLater(
        AcquisitionService().acquire(
          request('http://127.0.0.1:${server.port}/linked.zip'),
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('link'),
          ),
        ),
      );

      final tar = TarEncoder().encode(
        Archive()
          ..add(ArchiveFile.string('package/review.txt', 'tar contents')),
      );
      final bytes = GZipEncoder().encode(tar);
      final tarServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => tarServer.close(force: true));
      tarServer.listen((request) {
        request.response
          ..add(bytes)
          ..close();
      });
      final workspace = await AcquisitionService().acquire(
        request('http://127.0.0.1:${tarServer.port}/source.tar.gz'),
      );
      addTearDown(workspace.close);
      expect(
        File(p.join(workspace.selectedRoot, 'package', 'review.txt'))
            .readAsStringSync(),
        'tar contents',
      );
    });

    test('rejects duplicate archive members instead of overwriting', () async {
      final archive = Archive()
        ..add(ArchiveFile.string('package/review.txt', 'first'))
        ..add(ArchiveFile.string('package/other.txt', 'second'));
      archive.modifyAtIndex(
        1,
        ArchiveFile.string('package/review.txt', 'second'),
      );
      final bytes = ZipEncoder().encode(archive);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) {
        request.response
          ..add(bytes)
          ..close();
      });

      await expectLater(
        AcquisitionService().acquire(
          request('http://127.0.0.1:${server.port}/duplicate.zip'),
        ),
        throwsA(
          isA<MambaException>()
              .having((error) => error.exitCode, 'status', 4)
              .having(
                (error) => error.message,
                'message',
                contains('conflicting'),
              ),
        ),
      );
    });

    test(
      'rejects archive traversal before writing outside the workspace',
      () async {
        final bytes = ZipEncoder().encode(
          Archive()..add(
            ArchiveFile.stream(
              '../outside.txt',
              InputMemoryStream(utf8.encode('unsafe')),
            ),
          ),
        );
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) {
          request.response
            ..add(bytes)
            ..close();
        });

        await expectLater(
          AcquisitionService().acquire(
            request('http://127.0.0.1:${server.port}/source.zip'),
          ),
          throwsA(
            isA<MambaException>()
                .having((error) => error.exitCode, 'status', 4)
                .having(
                  (error) => error.message,
                  'message',
                  contains('archive'),
                ),
          ),
        );
        expect(File(p.join(sandbox.path, 'outside.txt')).existsSync(), isFalse);
      },
    );

    test(
      'bounds redirects and rejects credentials on plaintext HTTP',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        var requests = 0;
        server.listen((request) {
          requests++;
          request.response
            ..statusCode = HttpStatus.found
            ..headers.set(HttpHeaders.locationHeader, '/next')
            ..close();
        });
        final base = 'http://127.0.0.1:${server.port}';

        await expectLater(
          AcquisitionService().acquire(request('$base/start')),
          throwsA(
            isA<MambaException>()
                .having((error) => error.exitCode, 'status', 3)
                .having(
                  (error) => error.message,
                  'message',
                  contains('redirect'),
                ),
          ),
        );
        expect(requests, 6);
        final credentialUri = Uri(
          scheme: 'http',
          host: '127.0.0.1',
          port: server.port,
          path: '/start',
          userInfo: 'test-user:test-credential',
        );
        await expectLater(
          AcquisitionService().acquire(request(credentialUri.toString())),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('credentials'),
                isNot(contains('test-credential')),
              ),
            ),
          ),
        );
      },
    );

    test('captures HTTP status, digest, bytes and URL redaction', () async {
      final records = <Record>[];
      final log = AppDiagnostics.capturing(records.add, verbosity: 2);
      final bytes = utf8.encode('private response body');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) {
        request.response
          ..statusCode = HttpStatus.ok
          ..add(bytes)
          ..close();
      });
      final uri = Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: server.port,
        path: '/payload.bin',
        userInfo: 'user:password',
        queryParameters: const {'token': 'query-secret'},
      );
      // HTTPS is required for userinfo; use the query alone on loopback HTTP.
      final locator = uri.replace(userInfo: '').toString();
      final workspace = await AcquisitionService(log: log)
          .acquire(request(locator));
      addTearDown(workspace.close);

      final response = records.singleWhere(
        (record) =>
            record.attrs['event'] == 'acquisition.http.response_completed',
      );
      expect(response.level, Level.debug);
      expect(response.attrs['status'], HttpStatus.ok);
      final completed = records.singleWhere(
        (record) =>
            record.attrs['event'] == 'acquisition.http.download_completed',
      );
      expect(completed.attrs['bytes'], bytes.length);
      expect(completed.attrs['sha256'], sha256.convert(bytes).toString());
      expect(
        records.map((record) => record.attrs['event']),
        contains('acquisition.http.digest_verified'),
      );
      expect(records.toString(), isNot(contains('query-secret')));
      expect(records.toString(), isNot(contains('private response body')));
    });

    test('captures a byte-budget refusal without a response body', () async {
      final records = <Record>[];
      final log = AppDiagnostics.capturing(records.add, verbosity: 2);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        try {
          const chunk = 1024 * 1024;
          for (var sent = 0; sent <= 64 * chunk; sent += chunk) {
            request.response.add(List<int>.filled(chunk, 0));
            await request.response.flush();
          }
          await request.response.close();
        } on HttpException {
          // The client deliberately closes at the byte budget.
        }
      });

      await expectLater(
        AcquisitionService(log: log)
            .acquire(request('http://127.0.0.1:${server.port}/oversized.bin')),
        throwsA(isA<MambaException>()),
      );
      final refusal = records.singleWhere(
        (record) =>
            record.attrs['event'] == 'acquisition.http.download_refused',
      );
      expect(refusal.level, Level.warning);
      expect(refusal.attrs['failure_category'], 'byte_budget');
      expect(refusal.attrs['byte_limit'], 64 * 1024 * 1024);
      expect(records.toString(), isNot(contains('oversized.bin')));
    });

    test('applies the deadline across a trickling HTTP response', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        try {
          for (var index = 0; index < 20; index++) {
            request.response.write('chunk');
            await request.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 30));
          }
          await request.response.close();
        } on HttpException {
          // The overall acquisition deadline deliberately closes the stream.
        }
      });
      final clock = Stopwatch()..start();
      await expectLater(
        AcquisitionService().acquire(
          request(
            'http://127.0.0.1:${server.port}/trickle.txt',
            deadline: const Duration(milliseconds: 100),
          ),
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('deadline'),
          ),
        ),
      );
      expect(clock.elapsed, lessThan(const Duration(milliseconds: 500)));
    });

    test(
      'enforces direct-file input limits and acquisition deadlines',
      () async {
        final oversized = File(p.join(sandbox.path, 'large.bin'));
        oversized.openSync(mode: FileMode.writeOnly)
          ..setPositionSync(64 * 1024 * 1024)
          ..writeByteSync(0)
          ..closeSync();
        await expectLater(
          AcquisitionService().acquire(request(oversized.path)),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('64 MiB'),
            ),
          ),
        );

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) async {
          try {
            request.response.write('first');
            await request.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 200));
            request.response.write('last');
            await request.response.close();
          } on HttpException {
            // The acquisition deadline deliberately closes the connection.
          }
        });
        await expectLater(
          AcquisitionService().acquire(
            request(
              'http://127.0.0.1:${server.port}/slow.txt',
              deadline: const Duration(milliseconds: 50),
            ),
          ),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('deadline'),
            ),
          ),
        );
      },
    );

    test('recognizes GitHub roots and shorthand as Git sources', () async {
      for (final locator in [
        'https://github.com/example/repository/',
        'https://github.com/example/repository',
        'example/repository',
        'https://github.com/example/repository.git',
        'git+https://github.com/example/repository',
      ]) {
        await expectLater(
          AcquisitionService().acquire(
            request(locator, ref: 'main', deadline: Duration.zero),
          ),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('deadline'),
            ),
          ),
          reason: locator,
        );
      }
    });

    test(
      'rejects GitHub tree and blob pages with repository guidance',
      () async {
        for (final page in ['tree', 'blob']) {
          await expectLater(
            AcquisitionService().acquire(
              request('https://github.com/example/repository/$page/main/file'),
            ),
            throwsA(
              isA<MambaException>().having(
                (error) => error.message,
                'message',
                allOf(contains('--ref'), contains('--subpath')),
              ),
            ),
          );
        }
      },
    );

    test('measures the downloaded bytes and digest of a direct file', () async {
      final bytes = utf8.encode('direct payload');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) {
        request.response
          ..add(bytes)
          ..close();
      });
      final workspace = await AcquisitionService().acquire(
        request('http://127.0.0.1:${server.port}/payload.bin'),
      );
      addTearDown(workspace.close);
      expect(workspace.provenance.downloadBytes, bytes.length);
      expect(
        workspace.provenance.downloadDigest,
        sha256.convert(bytes).toString(),
      );
    });

    test('honors the archive hint over the resolved file name', () async {
      final bytes = ZipEncoder().encode(
        Archive()..add(ArchiveFile.string('package/review.txt', 'hinted')),
      );
      // The operator-visible name carries the format (.zip) while the
      // resolved delivery path is extensionless, as signed artifact URLs
      // are: the hint must still pick the archive decoder.
      final target = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => target.close(force: true));
      target.listen((request) {
        request.response
          ..add(bytes)
          ..close();
      });
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => origin.close(force: true));
      origin.listen((request) {
        request.response.redirect(
          Uri.parse('http://127.0.0.1:${target.port}/dl/signed'),
          status: HttpStatus.found,
        );
      });
      final locator = 'http://127.0.0.1:${origin.port}/kit.zip';
      final extracted = await AcquisitionService().acquire(
        AcquisitionRequest(
          locator: locator,
          cwd: sandbox.path,
          resourceType: CatalogResourceType.skill,
          archive: true,
          deadline: acquisitionDeadline,
        ),
      );
      addTearDown(extracted.close);
      expect(extracted.provenance.kind, AcquisitionLocatorKind.archive);
      expect(
        File(p.join(extracted.selectedRoot, 'package', 'review.txt'))
            .readAsStringSync(),
        'hinted',
      );

      // The inverse hint stages the same bytes as one direct file even
      // though the locator name looks like an archive.
      final direct = await AcquisitionService().acquire(
        AcquisitionRequest(
          locator: locator,
          cwd: sandbox.path,
          resourceType: CatalogResourceType.skill,
          archive: false,
          deadline: acquisitionDeadline,
        ),
      );
      addTearDown(direct.close);
      expect(direct.provenance.directFile, isTrue);
      expect(direct.selectedFile, isNotNull);
    });

    test('refuses a redirect outside the allowed delivery hosts', () async {
      final target = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => target.close(force: true));
      target.listen((request) {
        request.response
          ..add(utf8.encode('payload'))
          ..close();
      });
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => origin.close(force: true));
      origin.listen((request) {
        request.response.redirect(
          Uri.parse('http://127.0.0.1:${target.port}/payload.bin'),
          status: HttpStatus.found,
        );
      });
      final locator = 'http://127.0.0.1:${origin.port}/start';
      AcquisitionRequest bounded({required Set<String> hosts}) =>
          AcquisitionRequest(
            locator: locator,
            cwd: sandbox.path,
            resourceType: CatalogResourceType.skill,
            allowedRedirectHosts: hosts,
            deadline: acquisitionDeadline,
          );

      // An allowlist that does not name the redirect target refuses it.
      await expectLater(
        AcquisitionService().acquire(
          bounded(hosts: const {'delivery.example.com'}),
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('delivery hosts'),
          ),
        ),
      );
      // The same redirect succeeds when the delivery host is allowed.
      final workspace = await AcquisitionService().acquire(
        bounded(hosts: const {'127.0.0.1'}),
      );
      addTearDown(workspace.close);
      expect(workspace.provenance.downloadBytes, 'payload'.length);
    });

    test('peels an annotated tag to its commit during fetch', () async {
      final fixture = await _GitFixture.create(sandbox);
      File(p.join(fixture.repository.path, 'SKILL.md'))
          .writeAsStringSync('---\nname: review\ndescription: Fixture.\n---\n');
      fixture
        ..run(<String>['add', 'SKILL.md'])
        ..run(<String>['commit', '-m', 'fixture'])
        ..run(<String>['tag', '-a', 'v1', '-m', 'release']);
      final commit = fixture.run(<String>['rev-parse', 'HEAD']).trim();
      fixture.publish();
      await fixture.serve();
      addTearDown(fixture.dispose);

      final workspace = await AcquisitionService().acquire(
        request(fixture.locator, ref: 'v1'),
      );
      addTearDown(workspace.close);
      // FETCH_HEAD^{commit} peels the annotated tag object: the recorded
      // commit is the commit, never the tag object id.
      expect(workspace.provenance.resolvedCommit, commit);
      expect(workspace.provenance.requestedRef, 'v1');
      expect(workspace.provenance.downloadBytes, greaterThan(0));
    }, timeout: const Timeout(Duration(seconds: 30)));
  }, tags: ['host-integration']);
}

CatalogOffering _offering(String id, String path) =>
    SkillOffering(id: id, path: path, label: null);

final class _GitFixture {
  _GitFixture(this.sandbox, this.repository);

  final Directory sandbox;
  final Directory repository;
  late final Directory bare;
  late final int port;
  Process? daemon;

  static Future<_GitFixture> create(Directory sandbox) async {
    final repository = Directory(p.join(sandbox.path, 'work'))..createSync();
    final fixture = _GitFixture(sandbox, repository);
    fixture.run(<String>['init', '-q']);
    fixture.run(<String>['config', 'user.name', 'Acquisition Test']);
    fixture.run(<String>[
      'config',
      'user.email',
      'acquisition@example.invalid',
    ]);
    return fixture;
  }

  String get locator => 'git://127.0.0.1:$port/repo.git';

  String run(List<String> arguments) {
    final result = Process.runSync(
      'git',
      arguments,
      workingDirectory: repository.path,
      runInShell: false,
    );
    if (result.exitCode != 0) {
      fail(
        'Git fixture command failed: ${arguments.join(' ')}\n${result.stderr}',
      );
    }
    return result.stdout as String;
  }

  void publish() {
    bare = Directory(p.join(sandbox.path, 'repo.git'));
    final result = Process.runSync('git', <String>[
      'clone',
      '--bare',
      repository.path,
      bare.path,
    ], runInShell: false);
    if (result.exitCode != 0) fail('Could not publish Git fixture.');
  }

  Future<void> serve() async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    port = socket.port;
    await socket.close();
    daemon = await Process.start('git', <String>[
      'daemon',
      '--reuseaddr',
      '--listen=127.0.0.1',
      '--port=$port',
      '--export-all',
      '--base-path=${sandbox.path}',
    ], runInShell: false);
    for (var attempt = 0; attempt < 50; attempt++) {
      try {
        final probe = await Socket.connect(InternetAddress.loopbackIPv4, port);
        await probe.close();
        return;
      } on SocketException {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
    fail('Git daemon did not start.');
  }

  Future<void> dispose() async {
    daemon?.kill();
    await daemon?.exitCode;
  }
}
