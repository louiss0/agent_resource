import 'dart:io'
    show FileSystemEntityType, FileSystemException, InternetAddress;

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../validation/validation_diagnostics.dart';
import 'plugin_package_validation.dart';
import 'portable_plugin_package_report.dart';

const _manifestStringFields = {
  'version',
  'description',
  'homepage',
  'repository',
  'license',
};
const _manifestFields = {
  r'$schema',
  'name',
  ..._manifestStringFields,
  'author',
  'keywords',
  'extensions',
};
const _authorFields = {'name', 'email', 'url'};
const _mcpFields = {r'$schema', 'mcpServers'};
const _stdioFields = {'type', 'command', 'args', 'env', 'cwd'};
const _remoteFields = {'type', 'url', 'headers'};
const _reservedEnvironmentNames = {'PLUGIN_ROOT', 'PLUGIN_DATA'};

final _pluginName = RegExp(
  r'^(?!.*(?:--|\.\.))[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$',
);

/// Whether [name] satisfies the portable manifest-name grammar: 1-64
/// lowercase ASCII letters, digits, hyphens or periods, starting and
/// ending alphanumeric, with no "--" or "..".
bool isPortablePluginManifestName(String name) =>
    name.length <= 64 && _pluginName.hasMatch(name);

final _extensionNamespace = RegExp(
  r'^[A-Za-z](?:[A-Za-z0-9-]*[A-Za-z0-9])?'
  r'(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+$',
);
final _agentPluginsSchema = RegExp(
  r'^https://agent-plugins\.org/schemas/([^/]+)/(plugin|mcp)\.schema\.json$',
);
final _headerName = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");

/// Decides whether one directory is an intact Agent Plugins 1.0.0 Portable
/// Plugin package before anything is written.
///
/// The validator only reads: it inspects root `plugin.json`, the immediate
/// `skills/<skill>/SKILL.md` children, optional root `mcp.json`, the
/// manifest `extensions` namespaces and top-level extension directories, and
/// checks that every package path, including through links, stays inside the
/// filesystem-resolved package root. It never executes package content and
/// never interprets extension data.
final class const PortablePluginPackageValidator({
  final fslib.FileSystem fileSystem = const local.LocalFileSystem(),
}) {
  /// Validates [packageRoot] and returns a typed report.
  ///
  /// Package problems become diagnostics; only a blank path is refused.
  PortablePluginPackageReport validate(String packageRoot) {
    if (packageRoot.trim().isEmpty) {
      throw MambaException('The Portable Plugin root must not be blank.');
    }
    return _Validation(fileSystem, packageRoot).run();
  }
}

final class _Validation {
  _Validation(this.fs, String packageRoot)
    : scope = PluginPackageValidation(fs, packageRoot);

  final fslib.FileSystem fs;
  final PluginPackageValidation scope;

  String? manifestName;
  String? manifestVersion;
  final skills = <PortablePluginSkill>[];
  var mcpState = PortablePluginMcpState.absent;
  final mcpServerNames = <String>[];
  final namespaces = <String, Set<PortablePluginExtensionSource>>{};

  PortablePluginPackageReport run() {
    if (!scope.prepare()) return _report();
    _validateManifest();
    _inventorySkills();
    _validateMcp();
    _inventoryExtensionDirectories();
    return _report();
  }

  PortablePluginPackageReport _report() {
    skills.sort((left, right) => left.name.compareTo(right.name));
    mcpServerNames.sort();
    final names = namespaces.keys.toList()..sort();
    return PortablePluginPackageReport(
      root: scope.root,
      diagnostics: scope.diagnostics,
      manifestName: manifestName,
      skills: skills,
      mcpState: mcpState,
      mcpServerNames: mcpServerNames,
      extensionNamespaces: [
        for (final name in names)
          PortablePluginExtensionNamespace(
            namespace: name,
            sources: namespaces[name]!,
          ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Manifest

  void _validateManifest() {
    final manifest = scope.readJsonObject(
      'plugin.json',
      prefix: 'PLUGIN_MANIFEST',
      label: 'plugin.json',
      required: true,
    );
    if (manifest == null) return;

    final schema = manifest[r'$schema'];
    if (!manifest.containsKey(r'$schema')) {
      scope.error(
        'PLUGIN_SCHEMA_MISSING',
        r'$schema',
        'plugin.json must declare \$schema $portablePluginManifestSchema.',
      );
    } else if (schema != portablePluginManifestSchema) {
      scope.error(
        'PLUGIN_SCHEMA_UNSUPPORTED',
        r'$schema',
        _unsupportedSchemaMessage('plugin.json', schema, 'plugin'),
      );
    }
    if (schema is String) {
      manifestVersion = _schemaVersion(schema, 'plugin');
    }

    if (!manifest.containsKey('name')) {
      scope.error(
        'PLUGIN_NAME_MISSING',
        'name',
        'plugin.json must declare name.',
      );
    } else {
      final name = manifest['name'];
      if (name is String && isPortablePluginManifestName(name)) {
        manifestName = name;
      } else {
        scope.error(
          'PLUGIN_NAME_INVALID',
          'name',
          'name must be 1-64 lowercase ASCII letters, digits, hyphens or '
              'periods, start and end alphanumeric, and contain no "--" or '
              '"..".',
        );
      }
    }

    for (final MapEntry(:key, :value) in manifest.entries) {
      if (_manifestStringFields.contains(key)) {
        if (value is! String) _fieldType(key, 'a string');
      } else if (key == 'keywords') {
        _validateKeywords(value);
      } else if (key == 'author') {
        _validateAuthor(value);
      } else if (key == 'extensions') {
        _validateExtensions(value);
      } else if (!_manifestFields.contains(key)) {
        scope.error(
          'PLUGIN_MANIFEST_UNKNOWN_FIELD',
          ValidationDiagnostics.escape(key),
          'plugin.json top-level field is not part of the Agent Plugins '
              '$portablePluginSpecificationVersion manifest.',
        );
      }
    }
  }

  void _validateKeywords(Object? value) {
    if (value is! List) {
      _fieldType('keywords', 'an array of strings');
      return;
    }
    for (var index = 0; index < value.length; index++) {
      if (value[index] is! String) _fieldType('keywords[$index]', 'a string');
    }
  }

  void _validateAuthor(Object? value) {
    if (value is! Map<String, Object?>) {
      _fieldType('author', 'an object');
      return;
    }
    for (final MapEntry(:key, :value) in value.entries) {
      final field = 'author.${ValidationDiagnostics.escape(key)}';
      if (!_authorFields.contains(key)) {
        scope.error(
          'PLUGIN_MANIFEST_FIELD_INVALID',
          field,
          'author may contain only name, email and url.',
        );
      } else if (value is! String) {
        _fieldType(field, 'a string');
      }
    }
  }

  void _validateExtensions(Object? value) {
    if (value is! Map<String, Object?>) {
      _fieldType('extensions', 'an object');
      return;
    }
    for (final MapEntry(:key, :value) in value.entries) {
      final field = 'extensions.${ValidationDiagnostics.key(key)}';
      if (!_extensionNamespace.hasMatch(key)) {
        scope.error(
          'PLUGIN_EXTENSION_NAMESPACE_INVALID',
          field,
          'extensions member names must be reverse-domain namespaces.',
        );
        continue;
      }
      if (value is! Map) {
        _fieldType(field, 'an object');
        continue;
      }
      _addNamespace(key, PortablePluginExtensionSource.manifest);
    }
  }

  void _fieldType(String field, String expected) => scope.error(
    'PLUGIN_MANIFEST_FIELD_INVALID',
    field,
    '$field must be $expected.',
  );

  // ---------------------------------------------------------------------------
  // Skills

  void _inventorySkills() {
    for (final skill in scope.inventorySkills()) {
      skills.add(PortablePluginSkill(name: skill.name, path: skill.path));
    }
  }

  // ---------------------------------------------------------------------------
  // MCP

  void _validateMcp() {
    const mcpPath = 'mcp.json';
    if (fs.typeSync(fs.path.join(scope.root, mcpPath), followLinks: false) ==
        FileSystemEntityType.notFound) {
      return;
    }
    if (!scope.contained(mcpPath)) {
      mcpState = PortablePluginMcpState.invalid;
      return;
    }
    final before = scope.errorCount;
    final config = scope.readJsonObject(
      mcpPath,
      prefix: 'PLUGIN_MCP',
      label: 'mcp.json',
      required: false,
    );
    if (config != null) _validateMcpObject(config);
    mcpState = scope.errorCount > before
        ? PortablePluginMcpState.invalid
        : mcpServerNames.isEmpty
        ? PortablePluginMcpState.empty
        : PortablePluginMcpState.nonEmpty;
  }

  void _validateMcpObject(Map<String, Object?> config) {
    final schema = config[r'$schema'];
    if (!config.containsKey(r'$schema')) {
      scope.error(
        'PLUGIN_MCP_SCHEMA_MISSING',
        r'mcp.json:$schema',
        'mcp.json must declare \$schema $portablePluginMcpSchema.',
      );
    } else if (schema != portablePluginMcpSchema) {
      scope.error(
        'PLUGIN_MCP_SCHEMA_UNSUPPORTED',
        r'mcp.json:$schema',
        _unsupportedSchemaMessage('mcp.json', schema, 'mcp'),
      );
    } else if (manifestVersion != null &&
        manifestVersion != portablePluginSpecificationVersion) {
      scope.error(
        'PLUGIN_MCP_SCHEMA_MISMATCH',
        r'mcp.json:$schema',
        'mcp.json targets Agent Plugins $portablePluginSpecificationVersion '
            'but plugin.json targets '
            '${ValidationDiagnostics.escape(manifestVersion!)}.',
      );
    }

    for (final key in config.keys) {
      if (!_mcpFields.contains(key)) {
        scope.error(
          'PLUGIN_MCP_UNKNOWN_FIELD',
          'mcp.json:${ValidationDiagnostics.escape(key)}',
          'mcp.json top-level field is not part of the Agent Plugins '
              '$portablePluginSpecificationVersion MCP configuration.',
        );
      }
    }

    if (!config.containsKey('mcpServers')) {
      scope.error(
        'PLUGIN_MCP_SERVERS_MISSING',
        'mcp.json:mcpServers',
        'mcp.json must declare an mcpServers object.',
      );
      return;
    }
    final servers = config['mcpServers'];
    if (servers is! Map<String, Object?>) {
      scope.error(
        'PLUGIN_MCP_SERVERS_TYPE',
        'mcp.json:mcpServers',
        'mcpServers must be an object.',
      );
      return;
    }
    mcpServerNames.addAll(servers.keys);
    for (final MapEntry(:key, :value) in servers.entries) {
      _validateServer(
        'mcp.json:mcpServers.${ValidationDiagnostics.key(key)}',
        value,
      );
    }
  }

  void _validateServer(String field, Object? server) {
    void invalid(String suffix, String message) => scope.error(
      'PLUGIN_MCP_SERVER_INVALID',
      suffix.isEmpty ? field : '$field.$suffix',
      message,
    );

    if (server is! Map<String, Object?>) {
      invalid('', 'An MCP server entry must be an object.');
      return;
    }
    final type = server['type'];
    final Set<String> allowed;
    switch (type) {
      case 'stdio':
        allowed = _stdioFields;
      case 'streamable-http' || 'sse':
        allowed = _remoteFields;
      default:
        invalid('type', 'type must be "stdio", "streamable-http" or "sse".');
        return;
    }
    for (final key in server.keys) {
      if (!allowed.contains(key)) {
        invalid(
          ValidationDiagnostics.escape(key),
          'The field is not part of the "$type" server variant.',
        );
      }
    }
    if (type == 'stdio') {
      _validateStdioServer(field, server, invalid);
    } else {
      _validateRemoteServer(server, invalid);
    }
  }

  void _validateStdioServer(
    String field,
    Map<String, Object?> server,
    void Function(String suffix, String message) invalid,
  ) {
    final command = server['command'];
    if (command is! String || command.isEmpty) {
      invalid('command', 'command must be a non-empty string.');
    } else if (command.startsWith('./')) {
      scope.checkPluginPath('$field.command', command.substring(2));
    } else if (command.contains('/') || command.contains(r'\')) {
      invalid(
        'command',
        'command must be a bare executable name or a "./" plugin-relative '
            'path.',
      );
    }

    if (server.containsKey('args')) {
      final args = server['args'];
      if (args is! List || args.any((argument) => argument is! String)) {
        invalid('args', 'args must be an array of strings.');
      }
    }

    if (server.containsKey('env')) {
      final env = server['env'];
      if (env is! Map<String, Object?>) {
        invalid('env', 'env must be an object of strings.');
      } else {
        for (final MapEntry(:key, :value) in env.entries) {
          final name = ValidationDiagnostics.key(key);
          if (_reservedEnvironmentNames.contains(key)) {
            invalid(
              'env.$name',
              'env must not set PLUGIN_ROOT or PLUGIN_DATA.',
            );
          } else if (value is! String) {
            invalid('env.$name', 'env values must be strings.');
          }
        }
      }
    }

    if (server.containsKey('cwd')) {
      final cwd = server['cwd'];
      const rootPlaceholder = r'${PLUGIN_ROOT}';
      const dataPlaceholder = r'${PLUGIN_DATA}';
      if (cwd is! String) {
        invalid('cwd', 'cwd must be a string.');
      } else if (cwd.startsWith('./')) {
        scope.checkPluginPath('$field.cwd', cwd.substring(2));
      } else if (cwd == rootPlaceholder ||
          cwd.startsWith('$rootPlaceholder/')) {
        scope.checkPluginPath(
          '$field.cwd',
          cwd.substring(rootPlaceholder.length),
        );
      } else if (cwd == dataPlaceholder ||
          cwd.startsWith('$dataPlaceholder/')) {
        scope.checkPluginDataPath(
          '$field.cwd',
          cwd.substring(dataPlaceholder.length),
        );
      } else {
        invalid(
          'cwd',
          r'cwd must start with "./", ${PLUGIN_ROOT} or ${PLUGIN_DATA}.',
        );
      }
    }
  }

  void _validateRemoteServer(
    Map<String, Object?> server,
    void Function(String suffix, String message) invalid,
  ) {
    final url = server['url'];
    final uri = url is String && url.isNotEmpty ? Uri.tryParse(url) : null;
    if (uri == null) {
      invalid('url', 'url must be a non-empty URL string.');
    } else if (!(uri.scheme == 'https' || uri.scheme == 'http') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      invalid(
        'url',
        'url must be an absolute HTTP or HTTPS URL without user information '
            'or a fragment.',
      );
    } else if (uri.scheme == 'http' && !_isLoopback(uri.host)) {
      invalid('url', 'A non-loopback url must use HTTPS.');
    }

    if (server.containsKey('headers')) {
      final headers = server['headers'];
      if (headers is! Map<String, Object?>) {
        invalid('headers', 'headers must be an object of strings.');
        return;
      }
      final seen = <String>{};
      for (final MapEntry(:key, :value) in headers.entries) {
        final name = 'headers.${ValidationDiagnostics.key(key)}';
        if (!_headerName.hasMatch(key)) {
          invalid(name, 'The header name is not a valid HTTP field name.');
        } else if (!seen.add(key.toLowerCase())) {
          invalid(name, 'The header name repeats with different casing.');
        }
        if (value is! String || !_isHeaderValue(value)) {
          invalid(name, 'The header value must be a valid HTTP field value.');
        }
      }
    }
  }

  static bool _isLoopback(String host) =>
      host == 'localhost' ||
      (InternetAddress.tryParse(host)?.isLoopback ?? false);

  static bool _isHeaderValue(String value) => value.codeUnits.every(
    (unit) => unit == 0x09 || (unit >= 0x20 && unit != 0x7f && unit <= 0xff),
  );

  // ---------------------------------------------------------------------------
  // Extension directories

  void _inventoryExtensionDirectories() {
    final List<fslib.FileSystemEntity> children;
    try {
      children = fs.directory(scope.root).listSync(followLinks: false);
    } on FileSystemException {
      return; // Already diagnosed by the containment walk.
    }
    for (final child in children) {
      final name = fs.path.basename(child.path);
      if (name == 'plugin.json' || name == 'mcp.json') continue;
      if (!_extensionNamespace.hasMatch(name)) continue;
      if (!scope.contained(name)) continue;
      if (fs.typeSync(child.path) != FileSystemEntityType.directory) continue;
      _addNamespace(name, PortablePluginExtensionSource.directory);
    }
  }

  void _addNamespace(String name, PortablePluginExtensionSource source) =>
      namespaces
          .putIfAbsent(name, () => <PortablePluginExtensionSource>{})
          .add(source);

  // ---------------------------------------------------------------------------
  // Shared helpers

  static String? _schemaVersion(String schema, String document) {
    final match = _agentPluginsSchema.firstMatch(schema);
    return match != null && match.group(2) == document ? match.group(1) : null;
  }

  static String _unsupportedSchemaMessage(
    String label,
    Object? schema,
    String document,
  ) {
    final version = schema is String ? _schemaVersion(schema, document) : null;
    if (version != null) {
      return '$label targets Agent Plugins '
          '${ValidationDiagnostics.escape(version)}; only '
          '$portablePluginSpecificationVersion is supported.';
    }
    return '$label \$schema must be the canonical Agent Plugins '
        '$portablePluginSpecificationVersion identifier.';
  }
}
