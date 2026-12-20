import 'dart:convert';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;

import '../mcp/mcp_types.dart';
import 'plugin_package_source.dart';

/// A validation, mapping, or collision error produced while importing MCP servers.
final class PluginMcpImportException implements Exception {
  const PluginMcpImportException(this.message, {this.exitCode = 4});

  final String message;
  final int exitCode;

  @override
  String toString() => message;
}

/// One imported MCP server paired with its source provenance for run reporting.
final class PluginImportedMcpServer {
  const PluginImportedMcpServer({
    required this.server,
    required this.sourcePath,
  });

  final PluginMcpServer server;
  final String sourcePath;

  String get name => server.name;
}

final _credentialKeyPattern = RegExp(
  r'(token|secret|password|api[_-]?key|authorization|cookie|bearer|private[_-]?key)',
  caseSensitive: false,
);

/// Reads an MCP configuration document and returns its `mcpServers` map.
Map<String, Map<String, Object?>> parsePluginMcpDocument(
  String rawJson, {
  required String sourceLabel,
}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(rawJson);
  } on FormatException {
    throw PluginMcpImportException(
      '--import-mcp "$sourceLabel": invalid JSON syntax.',
    );
  }
  if (decoded is! Map) {
    throw PluginMcpImportException(
      '--import-mcp "$sourceLabel": expected a JSON object.',
    );
  }
  final serversNode = decoded['mcpServers'];
  if (serversNode is! Map) {
    throw PluginMcpImportException(
      '--import-mcp "$sourceLabel": missing "mcpServers" JSON object.',
    );
  }
  final result = <String, Map<String, Object?>>{};
  for (final entry in serversNode.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key is! String || value is! Map) {
      throw PluginMcpImportException(
        '--import-mcp "$sourceLabel": "mcpServers" must map string keys to JSON objects.',
      );
    }
    result[key] = <String, Object?>{
      for (final field in value.entries)
        if (field.key is String) field.key as String: field.value,
    };
  }
  return result;
}

/// Loads one exact keyed MCP server entry from a local config file.
///
/// In non-interactive mode, omitting [entryKey] on a multi-key document fails
/// with a diagnostic naming the selection decision required.
PluginImportedMcpServer loadLocalMcpServer(
  String filePath, {
  String? entryKey,
  fslib.FileSystem fileSystem = const local.LocalFileSystem(),
}) {
  final canonical = fileSystem.path.canonicalize(filePath.trim());
  final file = fileSystem.file(canonical);
  if (!file.existsSync()) {
    throw PluginMcpImportException(
      '--import-mcp path "$filePath" does not exist.',
    );
  }
  final document = parsePluginMcpDocument(
    file.readAsStringSync(),
    sourceLabel: filePath,
  );
  if (document.isEmpty) {
    throw PluginMcpImportException(
      '--import-mcp "$filePath" defines no servers in "mcpServers".',
    );
  }
  final String selectedKey;
  if (entryKey != null) {
    if (!document.containsKey(entryKey)) {
      throw PluginMcpImportException(
        '--import-mcp "$filePath": server key "$entryKey" not found.',
      );
    }
    selectedKey = entryKey;
  } else if (document.length == 1) {
    selectedKey = document.keys.single;
  } else {
    final keys = document.keys.toList()..sort();
    throw PluginMcpImportException(
      '--import-mcp "$filePath" is a multi-key MCP document (${keys.join(', ')}). '
      'Selection decision required: specify a key fragment (#<server-key>) or '
      'run interactively to select explicitly.',
    );
  }
  return PluginImportedMcpServer(
    server: convertPluginMcpEntry(
      key: selectedKey,
      raw: document[selectedKey]!,
      sourceLabel: '$filePath#$selectedKey',
    ),
    sourcePath: '$canonical#$selectedKey',
  );
}

/// Converts one raw MCP entry into a canonical [PluginMcpServer] under the
/// strict lossless-or-refuse posture. Credentials are never copied.
PluginMcpServer convertPluginMcpEntry({
  required String key,
  required Map<String, Object?> raw,
  required String sourceLabel,
}) {
  const allowedKeys = <String>{
    'command',
    'args',
    'env',
    'cwd',
    'url',
    'headers',
    'type',
    'transport',
  };
  for (final field in raw.keys) {
    if (!allowedKeys.contains(field)) {
      throw PluginMcpImportException(
        '--import-mcp "$sourceLabel": unrepresentable field "$field" refused '
        '(no documented portable equivalent).',
      );
    }
  }
  final command = raw['command'];
  final url = raw['url'];
  final isHttp = url is String;
  final isStdio = command is String;
  if (isHttp == isStdio) {
    throw PluginMcpImportException(
      '--import-mcp "$sourceLabel": entry must specify exactly one of "command" '
      '(stdio) or "url" (http).',
    );
  }

  Map<String, String> readSafeMap(String fieldName) {
    final node = raw[fieldName];
    if (node == null) return const <String, String>{};
    if (node is! Map) {
      throw PluginMcpImportException(
        '--import-mcp "$sourceLabel": field "$fieldName" must be an object of strings.',
      );
    }
    final result = <String, String>{};
    for (final entry in node.entries) {
      if (entry.key is! String || entry.value is! String) {
        throw PluginMcpImportException(
          '--import-mcp "$sourceLabel": field "$fieldName" must map strings to strings.',
        );
      }
      final k = entry.key as String;
      if (_credentialKeyPattern.hasMatch(k)) {
        throw PluginMcpImportException(
          '--import-mcp "$sourceLabel": credential-like field "$fieldName.$k" '
          'refused; credentials are never imported.',
        );
      }
      result[k] = entry.value as String;
    }
    return result;
  }

  if (isStdio) {
    final argsNode = raw['args'];
    final args = <String>[];
    if (argsNode != null) {
      if (argsNode is! List || argsNode.any((e) => e is! String)) {
        throw PluginMcpImportException(
          '--import-mcp "$sourceLabel": field "args" must be an array of strings.',
        );
      }
      args.addAll(argsNode.cast<String>());
    }
    final cwd = raw['cwd'];
    if (cwd != null && cwd is! String) {
      throw PluginMcpImportException(
        '--import-mcp "$sourceLabel": field "cwd" must be a string.',
      );
    }
    return PluginMcpServer(
      name: key,
      transport: McpTransport.stdio,
      command: command,
      args: args,
      env: readSafeMap('env'),
      cwd: cwd as String?,
    );
  }

  return PluginMcpServer(
    name: key,
    transport: McpTransport.http,
    url: url as String,
    headers: readSafeMap('headers'),
  );
}

/// Checks exact-key MCP duplicate collisions across [imported] and [freshNames].
void throwIfPluginMcpCollisions({
  required List<PluginImportedMcpServer> imported,
  required List<String> freshNames,
}) {
  final seen = <String>{};
  for (final entry in imported) {
    if (!seen.add(entry.name)) {
      throw PluginMcpImportException(
        'MCP import collision (import vs import): duplicate server key '
        '"${entry.name}". Deselect one of the conflicting --import-mcp flags.',
      );
    }
  }
  for (final fresh in freshNames) {
    if (seen.contains(fresh)) {
      throw PluginMcpImportException(
        'MCP collision (fresh vs import): fresh server "$fresh" collides with '
        'imported server "$fresh".',
      );
    }
  }
}
