/// Content observations of a scaffolded plugin package.
///
/// The historical import/migration scaffold-plan machinery — stored-plan
/// identity, `--apply --plan-id` reentry, remote snapshot observations and
/// `--show-content` display — is removed by the creation/forms amendment:
/// publication is same-invocation only and content is never displayed. What
/// survives is the value-free file observation the verified no-replace
/// publication boundary consumes.
library;

/// One content observation of a published package file: its package-relative
/// path, exact byte length and SHA-256 digest. The observation never carries
/// file content.
final class PluginScaffoldFileObservation {
  const PluginScaffoldFileObservation({
    required this.path,
    required this.byteLength,
    required this.sha256,
  });

  /// The package-relative path using `/` separators.
  final String path;

  /// The exact file length in bytes.
  final int byteLength;

  /// The lowercase hex SHA-256 digest of the exact file bytes.
  final String sha256;

  /// The JSON observation shape carried by publication verification.
  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'byteLength': byteLength,
    'sha256': sha256,
  };
}
