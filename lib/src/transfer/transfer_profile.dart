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
enum TransferResourceKind { skill, prompt, agent, mcp }

/// A versioned harness profile for cross-harness transfer.
///
/// The profile binds one harness identity to its documentation baseline, its
/// supported native Prompt and Skill forms, its target roots, and the
/// evidence basis of the compatibility claim. Profiles target the newest
/// official documentation baseline known to the repository; transfer does
/// not execute harness binaries or accept manual version input.
final class TransferHarnessProfile {
  const TransferHarnessProfile._({
    required this.harness,
    required this.documentationBaseline,
    required this.compatibility,
    required this.skillSupported,
    required this.promptForm,
  });

  /// The harness identity this profile describes.
  final HarnessId harness;

  /// The identified documentation baseline the profile follows, for example
  /// `claude-code-skills@2026-12`.
  final String documentationBaseline;

  /// The evidence basis of the compatibility claim.
  final TransferCompatibility compatibility;

  /// Whether the harness accepts a native Skill destination.
  final bool skillSupported;

  /// The documented native Prompt form, or [TransferPromptForm.unsupported].
  final TransferPromptForm promptForm;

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
      skillSupported: baseline.$3,
      promptForm: baseline.$4,
    );
  }

  /// The availability of [kind] for this latest-documentation profile.
  ///
  /// Transfer profiles target the newest official documentation baseline
  /// known to the repository. They do not accept harness versions and never
  /// claim runtime verification.
  TransferKindAvailability availabilityOf(TransferResourceKind kind) {
    switch (kind) {
      case TransferResourceKind.skill:
        return TransferKindAvailability(
          kind: kind,
          available: skillSupported,
          reason: skillSupported
              ? null
              : '${harness.wireName} does not support native Skill destinations',
        );
      case TransferResourceKind.prompt:
        return TransferKindAvailability(
          kind: kind,
          available: promptForm != TransferPromptForm.unsupported,
          reason: promptForm == TransferPromptForm.unsupported
              ? 'The harness declares no supported Prompt form'
              : null,
        );
      case TransferResourceKind.agent:
        return TransferKindAvailability(kind: kind, available: true);
      case TransferResourceKind.mcp:
        return TransferKindAvailability(kind: kind, available: true);
    }
  }

  /// Whether [kind] may be a transfer destination at [version].
  bool supports(TransferResourceKind kind) => availabilityOf(kind).available;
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
/// baselines: Claude, Codex, and Antigravity declare manual-only
/// Skill-shaped Prompt controls; Pi declares native prompt templates.
/// Antigravity's Prompt representation relies on the documented
/// `disable-model-invocation` plugin control even though its main Skills page
/// currently omits the field; support is documentation-targeted, not
/// runtime-verified.
const Map<HarnessId, (String, TransferCompatibility, bool, TransferPromptForm)>
_baselines =
    <HarnessId, (String, TransferCompatibility, bool, TransferPromptForm)>{
      HarnessId.claude: (
        'claude-code-skills-and-commands@2026-12',
        TransferCompatibility.documentationTargeted,
        true,
        TransferPromptForm.skillBacked,
      ),
      HarnessId.codex: (
        'codex-skills-and-prompts@2026-12',
        TransferCompatibility.documentationTargeted,
        true,
        TransferPromptForm.skillBacked,
      ),
      HarnessId.pi: (
        'pi-agent-skills-and-prompts@2026-12',
        TransferCompatibility.documentationTargeted,
        true,
        TransferPromptForm.template,
      ),
      HarnessId.antigravity: (
        'antigravity-skills-and-plugins@2026-12',
        TransferCompatibility.documentationTargeted,
        true,
        TransferPromptForm.skillBacked,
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
