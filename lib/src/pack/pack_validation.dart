import 'dart:convert';
import 'dart:io';

import 'package:file/file.dart' as fslib;
import 'package:mamba/mamba.dart';
import 'package:path/path.dart' as p;

import '../agent_inspection.dart';
import '../installation/skill_source_discovery.dart';
import '../plugin/plugin_boundary.dart';
import '../services/acquisition_service.dart';
import '../skill_files.dart';
import '../skill_validation.dart';
import '../validation/validation_diagnostics.dart';
import 'pack_configuration.dart';
import 'pack_models.dart';
import 'skill_admission.dart';

/// Whether the type is published through the native Skill pipeline.
bool isSkillFamilyResourceType(PackResourceType type) =>
    type == PackResourceType.skill || type == PackResourceType.prompt;

/// The native harness of one declared Agent profile.
AgentHarness agentHarnessForProfile(NativeAgentProfile profile) =>
    switch (profile) {
      NativeAgentProfile.claude => AgentHarness.claude,
      NativeAgentProfile.codex => AgentHarness.codex,
      NativeAgentProfile.piCommon => AgentHarness.pi,
      NativeAgentProfile.antigravity => AgentHarness.antigravity,
    };

/// One source path offered to the native validation pipeline.
final class PackValidationCandidate {
  const PackValidationCandidate({
    required this.type,
    required this.relativePath,
    required this.path,
    required this.profile,
    this.discoveryRoot,
    this.discoveryGroup,
  });

  final PackResourceType type;
  final String relativePath;
  final String path;
  final NativeAgentProfile? profile;
  final String? discoveryRoot;
  final String? discoveryGroup;
}

/// The inspection outcome of one validation candidate.
final class InspectedPackResource {
  const InspectedPackResource({
    required this.candidate,
    required this.name,
    required this.failures,
    required this.warnings,
  });

  final PackValidationCandidate candidate;
  final String? name;
  final List<String> failures;
  final List<String> warnings;

  String get label =>
      '${candidate.type.name} '
      '${ValidationDiagnostics.escape(candidate.relativePath)}';
}

/// The shared identity ordering of validation candidates and inspected
/// resources: root offerings first, then group, root, name, and path.
int compareCandidateIdentity(
  String leftName,
  String leftPath,
  String? leftRoot,
  String? leftGroup,
  String rightName,
  String rightPath,
  String? rightRoot,
  String? rightGroup,
) {
  final leftIsRoot = leftGroup == 'root';
  final rightIsRoot = rightGroup == 'root';
  if (leftIsRoot != rightIsRoot) return leftIsRoot ? -1 : 1;
  var comparison = (leftGroup ?? '').compareTo(rightGroup ?? '');
  if (comparison != 0) return comparison;
  comparison = (leftRoot ?? '').compareTo(rightRoot ?? '');
  if (comparison != 0) return comparison;
  comparison = leftName.compareTo(rightName);
  if (comparison != 0) return comparison;
  return leftPath.compareTo(rightPath);
}

/// The ordering of two inspected resources by their candidate identity.
int compareInspectedResources(
  InspectedPackResource left,
  InspectedPackResource right,
) => compareCandidateIdentity(
  left.name ?? '',
  left.candidate.relativePath,
  left.candidate.discoveryRoot,
  left.candidate.discoveryGroup,
  right.name ?? '',
  right.candidate.relativePath,
  right.candidate.discoveryRoot,
  right.candidate.discoveryGroup,
);

/// Reads publisher catalogs and validates package-relative source paths.
///
/// This is a pure filesystem and parsing concern: it resolves catalog entries
/// inside an acquisition workspace, refuses linked aliases and Plugin-boundary
/// ownership conflicts, and parses the bounded catalog document. It performs
/// no lifecycle orchestration.
final class PackCatalogReader {
  const PackCatalogReader({required this.fileSystem});

  final fslib.FileSystem fileSystem;

  /// Reads the publisher catalog of [workspace], or null when absent.
  SourceCatalog? read(AcquisitionWorkspace workspace, {PackResourceType? type}) {
    final path = fileSystem.path.join(
      workspace.selectedRoot,
      packConfigurationFileName,
    );
    if (skillEntityType(path, followLinks: false, fs: fileSystem) ==
        FileSystemEntityType.notFound) {
      return null;
    }
    if (skillEntityType(path, followLinks: false, fs: fileSystem) !=
        FileSystemEntityType.file) {
      throw MambaException(
        'The publisher catalog must be a regular file.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final bytes = fileSystem.file(path).readAsBytesSync();
    if (bytes.length > 1024 * 1024) {
      throw MambaException(
        'The publisher catalog exceeds the 1 MiB budget.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final SourceCatalog catalog;
    try {
      catalog = PackConfiguration.parse(
        utf8.decode(bytes, allowMalformed: false),
        configPath: path,
        catalogScope: switch (type) {
          PackResourceType.skill => PackCatalogSection.skills,
          PackResourceType.prompt => PackCatalogSection.prompts,
          PackResourceType.agent => PackCatalogSection.agents,
          PackResourceType.mcp => PackCatalogSection.mcp,
          PackResourceType.plugin || null => PackCatalogSection.all,
        },
      ).catalog;
    } on PackConfigurationException catch (error) {
      throw MambaException(
        'Invalid publisher catalog ${error.configPath}: ${error.message}',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    } on FormatException catch (error) {
      throw MambaException(
        'Invalid publisher catalog: ${error.message}',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    _refuseEncounteredPluginOwnership(workspace, catalog, path);
    return catalog;
  }

  /// Resolves one package-relative catalog path, refusing escapes, linked
  /// aliases, and paths that contain an omitted unsafe source link.
  String path(AcquisitionWorkspace workspace, String relative) {
    if (relative == '.') return workspace.selectedRoot;
    if (relative.startsWith('../') ||
        relative == '..' ||
        p.posix.isAbsolute(relative)) {
      throw MambaException(
        'Catalog path escapes the package: $relative',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final resolved = fileSystem.path.normalize(
      fileSystem.path.joinAll([
        workspace.selectedRoot,
        ...p.posix.split(relative),
      ]),
    );
    if (!fileSystem.path.isWithin(workspace.selectedRoot, resolved)) {
      throw MambaException(
        'Catalog path escapes the package: $relative',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    if (skillEntityType(resolved, followLinks: false, fs: fileSystem) ==
        FileSystemEntityType.link) {
      throw MambaException(
        'Catalog entries must not be linked aliases: $relative',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    for (final omitted in workspace.omittedLinkPaths) {
      if (omitted == relative || omitted.startsWith('$relative/')) {
        throw MambaException(
          'The selected resource contains an unsafe source link: $omitted',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    }
    return resolved;
  }

  /// Refuses a declared standalone Skill, Agent or Prompt that lies within an
  /// encountered Plugin boundary: a Plugin marker on the declared path or on
  /// a directory above it. A Skill or Prompt directory is installed with its
  /// whole tree, so one that contains a marked directory is refused too, like
  /// one that contains a declared Plugin root. Declared Plugin roots are
  /// already checked by the catalog parser. Only the marker is detected; the
  /// Plugin is never parsed.
  void _refuseEncounteredPluginOwnership(
    AcquisitionWorkspace workspace,
    SourceCatalog catalog,
    String catalogPath,
  ) {
    if (!catalog.declared) return;
    final declarations = [
      for (final (index, entry) in catalog.skills.indexed)
        ('catalog.skills[$index].path', entry.path, directory: true),
      for (final (index, entry) in catalog.agents.indexed)
        ('catalog.agents[$index].path', entry.path, directory: false),
      for (final (index, entry) in catalog.prompts.indexed)
        ('catalog.prompts[$index].path', entry.path, directory: true),
    ];
    final conflicts = <String>[];
    for (final (issuePath, relative, :directory) in declarations) {
      final root = enclosingPluginRoot(
        sourceRoot: workspace.selectedRoot,
        relativePath: relative,
        fileSystem: fileSystem,
      );
      if (root != null) {
        conflicts.add(
          '$issuePath: conflicts with the Plugin root ${jsonEncode(root)} '
          'marked by its $pluginMarkerFileName: a Plugin owns every path '
          'inside it, so it cannot also be declared as a standalone resource',
        );
        continue;
      }
      if (!directory) continue;
      final contained = containedPluginRoot(
        sourceRoot: workspace.selectedRoot,
        relativePath: relative,
        fileSystem: fileSystem,
      );
      if (contained == null) continue;
      conflicts.add(
        '$issuePath: contains the Plugin root ${jsonEncode(contained)} '
        'marked by its $pluginMarkerFileName: a Plugin owns every path '
        'inside it, so it cannot also be installed as part of a standalone '
        'resource',
      );
    }
    if (conflicts.isEmpty) return;
    throw MambaException(
      'Invalid publisher catalog $catalogPath: ${conflicts.join('\n')}',
      exitCode: PackProcessStatus.invalidInput.code,
    );
  }
}

/// The native validation and inspection pipeline of pack source candidates.
///
/// The inspector discovers candidate source paths inside an acquisition
/// workspace, inspects each through the Skill admission gate and the native
/// Skill or Agent validators, and applies the pack's uniqueness, selection,
/// and exclusion rules. It is pure inspection: no lifecycle state, no
/// installation, no prompting.
final class PackValidationInspector {
  PackValidationInspector({required this.fileSystem, required this.admission})
    : catalogReader = PackCatalogReader(fileSystem: fileSystem);

  final fslib.FileSystem fileSystem;
  final SkillAdmission admission;
  final PackCatalogReader catalogReader;

  /// Discovers the validation candidates of [type] inside [workspace].
  Future<List<PackValidationCandidate>> candidates(
    AcquisitionWorkspace workspace,
    PackDefinition pack,
    PackResourceType type, {
    NativeAgentProfile? agentProfile,
  }) async {
    final catalogPath = fileSystem.path.join(
      workspace.selectedRoot,
      packConfigurationFileName,
    );
    final catalogType = skillEntityType(
      catalogPath,
      followLinks: false,
      fs: fileSystem,
    );
    if (catalogType == FileSystemEntityType.link) {
      throw MambaException(
        'The publisher catalog must not be a linked source alias.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    final catalog = catalogType == FileSystemEntityType.notFound
        ? null
        : catalogReader.read(workspace, type: type);
    final paths = switch (type) {
      PackResourceType.skill || PackResourceType.prompt => [
        for (final entry in catalog?.skills ?? const <SkillCatalogEntry>[])
          (entry.path, null),
      ],
      PackResourceType.agent => [
        for (final entry in catalog?.agents ?? const <AgentCatalogEntry>[])
          (entry.path, entry.profile),
      ],
      // MCP never reaches the native skill/agent validation pipeline; the
      // MCP admission gate handles it before candidate discovery.
      PackResourceType.mcp => throw StateError('MCP is handled by the gate.'),
      // Plugins never reach the native skill/agent validation pipeline.
      PackResourceType.plugin => throw StateError(
        'Plugins are handled by Plugin discovery.',
      ),
    };
    if (catalog?.declared == true) {
      return [
        for (final (relative, profile) in paths)
          PackValidationCandidate(
            type: type,
            relativePath: relative,
            path: _sourcePath(workspace, relative),
            profile: profile,
          ),
      ];
    }
    if (isSkillFamilyResourceType(type)) {
      // A root-level discovery (`.`) also probes the conventional `skills/`
      // directory when the source root itself yields no Skill.
      final directories = pack.discovery.skillsDirectory == '.'
          ? const <String>['.', 'skills']
          : <String>[pack.discovery.skillsDirectory];
      for (var index = 0; index < directories.length; index++) {
        final relativeRoot = directories[index];
        final root = _sourcePath(workspace, relativeRoot);
        final rootType = skillEntityType(
          root,
          followLinks: false,
          fs: fileSystem,
        );
        if (rootType == FileSystemEntityType.notFound) continue;
        if (rootType != FileSystemEntityType.directory) {
          if (index == 0) {
            throw MambaException(
              'Pack discovery root must be a real directory: '
              '${ValidationDiagnostics.escape(relativeRoot)}.',
              exitCode: PackProcessStatus.invalidInput.code,
            );
          }
          continue;
        }
        // A discovery root inside a Plugin boundary holds Plugin internals,
        // never standalone Skills.
        if (insidePluginBoundary(
          sourceRoot: workspace.selectedRoot,
          relativePath: relativeRoot,
          fileSystem: fileSystem,
        )) {
          continue;
        }
        final offerings = await discoverSkillSource(
          root: root,
          relativeRoot: relativeRoot,
          refuseLinkedEntries: true,
          subject: 'Pack',
          budgetExitCode: PackProcessStatus.invalidInput.code,
          linkExitCode: PackProcessStatus.invalidInput.code,
          fileSystem: fileSystem,
        );
        if (offerings.isEmpty) continue;
        return [
          for (final offering in offerings)
            PackValidationCandidate(
              type: type,
              relativePath: offering.path,
              path: _sourcePath(workspace, offering.path),
              profile: null,
              discoveryRoot: offering.discoveryRoot,
              discoveryGroup: offering.discoveryGroup,
            ),
        ];
      }
      return const [];
    }
    final relativeRoot = pack.discovery.agentsDirectory;
    final root = _sourcePath(workspace, relativeRoot);
    final rootType = skillEntityType(root, followLinks: false, fs: fileSystem);
    if (rootType == FileSystemEntityType.notFound) return const [];
    if (rootType != FileSystemEntityType.directory) {
      throw MambaException(
        'Pack discovery root must be a real directory: '
        '${ValidationDiagnostics.escape(relativeRoot)}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    // An Agent discovery root inside a Plugin boundary holds Plugin
    // internals, never standalone Agents.
    if (insidePluginBoundary(
      sourceRoot: workspace.selectedRoot,
      relativePath: relativeRoot,
      fileSystem: fileSystem,
    )) {
      return const [];
    }
    final result = <PackValidationCandidate>[];
    var entries = 0;
    Future<void> visit(
      fslib.Directory directory,
      String relative,
      int depth,
    ) async {
      if (depth > 16) {
        throw MambaException(
          'Pack discovery exceeds its depth-16 budget.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final children = <fslib.FileSystemEntity>[];
      await for (final child in directory.list(followLinks: false)) {
        if (++entries > 20000) {
          throw MambaException(
            'Pack discovery exceeds its 20,000-entry budget.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        children.add(child);
      }
      children.sort((left, right) => left.path.compareTo(right.path));
      for (final child in children) {
        final childRelative = p.posix.join(
          relative,
          fileSystem.path.basename(child.path),
        );
        final childType = skillEntityType(
          child.path,
          followLinks: false,
          fs: fileSystem,
        );
        if (childType == FileSystemEntityType.link) {
          throw MambaException(
            'Pack discovery refuses linked source entries: '
            '${ValidationDiagnostics.escape(childRelative)}.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        if (childType == FileSystemEntityType.directory) {
          // A Plugin marker is a package boundary: never descend into it.
          if (hasPluginMarker(child.path, fileSystem: fileSystem)) continue;
          await visit(child as fslib.Directory, childRelative, depth + 1);
        } else if (childType == FileSystemEntityType.file &&
            const {
              '.md',
              '.toml',
            }.contains(fileSystem.path.extension(child.path))) {
          result.add(
            PackValidationCandidate(
              type: type,
              relativePath: childRelative,
              path: child.path,
              profile: agentProfile,
            ),
          );
          if (result.length > 1000) {
            throw MambaException(
              'Pack discovery exceeds its 1,000-resource budget.',
              exitCode: PackProcessStatus.invalidInput.code,
            );
          }
        }
      }
    }

    await visit(fileSystem.directory(root), relativeRoot, 0);
    return result;
  }

  /// Resolves one source path inside [workspace], refusing linked aliases on
  /// every segment of the package-relative path.
  String _sourcePath(AcquisitionWorkspace workspace, String relative) {
    if (relative == '.') return workspace.selectedRoot;
    final path = catalogReader.path(workspace, relative);
    var current = workspace.selectedRoot;
    if (relative != '.') {
      for (final segment in p.posix.split(relative)) {
        current = fileSystem.path.join(current, segment);
        if (skillEntityType(current, followLinks: false, fs: fileSystem) ==
            FileSystemEntityType.link) {
          throw MambaException(
            'Pack source paths must not contain linked aliases: '
            '${ValidationDiagnostics.escape(relative)}.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
      }
    }
    return path;
  }

  /// Inspects one candidate through the admission gate and the native
  /// validators, collecting failures and warnings without throwing for
  /// ordinary validation diagnostics.
  InspectedPackResource inspect(
    PackValidationCandidate candidate,
    PackDefinition pack,
  ) {
    String? name;
    final failures = <String>[];
    final warnings = <String>[];
    try {
      if (isSkillFamilyResourceType(candidate.type)) {
        name = readDeclaredSkillName(candidate.path, fs: fileSystem);
        final approvedExtraFolders = pack.resources.skills.overrides
            .where((override) => override.name == name)
            .expand((override) => override.extraFolders)
            .toSet();
        admission.inspect(
          candidate.path,
          approvedExtraFolders: approvedExtraFolders,
        );
        final report = validateSkill(candidate.path, fs: fileSystem);
        for (final diagnostic in report.diagnostics) {
          final label =
              'native: ${_diagnosticLabel(diagnostic.code, diagnostic.field)}';
          if (diagnostic.severity == DiagnosticSeverity.error) {
            failures.add(label);
          } else {
            warnings.add(label);
          }
        }
      } else if (candidate.profile == null) {
        failures.add(
          'eligibility: NATIVE_PROFILE_REQUIRED: discovered Agents require an '
          'explicit catalog profile (claude, codex, pi-common, or '
          'antigravity); no profile was inferred',
        );
      } else {
        final report = inspectNativeAgent(
          AgentInspectionInput(
            nativeFile: candidate.path,
            harness: agentHarnessForProfile(candidate.profile!),
          ),
          operation: AgentOperation.validate,
          fileSystem: fileSystem,
        );
        final identity = report.identity['name'];
        if (identity is Map<String, Object?>) {
          name = identity['resolved'] as String?;
        }
        if (name == null) {
          failures.add('native: NATIVE_NAME_UNRESOLVED');
        }
        for (final diagnostic in report.diagnostics) {
          final label =
              'native: ${_diagnosticLabel(diagnostic.code, diagnostic.field)}';
          if (diagnostic.severity == AgentDiagnosticSeverity.error) {
            failures.add(label);
          } else {
            warnings.add(label);
          }
        }
      }
    } on MambaException catch (error) {
      failures.add(
        isSkillFamilyResourceType(candidate.type)
            ? 'eligibility: SKILL_SOURCE_REJECTED (source): the Skill root, '
                  'marker, name, or tree was not admitted '
                  '(status ${error.exitCode})'
            : 'eligibility: NATIVE_INSPECTION_INCOMPLETE: validation could '
                  'not complete safely (status ${error.exitCode})',
      );
    }
    return InspectedPackResource(
      candidate: candidate,
      name: name,
      failures: failures,
      warnings: warnings,
    );
  }

  String _diagnosticLabel(String code, String? field) => field == null
      ? ValidationDiagnostics.escape(code)
      : '${ValidationDiagnostics.escape(code)} '
            '(${ValidationDiagnostics.escape(field)})';

  /// Refuses duplicate native names across resource types inside one pack.
  void requireUniqueNames(
    List<InspectedPackResource> resources,
    PackDefinition pack,
  ) {
    final names = <String, List<InspectedPackResource>>{};
    for (final resource in resources) {
      if (resource.name != null) {
        names.putIfAbsent(resource.name!, () => []).add(resource);
      }
    }
    final duplicates = names.entries
        .where(
          (entry) =>
              entry.value.length > 1 &&
              entry.value
                      .map((resource) => resource.candidate.type)
                      .toSet()
                      .length !=
                  entry.value.length,
        )
        .map((entry) => entry.key)
        .toList();
    if (duplicates.isNotEmpty) {
      throw MambaException(
        'Duplicate native name(s) in pack ${pack.key}: '
        '${duplicates.map(ValidationDiagnostics.escape).join(', ')}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
  }

  /// Applies the request's `only` selection or the pack's exclusion rules to
  /// the inspected resources.
  List<InspectedPackResource> selectValidated({
    required List<String> only,
    required PackDefinition pack,
    required List<InspectedPackResource> resources,
  }) {
    if (only.isNotEmpty) {
      final unknown = only
          .where((name) => resources.every((resource) => resource.name != name))
          .toList();
      if (unknown.isNotEmpty) {
        throw MambaException(
          'Unknown native name(s) in pack ${pack.key}: '
          '${unknown.map(ValidationDiagnostics.escape).join(', ')}.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final ambiguous = only.where((name) {
        final matches = resources
            .where((resource) => resource.name == name)
            .toList();
        return matches.length > 1;
      }).toList();
      if (ambiguous.isNotEmpty) {
        throw MambaException(
          'Ambiguous native name(s) across selected types: '
          '${ambiguous.map(ValidationDiagnostics.escape).join(', ')}; '
          'select one --type.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      return resources
          .where(
            (resource) =>
                resource.name == null || only.contains(resource.name),
          )
          .toList();
    }
    return resources.where((resource) {
      final name = resource.name;
      if (name == null) return true;
      final rules = isSkillFamilyResourceType(resource.candidate.type)
          ? pack.resources.skills
          : pack.resources.agents;
      return !rules.exclusions.contains(name);
    }).toList();
  }
}
