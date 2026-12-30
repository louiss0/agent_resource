import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

import 'tokenizer.dart';

/// Pure-Dart byte-level BPE tokenizer engine shared by tiktoken-family packs.
///
/// Decodes its embedded gzipped vocabulary lazily on first use, splits input
/// using the pack's Unicode regex without normalizing line endings, and emits
/// [TokenSpan]s with exact UTF-8 file-relative byte offsets.
final class ByteLevelBpeTokenizer implements TokenizerAdapter {
  ByteLevelBpeTokenizer(this.pack)
    : _pattern = RegExp(pack.pattern, unicode: true);

  final TokenizerPack pack;
  final RegExp _pattern;
  Map<_ByteKey, int>? _ranks;

  @override
  TokenizerProfile get profile => pack.profile;

  Map<_ByteKey, int> _ensureRanks() {
    final cached = _ranks;
    if (cached != null) return cached;

    final compressed = base64Decode(pack.vocabGzipBase64);
    final raw = Uint8List.fromList(gzip.decode(compressed));
    final ranks = <_ByteKey, int>{};
    var offset = 0;
    var rank = 0;
    while (offset < raw.length) {
      final length = raw[offset++];
      final tokenBytes = Uint8List.sublistView(raw, offset, offset + length);
      offset += length;
      ranks[_ByteKey(tokenBytes)] = rank++;
    }
    if (rank != pack.vocabCount) {
      throw StateError(
        'Vocabulary count mismatch for ${pack.profile.id}: '
        'expected ${pack.vocabCount}, decoded $rank.',
      );
    }
    return _ranks = ranks;
  }

  @override
  List<TokenSpan> encode(String text) {
    if (text.isEmpty) return const <TokenSpan>[];
    final ranks = _ensureRanks();
    final spans = <TokenSpan>[];
    var byteCursor = 0;

    for (final match in _pattern.allMatches(text)) {
      final piece = match.group(0)!;
      final bytes = Uint8List.fromList(utf8.encode(piece));
      final direct = ranks[_ByteKey(bytes)];
      if (direct != null) {
        final end = byteCursor + bytes.length;
        spans.add(
          TokenSpan(
            id: direct + pack.tokenIdOffset,
            startByte: byteCursor,
            endByte: end,
          ),
        );
        byteCursor = end;
        continue;
      }
      _bytePairMerge(bytes, ranks, byteCursor, pack.tokenIdOffset, spans);
      byteCursor += bytes.length;
    }

    return spans;
  }

  static const int _maxRank = 0x7fffffff;

  static void _bytePairMerge(
    Uint8List piece,
    Map<_ByteKey, int> ranks,
    int baseByteOffset,
    int tokenIdOffset,
    List<TokenSpan> out,
  ) {
    if (piece.length == 1) {
      final id = ranks[_ByteKey(piece)];
      if (id == null) {
        throw StateError('Missing single-byte token for byte ${piece[0]}.');
      }
      out.add(
        TokenSpan(
          id: id + tokenIdOffset,
          startByte: baseByteOffset,
          endByte: baseByteOffset + 1,
        ),
      );
      return;
    }

    // Track segment boundaries and the merge rank of each adjacent pair.
    final starts = List<int>.generate(piece.length + 1, (i) => i);
    final pairRanks = List<int>.filled(
      piece.length - 1,
      _maxRank,
      growable: true,
    );

    int pairRankAt(int i) {
      if (i < 0 || i + 2 >= starts.length) return _maxRank;
      final view = Uint8List.sublistView(piece, starts[i], starts[i + 2]);
      return ranks[_ByteKey(view)] ?? _maxRank;
    }

    var minRank = _maxRank;
    var minIndex = -1;
    for (var i = 0; i < pairRanks.length; i++) {
      final rank = pairRankAt(i);
      pairRanks[i] = rank;
      if (rank < minRank) {
        minRank = rank;
        minIndex = i;
      }
    }

    while (minRank != _maxRank && minIndex >= 0) {
      // Merge segment minIndex and minIndex + 1 by dropping boundary minIndex + 1.
      starts.removeAt(minIndex + 1);
      pairRanks.removeAt(minIndex);

      if (minIndex > 0) {
        pairRanks[minIndex - 1] = pairRankAt(minIndex - 1);
      }
      if (minIndex < pairRanks.length) {
        pairRanks[minIndex] = pairRankAt(minIndex);
      }

      minRank = _maxRank;
      minIndex = -1;
      for (var i = 0; i < pairRanks.length; i++) {
        final rank = pairRanks[i];
        if (rank < minRank) {
          minRank = rank;
          minIndex = i;
        }
      }
    }

    for (var i = 0; i < starts.length - 1; i++) {
      final start = starts[i];
      final end = starts[i + 1];
      final segment = Uint8List.sublistView(piece, start, end);
      final id = ranks[_ByteKey(segment)];
      if (id == null) {
        throw StateError('Missing BPE token for byte range [$start, $end).');
      }
      out.add(
        TokenSpan(
          id: id + tokenIdOffset,
          startByte: baseByteOffset + start,
          endByte: baseByteOffset + end,
        ),
      );
    }
  }
}

final class _ByteKey {
  _ByteKey(this.bytes) : _hash = _fnv1a(bytes);

  final Uint8List bytes;
  final int _hash;

  static int _fnv1a(Uint8List bytes) {
    var hash = 0x811c9dc5;
    for (var i = 0; i < bytes.length; i++) {
      hash ^= bytes[i];
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash;
  }

  @override
  int get hashCode => _hash;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! _ByteKey) return false;
    final a = bytes;
    final b = other.bytes;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
