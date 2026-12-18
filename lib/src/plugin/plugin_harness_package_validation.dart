import 'dart:io' show FileSystemEntityType;

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../harness/harness_id.dart';
import '../harness/mcp_harness_specs.dart';
import '../mcp/mcp_types.dart';
import '../skill_validation.dart';
import '../validation/validation_diagnostics.dart';
import 'plugin_agent_validation.dart';
import 'plugin_package_paths.dart';
import 'plugin_package_report.dart';
import 'plugin_package_validation.dart';
import 'plugin_target.dart';

// The assessed manifest fields are the shared metadata core documented
// for all three package shapes: `$schema`, `name`, `version`,
// `description`, `author`, `homepage`, `repository`, `license` and
// `keywords`. Every other recognized manifest field is harness-specific
// content and is inventoried as not assessed instead.
const _manifestStringFields = <String>{
  'version',
  'description',
  'homepage',
  'repository',
  'license',
};
const _authorFields = <String>{'name', 'email', 'url'};

/// Validates one directory as a `claude` or `antigravity` plugin package
/// and returns the common [PluginPackageReport].
///
/// The validator only reads: it inspects the target manifest, the shared
/// `skills/<skill>/SKILL.md` tree including frontmatter, and the target's
/// optional MCP file, and it checks that every package path, including
/// through links, stays inside the package root. It never executes package
/// content and never interprets harness-exclusive members, which are
/// inventoried as not assessed.
///
/// Callers must first establish eligibility with
/// `pluginPackageRootStatus`: a missing, non-directory, linked, or
/// marker-less root is a usage refusal, not a validation verdict.
final class HarnessPluginPackageValidator {
  const HarnessPluginPackageValidator({
    this.fileSystem = const local.LocalFileSystem(),
  });

  /// The injected filesystem.
  final fslib.FileSystem fileSystem;

  /// Validates [packageRoot] as a package for [target].
  ///
  /// Only `claude` and `antigravity` are harness-native targets; `portable`
  /// is refused because [PortablePluginPackageValidator] owns that shape.
  /// Package problems become diagnostics; only a blank path is refused.
  PluginPackageReport validate(String packageRoot, PluginTarget target) {
    if (packageRoot.trim().isEmpty) {
      throw MambaException('The plugin package root must not be blank.');
    }
    final (descriptor, mcpHarness) = switch (target) {
      PluginTarget.claude => (PluginTargetDescriptor.claude, McpHarness.claude),
      PluginTarget.antigravity => (
        PluginTargetDescriptor.antigravity,
        McpHarness.antigravity,
      ),
      PluginTarget.portable => throw ArgumentError.value(
        target,
        'target',
        'The portable target is validated by PortablePluginPackageValidator.',
      ),
    };
    return _Validation(fileSystem, packageRoot, descriptor, mcpHarness).run();
  }
}

final class _Validation {
  _Validation(this.fs, String packageRoot, this.descriptor, this.mcpHarness)
    : scope = PluginPackageValidation(fs, packageRoot);

  final fslib.FileSystem fs;
  final PluginTargetDescriptor descriptor;
  final McpHarness mcpHarness;
  final PluginPackageValidation scope;

  String? manifestName;
  Map<String, Object?>? _manifest;
  final skills = <PluginPackageSkill>[];
  final agents = <PluginPackageAgent>[];
  var mcpState = PluginPackageMcpState.absent;
  final mcpServerNames = <String>[];
  final notAssessed = <PluginNotAssessedEntry>[];
  final _manifestNotAssessed = <PluginNotAssessedEntry>[];

  PluginPackageReport run() {
    if (!scope.prepare()) return _report();
    _validateManifest();
    _validateSkills();
    _validateAgents();
    _validateMcp();
    _inventoryNotAssessed();
    return _report();
  }

  PluginPackageReport _report() => PluginPackageReport(
    root: scope.root,
    target: descriptor.target,
    diagnostics: scope.diagnostics,
    manifestName: manifestName,
    skills: skills,
    agents: agents,
    mcpState: mcpState,
    mcpServerNames: mcpServerNames,
    notAssessed: notAssessed,
  );

  // ---------------------------------------------------------------------------
  // Manifest

  /// The effective manifest path. Current Antigravity documentation gives
  /// `.antigravity-plugin/plugin.json` precedence in multi-provider packages;
  /// Claude and the standalone Antigravity layout use their descriptor paths.
  String get _effectiveManifestPath {
    if (descriptor.target == PluginTarget.antigravity) {
      const nested = '.antigravity-plugin/plugin.json';
      if (fs.typeSync(fs.path.join(scope.root, nested), followLinks: false) !=
          FileSystemEntityType.notFound) {
        return nested;
      }
    }
    return descriptor.manifestPath;
  }

  void _validateManifest() {
    final manifestPath = _effectiveManifestPath;
    final manifest = scope.readJsonObject(
      manifestPath,
      prefix: 'PLUGIN_MANIFEST',
      label: manifestPath,
      required: true,
    );
    if (manifest == null) return;
    _manifest = manifest;

    final schema = manifest[r'$schema'];
    if (descriptor.target == PluginTarget.claude) {
      // Claude documents `$schema` as an editor-autocomplete convenience that
      // the runtime ignores. It is therefore neither required nor pinned to a
      // SchemaStore URL; when present it is only type-checked.
      if (manifest.containsKey(r'$schema') && schema is! String) {
        scope.error(
          'PLUGIN_MANIFEST_FIELD_INVALID',
          r'$schema',
          r'$schema must be a string when present.',
        );
      }
    } else if (!manifest.containsKey(r'$schema')) {
      scope.error(
        'PLUGIN_SCHEMA_MISSING',
        r'$schema',
        '$manifestPath must declare \$schema ${descriptor.manifestSchema}.',
      );
    } else if (schema != descriptor.manifestSchema) {
      scope.error(
        'PLUGIN_SCHEMA_UNSUPPORTED',
        r'$schema',
        '$manifestPath \$schema must be the canonical '
            '${descriptor.target.name} identifier '
            '${ValidationDiagnostics.escape(descriptor.manifestSchema)}.',
      );
    }

    if (!manifest.containsKey('name')) {
      scope.error(
        'PLUGIN_NAME_MISSING',
        'name',
        '${descriptor.manifestPath} must declare name.',
      );
    } else {
      final name = manifest['name'];
      if (name is String && descriptor.nameError(name) == null) {
        manifestName = name;
      } else {
        scope.error(
          'PLUGIN_NAME_INVALID',
          'name',
          name is String
              ? descriptor.nameError(name)!
              : 'name must be a string.',
        );
      }
    }

    for (final MapEntry(:key, :value) in manifest.entries) {
      if (key == r'$schema' || key == 'name') continue;
      if (_manifestStringFields.contains(key)) {
        if (value is! String) _fieldType(key, 'a string');
      } else if (key == 'keywords') {
        _validateKeywords(value);
      } else if (key == 'author') {
        _validateAuthor(value);
      } else if (_isAssessedPresentationField(key)) {
        _validatePresentationField(key, value);
      } else if (key == 'agents' && descriptor.target == PluginTarget.claude) {
        // Claude's manifest `agents` field controls Agent discovery and is
        // assessed by the Agent validator below rather than inventoried as an
        // unexamined harness-exclusive capability.
      } else if (descriptor.manifestFields.contains(key)) {
        _manifestNotAssessed.add(
          PluginNotAssessedEntry(
            path: '$manifestPath:${ValidationDiagnostics.key(key)}',
            detail: 'Harness-specific manifest field; content not assessed.',
          ),
        );
      } else {
        scope.error(
          'PLUGIN_MANIFEST_UNKNOWN_FIELD',
          ValidationDiagnostics.escape(key),
          '$manifestPath top-level field is not part of the '
              'documented ${descriptor.target.name} manifest field set.',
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
      if (value[index] is! String) {
        _fieldType('keywords[$index]', 'a string');
      }
    }
  }

  /// `author` follows each harness's documented shape: claude requires an
  /// object carrying a non-empty `name` when `author` is present; the
  /// antigravity schema also permits a plain string and requires no
  /// member, while still closing the object to name/email/url.
  void _validateAuthor(Object? value) {
    if (descriptor.target == PluginTarget.claude) {
      if (value is! Map<String, Object?>) {
        _fieldType('author', 'an object');
        return;
      }
      final name = value['name'];
      if (!value.containsKey('name') || name is! String || name.isEmpty) {
        scope.error(
          'PLUGIN_MANIFEST_FIELD_INVALID',
          'author.name',
          'author.name is required and must be a non-empty string when '
              'author is present.',
        );
      }
      for (final MapEntry(:key, :value) in value.entries) {
        final field = 'author.${ValidationDiagnostics.escape(key)}';
        if (!_authorFields.contains(key)) {
          scope.error(
            'PLUGIN_MANIFEST_FIELD_INVALID',
            field,
            'author may contain only name, email and url.',
          );
        } else if (key != 'name' && value is! String) {
          _fieldType(field, 'a string');
        }
      }
      return;
    }

    if (value is String) return;
    if (value is! Map<String, Object?>) {
      _fieldType('author', 'a string or an object');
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

  void _fieldType(String field, String expected) => scope.error(
    'PLUGIN_MANIFEST_FIELD_INVALID',
    field,
    '$field must be $expected.',
  );

  // ---------------------------------------------------------------------------
  // Presentation

  bool _isAssessedPresentationField(String key) => switch (descriptor.target) {
    PluginTarget.claude => const <String>{
      'displayName',
      'icon',
      'documentationUrl',
      'supportUrl',
      'privacyPolicyUrl',
      'termsOfServiceUrl',
    }.contains(key),
    PluginTarget.antigravity => const <String>{
      'displayName',
      'display_name',
      'logo',
      'suggestedPrompts',
      'suggested_prompts',
    }.contains(key),
    PluginTarget.portable => false,
  };

  void _validatePresentationField(String key, Object? value) {
    if (key == 'displayName' || key == 'display_name') {
      if (value is! String) _fieldType(key, 'a string');
      return;
    }
    if (key == 'icon' || key == 'logo') {
      _validatePresentationAsset(key, value);
      return;
    }
    if (key == 'suggestedPrompts' || key == 'suggested_prompts') {
      _validateSuggestedPrompts(key, value);
      return;
    }
    _validatePresentationUrl(key, value);
  }

  void _validatePresentationUrl(String key, Object? value) {
    if (value is! String) {
      _fieldType(key, 'a string');
      return;
    }
    final uri = Uri.tryParse(value);
    final valid =
        uri != null &&
        uri.isAbsolute &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        !uri.hasFragment;
    if (!valid) {
      scope.error(
        'PLUGIN_PRESENTATION_URL_INVALID',
        key,
        '$key must be an absolute HTTPS URL without userinfo or a fragment.',
      );
    }
  }

  void _validateSuggestedPrompts(String key, Object? value) {
    if (value is! List) {
      scope.error(
        'PLUGIN_PRESENTATION_FIELD_INVALID',
        key,
        '$key must be an array of non-blank strings.',
      );
      return;
    }
    for (var index = 0; index < value.length; index++) {
      final prompt = value[index];
      if (prompt is! String || prompt.trim().isEmpty) {
        scope.error(
          'PLUGIN_PRESENTATION_FIELD_INVALID',
          '$key[$index]',
          'A suggested prompt must be a non-blank string.',
        );
      }
    }
    if (value.length > 3) {
      scope.error(
        'PLUGIN_PRESENTATION_FIELD_INVALID',
        key,
        '$key may contain at most three prompts.',
      );
    }
  }

  /// Validates the creation-workflow package-asset rule for icon/logo
  /// references. Antigravity's live native schema also admits a small set of
  /// Google-hosted HTTPS logo URLs, but those are not package assets and are
  /// deliberately outside this static package validation contract.
  void _validatePresentationAsset(String key, Object? value) {
    if (value is! String || value.trim().isEmpty) {
      scope.error(
        'PLUGIN_PRESENTATION_ASSET_PATH',
        key,
        '$key must be a non-empty package asset path string.',
      );
      return;
    }
    if (Uri.tryParse(value)?.hasScheme == true || value.startsWith('/')) {
      scope.error(
        'PLUGIN_PRESENTATION_ASSET_PATH',
        key,
        '$key must reference a bundled package asset file.',
      );
      return;
    }
    final isClaude = descriptor.target == PluginTarget.claude;
    if (isClaude && !value.startsWith('./')) {
      scope.error(
        'PLUGIN_PRESENTATION_ASSET_PATH',
        key,
        'A Claude icon path must start with ./.',
      );
      return;
    }
    final relative = value.startsWith('./') ? value.substring(2) : value;
    if (!isSafePluginPackagePath(relative) ||
        !(relative == 'assets' || relative.startsWith('assets/'))) {
      scope.error(
        'PLUGIN_PRESENTATION_ASSET_PATH',
        key,
        '$key must be a safe package path under assets/.',
      );
      return;
    }
    const extensions = <String>{'.png', '.svg', '.jpg', '.jpeg', '.webp'};
    final lower = relative.toLowerCase();
    if (!extensions.any(lower.endsWith)) {
      scope.error(
        'PLUGIN_PRESENTATION_ASSET_TYPE',
        key,
        '$key must reference a png, svg, jpg, jpeg, or webp asset.',
      );
      return;
    }
    if (!scope.contained(relative)) return;
    final absolute = fs.path.join(scope.root, relative);
    if (fs.typeSync(absolute, followLinks: false) ==
        FileSystemEntityType.notFound) {
      scope.error(
        'PLUGIN_PRESENTATION_ASSET_MISSING',
        key,
        '$key references a package asset file that does not exist.',
      );
      return;
    }
    if (fs.typeSync(absolute) != FileSystemEntityType.file) {
      scope.error(
        'PLUGIN_PRESENTATION_ASSET_TYPE',
        key,
        '$key must reference a regular package asset file.',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Agents

  void _validateAgents() {
    agents.addAll(
      PluginAgentValidation(
        fileSystem: fs,
        scope: scope,
        target: descriptor.target,
      ).validate(
        manifestAgents:
            descriptor.target == PluginTarget.claude &&
                (_manifest?.containsKey('agents') ?? false)
            ? _manifest!['agents']
            : PluginAgentValidation.defaultScan,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Skills

  void _validateSkills() {
    skills.addAll(scope.inventorySkills());
    skills.sort((left, right) => left.name.compareTo(right.name));
    appendSkillFrontmatterDiagnostics(
      fs,
      scope.root,
      skills,
      scope.diagnostics,
    );
  }

  // ---------------------------------------------------------------------------
  // MCP

  void _validateMcp() {
    final mcpPath = descriptor.mcpFileName;
    if (fs.typeSync(fs.path.join(scope.root, mcpPath), followLinks: false) ==
        FileSystemEntityType.notFound) {
      return;
    }
    if (!scope.contained(mcpPath)) {
      mcpState = PluginPackageMcpState.invalid;
      return;
    }
    final before = scope.errorCount;
    final config = scope.readJsonObject(
      mcpPath,
      prefix: 'PLUGIN_MCP',
      label: mcpPath,
      required: false,
    );
    if (config != null) _validateMcpObject(config);
    mcpState = scope.errorCount > before
        ? PluginPackageMcpState.invalid
        : mcpServerNames.isEmpty
        ? PluginPackageMcpState.empty
        : PluginPackageMcpState.nonEmpty;
  }

  void _validateMcpObject(Map<String, Object?> config) {
    for (final key in config.keys) {
      if (!descriptor.mcpFields.contains(key)) {
        scope.error(
          'PLUGIN_MCP_UNKNOWN_FIELD',
          '$mcpFile:${ValidationDiagnostics.escape(key)}',
          '$mcpFile top-level field is not part of the '
              '${descriptor.target.name} MCP configuration.',
        );
      }
    }

    if (!config.containsKey('mcpServers')) {
      scope.error(
        'PLUGIN_MCP_SERVERS_MISSING',
        '$mcpFile:mcpServers',
        '$mcpFile must declare an mcpServers object.',
      );
      return;
    }
    final servers = config['mcpServers'];
    if (servers is! Map<String, Object?>) {
      scope.error(
        'PLUGIN_MCP_SERVERS_TYPE',
        '$mcpFile:mcpServers',
        'mcpServers must be an object.',
      );
      return;
    }
    final entries = servers.entries.toList()
      ..sort((left, right) => left.key.compareTo(right.key));
    for (final MapEntry(:key, :value) in entries) {
      mcpServerNames.add(key);
      _validateServer(key, value);
    }
  }

  /// The target's MCP file name, cached for field prefixes.
  String get mcpFile => descriptor.mcpFileName;

  void _validateServer(String name, Object? server) {
    final field = '$mcpFile:mcpServers.${ValidationDiagnostics.key(name)}';
    if (server is! Map<String, Object?>) {
      scope.error(
        'PLUGIN_MCP_SERVER_INVALID',
        field,
        'An MCP server entry must be an object.',
      );
      return;
    }
    final contract = mcpHarnessSpecs[HarnessId.of(mcpHarness)]!.validation;
    final report = contract.validate(
      harness: mcpHarness,
      fields: server,
      scope: McpScope.project,
    );
    for (final diagnostic in report.diagnostics) {
      scope.diagnostics.add(
        ValidationDiagnostic(
          code: diagnostic.code,
          category: _mcpCategory(diagnostic.category),
          severity: DiagnosticSeverity.error,
          field: diagnostic.field == 'registration'
              ? field
              : '$field.${diagnostic.field}',
          message: diagnostic.message,
        ),
      );
    }
    _checkEntryPaths(field, server);
  }

  /// Maps the MCP contract's string category onto the shared diagnostic
  /// category enum. The contract's `security` category has no package
  /// equivalent and folds into `product`.
  static DiagnosticCategory _mcpCategory(String category) => switch (category) {
    'specification' => DiagnosticCategory.specification,
    'advisory' => DiagnosticCategory.advisory,
    _ => DiagnosticCategory.product,
  };

  /// Antigravity stdio `cwd` values may be `${PLUGIN_ROOT}`- or
  /// `${PLUGIN_DATA}`-relative; those are checked for containment exactly
  /// like the portable MCP contract. Claude entries carry no package path
  /// fields, so nothing further is checked there.
  void _checkEntryPaths(String field, Map<String, Object?> server) {
    if (descriptor.target != PluginTarget.antigravity) return;
    const httpKeys = <String>{
      'serverUrl',
      'url',
      'headers',
      'authProviderType',
      'oauth',
    };
    if (server.keys.any(httpKeys.contains)) return;
    final cwd = server['cwd'];
    if (cwd is! String) return;
    const rootPlaceholder = r'${PLUGIN_ROOT}';
    const dataPlaceholder = r'${PLUGIN_DATA}';
    if (cwd == rootPlaceholder || cwd.startsWith('$rootPlaceholder/')) {
      scope.checkPluginPath(
        '$field.cwd',
        cwd.substring(rootPlaceholder.length),
      );
    } else if (cwd == dataPlaceholder || cwd.startsWith('$dataPlaceholder/')) {
      scope.checkPluginDataPath(
        '$field.cwd',
        cwd.substring(dataPlaceholder.length),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Not assessed

  void _inventoryNotAssessed() {
    notAssessed.addAll(_manifestNotAssessed);
    for (final directory in descriptor.harnessExclusiveDirectories) {
      final absolute = fs.path.join(scope.root, directory);
      if (fs.typeSync(absolute, followLinks: false) ==
          FileSystemEntityType.notFound) {
        continue;
      }
      if (!scope.contained(directory)) continue;
      notAssessed.add(
        PluginNotAssessedEntry(
          path: directory,
          detail: 'Harness-exclusive package member; contents not assessed.',
        ),
      );
    }
    notAssessed.sort((left, right) => left.path.compareTo(right.path));
  }
}
