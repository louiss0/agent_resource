import 'dart:io';

import 'package:file/file.dart' as fslib;

import '../harness/cli_executable_lookup.dart';
import '../harness/harness_catalog.dart';
import '../services/lifecycle_state_service.dart';
import 'installation_plan.dart';

/// The consuming harnesses a Skill installation should target by default.
///
/// A harness is detected when any of its installation roots exists, its user
/// configuration root exists, or one of its detection executables resolves on
/// PATH. Detection never executes the executable.
Set<InstallationTarget> detectSkillInstallationTargets(
  LifecycleContext context,
  fslib.FileSystem fileSystem,
) {
  bool directory(String path) =>
      fileSystem.typeSync(path, followLinks: false) ==
      FileSystemEntityType.directory;
  final catalog = HarnessCatalog.instance;
  final userScope = context.scope == LifecycleScope.user;
  final detected = <InstallationTarget>{};
  for (final id in catalog.skillInstallationTargets) {
    final spec = catalog.requireSkillInstallation(id);
    final roots = <String>{
      spec.root(context, userScope: userScope),
      if (spec.installationRoot == SkillInstallationRoot.shared)
        context.sharedSkillsRoot(),
    };
    final found =
        roots.any(directory) ||
        directory(catalog.userConfigRoot(id, context)) ||
        spec.detectionExecutables.any(
          (name) => cliExecutableOnPath(
            name,
            environment: context.options.environment,
            fileSystem: fileSystem,
          ),
        );
    if (found) detected.add(InstallationTarget.values.byName(id.wireName));
  }
  return detected;
}
