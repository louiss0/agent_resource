import 'dart:convert';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;

import 'plugin_creation_setup.dart';
import 'plugin_package_source.dart';
import 'plugin_target.dart';

/// A validation, target-fitness, or conversion error for agent imports.
final class PluginAgentImportException implements Exception {
  const PluginAgentImportException(this.message, {this.exitCode = 4});

  final String message;
  final int exitCode;

  @override
  String toString() => message;
}

/// One imported agent paired with its source provenance for run reporting.
final class PluginImportedAgent {
  const PluginImportedAgent({required this.agent, required this.sourcePath});

  final PluginAuthoredAgent agent;
  final String sourcePath;

  String get name => agent.name;
}

/// Ensures [target] supports Agent resources before any acquisition work.
void ensureTargetSupportsAgentImport(PluginTarget target) {
  if (!pluginCreationTargetSupportsAgents(target)) {
    throw const PluginAgentImportException(
      'The generic target does not support Agent resources; remove '
      '--import-agent or choose a target that supports Agents.',
      exitCode: 4,
    );
  }
}

/// Loads one exact local agent markdown file under the lossless-or-refuse
/// conversion posture. Preserves the declared name byte-exact (no case folding).
PluginImportedAgent loadLocalExactAgent(
  String filePath, {
  required PluginTarget target,
  fslib.FileSystem fileSystem = const local.LocalFileSystem(),
}) {
  ensureTargetSupportsAgentImport(target);
  final canonical = fileSystem.path.canonicalize(filePath.trim());
  final type = fileSystem.typeSync(canonical, followLinks: true);
  if (type == fslib.FileSystemEntityType.notFound) {
    throw PluginAgentImportException(
      '--import-agent path "$filePath" does not exist.',
    );
  }
  if (type != fslib.FileSystemEntityType.file) {
    throw PluginAgentImportException(
      '--import-agent path "$filePath" must be an agent file, not a directory.',
    );
  }
  final content = fileSystem.file(canonical).readAsStringSync();
  final match = RegExp(
    r'^---\r?\n([\s\S]*?)\r?\n---\r?\n([\s\S]*)$',
  ).firstMatch(content);
  if (match == null) {
    throw PluginAgentImportException(
      '--import-agent "$filePath" is missing YAML frontmatter.',
    );
  }
  final frontmatter = match.group(1)!;
  final body = match.group(2)!;
  final fields = <String, String>{};
  const allowedKeys = <String>{'name', 'description', 'tools'};
  final unknownFields = <String>[];

  for (final rawLine in frontmatter.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final colonIndex = line.indexOf(':');
    if (colonIndex <= 0) continue;
    final key = line.substring(0, colonIndex).trim();
    final value = line.substring(colonIndex + 1).trim();
    if (!allowedKeys.contains(key)) {
      unknownFields.add(key);
    } else {
      fields[key] = value;
    }
  }

  if (unknownFields.isNotEmpty) {
    throw PluginAgentImportException(
      '--import-agent "$filePath": lossy conversion refused for field(s): '
      '${unknownFields.join(', ')} (no documented portable equivalent).',
    );
  }

  final name = fields['name'] ?? '';
  if (name.isEmpty) {
    throw PluginAgentImportException(
      '--import-agent "$filePath": missing required "name" in frontmatter.',
    );
  }
  final description = fields['description'] ?? '';
  if (description.isEmpty) {
    throw PluginAgentImportException(
      '--import-agent "$filePath": missing required "description" in frontmatter.',
    );
  }
  final rawTools = fields['tools'];
  final tools = rawTools == null || rawTools.isEmpty
      ? null
      : rawTools
            .split(',')
            .map((t) => t.trim())
            .where((t) => t.isNotEmpty)
            .toList();

  return PluginImportedAgent(
    agent: PluginAuthoredAgent(
      name: name,
      description: description,
      bodyBytes: utf8.encode(body),
      tools: tools,
    ),
    sourcePath: canonical,
  );
}

/// Checks case-variant agent collisions across [imported] and [freshNames].
void throwIfPluginAgentCollisions({
  required List<PluginImportedAgent> imported,
  required List<String> freshNames,
}) {
  final seen = <String, String>{};
  for (final entry in imported) {
    final key = entry.name.toLowerCase();
    final prior = seen[key];
    if (prior != null) {
      throw PluginAgentImportException(
        'Agent import collision (import vs import): "$prior" collides with '
        '"${entry.name}". Deselect one of the conflicting --import-agent flags.',
      );
    }
    seen[key] = entry.name;
  }
  for (final fresh in freshNames) {
    final prior = seen[fresh.toLowerCase()];
    if (prior != null) {
      throw PluginAgentImportException(
        'Agent collision (fresh vs import): fresh agent "$fresh" collides with '
        'imported agent "$prior".',
      );
    }
  }
}
