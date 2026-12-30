import 'byte_level_bpe.dart';
import 'cl100k_base_pack.dart';
import 'mistral_tekken_pack.dart';
import 'o200k_base_pack.dart';

/// Provenance basis for a tokenizer profile's counts and spans (ADR-0008).
enum TokenizerBasis {
  exactLocal('exact local');

  const TokenizerBasis(this.wireName);

  /// Stable human- and machine-readable basis label.
  final String wireName;
}

/// Explicit per-profile capability declaration (ADR-0008).
final class TokenizerCapabilities {
  const TokenizerCapabilities({
    required this.count,
    required this.ids,
    required this.boundaries,
    required this.offsets,
  });

  /// Full local exact byte-level BPE capabilities.
  const TokenizerCapabilities.fullExact()
    : count = true,
      ids = true,
      boundaries = true,
      offsets = true;

  final bool count;
  final bool ids;
  final bool boundaries;
  final bool offsets;

  Map<String, bool> toJson() => <String, bool>{
    'count': count,
    'ids': ids,
    'boundaries': boundaries,
    'offsets': offsets,
  };
}

/// Descriptor for one registered tokenizer profile.
final class TokenizerProfile {
  const TokenizerProfile({
    required this.id,
    required this.displayName,
    required this.basis,
    required this.capabilities,
  });

  final String id;
  final String displayName;
  final TokenizerBasis basis;
  final TokenizerCapabilities capabilities;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'displayName': displayName,
    'basis': basis.wireName,
    'capabilities': capabilities.toJson(),
  };
}

/// One tokenized span with UTF-8 file-relative byte offsets `[startByte, endByte)`.
final class TokenSpan {
  const TokenSpan({
    required this.id,
    required this.startByte,
    required this.endByte,
  });

  final int id;
  final int startByte;
  final int endByte;

  Map<String, int> toJson() => <String, int>{
    'id': id,
    'startByte': startByte,
    'endByte': endByte,
  };
}

/// Adapter interface implemented by every tokenizer backend.
abstract interface class TokenizerAdapter {
  TokenizerProfile get profile;

  List<TokenSpan> encode(String text);
}

/// Reusable data pack for tiktoken-family byte-level BPE encodings.
final class TokenizerPack {
  const TokenizerPack({
    required this.profile,
    required this.pattern,
    required this.vocabGzipBase64,
    required this.vocabCount,
    this.tokenIdOffset = 0,
    this.specialTokens = const <String, int>{},
  });

  final TokenizerProfile profile;
  final String pattern;
  final String vocabGzipBase64;
  final int vocabCount;

  /// Offset added to each mergeable rank when emitting public token IDs.
  ///
  /// Vanilla tiktoken encodings use `0`; Mistral Tekken reserves IDs
  /// `0..999` for special tokens so `tokenIdOffset` is `1000`.
  final int tokenIdOffset;
  final Map<String, int> specialTokens;
}

/// Raised when a requested tokenizer profile has no exact supported adapter.
final class UnsupportedTokenizerException implements Exception {
  const UnsupportedTokenizerException({
    required this.requestedProfile,
    required this.message,
  });

  final String requestedProfile;
  final String message;

  @override
  String toString() => message;
}

/// Registry mapping canonical profile ids to exact [TokenizerAdapter]s.
final class TokenizerRegistry {
  TokenizerRegistry(Iterable<TokenizerAdapter> adapters)
    : _adapters = <String, TokenizerAdapter>{
        for (final adapter in adapters) adapter.profile.id: adapter,
      };

  /// Default registry with the built-in exact local profiles.
  factory TokenizerRegistry.defaultRegistry() =>
      TokenizerRegistry(<TokenizerAdapter>[
        ByteLevelBpeTokenizer(cl100kBasePack),
        ByteLevelBpeTokenizer(o200kBasePack),
        ByteLevelBpeTokenizer(mistralTekkenPack),
      ]);

  static const defaultProfileId = 'openai:cl100k_base';

  final Map<String, TokenizerAdapter> _adapters;

  /// Registered profile metadata in registration order.
  List<TokenizerProfile> get profiles => _adapters.values
      .map((adapter) => adapter.profile)
      .toList(growable: false);

  /// Resolves [profileId] to an exact adapter, or throws
  /// [UnsupportedTokenizerException] with a plain explanation.
  TokenizerAdapter resolve(String profileId) {
    final normalized = profileId.trim();
    final adapter = _adapters[normalized];
    if (adapter != null) return adapter;

    final supported = _adapters.keys.join(', ');
    final lower = normalized.toLowerCase();
    if (lower.contains('claude') || lower.contains('anthropic')) {
      throw UnsupportedTokenizerException(
        requestedProfile: profileId,
        message:
            'Tokenizer profile "$profileId" is not supported: '
            "Claude's tokenizer is unpublished, so exact local tokenization "
            'is impossible. Supported exact profiles: $supported.',
      );
    }
    if (lower.contains('gemini') ||
        lower.contains('gemma') ||
        lower.contains('google')) {
      throw UnsupportedTokenizerException(
        requestedProfile: profileId,
        message:
            'Tokenizer profile "$profileId" is not supported: '
            'Gemini/Gemma (SentencePiece) is out of scope for exact local '
            'byte-level BPE. Supported exact profiles: $supported.',
      );
    }
    if (lower.contains('qwen') ||
        lower.contains('deepseek') ||
        lower.contains('glm') ||
        lower.contains('kimi')) {
      throw UnsupportedTokenizerException(
        requestedProfile: profileId,
        message:
            'Tokenizer profile "$profileId" is not yet shipped: exact local '
            'support requires embedding its lab-published vocabulary and '
            'passing golden validation against its reference tokenizer '
            'pipeline (deferred per exact-or-absent policy). '
            'Supported exact profiles: $supported.',
      );
    }
    throw UnsupportedTokenizerException(
      requestedProfile: profileId,
      message:
          'Tokenizer profile "$profileId" is not supported. '
          'Supported exact profiles: $supported.',
    );
  }
}
