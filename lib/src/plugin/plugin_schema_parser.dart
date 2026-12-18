import 'dart:convert';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;

import '../mcp/mcp_types.dart';
import 'plugin_creation_setup.dart';
import 'plugin_package_paths.dart';
import 'plugin_resource_authoring.dart';
import 'plugin_target.dart';

/// A usage-level error produced while parsing or validating `--schema` JSON
/// resource flags.
final class PluginSchemaParseException implements Exception {
  const PluginSchemaParseException(this.message, {this.exitCode = 4});

  /// Human-readable, redacted error message naming the flag, occurrence, and
  /// rule violated.
  final String message;

  /// Usage-error exit code.
  final int exitCode;

  @override
  String toString() => message;
}

/// Parsed schema-mode resources ready for package emission and publication.
final class PluginParsedSchemaResources {
  PluginParsedSchemaResources({
    required List<PluginAuthoredSkill> skills,
    required List<PluginAuthoredAgent> agents,
    required List<PluginMcpServer> mcpServers,
  }) : skills = List<PluginAuthoredSkill>.unmodifiable(skills),
       agents = List<PluginAuthoredAgent>.unmodifiable(agents),
       mcpServers = List<PluginMcpServer>.unmodifiable(mcpServers);

  final List<PluginAuthoredSkill> skills;
  final List<PluginAuthoredAgent> agents;
  final List<PluginMcpServer> mcpServers;
}

/// Parses and validates `--schema` JSON object occurrences for `--skill`,
/// `--agent`, and `--mcp` against the cross-target authoring contract.
final class PluginSchemaParser {
  PluginSchemaParser({
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    PluginResourceAuthoring? authoring,
  }) : _authoring =
           authoring ?? PluginResourceAuthoring(fileSystem: fileSystem);

  final PluginResourceAuthoring _authoring;

  static const _skillKeys = <String>{
    'name',
    'description',
    'body',
    'modelInvocable',
    'scriptFiles',
    'referenceFiles',
    'assetFiles',
  };

  static const _agentKeys = <String>{
    'name',
    'description',
    'body',
    'tools',
  };

  static const _mcpKeys = <String>{
    'name',
    'transport',
    'command',
    'args',
    'env',
    'cwd',
    'url',
    'headers',
  };

  /// Parses all resource JSON strings for [target].
  PluginParsedSchemaResources parse({
    required PluginTarget target,
    required List<String> skillJsonList,
    required List<String> agentJsonList,
    required List<String> mcpJsonList,
  }) {
    if (!pluginCreationTargetSupportsAgents(target) &&
        agentJsonList.isNotEmpty) {
      throw const PluginSchemaParseException(
        'The generic target does not support Agent resources.',
      );
    }

    final skills = <PluginAuthoredSkill>[];
    for (var index = 0; index < skillJsonList.length; index++) {
      skills.add(_parseSkill(skillJsonList[index], occurrence: index + 1));
    }

    final agents = <PluginAuthoredAgent>[];
    for (var index = 0; index < agentJsonList.length; index++) {
      agents.add(
        _parseAgent(agentJsonList[index], target: target, occurrence: index + 1),
      );
    }

    final mcpServers = <PluginMcpServer>[];
    for (var index = 0; index < mcpJsonList.length; index++) {
      mcpServers.add(
        _parseMcp(mcpJsonList[index], target: target, occurrence: index + 1),
      );
    }

    return PluginParsedSchemaResources(
      skills: skills,
      agents: agents,
      mcpServers: mcpServers,
    );
  }

  PluginAuthoredSkill _parseSkill(String raw, {required int occurrence}) {
    final context = '--skill #$occurrence';
    final map = _decodeObject(raw, context: context, allowedKeys: _skillKeys);
    final name = _requireSafeResourceName(
      map,
      context: context,
      noun: 'Skill',
      pathDerived: true,
    );
    final description = _requireString(map, 'description', context: context);
    final body = _requireString(map, 'body', context: context);
    final modelInvocable = _optionalBool(
      map,
      'modelInvocable',
      context: context,
      defaultValue: false,
    );
    final scriptFiles = _optionalStringList(
      map,
      'scriptFiles',
      context: context,
      requireNonblankElements: true,
    );
    final referenceFiles = _optionalStringList(
      map,
      'referenceFiles',
      context: context,
      requireNonblankElements: true,
    );
    final assetFiles = _optionalStringList(
      map,
      'assetFiles',
      context: context,
      requireNonblankElements: true,
    );

    final resolution = _authoring.resolveSkill(
      PluginCreationResourceName(
        type: PluginCreationResourceType.skill,
        name: name,
        committed: true,
      ),
      PluginSkillAuthoringAnswers(
        description: description,
        body: body,
        scriptFilePaths: scriptFiles,
        referenceFilePaths: referenceFiles,
        assetFilePaths: assetFiles,
        modelInvocable: modelInvocable,
      ),
    );
    return _requireAccepted(resolution, context: context);
  }

  PluginAuthoredAgent _parseAgent(
    String raw, {
    required PluginTarget target,
    required int occurrence,
  }) {
    final context = '--agent #$occurrence';
    final map = _decodeObject(raw, context: context, allowedKeys: _agentKeys);
    final name = _requireSafeResourceName(
      map,
      context: context,
      noun: 'Agent',
      pathDerived: true,
    );
    final description = _requireString(map, 'description', context: context);
    final body = _requireString(map, 'body', context: context);
    final tools = _optionalStringList(
      map,
      'tools',
      context: context,
      requireNonblankElements: true,
    );

    final resolution = _authoring.resolveAgentStructured(
      PluginCreationResourceName(
        type: PluginCreationResourceType.agent,
        name: name,
        committed: true,
      ),
      target,
      description: description,
      body: body,
      tools: tools,
    );
    return _requireAccepted(resolution, context: context);
  }

  PluginMcpServer _parseMcp(
    String raw, {
    required PluginTarget target,
    required int occurrence,
  }) {
    final context = '--mcp #$occurrence';
    final map = _decodeObject(raw, context: context, allowedKeys: _mcpKeys);
    final name = _requireSafeResourceName(
      map,
      context: context,
      noun: 'MCP server',
      pathDerived: false,
    );
    final transport = _requireString(map, 'transport', context: context);
    final resource = PluginCreationResourceName(
      type: PluginCreationResourceType.mcpServer,
      name: name,
      committed: true,
    );

    if (transport == McpTransport.stdio.wireName) {
      for (final forbidden in const <String>['url', 'headers']) {
        if (map.containsKey(forbidden)) {
          throw PluginSchemaParseException(
            '$context: stdio MCP server must not contain "$forbidden".',
          );
        }
      }
      final command = _requireString(map, 'command', context: context);
      final args = _optionalStringList(
        map,
        'args',
        context: context,
        requireNonblankElements: false,
      );
      final env = _optionalStringMap(map, 'env', context: context);
      final cwd = _optionalString(map, 'cwd', context: context);
      final resolution = _authoring.resolveStdioMcpStructured(
        resource,
        target,
        command: command,
        args: args,
        env: env,
        cwd: cwd,
      );
      return _requireAccepted(resolution, context: context);
    }

    if (transport == McpTransport.http.wireName) {
      for (final forbidden in const <String>['command', 'args', 'env', 'cwd']) {
        if (map.containsKey(forbidden)) {
          throw PluginSchemaParseException(
            '$context: HTTP MCP server must not contain "$forbidden".',
          );
        }
      }
      final url = _requireString(map, 'url', context: context);
      final headers = _optionalStringMap(map, 'headers', context: context);
      final resolution = _authoring.resolveHttpMcpStructured(
        resource,
        url: url,
        headers: headers,
      );
      return _requireAccepted(resolution, context: context);
    }

    throw PluginSchemaParseException(
      '$context: field "transport" must be "${McpTransport.stdio.wireName}" '
      'or "${McpTransport.http.wireName}".',
    );
  }

  Map<String, Object?> _decodeObject(
    String raw, {
    required String context,
    required Set<String> allowedKeys,
  }) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      throw PluginSchemaParseException(
        '$context: invalid JSON syntax; expected one JSON object.',
      );
    }
    if (decoded is! Map) {
      throw PluginSchemaParseException(
        '$context: expected a JSON object, got ${_jsonKind(decoded)}.',
      );
    }
    final result = <String, Object?>{};
    for (final entry in decoded.entries) {
      final key = entry.key;
      if (key is! String) {
        throw PluginSchemaParseException(
          '$context: JSON object keys must be strings.',
        );
      }
      if (!allowedKeys.contains(key)) {
        throw PluginSchemaParseException(
          '$context: unknown field "$key".',
        );
      }
      if (entry.value == null) {
        throw PluginSchemaParseException(
          '$context: field "$key" must not be null; omit optional fields instead.',
        );
      }
      result[key] = entry.value;
    }
    return result;
  }

  String _requireSafeResourceName(
    Map<String, Object?> map, {
    required String context,
    required String noun,
    required bool pathDerived,
  }) {
    final rawName = _requireString(map, 'name', context: context);
    final name = rawName.trim();
    if (name.isEmpty) {
      throw PluginSchemaParseException(
        '$context: field "name" ($noun) must not be blank.',
      );
    }
    if (pathDerived && !isSafePluginPackagePathSegment(name)) {
      throw PluginSchemaParseException(
        '$context: field "name" ($noun) must be a single safe package path segment.',
      );
    }
    return name;
  }

  String _requireString(
    Map<String, Object?> map,
    String key, {
    required String context,
  }) {
    if (!map.containsKey(key)) {
      throw PluginSchemaParseException(
        '$context: missing required field "$key".',
      );
    }
    final value = map[key];
    if (value is! String) {
      throw PluginSchemaParseException(
        '$context: field "$key" must be a string.',
      );
    }
    _requireUnicode(value, '$context: field "$key"');
    return value;
  }

  String? _optionalString(
    Map<String, Object?> map,
    String key, {
    required String context,
  }) {
    if (!map.containsKey(key)) return null;
    final value = map[key];
    if (value is! String) {
      throw PluginSchemaParseException(
        '$context: field "$key" must be a string.',
      );
    }
    _requireUnicode(value, '$context: field "$key"');
    return value;
  }

  bool _optionalBool(
    Map<String, Object?> map,
    String key, {
    required String context,
    required bool defaultValue,
  }) {
    if (!map.containsKey(key)) return defaultValue;
    final value = map[key];
    if (value is! bool) {
      throw PluginSchemaParseException(
        '$context: field "$key" must be a boolean.',
      );
    }
    return value;
  }

  List<String> _optionalStringList(
    Map<String, Object?> map,
    String key, {
    required String context,
    required bool requireNonblankElements,
  }) {
    if (!map.containsKey(key)) return const <String>[];
    final value = map[key];
    if (value is! List) {
      throw PluginSchemaParseException(
        '$context: field "$key" must be an array of strings.',
      );
    }
    final result = <String>[];
    for (var i = 0; i < value.length; i++) {
      final element = value[i];
      if (element is! String) {
        throw PluginSchemaParseException(
          '$context: field "$key"[$i] must be a string.',
        );
      }
      if (requireNonblankElements && element.trim().isEmpty) {
        throw PluginSchemaParseException(
          '$context: field "$key"[$i] must not be blank.',
        );
      }
      _requireUnicode(element, '$context: field "$key"[$i]');
      result.add(element);
    }
    return result;
  }

  Map<String, String> _optionalStringMap(
    Map<String, Object?> map,
    String key, {
    required String context,
  }) {
    if (!map.containsKey(key)) return const <String, String>{};
    final value = map[key];
    if (value is! Map) {
      throw PluginSchemaParseException(
        '$context: field "$key" must be a JSON object mapping strings to strings.',
      );
    }
    final result = <String, String>{};
    for (final entry in value.entries) {
      final entryKey = entry.key;
      final entryValue = entry.value;
      if (entryKey is! String || entryValue is! String) {
        throw PluginSchemaParseException(
          '$context: field "$key" must map string keys to string values.',
        );
      }
      _requireUnicode(entryKey, '$context: field "$key" key');
      _requireUnicode(entryValue, '$context: field "$key" value');
      result[entryKey] = entryValue;
    }
    return result;
  }

  T _requireAccepted<T>(
    PluginResourceAuthoringResolution<T> resolution, {
    required String context,
  }) {
    if (resolution is PluginResourceAuthoringAccepted<T>) {
      return resolution.value;
    }
    final rejected = resolution as PluginResourceAuthoringRejected<T>;
    final buffer = StringBuffer('$context:');
    for (final issue in rejected.issues) {
      buffer.write('\n  [${issue.code}] ${issue.label}: ${issue.message}');
    }
    throw PluginSchemaParseException(buffer.toString());
  }

  /// Whether [value] contains an unpaired UTF-16 surrogate. `String.runes`
  /// yields supplementary code points for valid pairs, so any rune inside
  /// the surrogate range is necessarily lone and cannot encode as UTF-8.
  static bool _hasLoneSurrogate(String value) => value.runes.any(
    (rune) => rune >= 0xD800 && rune <= 0xDFFF,
  );

  static void _requireUnicode(String value, String where) {
    if (_hasLoneSurrogate(value)) {
      throw PluginSchemaParseException('$where must be valid Unicode text.');
    }
  }

  static String _jsonKind(Object? value) {
    if (value == null) return 'null';
    if (value is List) return 'array';
    if (value is num) return 'number';
    if (value is bool) return 'boolean';
    if (value is String) return 'string';
    return value.runtimeType.toString();
  }
}
