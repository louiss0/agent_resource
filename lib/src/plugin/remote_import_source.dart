import 'remote_provider_profile.dart';

/// A repository selector: which commit of the repository the operator
/// selected. Every selector resolves against the provider to a full commit
/// before any content is fetched; the resolved commit is what gets pinned.
sealed class RemoteRepositorySelector {
  const RemoteRepositorySelector();

  /// The evidence JSON recorded for the requested selector.
  Map<String, Object?> toEvidenceJson();
}

/// An explicit full commit identifier.
final class RemoteCommitSelector extends RemoteRepositorySelector {
  const RemoteCommitSelector(this.commit);

  /// A full hexadecimal commit id (40 or 64 characters).
  final String commit;

  @override
  Map<String, Object?> toEvidenceJson() => <String, Object?>{
    'kind': 'commit',
    'value': commit,
  };
}

/// An explicit branch name.
final class RemoteBranchSelector extends RemoteRepositorySelector {
  const RemoteBranchSelector(this.branch);

  final String branch;

  @override
  Map<String, Object?> toEvidenceJson() => <String, Object?>{
    'kind': 'branch',
    'value': branch,
  };
}

/// An explicit tag name; annotated tags are peeled to their commit.
final class RemoteTagSelector extends RemoteRepositorySelector {
  const RemoteTagSelector(this.tag);

  final String tag;

  @override
  Map<String, Object?> toEvidenceJson() => <String, Object?>{
    'kind': 'tag',
    'value': tag,
  };
}

/// The repository's default branch. Resolution still pins the resolved
/// commit; the convenience never floats.
final class RemoteDefaultBranchSelector extends RemoteRepositorySelector {
  const RemoteDefaultBranchSelector();

  @override
  Map<String, Object?> toEvidenceJson() => const <String, Object?>{
    'kind': 'default-branch',
  };
}

/// An uploaded-artifact selector. The concrete form is provider-specific;
/// each form names exactly one provider-documented artifact coordinate.
sealed class RemoteArtifactSelector {
  const RemoteArtifactSelector();

  /// The stable form identifier recorded in snapshot evidence.
  String get form;

  /// The evidence JSON recorded for the requested selector.
  Map<String, Object?> toEvidenceJson();
}

/// A GitHub release asset selected by release tag and asset name.
final class RemoteGithubReleaseAssetSelector extends RemoteArtifactSelector {
  const RemoteGithubReleaseAssetSelector({
    required this.releaseTag,
    required this.assetName,
  });

  final String releaseTag;
  final String assetName;

  @override
  String get form => 'github-release-asset';

  @override
  Map<String, Object?> toEvidenceJson() => <String, Object?>{
    'kind': 'artifact',
    'form': form,
    'releaseTag': releaseTag,
    'assetName': assetName,
  };
}

/// A GitLab Generic Package file selected by package coordinate.
final class RemoteGitlabPackageFileSelector extends RemoteArtifactSelector {
  const RemoteGitlabPackageFileSelector({
    required this.packageName,
    required this.packageVersion,
    required this.fileName,
  });

  final String packageName;
  final String packageVersion;
  final String fileName;

  @override
  String get form => 'gitlab-package-file';

  @override
  Map<String, Object?> toEvidenceJson() => <String, Object?>{
    'kind': 'artifact',
    'form': form,
    'packageName': packageName,
    'packageVersion': packageVersion,
    'fileName': fileName,
  };
}

/// A GitLab release asset link that resolves to an eligible
/// provider-hosted Generic Package coordinate on the same deployment.
final class RemoteGitlabReleaseLinkSelector extends RemoteArtifactSelector {
  const RemoteGitlabReleaseLinkSelector({
    required this.releaseTag,
    this.linkName,
  });

  final String releaseTag;

  /// When set, only the release link with this name is eligible.
  final String? linkName;

  @override
  String get form => 'gitlab-release-link';

  @override
  Map<String, Object?> toEvidenceJson() => <String, Object?>{
    'kind': 'artifact',
    'form': form,
    'releaseTag': releaseTag,
    'linkName': linkName,
  };
}

/// A Bitbucket Cloud repository Download selected by file name.
final class RemoteBitbucketDownloadSelector extends RemoteArtifactSelector {
  const RemoteBitbucketDownloadSelector({required this.fileName});

  final String fileName;

  @override
  String get form => 'bitbucket-download';

  @override
  Map<String, Object?> toEvidenceJson() => <String, Object?>{
    'kind': 'artifact',
    'form': form,
    'fileName': fileName,
  };
}

/// A remote import source: an operator-selected provider profile plus an
/// explicit repository or artifact coordinate. The profile and selector are
/// always explicit; nothing is discovered ambiently.
sealed class RemoteImportSource {
  const RemoteImportSource({required this.profile, this.credentialVariable});

  /// The qualified provider profile the operator selected.
  final RemoteProviderProfile profile;

  /// The name of an environment variable holding a read-only provider
  /// credential for this acquisition. The variable is an explicit reference:
  /// its value is used for this review only and is never recorded in
  /// prompts, snapshots, reports, or packages. Inline secrets and ambient
  /// credential discovery are not supported.
  final String? credentialVariable;
}

/// A repository source resolved to a pinned commit before acquisition.
final class RemoteRepositorySource extends RemoteImportSource {
  const RemoteRepositorySource({
    required super.profile,
    required this.repository,
    required this.selector,
    this.subpath,
    super.credentialVariable,
  });

  /// The provider repository coordinate, e.g. `owner/repo` or a nested
  /// GitLab `group/sub/project` path.
  final String repository;

  /// The operator-selected repository selector.
  final RemoteRepositorySelector selector;

  /// An optional repository-relative directory selecting part of the tree.
  final String? subpath;
}

/// An uploaded-artifact source. Artifact payloads require an expected
/// SHA-256 before download: either [expectedSha256] supplied by the
/// operator or digest evidence the provider documents for the selected
/// artifact. Conflicting or missing evidence is a refusal.
final class RemoteArtifactSource extends RemoteImportSource {
  const RemoteArtifactSource({
    required super.profile,
    required this.repository,
    required this.artifact,
    this.expectedSha256,
    super.credentialVariable,
  });

  /// The provider repository coordinate the artifact belongs to.
  final String repository;

  /// The operator-selected artifact coordinate.
  final RemoteArtifactSelector artifact;

  /// The operator-supplied expected SHA-256, as 64 hex characters with an
  /// optional `sha256:` prefix. When the provider also documents digest
  /// evidence for the artifact, the two must agree.
  final String? expectedSha256;
}
