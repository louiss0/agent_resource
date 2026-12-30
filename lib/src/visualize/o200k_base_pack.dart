import 'o200k_base_vocab.dart';
import 'tokenizer.dart';

/// Profile metadata for OpenAI's exact local `o200k_base` encoding.
///
/// Provenance / license: exported from OpenAI's MIT-licensed `tiktoken`
/// distribution (`o200k_base`, 199,998 mergeable tokens).
const o200kBaseProfile = TokenizerProfile(
  id: 'openai:o200k_base',
  displayName: 'OpenAI o200k_base',
  basis: TokenizerBasis.exactLocal,
  capabilities: TokenizerCapabilities.fullExact(),
);

/// ECMAScript-compatible equivalent of tiktoken's `o200k_base` pre-split regex.
const String o200kBasePattern =
    r"[^\r\n\p{L}\p{N}]?[\p{Lu}\p{Lt}\p{Lm}\p{Lo}\p{M}]*[\p{Ll}\p{Lm}\p{Lo}\p{M}]+(?:'[sStTmMdD]|'[rR][eE]|'[vV][eE]|'[lL]{2})?"
    r"|[^\r\n\p{L}\p{N}]?[\p{Lu}\p{Lt}\p{Lm}\p{Lo}\p{M}]+[\p{Ll}\p{Lm}\p{Lo}\p{M}]*(?:'[sStTmMdD]|'[rR][eE]|'[vV][eE]|'[lL]{2})?"
    r'|\p{N}{1,3}'
    r'| ?[^\s\p{L}\p{N}]+[\r\n/]*'
    r'|\s*[\r\n]+'
    r'|\s+(?!\S)'
    r'|\s+';

/// Data pack for `openai:o200k_base`.
const o200kBasePack = TokenizerPack(
  profile: o200kBaseProfile,
  pattern: o200kBasePattern,
  vocabGzipBase64: o200kBaseVocabGzipBase64,
  vocabCount: o200kBaseVocabCount,
  specialTokens: o200kBaseSpecialTokens,
);
