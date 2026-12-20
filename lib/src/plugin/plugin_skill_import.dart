import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;

import 'plugin_package_paths.dart';
import 'plugin_package_source.dart';

/// A validation or collision error produced while importing a plugin skill.
final class PluginSkillImportException implements Exception {
  const PluginSkillImportException(this.message, {this.exitCode = 4});

  final String message;
  final int exitCode;

  @override
  String toString() => message;
}

/// One imported skill paired with its source locator for run-time evidence.
///
/// [sourcePath] is never persisted into the published package (import is a
/// pure copy).
final class PluginImportedSkill {
  const PluginImportedSkill({required this.skill, required this.sourcePath});

  final PluginSkill skill;
  final String sourcePath;

  String get name => skill.name;
}

/// Kind of same-kind skill collision.
enum PluginSkillCollisionKind {
  /// Two imported skills collide with each other.
  importToImport,

  /// A fresh skill name collides with an imported skill.
  freshToImport,
}

/// One detected same-kind skill namespace collision.
final class PluginSkillCollision {
  const PluginSkillCollision({
    required this.kind,
    required this.importedName,
    required this.otherName,
    this.importedSource,
  });

  final PluginSkillCollisionKind kind;
  final String importedName;
  final String otherName;
  final String? importedSource;

  String formatDiagnostic() {
    return switch (kind) {
      PluginSkillCollisionKind.importToImport =>
        'Skill import collision (import vs import): '
            '"$importedName" collides with "$otherName". '
            'Imported skill identities are immutable; deselect one of the '
            'conflicting --import-skill flags.',
      PluginSkillCollisionKind.freshToImport =>
        'Skill collision (fresh vs import): '
            'fresh skill "$otherName" collides with imported skill '
            '"$importedName". Rename the fresh --skill or deselect the '
            'conflicting --import-skill.',
    };
  }
}

/// Loads one exact local skill folder into the canonical [PluginSkill] model.
///
/// The locator must point directly to a directory containing `SKILL.md`.
/// Container directories (directories without `SKILL.md`), missing paths, and
/// regular files are validation errors.
PluginImportedSkill loadLocalExactSkill(
  String locator, {
  fslib.FileSystem fileSystem = const local.LocalFileSystem(),
}) {
  final trimmed = locator.trim();
  if (trimmed.isEmpty) {
    throw const PluginSkillImportException(
      '--import-skill path must not be blank.',
    );
  }
  final pathContext = fileSystem.path;
  final normalized = pathContext.canonicalize(trimmed);
  final entityType = fileSystem.typeSync(normalized, followLinks: true);
  if (entityType == fslib.FileSystemEntityType.notFound) {
    throw PluginSkillImportException(
      '--import-skill path "$locator" does not exist.',
    );
  }
  if (entityType != fslib.FileSystemEntityType.directory) {
    throw PluginSkillImportException(
      '--import-skill path "$locator" must be a skill directory containing '
      'SKILL.md, not a file.',
    );
  }

  final skillMdPath = pathContext.join(normalized, 'SKILL.md');
  if (fileSystem.typeSync(skillMdPath, followLinks: true) !=
      fslib.FileSystemEntityType.file) {
    throw PluginSkillImportException(
      '--import-skill path "$locator" is missing SKILL.md. '
      'Local skill locators must end at the skill folder itself; '
      'container directories are not allowed.',
    );
  }

  final name = pathContext.basename(normalized);
  if (!isSafePluginPackagePathSegment(name)) {
    throw PluginSkillImportException(
      '--import-skill folder name "$name" is not a safe package path segment.',
    );
  }

  final dir = fileSystem.directory(normalized);
  final files = <String, List<int>>{};
  for (final entity in dir.listSync(recursive: true, followLinks: false)) {
    if (entity is! fslib.File) continue;
    final relative = pathContext.relative(entity.path, from: normalized);
    final posixRelative = pathContext.split(relative).join('/');
    files[posixRelative] = entity.readAsBytesSync();
  }
  final sortedFiles = <String, List<int>>{
    for (final key in files.keys.toList()..sort()) key: files[key]!,
  };
  return PluginImportedSkill(
    skill: PluginSkill(name: name, files: sortedFiles),
    sourcePath: normalized,
  );
}

/// Checks same-kind skill namespace collisions (case-insensitive) among
/// [imported] skills and between [imported] skills and [freshNames].
List<PluginSkillCollision> checkPluginSkillCollisions({
  required List<PluginImportedSkill> imported,
  required List<String> freshNames,
}) {
  final collisions = <PluginSkillCollision>[];
  final seenImported = <String, PluginImportedSkill>{};
  for (final entry in imported) {
    final key = entry.name.toLowerCase();
    final prior = seenImported[key];
    if (prior != null) {
      collisions.add(
        PluginSkillCollision(
          kind: PluginSkillCollisionKind.importToImport,
          importedName: prior.name,
          otherName: entry.name,
          importedSource: entry.sourcePath,
        ),
      );
    } else {
      seenImported[key] = entry;
    }
  }
  for (final freshName in freshNames) {
    final key = freshName.toLowerCase();
    final prior = seenImported[key];
    if (prior != null) {
      collisions.add(
        PluginSkillCollision(
          kind: PluginSkillCollisionKind.freshToImport,
          importedName: prior.name,
          otherName: freshName,
          importedSource: prior.sourcePath,
        ),
      );
    }
  }
  return collisions;
}

/// Throws [PluginSkillImportException] if any collision exists.
void throwIfPluginSkillCollisions(List<PluginSkillCollision> collisions) {
  if (collisions.isEmpty) return;
  final message = collisions.map((c) => c.formatDiagnostic()).join('\n');
  throw PluginSkillImportException(message, exitCode: 4);
}
