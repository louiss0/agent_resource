import 'package:file/file.dart';
import 'package:mamba/mamba.dart';

import '../installation/resource_catalog.dart';
import '../lifecycle/lifecycle_models.dart';
import '../services/acquisition_service.dart';
import 'github_release_resolver.dart';
import 'pack_configuration.dart';
import 'pack_models.dart';
import 'pack_requests.dart';
import 'release_policy.dart' as release_policy;

/// The provider evidence of a resolved release acquisition, recorded into
/// the installation origin so later operations can compare identities.
final class PackReleaseEvidence {
  const PackReleaseEvidence({
    required this.repositoryHost,
    required this.repositoryName,
    required this.repositoryId,
    required this.id,
    required this.literalTag,
    required this.draft,
    required this.prerelease,
    this.commit,
    this.attachmentId,
    this.attachmentName,
    this.attachmentDigest,
  });

  factory PackReleaseEvidence.fromResolution(
    GithubReleaseResolution resolution,
  ) {
    final release = resolution.release;
    final acquisition = resolution.acquisition;
    return PackReleaseEvidence(
      repositoryHost: release.repository.host,
      repositoryName: release.repository.repository,
      repositoryId: release.repository.id,
      id: release.id,
      literalTag: release.literalTag,
      draft: release.isDraft,
      prerelease: release.isPrerelease,
      commit: release.commit,
      attachmentId: switch (acquisition) {
        GithubAttachmentAcquisition attachment => attachment.id,
        _ => null,
      },
      attachmentName: switch (acquisition) {
        GithubAttachmentAcquisition attachment => attachment.name,
        _ => null,
      },
      attachmentDigest: switch (acquisition) {
        GithubAttachmentAcquisition attachment => attachment.digest,
        _ => null,
      },
    );
  }

  final String repositoryHost;
  final String repositoryName;
  final int repositoryId;
  final int id;
  final String literalTag;
  final bool draft;
  final bool prerelease;
  final String? commit;
  final int? attachmentId;
  final String? attachmentName;
  final String? attachmentDigest;

  Map<String, Object?> toEvidenceJson() => {
    'provider': {'host': repositoryHost, 'repositoryId': repositoryId},
    'release': {
      'id': id,
      'literalTag': literalTag,
      'draft': draft,
      'prerelease': prerelease,
      'commit': commit,
    },
    if (attachmentId != null)
      'attachment': {
        'id': attachmentId,
        'releaseId': id,
        'name': attachmentName,
        'digest': attachmentDigest,
      },
  };
}

/// The workspace of one acquired pack source and its release evidence.
final class AcquiredPackSource {
  const AcquiredPackSource(this.workspace, this.release);

  final AcquisitionWorkspace workspace;
  final PackReleaseEvidence? release;
}

/// The acquisition lane of one pack source: locator and ref selection,
/// release-track resolution, attachment identity gates, and the provider
/// digest verification of the downloaded bytes.
final class PackAcquisitionCoordinator {
  const PackAcquisitionCoordinator({
    required this.fileSystem,
    required this.acquirer,
    required this.releases,
    required this.confirm,
    required this.choose,
  });

  final FileSystem fileSystem;
  final AcquisitionService acquirer;
  final GithubReleaseResolver releases;
  final Future<bool> Function(String label) confirm;
  final Future<String?> Function(String label, List<String> choices) choose;

  /// Acquires the source of [pack] into a workspace, resolving the release
  /// track when the pack follows one.
  Future<AcquiredPackSource> acquire(
    PackDefinition pack,
    PackConfiguration configuration, {
    required PackLifecycleRequest request,
    List<InstallationRecord> existing = const <InstallationRecord>[],
  }) async {
    final source = pack.source;
    final track = pack.update.track;
    var locator = switch (source) {
      LocalPackSource local => local.path,
      GitHubPackSource github => 'https://${github.host}/${github.repository}',
      GitPackSource git => git.url,
      DownloadPackSource download => download.url,
    };
    var ref = switch (track) {
      BranchTrack branch => branch.name,
      TagTrack tag => tag.name,
      CommitTrack commit => commit.commit,
      _ => null,
    };
    PackReleaseEvidence? release;
    if (track is ReleaseTrack) {
      if (source is! GitHubPackSource) {
        throw MambaException(
          'Release tracks require a GitHub repository source.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final current = existing.isEmpty
          ? null
          : switch (existing.first.origin['release']) {
              final Map<String, Object?> value =>
                release_policy.ReleaseCandidate(
                  literalTag: value['literalTag']! as String,
                  id: value['id']?.toString(),
                  isDraft: value['draft'] == true,
                  isPrerelease: value['prerelease'] == true,
                ),
              _ => null,
            };
      final requestedBump = request.bump ?? pack.update.bump?.name;
      if (request.release == null && current != null && requestedBump == null) {
        if (!request.interactive || request.yes) {
          throw MambaException(
            'A release update requires --bump or a saved update.bump policy; '
            'no implicit latest or major bump is assumed.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
      }
      final bump = requestedBump ?? await _promptReleaseBump(request);
      try {
        final resolution = await releases.resolve(
          source: source,
          track: track,
          policy: release_policy.ReleasePolicy(
            bump: switch (bump) {
              'patch' => release_policy.ReleaseBump.patch,
              'minor' => release_policy.ReleaseBump.minor,
              'major' => release_policy.ReleaseBump.major,
              null => release_policy.ReleaseBump.major,
              final value => throw MambaException(
                'Unsupported release bump: $value.',
                exitCode: PackProcessStatus.invalidInput.code,
              ),
            },
            includePrerelease:
                request.includePrerelease || pack.update.includePrerelease,
          ),
          current: current,
          exactTag: request.release,
        );
        release = PackReleaseEvidence.fromResolution(resolution);
        switch (resolution.acquisition) {
          case GithubArchiveAcquisition archive:
            locator = archive.repositoryUri.toString();
            ref = archive.commit ?? archive.gitRef;
          case GithubAttachmentAcquisition attachment:
            locator = attachment.downloadUri.toString();
            ref = null;
            await _requireAttachmentIdentity(
              request,
              existing,
              attachment,
              resolution.release,
            );
        }
      } on GithubReleaseResolverException catch (error) {
        throw MambaException(
          error.message,
          exitCode: PackProcessStatus.invalidInput.code,
        );
      } on release_policy.ReleaseSelectionException catch (error) {
        throw MambaException(
          error.message,
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    }
    final workspace = await acquirer.acquire(
      AcquisitionRequest(
        locator: locator,
        cwd: fileSystem.path.dirname(configuration.configPath),
        resourceType: CatalogResourceType.skill,
        sourceKind: AcquisitionSourceKind.collection,
        ref: ref,
        subpath: source.subpath,
      ),
    );
    final expectedDigest = release?.attachmentDigest;
    final actualDigest = workspace.provenance.downloadDigest;
    if (expectedDigest != null &&
        actualDigest != null &&
        expectedDigest != 'sha256:$actualDigest') {
      await workspace.close();
      throw MambaException(
        'Downloaded attachment bytes do not match the provider digest.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    return AcquiredPackSource(workspace, release);
  }

  Future<void> _requireAttachmentIdentity(
    PackLifecycleRequest request,
    List<InstallationRecord> existing,
    GithubAttachmentAcquisition attachment,
    GithubReleaseEvidence release,
  ) async {
    final previous = existing
        .map((record) => record.origin['attachment'])
        .whereType<Map<String, Object?>>()
        .where((value) => value['name'] == attachment.name)
        .toList();
    if (previous.isEmpty) return;
    final recorded = previous.first;
    if (recorded['releaseId'] != release.id) return;
    final same =
        recorded['digest'] == attachment.digest &&
        recorded['id'] == attachment.id;
    if (same) return;
    if (!request.interactive || request.yes) {
      throw MambaException(
        'Changed or unverified same-release attachment bytes require live interactive acceptance; unattended --yes cannot accept them.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final accepted = await confirm(
      'The same release attachment ${attachment.name} has changed or unverified bytes. Accept this exact candidate?',
    );
    if (!accepted) {
      throw MambaException(
        'Changed attachment review cancelled; no resource was published.',
        exitCode: PackProcessStatus.cancelled.code,
      );
    }
    GithubReleaseResolver.requireAcceptedAttachmentChange(
      previous: GithubAttachmentEvidence(
        releaseId: recorded['releaseId'] is int
            ? recorded['releaseId']! as int
            : -1,
        attachmentId: recorded['id'] is int ? recorded['id']! as int : -1,
        attachmentName: recorded['name'] is String
            ? recorded['name']! as String
            : attachment.name,
        digest: recorded['digest'] is String
            ? recorded['digest']! as String
            : '',
      ),
      candidate: GithubReleaseResolution(
        release: release,
        acquisition: attachment,
      ),
      interactive: true,
      accepted: true,
    );
  }

  Future<String?> _promptReleaseBump(PackLifecycleRequest request) async {
    if (request.operation == PackOperation.validate ||
        !request.interactive ||
        request.yes) {
      return null;
    }
    final answer = await choose('Release bump [patch/minor/major]:', const [
      'patch',
      'minor',
      'major',
    ]);
    if (answer == null) {
      throw MambaException(
        'Release update cancelled; no implicit bump was selected.',
        exitCode: PackProcessStatus.cancelled.code,
      );
    }
    return answer;
  }
}
