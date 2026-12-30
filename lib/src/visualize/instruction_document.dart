import 'dart:convert';
import 'dart:typed_data';

import 'package:file/file.dart';
import 'package:path/path.dart' as p;
import 'package:toml/toml.dart';
import 'package:yaml/yaml.dart';

/// Recognized instruction resource kinds for token visualization (ADR-0007/0008).
enum InstructionResourceKind {
  skill('skill'),
  prompt('prompt'),
  agent('agent'),
  context('context'),
  raw('raw');

  const InstructionResourceKind(this.wireName);

  final String wireName;
}

/// Raised when an input path cannot be resolved unambiguously to a document.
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
    this.description,
  });

  final String resolvedPath;
  final InstructionResourceKind kind;
  final String title;
  final String bodyText;
  final Uint8List bodyBytes;
  final int excludedFrontmatterBytes;
  final String? description;

  /// Character length of frontmatter `description`, never tokenized.
  int? get descriptionChars => description?.runes.length;

  /// Canonical scope disclosure per ADR-0008.
  static const String bodyOnlyScope = 'body only, harness overhead excluded';

  String get scope => kind == InstructionResourceKind.raw
      ? 'raw file (no frontmatter separation)'
      : bodyOnlyScope;
}

const Set<String> _contextFileNames = <String>{
  'agents.md',
  'claude.md',
  'gemini.md',
  'codex.md',
  'context.md',
  'copilot.md',
};

/// Resolves a Skill directory, Prompt, Agent definition, or Context file
/// into its instruction body with frontmatter excluded from tokenization.
ResolvedInstructionDocument resolveInstructionDocument({
  required FileSystem fileSystem,
  required String inputPath,
  InstructionResourceKind? explicitKind,
}) {
  final trimmed = inputPath.trim();
  if (trimmed.isEmpty) {
    throw const InstructionResolutionException('A file or directory path is required.');
  }

  final entityType = fileSystem.typeSync(trimmed, followLinks: true);
  if (entityType == FileSystemEntityType.notFound) {
    throw InstructionResolutionException('Path not found: $trimmed');
  }

  String targetPath = trimmed;
  InstructionResourceKind kind;

  if (entityType == FileSystemEntityType.directory) {
    final skillFile = _findSkillFileInDirectory(fileSystem, trimmed);
    if (skillFile == null) {
      throw InstructionResolutionException(
        'Cannot resolve directory "$trimmed": no SKILL.md found. '
        'Pass a Skill directory containing SKILL.md, or a specific '
        'Prompt, Agent definition, or Context file path.',
      );
    }
    targetPath = skillFile;
    kind = explicitKind ?? InstructionResourceKind.skill;
  } else if (entityType == FileSystemEntityType.file) {
    kind = explicitKind ?? _inferKindFromPath(trimmed);
  } else {
    throw InstructionResolutionException(
      'Expected a file or Skill directory: $trimmed',
    );
  }

  final rawBytes = fileSystem.file(targetPath).readAsBytesSync();
  final String text;
  try {
    text = utf8.decode(rawBytes, allowMalformed: false);
  } on FormatException catch (error) {
    throw InstructionResolutionException(
      'File is not valid UTF-8: $targetPath (${error.message})',
    );
  }

  final fallbackTitle = _fallbackTitle(targetPath, kind);

  if (kind == InstructionResourceKind.raw) {
    return ResolvedInstructionDocument(
      resolvedPath: targetPath,
      kind: kind,
      title: fallbackTitle,
      bodyText: text,
      bodyBytes: Uint8List.fromList(rawBytes),
      excludedFrontmatterBytes: 0,
    );
  }

  if (kind == InstructionResourceKind.agent &&
      p.extension(targetPath).toLowerCase() == '.toml') {
    return _resolveTomlAgent(targetPath, text, rawBytes.length, fallbackTitle);
  }

  return _resolveMarkdownDocument(
    resolvedPath: targetPath,
    kind: kind,
    text: text,
    rawBytes: rawBytes,
    fallbackTitle: fallbackTitle,
  );
}

String? _findSkillFileInDirectory(FileSystem fs, String dirPath) {
  final dir = fs.directory(dirPath);
  for (final entity in dir.listSync(followLinks: false)) {
    if (entity is File && p.basename(entity.path).toLowerCase() == 'skill.md') {
      return entity.path;
    }
  }
  return null;
}

InstructionResourceKind _inferKindFromPath(String filePath) {
  final base = p.basename(filePath).toLowerCase();
  if (base == 'skill.md') return InstructionResourceKind.skill;
  if (_contextFileNames.contains(base)) return InstructionResourceKind.context;
  if (p.extension(base) == '.toml') return InstructionResourceKind.agent;

  final segments = p
      .split(filePath)
      .map((s) => s.toLowerCase())
      .toList(growable: false);
  if (p.extension(base) == '.md') {
    for (var i = segments.length - 2; i >= 0; i--) {
      final seg = segments[i];
      if (seg == 'agents') return InstructionResourceKind.agent;
      if (seg == 'prompts' || seg == 'commands') {
        return InstructionResourceKind.prompt;
      }
    }
  }

  throw InstructionResolutionException(
    'Ambiguous or unrecognized input "$filePath". '
    'Pass a Skill directory, a recognized resource path '
    '(SKILL.md, AGENTS.md, CLAUDE.md, agents/*.md, prompts/*.md, *.toml), '
    'or specify --kind skill|prompt|agent|context|raw.',
  );
}

String _fallbackTitle(String targetPath, InstructionResourceKind kind) {
  if (kind == InstructionResourceKind.skill) {
    final parent = p.basename(p.dirname(targetPath));
    if (parent.isNotEmpty && parent != '.' && parent != p.separator) {
      return parent;
    }
  }
  return p.basename(targetPath);
}

ResolvedInstructionDocument _resolveTomlAgent(
  String targetPath,
  String text,
  int totalBytes,
  String fallbackTitle,
) {
  final Map<String, dynamic> doc;
  try {
    doc = TomlDocument.parse(text).toMap();
  } on TomlParserException catch (error) {
    throw InstructionResolutionException(
      'Invalid TOML agent definition "$targetPath": ${error.message}',
    );
  }
  final name = doc['name'];
  final description = doc['description'];
  final instructions = doc['developer_instructions'] ?? doc['instructions'];
  if (instructions is! String) {
    throw InstructionResolutionException(
      'TOML agent definition "$targetPath" has no string '
      '"developer_instructions" or "instructions" field.',
    );
  }
  final bodyBytes = Uint8List.fromList(utf8.encode(instructions));
  return ResolvedInstructionDocument(
    resolvedPath: targetPath,
    kind: InstructionResourceKind.agent,
    title: name is String && name.trim().isNotEmpty ? name.trim() : fallbackTitle,
    description: description is String ? description : null,
    bodyText: instructions,
    bodyBytes: bodyBytes,
    excludedFrontmatterBytes:
        totalBytes >= bodyBytes.length ? totalBytes - bodyBytes.length : 0,
  );
}

ResolvedInstructionDocument _resolveMarkdownDocument({
  required String resolvedPath,
  required InstructionResourceKind kind,
  required String text,
  required List<int> rawBytes,
  required String fallbackTitle,
}) {
  final split = _splitFrontmatter(text);
  if (!split.hasFrontmatter) {
    return ResolvedInstructionDocument(
      resolvedPath: resolvedPath,
      kind: kind,
      title: fallbackTitle,
      bodyText: text,
      bodyBytes: Uint8List.fromList(rawBytes),
      excludedFrontmatterBytes: 0,
    );
  }

  String? name;
  String? description;
  if (split.yamlText != null && split.yamlText!.trim().isNotEmpty) {
    final Object? parsed;
    try {
      parsed = loadYaml(split.yamlText!);
    } on YamlException catch (error) {
      throw InstructionResolutionException(
        'Invalid YAML frontmatter in "$resolvedPath": ${error.message}',
      );
    }
    if (parsed is YamlMap) {
      final rawName = parsed['name'];
      final rawDesc = parsed['description'];
      if (rawName is String && rawName.trim().isNotEmpty) {
        name = rawName.trim();
      }
      if (rawDesc is String) {
        description = rawDesc;
      }
    }
  }

  final bodyText = text.substring(split.bodyStartOffset);
  final bodyBytes = Uint8List.fromList(utf8.encode(bodyText));
  final excludedBytes = rawBytes.length - bodyBytes.length;

  return ResolvedInstructionDocument(
    resolvedPath: resolvedPath,
    kind: kind,
    title: name ?? fallbackTitle,
    description: description,
    bodyText: bodyText,
    bodyBytes: bodyBytes,
    excludedFrontmatterBytes: excludedBytes,
  );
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

_FrontmatterSplit _splitFrontmatter(String text) {
  int yamlStart;
  if (text.startsWith('---\r\n')) {
    yamlStart = 5;
  } else if (text.startsWith('---\n')) {
    yamlStart = 4;
  } else {
    return const _FrontmatterSplit(hasFrontmatter: false, bodyStartOffset: 0);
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

  throw const InstructionResolutionException(
    'Unterminated YAML frontmatter: missing closing "---" line.',
  );
}
