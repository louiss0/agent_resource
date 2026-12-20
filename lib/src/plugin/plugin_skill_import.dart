import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;

import 'plugin_import_collisions.dart';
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
List<PluginImportCollision> checkPluginSkillCollisions({
  required List<PluginImportedSkill> imported,
  required List<String> freshNames,
}) {
  return findPluginImportCollisions(
    importedNames: <String>[for (final entry in imported) entry.name],
    freshNames: freshNames,
    noun: 'Skill',
    flag: '--import-skill',
    caseInsensitive: true,
    importedSources: <String?>[for (final entry in imported) entry.sourcePath],
  );
}

/// Throws [PluginSkillImportException] if any collision exists.
void throwIfPluginSkillCollisions(List<PluginImportCollision> collisions) {
  if (collisions.isEmpty) return;
  final message = collisions.map((c) => c.formatDiagnostic()).join('\n');
  throw PluginSkillImportException(message, exitCode: 4);
}
