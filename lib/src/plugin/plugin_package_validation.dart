import 'dart:convert';
import 'dart:io' show FileSystemEntityType, FileSystemException;

import 'package:file/file.dart' as fslib;

import '../shared/bounded_json.dart';
import '../skill_validation.dart';
import 'plugin_package_report.dart';

const _maxJsonBytes = 1048576;
const _maxLinkHops = 40;

/// Shared read-only machinery for plugin package validators.
///
/// Owns the package root lifecycle — existence and type checks, link
/// resolution, and the whole-tree containment walk — plus the bounded
/// JSON document reader and the `skills/<skill>/SKILL.md` inventory every
/// target shares. Per-target manifest, MCP, and extension checks build on
/// top; this class never executes package content and never reads outside
/// the filesystem-resolved package root.
final class PluginPackageValidation {
  PluginPackageValidation(this.fs, String packageRoot)
    : root = fs.path.normalize(fs.directory(packageRoot).absolute.path);

  /// The injected filesystem.
  final fslib.FileSystem fs;

  /// The absolute, lexically normalized package root.
  final String root;

  /// The filesystem-resolved package root, assigned by [prepare] once the
  /// root is known to be a directory.
  late final String resolvedRoot;

  /// Every diagnostic recorded so far, in discovery order.
  final List<ValidationDiagnostic> diagnostics = <ValidationDiagnostic>[];

  final _escapes = <String>{};

  /// Runs the shared root lifecycle: existence and type checks, link
  /// resolution, and the whole-tree containment walk. Returns false when
  /// the root itself is unusable; the diagnostic is already recorded.
  bool prepare() {
    final rootType = fs.typeSync(root);
    if (rootType == FileSystemEntityType.notFound) {
      error('PLUGIN_ROOT_MISSING', null, 'The Plugin root does not exist.');
      return false;
    }
    if (rootType != FileSystemEntityType.directory) {
      error('PLUGIN_ROOT_TYPE', null, 'The Plugin root must be a directory.');
      return false;
    }
    resolvedRoot = fs.directory(root).resolveSymbolicLinksSync();
    _checkPackagePaths();
    return true;
  }

  int get errorCount => diagnostics
      .where((diagnostic) => diagnostic.severity == DiagnosticSeverity.error)
      .length;

  void error(String code, String? field, String message) =>
      diagnostics.add(
        ValidationDiagnostic(
          code: code,
          category: DiagnosticCategory.specification,
          severity: DiagnosticSeverity.error,
          field: field,
          message: message,
        ),
      );

  void warning(String code, String? field, String message) =>
      diagnostics.add(
        ValidationDiagnostic(
          code: code,
          category: DiagnosticCategory.advisory,
          severity: DiagnosticSeverity.warning,
          field: field,
          message: message,
        ),
      );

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
      } on FileSystemException catch (exception) {
        error(
          'PLUGIN_PATH_UNREADABLE',
          relativePath(directory),
          'The package directory could not be listed: ${exception.message}',
        );
        continue;
      }
      final subdirectories = <String>[];
      for (final child in children) {
        final type = fs.typeSync(child.path, followLinks: false);
        if (type == FileSystemEntityType.link) {
          contained(relativePath(child.path));
        } else if (type == FileSystemEntityType.directory) {
          subdirectories.add(child.path);
        }
      }
      pending.addAll(subdirectories.reversed);
    }
  }

  /// Whether the package-relative [relativePath] resolves inside the
  /// package root. An escape is diagnosed once per path.
  bool contained(String relativePath) {
    if (_escapes.contains(relativePath)) return false;
    final absolute = fs.path.join(root, relativePath);
    if (withinRoot(resolveLinks(absolute))) return true;
    _escapes.add(relativePath);
    error(
      'PLUGIN_PATH_ESCAPE',
      relativePath,
      'The package path resolves outside the Plugin root.',
    );
    return false;
  }

  /// Resolves [absolute] through every existing link. Missing trailing
  /// segments are appended to their deepest resolved ancestor, and
  /// dangling links are followed lexically, so a path that does not exist
  /// yet is still judged by where it would land.
  ///
  /// When the filesystem cannot resolve a link chain (a dangling chain or
  /// a loop), every link hop is followed lexically and must itself sit
  /// inside the package root; a hop outside the root makes the path
  /// unresolvable and null is returned, so a loop that passes outside the
  /// root is never judged by wherever the hop budget happened to stop.
  String? resolveLinks(String absolute, [int hops = 0]) {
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
    final resolvedParent = resolveLinks(parent, hops);
    if (resolvedParent == null) return null;
    final candidate = path.join(resolvedParent, path.basename(absolute));
    if (fs.typeSync(absolute, followLinks: false) !=
        FileSystemEntityType.link) {
      return candidate;
    }
    if (hops > 0 && !withinRoot(candidate)) return null;
    if (hops >= _maxLinkHops) return candidate;
    final target = fs.link(absolute).targetSync();
    return resolveLinks(
      path.normalize(
        path.isAbsolute(target) ? target : path.join(resolvedParent, target),
      ),
      hops + 1,
    );
  }

  /// Whether [resolved] sits inside the filesystem-resolved package root.
  /// Exposed for per-target checks that resolve package-relative values.
  bool withinRoot(String? resolved) =>
      resolved != null &&
      (fs.path.equals(resolvedRoot, resolved) ||
          fs.path.isWithin(resolvedRoot, resolved));

  /// The package-relative form of [absolute], using `/` separators.
  String relativePath(String absolute) =>
      fs.path.split(fs.path.relative(absolute, from: root)).join('/');

  // ---------------------------------------------------------------------------
  // Plugin-relative paths

  /// Checks that a plugin-relative path stays inside the package root
  /// lexically and, when it exists, through links. An escape is diagnosed
  /// as `PLUGIN_MCP_PATH_ESCAPE` at [field].
  void checkPluginPath(String field, String relative) {
    final segments = relative.split('/').where((part) => part.isNotEmpty);
    final absolute = fs.path.normalize(
      fs.path.joinAll([root, ...segments]),
    );
    var contained =
        fs.path.equals(root, absolute) || fs.path.isWithin(root, absolute);
    if (contained) {
      contained = withinRoot(resolveLinks(absolute));
    }
    if (!contained) {
      error(
        'PLUGIN_MCP_PATH_ESCAPE',
        field,
        'The plugin-relative path resolves outside the Plugin root.',
      );
    }
  }

  /// Checks that a `${PLUGIN_DATA}`-relative path stays inside the plugin
  /// data directory. The client chooses that directory, so only a lexical
  /// depth check is possible; it still catches every statically visible
  /// escape. An escape is diagnosed as `PLUGIN_MCP_PATH_ESCAPE` at
  /// [field].
  void checkPluginDataPath(String field, String relative) {
    var depth = 0;
    for (final segment in relative.split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      depth += segment == '..' ? -1 : 1;
      if (depth < 0) {
        error(
          'PLUGIN_MCP_PATH_ESCAPE',
          field,
          r'The ${PLUGIN_DATA} path resolves outside the plugin data '
              'directory.',
        );
        return;
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Skills

  /// Inventories the immediate `skills/<skill>/` children carrying a
  /// regular-file `SKILL.md`, in directory listing order. Skills whose
  /// directory or marker escapes the package root are skipped; marker
  /// anomalies are warnings, never errors.
  List<PluginPackageSkill> inventorySkills() {
    const skillsPath = 'skills';
    final skills = <PluginPackageSkill>[];
    final absolute = fs.path.join(root, skillsPath);
    if (fs.typeSync(absolute, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return skills;
    }
    if (!contained(skillsPath)) return skills;
    if (fs.typeSync(absolute) != FileSystemEntityType.directory) {
      error(
        'PLUGIN_SKILLS_TYPE',
        skillsPath,
        'skills must be a directory when present.',
      );
      return skills;
    }

    final List<fslib.FileSystemEntity> children;
    try {
      children = fs.directory(absolute).listSync(followLinks: false);
    } on FileSystemException catch (exception) {
      error(
        'PLUGIN_PATH_UNREADABLE',
        skillsPath,
        'The skills directory could not be listed: ${exception.message}',
      );
      return skills;
    }
    for (final child in children) {
      final name = fs.path.basename(child.path);
      final skillPath = '$skillsPath/$name';
      if (!contained(skillPath)) continue;
      if (fs.typeSync(child.path) != FileSystemEntityType.directory) continue;

      final markerPath = '$skillPath/SKILL.md';
      final marker = fs.path.join(child.path, 'SKILL.md');
      if (fs.typeSync(marker, followLinks: false) ==
          FileSystemEntityType.notFound) {
        warning(
          'PLUGIN_SKILL_MARKER_MISSING',
          skillPath,
          'The skills child has no SKILL.md and is not a Skill.',
        );
        continue;
      }
      if (!contained(markerPath)) continue;
      if (fs.typeSync(marker) != FileSystemEntityType.file) {
        warning(
          'PLUGIN_SKILL_MARKER_TYPE',
          markerPath,
          'SKILL.md is not a regular file, so the child is not a Skill.',
        );
        continue;
      }
      skills.add(PluginPackageSkill(name: name, path: skillPath));
    }
    return skills;
  }

  // ---------------------------------------------------------------------------
  // JSON documents

  /// Reads a package JSON document and returns its top-level object, or
  /// null after diagnosing why it could not be used. Parsing is bounded
  /// and strict: duplicate keys, excessive depth, and non-finite numbers
  /// are rejected.
  Map<String, Object?>? readJsonObject(
    String relativePath, {
    required String prefix,
    required String label,
    required bool required,
  }) {
    final absolute = fs.path.join(root, relativePath);
    if (fs.typeSync(absolute, followLinks: false) ==
        FileSystemEntityType.notFound) {
      if (required) {
        error('${prefix}_MISSING', null, 'The Plugin root has no $label.');
      }
      return null;
    }
    if (!contained(relativePath)) return null;
    if (fs.typeSync(absolute) != FileSystemEntityType.file) {
      error('${prefix}_TYPE', relativePath, '$label must be a regular file.');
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
    } on FileSystemException catch (exception) {
      error(
        '${prefix}_UNREADABLE',
        relativePath,
        '$label could not be read: ${exception.message}',
      );
      return null;
    }
    if (bytes.length > _maxJsonBytes) {
      error(
        '${prefix}_SIZE_LIMIT',
        relativePath,
        '$label exceeds $_maxJsonBytes bytes.',
      );
      return null;
    }

    final Object? decoded;
    try {
      decoded = parseStrictJson(utf8.decode(bytes));
    } on FormatException {
      error('${prefix}_JSON', relativePath, '$label is not valid UTF-8 JSON.');
      return null;
    }
    if (decoded is! Map<String, Object?>) {
      error(
        '${prefix}_OBJECT',
        relativePath,
        '$label must contain a top-level JSON object.',
      );
      return null;
    }
    return decoded;
  }
}

/// Runs `validateSkill` frontmatter validation for each inventoried
/// [skills] entry and appends the findings to [diagnostics].
///
/// Package policy: a `SKILL.md` link that the containment walk already
/// proved stays inside the package root is read through
/// (`allowLinkedMarker`); the standalone skill profile's refusal of every
/// link does not apply inside a package. Diagnostics are re-anchored from
/// the skill directory to the package-relative `skills/<name>/SKILL.md`
/// path so every finding carries its package location. Skills are checked
/// in name order so the appended diagnostics are deterministic.
void appendSkillFrontmatterDiagnostics(
  fslib.FileSystem fs,
  String packageRoot,
  List<PluginPackageSkill> skills,
  List<ValidationDiagnostic> diagnostics,
) {
  final sorted = List<PluginPackageSkill>.of(skills)
    ..sort((left, right) => left.name.compareTo(right.name));
  for (final skill in sorted) {
    final report = validateSkill(
      fs.path.join(packageRoot, skill.path),
      expectedDirectoryName: skill.name,
      allowLinkedMarker: true,
      fs: fs,
    );
    for (final diagnostic in report.diagnostics) {
      diagnostics.add(
        ValidationDiagnostic(
          code: diagnostic.code,
          category: diagnostic.category,
          severity: diagnostic.severity,
          field:
              '${skill.path}/SKILL.md'
              '${diagnostic.field == null ? '' : ':${diagnostic.field}'}',
          message: diagnostic.message,
        ),
      );
    }
  }
}
