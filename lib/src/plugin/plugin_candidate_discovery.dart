import 'dart:io' show FileSystemEntityType;

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../pack/pack_models.dart';
import '../skill_validation.dart';
import '../validation/validation_diagnostics.dart';
import 'plugin_boundary.dart';
import 'plugin_catalog_source.dart';
import 'portable_plugin_package_report.dart';
import 'portable_plugin_package_validator.dart';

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
/// Discovery only reads. A declared catalog contributes exactly its roots;
/// a declared root that passes through a link is inventoried as an invalid
/// candidate without reading through the link, so it refuses only when it is
/// selected. Without a catalog, discovery inspects only the Plugin discovery
/// root: its own `plugin.json`, or else the `plugin.json` of its immediate
/// child directories. It never recurses deeper and never traverses a link;
/// a chosen discovery root inside another Plugin boundary refuses.
final class const PluginCandidateDiscovery({
  final fslib.FileSystem fileSystem = const local.LocalFileSystem(),
}) {
  /// The candidates of the Pack source rooted at [sourceRoot], sorted by
  /// Pack-relative root.
  ///
  /// [omittedLinkPaths] are the Pack-relative `/` paths of source links the
  /// acquisition left out of the materialized tree. A Plugin that lost such
  /// a member is incomplete, so its report carries an error: the package is
  /// never validated, previewed or installed without it.
  List<PluginCandidate> discover(
    String sourceRoot,
    PluginCandidateSource source, {
    Iterable<String> omittedLinkPaths = const <String>[],
  }) {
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
      final declared = source is DeclaredPluginRoots;
      final linked = declared ? _linkedSegment(sourceRoot, root) : null;
      final path =
          linked ?? _containedPath(sourceRoot, root, subject: 'Plugin root');
      candidates.add(
        PluginCandidate(
          root: root,
          path: path,
          report: linked != null
              ? _linkedRootReport(path, root)
              : _withOmittedLinks(
                  validator.validate(path),
                  root,
                  omittedLinkPaths,
                ),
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
    if (relativeRoot != '.') {
      final segments = relativeRoot.split('/');
      final enclosing = enclosingPluginRoot(
        sourceRoot: sourceRoot,
        relativePath: segments.length == 1
            ? '.'
            : segments.take(segments.length - 1).join('/'),
        fileSystem: fileSystem,
      );
      if (enclosing != null) {
        throw MambaException(
          'The Plugin discovery root '
          '"${ValidationDiagnostics.escape(relativeRoot)}" is inside the Plugin '
          'root "${ValidationDiagnostics.escape(enclosing)}"; one Plugin '
          'package never contains another, so choose a discovery root outside '
          'it.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
    }
    if (_hasMarker(directory)) return [relativeRoot];
    final roots = <String>[];
    for (final entity
        in fileSystem.directory(directory).listSync(followLinks: false)) {
      if (fileSystem.typeSync(entity.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        continue;
      }
      if (!_hasMarker(entity.path)) continue;
      final name = fileSystem.path.basename(entity.path);
      roots.add(relativeRoot == '.' ? name : '$relativeRoot/$name');
    }
    return roots;
  }

  bool _hasMarker(String directory) =>
      hasPluginMarker(directory, fileSystem: fileSystem);

  /// The lexical absolute path of a declared [relative] root when one of its
  /// segments is a link, or null when the root never passes through a link.
  String? _linkedSegment(String sourceRoot, String relative) {
    if (relative == '.') return null;
    var current = sourceRoot;
    var linked = false;
    for (final segment in relative.split('/')) {
      current = fileSystem.path.join(current, segment);
      if (!linked &&
          fileSystem.typeSync(current, followLinks: false) ==
              FileSystemEntityType.link) {
        linked = true;
      }
    }
    return linked ? current : null;
  }

  /// The invalid report of a declared root that passes through a link. The
  /// package behind the link is never read.
  PortablePluginPackageReport _linkedRootReport(String path, String root) =>
      PortablePluginPackageReport(
        root: path,
        diagnostics: [
          ValidationDiagnostic(
            code: 'PLUGIN_ROOT_LINK',
            category: DiagnosticCategory.specification,
            severity: DiagnosticSeverity.error,
            field: null,
            message:
                'The Plugin root must not pass through a linked alias: '
                '${ValidationDiagnostics.escape(root)}.',
          ),
        ],
        manifestName: null,
        skills: const [],
        mcpState: PortablePluginMcpState.absent,
        mcpServerNames: const [],
        extensionNamespaces: const [],
      );

  /// [report] with an error for every omitted source link inside the Plugin
  /// [root], whose package is then incomplete.
  PortablePluginPackageReport _withOmittedLinks(
    PortablePluginPackageReport report,
    String root,
    Iterable<String> omittedLinkPaths,
  ) {
    // The containment comparison folds case like the catalog parser: on a
    // case-insensitive filesystem an omitted link whose casing differs from
    // the declared root still names a member of the same Plugin.
    final foldedRoot = root.toLowerCase();
    final omitted = [
      for (final path in omittedLinkPaths)
        if (pluginBoundaryContains(foldedRoot, path.toLowerCase())) path,
    ]..sort();
    if (omitted.isEmpty) return report;
    return PortablePluginPackageReport(
      root: report.root,
      diagnostics: [
        ...report.diagnostics,
        for (final path in omitted)
          ValidationDiagnostic(
            code: 'PLUGIN_LINK_OMITTED',
            category: DiagnosticCategory.specification,
            severity: DiagnosticSeverity.error,
            field: null,
            message:
                'The acquisition omitted the source link '
                '${ValidationDiagnostics.escape(path)}, so the Plugin package '
                'is incomplete.',
          ),
      ],
      manifestName: report.manifestName,
      skills: report.skills,
      mcpState: report.mcpState,
      mcpServerNames: report.mcpServerNames,
      extensionNamespaces: report.extensionNamespaces,
    );
  }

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
