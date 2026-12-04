import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'plugin_package_emitter.dart';
import 'plugin_target.dart';
import 'remote_snapshot_document.dart';

/// The redaction marker shown in place of credential-bearing values.
const pluginContentRedaction = '<redacted>';

/// One content observation of a planned package file: its package-relative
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

  /// The JSON observation shape carried by plan data.
  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'byteLength': byteLength,
    'sha256': sha256,
  };
}

/// One remote snapshot observation of a planned package: the snapshot
/// identity, the digest of its reviewed manifest, and the pinned source
/// evidence the manifest carries.
///
/// The observation is value-free: the manifest digest binds the exact
/// staged bytes and the pinned provider evidence, and the source block
/// never carries credential values, environment values, download locators
/// or signed URLs. Apply consumes remote content only from this reviewed
/// snapshot, so the observation — not a re-fetch — is what the plan
/// identity binds.
final class PluginScaffoldRemoteObservation {
  const PluginScaffoldRemoteObservation({
    required this.snapshotId,
    required this.digest,
    required this.source,
  });

  /// The snapshot identity (`prs_<32 hex>`).
  final String snapshotId;

  /// The SHA-256 digest of the reviewed snapshot manifest.
  final String digest;

  /// The pinned source evidence of the snapshot manifest: provider,
  /// profile, deployment, repository, selector and the resolved commit or
  /// artifact identity.
  final Map<String, Object?> source;

  /// The JSON observation shape carried by plan data.
  Map<String, Object?> toJson() => <String, Object?>{
    'snapshotId': snapshotId,
    'digest': digest,
    'source': source,
  };
}

/// The read-only plan of one `plugin scaffold` invocation.
///
/// The plan carries the exact destination, the selected target, the emitted
/// package tree as private in-memory bytes, and the content identity of every
/// file. [planId] is a stable digest recomputed from the destination, the
/// target, the planned bytes and every observation of the reviewed inputs —
/// local file digests, the import report and the remote snapshot manifests.
/// The same inputs always produce the same identity, so a later
/// `--apply --plan-id` invocation can detect drift by recomputing rather
/// than consulting a plan store. Nothing in the plan is ever written to the
/// filesystem.
final class PluginScaffoldPlan {
  PluginScaffoldPlan._({
    required this.planId,
    required this.destination,
    required this.target,
    required this.package,
    required this.files,
    this.imports,
    this.remote = const <PluginScaffoldRemoteObservation>[],
  });

  /// Builds the plan for [package] published at [destination] for [target].
  ///
  /// [imports] is the value-free import observation of the run — admitted
  /// sources, selection identities, field accounts, approvals, refusals and
  /// exact local file digests. [remoteSnapshots] are the reviewed remote
  /// snapshot manifests the run consumed; each contributes its snapshot
  /// identity, manifest digest and pinned source evidence. Both fold into
  /// the plan identity so a later `--apply --plan-id` detects any drift in
  /// the reviewed inputs.
  factory PluginScaffoldPlan.build({
    required String destination,
    required PluginTarget target,
    required PluginEmittedPackage package,
    Map<String, Object?>? imports,
    List<RemoteSnapshotDocument> remoteSnapshots =
        const <RemoteSnapshotDocument>[],
  }) {
    final files = <PluginScaffoldFileObservation>[
      for (final file in package.files)
        PluginScaffoldFileObservation(
          path: file.path,
          byteLength: file.bytes.length,
          sha256: sha256.convert(file.bytes).toString(),
        ),
    ];
    final remote = <PluginScaffoldRemoteObservation>[
      for (final snapshot in remoteSnapshots)
        PluginScaffoldRemoteObservation(
          snapshotId: snapshot.snapshotId,
          digest: snapshot.digest,
          source: Map<String, Object?>.unmodifiable(
            Map<String, Object?>.of(snapshot.source),
          ),
        ),
    ];
    final identity = <String, Object?>{
      'destination': destination,
      'target': target.name,
      'files': <Object?>[for (final file in files) file.toJson()],
      'imports': ?imports,
      'remote': <Object?>[for (final entry in remote) entry.toJson()],
    };
    final digest = sha256
        .convert(utf8.encode(jsonEncode(_canonicalJson(identity))))
        .toString();
    return PluginScaffoldPlan._(
      planId: 'plugin-scaffold-$digest',
      destination: destination,
      target: target,
      package: package,
      files: List<PluginScaffoldFileObservation>.unmodifiable(files),
      imports: imports,
      remote: List<PluginScaffoldRemoteObservation>.unmodifiable(remote),
    );
  }

  /// The stable plan identity: `plugin-scaffold-<sha256>`.
  final String planId;

  /// The exact absolute destination directory the package would publish to.
  final String destination;

  /// The target envelope the package was emitted for.
  final PluginTarget target;

  /// The emitted package tree. The bytes exist only in memory; planning never
  /// writes them anywhere.
  final PluginEmittedPackage package;

  /// The content observations of every planned file, sorted by path.
  final List<PluginScaffoldFileObservation> files;

  /// The value-free import observation of the run, or null for a pure
  /// fresh-authoring plan.
  final Map<String, Object?>? imports;

  /// The remote snapshot observations of the run, in admission order. Empty
  /// for a plan with no remote imports.
  final List<PluginScaffoldRemoteObservation> remote;

  /// The proposed file contents for `--show-content` display, keyed by
  /// package-relative path.
  ///
  /// Every file is shown byte-exact except the target's MCP file, whose
  /// `env` and `headers` values are replaced with [pluginContentRedaction]:
  /// environment values and credentials are never disclosed. Non-text bytes
  /// are replaced with a digest reference instead of raw content.
  Map<String, String> get displayContent {
    final mcpFile = PluginTargetDescriptor.of(target).mcpFileName;
    return <String, String>{
      for (final file in package.files)
        file.path: _displayText(file, redactSecrets: file.path == mcpFile),
    };
  }

  static String _displayText(
    PluginPackageFile file, {
    required bool redactSecrets,
  }) {
    final String text;
    try {
      text = utf8.decode(file.bytes);
    } on FormatException {
      return '<binary content: ${file.bytes.length} bytes, sha256: '
          '${sha256.convert(file.bytes)}>';
    }
    if (!redactSecrets) return text;
    try {
      final document = jsonDecode(text);
      if (document is Map) {
        _redactMcpSecrets(document);
        return const JsonEncoder.withIndent('  ').convert(document);
      }
    } on FormatException {
      // A malformed MCP document is shown as emitted; emission already
      // produced it from the authored model, so it is always valid JSON.
    }
    return text;
  }

  /// Replaces every `env` and `headers` value under `mcpServers` with the
  /// redaction marker, preserving the member names.
  static void _redactMcpSecrets(Map<dynamic, dynamic> document) {
    final servers = document['mcpServers'];
    if (servers is! Map) return;
    for (final entry in servers.values) {
      if (entry is! Map) continue;
      for (final key in const <String>['env', 'headers']) {
        final values = entry[key];
        if (values is! Map) continue;
        for (final name in values.keys) {
          values[name] = pluginContentRedaction;
        }
      }
    }
  }
}

/// Recursively key-sorts JSON-compatible values so the plan identity is
/// stable across semantically equivalent map insertion orders.
Object? _canonicalJson(Object? value) {
  if (value is Map) {
    final keys = value.keys.cast<String>().toList()..sort();
    return <String, Object?>{
      for (final key in keys) key: _canonicalJson(value[key]),
    };
  }
  if (value is List) {
    return <Object?>[for (final entry in value) _canonicalJson(entry)];
  }
  return value;
}
