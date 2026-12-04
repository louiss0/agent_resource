import 'dart:convert';

import 'package:mamba/mamba.dart';

import '../mcp/mcp_types.dart';
import 'plugin_package_source.dart';
import 'plugin_target.dart';

/// One file in an emitted plugin package.
final class PluginPackageFile {
  const PluginPackageFile({required this.path, required this.bytes});

  /// The package-relative path using `/` separators.
  final String path;

  /// The exact file content.
  final List<int> bytes;
}

/// The deterministic file tree emitted for one [PluginTarget].
final class PluginEmittedPackage {
  new({required this.target, required List<PluginPackageFile> files})
    : files = List<PluginPackageFile>.unmodifiable(files);

  /// The target the tree was emitted for.
  final PluginTarget target;

  /// Every emitted file, sorted by package-relative path.
  final List<PluginPackageFile> files;
}

/// Turns the authored core ([PluginPackageSource]) into one target's exact
/// package file tree.
///
/// JSON documents are serialized with two-space indentation, a trailing
/// newline, and fixed key order: the manifest carries `$schema` first, then
/// the metadata keys in authored order with unset keys absent; the MCP file
/// carries `$schema` (portable only) then `mcpServers`. The same authored
/// Skills and MCP entries produce identical `skills/` bytes for every
/// target, while the manifest and MCP envelopes follow each target's
/// documented shape.
///
/// Emission refuses — with [MambaException] exit code 2 — anything the
/// selected target cannot express: a manifest name outside the target's
/// grammar, a `cwd` for `claude` (no documented `.mcp.json` equivalent),
/// transport-inconsistent server fields, missing required transport
/// fields, duplicate Skill or server names, a Skill without `SKILL.md`,
/// and any package path that could escape the package root.
final class const PluginPackageEmitter() {
  /// Emits the package tree for [source] under [target].
  PluginEmittedPackage emit(PluginPackageSource source, PluginTarget target) {
    final descriptor = PluginTargetDescriptor.of(target);
    final nameError = descriptor.nameError(source.metadata.name);
    if (nameError != null) {
      throw MambaException(nameError, exitCode: 2);
    }

    final files = <PluginPackageFile>[
      PluginPackageFile(
        path: descriptor.manifestPath,
        bytes: _manifestBytes(descriptor, source.metadata),
      ),
      ..._skillFiles(source.skills),
      if (source.mcpServers.isNotEmpty)
        PluginPackageFile(
          path: descriptor.mcpFileName,
          bytes: _mcpBytes(descriptor, source.mcpServers),
        ),
      ..._supportingFiles(source.supportingFiles),
    ]..sort((left, right) => left.path.compareTo(right.path));
    final seen = <String>{};
    for (final file in files) {
      if (!seen.add(file.path)) {
        throw _invalid('The package path "${file.path}" is emitted twice.');
      }
    }
    return PluginEmittedPackage(target: target, files: files);
  }

  // -------------------------------------------------------------------------
  // Manifest

  List<int> _manifestBytes(
    PluginTargetDescriptor descriptor,
    PluginMetadata metadata,
  ) {
    final author = metadata.author;
    return _jsonBytes(<String, Object?>{
      r'$schema': descriptor.manifestSchema,
      'name': metadata.name,
      if (metadata.version != null) 'version': metadata.version,
      if (metadata.description != null) 'description': metadata.description,
      if (author != null)
        'author': <String, Object?>{
          'name': author.name,
          if (author.email != null) 'email': author.email,
          if (author.url != null) 'url': author.url,
        },
      if (metadata.homepage != null) 'homepage': metadata.homepage,
      if (metadata.repository != null) 'repository': metadata.repository,
      if (metadata.license != null) 'license': metadata.license,
      if (metadata.keywords != null) 'keywords': metadata.keywords,
    });
  }

  // -------------------------------------------------------------------------
  // Skills

  List<PluginPackageFile> _skillFiles(List<PluginSkill> skills) {
    final files = <PluginPackageFile>[];
    final names = <String>{};
    for (final skill in skills) {
      _requireName(skill.name, 'skill name');
      if (!names.add(skill.name)) {
        throw _invalid('The skill name "${skill.name}" is declared twice.');
      }
      if (!skill.files.containsKey('SKILL.md')) {
        throw _invalid(
          'The skill "${skill.name}" has no SKILL.md at its root.',
        );
      }
      for (final MapEntry(:key, :value) in skill.files.entries) {
        _requirePath(key, 'skill file path');
        files.add(
          PluginPackageFile(path: 'skills/${skill.name}/$key', bytes: value),
        );
      }
    }
    return files;
  }

  // -------------------------------------------------------------------------
  // Supporting files

  /// Emits relocated supporting files at their package-relative paths. The
  /// same path safety rule as Skill files applies; the emitted-path
  /// uniqueness check in [emit] catches any collision.
  List<PluginPackageFile> _supportingFiles(
    List<PluginSupportingFile> supportingFiles,
  ) {
    final files = <PluginPackageFile>[];
    for (final file in supportingFiles) {
      _requirePath(file.path, 'supporting file path');
      files.add(PluginPackageFile(path: file.path, bytes: file.bytes));
    }
    return files;
  }

  // -------------------------------------------------------------------------
  // MCP

  List<int> _mcpBytes(
    PluginTargetDescriptor descriptor,
    List<PluginMcpServer> servers,
  ) {
    final entries = <String, Object?>{};
    for (final server in servers) {
      if (server.name.isEmpty) {
        throw _invalid('An MCP server name must not be empty.');
      }
      if (entries.containsKey(server.name)) {
        throw _invalid(
          'The MCP server name "${server.name}" is declared twice.',
        );
      }
      entries[server.name] = _mcpEntry(descriptor, server);
    }
    return _jsonBytes(<String, Object?>{
      if (descriptor.mcpSchema != null) r'$schema': descriptor.mcpSchema,
      'mcpServers': entries,
    });
  }

  Map<String, Object?> _mcpEntry(
    PluginTargetDescriptor descriptor,
    PluginMcpServer server,
  ) => switch (server.transport) {
    McpTransport.stdio => _stdioEntry(descriptor, server),
    McpTransport.http => _httpEntry(descriptor, server),
  };

  Map<String, Object?> _stdioEntry(
    PluginTargetDescriptor descriptor,
    PluginMcpServer server,
  ) {
    if (server.url != null || server.headers.isNotEmpty) {
      throw _invalid(
        'The stdio server "${server.name}" carries remote-only fields.',
      );
    }
    final command = server.command;
    if (command == null || command.isEmpty) {
      throw _invalid('The stdio server "${server.name}" has no command.');
    }
    final entry = <String, Object?>{};
    // Antigravity entries carry no `type` member; transport is inferred
    // from the transport keys.
    if (descriptor.target != PluginTarget.antigravity) {
      entry['type'] = 'stdio';
    }
    entry['command'] = command;
    if (server.args.isNotEmpty) entry['args'] = server.args;
    if (server.env.isNotEmpty) entry['env'] = server.env;
    final cwd = server.cwd;
    if (cwd != null) {
      if (descriptor.target == PluginTarget.claude) {
        throw _invalid(
          'The stdio server "${server.name}" sets cwd, which has no '
          'documented .mcp.json equivalent for claude.',
        );
      }
      entry['cwd'] = cwd;
    }
    return entry;
  }

  Map<String, Object?> _httpEntry(
    PluginTargetDescriptor descriptor,
    PluginMcpServer server,
  ) {
    if (server.command != null ||
        server.args.isNotEmpty ||
        server.env.isNotEmpty ||
        server.cwd != null) {
      throw _invalid(
        'The http server "${server.name}" carries stdio-only fields.',
      );
    }
    final url = server.url;
    if (url == null || url.isEmpty) {
      throw _invalid('The http server "${server.name}" has no url.');
    }
    final entry = <String, Object?>{};
    switch (descriptor.target) {
      case PluginTarget.portable:
        // `streamable-http` is the portable contract's modern remote
        // transport; `sse` is its legacy variant.
        entry['type'] = 'streamable-http';
        entry['url'] = url;
      case PluginTarget.claude:
        // Claude's generic remote type, which may fall back to SSE.
        entry['type'] = 'http';
        entry['url'] = url;
      case PluginTarget.antigravity:
        // The harness's canonical endpoint key; `type` is not a recognized
        // mcp_config.json member.
        entry['serverUrl'] = url;
    }
    if (server.headers.isNotEmpty) entry['headers'] = server.headers;
    return entry;
  }

  // -------------------------------------------------------------------------
  // Shared helpers

  static List<int> _jsonBytes(Object? value) =>
      utf8.encode('${const JsonEncoder.withIndent('  ').convert(value)}\n');

  static MambaException _invalid(String message) =>
      MambaException(message, exitCode: 2);

  /// Rejects [name] when it is not a single safe package path segment.
  static void _requireName(String name, String what) {
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        name.contains('/') ||
        _unsafePathCharacters.hasMatch(name)) {
      throw _invalid('$what is not a safe package path segment.');
    }
  }

  /// Rejects [path] unless every `/`-separated segment is a safe, creatable
  /// package path component that cannot escape the package root.
  static void _requirePath(String path, String what) {
    if (path.isEmpty || _unsafePathCharacters.hasMatch(path)) {
      throw _invalid('$what is not a safe package path.');
    }
    for (final segment in path.split('/')) {
      if (segment.isEmpty || segment == '.' || segment == '..') {
        throw _invalid('$what is not a safe package path.');
      }
    }
  }
}

/// Path characters that are unsafe or uncreatable on a supported platform:
/// separators handled separately, Windows-reserved characters, and control
/// characters.
final _unsafePathCharacters = RegExp(r'[<>:"|?*\\\x00-\x1f\x7f]');
