import '../harness/harness_catalog.dart';

/// Whether a harness profile's compatibility claim rests on identified
/// official documentation or on a recorded runtime check.
enum TransferCompatibility {
  /// The form and roots follow an identified documentation baseline without
  /// a recorded harness-runtime check.
  documentationTargeted,

  /// A recorded check on an identified harness release, client, and
  /// operating-system environment supports the claim.
  runtimeVerified,
}

/// The native Prompt form one harness profile declares for transfer
/// destinations.
///
/// The forms are harness-relative and are never treated as one universal
/// Prompt format.
enum TransferPromptForm {
  /// A Skill-shaped directory whose native controls disable automatic model
  /// invocation (Claude, Codex, Antigravity).
  skillBacked,

  /// A harness-native prompt template file (Pi).
  template,

  /// The harness declares no supported Prompt form.
  unsupported,
}

/// The availability of one resource kind for one resolved harness profile.
final class TransferKindAvailability {
  const TransferKindAvailability({
    required this.kind,
    required this.available,
    this.reason,
  });

  final TransferResourceKind kind;
  final bool available;

  /// Why the kind is unavailable; null when [available].
  final String? reason;
}

/// The resource kinds a transfer destination namespace can select.
enum TransferResourceKind { skill, prompt }

/// A versioned harness profile for cross-harness transfer.
///
/// The profile binds one harness identity to its documentation baseline, its
/// supported native Prompt and Skill forms, its target roots, and the
/// evidence basis of the compatibility claim. A harness version that is
/// unknown or outside the documented baseline never receives a fabricated
/// Prompt form: the Prompt kind is unavailable with an explicit reason while
/// the Skill kind remains governed by its own support declaration.
final class TransferHarnessProfile {
  const TransferHarnessProfile._({
    required this.harness,
    required this.documentationBaseline,
    required this.compatibility,
    required this.runtimeVerifiedRelease,
    required this.skillSupported,
    required this.promptForm,
    required this.promptVersionFloor,
  });

  /// The harness identity this profile describes.
  final HarnessId harness;

  /// The identified documentation baseline the profile follows, for example
  /// `claude-code-skills@2026-12`.
  final String documentationBaseline;

  /// The evidence basis of the compatibility claim.
  final TransferCompatibility compatibility;

  /// The identified harness release a runtime-verified claim was recorded
  /// against; null for documentation-targeted profiles.
  final String? runtimeVerifiedRelease;

  /// Whether the harness accepts a native Skill destination.
  final bool skillSupported;

  /// The documented native Prompt form, or [TransferPromptForm.unsupported].
  final TransferPromptForm promptForm;

  /// The minimum documented harness version that supports [promptForm], or
  /// null when the baseline applies to every documented version.
  final String? promptVersionFloor;

  /// Resolves the profile for [harness].
  ///
  /// The harness release is not part of the profile: it is supplied to
  /// [availabilityOf] so one profile can answer for any known version.
  factory TransferHarnessProfile.resolve(HarnessId harness) {
    final baseline = _baselines[harness]!;
    return TransferHarnessProfile._(
      harness: harness,
      documentationBaseline: baseline.$1,
      compatibility: baseline.$2,
      runtimeVerifiedRelease: baseline.$3,
      skillSupported: baseline.$4,
      promptForm: baseline.$5,
      promptVersionFloor: baseline.$6,
    );
  }

  /// The availability of [kind] for this profile at [version].
  TransferKindAvailability availabilityOf(
    TransferResourceKind kind, {
    String? version,
  }) {
    if (kind == TransferResourceKind.skill) {
      return TransferKindAvailability(
        kind: kind,
        available: skillSupported,
        reason: skillSupported
            ? null
            : '${harness.wireName} does not support native Skill destinations',
      );
    }
    if (promptForm == TransferPromptForm.unsupported) {
      return const TransferKindAvailability(
        kind: TransferResourceKind.prompt,
        available: false,
        reason: 'The harness declares no supported Prompt form',
      );
    }
    if (version == null) {
      return TransferKindAvailability(
        kind: kind,
        available: false,
        reason:
            'The ${harness.wireName} release is unknown; a Prompt form is '
            'never fabricated for an unknown version. Supply the harness '
            'version to enable Prompt destinations.',
      );
    }
    if (!RegExp(r'^\d+(?:\.\d+)*$').hasMatch(version)) {
      return TransferKindAvailability(
        kind: kind,
        available: false,
        reason:
            'The ${harness.wireName} release is malformed; Prompt support '
            'requires a dotted numeric version.',
      );
    }
    final floor = promptVersionFloor;
    if (floor != null && compareHarnessVersions(version, floor) < 0) {
      return TransferKindAvailability(
        kind: kind,
        available: false,
        reason:
            '${harness.wireName} $version predates the documented Prompt '
            'baseline $floor ($documentationBaseline).',
      );
    }
    return TransferKindAvailability(kind: kind, available: true);
  }

  /// Whether [kind] may be a transfer destination at [version].
  bool supports(TransferResourceKind kind, {String? version}) =>
      availabilityOf(kind, version: version).available;
}

/// Compares dotted numeric harness versions. A missing or non-numeric
/// component compares as zero; the result is negative, zero, or positive.
int compareHarnessVersions(String left, String right) {
  final a = left.split('.');
  final b = right.split('.');
  final length = a.length > b.length ? a.length : b.length;
  for (var index = 0; index < length; index++) {
    final x = index < a.length ? int.tryParse(a[index]) ?? 0 : 0;
    final y = index < b.length ? int.tryParse(b[index]) ?? 0 : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

/// The registered transfer profiles, one per harness identity.
///
/// Every profile is documentation-targeted: no runtime-verified transfer
/// claim exists yet. Prompt forms follow the current official documentation
/// baselines: Claude and Codex declare manual-only Skill-shaped Prompt
/// controls; Pi declares native prompt templates, while Antigravity exposes no
/// Prompt facet.
const Map<
  HarnessId,
  (String, TransferCompatibility, String?, bool, TransferPromptForm, String?)
>
_baselines =
    <
      HarnessId,
      (
        String,
        TransferCompatibility,
        String?,
        bool,
        TransferPromptForm,
        String?,
      )
    >{
      HarnessId.claude: (
        'claude-code-skills-and-commands@2026-12',
        TransferCompatibility.documentationTargeted,
        null,
        true,
        TransferPromptForm.skillBacked,
        null,
      ),
      HarnessId.codex: (
        'codex-skills-and-prompts@2026-12',
        TransferCompatibility.documentationTargeted,
        null,
        true,
        TransferPromptForm.skillBacked,
        null,
      ),
      HarnessId.pi: (
        'pi-agent-skills-and-prompts@2026-12',
        TransferCompatibility.documentationTargeted,
        null,
        true,
        TransferPromptForm.template,
        null,
      ),
      HarnessId.antigravity: (
        'antigravity-skills@2026-12',
        TransferCompatibility.documentationTargeted,
        null,
        true,
        TransferPromptForm.unsupported,
        null,
      ),
    };

/// Resolves the transfer profile catalog entry for every harness.
final class TransferProfileCatalog {
  const TransferProfileCatalog._();

  /// The profile for [harness].
  static TransferHarnessProfile profileFor(HarnessId harness) =>
      TransferHarnessProfile.resolve(harness);

  /// The wire-name lookup used by literal namespace identities.
  static TransferHarnessProfile profileForWireName(String wireName) =>
      profileFor(HarnessId.fromWire(wireName));
}
