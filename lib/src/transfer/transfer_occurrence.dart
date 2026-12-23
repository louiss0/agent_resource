import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../harness/harness_catalog.dart';
import '../services/lifecycle_state_service.dart';
import 'transfer_profile.dart';

/// The observed placement context of one occurrence.
///
/// Placement is evidence about where the resource was found; it never
/// establishes availability or activation.
enum TransferPlacement { project, user, uninstalled, unknown }

/// How one occurrence is exposed in its native root.
enum TransferLinkKind { none, directorySymlink }

/// One discovered native occurrence view.
///
/// A row is a view, not an identity: the same native path can carry separate
/// Skill and Prompt views for different consuming harnesses. The logical
/// name is a label only; identity is the exact scope, harness, kind, native
/// form, path, and fingerprint.
final class TransferOccurrenceView {
  const TransferOccurrenceView({
    required this.occurrenceId,
    required this.path,
    required this.scope,
    required this.harness,
    required this.kind,
    required this.nativeForm,
    required this.placement,
    required this.fingerprint,
    required this.name,
    this.linkKind = TransferLinkKind.none,
    this.linkTarget,
    this.installationId,
    this.managed = false,
  });

  /// The stable occurrence identifier, a digest of the exact identity tuple.
  final String occurrenceId;

  /// The exact native path of the occurrence.
  final String path;

  /// The installation scope the occurrence was discovered in.
  final LifecycleScope scope;

  /// The consuming harness of this view.
  final HarnessId harness;

  /// The harness-relative resource kind of this view.
  final TransferResourceKind kind;

  /// The native form of the occurrence in this harness's view, for example
  /// `skill`, `skill-backed-prompt`, or `prompt-template`.
  final String nativeForm;

  /// The observed placement context.
  final TransferPlacement placement;

  /// The content fingerprint of the protected source observation.
  final String fingerprint;

  /// The logical resource name. A label only, never an identity.
  final String name;

  /// The link form when the occurrence is a link exposure.
  final TransferLinkKind linkKind;

  /// The recorded link target for link exposures.
  final String? linkTarget;

  /// The matching Agent Resource installation identifier, when one exists.
  final String? installationId;

  /// Whether a matching live Agent Resource record exists. Discovery never
  /// creates ownership; an unmanaged occurrence stays unmanaged.
  final bool managed;

  /// Whether this occurrence is a link exposure rather than ordinary
  /// content.
  bool get isLink => linkKind != TransferLinkKind.none;

  /// The literal `scope/harness/kind` namespace identity of this view.
  String get namespace => transferNamespaceId(scope, harness, kind);

  /// Builds the stable identifier from the exact identity tuple.
  static String identifierFor({
    required LifecycleScope scope,
    required HarnessId harness,
    required TransferResourceKind kind,
    required String nativeForm,
    required String path,
    required String fingerprint,
  }) {
    final digest = sha256
        .convert(
          utf8.encode(
            <Object?>[
              scope.name,
              harness.wireName,
              kind.name,
              nativeForm,
              path,
              fingerprint,
            ].join('\u0000'),
          ),
        )
        .toString();
    return 'occ_$digest';
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'occurrenceId': occurrenceId,
    'namespace': namespace,
    'path': path,
    'scope': scope.name,
    'harness': harness.wireName,
    'kind': kind.name,
    'nativeForm': nativeForm,
    'placement': placement.name,
    'fingerprint': fingerprint,
    'name': name,
    if (isLink) ...<String, Object?>{
      'linkKind': linkKind.name,
      'linkTarget': linkTarget,
    },
    if (installationId != null) 'installationId': installationId,
    'managed': managed,
  };
}

/// The literal `scope/harness/kind` namespace identity.
///
/// Namespace strings are the board's destination vocabulary: user and
/// project scopes are presented with user/global namespaces first, and the
/// kind segment selects the target resource kind.
String transferNamespaceId(
  LifecycleScope scope,
  HarnessId harness,
  TransferResourceKind kind,
) => '${scope.name}/${harness.wireName}/${kind.name}';

/// A parsed literal namespace identity.
final class TransferNamespace {
  const TransferNamespace({
    required this.scope,
    required this.harness,
    required this.kind,
    required this.id,
  });

  final LifecycleScope scope;
  final HarnessId harness;
  final TransferResourceKind kind;

  /// The canonical literal identity.
  final String id;

  /// Parses a literal `scope/harness/kind` namespace, or returns null when
  /// the identity is malformed.
  static TransferNamespace? parse(String raw) {
    final parts = raw.split('/');
    if (parts.length != 3) return null;
    final scope = switch (parts[0]) {
      'user' => LifecycleScope.user,
      'project' => LifecycleScope.project,
      _ => null,
    };
    if (scope == null) return null;
    final HarnessId? harness;
    try {
      harness = HarnessId.fromWire(parts[1]);
    } on Object {
      return null;
    }
    final kind = switch (parts[2]) {
      'skill' => TransferResourceKind.skill,
      'prompt' => TransferResourceKind.prompt,
      'agent' => TransferResourceKind.agent,
      'mcp' => TransferResourceKind.mcp,
      _ => null,
    };
    if (kind == null) return null;
    return TransferNamespace(
      scope: scope,
      harness: harness,
      kind: kind,
      id: transferNamespaceId(scope, harness, kind),
    );
  }

  /// The canonical literal identity of this namespace.
  String get wire => transferNamespaceId(scope, harness, kind);

  @override
  bool operator ==(Object other) =>
      other is TransferNamespace && other.wire == wire;

  @override
  int get hashCode => wire.hashCode;

  @override
  String toString() => wire;
}
