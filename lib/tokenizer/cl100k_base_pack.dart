import 'cl100k_base_vocab.dart';
import 'tokenizer.dart';

/// Profile metadata for OpenAI's exact local `cl100k_base` encoding.
const cl100kBaseProfile = TokenizerProfile(
  id: 'openai:cl100k_base',
  displayName: 'OpenAI cl100k_base',
  basis: TokenizerBasis.exactLocal,
  capabilities: TokenizerCapabilities.fullExact(),
);

/// ECMAScript-compatible equivalent of tiktoken's `cl100k_base` pre-split regex.
///
/// Original tiktoken pattern:
/// `'(?i:[sdmt]|ll|ve|re)|[^\r\n\p{L}\p{N}]?+\p{L}++|\p{N}{1,3}+| ?[^\s\p{L}\p{N}]++[\r\n]*+|\s++$|\s*[\r\n]|\s+(?!\S)|\s`
const String cl100kBasePattern =
    r"'(?:[sSdDmMtT]|[lL]{2}|[vV][eE]|[rR][eE])"
    r'|[^\r\n\p{L}\p{N}]?\p{L}+'
    r'|\p{N}{1,3}'
    r'| ?[^\s\p{L}\p{N}]+[\r\n]*'
    r'|\s+$'
    r'|\s*[\r\n]'
    r'|\s+(?!\S)'
    r'|\s';

/// Data pack for `openai:cl100k_base`.
const cl100kBasePack = TokenizerPack(
  profile: cl100kBaseProfile,
  pattern: cl100kBasePattern,
  vocabGzipBase64: cl100kBaseVocabGzipBase64,
  vocabCount: cl100kBaseVocabCount,
  specialTokens: cl100kBaseSpecialTokens,
);
