import 'dart:convert';

import 'package:agent_resource/src/plugin/remote_import_source.dart';
import 'package:agent_resource/src/plugin/remote_provider_http.dart';
import 'package:agent_resource/src/plugin/remote_provider_profile.dart';
import 'package:agent_resource/src/plugin/remote_source_resolver.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  const commitA = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const commitB = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
  const commitC = 'cccccccccccccccccccccccccccccccccccccccc';
  const digestHex =
      'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd';

  late _FakeProviderHttp http;
  late RemoteSourceResolver resolver;

  RemoteProviderHttpResponse json(Object? body, {int status = 200}) =>
      RemoteProviderHttpResponse(
        statusCode: status,
        headers: const <String, String>{},
        body: utf8.encode(jsonEncode(body)),
      );

  setUp(() {
    http = _FakeProviderHttp();
    resolver = RemoteSourceResolver(
      http: http,
      environment: const <String, String>{},
    );
  });

  group('GitHub repository resolution', () {
    RemoteRepositorySource source({
      RemoteRepositorySelector selector = const RemoteBranchSelector('main'),
      String? credentialVariable,
    }) => RemoteRepositorySource(
      profile: githubComProfile,
      repository: 'octo/kit',
      selector: selector,
      credentialVariable: credentialVariable,
    );

    void githubRepo() {
      http.onPath(
        '/repos/octo/kit',
        (_, _) => json(<String, Object?>{
          'id': 7,
          'full_name': 'octo/kit',
          'default_branch': 'main',
          'clone_url': 'https://github.com/octo/kit.git',
        }),
      );
    }

    test('a branch selector pins the resolved commit', () async {
      githubRepo();
      http.onPath(
        '/repos/octo/kit/branches/main',
        (_, _) => json(<String, Object?>{
          'commit': <String, Object?>{'sha': commitA},
        }),
      );

      final resolved = await resolver.resolveRepository(
        githubComProfile,
        source(),
      );

      expect(resolved.resolvedCommit, commitA);
      expect(resolved.requestedRef, 'refs/heads/main');
      expect(resolved.repositoryPath, 'octo/kit');
      expect(resolved.cloneUrl.toString(), 'https://github.com/octo/kit.git');
      expect(resolved.evidence['provider'], 'github');
      expect(http.requests, hasLength(2));
      // The provider API is the only origin the credential may reach.
      for (final request in http.requests) {
        expect(request.uri.host, 'api.github.com');
      }
    });

    test('sends the named bearer credential to the API origin', () async {
      githubRepo();
      http.onPath(
        '/repos/octo/kit/branches/main',
        (_, _) => json(<String, Object?>{
          'commit': <String, Object?>{'sha': commitA},
        }),
      );
      resolver = RemoteSourceResolver(
        http: http,
        environment: const <String, String>{'GH_TOKEN': 'secret-token'},
      );

      await resolver.resolveRepository(
        githubComProfile,
        source(credentialVariable: 'GH_TOKEN'),
      );

      expect(
        http.requests.first.headers['authorization'],
        'Bearer secret-token',
      );
    });

    test('a named-but-missing credential variable is a refusal', () {
      expect(
        () => resolver.credentialFor(source(credentialVariable: 'GH_TOKEN')),
        throwsA(isA<MambaException>()),
      );
    });

    test('an annotated tag peels to its commit', () async {
      githubRepo();
      http.onPath(
        '/repos/octo/kit/git/ref/tags/v1.0',
        (_, _) => json(<String, Object?>{
          'object': <String, Object?>{'sha': commitB, 'type': 'tag'},
        }),
      );
      http.onPath(
        '/repos/octo/kit/git/tags/$commitB',
        (_, _) => json(<String, Object?>{
          'object': <String, Object?>{'sha': commitC, 'type': 'commit'},
        }),
      );

      final resolved = await resolver.resolveRepository(
        githubComProfile,
        source(selector: const RemoteTagSelector('v1.0')),
      );

      expect(resolved.resolvedCommit, commitC);
      expect(resolved.requestedRef, 'refs/tags/v1.0');
    });

    test('a lightweight tag resolves directly', () async {
      githubRepo();
      http.onPath(
        '/repos/octo/kit/git/ref/tags/v1.0',
        (_, _) => json(<String, Object?>{
          'object': <String, Object?>{'sha': commitC, 'type': 'commit'},
        }),
      );

      final resolved = await resolver.resolveRepository(
        githubComProfile,
        source(selector: const RemoteTagSelector('v1.0')),
      );

      expect(resolved.resolvedCommit, commitC);
      expect(http.requests, hasLength(2));
    });

    test('a commit selector that resolves differently is refused', () async {
      githubRepo();
      http.onPath(
        '/repos/octo/kit/commits/$commitA',
        (_, _) => json(<String, Object?>{'sha': commitB}),
      );

      expect(
        () => resolver.resolveRepository(
          githubComProfile,
          source(selector: RemoteCommitSelector(commitA)),
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('a clone URL on an ineligible host is refused', () async {
      http.onPath(
        '/repos/octo/kit',
        (_, _) => json(<String, Object?>{
          'id': 7,
          'full_name': 'octo/kit',
          'default_branch': 'main',
          'clone_url': 'https://git.evil.example.com/octo/kit.git',
        }),
      );

      expect(
        () => resolver.resolveRepository(githubComProfile, source()),
        throwsA(isA<MambaException>()),
      );
    });

    test('clone URL credentials are stripped before pinning', () async {
      http.onPath(
        '/repos/octo/kit',
        (_, _) => json(<String, Object?>{
          'id': 7,
          'full_name': 'octo/kit',
          'default_branch': 'main',
          'clone_url': 'https://user:pass@github.com/octo/kit.git',
        }),
      );
      http.onPath(
        '/repos/octo/kit/branches/main',
        (_, _) => json(<String, Object?>{
          'commit': <String, Object?>{'sha': commitA},
        }),
      );

      final resolved = await resolver.resolveRepository(
        githubComProfile,
        source(),
      );

      expect(resolved.cloneUrl.userInfo, isEmpty);
      expect(resolved.cloneUrl.host, 'github.com');
    });

    test('a non-2xx provider response is a refusal', () async {
      http.onPath(
        '/repos/octo/kit',
        (_, _) => json(<String, Object?>{}, status: 404),
      );

      expect(
        () => resolver.resolveRepository(githubComProfile, source()),
        throwsA(isA<MambaException>()),
      );
    });
  });

  group('GitHub release asset resolution', () {
    RemoteArtifactSource artifactSource({String? expectedSha256}) =>
        RemoteArtifactSource(
          profile: githubComProfile,
          repository: 'octo/kit',
          artifact: const RemoteGithubReleaseAssetSelector(
            releaseTag: 'v2.0',
            assetName: 'kit.zip',
          ),
          expectedSha256: expectedSha256,
        );

    void release(Map<String, Object?> asset) {
      http.onPath(
        '/repos/octo/kit/releases/tags/v2.0',
        (_, _) => json(<String, Object?>{
          'assets': <Object?>[asset],
        }),
      );
    }

    Map<String, Object?> asset({Object? digest}) => <String, Object?>{
      'id': 11,
      'name': 'kit.zip',
      'size': 1234,
      'browser_download_url':
          'https://github.com/octo/kit/releases/download/v2.0/kit.zip',
      'digest': ?digest,
    };

    test('provider digest evidence binds the artifact', () async {
      release(asset(digest: 'sha256:$digestHex'));

      final resolved = await resolver.resolveArtifact(
        githubComProfile,
        artifactSource(),
      );

      expect(resolved.expectedSha256, digestHex);
      expect(resolved.downloadUrl.host, 'github.com');
    });

    test('operator and provider digests must agree', () async {
      release(asset(digest: 'sha256:$digestHex'));

      expect(
        () => resolver.resolveArtifact(
          githubComProfile,
          artifactSource(expectedSha256: 'e' * 64),
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('an artifact without any digest evidence is refused', () async {
      release(asset());

      expect(
        () => resolver.resolveArtifact(githubComProfile, artifactSource()),
        throwsA(isA<MambaException>()),
      );
    });

    test('a missing asset is refused', () async {
      release(<String, Object?>{
        'id': 11,
        'name': 'other.zip',
        'size': 1,
        'browser_download_url': 'https://github.com/x/y.zip',
      });

      expect(
        () => resolver.resolveArtifact(githubComProfile, artifactSource()),
        throwsA(isA<MambaException>()),
      );
    });
  });

  group('GitLab resolution', () {
    test('a package file resolves with documented digest evidence', () async {
      http.onPath(
        '/api/v4/projects/g%2Fp',
        (_, _) => json(<String, Object?>{
          'id': 42,
          'default_branch': 'main',
          'http_url_to_repo': 'https://gitlab.com/g/p.git',
        }),
      );
      http.onPath(
        '/api/v4/projects/42/packages',
        (_, _) => json(<Object?>[
          <String, Object?>{
            'id': 9,
            'name': 'kit',
            'version': '1.0',
            'package_type': 'generic',
          },
        ]),
      );
      http.onPath(
        '/api/v4/projects/42/packages/9/package_files',
        (_, _) => json(<Object?>[
          <String, Object?>{
            'file_name': 'kit.zip',
            'file_sha256': 'sha256:$digestHex',
          },
        ]),
      );
      resolver = RemoteSourceResolver(
        http: http,
        environment: const <String, String>{'GL_TOKEN': 'gl-secret'},
      );

      final resolved = await resolver.resolveArtifact(
        gitLabComProfile,
        RemoteArtifactSource(
          profile: gitLabComProfile,
          repository: 'g/p',
          artifact: const RemoteGitlabPackageFileSelector(
            packageName: 'kit',
            packageVersion: '1.0',
            fileName: 'kit.zip',
          ),
          credentialVariable: 'GL_TOKEN',
        ),
      );

      expect(resolved.expectedSha256, digestHex);
      expect(
        resolved.downloadUrl.toString(),
        'https://gitlab.com/api/v4/projects/42/packages/generic/'
        'kit/1.0/kit.zip',
      );
      // GitLab credentials travel as PRIVATE-TOKEN, never Bearer.
      expect(http.requests.first.headers['private-token'], 'gl-secret');
      expect(http.requests.first.headers.containsKey('authorization'), isFalse);
    });

    test(
      'a package lookup failure degrades to operator-supplied digest',
      () async {
        http.onPath(
          '/api/v4/projects/g%2Fp',
          (_, _) => json(<String, Object?>{
            'id': 42,
            'default_branch': 'main',
            'http_url_to_repo': 'https://gitlab.com/g/p.git',
          }),
        );
        http.onPath(
          '/api/v4/projects/42/packages',
          (_, _) => json(const <String, Object?>{}, status: 500),
        );

        final resolved = await resolver.resolveArtifact(
          gitLabComProfile,
          RemoteArtifactSource(
            profile: gitLabComProfile,
            repository: 'g/p',
            artifact: const RemoteGitlabPackageFileSelector(
              packageName: 'kit',
              packageVersion: '1.0',
              fileName: 'kit.zip',
            ),
            expectedSha256: digestHex,
          ),
        );

        expect(resolved.expectedSha256, digestHex);
      },
    );

    test('a repository branch selector pins the commit', () async {
      http.onPath(
        '/api/v4/projects/g%2Fp',
        (_, _) => json(<String, Object?>{
          'id': 42,
          'default_branch': 'main',
          'http_url_to_repo': 'https://gitlab.com/g/p.git',
        }),
      );
      http.onPath(
        '/api/v4/projects/42/repository/branches/main',
        (_, _) => json(<String, Object?>{
          'commit': <String, Object?>{'id': commitA},
        }),
      );

      final resolved = await resolver.resolveRepository(
        gitLabComProfile,
        RemoteRepositorySource(
          profile: gitLabComProfile,
          repository: 'g/p',
          selector: const RemoteBranchSelector('main'),
        ),
      );

      expect(resolved.resolvedCommit, commitA);
      expect(resolved.requestedRef, 'refs/heads/main');
      expect(resolved.cloneUrl.toString(), 'https://gitlab.com/g/p.git');
    });
  });

  group('Bitbucket resolution', () {
    test('a repository selector strips userinfo from the clone URL', () async {
      http.onPath(
        '/2.0/repositories/ws/slug',
        (_, _) => json(<String, Object?>{
          'uuid': '{abc}',
          'full_name': 'ws/slug',
          'mainbranch': <String, Object?>{'name': 'main'},
          'links': <String, Object?>{
            'clone': <Object?>[
              <String, Object?>{
                'name': 'https',
                'href': 'https://user@bitbucket.org/ws/slug.git',
              },
              <String, Object?>{
                'name': 'ssh',
                'href': 'git@bitbucket.org:ws/slug.git',
              },
            ],
          },
        }),
      );
      http.onPath(
        '/2.0/repositories/ws/slug/commits/main',
        (_, _) => json(<String, Object?>{'hash': commitA}),
      );

      final resolved = await resolver.resolveRepository(
        bitbucketCloudProfile,
        RemoteRepositorySource(
          profile: bitbucketCloudProfile,
          repository: 'ws/slug',
          selector: const RemoteBranchSelector('main'),
        ),
      );

      expect(resolved.resolvedCommit, commitA);
      expect(resolved.cloneUrl.userInfo, isEmpty);
      expect(resolved.cloneUrl.toString(), 'https://bitbucket.org/ws/slug.git');
      expect(resolved.repositoryId, '{abc}');
    });

    test('a download requires an operator digest', () async {
      final source = RemoteArtifactSource(
        profile: bitbucketCloudProfile,
        repository: 'ws/slug',
        artifact: const RemoteBitbucketDownloadSelector(fileName: 'kit.zip'),
      );

      expect(
        () => resolver.resolveArtifact(bitbucketCloudProfile, source),
        throwsA(isA<MambaException>()),
      );

      final resolved = await resolver.resolveArtifact(
        bitbucketCloudProfile,
        RemoteArtifactSource(
          profile: bitbucketCloudProfile,
          repository: 'ws/slug',
          artifact: const RemoteBitbucketDownloadSelector(fileName: 'kit.zip'),
          expectedSha256: digestHex,
        ),
      );
      expect(
        resolved.downloadUrl.toString(),
        'https://api.bitbucket.org/2.0/repositories/ws/slug/downloads/kit.zip',
      );
      expect(resolved.expectedSha256, digestHex);
    });
  });

  group('cross-cutting refusals', () {
    test('a profile mismatch is refused before any request', () {
      final other = RemoteProviderProfile.qualified(
        id: 'github-enterprise',
        provider: RemoteProvider.github,
        deployment: const RemoteDeployment(name: 'GHES', version: '3.14'),
        apiBase: Uri.https('ghe.example.com', '/api/v3'),
        repositoryBase: Uri.https('ghe.example.com'),
        deliveryHostSuffixes: const {'ghe.example.com'},
      );
      final source = RemoteRepositorySource(
        profile: other,
        repository: 'octo/kit',
        selector: const RemoteBranchSelector('main'),
      );

      expect(
        () => resolver.resolveRepository(githubComProfile, source),
        throwsA(isA<MambaException>()),
      );
      expect(http.requests, isEmpty);
    });

    test('an artifact form for another provider is refused', () {
      expect(
        () => resolver.resolveArtifact(
          githubComProfile,
          RemoteArtifactSource(
            profile: githubComProfile,
            repository: 'octo/kit',
            artifact: const RemoteGitlabPackageFileSelector(
              packageName: 'kit',
              packageVersion: '1.0',
              fileName: 'kit.zip',
            ),
            expectedSha256: digestHex,
          ),
        ),
        throwsA(isA<MambaException>()),
      );
      expect(http.requests, isEmpty);
    });
  });
}

/// A deterministic provider metadata double.
///
/// Routes are matched on decoded path segments, so a GitLab project path
/// stays one segment (`g%2Fp` decodes to `g/p` inside `projects`).
final class _FakeProviderHttp implements RemoteProviderHttpClient {
  _FakeProviderHttp();

  final List<({Uri uri, Map<String, String> headers})> requests =
      <({Uri uri, Map<String, String> headers})>[];

  /// Routes are matched on the encoded request path exactly; `uri.path`
  /// preserves percent-encoding, so a GitLab project reference stays one
  /// wire segment (`g%2Fp`).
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

  RemoteProviderHttpResponse route(Uri uri, Map<String, String> headers) {
    for (final entry in routes) {
      if (uri.path == entry.path) return entry.handler(uri, headers);
    }
    return RemoteProviderHttpResponse(
      statusCode: 404,
      headers: const <String, String>{},
      body: const <int>[],
    );
  }

  @override
  Future<RemoteProviderHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration timeout,
  }) async {
    requests.add((uri: uri, headers: Map<String, String>.of(headers)));
    return route(uri, headers);
  }
}
