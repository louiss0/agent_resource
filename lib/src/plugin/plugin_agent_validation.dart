import 'dart:convert';
import 'dart:io' show FileSystemEntityType, FileSystemException;

import 'package:file/file.dart' as fslib;
import 'package:mamba/mamba.dart';
import 'package:yaml/yaml.dart';

import 'plugin_package_paths.dart';
import 'plugin_package_report.dart';
import 'plugin_package_validation.dart';
import 'plugin_target.dart';

const _maxAgentBytes = 1048576;

/// Static inventory and native-schema validation for plugin Agent Markdown
/// files.
///
/// The validator reads only files already contained inside the package root.
/// It never executes hooks, MCP servers, scripts, clients, or harnesses.
final class PluginAgentValidation {
  const PluginAgentValidation({
    required this.fileSystem,
    required this.scope,
    required this.target,
  });

  /// The injected filesystem.
  final fslib.FileSystem fileSystem;

  /// The prepared shared package-validation scope.
  final PluginPackageValidation scope;

  /// The harness target whose native Agent layout and schema apply.
  final PluginTarget target;

  /// Sentinel selecting the target's default Agent scan. This distinguishes
  /// an absent manifest `agents` key from an explicit JSON null, which is an
  /// invalid manifest value rather than absence.
  static const defaultScan = Object();

  /// Inventories and validates Agents. [manifestAgents] is Claude's optional
  /// manifest `agents` value; when present it replaces the default scan.
  List<PluginPackageAgent> validate({Object? manifestAgents = defaultScan}) {
    final candidates = <_AgentCandidate>[
      ...switch (target) {
        PluginTarget.claude => _claudeCandidates(manifestAgents),
        PluginTarget.antigravity => _antigravityCandidates(),
        PluginTarget.portable => const <_AgentCandidate>[],
      },
    ]..sort((left, right) => left.path.compareTo(right.path));

    final parsed = <_ParsedAgent>[];
    for (final candidate in candidates) {
      parsed.add(_parseAndValidate(candidate));
    }

    final agents = <PluginPackageAgent>[
      for (final agent in parsed)
        PluginPackageAgent(
          name: agent.effectiveName,
          path: agent.candidate.path,
          layout: agent.candidate.layout,
        ),
    ];
    _diagnoseDuplicates(parsed);
    return agents;
  }

  // -------------------------------------------------------------------------
  // Inventory

  List<_AgentCandidate> _claudeCandidates(Object? manifestAgents) {
    if (!identical(manifestAgents, defaultScan)) {
      return _claudeManifestCandidates(manifestAgents);
    }
    const agentsRoot = 'agents';
    final absolute = fileSystem.path.join(scope.root, agentsRoot);
    if (fileSystem.typeSync(absolute, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return const <_AgentCandidate>[];
    }
    if (!scope.contained(agentsRoot)) return const <_AgentCandidate>[];
    if (fileSystem.typeSync(absolute) != FileSystemEntityType.directory) {
      scope.error(
        'PLUGIN_AGENT_LAYOUT_INVALID',
        agentsRoot,
        'agents must be a directory when present.',
      );
      return const <_AgentCandidate>[];
    }
    final candidates = <_AgentCandidate>[];
    _scanClaudeAgentsDirectory(absolute, agentsRoot, candidates);
    return candidates;
  }

  void _scanClaudeAgentsDirectory(
    String absoluteDirectory,
    String relativeDirectory,
    List<_AgentCandidate> candidates,
  ) {
    final List<fslib.FileSystemEntity> children;
    try {
      children =
          fileSystem.directory(absoluteDirectory).listSync(followLinks: false)
            ..sort((left, right) => left.path.compareTo(right.path));
    } on FileSystemException catch (exception) {
      throw MambaException(
        'The agents directory could not be listed: ${exception.message}',
      );
    }
    for (final child in children) {
      final name = fileSystem.path.basename(child.path);
      final relative = '$relativeDirectory/$name';
      final type = fileSystem.typeSync(child.path, followLinks: false);
      if (type == FileSystemEntityType.directory) {
        _scanClaudeAgentsDirectory(child.path, relative, candidates);
        continue;
      }
      if (!name.endsWith('.md')) continue;
      if (!scope.contained(relative)) continue;
      if (fileSystem.typeSync(child.path) != FileSystemEntityType.file) {
        scope.warning(
          'PLUGIN_AGENT_FILE_TYPE',
          relative,
          'The Agent Markdown entry is not a regular file.',
        );
        continue;
      }
      final parent = relativeDirectory == 'agents'
          ? const <String>[]
          : relativeDirectory.substring('agents/'.length).split('/');
      candidates.add(
        _AgentCandidate(
          path: relative,
          layout: parent.isEmpty ? 'flat' : 'nested',
          fallbackName: name.substring(0, name.length - 3),
          namespaceSegments: parent,
        ),
      );
    }
  }

  List<_AgentCandidate> _claudeManifestCandidates(Object? value) {
    final rawEntries = <Object?>[];
    if (value is String) {
      rawEntries.add(value);
    } else if (value is List) {
      rawEntries.addAll(value);
    } else {
      scope.error(
        'PLUGIN_AGENT_PATH_INVALID',
        'agents',
        'The Claude agents manifest field must be a path or an array of paths.',
      );
      return const <_AgentCandidate>[];
    }

    final candidates = <_AgentCandidate>[];
    for (var index = 0; index < rawEntries.length; index++) {
      final entry = rawEntries[index];
      final field = rawEntries.length == 1 && value is String
          ? 'agents'
          : 'agents[$index]';
      if (entry is! String || entry.trim().isEmpty) {
        scope.error(
          'PLUGIN_AGENT_PATH_INVALID',
          field,
          'An Agent manifest entry must be a non-empty path string.',
        );
        continue;
      }
      if (!entry.startsWith('./')) {
        scope.error(
          'PLUGIN_AGENT_PATH_INVALID',
          field,
          'An Agent manifest path must start with ./.',
        );
        continue;
      }
      final relative = entry.substring(2);
      if (!isSafePluginPackagePath(relative) || !relative.endsWith('.md')) {
        scope.error(
          'PLUGIN_AGENT_PATH_INVALID',
          field,
          'An Agent manifest path must be a safe .md file inside the package.',
        );
        continue;
      }
      if (!scope.contained(relative)) continue;
      final absolute = fileSystem.path.join(scope.root, relative);
      final type = fileSystem.typeSync(absolute, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        scope.error(
          'PLUGIN_AGENT_FILE_MISSING',
          relative,
          'The manifest-listed Agent file does not exist.',
        );
        continue;
      }
      if (fileSystem.typeSync(absolute) != FileSystemEntityType.file) {
        scope.error(
          'PLUGIN_AGENT_FILE_TYPE',
          relative,
          'The manifest-listed Agent path must be a regular file.',
        );
        continue;
      }
      final basename = fileSystem.path.basename(relative);
      candidates.add(
        _AgentCandidate(
          path: relative,
          layout: 'manifest',
          fallbackName: basename.substring(0, basename.length - 3),
          namespaceSegments: const <String>[],
        ),
      );
    }
    return candidates;
  }

  List<_AgentCandidate> _antigravityCandidates() {
    const agentsRoot = 'agents';
    final absolute = fileSystem.path.join(scope.root, agentsRoot);
    if (fileSystem.typeSync(absolute, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return const <_AgentCandidate>[];
    }
    if (!scope.contained(agentsRoot)) return const <_AgentCandidate>[];
    if (fileSystem.typeSync(absolute) != FileSystemEntityType.directory) {
      scope.error(
        'PLUGIN_AGENT_LAYOUT_INVALID',
        agentsRoot,
        'agents must be a directory when present.',
      );
      return const <_AgentCandidate>[];
    }

    final List<fslib.FileSystemEntity> children;
    try {
      children = fileSystem.directory(absolute).listSync(followLinks: false)
        ..sort((left, right) => left.path.compareTo(right.path));
    } on FileSystemException catch (exception) {
      throw MambaException(
        'The agents directory could not be listed: ${exception.message}',
      );
    }

    final candidates = <_AgentCandidate>[];
    for (final child in children) {
      final name = fileSystem.path.basename(child.path);
      final relative = '$agentsRoot/$name';
      final type = fileSystem.typeSync(child.path, followLinks: false);
      if (type == FileSystemEntityType.directory) {
        final marker = '$relative/agent.md';
        final markerAbsolute = fileSystem.path.join(child.path, 'agent.md');
        if (fileSystem.typeSync(markerAbsolute, followLinks: false) ==
            FileSystemEntityType.notFound) {
          scope.warning(
            'PLUGIN_AGENT_LAYOUT_INVALID',
            relative,
            'The Antigravity Agent directory has no lowercase agent.md.',
          );
          continue;
        }
        if (!scope.contained(marker)) continue;
        if (fileSystem.typeSync(markerAbsolute) != FileSystemEntityType.file) {
          scope.warning(
            'PLUGIN_AGENT_FILE_TYPE',
            marker,
            'agent.md is not a regular file.',
          );
          continue;
        }
        candidates.add(
          _AgentCandidate(
            path: marker,
            layout: 'directory',
            fallbackName: name,
            namespaceSegments: const <String>[],
          ),
        );
      } else if (name.endsWith('.md')) {
        if (!scope.contained(relative)) continue;
        if (fileSystem.typeSync(child.path) != FileSystemEntityType.file) {
          scope.warning(
            'PLUGIN_AGENT_FILE_TYPE',
            relative,
            'The Agent Markdown entry is not a regular file.',
          );
          continue;
        }
        candidates.add(
          _AgentCandidate(
            path: relative,
            layout: 'flat',
            fallbackName: name.substring(0, name.length - 3),
            namespaceSegments: const <String>[],
          ),
        );
      }
    }
    return candidates;
  }

  // -------------------------------------------------------------------------
  // Frontmatter

  _ParsedAgent _parseAndValidate(_AgentCandidate candidate) {
    final fields = _readFrontmatter(candidate.path);
    var declaredName = fields?['name'];
    if (fields != null) {
      switch (target) {
        case PluginTarget.claude:
          _validateClaudeFields(candidate.path, fields);
        case PluginTarget.antigravity:
          _validateAntigravityFields(candidate.path, fields);
        case PluginTarget.portable:
          break;
      }
    }

    // A missing or invalid Claude plugin name falls back to the filename;
    // Antigravity has no documented fallback, but the path-derived value keeps
    // inventory deterministic while the missing/invalid-name diagnostic carries
    // the schema failure.
    final validName =
        declaredName is String &&
        declaredName.isNotEmpty &&
        (target != PluginTarget.claude ||
            (declaredName.length <= 256 &&
                !declaredName.contains(':') &&
                !declaredName.startsWith('-')));
    final localName = validName ? declaredName : candidate.fallbackName;
    final effectiveName =
        target == PluginTarget.claude && candidate.namespaceSegments.isNotEmpty
        ? '${candidate.namespaceSegments.join(':')}:$localName'
        : localName;
    return _ParsedAgent(candidate, effectiveName);
  }

  Map<String, Object?>? _readFrontmatter(String relative) {
    final absolute = fileSystem.path.join(scope.root, relative);
    final List<int> bytes;
    try {
      final file = fileSystem.file(absolute).openSync();
      try {
        bytes = file.readSync(_maxAgentBytes + 1);
      } finally {
        file.closeSync();
      }
    } on FileSystemException catch (exception) {
      throw MambaException(
        'The Agent file $relative could not be read: ${exception.message}',
      );
    }
    if (bytes.length > _maxAgentBytes) {
      scope.error(
        'PLUGIN_AGENT_SIZE_LIMIT',
        relative,
        'The Agent file exceeds $_maxAgentBytes bytes.',
      );
      return null;
    }
    final String text;
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      scope.error(
        'PLUGIN_AGENT_UTF8',
        relative,
        'The Agent file is not valid UTF-8.',
      );
      return null;
    }

    final opening = RegExp(r'^---\r?\n').firstMatch(text);
    if (opening == null) {
      scope.error(
        'PLUGIN_AGENT_FRONTMATTER_MISSING',
        relative,
        'The Agent file must start with a YAML frontmatter delimiter.',
      );
      return null;
    }
    final closing = RegExp(
      r'^---\r?$',
      multiLine: true,
    ).firstMatch(text.substring(opening.end));
    if (closing == null) {
      scope.error(
        'PLUGIN_AGENT_FRONTMATTER_INVALID',
        relative,
        'The Agent YAML frontmatter has no closing delimiter.',
      );
      return null;
    }
    final yamlText = text.substring(opening.end, opening.end + closing.start);
    final Object? yaml;
    try {
      yaml = loadYaml(yamlText);
    } on YamlException {
      scope.error(
        'PLUGIN_AGENT_FRONTMATTER_INVALID',
        relative,
        'The Agent YAML frontmatter does not parse.',
      );
      return null;
    }
    if (yaml is! YamlMap) {
      scope.error(
        'PLUGIN_AGENT_FRONTMATTER_INVALID',
        relative,
        'The Agent YAML frontmatter must be a mapping.',
      );
      return null;
    }
    final fields = <String, Object?>{};
    for (final entry in yaml.entries) {
      if (entry.key is! String) {
        scope.error(
          'PLUGIN_AGENT_FRONTMATTER_INVALID',
          relative,
          'Agent frontmatter keys must be strings.',
        );
        return null;
      }
      fields[entry.key as String] = _yamlValue(entry.value);
    }
    return fields;
  }

  Object? _yamlValue(Object? value) => switch (value) {
    YamlMap() => <String, Object?>{
      for (final entry in value.entries)
        if (entry.key is String) entry.key as String: _yamlValue(entry.value),
    },
    YamlList() => [for (final item in value) _yamlValue(item)],
    _ => value,
  };

  // -------------------------------------------------------------------------
  // Claude schema

  static const _claudeIgnoredFields = <String>{
    'permissionMode',
    'hooks',
    'mcpServers',
    'initialPrompt',
  };
  static const _claudeKnownFields = <String>{
    'name',
    'description',
    'tools',
    'disallowedTools',
    'model',
    'permissionMode',
    'maxTurns',
    'autoCompactWindow',
    'skills',
    'mcpServers',
    'hooks',
    'memory',
    'background',
    'omitClaudeMd',
    'effort',
    'isolation',
    'color',
    'initialPrompt',
    'experimental',
  };

  void _validateClaudeFields(String path, Map<String, Object?> fields) {
    final name = fields['name'];
    if (fields.containsKey('name')) {
      if (name is! String) {
        _agentError(path, 'PLUGIN_AGENT_NAME_INVALID', 'name');
      } else if (name.length > 256 ||
          name.contains(':') ||
          name.startsWith('-') ||
          name.isEmpty) {
        _agentError(path, 'PLUGIN_AGENT_NAME_INVALID', 'name');
      }
    }
    if (!fields.containsKey('description')) {
      // Plugin fallback behavior for a missing description is not documented
      // as precisely as the standalone schema, so this remains advisory.
      scope.warning(
        'PLUGIN_AGENT_DESCRIPTION_MISSING',
        '$path:description',
        'The Claude plugin Agent has no description; plugin fallback behavior '
            'is not fully documented.',
      );
    } else if (fields['description'] is! String) {
      _agentError(path, 'PLUGIN_AGENT_DESCRIPTION_INVALID', 'description');
    }

    final keys = fields.keys.toList()..sort();
    for (final key in keys) {
      if (key == 'name' || key == 'description') continue;
      final value = fields[key];
      if (!_claudeKnownFields.contains(key)) {
        scope.warning(
          'PLUGIN_AGENT_UNKNOWN_FIELD',
          '$path:$key',
          'The Agent frontmatter field is not documented for Claude.',
        );
      } else if (_claudeIgnoredFields.contains(key)) {
        scope.warning(
          'PLUGIN_AGENT_FIELD_IGNORED',
          '$path:$key',
          'The field is documented as ignored for Claude plugin Agents.',
        );
        continue;
      }
      final invalid = switch (key) {
        'tools' || 'disallowedTools' || 'skills' => !_stringOrStringList(value),
        'model' => value is! String,
        'maxTurns' => value is! num || value < 1,
        'autoCompactWindow' => value is! num || value < 100000,
        'memory' =>
          value is! String ||
              !const {'user', 'project', 'local'}.contains(value),
        'background' || 'omitClaudeMd' => value is! bool,
        'effort' =>
          value is! String ||
              !const {'low', 'medium', 'high', 'xhigh', 'max'}.contains(value),
        'isolation' => value != 'worktree',
        'color' =>
          value is! String ||
              !const {
                'red',
                'blue',
                'green',
                'yellow',
                'purple',
                'orange',
                'pink',
                'cyan',
              }.contains(value),
        'experimental' => !_validClaudeExperimental(value),
        _ => false,
      };
      if (invalid) _agentError(path, 'PLUGIN_AGENT_FIELD_INVALID', key);
    }
  }

  bool _validClaudeExperimental(Object? value) {
    if (value is! Map<String, Object?>) return false;
    final cacheTtl = value['cacheTtl'];
    return cacheTtl == null || cacheTtl == '5m' || cacheTtl == '1h';
  }

  bool _stringOrStringList(Object? value) {
    if (value is String) return true;
    return value is List && value.every((item) => item is String);
  }

  // -------------------------------------------------------------------------
  // Antigravity schema

  static const _antigravityKnownFields = <String>{
    'name',
    'description',
    'tools',
    'excludeDefaultComponents',
    'mainAgent',
    'subagent',
    'model',
    'commandExecutionPolicy',
    'mcpServers',
    'skills',
    'plugins',
    'rules',
    'agents',
    'hooks',
    'inheritMcp',
    'inheritCustomizations',
  };

  void _validateAntigravityFields(String path, Map<String, Object?> fields) {
    if (!fields.containsKey('name')) {
      _agentError(path, 'PLUGIN_AGENT_NAME_MISSING', 'name');
    } else if (fields['name'] is! String ||
        (fields['name'] as String).isEmpty) {
      _agentError(path, 'PLUGIN_AGENT_NAME_INVALID', 'name');
    }
    if (!fields.containsKey('description')) {
      _agentError(path, 'PLUGIN_AGENT_DESCRIPTION_MISSING', 'description');
    } else if (fields['description'] is! String) {
      _agentError(path, 'PLUGIN_AGENT_DESCRIPTION_INVALID', 'description');
    }

    final keys = fields.keys.toList()..sort();
    for (final key in keys) {
      if (key == 'name' || key == 'description') continue;
      final value = fields[key];
      if (!_antigravityKnownFields.contains(key)) {
        scope.warning(
          'PLUGIN_AGENT_UNKNOWN_FIELD',
          '$path:$key',
          'The Agent frontmatter field is not documented for Antigravity.',
        );
        continue;
      }
      final invalid = switch (key) {
        'tools' ||
        'skills' ||
        'plugins' ||
        'rules' ||
        'agents' ||
        'hooks' => value is! List || !value.every((item) => item is String),
        'excludeDefaultComponents' ||
        'mainAgent' ||
        'subagent' ||
        'inheritMcp' ||
        'inheritCustomizations' => value is! bool,
        'model' =>
          value is! String ||
              !const {'inherit', 'flash_lite', 'flash', 'pro'}.contains(value),
        'commandExecutionPolicy' =>
          value is! String ||
              !const {'off', 'auto', 'eager', 'sandbox'}.contains(value),
        'mcpServers' =>
          value is! List ||
              !value.every((item) => item is Map<String, Object?>),
        _ => false,
      };
      if (invalid) _agentError(path, 'PLUGIN_AGENT_FIELD_INVALID', key);
    }
  }

  void _agentError(String path, String code, String field) => scope.error(
    code,
    '$path:$field',
    'The Agent frontmatter field violates the documented schema.',
  );

  // -------------------------------------------------------------------------
  // Duplicates

  void _diagnoseDuplicates(List<_ParsedAgent> agents) {
    final byLowercase = <String, List<_ParsedAgent>>{};
    for (final agent in agents) {
      byLowercase
          .putIfAbsent(agent.effectiveName.toLowerCase(), () => [])
          .add(agent);
    }
    final duplicateDiagnostics = <_ParsedAgent>[];
    for (final group in byLowercase.values) {
      if (group.length < 2) continue;
      duplicateDiagnostics.addAll(group.skip(1));
    }
    duplicateDiagnostics.sort(
      (left, right) => left.candidate.path.compareTo(right.candidate.path),
    );
    for (final agent in duplicateDiagnostics) {
      final first = byLowercase[agent.effectiveName.toLowerCase()]!.first;
      final exact = first.effectiveName == agent.effectiveName;
      scope.error(
        exact
            ? 'PLUGIN_AGENT_DUPLICATE_NAME'
            : 'PLUGIN_AGENT_DUPLICATE_NAME_CASE',
        agent.candidate.path,
        exact ? 'The effective Agent name is declared more than once.' : 'The effective Agent name differs from another Agent only by case.',
      );
    }
  }
}

final class _AgentCandidate {
  const _AgentCandidate({
    required this.path,
    required this.layout,
    required this.fallbackName,
    required this.namespaceSegments,
  });

  final String path;
  final String layout;
  final String fallbackName;
  final List<String> namespaceSegments;
}

final class _ParsedAgent {
  const _ParsedAgent(this.candidate, this.effectiveName);

  final _AgentCandidate candidate;
  final String effectiveName;
}
