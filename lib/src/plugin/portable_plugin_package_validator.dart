import 'dart:convert';
import 'dart:io'
    show FileSystemEntityType, FileSystemException, InternetAddress;

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../skill_validation.dart';
import '../validation/validation_diagnostics.dart';
import 'portable_plugin_package_report.dart';

const _maxJsonBytes = 1048576;
const _maxLinkHops = 40;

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
    : root = fs.path.normalize(fs.directory(packageRoot).absolute.path);

  final fslib.FileSystem fs;
  final String root;
  late final String resolvedRoot;
  final diagnostics = <ValidationDiagnostic>[];
  final _escapes = <String>{};

  String? manifestName;
  String? manifestVersion;
  final skills = <PortablePluginSkill>[];
  var mcpState = PortablePluginMcpState.absent;
  final mcpServerNames = <String>[];
  final namespaces = <String, Set<PortablePluginExtensionSource>>{};

  PortablePluginPackageReport run() {
    final rootType = fs.typeSync(root);
    if (rootType == FileSystemEntityType.notFound) {
      _error('PLUGIN_ROOT_MISSING', null, 'The Plugin root does not exist.');
      return _report();
    }
    if (rootType != FileSystemEntityType.directory) {
      _error('PLUGIN_ROOT_TYPE', null, 'The Plugin root must be a directory.');
      return _report();
    }
    resolvedRoot = fs.directory(root).resolveSymbolicLinksSync();

    _checkPackagePaths();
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
      root: root,
      diagnostics: diagnostics,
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
  // Containment

  /// Walks the whole package without following links and checks that every
  /// link resolves inside the package root.
  void _checkPackagePaths() {
    final pending = <String>[root];
    while (pending.isNotEmpty) {
      final directory = pending.removeLast();
      final List<fslib.FileSystemEntity> children;
      try {
        children = fs.directory(directory).listSync(followLinks: false)
          ..sort((left, right) => left.path.compareTo(right.path));
      } on FileSystemException catch (error) {
        _error(
          'PLUGIN_PATH_UNREADABLE',
          _relative(directory),
          'The package directory could not be listed: ${error.message}',
        );
        continue;
      }
      final subdirectories = <String>[];
      for (final child in children) {
        final type = fs.typeSync(child.path, followLinks: false);
        if (type == FileSystemEntityType.link) {
          _contained(_relative(child.path));
        } else if (type == FileSystemEntityType.directory) {
          subdirectories.add(child.path);
        }
      }
      pending.addAll(subdirectories.reversed);
    }
  }

  /// Whether the package-relative [relativePath] resolves inside the package
  /// root. An escape is diagnosed once per path.
  bool _contained(String relativePath) {
    if (_escapes.contains(relativePath)) return false;
    final absolute = fs.path.join(root, relativePath);
    if (_within(_resolve(absolute))) return true;
    _escapes.add(relativePath);
    _error(
      'PLUGIN_PATH_ESCAPE',
      relativePath,
      'The package path resolves outside the Plugin root.',
    );
    return false;
  }

  /// Resolves [absolute] through every existing link. Missing trailing
  /// segments are appended to their deepest resolved ancestor, and dangling
  /// links are followed lexically, so a path that does not exist yet is still
  /// judged by where it would land.
  ///
  /// When the filesystem cannot resolve a link chain (a dangling chain or a
  /// loop), every link hop is followed lexically and must itself sit inside
  /// the package root; a hop outside the root makes the path unresolvable
  /// and null is returned, so a loop that passes outside the root is never
  /// judged by wherever the hop budget happened to stop.
  String? _resolve(String absolute, [int hops = 0]) {
    final path = fs.path;
    if (fs.typeSync(absolute) != FileSystemEntityType.notFound) {
      try {
        return fs.file(absolute).resolveSymbolicLinksSync();
      } on FileSystemException {
        // Fall back to lexical resolution, for example on a link loop.
      }
    }
    final parent = path.dirname(absolute);
    if (parent == absolute) return absolute;
    final resolvedParent = _resolve(parent, hops);
    if (resolvedParent == null) return null;
    final candidate = path.join(resolvedParent, path.basename(absolute));
    if (fs.typeSync(absolute, followLinks: false) !=
        FileSystemEntityType.link) {
      return candidate;
    }
    if (hops > 0 && !_within(candidate)) return null;
    if (hops >= _maxLinkHops) return candidate;
    final target = fs.link(absolute).targetSync();
    return _resolve(
      path.normalize(
        path.isAbsolute(target) ? target : path.join(resolvedParent, target),
      ),
      hops + 1,
    );
  }

  bool _within(String? resolved) =>
      resolved != null &&
      (fs.path.equals(resolvedRoot, resolved) ||
          fs.path.isWithin(resolvedRoot, resolved));

  String _relative(String absolute) =>
      fs.path.split(fs.path.relative(absolute, from: root)).join('/');

  // ---------------------------------------------------------------------------
  // Manifest

  void _validateManifest() {
    final manifest = _readJsonObject(
      'plugin.json',
      prefix: 'PLUGIN_MANIFEST',
      label: 'plugin.json',
      required: true,
    );
    if (manifest == null) return;

    final schema = manifest[r'$schema'];
    if (!manifest.containsKey(r'$schema')) {
      _error(
        'PLUGIN_SCHEMA_MISSING',
        r'$schema',
        'plugin.json must declare \$schema $portablePluginManifestSchema.',
      );
    } else if (schema != portablePluginManifestSchema) {
      _error(
        'PLUGIN_SCHEMA_UNSUPPORTED',
        r'$schema',
        _unsupportedSchemaMessage('plugin.json', schema, 'plugin'),
      );
    }
    if (schema is String) {
      manifestVersion = _schemaVersion(schema, 'plugin');
    }

    if (!manifest.containsKey('name')) {
      _error('PLUGIN_NAME_MISSING', 'name', 'plugin.json must declare name.');
    } else {
      final name = manifest['name'];
      if (name is String && name.length <= 64 && _pluginName.hasMatch(name)) {
        manifestName = name;
      } else {
        _error(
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
        _error(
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
        _error(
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
        _error(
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

  void _fieldType(String field, String expected) => _error(
    'PLUGIN_MANIFEST_FIELD_INVALID',
    field,
    '$field must be $expected.',
  );

  // ---------------------------------------------------------------------------
  // Skills

  void _inventorySkills() {
    const skillsPath = 'skills';
    final absolute = fs.path.join(root, skillsPath);
    if (fs.typeSync(absolute, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return;
    }
    if (!_contained(skillsPath)) return;
    if (fs.typeSync(absolute) != FileSystemEntityType.directory) {
      _error(
        'PLUGIN_SKILLS_TYPE',
        skillsPath,
        'skills must be a directory when present.',
      );
      return;
    }

    final List<fslib.FileSystemEntity> children;
    try {
      children = fs.directory(absolute).listSync(followLinks: false);
    } on FileSystemException catch (error) {
      _error(
        'PLUGIN_PATH_UNREADABLE',
        skillsPath,
        'The skills directory could not be listed: ${error.message}',
      );
      return;
    }
    for (final child in children) {
      final name = fs.path.basename(child.path);
      final skillPath = '$skillsPath/$name';
      if (!_contained(skillPath)) continue;
      if (fs.typeSync(child.path) != FileSystemEntityType.directory) continue;

      final markerPath = '$skillPath/SKILL.md';
      final marker = fs.path.join(child.path, 'SKILL.md');
      if (fs.typeSync(marker, followLinks: false) ==
          FileSystemEntityType.notFound) {
        _warning(
          'PLUGIN_SKILL_MARKER_MISSING',
          skillPath,
          'The skills child has no SKILL.md and is not a Skill.',
        );
        continue;
      }
      if (!_contained(markerPath)) continue;
      if (fs.typeSync(marker) != FileSystemEntityType.file) {
        _warning(
          'PLUGIN_SKILL_MARKER_TYPE',
          markerPath,
          'SKILL.md is not a regular file, so the child is not a Skill.',
        );
        continue;
      }
      skills.add(PortablePluginSkill(name: name, path: skillPath));
    }
  }

  // ---------------------------------------------------------------------------
  // MCP

  void _validateMcp() {
    const mcpPath = 'mcp.json';
    if (fs.typeSync(fs.path.join(root, mcpPath), followLinks: false) ==
        FileSystemEntityType.notFound) {
      return;
    }
    if (!_contained(mcpPath)) {
      mcpState = PortablePluginMcpState.invalid;
      return;
    }
    final before = _errorCount;
    final config = _readJsonObject(
      mcpPath,
      prefix: 'PLUGIN_MCP',
      label: 'mcp.json',
      required: false,
    );
    if (config != null) _validateMcpObject(config);
    mcpState = _errorCount > before
        ? PortablePluginMcpState.invalid
        : mcpServerNames.isEmpty
        ? PortablePluginMcpState.empty
        : PortablePluginMcpState.nonEmpty;
  }

  void _validateMcpObject(Map<String, Object?> config) {
    final schema = config[r'$schema'];
    if (!config.containsKey(r'$schema')) {
      _error(
        'PLUGIN_MCP_SCHEMA_MISSING',
        r'mcp.json:$schema',
        'mcp.json must declare \$schema $portablePluginMcpSchema.',
      );
    } else if (schema != portablePluginMcpSchema) {
      _error(
        'PLUGIN_MCP_SCHEMA_UNSUPPORTED',
        r'mcp.json:$schema',
        _unsupportedSchemaMessage('mcp.json', schema, 'mcp'),
      );
    } else if (manifestVersion != null &&
        manifestVersion != portablePluginSpecificationVersion) {
      _error(
        'PLUGIN_MCP_SCHEMA_MISMATCH',
        r'mcp.json:$schema',
        'mcp.json targets Agent Plugins $portablePluginSpecificationVersion '
            'but plugin.json targets '
            '${ValidationDiagnostics.escape(manifestVersion!)}.',
      );
    }

    for (final key in config.keys) {
      if (!_mcpFields.contains(key)) {
        _error(
          'PLUGIN_MCP_UNKNOWN_FIELD',
          'mcp.json:${ValidationDiagnostics.escape(key)}',
          'mcp.json top-level field is not part of the Agent Plugins '
              '$portablePluginSpecificationVersion MCP configuration.',
        );
      }
    }

    if (!config.containsKey('mcpServers')) {
      _error(
        'PLUGIN_MCP_SERVERS_MISSING',
        'mcp.json:mcpServers',
        'mcp.json must declare an mcpServers object.',
      );
      return;
    }
    final servers = config['mcpServers'];
    if (servers is! Map<String, Object?>) {
      _error(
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
    void invalid(String suffix, String message) => _error(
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
      _checkMcpPath('$field.command', command.substring(2));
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
        _checkMcpPath('$field.cwd', cwd.substring(2));
      } else if (cwd == rootPlaceholder ||
          cwd.startsWith('$rootPlaceholder/')) {
        _checkMcpPath('$field.cwd', cwd.substring(rootPlaceholder.length));
      } else if (cwd == dataPlaceholder ||
          cwd.startsWith('$dataPlaceholder/')) {
        _checkDataPath('$field.cwd', cwd.substring(dataPlaceholder.length));
      } else {
        invalid(
          'cwd',
          r'cwd must start with "./", ${PLUGIN_ROOT} or ${PLUGIN_DATA}.',
        );
      }
    }
  }

  /// Checks that a plugin-relative MCP path stays inside the package root
  /// lexically and, when it exists, through links.
  void _checkMcpPath(String field, String relative) {
    final segments = relative.split('/').where((part) => part.isNotEmpty);
    final absolute = fs.path.normalize(fs.path.joinAll([root, ...segments]));
    var contained =
        fs.path.equals(root, absolute) || fs.path.isWithin(root, absolute);
    if (contained) {
      contained = _within(_resolve(absolute));
    }
    if (!contained) {
      _error(
        'PLUGIN_MCP_PATH_ESCAPE',
        field,
        'The plugin-relative path resolves outside the Plugin root.',
      );
    }
  }

  /// Checks that a `${PLUGIN_DATA}`-relative MCP path stays inside the plugin
  /// data directory. The client chooses that directory, so only a lexical
  /// check is possible; it still catches every statically visible escape.
  void _checkDataPath(String field, String relative) {
    var depth = 0;
    for (final segment in relative.split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      depth += segment == '..' ? -1 : 1;
      if (depth < 0) {
        _error(
          'PLUGIN_MCP_PATH_ESCAPE',
          field,
          r'The ${PLUGIN_DATA} path resolves outside the plugin data '
              'directory.',
        );
        return;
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
      children = fs.directory(root).listSync(followLinks: false);
    } on FileSystemException {
      return; // Already diagnosed by the containment walk.
    }
    for (final child in children) {
      final name = fs.path.basename(child.path);
      if (name == 'plugin.json' || name == 'mcp.json') continue;
      if (!_extensionNamespace.hasMatch(name)) continue;
      if (!_contained(name)) continue;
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

  /// Reads a root JSON document and returns its top-level object, or null
  /// after diagnosing why it could not be used.
  Map<String, Object?>? _readJsonObject(
    String relativePath, {
    required String prefix,
    required String label,
    required bool required,
  }) {
    final absolute = fs.path.join(root, relativePath);
    if (fs.typeSync(absolute, followLinks: false) ==
        FileSystemEntityType.notFound) {
      if (required) {
        _error('${prefix}_MISSING', null, 'The Plugin root has no $label.');
      }
      return null;
    }
    if (!_contained(relativePath)) return null;
    if (fs.typeSync(absolute) != FileSystemEntityType.file) {
      _error('${prefix}_TYPE', relativePath, '$label must be a regular file.');
      return null;
    }

    final List<int> bytes;
    try {
      final file = fs.file(absolute).openSync();
      try {
        bytes = file.readSync(_maxJsonBytes + 1);
      } finally {
        file.closeSync();
      }
    } on FileSystemException catch (error) {
      _error(
        '${prefix}_UNREADABLE',
        relativePath,
        '$label could not be read: ${error.message}',
      );
      return null;
    }
    if (bytes.length > _maxJsonBytes) {
      _error(
        '${prefix}_SIZE_LIMIT',
        relativePath,
        '$label exceeds $_maxJsonBytes bytes.',
      );
      return null;
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      _error('${prefix}_JSON', relativePath, '$label is not valid UTF-8 JSON.');
      return null;
    }
    if (decoded is! Map<String, Object?>) {
      _error(
        '${prefix}_OBJECT',
        relativePath,
        '$label must contain a top-level JSON object.',
      );
      return null;
    }
    return decoded;
  }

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

  int get _errorCount => diagnostics
      .where((diagnostic) => diagnostic.severity == DiagnosticSeverity.error)
      .length;

  void _error(String code, String? field, String message) => diagnostics.add(
    ValidationDiagnostic(
      code: code,
      category: DiagnosticCategory.specification,
      severity: DiagnosticSeverity.error,
      field: field,
      message: message,
    ),
  );

  void _warning(String code, String? field, String message) => diagnostics.add(
    ValidationDiagnostic(
      code: code,
      category: DiagnosticCategory.advisory,
      severity: DiagnosticSeverity.warning,
      field: field,
      message: message,
    ),
  );
}
