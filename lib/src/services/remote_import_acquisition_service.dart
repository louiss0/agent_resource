import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../installation/resource_catalog.dart';
import '../lifecycle/lifecycle_context.dart';
import '../plugin/remote_contract.dart';
import '../plugin/remote_import_source.dart';
import '../plugin/remote_provider_http.dart';
import '../plugin/remote_provider_profile.dart';
import '../plugin/remote_snapshot_document.dart';
import '../plugin/remote_snapshot_store.dart';
import '../plugin/remote_source_resolver.dart';
import 'acquisition_service.dart';

/// The outcome of one remote review.
///
/// A persisted review carries the private snapshot identity and payload
/// root apply may later consume; a dry-run review carries the same
/// inventory and provenance without writing private storage.
final class RemoteImportReview {
  const RemoteImportReview({
    required this.profile,
    required this.persisted,
    required this.content,
    required this.downloadedBytes,
    required this.provenance,
    required this.sourceEvidence,
    this.snapshotId,
    this.document,
    this.directory,
    this.payloadDirectory,
  });

  /// The qualified provider profile the review ran under.
  final RemoteProviderProfile profile;

  /// Whether the reviewed content was published to the snapshot store.
  final bool persisted;

  /// The staged content identity of the review.
  final RemoteStagedContent content;

  /// The aggregate bytes downloaded: provider metadata plus payload.
  final int downloadedBytes;

  /// The acquisition provenance of the payload fetch.
  final AcquisitionProvenance provenance;

  /// The source evidence block recorded in the snapshot manifest.
  final Map<String, Object?> sourceEvidence;

  /// The published snapshot identity, when persisted.
  final String? snapshotId;

  /// The validated snapshot manifest, when persisted.
  final RemoteSnapshotDocument? document;

  /// The private snapshot directory, when persisted.
  final String? directory;

  /// The private staged payload root, when persisted.
  final String? payloadDirectory;
}

/// Orchestrates one remote provider review.
///
/// The review resolves the explicit source against its qualified profile,
/// acquires the pinned payload through the hardened acquisition service,
/// enforces the remote contract budgets on the materialized tree, binds an
/// expected SHA-256 before artifact bytes are kept, and publishes the
/// result into the private expiring snapshot store. It never scaffolds,
/// plans, installs or publishes anything itself.
interface class RemoteImportAcquisitionService {
  factory RemoteImportAcquisitionService({
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    RemoteProviderHttpClient? http,
    AcquisitionService? acquisition,
    RemoteSnapshotStore? snapshots,
    Map<String, String>? environment,
  }) {
    final resolvedAcquisition =
        acquisition ?? AcquisitionService(fileSystem: fileSystem);
    return RemoteImportAcquisitionService._(
      fileSystem,
      http ?? const RemoteProviderHttp(),
      resolvedAcquisition,
      snapshots ?? RemoteSnapshotStore(fileSystem: fileSystem),
      environment ?? Platform.environment,
    );
  }

  RemoteImportAcquisitionService._(
    this._fileSystem,
    this._http,
    this._acquisition,
    this._snapshots,
    this._environment,
  );

  final fslib.FileSystem _fileSystem;
  final RemoteProviderHttpClient _http;
  final AcquisitionService _acquisition;
  final RemoteSnapshotStore _snapshots;
  final Map<String, String> _environment;

  /// Runs one remote review and, unless the context is a dry run,
  /// publishes the reviewed snapshot into private storage.
  Future<RemoteImportReview> review(
    LifecycleContext context,
    RemoteImportSource source, {
    CatalogResourceType resourceType = CatalogResourceType.skill,
  }) async {
    final clock = Stopwatch()..start();
    Duration remaining() {
      final left = remoteReviewDeadline - clock.elapsed;
      if (left <= Duration.zero) {
        throw MambaException(
          'The remote review deadline elapsed.',
          exitCode: 3,
        );
      }
      return left;
    }

    final resolver = RemoteSourceResolver(
      http: _http,
      environment: _environment,
      deadline: remoteReviewDeadline,
      clock: clock,
    );
    final profile = source.profile;
    final credential = resolver.credentialFor(source);
    final AcquisitionWorkspace workspace;
    final Map<String, Object?> sourceEvidence;
    final int downloadedBytes;
    String? expectedArtifactSha256;

    switch (source) {
      case RemoteRepositorySource repository:
        final resolved = await resolver.resolveRepository(profile, repository);
        sourceEvidence = _repositoryEvidence(
          profile,
          repository,
          resolved,
        );
        workspace = await _acquisition.acquire(
          AcquisitionRequest(
            locator: resolved.cloneUrl.toString(),
            cwd: context.cwd,
            resourceType: resourceType,
            ref: resolved.requestedRef,
            subpath: repository.subpath,
            deadline: remaining(),
            bearerToken: credential,
          ),
        );
        // Commit pinning: the fetched commit must be exactly the commit the
        // provider resolved. A moved ref is a refusal, never a silent
        // re-pin.
        final fetched = workspace.provenance.resolvedCommit;
        if (fetched == null ||
            fetched.toLowerCase() != resolved.resolvedCommit.toLowerCase()) {
          throw MambaException(
            'The remote ref moved between resolution and acquisition.',
            exitCode: 3,
          );
        }
      case RemoteArtifactSource artifact:
        final resolved = await resolver.resolveArtifact(profile, artifact);
        sourceEvidence = _artifactEvidence(
          profile,
          artifact,
          resolved,
        );
        workspace = await _acquisition.acquire(
          AcquisitionRequest(
            locator: resolved.downloadUrl.toString(),
            cwd: context.cwd,
            resourceType: resourceType,
            deadline: remaining(),
            archive: _archiveHint(artifact.artifact),
            bearerToken: credential,
            allowedRedirectHosts: profile.deliveryHostSuffixes,
          ),
        );
        // The expected digest was established before the download; the
        // fetched bytes must match it before anything is kept.
        final digest = workspace.provenance.downloadDigest;
        final bare = digest != null && digest.startsWith('sha256:')
            ? digest.substring('sha256:'.length)
            : digest;
        if (bare == null ||
            bare.toLowerCase() != resolved.expectedSha256) {
          throw MambaException(
            'The artifact payload does not match its expected SHA-256.',
            exitCode: 3,
          );
        }
        expectedArtifactSha256 = resolved.expectedSha256;
    }

    try {
      downloadedBytes =
          resolver.downloadedBytes + (workspace.provenance.downloadBytes ?? 0);
      if (downloadedBytes > remoteMaxDownloadedBytes) {
        throw MambaException(
          'The remote review exceeded its downloaded-bytes budget.',
          exitCode: 3,
        );
      }
      final staged = _stagePayload(workspace);
      // A direct-file artifact's staged bytes are the payload itself: the
      // digest bound before download must match the bytes actually kept,
      // not only the digest the acquisition layer reported. Archive
      // payloads cannot be re-verified after extraction; their reported
      // download digest is the bound the acquisition measured while the
      // bytes streamed.
      final expectedDigest = expectedArtifactSha256;
      final stagedName = staged.payloadFileName;
      if (expectedDigest != null && stagedName != null) {
        final stagedDigest = staged.content.files[stagedName]?.sha256;
        if (stagedDigest != expectedDigest) {
          throw MambaException(
            'The artifact payload does not match its expected SHA-256.',
            exitCode: 3,
          );
        }
      }
      if (context.dryRun) {
        return RemoteImportReview(
          profile: profile,
          persisted: false,
          content: staged.content,
          downloadedBytes: downloadedBytes,
          provenance: workspace.provenance,
          sourceEvidence: sourceEvidence,
        );
      }
      final publication = await _snapshots.publish(
        context,
        source: sourceEvidence,
        content: staged.content,
        payloadDirectory: staged.payloadDirectory,
        payloadFilePath: staged.payloadFilePath,
        payloadFileName: staged.payloadFileName,
      );
      return RemoteImportReview(
        profile: profile,
        persisted: true,
        content: publication.document.content,
        downloadedBytes: downloadedBytes,
        provenance: workspace.provenance,
        sourceEvidence: sourceEvidence,
        snapshotId: publication.snapshotId,
        document: publication.document,
        directory: publication.directory,
        payloadDirectory: publication.payloadDirectory,
      );
    } finally {
      try {
        await workspace.close();
      } on Exception {
        // The temporary workspace is best-effort cleanup; a retained
        // staging directory never leaks into the snapshot store.
      }
    }
  }

  // ---------------------------------------------------------------------
  // Payload staging and inventory
  // ---------------------------------------------------------------------

  /// The normalized payload form handed to the snapshot store.
  ({
    RemoteStagedContent content,
    String? payloadDirectory,
    String? payloadFilePath,
    String? payloadFileName,
  })
  _stagePayload(AcquisitionWorkspace workspace) {
    if (workspace.selectedFile != null) {
      // A direct-file artifact stages under the provider-visible file
      // name the acquisition layer used for the download; the name must
      // be a single safe staged path.
      final name = _fileSystem.path.basename(workspace.selectedFile!);
      if (!_isSafeStagedName(name)) {
        throw MambaException(
          'The artifact file name is not a usable staged path.',
          exitCode: 4,
        );
      }
      final length = _fileSystem.file(workspace.selectedFile!).lengthSync();
      if (length > remoteMaxStagedFileBytes) {
        throw MambaException(
          'The artifact file exceeds the staged-file budget.',
          exitCode: 3,
        );
      }
      final bytes = _fileSystem.file(workspace.selectedFile!).readAsBytesSync();
      return (
        content: RemoteStagedContent(
          files: <String, RemoteStagedFileDigest>{
            name: RemoteStagedFileDigest(
              sha256: sha256.convert(bytes).toString(),
              byteLength: bytes.length,
            ),
          },
          directories: const <String>[],
          totalBytes: bytes.length,
        ),
        payloadDirectory: null,
        payloadFilePath: workspace.selectedFile,
        payloadFileName: name,
      );
    }
    return (
      content: _inventoryTree(workspace.selectedRoot),
      payloadDirectory: workspace.selectedRoot,
      payloadFilePath: null,
      payloadFileName: null,
    );
  }

  /// Inventories one materialized tree against the remote contract
  /// budgets: entry count, depth, per-file and aggregate bytes, and safe
  /// entry types only.
  RemoteStagedContent _inventoryTree(String root) {
    final files = <String, RemoteStagedFileDigest>{};
    final directories = <String>[];
    var totalBytes = 0;
    var entries = 0;

    void visit(String directory, String relative, int depth) {
      for (final entity in _fileSystem.directory(directory).listSync(
        followLinks: false,
      )) {
        final name = _fileSystem.path.basename(entity.path);
        final child = relative.isEmpty ? name : '$relative/$name';
        final childDepth = depth + 1;
        if (childDepth > remoteMaxDepth) {
          throw MambaException(
            'The remote payload exceeds its depth budget.',
            exitCode: 3,
          );
        }
        entries++;
        if (entries > remoteMaxEntries) {
          throw MambaException(
            'The remote payload exceeds its entry budget.',
            exitCode: 3,
          );
        }
        final type = _fileSystem.typeSync(entity.path, followLinks: false);
        if (type == FileSystemEntityType.directory) {
          directories.add(child);
          visit(entity.path, child, childDepth);
        } else if (type == FileSystemEntityType.file) {
          final file = _fileSystem.file(entity.path);
          final length = file.lengthSync();
          if (length > remoteMaxStagedFileBytes) {
            throw MambaException(
              'A remote payload file exceeds the staged-file budget.',
              exitCode: 3,
            );
          }
          final bytes = file.readAsBytesSync();
          if (bytes.length > remoteMaxStagedFileBytes) {
            throw MambaException(
              'A remote payload file exceeds the staged-file budget.',
              exitCode: 3,
            );
          }
          totalBytes += bytes.length;
          if (totalBytes > remoteMaxMaterializedBytes) {
            throw MambaException(
              'The remote payload exceeds its materialized-bytes budget.',
              exitCode: 3,
            );
          }
          files[child] = RemoteStagedFileDigest(
            sha256: sha256.convert(bytes).toString(),
            byteLength: bytes.length,
          );
        } else {
          throw MambaException(
            'The remote payload contains an unsupported entry: $child',
            exitCode: 3,
          );
        }
      }
    }

    visit(root, '', 0);
    directories.sort();
    final sortedFiles = <String, RemoteStagedFileDigest>{
      for (final key in files.keys.toList()..sort()) key: files[key]!,
    };
    return RemoteStagedContent(
      files: Map<String, RemoteStagedFileDigest>.unmodifiable(sortedFiles),
      directories: List<String>.unmodifiable(directories),
      totalBytes: totalBytes,
    );
  }

  // ---------------------------------------------------------------------
  // Evidence and hints
  // ---------------------------------------------------------------------

  Map<String, Object?> _repositoryEvidence(
    RemoteProviderProfile profile,
    RemoteRepositorySource source,
    ResolvedRemoteRepository resolved,
  ) => <String, Object?>{
    'provider': profile.provider.name,
    'profile': profile.id,
    'deployment': profile.deployment.name,
    if (profile.deployment.version != null)
      'deploymentVersion': profile.deployment.version,
    'repository': <String, Object?>{
      'id': resolved.repositoryId,
      'path': resolved.repositoryPath,
    },
    'selector': source.selector.toEvidenceJson(),
    'resolvedCommit': resolved.resolvedCommit,
  };

  Map<String, Object?> _artifactEvidence(
    RemoteProviderProfile profile,
    RemoteArtifactSource source,
    ResolvedRemoteArtifact resolved,
  ) => <String, Object?>{
    'provider': profile.provider.name,
    'profile': profile.id,
    'deployment': profile.deployment.name,
    if (profile.deployment.version != null)
      'deploymentVersion': profile.deployment.version,
    'repository': <String, Object?>{
      'id': source.repository,
      'path': source.repository,
    },
    'selector': source.artifact.toEvidenceJson(),
    'artifact': resolved.evidence,
  };

  /// The archive hint for one artifact payload, derived from the
  /// operator-visible file name. A payload that does not look like an
  /// archive is auto-detected from the resolved download path.
  bool? _archiveHint(RemoteArtifactSelector selector) {
    final name = switch (selector) {
      RemoteGithubReleaseAssetSelector(:final assetName) => assetName,
      RemoteGitlabPackageFileSelector(:final fileName) => fileName,
      RemoteGitlabReleaseLinkSelector() => null,
      RemoteBitbucketDownloadSelector(:final fileName) => fileName,
    };
    if (name == null) return null;
    final lower = name.toLowerCase();
    final archive =
        lower.endsWith('.zip') ||
        lower.endsWith('.tar') ||
        lower.endsWith('.tar.gz') ||
        lower.endsWith('.tgz');
    return archive ? true : null;
  }

  bool _isSafeStagedName(String name) {
    if (name.isEmpty || name.contains('/') || name.contains('\\')) return false;
    if (name == '.' || name == '..') return false;
    return !_fileSystem.path
        .split(name)
        .any((part) => part.isEmpty || part == '.' || part == '..');
  }
}
