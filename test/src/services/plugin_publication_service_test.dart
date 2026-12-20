import 'dart:convert';

import 'package:agent_resource/src/lifecycle/management_documents.dart';
import 'package:agent_resource/src/plugin/no_replace_directory_move.dart';
import 'package:agent_resource/src/plugin/plugin_package_emitter.dart';
import 'package:agent_resource/src/services/plugin_publication_service.dart';
import 'package:agent_resource/src/plugin/plugin_file_observation.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:crypto/crypto.dart';
import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

enum _MoveBehavior {
  rename,
  occupiedAfterCheck,
  crossFilesystem,
  unsupported,
  failed,
  unexpected,
  moveThenThrow,
  corruptAfterMove,
}

/// A scripted no-replace mover over the memory filesystem. [rename] honors
/// the contract; the other behaviors simulate races, primitive refusals and
/// uncertain outcomes.
final class _ScriptedMove implements NoReplaceDirectoryMove {
  _ScriptedMove(this.fs);

  final MemoryFileSystem fs;
  _MoveBehavior behavior = _MoveBehavior.rename;
  int calls = 0;
  String? lastSource;
  String? lastDestination;

  @override
  void move(String source, String destination) {
    calls++;
    lastSource = source;
    lastDestination = destination;
    switch (behavior) {
      case _MoveBehavior.rename:
        if (fs.typeSync(destination, followLinks: false) !=
            FileSystemEntityType.notFound) {
          throw const NoReplaceMoveException(
            NoReplaceMoveRefusal.occupied,
            'occupied',
          );
        }
        fs.directory(source).renameSync(destination);
      case _MoveBehavior.occupiedAfterCheck:
        // A racing occupant appears between the service's check and the move.
        fs.file(destination).writeAsStringSync('racer bytes');
        throw const NoReplaceMoveException(
          NoReplaceMoveRefusal.occupied,
          'occupied',
        );
      case _MoveBehavior.crossFilesystem:
        throw const NoReplaceMoveException(
          NoReplaceMoveRefusal.crossFilesystem,
          'cross-device',
        );
      case _MoveBehavior.unsupported:
        throw const NoReplaceMoveException(
          NoReplaceMoveRefusal.unsupported,
          'no primitive',
        );
      case _MoveBehavior.failed:
        throw const NoReplaceMoveException(NoReplaceMoveRefusal.failed, 'boom');
      case _MoveBehavior.unexpected:
        throw StateError('the move result was lost');
      case _MoveBehavior.moveThenThrow:
        fs.directory(source).renameSync(destination);
        throw StateError('the move result was lost');
      case _MoveBehavior.corruptAfterMove:
        fs.directory(source).renameSync(destination);
        fs
            .file(fs.path.join(destination, 'plugin.json'))
            .writeAsStringSync('corrupted');
    }
  }
}

/// LifecycleIO whose deletes of staging paths fail, to exercise cleanup
/// reporting.
final class _FailingDeleteIO extends LifecycleIO {
  _FailingDeleteIO(FileSystem fs, this.marker) : super(fs: fs);

  final String marker;

  @override
  void before(String operation, String path) {
    if (operation == 'delete' && path.contains(marker)) {
      throw FileSystemException('injected delete failure', path);
    }
  }
}

/// LifecycleIO whose writes below [marker] fail, to exercise partial-merge
/// reporting. The marker is a path prefix so staged-tree writes are
/// unaffected.
final class _FailingWriteIO extends LifecycleIO {
  _FailingWriteIO(FileSystem fs, this.marker) : super(fs: fs);

  final String marker;

  @override
  void before(String operation, String path) {
    if (operation == 'write' && path.startsWith(marker)) {
      throw FileSystemException('injected write failure', path);
    }
  }
}

/// LifecycleIO whose reads below the merge destination return wrong bytes,
/// to exercise post-merge verification. Staged-tree reads are unaffected.
final class _CorruptReadIO extends LifecycleIO {
  _CorruptReadIO(FileSystem fs) : super(fs: fs);

  @override
  List<int> read(String path, int maxBytes) {
    final bytes = super.read(path, maxBytes);
    if (path.startsWith('/sandbox/plugin/')) {
      return <int>[120, 121, 122];
    }
    return bytes;
  }
}

PluginEmittedPackage _package([Map<String, String>? files]) {
  final content =
      files ??
      const <String, String>{
        'plugin.json': '{}\n',
        'skills/reviewer/SKILL.md': '# Reviewer\n',
      };
  return PluginEmittedPackage(
    target: PluginTarget.portable,
    files: <PluginPackageFile>[
      for (final entry in content.entries)
        PluginPackageFile(path: entry.key, bytes: utf8.encode(entry.value)),
    ],
  );
}

List<PluginScaffoldFileObservation> _expected(PluginEmittedPackage pkg) =>
    <PluginScaffoldFileObservation>[
      for (final file in pkg.files)
        PluginScaffoldFileObservation(
          path: file.path,
          byteLength: file.bytes.length,
          sha256: sha256.convert(file.bytes).toString(),
        ),
    ];

void main() {
  late MemoryFileSystem fs;
  late _ScriptedMove move;
  late PluginPublicationService service;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/sandbox/project').createSync(recursive: true);
    fs.currentDirectory = '/sandbox/project';
    move = _ScriptedMove(fs);
    service = PluginPublicationService(
      fileSystem: fs,
      io: LifecycleIO(fs: fs),
      move: move,
    );
  });

  PluginPublicationRequest request({
    String destination = '/sandbox/project/demo-plugin',
    PluginEmittedPackage? package,
    List<PluginScaffoldFileObservation>? expected,
    Future<void> Function(String stagedRoot)? validateStaged,
  }) {
    final pkg = package ?? _package();
    return PluginPublicationRequest(
      destination: destination,
      package: pkg,
      expected: expected ?? _expected(pkg),
      validateStaged: validateStaged,
    );
  }

  /// Every entry name directly under [directory].
  List<String> children(String directory) => <String>[
    for (final entity in fs.directory(directory).listSync())
      fs.path.basename(entity.path),
  ]..sort();

  group('PluginPublicationService', () {
    test('publishes a verified package to an absent destination', () async {
      final result = await service.publish(request());

      expect(result.status, PluginPublicationStatus.published);
      expect(children('/sandbox/project'), <String>['demo-plugin']);
      expect(
        fs.file('/sandbox/project/demo-plugin/plugin.json').readAsStringSync(),
        '{}\n',
      );
      expect(
        fs
            .file('/sandbox/project/demo-plugin/skills/reviewer/SKILL.md')
            .readAsStringSync(),
        '# Reviewer\n',
      );
      expect(move.calls, 1);
      // The staged sibling was consumed by the move.
      expect(
        children('/sandbox/project').where((name) => name.contains('staged')),
        isEmpty,
      );
    });

    test('refuses an occupied directory destination before staging', () async {
      fs.directory('/sandbox/project/demo-plugin').createSync(recursive: true);
      fs
          .file('/sandbox/project/demo-plugin/keep.txt')
          .writeAsStringSync('keep');

      await expectLater(
        service.publish(request()),
        throwsA(
          isA<MambaException>()
              .having((e) => e.exitCode, 'exit code', 4)
              .having((e) => e.message, 'message', contains('occupied')),
        ),
      );
      expect(
        fs.file('/sandbox/project/demo-plugin/keep.txt').readAsStringSync(),
        'keep',
      );
      expect(move.calls, 0);
      // No staging litter remains.
      expect(children('/sandbox/project'), <String>['demo-plugin']);
    });

    test('refuses an existing empty directory destination', () async {
      // Occupancy is any existing entity: an empty directory is not an
      // absent destination and is never merged into or replaced.
      fs.directory('/sandbox/project/demo-plugin').createSync();

      await expectLater(
        service.publish(request()),
        throwsA(
          isA<MambaException>()
              .having((e) => e.exitCode, 'exit code', 4)
              .having((e) => e.message, 'message', contains('occupied')),
        ),
      );
      expect(
        fs.typeSync('/sandbox/project/demo-plugin', followLinks: false),
        FileSystemEntityType.directory,
      );
      expect(fs.directory('/sandbox/project/demo-plugin').listSync(), isEmpty);
      expect(move.calls, 0);
      expect(children('/sandbox/project'), <String>['demo-plugin']);
    });

    test('refuses an occupied file destination and leaves it intact', () async {
      fs
          .file('/sandbox/project/demo-plugin')
          .writeAsStringSync('occupant bytes');

      await expectLater(
        service.publish(request()),
        throwsA(
          isA<MambaException>().having((e) => e.exitCode, 'exit code', 4),
        ),
      );
      expect(
        fs.file('/sandbox/project/demo-plugin').readAsStringSync(),
        'occupant bytes',
      );
      expect(children('/sandbox/project'), <String>['demo-plugin']);
    });

    test(
      'refuses a linked destination and leaves the link untouched',
      () async {
        fs.directory('/sandbox/target').createSync(recursive: true);
        fs.file('/sandbox/target/keep.txt').writeAsStringSync('keep');
        fs.link('/sandbox/project/demo-plugin').createSync('/sandbox/target');

        await expectLater(
          service.publish(request()),
          throwsA(
            isA<MambaException>().having((e) => e.exitCode, 'exit code', 4),
          ),
        );
        expect(
          fs.typeSync('/sandbox/project/demo-plugin', followLinks: false),
          FileSystemEntityType.link,
        );
        expect(fs.file('/sandbox/target/keep.txt').readAsStringSync(), 'keep');
        expect(children('/sandbox/project'), <String>['demo-plugin']);
      },
    );

    test('refuses a case-variant sibling collision', () async {
      fs.directory('/sandbox/project/Demo-Plugin').createSync(recursive: true);

      await expectLater(
        service.publish(request()),
        throwsA(
          isA<MambaException>()
              .having((e) => e.exitCode, 'exit code', 4)
              .having((e) => e.message, 'message', contains('case')),
        ),
      );
      expect(children('/sandbox/project'), <String>['Demo-Plugin']);
      expect(move.calls, 0);
    });

    test('refuses a destination beneath a linked ancestor', () async {
      fs.directory('/sandbox/real').createSync(recursive: true);
      fs.link('/sandbox/project/linked').createSync('/sandbox/real');

      await expectLater(
        service.publish(
          request(destination: '/sandbox/project/linked/demo-plugin'),
        ),
        throwsA(
          isA<MambaException>()
              .having((e) => e.exitCode, 'exit code', 4)
              .having((e) => e.message, 'message', contains('link')),
        ),
      );
      expect(move.calls, 0);
    });

    test('refuses unsafe package paths before any write', () async {
      final pkg = _package(const <String, String>{'../escape.txt': 'x'});

      await expectLater(
        service.publish(request(package: pkg, expected: _expected(pkg))),
        throwsA(
          isA<MambaException>()
              .having((e) => e.exitCode, 'exit code', 2)
              .having((e) => e.message, 'message', contains('safe')),
        ),
      );
      expect(children('/sandbox/project'), isEmpty);
      expect(move.calls, 0);
    });

    test('refuses case-variant package path collisions', () async {
      final pkg = _package(const <String, String>{
        'Plugin.json': '{}\n',
        'plugin.json': '{}\n',
      });

      await expectLater(
        service.publish(request(package: pkg, expected: _expected(pkg))),
        throwsA(
          isA<MambaException>().having((e) => e.exitCode, 'exit code', 2),
        ),
      );
      expect(move.calls, 0);
    });

    test(
      'refuses when the staged package fails the injected validator',
      () async {
        await expectLater(
          service.publish(
            request(
              validateStaged: (root) async =>
                  throw MambaException('invalid package', exitCode: 2),
            ),
          ),
          throwsA(
            isA<MambaException>().having((e) => e.exitCode, 'exit code', 2),
          ),
        );
        expect(children('/sandbox/project'), isEmpty);
        expect(move.calls, 0);
      },
    );

    test('refuses when planned bytes diverge from the observations', () async {
      final pkg = _package();
      final expected = _expected(pkg);
      // Tamper: report a different digest for plugin.json.
      expected[0] = PluginScaffoldFileObservation(
        path: expected[0].path,
        byteLength: expected[0].byteLength,
        sha256: '0' * 64,
      );

      await expectLater(
        service.publish(request(package: pkg, expected: expected)),
        throwsA(isA<MambaException>()),
      );
      expect(move.calls, 0);
      expect(children('/sandbox/project'), isEmpty);
    });

    test(
      'a cross-filesystem move refusal cleans staging and copies nothing',
      () async {
        move.behavior = _MoveBehavior.crossFilesystem;

        await expectLater(
          service.publish(request()),
          throwsA(
            isA<MambaException>().having((e) => e.exitCode, 'exit code', 4),
          ),
        );
        expect(children('/sandbox/project'), isEmpty);
        expect(move.calls, 1);
      },
    );

    test('an unsupported platform refusal cleans staging', () async {
      move.behavior = _MoveBehavior.unsupported;

      await expectLater(
        service.publish(request()),
        throwsA(
          isA<MambaException>().having((e) => e.exitCode, 'exit code', 4),
        ),
      );
      expect(children('/sandbox/project'), isEmpty);
    });

    test(
      'a racing occupant after the check is left untouched and reported',
      () async {
        move.behavior = _MoveBehavior.occupiedAfterCheck;

        await expectLater(
          service.publish(request()),
          throwsA(
            isA<MambaException>()
                .having((e) => e.exitCode, 'exit code', 4)
                .having((e) => e.message, 'message', contains('occupied')),
          ),
        );
        // The racer owns the destination; its bytes are never replaced.
        expect(
          fs.file('/sandbox/project/demo-plugin').readAsStringSync(),
          'racer bytes',
        );
        // The staged tree was cleaned up.
        expect(
          children('/sandbox/project').where((n) => n != 'demo-plugin'),
          isEmpty,
        );
      },
    );

    test(
      'a failed move with an absent destination is an unpublished refusal',
      () async {
        move.behavior = _MoveBehavior.failed;

        await expectLater(
          service.publish(request()),
          throwsA(
            isA<MambaException>().having((e) => e.exitCode, 'exit code', 1),
          ),
        );
        expect(children('/sandbox/project'), isEmpty);
      },
    );

    test(
      'an unexpected move error with an absent destination refuses',
      () async {
        move.behavior = _MoveBehavior.unexpected;

        await expectLater(
          service.publish(request()),
          throwsA(isA<MambaException>()),
        );
        expect(children('/sandbox/project'), isEmpty);
      },
    );

    test(
      'a move reporting failure after placing the bytes is uncertain',
      () async {
        move.behavior = _MoveBehavior.moveThenThrow;

        final result = await service.publish(request());

        expect(result.status, PluginPublicationStatus.uncertain);
        expect(result.detail, isNotNull);
        // The placed tree is never deleted on an uncertain outcome.
        expect(
          fs
              .file('/sandbox/project/demo-plugin/plugin.json')
              .readAsStringSync(),
          '{}\n',
        );
      },
    );

    test('published content that fails verification is uncertain', () async {
      move.behavior = _MoveBehavior.corruptAfterMove;

      final result = await service.publish(request());

      expect(result.status, PluginPublicationStatus.uncertain);
      // The unverifiable destination is preserved for reviewed recovery.
      expect(
        fs.file('/sandbox/project/demo-plugin/plugin.json').readAsStringSync(),
        'corrupted',
      );
    });

    test('a failed staging cleanup is reported on refusal', () async {
      final failing = PluginPublicationService(
        fileSystem: fs,
        io: _FailingDeleteIO(fs, '.plugin-scaffold-'),
        move: move,
      );
      // The refusal must happen after staging exists: a racer occupies the
      // destination between the service's check and the move.
      move.behavior = _MoveBehavior.occupiedAfterCheck;

      await expectLater(
        failing.publish(request()),
        throwsA(
          isA<MambaException>().having(
            (e) => e.message,
            'message',
            allOf(contains('occupied'), contains('cleanup')),
          ),
        ),
      );
    });
  });

  group('publishIntoDirectory', () {
    PluginPublicationRequest mergeRequest({
      String destination = '/sandbox/plugin',
      PluginEmittedPackage? package,
      List<PluginScaffoldFileObservation>? expected,
      Future<void> Function(String stagedRoot)? validateStaged,
    }) {
      final pkg = package ?? _package();
      return PluginPublicationRequest(
        destination: destination,
        package: pkg,
        expected: expected ?? _expected(pkg),
        validateStaged: validateStaged,
      );
    }

    test('merges the package into an existing directory and preserves unrelated entries', () async {
      fs.directory('/sandbox/plugin/old-notes').createSync(recursive: true);
      fs.file('/sandbox/plugin/keep.txt').writeAsStringSync('keep');
      fs.file('/sandbox/plugin/old-notes/note.md').writeAsStringSync('old');

      final result = await service.publishIntoDirectory(mergeRequest());

      expect(result.status, PluginPublicationStatus.published);
      expect(fs.file('/sandbox/plugin/plugin.json').readAsStringSync(), '{}\n');
      expect(
        fs.file('/sandbox/plugin/skills/reviewer/SKILL.md').readAsStringSync(),
        '# Reviewer\n',
      );
      expect(fs.file('/sandbox/plugin/keep.txt').readAsStringSync(), 'keep');
      expect(
        fs.file('/sandbox/plugin/old-notes/note.md').readAsStringSync(),
        'old',
      );
      // The merge never invokes the no-replace move and leaves no staging.
      expect(move.calls, 0);
      expect(
        children('/sandbox').where((name) => name.contains('plugin-scaffold-')),
        isEmpty,
      );
    });

    test('overwrites same-path files during the merge', () async {
      fs.directory('/sandbox/plugin').createSync();
      fs.file('/sandbox/plugin/plugin.json').writeAsStringSync('stale');

      final result = await service.publishIntoDirectory(mergeRequest());

      expect(result.status, PluginPublicationStatus.published);
      expect(fs.file('/sandbox/plugin/plugin.json').readAsStringSync(), '{}\n');
    });

    test(
      'refuses when a file blocks a needed directory before writing',
      () async {
        fs.directory('/sandbox/plugin').createSync();
        fs.file('/sandbox/plugin/skills').writeAsStringSync('occupant');
        fs.file('/sandbox/plugin/plugin.json').writeAsStringSync('stale');

        await expectLater(
          service.publishIntoDirectory(mergeRequest()),
          throwsA(
            isA<MambaException>()
                .having((e) => e.exitCode, 'exit code', 4)
                .having((e) => e.message, 'message', contains('skills')),
          ),
        );
        // The conflict scan runs before staging: nothing was merged or staged.
        expect(
          fs.file('/sandbox/plugin/plugin.json').readAsStringSync(),
          'stale',
        );
        expect(
          fs.file('/sandbox/plugin/skills').readAsStringSync(),
          'occupant',
        );
        expect(children('/sandbox'), <String>['plugin', 'project']);
      },
    );

    test('refuses when a directory occupies a needed file path', () async {
      fs.directory('/sandbox/plugin/plugin.json').createSync(recursive: true);

      await expectLater(
        service.publishIntoDirectory(mergeRequest()),
        throwsA(
          isA<MambaException>()
              .having((e) => e.exitCode, 'exit code', 4)
              .having((e) => e.message, 'message', contains('plugin.json')),
        ),
      );
      expect(
        fs.typeSync('/sandbox/plugin/plugin.json', followLinks: false),
        FileSystemEntityType.directory,
      );
      expect(children('/sandbox'), <String>['plugin', 'project']);
    });

    test(
      'refuses a link occupying a needed path and leaves it untouched',
      () async {
        fs.directory('/sandbox/plugin').createSync();
        fs.directory('/sandbox/elsewhere').createSync();
        fs.file('/sandbox/elsewhere/keep.txt').writeAsStringSync('keep');
        fs.link('/sandbox/plugin/skills').createSync('/sandbox/elsewhere');

        await expectLater(
          service.publishIntoDirectory(mergeRequest()),
          throwsA(
            isA<MambaException>()
                .having((e) => e.exitCode, 'exit code', 4)
                .having((e) => e.message, 'message', contains('skills')),
          ),
        );
        expect(
          fs.typeSync('/sandbox/plugin/skills', followLinks: false),
          FileSystemEntityType.link,
        );
        expect(
          fs.file('/sandbox/elsewhere/keep.txt').readAsStringSync(),
          'keep',
        );
        expect(children('/sandbox/plugin'), <String>['skills']);
      },
    );

    test('refuses a missing, file, or linked destination', () async {
      fs.file('/sandbox/file-target').writeAsStringSync('file');
      fs.directory('/sandbox/real').createSync();
      fs.link('/sandbox/plugin-link').createSync('/sandbox/real');

      for (final destination in <String>[
        '/sandbox/missing',
        '/sandbox/file-target',
        '/sandbox/plugin-link',
      ]) {
        await expectLater(
          service.publishIntoDirectory(mergeRequest(destination: destination)),
          throwsA(
            isA<MambaException>().having((e) => e.exitCode, 'exit code', 4),
          ),
          reason: destination,
        );
      }
      expect(fs.file('/sandbox/file-target').readAsStringSync(), 'file');
      expect(children('/sandbox/real'), isEmpty);
    });

    test('refuses a non-normalized or unsafe destination', () async {
      await expectLater(
        service.publishIntoDirectory(
          mergeRequest(destination: 'relative/plugin'),
        ),
        throwsA(
          isA<MambaException>().having((e) => e.exitCode, 'exit code', 4),
        ),
      );
      await expectLater(
        service.publishIntoDirectory(
          mergeRequest(destination: '/sandbox/plugin/../plugin'),
        ),
        throwsA(
          isA<MambaException>().having((e) => e.exitCode, 'exit code', 4),
        ),
      );
    });

    test('runs validateStaged before merging and honors its refusal', () async {
      fs.directory('/sandbox/plugin').createSync();
      var stagedCalls = 0;
      var stagedHadPackage = false;

      await expectLater(
        service.publishIntoDirectory(
          mergeRequest(
            validateStaged: (stagedRoot) async {
              stagedCalls++;
              stagedHadPackage = fs
                  .file('$stagedRoot/plugin.json')
                  .existsSync();
              throw MambaException('staged refusal', exitCode: 4);
            },
          ),
        ),
        throwsA(
          isA<MambaException>().having(
            (e) => e.message,
            'message',
            contains('staged refusal'),
          ),
        ),
      );
      expect(stagedCalls, 1);
      expect(stagedHadPackage, isTrue);
      expect(fs.directory('/sandbox/plugin').listSync(), isEmpty);
      expect(children('/sandbox'), <String>['plugin', 'project']);
    });

    test(
      'reports a partial merge honestly and cleans only directories it created',
      () async {
        // plugin.json writes first; the SKILL.md write then fails. The
        // marker scopes the failure to the merge destination so the staged
        // copy still verifies.
        final failingIo = _FailingWriteIO(fs, '/sandbox/plugin/skills/');
        final failing = PluginPublicationService(
          fileSystem: fs,
          io: failingIo,
          move: move,
        );
        fs.directory('/sandbox/plugin/preexisting').createSync(recursive: true);

        await expectLater(
          failing.publishIntoDirectory(mergeRequest()),
          throwsA(
            isA<MambaException>().having(
              (e) => e.message,
              'message',
              allOf(contains('partial'), contains('plugin.json')),
            ),
          ),
        );
        // The already-merged file stays; created empty dirs are removed.
        expect(
          fs.file('/sandbox/plugin/plugin.json').readAsStringSync(),
          '{}\n',
        );
        expect(
          fs.typeSync('/sandbox/plugin/skills', followLinks: false),
          FileSystemEntityType.notFound,
        );
        // Pre-existing directories are never removed.
        expect(
          fs.typeSync('/sandbox/plugin/preexisting', followLinks: false),
          FileSystemEntityType.directory,
        );
        expect(children('/sandbox'), <String>['plugin', 'project']);
      },
    );

    test('verifies merged bytes and reports a mismatch honestly', () async {
      final corrupting = PluginPublicationService(
        fileSystem: fs,
        io: _CorruptReadIO(fs),
        move: move,
      );
      fs.directory('/sandbox/plugin').createSync();

      await expectLater(
        corrupting.publishIntoDirectory(mergeRequest()),
        throwsA(
          isA<MambaException>().having(
            (e) => e.message,
            'message',
            contains('match'),
          ),
        ),
      );
      // Written files remain for review; nothing claims success.
      expect(fs.file('/sandbox/plugin/plugin.json').readAsStringSync(), '{}\n');
    });
  });
}
