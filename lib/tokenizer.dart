/// Pure tokenizer library for instruction-resource visualization.
///
/// This library is intentionally free of application, filesystem, harness,
/// or UI dependencies so it can be extracted into its own package. It
/// provides the tokenizer adapter contract, built-in profiles, and the
/// byte-level BPE implementation used by the registry.
library;

export 'tokenizer/byte_level_bpe.dart';
export 'tokenizer/tokenizer.dart';
