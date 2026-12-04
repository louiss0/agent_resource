import 'dart:io' show FileSystemEntityType;

import 'package:file/file.dart' as fslib;
import 'package:mamba/mamba.dart';
import 'package:toml/toml.dart';

import '../installation/resource_catalog.dart';
import '../installation/skill_source_discovery.dart';
import '../mcp/mcp_native.dart'
    show maxMcpNativeDepth, maxMcpNativeNodes, readMcpNativeText;
import '../mcp/mcp_types.dart';
import '../shared/bounded_json.dart' show parseStrictJsonObject;
import '../skill_validation.dart';
import 'plugin_import_model.dart';

/// Admits and inventories local import sources without selecting anything
/// (contract #142).
///
/// Admission is explicit: the operator names one Skill directory, one Pack
/// directory (with or without a declared `agent-resources.toml` catalog),
/// or one native MCP file plus its declared profile. Nothing is scanned and
/// no configuration is guessed. Inventorying produces candidates only —
/// selection is a separate, explicit step.
///
/// Every walk is bounded (depth, directory and entry budgets, per-file and
/// aggregate byte budgets), never follows links, and never descends into a
/// Plugin-marked directory. Unsafe or unsupported entries are reported as
/// ineligible or unsupported, never silently included.
final class PluginImportInventoryEngine {
  const PluginImportInventoryEngine({required this.fileSystem});

  /// The file system the sources are read through.
  final fslib.FileSystem fileSystem;

  /// Admits [source] and returns its complete, selection-free inventory.
  ///
  /// Throws [MambaException] exit code 2 when the source itself cannot be
  /// admitted: a missing or linked path, a malformed native MCP document, or
  /// a walk that exceeds its budget.
  Future<PluginImportInventory> inventory(
    PluginImportSource source,
  ) async {
    return switch (source.form) {
      PluginImportSourceForm.skillDirectory ||
      PluginImportSourceForm.packDirectory ||
      PluginImportSourceForm.remoteRepository ||
      PluginImportSourceForm.remoteArtifact =>
        _inventoryDirectorySource(source),
      PluginImportSourceForm.mcpFile => _inventoryMcpSource(source),
    };
  }

  // -------------------------------------------------------------------------
  // Directory sources (Skill directories and Pack directories)

  Future<PluginImportInventory> _inventoryDirectorySource(
    PluginImportSource source,
  ) async {
    final root = _requireDirectory(source.path, source);
    final catalog = await _packCatalog(source, root);
    if (catalog != null) {
      return _catalogInventory(source, root, catalog);
    }
    return _walkInventory(source, root);
  }

  /// Returns the declared Pack catalog of [source], or null when the source
  /// carries no `agent-resources.toml` (a Pack directory or a remote
  /// repository/artifact payload without a declared catalog inventories
  /// exactly like a Skill directory).
  Future<_PackCatalog?> _packCatalog(
    PluginImportSource source,
    String root,
  ) async {
    if (source.form != PluginImportSourceForm.packDirectory &&
        source.form != PluginImportSourceForm.remoteRepository &&
        source.form != PluginImportSourceForm.remoteArtifact) {
      return null;
    }
    final catalogPath = fileSystem.path.join(root, sourceConfigFileName);
    if (fileSystem.typeSync(catalogPath, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return null;
    }
    if (fileSystem.typeSync(catalogPath, followLinks: false) !=
        FileSystemEntityType.file) {
      throw _refuse(
        'The Pack catalog "$catalogPath" is not a regular file.',
      );
    }
    final loaded = ResourceCatalog.load(
      catalogPath,
      CatalogResourceType.skill,
      fileSystem: fileSystem,
    );
    // The catalog is authoritative for Skills; agent entries are recognized
    // but never importable, so they are reported without inclusion.
    final unsupported = <String>[
      if (_declaresAgents(catalogPath))
        'The Pack catalog declares agent resources; agents are not '
            'importable into a plugin package.',
    ];
    return _PackCatalog(loaded, catalogPath, unsupported);
  }

  /// Whether the catalog document declares an `agents` section. The section
  /// is validated by [ResourceCatalog.load]'s shared root check; this light
  /// re-read only observes its presence for the unsupported-resource note.
  bool _declaresAgents(String catalogPath) {
    try {
      final bytes = fileSystem.file(catalogPath).readAsBytesSync();
      if (bytes.length > maxSourceConfigBytes) return false;
      final document = TomlDocument.parse(
        String.fromCharCodes(bytes),
      ).toMap();
      return document['agents'] is List;
    } on Object {
      return false;
    }
  }

  /// Inventories a directory source by the bounded Skill discovery walk:
  /// a root Skill, direct Skill directories, and Skills inside one group
  /// folder. Plugin-marked directories are boundaries and are never
  /// descended.
  Future<PluginImportInventory> _walkInventory(
    PluginImportSource source,
    String root,
  ) async {
    final offerings = await discoverSkillSource(
      root: root,
      refuseLinkedEntries: true,
      subject: 'Plugin import',
      budgetExitCode: 2,
      linkExitCode: 2,
      fileSystem: fileSystem,
    );
    final skills = <PluginSkillInventoryEntry>[
      for (final offering in offerings)
        _skillEntry(source, root, offering.path),
    ];
    return PluginImportInventory(
      source: source,
      skills: skills,
      mcpEntries: const <PluginMcpInventoryEntry>[],
    );
  }

  /// Inventories a Pack directory whose declared catalog is authoritative:
  /// only catalog `skills` paths are candidates.
  PluginImportInventory _catalogInventory(
    PluginImportSource source,
    String root,
    _PackCatalog catalog,
  ) {
    final skills = <PluginSkillInventoryEntry>[
      for (final offering in catalog.loaded.offerings)
        _skillEntry(source, root, offering.path),
    ];
    return PluginImportInventory(
      source: source,
      skills: skills,
      mcpEntries: const <PluginMcpInventoryEntry>[],
      unsupported: catalog.unsupported,
    );
  }

  PluginSkillInventoryEntry _skillEntry(
    PluginImportSource source,
    String root,
    String relativePath,
  ) {
    // The discovery walk reports `./`-prefixed and `.`-rooted paths;
    // selection identities use the clean source-relative spelling.
    var normalized = relativePath;
    while (normalized.startsWith('./')) {
      normalized = normalized.substring(2);
    }
    if (normalized == '') normalized = '.';
    final directory = _joinRelative(root, normalized);
    final packageName = fileSystem.path.basename(directory);
    final identity = 'skill:${source.id}:${normalized == '.' ? '<root>' : normalized}';
    final eligibility = _skillEligibility(directory, packageName);
    return PluginSkillInventoryEntry(
      identity: identity,
      sourceId: source.id,
      relativePath: normalized,
      packageName: packageName,
      directory: directory,
      eligible: eligibility.$1,
      ineligibleReason: eligibility.$2,
    );
  }

  /// Whether [directory] satisfies the portable Skill contract well enough
  /// to be selectable, and why not when it does not.
  (bool, String?) _skillEligibility(String directory, String packageName) {
    if (fileSystem.typeSync(directory, followLinks: false) !=
        FileSystemEntityType.directory) {
      return (false, 'The Skill path is not a directory.');
    }
    final report = validateSkill(
      directory,
      expectedDirectoryName: packageName,
      fs: fileSystem,
    );
    if (report.valid) return (true, null);
    final first = report.diagnostics.firstWhere(
      (diagnostic) => diagnostic.severity == DiagnosticSeverity.error,
      orElse: () => report.diagnostics.first,
    );
    return (false, '${first.code}: ${first.message}');
  }

  // -------------------------------------------------------------------------
  // MCP file sources

  PluginImportInventory _inventoryMcpSource(PluginImportSource source) {
    final profile = source.profile;
    if (profile == null) {
      throw _refuse('An MCP import source requires a declared profile.');
    }
    final path = _requireFile(source.path, source);
    final String? text;
    try {
      text = readMcpNativeText(fileSystem, path);
    } on MambaException catch (error) {
      throw MambaException(error.message, exitCode: 2);
    }
    if (text == null) {
      throw _refuse('The MCP configuration "$path" does not exist.');
    }
    final document = _parseDocument(source, path, text, profile);
    final entries = _documentEntries(source, document, profile);
    return PluginImportInventory(
      source: source,
      skills: const <PluginSkillInventoryEntry>[],
      mcpEntries: entries,
    );
  }

  Map<String, Object?> _parseDocument(
    PluginImportSource source,
    String path,
    String text,
    McpHarness profile,
  ) {
    try {
      return switch (profile) {
        McpHarness.codex => _parseTomlDocument(path, text),
        _ => parseStrictJsonObject(text),
      };
    } on MambaException catch (error) {
      throw MambaException(error.message, exitCode: 2);
    } on Object catch (error) {
      throw _refuse(
        'The ${profile.wireName} MCP configuration "$path" is not a '
        'valid document: $error',
      );
    }
  }

  Map<String, Object?> _parseTomlDocument(String path, String text) {
    final Map<String, dynamic> document;
    try {
      document = TomlDocument.parse(text).toMap();
    } on Object {
      throw _refuse('The codex MCP configuration "$path" is not valid TOML.');
    }
    _chargeTomlBudget(document, path);
    return <String, Object?>{
      for (final entry in document.entries) entry.key: _jsonSafe(entry.value),
    };
  }

  void _chargeTomlBudget(Object? root, String path) {
    var nodes = 0;
    void visit(Object? value, int depth) {
      if (++nodes > maxMcpNativeNodes || depth > maxMcpNativeDepth) {
        throw _refuse(
          'The codex MCP configuration "$path" exceeds the depth or node '
          'budget.',
        );
      }
      if (value is Map) {
        for (final child in value.values) {
          visit(child, depth + 1);
        }
      } else if (value is List) {
        for (final child in value) {
          visit(child, depth + 1);
        }
      }
    }

    visit(root, 0);
  }

  /// The server entries of one parsed document, keyed by selection
  /// identity. Claude `projects` entries are inventoried under their own
  /// local document identity; every other profile contributes its single
  /// top-level server map.
  List<PluginMcpInventoryEntry> _documentEntries(
    PluginImportSource source,
    Map<String, Object?> document,
    McpHarness profile,
  ) {
    final entries = <PluginMcpInventoryEntry>[];
    void collect(Object? container, String documentId, McpScope scope) {
      if (container == null) return;
      if (container is! Map) {
        throw _refuse(
          'The ${profile.wireName} MCP configuration declares a non-object '
          'server map.',
        );
      }
      for (final MapEntry(:key, :value) in container.entries) {
        final name = key.toString();
        if (value is! Map) {
          throw _refuse(
            'The ${profile.wireName} MCP server "$name" is not an object.',
          );
        }
        entries.add(
          PluginMcpInventoryEntry(
            identity: 'mcp:${source.id}:$documentId:$name',
            sourceId: source.id,
            documentId: documentId,
            key: name,
            scope: scope,
            fields: <String, Object?>{
              for (final field in value.entries)
                field.key.toString(): _jsonSafe(field.value),
            },
          ),
        );
      }
    }

    if (profile == McpHarness.claude) {
      collect(document['mcpServers'], 'main', McpScope.project);
      final projects = document['projects'];
      if (projects != null) {
        if (projects is! Map) {
          throw _refuse(
            'The claude MCP configuration "projects" member is not an '
            'object.',
          );
        }
        for (final MapEntry(:key, :value) in projects.entries) {
          final projectKey = key.toString();
          if (value is! Map) {
            throw _refuse(
              'The claude MCP project entry is not an object.',
            );
          }
          collect(
            value['mcpServers'],
            'local:$projectKey',
            McpScope.local,
          );
        }
      }
    } else {
      final section = profile == McpHarness.codex
          ? 'mcp_servers'
          : 'mcpServers';
      collect(document[section], 'main', McpScope.project);
    }
    entries.sort((left, right) => left.identity.compareTo(right.identity));
    if (entries.length > pluginImportMaxResources) {
      throw _refuse(
        'The MCP configuration exceeds the '
        '$pluginImportMaxResources-entry budget.',
      );
    }
    return entries;
  }

  // -------------------------------------------------------------------------
  // Shared admission helpers

  /// Resolves [raw] to an existing real directory; links and non-directories
  /// are refused so an import path can never escape through a link.
  String _requireDirectory(String raw, PluginImportSource source) {
    final path = fileSystem.path.normalize(fileSystem.path.absolute(raw));
    final type = fileSystem.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.link) {
      throw _refuse(
        'The ${source.form.name} source "$path" is a link; import sources '
        'must be real directories.',
      );
    }
    if (type != FileSystemEntityType.directory) {
      throw _refuse(
        'The ${source.form.name} source "$path" is not an existing '
        'directory.',
      );
    }
    return path;
  }

  /// Resolves [raw] to an existing regular file; links are refused.
  String _requireFile(String raw, PluginImportSource source) {
    final path = fileSystem.path.normalize(fileSystem.path.absolute(raw));
    final type = fileSystem.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.link) {
      throw _refuse(
        'The MCP import source "$path" is a link; named MCP files must be '
        'regular files.',
      );
    }
    if (type != FileSystemEntityType.file) {
      throw _refuse(
        'The MCP import source "$path" is not an existing regular file.',
      );
    }
    return path;
  }

  /// Joins a `/`-separated source-relative path below [root].
  String _joinRelative(String root, String relativePath) {
    var current = root;
    if (relativePath != '.') {
      for (final segment in relativePath.split('/')) {
        current = fileSystem.path.join(current, segment);
      }
    }
    return current;
  }

  static MambaException _refuse(String message) =>
      MambaException(message, exitCode: 2);

  /// Coerces parser-specific values (for example TOML datetimes) to
  /// JSON-safe types, mirroring the native MCP reader.
  static Object? _jsonSafe(Object? value) {
    if (value is DateTime) return value.toUtc().toIso8601String();
    if (value is Map) {
      return <String, Object?>{
        for (final entry in value.entries)
          entry.key.toString(): _jsonSafe(entry.value),
      };
    }
    if (value is List) {
      return <Object?>[for (final item in value) _jsonSafe(item)];
    }
    if (value is String || value is num || value is bool || value == null) {
      return value;
    }
    return value.toString();
  }
}

/// The loaded Pack catalog plus its unsupported-resource notes.
final class _PackCatalog {
  const _PackCatalog(this.loaded, this.path, this.unsupported);

  final ResourceCatalog loaded;
  final String path;
  final List<String> unsupported;
}
