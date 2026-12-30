import 'mistral_tekken_vocab.dart';
import 'tokenizer.dart';

/// Profile metadata for Mistral's exact local `tekken` (v3, 240911) encoding.
///
/// Provenance / license: exported from Mistral AI's Apache 2.0-licensed
/// `mistral-common` package (`tekken_240911.json`, 130,072 mergeable tokens,
/// 1,000 reserved special tokens so mergeable rank `r` maps to ID `r + 1000`).
const mistralTekkenProfile = TokenizerProfile(
  id: 'mistral:tekken',
  displayName: 'Mistral Tekken',
  basis: TokenizerBasis.exactLocal,
  capabilities: TokenizerCapabilities.fullExact(),
);

/// ECMAScript-compatible `tekken_240911.json` pre-split regex.
const String mistralTekkenPattern =
    r'[^\r\n\p{L}\p{N}]?[\p{Lu}\p{Lt}\p{Lm}\p{Lo}\p{M}]*[\p{Ll}\p{Lm}\p{Lo}\p{M}]+'
    r'|[^\r\n\p{L}\p{N}]?[\p{Lu}\p{Lt}\p{Lm}\p{Lo}\p{M}]+[\p{Ll}\p{Lm}\p{Lo}\p{M}]*'
    r'|\p{N}'
    r'| ?[^\s\p{L}\p{N}]+[\r\n/]*'
    r'|\s*[\r\n]+'
    r'|\s+(?!\S)'
    r'|\s+';

/// Data pack for `mistral:tekken`.
///
/// Deviation from vanilla tiktoken: Tekken reserves token IDs `0..999` for
/// special tokens, so [tokenIdOffset] is `1000`.
const mistralTekkenPack = TokenizerPack(
  profile: mistralTekkenProfile,
  pattern: mistralTekkenPattern,
  vocabGzipBase64: mistralTekkenVocabGzipBase64,
  vocabCount: mistralTekkenVocabCount,
  tokenIdOffset: 1000,
);
