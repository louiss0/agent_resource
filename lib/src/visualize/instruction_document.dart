import 'dart:convert';
import 'dart:typed_data';

import 'package:file/file.dart';
import 'package:path/path.dart' as p;
import 'package:toml/toml.dart';
import 'package:yaml/yaml.dart';

import '../harness/context_harness_spec.dart';
import '../prompt/prompt_contracts.dart';

/// Recognized instruction resource kinds for token visualization (ADR-0009).
enum InstructionResourceKind {
  skill('skill'),
  prompt('prompt'),
  agent('agent'),
  context('context');

  const InstructionResourceKind(this.wireName);

  final String wireName;
}

/// Raised when an input path cannot be resolved to the command's resource
/// form or decoded as a structurally resolvable instruction document.
final class InstructionResolutionException implements Exception {
  const InstructionResolutionException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Resolved instruction document ready for body-only tokenization.
final class ResolvedInstructionDocument {
  const ResolvedInstructionDocument({
    required this.resolvedPath,
    required this.kind,
    required this.title,
    required this.bodyText,
    required this.bodyBytes,
    required this.excludedFrontmatterBytes,
    required this.metadata,
    this.promptForm,
  });

  /// Absolute normalized path of the resolved instruction file.
  final String resolvedPath;
  final InstructionResourceKind kind;
  final String title;
  final String bodyText;
  final Uint8List bodyBytes;
  final int excludedFrontmatterBytes;

  /// Complete parsed native metadata as JSON-compatible values, or `null`
  /// for Context files which have no metadata surface. Empty maps are
  /// meaningful: the resource simply declares no metadata.
  final Map<String, Object?>? metadata;

  /// The native Prompt form for Skill and Prompt lenses; `null` otherwise.
  final PromptForm? promptForm;

  /// Canonical scope disclosure per ADR-0008/0009.
  static const String bodyOnlyScope = 'body only, harness overhead excluded';

  String get scope => bodyOnlyScope;
}

/// Basenames that mark a regular file as a recognized Context file.
///
/// Catalog-backed names derive from the registered Context harness facets;
/// the legacy names remain recognized for explicit paths and unfiltered
/// discovery but have no catalog backing.
final Set<String> contextFileNames = () {
  final names = <String>{
    for (final spec in contextHarnessFacets.values)
      for (final target in spec.targets.values)
        p.basename(target.segments.last).toLowerCase(),
    'codex.md',
    'context.md',
    'copilot.md',
  };
  return Set<String>.unmodifiable(names);
}();

/// The legacy Context names recognized only when no harness filter applies.
const Set<String> legacyContextFileNames = <String>{
  'codex.md',
  'context.md',
  'copilot.md',
};

/// Resolves one input path under the command's strict resource lens into its
/// instruction body with metadata excluded from tokenization.
///
/// Explicit paths are checked for the resource form but are not required to
/// pass native harness validation; they must be readable, valid UTF-8, and
/// sufficiently structurally resolvable to identify the instruction body.
ResolvedInstructionDocument resolveInstructionDocument({
  required FileSystem fileSystem,
  required String inputPath,
  required InstructionResourceKind kind,
}) {
  final trimmed = inputPath.trim();
  if (trimmed.isEmpty) {
    throw const InstructionResolutionException(
      'A resource name, path, or discovery selection is required.',
    );
  }

  final entityType = fileSystem.typeSync(trimmed, followLinks: true);
  if (entityType == FileSystemEntityType.notFound) {
    throw InstructionResolutionException('Path not found: $trimmed');
  }

  String targetPath;
  switch (kind) {
    case InstructionResourceKind.skill:
      if (entityType == FileSystemEntityType.directory) {
        final skillFile = _findNamedFileInDirectory(
          fileSystem,
          trimmed,
          'skill.md',
        );
        if (skillFile == null) {
          throw InstructionResolutionException(
            'Cannot resolve directory "$trimmed" as a Skill: no SKILL.md '
            'found. A Skill is a directory containing SKILL.md or a direct '
            'SKILL.md file.',
          );
        }
        targetPath = skillFile;
      } else if (entityType == FileSystemEntityType.file &&
          p.basename(trimmed).toLowerCase() == 'skill.md') {
        targetPath = trimmed;
      } else {
        throw InstructionResolutionException(_formMessage(kind, trimmed));
      }
    case InstructionResourceKind.prompt:
      if (entityType == FileSystemEntityType.directory) {
        final skillFile = _findNamedFileInDirectory(
          fileSystem,
          trimmed,
          'skill.md',
        );
        if (skillFile == null) {
          throw InstructionResolutionException(
            'Cannot resolve directory "$trimmed" as a Prompt: no SKILL.md '
            'found. A Prompt is a skill-backed package directory containing '
            'SKILL.md or a Markdown template file.',
          );
        }
        targetPath = skillFile;
      } else if (entityType == FileSystemEntityType.file &&
          p.extension(trimmed).toLowerCase() == '.md') {
        targetPath = trimmed;
      } else {
        throw InstructionResolutionException(_formMessage(kind, trimmed));
      }
    case InstructionResourceKind.agent:
      if (entityType == FileSystemEntityType.file &&
          const {'.md', '.toml'}.contains(p.extension(trimmed).toLowerCase())) {
        targetPath = trimmed;
      } else {
        throw InstructionResolutionException(_formMessage(kind, trimmed));
      }
    case InstructionResourceKind.context:
      if (entityType == FileSystemEntityType.file &&
          contextFileNames.contains(p.basename(trimmed).toLowerCase())) {
        targetPath = trimmed;
      } else {
        throw InstructionResolutionException(_formMessage(kind, trimmed));
      }
  }

  final resolvedPath = fileSystem.path.normalize(
    fileSystem.path.absolute(targetPath),
  );
  final rawBytes = fileSystem.file(resolvedPath).readAsBytesSync();
  final String text;
  try {
    text = utf8.decode(rawBytes, allowMalformed: false);
  } on FormatException catch (error) {
    throw InstructionResolutionException(
      'File is not valid UTF-8: $resolvedPath (${error.message})',
    );
  }

  final fallbackTitle = _fallbackTitle(resolvedPath, kind);

  if (kind == InstructionResourceKind.agent &&
      p.extension(resolvedPath).toLowerCase() == '.toml') {
    return _resolveTomlAgent(
      resolvedPath: resolvedPath,
      text: text,
      rawBytes: rawBytes,
      fallbackTitle: fallbackTitle,
    );
  }

  return _resolveMarkdownDocument(
    resolvedPath: resolvedPath,
    kind: kind,
    text: text,
    rawBytes: rawBytes,
    fallbackTitle: fallbackTitle,
  );
}

String _formMessage(InstructionResourceKind kind, String path) =>
    '"$path" is not a recognizable ${kind.wireName} resource. '
    '${switch (kind) {
      InstructionResourceKind.skill => 'A Skill is a directory containing SKILL.md or a direct SKILL.md file.',
      InstructionResourceKind.prompt => 'A Prompt is a skill-backed package directory containing SKILL.md '
          'or a Markdown template file.',
      InstructionResourceKind.agent => 'An Agent definition is a Markdown or TOML file.',
      InstructionResourceKind.context => 'A Context file is a regular file named one of the recognized '
          'Context filenames (AGENTS.md, CLAUDE.md, GEMINI.md, and related '
          'variants).',
    }}';

String? _findNamedFileInDirectory(
  FileSystem fs,
  String dirPath,
  String fileName,
) {
  final dir = fs.directory(dirPath);
  for (final entity in dir.listSync(followLinks: false)) {
    if (entity is File && p.basename(entity.path).toLowerCase() == fileName) {
      return entity.path;
    }
  }
  return null;
}

String _fallbackTitle(String targetPath, InstructionResourceKind kind) {
  final isPackageDir =
      kind == InstructionResourceKind.skill ||
      (kind == InstructionResourceKind.prompt &&
          p.basename(targetPath).toLowerCase() == 'skill.md');
  if (isPackageDir) {
    final parent = p.basename(p.dirname(targetPath));
    if (parent.isNotEmpty && parent != '.' && parent != p.separator) {
      return parent;
    }
  }
  return p.basenameWithoutExtension(targetPath);
}

/// Top-level TOML fields that carry the instruction body rather than
/// metadata. Alternative spellings already accepted by the application stay
/// body fields.
const _tomlInstructionFields = <String>{
  'developer_instructions',
  'instructions',
};

ResolvedInstructionDocument _resolveTomlAgent({
  required String resolvedPath,
  required String text,
  required List<int> rawBytes,
  required String fallbackTitle,
}) {
  final Map<String, dynamic> doc;
  try {
    doc = TomlDocument.parse(text).toMap();
  } on TomlParserException catch (error) {
    throw InstructionResolutionException(
      'Invalid TOML agent definition "$resolvedPath": ${error.message}',
    );
  }
  final instructions = doc['developer_instructions'] ?? doc['instructions'];
  if (instructions is! String) {
    throw InstructionResolutionException(
      'TOML agent definition "$resolvedPath" has no string '
      '"developer_instructions" or "instructions" field.',
    );
  }
  final bodyBytes = Uint8List.fromList(utf8.encode(instructions));
  final metadata = <String, Object?>{
    for (final entry in doc.entries)
      if (!_tomlInstructionFields.contains(entry.key))
        entry.key: _jsonValue(entry.value),
  };
  final name = doc['name'];
  return ResolvedInstructionDocument(
    resolvedPath: resolvedPath,
    kind: InstructionResourceKind.agent,
    title: name is String && name.trim().isNotEmpty
        ? name.trim()
        : fallbackTitle,
    bodyText: instructions,
    bodyBytes: bodyBytes,
    excludedFrontmatterBytes: rawBytes.length >= bodyBytes.length
        ? rawBytes.length - bodyBytes.length
        : 0,
    metadata: metadata,
  );
}

ResolvedInstructionDocument _resolveMarkdownDocument({
  required String resolvedPath,
  required InstructionResourceKind kind,
  required String text,
  required List<int> rawBytes,
  required String fallbackTitle,
}) {
  final Map<String, Object?>? metadata;
  final String bodyText;
  final int excludedBytes;

  if (kind == InstructionResourceKind.context) {
    // Context has no metadata schema: a well-formed leading YAML mapping is
    // excluded from tokenization, but malformed or unterminated
    // frontmatter-like text stays part of the body.
    final split = _trySplitFrontmatter(text);
    if (split == null) {
      bodyText = text;
      excludedBytes = 0;
      metadata = null;
    } else {
      final parsed = _tryParseYamlMap(split.yamlText!);
      if (parsed == null) {
        bodyText = text;
        excludedBytes = 0;
        metadata = null;
      } else {
        bodyText = text.substring(split.bodyStartOffset);
        final bodyBytes = Uint8List.fromList(utf8.encode(bodyText));
        excludedBytes = rawBytes.length - bodyBytes.length;
        metadata = null;
      }
    }
  } else {
    final split = _splitFrontmatter(text);
    if (!split.hasFrontmatter) {
      bodyText = text;
      excludedBytes = 0;
      metadata = const <String, Object?>{};
    } else {
      Map<String, Object?> parsed = const <String, Object?>{};
      if (split.yamlText != null && split.yamlText!.trim().isNotEmpty) {
        final Object? loaded;
        try {
          loaded = loadYaml(split.yamlText!);
        } on YamlException catch (error) {
          throw InstructionResolutionException(
            'Invalid YAML frontmatter in "$resolvedPath": ${error.message}',
          );
        }
        if (loaded is YamlMap) {
          parsed = _jsonMap(loaded);
        }
      }
      bodyText = text.substring(split.bodyStartOffset);
      final bodyBytes = Uint8List.fromList(utf8.encode(bodyText));
      excludedBytes = rawBytes.length - bodyBytes.length;
      metadata = parsed;
    }
  }

  final bodyBytes = Uint8List.fromList(utf8.encode(bodyText));
  final name = metadata?['name'];
  final promptForm = switch (kind) {
    InstructionResourceKind.skill => PromptForm.skill,
    InstructionResourceKind.prompt =>
      p.extension(resolvedPath).toLowerCase() == '.md' &&
              p.basename(resolvedPath).toLowerCase() != 'skill.md'
          ? PromptForm.template
          : PromptForm.skill,
    _ => null,
  };
  return ResolvedInstructionDocument(
    resolvedPath: resolvedPath,
    kind: kind,
    title: name is String && name.trim().isNotEmpty
        ? name.trim()
        : fallbackTitle,
    bodyText: bodyText,
    bodyBytes: bodyBytes,
    excludedFrontmatterBytes: excludedBytes,
    metadata: metadata,
    promptForm: promptForm,
  );
}

/// Converts a decoded YAML value into JSON-compatible Dart values.
Object? _jsonValue(Object? value) {
  if (value is Map) {
    return <String, Object?>{
      for (final entry in value.entries)
        entry.key.toString(): _jsonValue(entry.value),
    };
  }
  if (value is Iterable) {
    return <Object?>[for (final item in value) _jsonValue(item)];
  }
  if (value == null || value is num || value is bool || value is String) {
    return value;
  }
  return value.toString();
}

Map<String, Object?> _jsonMap(Map<dynamic, dynamic> map) => <String, Object?>{
  for (final entry in map.entries)
    entry.key.toString(): _jsonValue(entry.value),
};

Map<String, Object?>? _tryParseYamlMap(String yamlText) {
  if (yamlText.trim().isEmpty) return const <String, Object?>{};
  try {
    final parsed = loadYaml(yamlText);
    return parsed is YamlMap ? _jsonMap(parsed) : null;
  } on YamlException {
    return null;
  }
}

final class _FrontmatterSplit {
  const _FrontmatterSplit({
    required this.hasFrontmatter,
    required this.bodyStartOffset,
    this.yamlText,
  });

  final bool hasFrontmatter;
  final int bodyStartOffset;
  final String? yamlText;
}

/// Strict splitter for Skill, Prompt, and Agent Markdown: unterminated
/// frontmatter is a resolution error.
_FrontmatterSplit _splitFrontmatter(String text) {
  final split = _scanFrontmatter(text);
  if (split == null) {
    if (text.startsWith('---\n') || text.startsWith('---\r\n')) {
      throw const InstructionResolutionException(
        'Unterminated YAML frontmatter: missing closing "---" line.',
      );
    }
    return const _FrontmatterSplit(hasFrontmatter: false, bodyStartOffset: 0);
  }
  return split;
}

/// Lenient splitter for Context files: returns `null` when no well-formed
/// frontmatter block exists so the caller keeps the whole file as body.
_FrontmatterSplit? _trySplitFrontmatter(String text) {
  if (!text.startsWith('---\n') && !text.startsWith('---\r\n')) return null;
  try {
    return _splitFrontmatter(text);
  } on InstructionResolutionException {
    return null;
  }
}

_FrontmatterSplit? _scanFrontmatter(String text) {
  int yamlStart;
  if (text.startsWith('---\r\n')) {
    yamlStart = 5;
  } else if (text.startsWith('---\n')) {
    yamlStart = 4;
  } else {
    return null;
  }

  var cursor = yamlStart;
  while (cursor <= text.length) {
    final lf = text.indexOf('\n', cursor);
    final lineEnd = lf == -1 ? text.length : lf;
    final hasCr = lineEnd > cursor && text.codeUnitAt(lineEnd - 1) == 0x0d;
    final contentEnd = hasCr ? lineEnd - 1 : lineEnd;
    final line = text.substring(cursor, contentEnd);
    if (line == '---') {
      final bodyStart = lf == -1 ? text.length : lf + 1;
      return _FrontmatterSplit(
        hasFrontmatter: true,
        yamlText: text.substring(yamlStart, cursor),
        bodyStartOffset: bodyStart,
      );
    }
    if (lf == -1) break;
    cursor = lf + 1;
  }
  return null;
}
