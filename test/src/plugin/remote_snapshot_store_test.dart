import 'dart:convert';

import 'package:agent_resource/src/lifecycle/lifecycle_context.dart';
import 'package:agent_resource/src/lifecycle/lifecycle_scope.dart';
import 'package:agent_resource/src/plugin/remote_contract.dart';
import 'package:agent_resource/src/plugin/remote_snapshot_document.dart';
import 'package:agent_resource/src/plugin/remote_snapshot_store.dart';
import 'package:crypto/crypto.dart';
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  late MemoryFileSystem fs;
  late LifecycleContext context;
  late List<String> privacyCalls;
  late List<String> verifierCalls;
  late RemoteSnapshotStore store;
  var idCounter = 0;

  const source = <String, Object?>{
    'provider': 'github',
    'profile': 'github-com',
    'deployment': 'GitHub.com',
    'repository': <String, Object?>{'id': '7', 'path': 'octo/kit'},
    'selector': <String, Object?>{'kind': 'branch', 'value': 'main'},
    'resolvedCommit': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  };

  RemoteStagedContent contentFor(Map<String, String> files) {
    final digests = <String, RemoteStagedFileDigest>{};
    final directories = <String>{};
    var total = 0;
    for (final entry in files.entries) {
      final bytes = utf8.encode(entry.value);
      digests[entry.key] = RemoteStagedFileDigest(
        sha256: sha256.convert(bytes).toString(),
        byteLength: bytes.length,
      );
      total += bytes.length;
      // Every ancestor of a staged file is itself a staged directory.
      final segments = entry.key.split('/');
      for (var i = 1; i < segments.length; i++) {
        directories.add(segments.sublist(0, i).join('/'));
      }
    }
    final sorted = directories.toList()..sort();
    return RemoteStagedContent(
      files: digests,
      directories: sorted,
      totalBytes: total,
    );
  }

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/work/project').createSync(recursive: true);
    fs.directory('/home/user').createSync(recursive: true);
    privacyCalls = <String>[];
    verifierCalls = <String>[];
    idCounter = 0;
    store = RemoteSnapshotStore(
      fileSystem: fs,
      privacy: (path) => privacyCalls.add(path),
      verifier: (path) => verifierCalls.add(path),
      // Deterministic, contract-shaped identifiers.
      newSnapshotId: () =>
          'prs_${(idCounter++).toRadixString(16).padLeft(32, '0')}',
    );
    context = LifecycleContext.resolve(
      LifecycleOptions(
        processWorkingDirectory: '/work/project',
        environment: const <String, String>{},
        scope: LifecycleScope.project,
        cwd: '/work/project',
        projectRoot: '/work/project',
        home: '/home/user',
      ),
      fileSystem: fs,
    );
  });

  String payloadFile(String root, String name, String text) {
    final path = '$root/$name';
    fs.file(path).createSync(recursive: true);
    fs.file(path).writeAsStringSync(text);
    return path;
  }

  group('publish and read', () {
    test('a staged tree publishes and reads back byte-exact', () async {
      final staging = '/tmp/stage-tree';
      fs.directory('$staging/skills').createSync(recursive: true);
      fs.file('$staging/SKILL.md').writeAsStringSync('# Demo\n');
      fs.file('$staging/skills/extra.md').writeAsStringSync('extra\n');

      final publication = await store.publish(
        context,
        source: source,
        content: contentFor(const {
          'SKILL.md': '# Demo\n',
          'skills/extra.md': 'extra\n',
        }),
        payloadDirectory: staging,
      );

      expect(publication.snapshotId, matches(RegExp(r'^prs_[0-9a-f]{32}$')));
      expect(publication.document.snapshotId, publication.snapshotId);
      expect(
        fs.file('${publication.payloadDirectory}/SKILL.md').readAsStringSync(),
        '# Demo\n',
      );
      expect(
        fs
            .file('${publication.payloadDirectory}/skills/extra.md')
            .readAsStringSync(),
        'extra\n',
      );
      expect(privacyCalls, isNotEmpty);

      final read = await store.read(context, publication.snapshotId);
      expect(read.document.source['provider'], 'github');
      expect(read.payloadDirectory, publication.payloadDirectory);
    });

    test('a single staged file publishes under its safe name', () async {
      final filePath = payloadFile('/tmp/stage', 'kit.zip', 'zipbytes');

      final publication = await store.publish(
        context,
        source: source,
        content: contentFor(const {'kit.zip': 'zipbytes'}),
        payloadFilePath: filePath,
        payloadFileName: 'kit.zip',
      );

      expect(
        fs.file('${publication.payloadDirectory}/kit.zip').readAsStringSync(),
        'zipbytes',
      );
      final read = await store.read(context, publication.snapshotId);
      expect(read.document.content.files.keys, ['kit.zip']);
    });

    test('a digest mismatch refuses the publish and leaves nothing', () async {
      final staging = '/tmp/stage-bad';
      fs.directory(staging).createSync(recursive: true);
      fs.file('$staging/a.txt').writeAsStringSync('actual');
      final wrong = RemoteStagedContent(
        files: <String, RemoteStagedFileDigest>{
          'a.txt': RemoteStagedFileDigest(
            sha256: sha256.convert(utf8.encode('different')).toString(),
            byteLength: 6,
          ),
        },
        directories: const <String>[],
        totalBytes: 6,
      );

      await expectLater(
        store.publish(
          context,
          source: source,
          content: wrong,
          payloadDirectory: staging,
        ),
        throwsA(isA<MambaException>()),
      );
      expect(await store.list(context), isEmpty);
    });

    test('publish requires exactly one payload form', () async {
      await expectLater(
        store.publish(context, source: source, content: contentFor(const {})),
        throwsA(isA<MambaException>()),
      );
    });
  });

  group('read safety', () {
    test('a tampered payload byte fails digest verification', () async {
      final staging = '/tmp/stage-tamper';
      fs.directory(staging).createSync(recursive: true);
      fs.file('$staging/a.txt').writeAsStringSync('original');
      final publication = await store.publish(
        context,
        source: source,
        content: contentFor(const {'a.txt': 'original'}),
        payloadDirectory: staging,
      );

      fs
          .file('${publication.payloadDirectory}/a.txt')
          .writeAsStringSync('tampered!');

      await expectLater(
        store.read(context, publication.snapshotId),
        throwsA(isA<MambaException>()),
      );
      // Without digest verification the read still succeeds; the manifest
      // itself is intact.
      final unchecked = await store.read(
        context,
        publication.snapshotId,
        verifyDigests: false,
      );
      expect(unchecked.document.snapshotId, publication.snapshotId);
    });

    test('an expired snapshot is refused on read', () async {
      final staging = '/tmp/stage-expire';
      fs.directory(staging).createSync(recursive: true);
      fs.file('$staging/a.txt').writeAsStringSync('x');
      final publication = await store.publish(
        context,
        source: source,
        content: contentFor(const {'a.txt': 'x'}),
        payloadDirectory: staging,
      );

      await expectLater(
        store.read(
          context,
          publication.snapshotId,
          now: DateTime.now().toUtc().add(remoteSnapshotRetention),
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('a malformed snapshot identifier is refused before lookup', () async {
      await expectLater(
        store.read(context, 'not-a-snapshot'),
        throwsA(isA<MambaException>()),
      );
      await expectLater(
        store.read(context, 'prs_short'),
        throwsA(isA<MambaException>()),
      );
    });
  });

  group('listing and cleanup', () {
    test('list reports only well-formed snapshot directories', () async {
      final staging = '/tmp/stage-list';
      fs.directory(staging).createSync(recursive: true);
      fs.file('$staging/a.txt').writeAsStringSync('x');
      final publication = await store.publish(
        context,
        source: source,
        content: contentFor(const {'a.txt': 'x'}),
        payloadDirectory: staging,
      );
      // A foreign entry must never be reported.
      fs.directory('${store.snapshotsDirectory(context)}/junk').createSync();
      fs
          .directory('${store.snapshotsDirectory(context)}/prs_short')
          .createSync();

      expect(await store.list(context), [publication.snapshotId]);
    });

    test(
      'cleanup removes only expired snapshots and reports failures',
      () async {
        final staging = '/tmp/stage-clean';
        fs.directory(staging).createSync(recursive: true);
        fs.file('$staging/a.txt').writeAsStringSync('x');
        final content = contentFor(const {'a.txt': 'x'});

        final old = await store.publish(
          context,
          source: source,
          content: content,
          payloadDirectory: staging,
          now: DateTime.now().toUtc().subtract(const Duration(hours: 25)),
        );
        final fresh = await store.publish(
          context,
          source: source,
          content: content,
          payloadDirectory: staging,
        );
        // A corrupt manifest can never prove expiry: it is retained and
        // reported rather than deleted blind.
        final corruptId = 'prs_eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';
        final corruptDir = '${store.snapshotsDirectory(context)}/$corruptId';
        fs.directory(corruptDir).createSync(recursive: true);
        fs.file('$corruptDir/snapshot.json').writeAsStringSync('{broken');

        final report = await store.cleanupExpired(context);

        expect(report.removed, [old.snapshotId]);
        expect(report.failures.map((f) => f.entry), [corruptId]);
        // The corrupt entry is still a well-formed snapshot directory, so
        // the listing reports it; only its manifest can never prove expiry.
        expect(await store.list(context), [fresh.snapshotId, corruptId]);
        expect(
          fs.directory(corruptDir).existsSync(),
          isTrue,
          reason: 'an unverifiable entry is retained',
        );
      },
    );
  });
}
