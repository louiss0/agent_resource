/// The named budget and retention constants of the remote-import contract.
///
/// These are the caps the plugin scaffold/validate remote review obeys. They
/// are deliberately separate from the general acquisition limits: the remote
/// contract is stricter on entry count and splits the materialized budget
/// from the downloaded budget. Every cap is a refusal, never a partial
/// result.
library;

/// The whole remote review — provider resolution, payload fetch and
/// inventory — must finish inside this window.
const Duration remoteReviewDeadline = Duration(seconds: 120);

/// The largest single fetched payload or staged file.
const int remoteMaxPayloadBytes = 64 * 1024 * 1024;

/// The largest single file the snapshot may stage.
const int remoteMaxStagedFileBytes = remoteMaxPayloadBytes;

/// The aggregate bytes downloaded across one review: provider metadata plus
/// the selected payload.
const int remoteMaxDownloadedBytes = 256 * 1024 * 1024;

/// The aggregate materialized bytes one reviewed snapshot may retain,
/// counted separately from [remoteMaxDownloadedBytes].
const int remoteMaxMaterializedBytes = 256 * 1024 * 1024;

/// The total directory and file entries one reviewed snapshot may contain.
const int remoteMaxEntries = 10000;

/// The deepest relative path one reviewed snapshot may contain.
const int remoteMaxDepth = 32;

/// The most redirects one payload request may follow.
const int remoteMaxRedirects = 5;

/// The largest provider API response body one metadata exchange may read.
const int remoteMaxProviderResponseBytes = 4 * 1024 * 1024;

/// A reviewed snapshot stays eligible for apply for at most this long.
const Duration remoteSnapshotRetention = Duration(hours: 24);

/// The directory under a state root that holds private remote snapshots.
const String remoteSnapshotDirectoryName = 'plugin-remote-snapshots';

/// The largest snapshot manifest document that is read or written.
const int maxRemoteSnapshotDocumentBytes = 4 * 1024 * 1024;

/// Normalizes an operator- or provider-supplied SHA-256 expectation to the
/// bare lowercase hex form used for comparison, or returns null when the
/// value is not a SHA-256 digest.
///
/// Both the bare 64-hex form and the `sha256:`-prefixed form are accepted;
/// anything else — another algorithm, a truncated digest, or embedded
/// whitespace — is not a SHA-256 expectation.
String? normalizeRemoteSha256(String value) {
  final trimmed = value.trim();
  final hex = trimmed.startsWith('sha256:')
      ? trimmed.substring('sha256:'.length)
      : trimmed;
  if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(hex)) return null;
  return hex.toLowerCase();
}
