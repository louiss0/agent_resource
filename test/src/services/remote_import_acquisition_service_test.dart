import 'dart:convert';

import 'package:agent_resource/src/diagnostics/app_diagnostics.dart';
import 'package:logsmith/logsmith.dart';

import 'package:agent_resource/src/lifecycle/lifecycle_context.dart';
import 'package:agent_resource/src/lifecycle/lifecycle_scope.dart';
import 'package:agent_resource/src/services/remote_import_acquisition_service.dart';
import 'package:agent_resource/src/plugin/remote_import_source.dart';
import 'package:agent_resource/src/plugin/remote_provider_http.dart';
import 'package:agent_resource/src/plugin/remote_provider_profile.dart';
import 'package:agent_resource/src/plugin/remote_snapshot_store.dart';
import 'package:agent_resource/src/services/acquisition_service.dart';
import 'package:crypto/crypto.dart';
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  const commitA = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const commitB = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

  late MemoryFileSystem fs;
  late LifecycleContext context;
  late LifecycleContext dryContext;
  late _FakeProviderHttp http;
  late _FakeAcquisition acquisition;
  late RemoteSnapshotStore snapshots;
  late RemoteImportAcquisitionService service;
  late List<Record> records;

  setUp(() {
    records = <Record>[];
    final log = AppDiagnostics.capturing(records.add, verbosity: 3);
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/work/project').createSync(recursive: true);
    fs.directory('/home/user').createSync(recursive: true);
    http = _FakeProviderHttp();
    acquisition = _FakeAcquisition();
    snapshots = RemoteSnapshotStore(
      fileSystem: fs,
      privacy: (_) {},
      verifier: (_) {},
      log: log,
    );
    service = RemoteImportAcquisitionService(
      fileSystem: fs,
      http: http,
      acquisition: acquisition,
      snapshots: snapshots,
      environment: const <String, String>{'GH_TOKEN': 'tok'},
      log: log,
    );
    LifecycleOptions options({bool dryRun = false}) => LifecycleOptions(
      processWorkingDirectory: '/work/project',
      environment: const <String, String>{},
      scope: LifecycleScope.project,
      cwd: '/work/project',
      projectRoot: '/work/project',
      home: '/home/user',
      dryRun: dryRun,
    );
    context = LifecycleContext.resolve(options(), fileSystem: fs);
    dryContext = LifecycleContext.resolve(
      options(dryRun: true),
      fileSystem: fs,
    );
  });

  AcquisitionWorkspace makeWorkspace({
    required String selectedRoot,
    String? selectedFile,
    String? resolvedCommit,
    String? downloadDigest,
    int? downloadBytes,
  }) => AcquisitionWorkspace(
    selectedRoot: selectedRoot,
    selectedFile: selectedFile,
    provenance: AcquisitionProvenance(
      kind: selectedFile == null
          ? AcquisitionLocatorKind.git
          : AcquisitionLocatorKind.http,
      requestedLocator: 'https://example.invalid/source',
      resolvedLocator: 'https://example.invalid/source',
      subpath: null,
      temporary: true,
      directFile: selectedFile != null,
      durableLocalDirectory: false,
      resolvedCommit: resolvedCommit,
      downloadDigest: downloadDigest,
      downloadBytes: downloadBytes,
    ),
  );

  /// Stages one repository-shaped tree and returns the workspace the fake
  /// acquisition hands back.
  AcquisitionWorkspace repositoryWorkspace({
    required String root,
    required String resolvedCommit,
  }) {
    fs.directory('$root/skills').createSync(recursive: true);
    fs.file('$root/SKILL.md').writeAsStringSync('# Demo\n');
    fs.file('$root/skills/extra.md').writeAsStringSync('extra\n');
    return makeWorkspace(
      selectedRoot: root,
      resolvedCommit: resolvedCommit,
      downloadBytes: 42,
    );
  }

  void githubRepository({String commit = commitA}) {
    http.onPath(
      '/repos/octo/kit',
      (_, _) => _json(<String, Object?>{
        'id': 7,
        'full_name': 'octo/kit',
        'default_branch': 'main',
        'clone_url': 'https://github.com/octo/kit.git',
      }),
    );
    http.onPath(
      '/repos/octo/kit/branches/main',
      (_, _) => _json(<String, Object?>{
        'commit': <String, Object?>{'sha': commit},
      }),
    );
  }

  group('repository review', () {
    RemoteRepositorySource source({String? credentialVariable}) =>
        RemoteRepositorySource(
          profile: githubComProfile,
          repository: 'octo/kit',
          selector: const RemoteBranchSelector('main'),
          credentialVariable: credentialVariable,
        );

    test('resolves, acquires, inventories and publishes a snapshot', () async {
      githubRepository();
      acquisition.next = repositoryWorkspace(
        root: '/tmp/acq-tree',
        resolvedCommit: commitA,
      );

      final review = await service.review(
        context,
        source(credentialVariable: 'GH_TOKEN'),
      );

      expect(review.persisted, isTrue);
      expect(review.snapshotId, matches(RegExp(r'^prs_[0-9a-f]{32}$')));
      expect(review.content.files.keys, ['SKILL.md', 'skills/extra.md']);
      expect(review.content.directories, ['skills']);
      expect(review.provenance.resolvedCommit, commitA);
      expect(review.sourceEvidence['provider'], 'github');
      expect(review.sourceEvidence['resolvedCommit'], commitA);
      expect(review.downloadedBytes, greaterThan(0));
      expect(
        records.map((record) => record.attrs['event']),
        containsAllInOrder([
          'remote.review.started',
          'remote.credential.checked',
          'remote.provider.http_completed',
          'remote.provider.resolved',
          'remote.payload.staged',
          'remote.snapshot.persisted',
          'remote.review.completed',
        ]),
      );
      final credential = records.singleWhere(
        (record) => record.attrs['event'] == 'remote.credential.checked',
      );
      expect(credential.attrs['present'], isTrue);
      expect(records.toString(), isNot(contains('tok')));
      expect(records.toString(), isNot(contains('# Demo')));

      // The acquisition saw the pinned ref and the named credential.
      final request = acquisition.requests.single;
      expect(request.ref, 'refs/heads/main');
      expect(request.bearerToken, 'tok');
      expect(request.locator, 'https://github.com/octo/kit.git');

      // The published snapshot reads back through the store.
      final read = await snapshots.read(context, review.snapshotId!);
      expect(read.document.content.files.keys, review.content.files.keys);
      expect(
        records
            .singleWhere(
              (record) => record.attrs['event'] == 'remote.snapshot.reused',
            )
            .attrs['snapshot_id'],
        review.snapshotId,
      );
    });

    test('a moved ref between resolution and acquisition is refused', () async {
      githubRepository();
      acquisition.next = repositoryWorkspace(
        root: '/tmp/acq-moved',
        resolvedCommit: commitB,
      );

      await expectLater(
        service.review(context, source()),
        throwsA(isA<MambaException>()),
      );
      expect(await snapshots.list(context), isEmpty);
      expect(
        records
            .singleWhere(
              (record) => record.attrs['event'] == 'remote.ref.changed_refused',
            )
            .attrs['outcome'],
        'changed_ref',
      );
    });

    test('a dry run reviews without publishing', () async {
      githubRepository();
      acquisition.next = repositoryWorkspace(
        root: '/tmp/acq-dry',
        resolvedCommit: commitA,
      );

      final review = await service.review(dryContext, source());

      expect(review.persisted, isFalse);
      expect(review.snapshotId, isNull);
      expect(review.content.files.keys, ['SKILL.md', 'skills/extra.md']);
      expect(await snapshots.list(context), isEmpty);
    });
  });

  group('artifact review', () {
    const artifactBytes = 'zipbytes';
    late String artifactDigest;

    RemoteArtifactSource artifactSource() => RemoteArtifactSource(
      profile: githubComProfile,
      repository: 'octo/kit',
      artifact: const RemoteGithubReleaseAssetSelector(
        releaseTag: 'v2.0',
        assetName: 'kit.zip',
      ),
      credentialVariable: 'GH_TOKEN',
    );

    /// Registers the release route documenting [artifactDigest] and stages
    /// the artifact file the fake acquisition returns.
    void stageArtifact({
      String? reportedDigest,
      String fileBytes = artifactBytes,
    }) {
      fs.directory('/tmp/dl').createSync(recursive: true);
      final path = '/tmp/dl/kit.zip';
      fs.file(path).writeAsStringSync(fileBytes);
      acquisition.next = makeWorkspace(
        selectedRoot: '/tmp/dl',
        selectedFile: path,
        downloadDigest: reportedDigest,
        downloadBytes: utf8.encode(fileBytes).length,
      );
      http.onPath(
        '/repos/octo/kit/releases/tags/v2.0',
        (_, _) => _json(<String, Object?>{
          'assets': <Object?>[
            <String, Object?>{
              'id': 11,
              'name': 'kit.zip',
              'size': utf8.encode(fileBytes).length,
              'browser_download_url':
                  'https://github.com/octo/kit/releases/download/v2.0/kit.zip',
              'digest': 'sha256:$artifactDigest',
            },
          ],
        }),
      );
    }

    setUp(() {
      artifactDigest = sha256.convert(utf8.encode(artifactBytes)).toString();
    });

    test(
      'a digest-matching artifact publishes a single-file snapshot',
      () async {
        stageArtifact(reportedDigest: 'sha256:$artifactDigest');

        final review = await service.review(context, artifactSource());

        expect(review.persisted, isTrue);
        expect(review.content.files.keys, ['kit.zip']);
        final request = acquisition.requests.single;
        expect(request.archive, isTrue, reason: 'kit.zip is an archive hint');
        expect(request.bearerToken, 'tok');
        expect(
          request.allowedRedirectHosts,
          githubComProfile.deliveryHostSuffixes,
        );
      },
    );

    test(
      'staged bytes that differ from the bound digest are refused',
      () async {
        // The acquisition reports the expected digest but the staged file
        // holds different bytes: the manifest must never bind them.
        stageArtifact(
          reportedDigest: 'sha256:$artifactDigest',
          fileBytes: 'tampered-bytes',
        );

        await expectLater(
          service.review(context, artifactSource()),
          throwsA(isA<MambaException>()),
        );
        expect(await snapshots.list(context), isEmpty);
        expect(
          records
              .singleWhere(
                (record) => record.attrs['event'] == 'remote.digest.refused',
              )
              .attrs['outcome'],
          'staged_digest_mismatch',
        );
        expect(records.toString(), isNot(contains('tampered-bytes')));
      },
    );

    test('a missing reported download digest is refused', () async {
      stageArtifact();

      await expectLater(
        service.review(context, artifactSource()),
        throwsA(isA<MambaException>()),
      );
      expect(await snapshots.list(context), isEmpty);
      expect(
        records
            .singleWhere(
              (record) => record.attrs['event'] == 'remote.digest.refused',
            )
            .attrs['outcome'],
        'digest_mismatch',
      );
    });
  });
}

RemoteProviderHttpResponse _json(Object? body) => RemoteProviderHttpResponse(
  statusCode: 200,
  headers: const <String, String>{},
  body: utf8.encode(jsonEncode(body)),
);

/// A deterministic provider metadata double.
final class _FakeProviderHttp implements RemoteProviderHttpClient {
  final List<({Uri uri, Map<String, String> headers})> requests =
      <({Uri uri, Map<String, String> headers})>[];
  final List<
    ({
      String path,
      RemoteProviderHttpResponse Function(Uri, Map<String, String>) handler,
    })
  >
  routes =
      <
        ({
          String path,
          RemoteProviderHttpResponse Function(Uri, Map<String, String>) handler,
        })
      >[];

  void onPath(
    String path,
    RemoteProviderHttpResponse Function(Uri, Map<String, String>) handler,
  ) {
    routes.add((path: path, handler: handler));
  }

  @override
  Future<RemoteProviderHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration timeout,
  }) async {
    requests.add((uri: uri, headers: Map<String, String>.of(headers)));
    for (final entry in routes) {
      if (uri.path == entry.path) return entry.handler(uri, headers);
    }
    return RemoteProviderHttpResponse(
      statusCode: 404,
      headers: const <String, String>{},
      body: const <int>[],
    );
  }
}

/// A deterministic acquisition double returning pre-staged workspaces.
final class _FakeAcquisition implements AcquisitionService {
  final List<AcquisitionRequest> requests = <AcquisitionRequest>[];
  AcquisitionWorkspace? next;

  @override
  Future<AcquisitionWorkspace> acquire(AcquisitionRequest request) async {
    requests.add(request);
    final workspace = next;
    if (workspace == null) {
      throw MambaException('The fake acquisition has no staged workspace.');
    }
    return workspace;
  }
}
