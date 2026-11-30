import 'dart:io' show FileSystemEntityType;

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../pack/pack_models.dart';
import '../validation/validation_diagnostics.dart';
import 'plugin_catalog_source.dart';
import 'portable_plugin_package_report.dart';
import 'portable_plugin_package_validator.dart';

/// The root marker of a Portable Plugin package.
const portablePluginManifestFile = 'plugin.json';

/// One Portable Plugin candidate of a Pack source.
///
/// A candidate is identified by its Pack-relative package [root]. The
/// manifest name and the static package validation are reported separately:
/// neither the root nor a client label changes the manifest name.
final class PluginCandidate {
  new({required this.root, required this.path, required this.report});

  /// The Pack-relative package root, using `/` separators (`.` for the Pack
  /// source root itself).
  final String root;

  /// The absolute package root inside the reviewed source.
  final String path;

  /// The static Agent Plugins package validation of the candidate.
  final PortablePluginPackageReport report;

  /// The manifest `name`, when the manifest declares a valid one.
  String? get manifestName => report.manifestName;

  /// Whether the package satisfies the portable package contract.
  bool get valid => report.valid;

  Map<String, Object?> toJson() => <String, Object?>{
    'root': root,
    'manifestName': manifestName,
    'valid': valid,
    'package': report.toJson(),
  };
}

/// Inventories the Portable Plugin candidates of one Pack source.
///
/// Discovery only reads. A declared catalog contributes exactly its roots.
/// Without a catalog, discovery inspects only the Plugin discovery root: its
/// own `plugin.json`, or else the `plugin.json` of its immediate child
/// directories. It never recurses deeper and never traverses a link.
final class const PluginCandidateDiscovery({
  final fslib.FileSystem fileSystem = const local.LocalFileSystem(),
}) {
  /// The candidates of the Pack source rooted at [sourceRoot], sorted by
  /// Pack-relative root.
  List<PluginCandidate> discover(
    String sourceRoot,
    PluginCandidateSource source,
  ) {
    final roots = switch (source) {
      DeclaredPluginRoots(:final entries) => [
        for (final entry in entries) entry.path,
      ],
      PluginDiscoveryRoot(:final relativeRoot) => _discoverRoots(
        sourceRoot,
        relativeRoot,
      ),
    };
    final validator = PortablePluginPackageValidator(fileSystem: fileSystem);
    final candidates = <PluginCandidate>[];
    for (final root in roots) {
      final path = _containedPath(sourceRoot, root, subject: 'Plugin root');
      candidates.add(
        PluginCandidate(
          root: root,
          path: path,
          report: validator.validate(path),
        ),
      );
    }
    candidates.sort((left, right) => left.root.compareTo(right.root));
    return List<PluginCandidate>.unmodifiable(candidates);
  }

  /// The package roots found under one catalog-less discovery root.
  List<String> _discoverRoots(String sourceRoot, String relativeRoot) {
    final directory = _containedPath(
      sourceRoot,
      relativeRoot,
      subject: 'Plugin discovery root',
    );
    final type = fileSystem.typeSync(directory, followLinks: false);
    if (type != FileSystemEntityType.directory) {
      throw MambaException(
        'The Plugin discovery root must be a real directory inside the Pack '
        'source: ${ValidationDiagnostics.escape(relativeRoot)}.',
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }
    if (_hasManifest(directory)) return [relativeRoot];
    final roots = <String>[];
    for (final entity
        in fileSystem.directory(directory).listSync(followLinks: false)) {
      if (fileSystem.typeSync(entity.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        continue;
      }
      if (!_hasManifest(entity.path)) continue;
      final name = fileSystem.path.basename(entity.path);
      roots.add(relativeRoot == '.' ? name : '$relativeRoot/$name');
    }
    return roots;
  }

  /// Whether [directory] holds a `plugin.json` entry of any type.
  bool _hasManifest(String directory) =>
      fileSystem.typeSync(
        fileSystem.path.join(directory, portablePluginManifestFile),
        followLinks: false,
      ) !=
      FileSystemEntityType.notFound;

  /// The absolute path of a Pack-relative [relative] path, refusing any
  /// linked segment so that discovery never leaves the Pack source.
  String _containedPath(
    String sourceRoot,
    String relative, {
    required String subject,
  }) {
    if (relative == '.') return sourceRoot;
    var current = sourceRoot;
    for (final segment in relative.split('/')) {
      if (segment.isEmpty || segment == '.' || segment == '..') {
        throw MambaException(
          'The $subject must be a contained Pack-relative path: '
          '${ValidationDiagnostics.escape(relative)}.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      current = fileSystem.path.join(current, segment);
      if (fileSystem.typeSync(current, followLinks: false) ==
          FileSystemEntityType.link) {
        throw MambaException(
          'The $subject must not pass through a linked alias: '
          '${ValidationDiagnostics.escape(relative)}.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    }
    return current;
  }
}
