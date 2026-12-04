import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../skill_validation.dart';
import '../validation/validation_diagnostics.dart';
import 'plugin_harness_package_validation.dart';
import 'plugin_package_report.dart';
import 'plugin_package_validation.dart';
import 'plugin_target.dart';
import 'portable_plugin_package_report.dart';
import 'portable_plugin_package_validator.dart';

/// Validates one directory as a plugin package for one [PluginTarget] and
/// returns the common [PluginPackageReport].
///
/// This is the library surface `plugin validate` calls after eligibility
/// and detection: [pluginPackageRootStatus] decides whether the root may
/// be validated at all, and `detectPluginPackageTarget` selects the target
/// when `--target` is absent. Roots that are missing, non-directories,
/// linked, or carry no target marker are usage refusals handled by those
/// functions — never verdicts produced here.
///
/// Validation is read-only: it never executes or probes package content,
/// never writes anything, and never reads outside the package root.
final class PluginPackageValidator {
  const PluginPackageValidator({
    this.fileSystem = const local.LocalFileSystem(),
  });

  /// The injected filesystem.
  final fslib.FileSystem fileSystem;

  /// Validates [packageRoot] as a package for [target].
  ///
  /// Package problems become diagnostics; only a blank path is refused.
  PluginPackageReport validate(String packageRoot, PluginTarget target) {
    if (packageRoot.trim().isEmpty) {
      throw MambaException('The plugin package root must not be blank.');
    }
    return switch (target) {
      PluginTarget.portable => _validatePortable(packageRoot),
      PluginTarget.claude ||
      PluginTarget.antigravity => HarnessPluginPackageValidator(
        fileSystem: fileSystem,
      ).validate(packageRoot, target),
    };
  }

  /// Runs the portable validator, then applies the shared package checks
  /// the portable report does not cover: Skills frontmatter and the
  /// not-assessed inventory for portable `extensions`.
  PluginPackageReport _validatePortable(String packageRoot) {
    final inner = PortablePluginPackageValidator(
      fileSystem: fileSystem,
    ).validate(packageRoot);
    final skills = <PluginPackageSkill>[
      for (final skill in inner.skills)
        PluginPackageSkill(name: skill.name, path: skill.path),
    ];
    final diagnostics = List<ValidationDiagnostic>.of(inner.diagnostics);
    appendSkillFrontmatterDiagnostics(
      fileSystem,
      inner.root,
      skills,
      diagnostics,
    );
    return PluginPackageReport(
      root: inner.root,
      target: PluginTarget.portable,
      diagnostics: diagnostics,
      manifestName: inner.manifestName,
      skills: skills,
      mcpState: _mcpState(inner.mcpState),
      mcpServerNames: inner.mcpServerNames,
      notAssessed: _portableNotAssessed(inner),
    );
  }

  static PluginPackageMcpState _mcpState(PortablePluginMcpState state) =>
      switch (state) {
        PortablePluginMcpState.absent => PluginPackageMcpState.absent,
        PortablePluginMcpState.empty => PluginPackageMcpState.empty,
        PortablePluginMcpState.nonEmpty => PluginPackageMcpState.nonEmpty,
        PortablePluginMcpState.invalid => PluginPackageMcpState.invalid,
      };

  /// Portable `extensions` content is never interpreted; each inventoried
  /// namespace — declared in `plugin.json` or present as a top-level
  /// directory — is reported as not assessed.
  static List<PluginNotAssessedEntry> _portableNotAssessed(
    PortablePluginPackageReport inner,
  ) {
    final entries = <PluginNotAssessedEntry>[];
    for (final namespace in inner.extensionNamespaces) {
      for (final source in namespace.sources) {
        entries.add(
          PluginNotAssessedEntry(
            path: source == PortablePluginExtensionSource.manifest
                ? 'plugin.json:extensions.'
                      '${ValidationDiagnostics.key(namespace.namespace)}'
                : '${namespace.namespace}/',
            detail: source == PortablePluginExtensionSource.manifest
                ? 'Extension namespace declared in plugin.json; content '
                      'not assessed.'
                : 'Extension directory; content not assessed.',
          ),
        );
      }
    }
    entries.sort((left, right) => left.path.compareTo(right.path));
    return entries;
  }
}
