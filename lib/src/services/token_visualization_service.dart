import 'dart:convert';

import 'package:file/file.dart';
import 'package:file/local.dart';

import '../visualize/tokenizer.dart';

/// Input contract for [TokenVisualizationService.visualize].
final class TokenVisualizationRequest {
  const TokenVisualizationRequest({
    required this.path,
    this.tokenizerProfile,
  });

  final String path;
  final String? tokenizerProfile;
}

/// Raised when a document cannot be read or decoded as valid UTF-8.
final class TokenVisualizationException implements Exception {
  const TokenVisualizationException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Stable report returned by [TokenVisualizationService.visualize].
final class TokenVisualizationReport {
  const TokenVisualizationReport({
    required this.path,
    required this.profile,
    required this.charCount,
    required this.byteCount,
    required this.lineCount,
    required this.tokens,
  });

  final String path;
  final TokenizerProfile profile;
  final int charCount;
  final int byteCount;
  final int lineCount;
  final List<TokenSpan> tokens;

  int get tokenCount => tokens.length;

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': 1,
    'command': 'visualize tokens',
    'path': path,
    'tokenizer': profile.toJson(),
    'counts': <String, int>{
      'tokens': tokenCount,
      'chars': charCount,
      'bytes': byteCount,
      'lines': lineCount,
    },
    'tokens': tokens.map((t) => t.toJson()).toList(growable: false),
  };

  String formatText() {
    final buffer = StringBuffer()
      ..writeln('path: $path')
      ..writeln('tokenizer: ${profile.id} (${profile.basis.wireName})')
      ..writeln(
        'counts: $tokenCount tokens, $charCount chars, '
        '$byteCount bytes, $lineCount lines',
      );
    if (tokens.isNotEmpty) {
      buffer.writeln('tokens:');
      for (final token in tokens) {
        buffer.writeln('  ${token.id} [${token.startByte}, ${token.endByte})');
      }
    }
    return buffer.toString().trimRight();
  }
}

/// Deep module coordinating document resolution, tokenizer lookup, and reports.
final class TokenVisualizationService {
  TokenVisualizationService({
    this.fileSystem = const LocalFileSystem(),
    TokenizerRegistry? registry,
  }) : registry = registry ?? TokenizerRegistry.defaultRegistry();

  final FileSystem fileSystem;
  final TokenizerRegistry registry;

  TokenVisualizationReport visualize(TokenVisualizationRequest request) {
    final profileId =
        request.tokenizerProfile ?? TokenizerRegistry.defaultProfileId;
    final adapter = registry.resolve(profileId);

    final path = request.path.trim();
    if (path.isEmpty) {
      throw const TokenVisualizationException('A file path is required.');
    }

    final file = fileSystem.file(path);
    final entityType = fileSystem.typeSync(path, followLinks: true);
    if (entityType == FileSystemEntityType.notFound) {
      throw TokenVisualizationException('File not found: $path');
    }
    if (entityType != FileSystemEntityType.file) {
      throw TokenVisualizationException('Expected a UTF-8 file path: $path');
    }

    final rawBytes = file.readAsBytesSync();
    final String text;
    try {
      text = utf8.decode(rawBytes, allowMalformed: false);
    } on FormatException catch (error) {
      throw TokenVisualizationException(
        'File is not valid UTF-8: $path (${error.message})',
      );
    }

    final spans = adapter.encode(text);
    return TokenVisualizationReport(
      path: path,
      profile: adapter.profile,
      charCount: text.runes.length,
      byteCount: rawBytes.length,
      lineCount: _countLines(text),
      tokens: spans,
    );
  }

  static int _countLines(String text) {
    if (text.isEmpty) return 0;
    var lines = 0;
    var i = 0;
    while (i < text.length) {
      final code = text.codeUnitAt(i);
      if (code == 0x0d) {
        lines++;
        if (i + 1 < text.length && text.codeUnitAt(i + 1) == 0x0a) {
          i += 2;
        } else {
          i++;
        }
      } else if (code == 0x0a) {
        lines++;
        i++;
      } else {
        i++;
      }
    }
    final last = text.codeUnitAt(text.length - 1);
    if (last != 0x0a && last != 0x0d) {
      lines++;
    }
    return lines;
  }
}
