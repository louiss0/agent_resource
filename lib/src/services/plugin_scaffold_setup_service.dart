import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;

import '../plugin/newline_list_parser.dart';
import '../plugin/plugin_creation_setup.dart';
import '../plugin/plugin_package_paths.dart';
import '../plugin/plugin_target.dart';

/// A command-line usage error in fixed scaffold setup inputs.
///
/// Interactive answer problems are validation issues instead. In particular
/// an occupied destination under an explicit `--parent` is this usage-error
/// type, while the same occupancy typed into the form targets the `parent`
/// field and preserves every answer.
final class PluginScaffoldSetupUsageException implements Exception {
  const PluginScaffoldSetupUsageException(
    this.message, {
    required this.code,
    this.interactive = false,
    this.exitCode = 4,
  });

  /// Human-readable problem text.
  final String message;

  /// Machine-readable usage-error category.
  final String code;

  /// Whether this condition would be interactive field validation when not
  /// supplied as fixed command-line input.
  final bool interactive;

  /// The process status a command adapter should use.
  final int exitCode;

  @override
  String toString() => message;
}

/// Validates and converts scaffold setup values without importing UI packages.
///
/// Noctua/Nocterm composition code supplies raw values and receives domain
/// values or UI-independent validation issues. Filesystem behavior is confined
/// to parent existence/type and destination occupancy checks; resolution never
/// writes anything.
final class PluginScaffoldSetupService {
  PluginScaffoldSetupService({
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    String? workingDirectory,
  }) : _fileSystem = fileSystem,
       defaultParent = fileSystem.path.normalize(
         fileSystem.path.absolute(
           workingDirectory ?? fileSystem.currentDirectory.path,
         ),
       );

  final fslib.FileSystem _fileSystem;

  /// The current-directory convenience default shown for the parent answer.
  final String defaultParent;

  /// Returns the display destination for [parent] and [packageName].
  ///
  /// This is a read-only path calculation used by the composition layer for
  /// the derived destination note; validation performs its own normalization.
  String destinationPreview(String parent, String packageName) =>
      _destination(parent.trim(), packageName.trim());

  /// Resolves the absolute plugin root directory of a `--cwd` run: the
  /// current working directory itself. The package tree merges into it
  /// rather than into a `<name>/` child. A missing or non-directory current
  /// directory is a usage error; existing contents are not an error because
  /// merge publication preserves unrelated entries.
  String resolveNonInteractivePluginDirectory() {
    return _requireCurrentPluginDirectory();
  }

  /// Requires the current working directory to be a real directory and
  /// returns its normalized absolute path. Throws
  /// [PluginScaffoldSetupUsageException] otherwise.
  String _requireCurrentPluginDirectory() {
    if (!_isDirectory(defaultParent)) {
      throw PluginScaffoldSetupUsageException(
        'The current working directory "$defaultParent" does not exist or '
        'is not a directory.',
        code: 'invalid-cwd',
      );
    }
    return defaultParent;
  }

  /// Resolves the absolute package destination of a `--no-interactive` run.
  ///
  /// A null or absent [parent] falls back to the current-directory default;
  /// there is no repository-root search without a form answer. A missing or
  /// non-directory parent and an occupied destination are usage errors,
  /// never writes. The publication boundary re-checks occupancy before the
  /// no-replace move because the filesystem can change after this check.
  String resolveNonInteractiveDestination(String? parent, String packageName) {
    final trimmed = (parent ?? '').trim();
    final base = trimmed.isEmpty ? defaultParent : _absolute(trimmed);
    if (!_isDirectory(base)) {
      throw PluginScaffoldSetupUsageException(
        'The parent directory "$base" does not exist or is not a directory.',
        code: 'invalid-parent',
      );
    }
    final destination = _destination(base, packageName.trim());
    if (_exists(destination)) {
      throw PluginScaffoldSetupUsageException(
        'The destination "$destination" already exists.',
        code: 'occupied-destination',
      );
    }
    return destination;
  }

  /// Validates fixed command-line commitments before a form is constructed.
  ///
  /// This method intentionally does not require at least one resource: in an
  /// interactive run additional names may still be declared in the setup form.
  /// It does reject blank, invalid or duplicate committed names, Generic Agent
  /// commitments, and explicit-parent destination occupancy.
  void preflightSeed(PluginScaffoldSetupSeed seed) {
    final target = seed.target;
    if (target != null) {
      final packageError = PluginTargetDescriptor.of(target)
          .nameError(seed.packageName.trim());
      if (packageError != null) {
        throw PluginScaffoldSetupUsageException(
          packageError,
          code: 'invalid-package-name',
        );
      }
      if (!pluginCreationTargetSupportsAgents(target) &&
          seed.committedAgentNames.isNotEmpty) {
        throw const PluginScaffoldSetupUsageException(
          'The generic target does not support Agent resources.',
          code: 'unsupported-agent',
        );
      }
    }

    _preflightCommittedNames(
      seed.committedSkillNames,
      resourceNoun: 'Skill',
      pathDerived: true,
    );
    _preflightCommittedNames(
      seed.committedAgentNames,
      resourceNoun: 'Agent',
      pathDerived: true,
    );
    _preflightCommittedNames(
      seed.committedMcpServerNames,
      resourceNoun: 'MCP server',
      pathDerived: false,
    );

    if (seed.explicitParent && seed.cwd) {
      throw const PluginScaffoldSetupUsageException(
        '`--cwd` and `--parent` cannot be used together.',
        code: 'conflicting-destination-options',
      );
    }
    if (seed.cwd) {
      _requireCurrentPluginDirectory();
    }

    final explicitParent = seed.parent;
    if (seed.explicitParent && explicitParent != null) {
      final trimmed = explicitParent.trim();
      if (trimmed.isEmpty) {
        throw const PluginScaffoldSetupUsageException(
          'The parent directory must not be blank.',
          code: 'invalid-parent',
        );
      }
      final parent = _absolute(trimmed);
      if (!_isDirectory(parent)) {
        throw PluginScaffoldSetupUsageException(
          'The parent directory "$parent" does not exist or is not a directory.',
          code: 'invalid-parent',
        );
      }
      final destination = _destination(parent, seed.packageName.trim());
      if (_exists(destination)) {
        throw PluginScaffoldSetupUsageException(
          'The destination "$destination" already exists.',
          code: 'occupied-destination',
        );
      }
    }
  }

  /// Validates [answers] against [seed] and converts them to domain values.
  PluginScaffoldSetupResolution resolve(
    PluginScaffoldSetupSeed seed,
    PluginScaffoldSetupAnswers answers,
  ) {
    final issues = <PluginSetupValidationIssue>[];
    final target = seed.target ?? answers.target;
    if (target == null) {
      issues.add(
        const PluginSetupValidationIssue(
          label: setupTargetLabel,
          code: 'required-target',
          message: 'Select a package target.',
        ),
      );
    } else {
      final packageError = PluginTargetDescriptor.of(target)
          .nameError(seed.packageName.trim());
      if (packageError != null) {
        issues.add(
          PluginSetupValidationIssue(
            label: setupTargetLabel,
            code: 'invalid-package-name',
            message:
                'The fixed package name is invalid for '
                '${pluginCreationTargetLabel(target)}: $packageError',
          ),
        );
      }
    }

    final String? pluginDirectory;
    final String? parent;
    final String destination;
    if (seed.cwd) {
      if (!_isDirectory(defaultParent)) {
        issues.add(
          PluginSetupValidationIssue(
            label: setupPluginDirectoryLabel,
            code: 'invalid-cwd',
            message:
                'The current working directory "$defaultParent" does not '
                'exist or is not a directory.',
          ),
        );
      }
      pluginDirectory = defaultParent;
      parent = null;
      destination = defaultParent;
    } else {
      final rawParent = seed.parent ?? answers.parent;
      final trimmedParent = rawParent.trim();
      parent = _absolute(
        trimmedParent.isEmpty ? defaultParent : trimmedParent,
      );
      var parentValid = true;
      if (!_isDirectory(parent)) {
        parentValid = false;
        issues.add(
          PluginSetupValidationIssue(
            label: setupParentLabel,
            code: 'invalid-parent',
            message:
                'The parent directory "$parent" does not exist or is not '
                'a directory.',
          ),
        );
      }
      destination = _destination(parent, seed.packageName.trim());
      if (parentValid && _exists(destination)) {
        issues.add(
          PluginSetupValidationIssue(
            label: setupParentLabel,
            code: 'occupied-destination',
            message: 'The destination "$destination" already exists.',
          ),
        );
      }
      pluginDirectory = null;
    }

    final skillParse = parseNewlineList(
      answers.additionalSkillNames,
      caseSensitive: false,
    );
    final agentParse = parseNewlineList(
      answers.additionalAgentNames,
      caseSensitive: false,
    );
    final mcpParse = parseNewlineList(answers.additionalMcpServerNames);

    if (target != null &&
        !pluginCreationTargetSupportsAgents(target) &&
        agentParse.entries.isNotEmpty) {
      issues.add(
        const PluginSetupValidationIssue(
          label: setupAdditionalAgentNamesLabel,
          code: 'unsupported-agent',
          message: 'The generic target does not support Agent resources.',
        ),
      );
    }

    _addInvalidNameIssue(
      issues,
      entries: skillParse.entries,
      label: setupAdditionalSkillNamesLabel,
      resourceNoun: 'Skill',
      pathDerived: true,
    );
    _addInvalidNameIssue(
      issues,
      entries: agentParse.entries,
      label: setupAdditionalAgentNamesLabel,
      resourceNoun: 'Agent',
      pathDerived: true,
    );
    _addInvalidNameIssue(
      issues,
      entries: mcpParse.entries,
      label: setupAdditionalMcpNamesLabel,
      resourceNoun: 'MCP server',
      pathDerived: false,
    );

    _addDuplicateIssue(
      issues,
      names: <String>[...seed.committedSkillNames, ...skillParse.entries],
      label: setupAdditionalSkillNamesLabel,
      resourceNoun: 'Skill',
      caseSensitive: false,
    );
    _addDuplicateIssue(
      issues,
      names: <String>[...seed.committedAgentNames, ...agentParse.entries],
      label: setupAdditionalAgentNamesLabel,
      resourceNoun: 'Agent',
      caseSensitive: false,
    );
    _addDuplicateIssue(
      issues,
      names: <String>[...seed.committedMcpServerNames, ...mcpParse.entries],
      label: setupAdditionalMcpNamesLabel,
      resourceNoun: 'MCP server',
      caseSensitive: true,
    );

    final skillNames = <String>[
      ...seed.committedSkillNames,
      ...skillParse.entries,
    ];
    final agentNames =
        target != null && pluginCreationTargetSupportsAgents(target)
        ? <String>[...seed.committedAgentNames, ...agentParse.entries]
        : seed.committedAgentNames;
    final mcpServerNames = <String>[
      ...seed.committedMcpServerNames,
      ...mcpParse.entries,
    ];
    if (skillNames.isEmpty && agentNames.isEmpty && mcpServerNames.isEmpty) {
      issues.add(
        const PluginSetupValidationIssue(
          label: setupAdditionalSkillNamesLabel,
          code: 'at-least-one-resource',
          message: 'Declare at least one Skill, Agent, or MCP server.',
        ),
      );
    }

    if (issues.isNotEmpty) {
      return PluginScaffoldSetupRejected(issues);
    }
    return PluginScaffoldSetupAccepted(
      PluginCreationSetup(
        packageName: seed.packageName.trim(),
        target: target!,
        parent: parent,
        pluginDirectory: pluginDirectory,
        destination: destination,
        skillNames: skillNames,
        agentNames: agentNames,
        mcpServerNames: mcpServerNames,
        committedSkillCount: seed.committedSkillNames.length,
        committedAgentCount: seed.committedAgentNames.length,
        committedMcpServerCount: seed.committedMcpServerNames.length,
      ),
    );
  }

  void _preflightCommittedNames(
    List<String> names, {
    required String resourceNoun,
    required bool pathDerived,
  }) {
    for (final raw in names) {
      final name = raw.trim();
      final invalid = pathDerived
          ? !isSafePluginPackagePathSegment(name)
          : name.isEmpty;
      if (invalid) {
        throw PluginScaffoldSetupUsageException(
          pathDerived
              ? 'A $resourceNoun name must be a single safe package path segment.'
              : 'An $resourceNoun name must not be blank.',
          code: 'invalid-resource-name',
        );
      }
    }
    final duplicate = _duplicateName(
      names.map((name) => name.trim()).toList(growable: false),
      caseSensitive: pathDerived ? false : true,
    );
    if (duplicate != null) {
      throw PluginScaffoldSetupUsageException(
        'The $resourceNoun "$duplicate" is already committed.',
        code: 'duplicate-resource-name',
      );
    }
  }

  void _addInvalidNameIssue(
    List<PluginSetupValidationIssue> issues, {
    required List<String> entries,
    required String label,
    required String resourceNoun,
    required bool pathDerived,
  }) {
    for (final entry in entries) {
      final invalid = pathDerived
          ? !isSafePluginPackagePathSegment(entry)
          : entry.isEmpty;
      if (invalid) {
        issues.add(
          PluginSetupValidationIssue(
            label: label,
            code: 'invalid-resource-name',
            message: pathDerived
                ? 'The $resourceNoun "$entry" must be a single safe package path segment.'
                : 'An $resourceNoun name must not be blank.',
          ),
        );
        return;
      }
    }
  }

  void _addDuplicateIssue(
    List<PluginSetupValidationIssue> issues, {
    required List<String> names,
    required String label,
    required String resourceNoun,
    required bool caseSensitive,
  }) {
    final duplicate = _duplicateName(names, caseSensitive: caseSensitive);
    if (duplicate != null) {
      issues.add(
        PluginSetupValidationIssue(
          label: label,
          code: 'duplicate-resource-name',
          message: 'The $resourceNoun "$duplicate" is already declared.',
        ),
      );
    }
  }

  String? _duplicateName(List<String> names, {required bool caseSensitive}) {
    final seen = <String>{};
    final duplicates = <String>{};
    for (final name in names) {
      final key = caseSensitive ? name : name.toLowerCase();
      if (!seen.add(key) && duplicates.add(key)) {
        return name;
      }
    }
    return null;
  }

  String _absolute(String path) =>
      _fileSystem.path.normalize(_fileSystem.path.absolute(path));

  String _destination(String parent, String packageName) =>
      _fileSystem.path.normalize(_fileSystem.path.join(parent, packageName));

  bool _isDirectory(String path) =>
      _fileSystem.typeSync(path, followLinks: false) ==
      fslib.FileSystemEntityType.directory;

  bool _exists(String path) =>
      _fileSystem.typeSync(path, followLinks: false) !=
      fslib.FileSystemEntityType.notFound;
}
