import 'package:agent_resource/src/pack/github_release_resolver.dart';
import 'package:agent_resource/src/pack/pack_acquisition.dart';
import 'package:agent_resource/src/pack/pack_configuration.dart';
import 'package:agent_resource/src/pack/pack_models.dart';
import 'package:agent_resource/src/pack/pack_requests.dart';
import 'package:agent_resource/src/services/acquisition_service.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  late fslib.FileSystem fs;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
  });

  PackLifecycleRequest request({
    PackOperation operation = PackOperation.install,
    String? release,
    String? bump,
    bool interactive = false,
    bool yes = false,
  }) => PackLifecycleRequest(
    operation: operation,
    resourceType: PackResourceType.skill,
    processWorkingDirectory: '/',
    release: release,
    bump: bump,
    interactive: interactive,
    yes: yes,
  );

  PackDefinition pack({
    required PackSource source,
    PackTrack track = const LocalTrack(),
  }) => PackDefinition(
    key: 'owner/repo',
    source: source,
    install: const PackInstall(targets: <String>[]),
    update: PackUpdate(track: track),
    resources: PackResources.empty,
    discovery: const PackDiscovery(
      skillsDirectory: '.',
      agentsDirectory: 'agents',
      promptsDirectory: 'prompts',
    ),
  );

  PackConfiguration configuration() {
    fs.file('/config/config.toml').createSync(recursive: true);
    return PackConfiguration.parse(
      'schema_version = 1\n',
      configPath: '/config/config.toml',
    );
  }

  group('PackReleaseEvidence', () {
    const identity = GithubRepositoryIdentity(
      host: 'github.com',
      repository: 'owner/repo',
      id: 42,
    );
    const release = GithubReleaseEvidence(
      repository: identity,
      id: 7,
      literalTag: 'v1.2.3',
      isDraft: false,
      isPrerelease: false,
      commit: 'abc',
    );

    test('captures archive acquisitions without attachment evidence', () {
      final evidence = PackReleaseEvidence.fromResolution(
        GithubReleaseResolution(
          release: release,
          acquisition: GithubArchiveAcquisition(
            repositoryUri: Uri.parse('https://github.com/owner/repo'),
            gitRef: 'v1.2.3',
            commit: 'abc',
          ),
        ),
      );
      expect(evidence.repositoryHost, 'github.com');
      expect(evidence.repositoryId, 42);
      expect(evidence.literalTag, 'v1.2.3');
      expect(evidence.attachmentId, isNull);
      final json = evidence.toEvidenceJson();
      expect(json, isNot(contains('attachment')));
      expect((json['release']! as Map)['literalTag'], 'v1.2.3');
      expect((json['provider']! as Map)['repositoryId'], 42);
    });

    test('captures attachment evidence for attachment acquisitions', () {
      final evidence = PackReleaseEvidence.fromResolution(
        GithubReleaseResolution(
          release: release,
          acquisition: GithubAttachmentAcquisition(
            id: 99,
            name: 'pack.tar.gz',
            downloadUri: Uri.parse('https://example.com/asset'),
            size: 100,
            digest: 'deadbeef',
          ),
        ),
      );
      expect(evidence.attachmentId, 99);
      expect(evidence.attachmentName, 'pack.tar.gz');
      expect(evidence.attachmentDigest, 'deadbeef');
      final attachment =
          evidence.toEvidenceJson()['attachment']! as Map<String, Object?>;
      expect(attachment['releaseId'], 7);
      expect(attachment['digest'], 'deadbeef');
    });
  });

  group('PackAcquisitionCoordinator.acquire', () {
    PackAcquisitionCoordinator coordinator(
      _SpyAcquisition acquirer, {
      Future<bool> Function(String)? confirm,
      Future<String?> Function(String, List<String>)? choose,
    }) => PackAcquisitionCoordinator(
      fileSystem: fs,
      acquirer: acquirer,
      releases: const GithubReleaseResolver(),
      confirm: confirm ?? (_) async => true,
      choose: choose ?? (_, _) async => null,
    );

    test('forwards the locator of a local source', () async {
      final acquirer = _SpyAcquisition(fs);
      final acquired = await coordinator(acquirer).acquire(
        pack(source: const LocalPackSource(path: '/source')),
        configuration(),
        request: request(),
      );
      expect(acquirer.lastRequest!.locator, '/source');
      expect(acquirer.lastRequest!.ref, isNull);
      expect(acquired.release, isNull);
    });

    test('selects the branch ref of a branch track', () async {
      final acquirer = _SpyAcquisition(fs);
      await coordinator(acquirer).acquire(
        pack(
          source: const GitPackSource(url: 'https://example.com/r.git'),
          track: const BranchTrack('main'),
        ),
        configuration(),
        request: request(),
      );
      expect(acquirer.lastRequest!.locator, 'https://example.com/r.git');
      expect(acquirer.lastRequest!.ref, 'main');
    });

    test('selects the commit of a commit track', () async {
      final acquirer = _SpyAcquisition(fs);
      await coordinator(acquirer).acquire(
        pack(
          source: const GitPackSource(url: 'https://example.com/r.git'),
          track: const CommitTrack('abc123'),
        ),
        configuration(),
        request: request(),
      );
      expect(acquirer.lastRequest!.ref, 'abc123');
    });

    test('refuses a release track on a non-GitHub source', () async {
      final acquirer = _SpyAcquisition(fs);
      expect(
        () => coordinator(acquirer).acquire(
          pack(
            source: const GitPackSource(url: 'https://example.com/r.git'),
            track: const ReleaseTrack(artifact: ReleaseArtifact.archive),
          ),
          configuration(),
          request: request(),
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('Release tracks require a GitHub repository source.'),
          ),
        ),
      );
      expect(acquirer.lastRequest, isNull);
    });

    test(
      'refuses when downloaded bytes do not match the provider digest',
      () async {
        final acquirer = _SpyAcquisition(fs, downloadDigest: 'deadbeef');
        final resolver = _ArchiveResolver(
          digest: 'sha256:0000',
          attachment: true,
        );
        final coordinatorWithResolver = PackAcquisitionCoordinator(
          fileSystem: fs,
          acquirer: acquirer,
          releases: resolver,
          confirm: (_) async => true,
          choose: (_, _) async => null,
        );
        await expectLater(
          coordinatorWithResolver.acquire(
            pack(
              source: const GitHubPackSource(
                host: 'github.com',
                repository: 'owner/repo',
              ),
              track: const ReleaseTrack(artifact: ReleaseArtifact.archive),
            ),
            configuration(),
            request: request(release: 'v1.0.0'),
          ),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('do not match the provider digest'),
            ),
          ),
        );
      },
    );
  });
}

final class _SpyAcquisition implements AcquisitionService {
  _SpyAcquisition(this.fileSystem, {this.downloadDigest});

  final fslib.FileSystem fileSystem;
  final String? downloadDigest;
  AcquisitionRequest? lastRequest;

  @override
  Future<AcquisitionWorkspace> acquire(AcquisitionRequest request) async {
    lastRequest = request;
    return AcquisitionWorkspace(
      selectedRoot: '/source',
      selectedFile: null,
      fileSystem: fileSystem,
      provenance: AcquisitionProvenance(
        kind: AcquisitionLocatorKind.local,
        requestedLocator: request.locator,
        resolvedLocator: '/source',
        subpath: request.subpath,
        temporary: false,
        directFile: false,
        durableLocalDirectory: true,
        downloadDigest: downloadDigest,
      ),
    );
  }
}

final class _ArchiveResolver implements GithubReleaseResolver {
  _ArchiveResolver({required this.digest, this.attachment = false});

  final String digest;
  final bool attachment;

  static const _identity = GithubRepositoryIdentity(
    host: 'github.com',
    repository: 'owner/repo',
    id: 42,
  );

  @override
  Future<GithubReleaseResolution> resolve({
    required GitHubPackSource source,
    required ReleaseTrack track,
    required Object? policy,
    Object? current,
    String? exactTag,
  }) async {
    const release = GithubReleaseEvidence(
      repository: _identity,
      id: 7,
      literalTag: 'v1.0.0',
      isDraft: false,
      isPrerelease: false,
    );
    return GithubReleaseResolution(
      release: release,
      acquisition: GithubAttachmentAcquisition(
        id: 99,
        name: 'pack.tar.gz',
        downloadUri: Uri.parse('https://example.com/asset'),
        size: 100,
        digest: digest.substring('sha256:'.length),
      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
