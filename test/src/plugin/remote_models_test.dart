import 'package:agent_resource/src/plugin/remote_contract.dart';
import 'package:agent_resource/src/plugin/remote_provider_profile.dart';
import 'package:agent_resource/src/plugin/remote_import_source.dart';
import 'package:agent_resource/src/plugin/remote_snapshot_document.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  group('remote contract constants', () {
    test('budgets match the remote review contract', () {
      expect(remoteReviewDeadline, const Duration(seconds: 120));
      expect(remoteMaxPayloadBytes, 64 * 1024 * 1024);
      expect(remoteMaxDownloadedBytes, 256 * 1024 * 1024);
      expect(remoteMaxMaterializedBytes, 256 * 1024 * 1024);
      expect(remoteMaxEntries, 10000);
      expect(remoteMaxDepth, 32);
      expect(remoteMaxRedirects, 5);
      expect(remoteSnapshotRetention, const Duration(hours: 24));
    });
  });

  group('normalizeRemoteSha256', () {
    const hex =
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    test('accepts bare and prefixed forms', () {
      expect(normalizeRemoteSha256(hex), hex);
      expect(normalizeRemoteSha256('sha256:$hex'), hex);
      expect(normalizeRemoteSha256('  sha256:${hex.toUpperCase()}  '), hex);
    });
    test('rejects non-SHA-256 values', () {
      expect(normalizeRemoteSha256(''), isNull);
      expect(normalizeRemoteSha256('abc'), isNull);
      expect(
        normalizeRemoteSha256(
          'sha256:${'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'}',
        ),
        isNull,
      );
      expect(
        normalizeRemoteSha256(
          'sha1:${'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'}',
        ),
        isNull,
      );
      expect(
        normalizeRemoteSha256(
          'sha256:${'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'}ff',
        ),
        isNull,
      );
      expect(normalizeRemoteSha256('not-a-digest'), isNull);
    });
  });

  group('provider profiles', () {
    test('ships the three SaaS profiles', () {
      expect(remoteSaasProfiles.map((p) => p.id), [
        'github-com',
        'gitlab-com',
        'bitbucket-cloud',
      ]);
      expect(remoteSaasProfileById('github-com'), same(githubComProfile));
      expect(remoteSaasProfileById('gitlab-com'), same(gitLabComProfile));
      expect(
        remoteSaasProfileById('bitbucket-cloud'),
        same(bitbucketCloudProfile),
      );
      expect(remoteSaasProfileById('custom.example.com'), isNull);
    });

    test('delivery host matching covers suffixes and subdomains', () {
      expect(githubComProfile.allowsDeliveryHost('github.com'), isTrue);
      expect(
        githubComProfile.allowsDeliveryHost('objects.githubusercontent.com'),
        isTrue,
      );
      expect(githubComProfile.allowsDeliveryHost('evilgithub.com'), isFalse);
      expect(
        githubComProfile.allowsDeliveryHost('github.com.evil.test'),
        isFalse,
      );
    });

    test('qualified refuses non-HTTPS origins and empty delivery hosts', () {
      expect(
        () => RemoteProviderProfile.qualified(
          id: 'x',
          provider: RemoteProvider.github,
          deployment: const RemoteDeployment(name: 'self'),
          apiBase: Uri.parse('http://git.example.com'),
          repositoryBase: Uri.https('git.example.com'),
          deliveryHostSuffixes: {'example.com'},
        ),
        throwsA(isA<MambaException>()),
      );
      expect(
        () => RemoteProviderProfile.qualified(
          id: 'x',
          provider: RemoteProvider.github,
          deployment: const RemoteDeployment(name: 'self'),
          apiBase: Uri.https('api.example.com'),
          repositoryBase: Uri.https('git.example.com'),
          deliveryHostSuffixes: const {},
        ),
        throwsA(isA<MambaException>()),
      );
      expect(
        () => RemoteProviderProfile.qualified(
          id: 'x',
          provider: RemoteProvider.github,
          deployment: const RemoteDeployment(name: 'self'),
          apiBase: Uri.https('api.example.com', '/api/v4'),
          repositoryBase: Uri.https('git.example.com'),
          deliveryHostSuffixes: {'.example.com'},
        ),
        throwsA(isA<MambaException>()),
      );
    });
  });

  group('import source evidence', () {
    test('selectors produce stable evidence JSON', () {
      expect(
        const RemoteCommitSelector('aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa')
            .toEvidenceJson(),
        {'kind': 'commit', 'value': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'},
      );
      expect(const RemoteTagSelector('v1.0').toEvidenceJson(), {
        'kind': 'tag',
        'value': 'v1.0',
      });
      expect(const RemoteDefaultBranchSelector().toEvidenceJson(), {
        'kind': 'default-branch',
      });
      expect(
        const RemoteGithubReleaseAssetSelector(
          releaseTag: 'v1',
          assetName: 'kit.zip',
        ).form,
        'github-release-asset',
      );
      expect(
        const RemoteGitlabPackageFileSelector(
          packageName: 'kit',
          packageVersion: '1.0',
          fileName: 'kit.zip',
        ).toEvidenceJson(),
        {
          'kind': 'artifact',
          'form': 'gitlab-package-file',
          'packageName': 'kit',
          'packageVersion': '1.0',
          'fileName': 'kit.zip',
        },
      );
    });
  });

  group('snapshot document', () {
    const snapshotId = 'prs_00000000000000000000000000000000';

    RemoteSnapshotDocument document({
      String id = snapshotId,
      Map<String, Object?>? source,
      RemoteStagedContent? content,
    }) => RemoteSnapshotDocument(
      snapshotId: id,
      createdAt: '2025-01-01T00:00:00.000Z',
      expiresAt: '2025-01-02T00:00:00.000Z',
      source: source ?? _source(),
      content:
          content ??
          const RemoteStagedContent(
            files: {
              'SKILL.md': RemoteStagedFileDigest(
                sha256: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
                byteLength: 12,
              ),
            },
            directories: ['skills'],
            totalBytes: 12,
          ),
    );

    test('round-trips through encode and decode', () {
      final doc = document();
      final decoded = RemoteSnapshotDocument.decode(doc.encode());
      expect(decoded.snapshotId, snapshotId);
      expect(decoded.digest, doc.digest);
      expect(decoded.content.files.keys, ['SKILL.md']);
      expect(decoded.isEligibleAt(DateTime.utc(2025)), isTrue);
      expect(decoded.isEligibleAt(DateTime.utc(2025, 1, 3)), isFalse);
    });

    test('refuses a tampered digest', () {
      final encoded = document().encode();
      final tampered = encoded.replaceFirst(
        '"totalBytes":12',
        '"totalBytes":13',
      );
      expect(
        () => RemoteSnapshotDocument.decode(tampered),
        throwsA(isA<FormatException>()),
      );
    });

    test('refuses unknown fields and unsafe staged paths', () {
      final doc = document().toJson();
      doc['surprise'] = true;
      expect(
        () => RemoteSnapshotDocument.fromJson(doc),
        throwsA(isA<FormatException>()),
      );
      final unsafe = document(
        content: const RemoteStagedContent(
          files: {
            '../escape.txt': RemoteStagedFileDigest(
              sha256: 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
              byteLength: 1,
            ),
          },
          directories: [],
          totalBytes: 1,
        ),
      );
      expect(
        () => RemoteSnapshotDocument.fromJson(unsafe.toJson()),
        throwsA(isA<FormatException>()),
      );
    });

    test('refuses retention windows beyond 24 hours', () {
      final doc = document().toJson();
      doc['expiresAt'] = '2025-01-03T00:00:00.000Z';
      // Recompute is impossible without the private digest; the window
      // check fires before the digest check.
      expect(
        () => RemoteSnapshotDocument.fromJson(doc),
        throwsA(isA<FormatException>()),
      );
    });

    test('refuses content counts that do not bind', () {
      final doc = document().toJson();
      final content = doc['content']! as Map<String, Object?>;
      content['fileCount'] = 5;
      expect(
        () => RemoteSnapshotDocument.fromJson(doc),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects malformed snapshot identifiers', () {
      expect(isRemoteSnapshotId(snapshotId), isTrue);
      expect(isRemoteSnapshotId('prs_short'), isFalse);
      expect(
        isRemoteSnapshotId('drf_00000000000000000000000000000000'),
        isFalse,
      );
      expect(
        () => RemoteSnapshotDocument.decode(document(id: 'bad').encode()),
        throwsA(isA<FormatException>()),
      );
    });
  });
}

Map<String, Object?> _source() => <String, Object?>{
  'provider': 'github',
  'profile': 'github-com',
  'deployment': 'GitHub.com',
  'repository': <String, Object?>{'id': '123', 'path': 'o/r'},
  'selector': <String, Object?>{'kind': 'branch', 'value': 'main'},
  'resolvedCommit': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
};
