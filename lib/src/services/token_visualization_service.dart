import 'dart:convert';
import 'dart:typed_data';

import 'package:file/file.dart';
import 'package:file/local.dart';

import '../agent_inspection.dart';
import '../authoring/native_field_matrix.dart';
import '../harness/harness_catalog.dart';
import '../visualize/instruction_document.dart';
import 'prompt_inspection_service.dart';
import '../../tokenizer.dart';

/// Input contract for [TokenVisualizationService.visualize].
final class TokenVisualizationRequest {
  const TokenVisualizationRequest({
    required this.path,
    required this.command,
    required this.resourceKind,
    this.tokenizerProfile,
    this.showMetadata = false,
    this.harness,
  });

  /// Filesystem path of the resolved resource (file or Skill/Prompt
  /// package directory).
  final String path;

  /// The command lens recorded in the report, for example `skill tokens`.
  final String command;

  /// The resource lens supplied by the parent command group.
  final InstructionResourceKind resourceKind;

  final String? tokenizerProfile;

  /// Whether complete parsed metadata and unknown-field warnings are
  /// disclosed. Ignored for Context resources, which have no metadata.
  final bool showMetadata;

  /// Optional harness lens narrowing known-field judgments and, for Agent
  /// reports, nothing else. `null` means the supported-harness union.
  final HarnessId? harness;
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
    required this.command,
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
    this.metadata,
    this.unknownMetadata,
    this.tools,
  });

  /// The command lens that produced the report (`skill tokens`, and so on).
  final String command;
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

  /// Complete parsed metadata; present only when `--show-metadata` applied.
  final Map<String, Object?>? metadata;

  /// Deterministic sorted unknown metadata field names; present only with
  /// [metadata].
  final List<String>? unknownMetadata;

  /// Normalized declared Agent tool presentation; Agent reports only.
  final Map<String, Object?>? tools;

  int get tokenCount => tokens.length;

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': 2,
    'command': command,
    'path': path,
    'title': title,
    'resourceKind': resourceKind.wireName,
    'scope': scope,
    if (metadata != null) 'metadata': metadata,
    if (unknownMetadata != null) 'unknownMetadata': unknownMetadata,
    if (tools != null) 'tools': tools,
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
      ..writeln('command: $command')
      ..writeln('title: $title')
      ..writeln('kind: ${resourceKind.wireName}')
      ..writeln('path: $path')
      ..writeln('scope: $scope')
      ..writeln('tokenizer: ${profile.id} (${profile.basis.wireName})');
    final metadata = this.metadata;
    if (metadata != null) {
      buffer.writeln('metadata:');
      if (metadata.isEmpty) {
        buffer.writeln('  (empty)');
      } else {
        for (final entry in metadata.entries) {
          buffer.writeln('  ${entry.key}: ${jsonEncode(entry.value)}');
        }
      }
      final unknown = unknownMetadata;
      if (unknown != null) {
        buffer.writeln(
          unknown.isEmpty
              ? 'unknownMetadata: (none)'
              : 'unknownMetadata: ${unknown.join(', ')}',
        );
      }
      final tools = this.tools;
      if (tools != null) {
        buffer
          ..writeln('tools:')
          ..writeln('  allowed: ${_joinOrNone(tools['allowed'])}')
          ..writeln('  disallowed: ${_joinOrNone(tools['disallowed'])}')
          ..writeln('  excluded: ${_joinOrNone(tools['excluded'])}')
          ..writeln('  note: ${tools['note']}');
      }
    }
    if (excludedFrontmatterBytes > 0) {
      buffer.writeln('excludedFrontmatterBytes: $excludedFrontmatterBytes');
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

  static String _joinOrNone(Object? value) =>
      value is List && value.isNotEmpty ? value.join(', ') : '(none)';
}

/// Deep module coordinating document resolution, tokenizer lookup, and
/// reports.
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
        kind: request.resourceKind,
      );
    } on InstructionResolutionException catch (error) {
      throw TokenVisualizationException(error.message);
    }

    final spans = adapter.encode(doc.bodyText);
    final showMetadata = request.showMetadata && doc.metadata != null;
    return TokenVisualizationReport(
      command: request.command,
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
      metadata: showMetadata ? doc.metadata : null,
      unknownMetadata: showMetadata ? _unknownMetadata(doc, request) : null,
      tools: showMetadata && doc.kind == InstructionResourceKind.agent
          ? _agentTools(doc.metadata!)
          : null,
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
      command: report.command,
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
      metadata: report.metadata,
      unknownMetadata: report.unknownMetadata,
      tools: report.tools,
    );
  }

  /// The native field names recognized for one resource form under the
  /// selected harness lens, or the supported-harness union.
  static Set<String> _knownMetadataFields(
    ResolvedInstructionDocument doc,
    TokenVisualizationRequest request,
  ) {
    switch (doc.kind) {
      case InstructionResourceKind.skill:
        final selected = request.harness;
        final ids = selected == null
            ? skillHarnessFacets.keys
            : skillHarnessFacets.keys.where((id) => id == selected);
        return <String>{
          for (final id in ids)
            ...skillHarnessFacets[id]!
                .nativeSkillFields(AuthoringProfile.values.byName(id.name))
                .supportedNames,
        };
      case InstructionResourceKind.prompt:
        final form = doc.promptForm ?? PromptForm.skill;
        final consumers = request.harness == null
            ? PromptConsumer.values
            : <PromptConsumer>[
                if (HarnessCatalog.instance.supports(
                  request.harness!,
                  HarnessFacet.prompt,
                ))
                  PromptConsumer.values.byName(request.harness!.name),
              ];
        return <String>{
          for (final consumer in consumers)
            ...PromptInspectionService.allowedFields(form, consumer),
        };
      case InstructionResourceKind.agent:
        final harnesses = request.harness == null
            ? AgentHarness.values
            : <AgentHarness>[AgentHarness.values.byName(request.harness!.name)];
        return <String>{
          for (final harness in harnesses) ...agentKnownFieldNames(harness),
        };
      case InstructionResourceKind.context:
        return const <String>{};
    }
  }

  static List<String> _unknownMetadata(
    ResolvedInstructionDocument doc,
    TokenVisualizationRequest request,
  ) {
    final known = _knownMetadataFields(doc, request);
    return doc.metadata!.keys.where((key) => !known.contains(key)).toList()
      ..sort();
  }

  /// Normalizes declared Agent tool fields into allowed, disallowed, and
  /// excluded lists. This is a presentation of declared metadata only; it
  /// makes no claim about runtime tool availability.
  static Map<String, Object?> _agentTools(Map<String, Object?> metadata) {
    final allowed = <String>{};
    final disallowed = <String>{};
    final excluded = <String>{};

    void collect(Set<String> target, Object? value) {
      void add(String item) {
        final trimmed = item.trim();
        if (trimmed.isNotEmpty) target.add(trimmed);
      }

      if (value is String) {
        for (final part in value.split(',')) {
          add(part);
        }
      } else if (value is Iterable) {
        for (final item in value) {
          if (item is String) {
            add(item);
          } else if (item != null) {
            add(item.toString());
          }
        }
      } else if (value != null) {
        add(value.toString());
      }
    }

    for (final entry in metadata.entries) {
      switch (entry.key) {
        case 'tools' || 'allowedTools' || 'allowed-tools' || 'allowed_tools':
          collect(allowed, entry.value);
        case 'disallowedTools' || 'disallowed-tools' || 'disallowed_tools':
          collect(disallowed, entry.value);
        case 'excludeTools' ||
            'excludedTools' ||
            'excluded-tools' ||
            'excluded_tools':
          collect(excluded, entry.value);
      }
    }

    List<String> sorted(Set<String> values) => values.toList()..sort();
    return <String, Object?>{
      'allowed': sorted(allowed),
      'disallowed': sorted(disallowed),
      'excluded': sorted(excluded),
      'note': 'Declared tool metadata only; not proof of runtime availability.',
    };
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
