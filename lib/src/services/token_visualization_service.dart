import 'dart:typed_data';

import 'package:file/file.dart';
import 'package:file/local.dart';

import '../visualize/instruction_document.dart';
import '../visualize/tokenizer.dart';

/// Input contract for [TokenVisualizationService.visualize].
final class TokenVisualizationRequest {
  const TokenVisualizationRequest({
    required this.path,
    this.tokenizerProfile,
    this.resourceKind,
  });

  final String path;
  final String? tokenizerProfile;
  final InstructionResourceKind? resourceKind;
}

/// Raised when a document cannot be resolved or decoded as valid UTF-8.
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
    required this.title,
    required this.resourceKind,
    required this.scope,
    required this.profile,
    required this.charCount,
    required this.byteCount,
    required this.lineCount,
    required this.excludedFrontmatterBytes,
    required this.tokens,
    required this.bodyText,
    required this.bodyBytes,
    this.description,
    this.descriptionChars,
  });

  final String path;
  final String title;
  final InstructionResourceKind resourceKind;
  final String scope;
  final TokenizerProfile profile;
  final int charCount;
  final int byteCount;
  final int lineCount;
  final int excludedFrontmatterBytes;
  final List<TokenSpan> tokens;
  final String bodyText;
  final Uint8List bodyBytes;
  final String? description;
  final int? descriptionChars;

  int get tokenCount => tokens.length;

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': 1,
    'command': 'visualize tokens',
    'path': path,
    'title': title,
    'resourceKind': resourceKind.wireName,
    'scope': scope,
    if (description != null) 'description': description,
    if (descriptionChars != null) 'descriptionChars': descriptionChars,
    'excludedFrontmatterBytes': excludedFrontmatterBytes,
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
      ..writeln('title: $title')
      ..writeln('kind: ${resourceKind.wireName}')
      ..writeln('path: $path')
      ..writeln('scope: $scope')
      ..writeln('tokenizer: ${profile.id} (${profile.basis.wireName})');
    if (descriptionChars != null) {
      buffer.writeln(
        'description: $descriptionChars chars (not tokenized)',
      );
    }
    if (excludedFrontmatterBytes > 0) {
      buffer.writeln(
        'excludedFrontmatterBytes: $excludedFrontmatterBytes',
      );
    }
    buffer.writeln(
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

    final ResolvedInstructionDocument doc;
    try {
      doc = resolveInstructionDocument(
        fileSystem: fileSystem,
        inputPath: request.path,
        explicitKind: request.resourceKind,
      );
    } on InstructionResolutionException catch (error) {
      throw TokenVisualizationException(error.message);
    }

    final spans = adapter.encode(doc.bodyText);
    return TokenVisualizationReport(
      path: doc.resolvedPath,
      title: doc.title,
      resourceKind: doc.kind,
      scope: doc.scope,
      profile: adapter.profile,
      charCount: doc.bodyText.runes.length,
      byteCount: doc.bodyBytes.length,
      lineCount: _countLines(doc.bodyText),
      excludedFrontmatterBytes: doc.excludedFrontmatterBytes,
      tokens: spans,
      bodyText: doc.bodyText,
      bodyBytes: doc.bodyBytes,
      description: doc.description,
      descriptionChars: doc.descriptionChars,
    );
  }

  /// Re-tokenizes an already-resolved report under another exact profile.
  TokenVisualizationReport retokenize(
    TokenVisualizationReport report,
    String profileId,
  ) {
    final adapter = registry.resolve(profileId);
    final spans = adapter.encode(report.bodyText);
    return TokenVisualizationReport(
      path: report.path,
      title: report.title,
      resourceKind: report.resourceKind,
      scope: report.scope,
      profile: adapter.profile,
      charCount: report.charCount,
      byteCount: report.byteCount,
      lineCount: report.lineCount,
      excludedFrontmatterBytes: report.excludedFrontmatterBytes,
      tokens: spans,
      bodyText: report.bodyText,
      bodyBytes: report.bodyBytes,
      description: report.description,
      descriptionChars: report.descriptionChars,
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
