import 'dart:convert';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;

import 'plugin_conversion_review.dart';
import 'plugin_creation_setup.dart';
import 'plugin_import_collisions.dart';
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

/// One imported agent paired with its source provenance and conversion field
/// account for run reporting.
final class PluginImportedAgent {
  const PluginImportedAgent({
    required this.agent,
    required this.sourcePath,
    this.review,
  });

  final PluginAuthoredAgent agent;
  final String sourcePath;

  /// The conversion field account for run-time evidence, when fields were
  /// reviewed.
  final PluginConversionReview? review;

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

/// Loads one exact local agent file under the conversion-review posture.
///
/// Source profiles: Codex TOML (`.toml`) and frontmatter Markdown (`.md`;
/// Claude, Pi, and Antigravity share the frontmatter+body container). The
/// declared name is preserved byte-exact — no profile except Pi documents
/// case folding, and the common Pi profile requires an explicit `name`.
///
/// Fields without a documented equivalent in the target envelope become
/// non-safety omissions: with [approvedNames] containing the resource's
/// declared name they import with the omissions recorded in the field
/// account; otherwise they refuse, naming the field and the required
/// `--approve-import <name>` decision.
PluginImportedAgent loadLocalExactAgent(
  String filePath, {
  required PluginTarget target,
  fslib.FileSystem fileSystem = const local.LocalFileSystem(),
  Set<String> approvedNames = const <String>{},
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
  if (fileSystem.path.extension(canonical) == '.toml') {
    return _loadCodexTomlAgent(
      canonical,
      filePath,
      content,
      approvedNames: approvedNames,
    );
  }
  return _loadFrontmatterAgent(
    canonical,
    filePath,
    content,
    approvedNames: approvedNames,
  );
}

/// Codex TOML profile: `name` (identity, TOML wins over filename), required
/// `description`, `developer_instructions` → instruction body. Any other key
/// is a non-safety omission subject to the approval posture.
PluginImportedAgent _loadCodexTomlAgent(
  String canonical,
  String filePath,
  String content, {
  required Set<String> approvedNames,
}) {
  const allowedKeys = <String>{'name', 'description', 'developer_instructions'};
  final fields = <String, String>{};
  final omittedFields = <String>[];
  for (final rawLine in content.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#') || line.startsWith('[')) {
      continue;
    }
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    final key = line.substring(0, eq).trim();
    var value = line.substring(eq + 1).trim();
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      value = value.substring(1, value.length - 1);
    }
    if (allowedKeys.contains(key)) {
      fields[key] = value;
    } else {
      omittedFields.add(key);
    }
  }
  final name = fields['name'] ?? '';
  if (name.isEmpty) {
    throw PluginAgentImportException(
      '--import-agent "$filePath": Codex TOML agent requires "name".',
    );
  }
  final description = fields['description'] ?? '';
  if (description.isEmpty) {
    throw PluginAgentImportException(
      '--import-agent "$filePath": Codex TOML agent requires "description".',
    );
  }
  final body = fields['developer_instructions'] ?? '';
  _enforceAgentApprovals(
    filePath: filePath,
    name: name,
    omittedFields: omittedFields,
    approvedNames: approvedNames,
  );
  return PluginImportedAgent(
    agent: PluginAuthoredAgent(
      name: name,
      description: description,
      bodyBytes: utf8.encode(body),
    ),
    sourcePath: canonical,
    review: _agentReview(name, omittedFields),
  );
}

/// Frontmatter profile (Claude / Pi / Antigravity `.md`): identity comes from
/// declared frontmatter `name`, never the filename. `tools` maps to the
/// portable allowlist; every other frontmatter key is a non-safety omission.
PluginImportedAgent _loadFrontmatterAgent(
  String canonical,
  String filePath,
  String content, {
  required Set<String> approvedNames,
}) {
  final match = RegExp(r'^---\r?\n([\s\S]*?)\r?\n---\r?\n([\s\S]*)$')
      .firstMatch(content);
  if (match == null) {
    throw PluginAgentImportException(
      '--import-agent "$filePath" is missing YAML frontmatter.',
    );
  }
  final frontmatter = match.group(1)!;
  final body = match.group(2)!;
  final fields = <String, String>{};
  const allowedKeys = <String>{'name', 'description', 'tools'};
  final omittedFields = <String>[];

  for (final rawLine in frontmatter.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final colonIndex = line.indexOf(':');
    if (colonIndex <= 0) continue;
    final key = line.substring(0, colonIndex).trim();
    final value = line.substring(colonIndex + 1).trim();
    if (!allowedKeys.contains(key)) {
      omittedFields.add(key);
    } else {
      fields[key] = value;
    }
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

  _enforceAgentApprovals(
    filePath: filePath,
    name: name,
    omittedFields: omittedFields,
    approvedNames: approvedNames,
  );
  return PluginImportedAgent(
    agent: PluginAuthoredAgent(
      name: name,
      description: description,
      bodyBytes: utf8.encode(body),
      tools: tools,
    ),
    sourcePath: canonical,
    review: _agentReview(name, omittedFields),
  );
}

final RegExp _credentialFieldPattern = RegExp(
  r'(token|secret|password|credential|api[_-]?key|authorization|bearer)',
  caseSensitive: false,
);

/// Frontmatter/config keys that may carry credentials; omitting them is
/// safety-significant and can never be approved away.
bool _isSafetySignificantField(String field) =>
    _credentialFieldPattern.hasMatch(field);

PluginConversionReview _agentReview(String name, List<String> omittedFields) {
  const represented = <String>{
    'name',
    'description',
    'tools',
    'developer_instructions',
  };
  return PluginConversionReview(
    resourceName: name,
    fields: <PluginFieldAccount>[
      for (final field in represented)
        PluginFieldAccount(
          field: field,
          status: PluginFieldAccountStatus.represented,
        ),
      for (final field in omittedFields)
        PluginFieldAccount(
          field: field,
          status: PluginFieldAccountStatus.unrepresentable,
          reason: 'no documented portable equivalent',
          safetySignificant: _isSafetySignificantField(field),
        ),
    ],
  );
}

void _enforceAgentApprovals({
  required String filePath,
  required String name,
  required List<String> omittedFields,
  required Set<String> approvedNames,
}) {
  if (omittedFields.isEmpty) return;
  try {
    enforcePluginConversionApproval(
      _agentReview(name, omittedFields),
      approvedResources: approvedNames,
    );
  } on PluginConversionApprovalException catch (error) {
    throw PluginAgentImportException(
      '--import-agent "$filePath": ${error.message}',
      exitCode: error.exitCode,
    );
  }
}

/// Checks case-variant agent collisions across [imported] and [freshNames].
void throwIfPluginAgentCollisions({
  required List<PluginImportedAgent> imported,
  required List<String> freshNames,
}) {
  final collisions = findPluginImportCollisions(
    importedNames: <String>[for (final entry in imported) entry.name],
    freshNames: freshNames,
    noun: 'Agent',
    flag: '--import-agent',
    caseInsensitive: true,
    importedSources: <String?>[for (final entry in imported) entry.sourcePath],
  );
  if (collisions.isNotEmpty) {
    throw PluginAgentImportException(
      collisions.map((c) => c.formatDiagnostic()).join('\n'),
    );
  }
}
