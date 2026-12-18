import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;

import '../plugin/plugin_creation_validation.dart';
import '../plugin/plugin_package_paths.dart';
import '../plugin/plugin_package_source.dart';

/// The largest single presentation asset source that may be copied.
const pluginPresentationAssetMaxFileBytes = 8 * 1024 * 1024;

/// The largest aggregate byte count of one presentation asset copy plan.
const pluginPresentationAssetMaxAggregateBytes = 64 * 1024 * 1024;

/// Which target-presentation field an asset copy belongs to.
enum PluginPresentationAssetRole { icon, logo }

/// One operator-selected presentation asset source and its editable package
/// destination reference.
final class PluginPresentationAssetSelection {
  const PluginPresentationAssetSelection({
    required this.role,
    required this.packagePath,
    required this.sourcePath,
  });

  /// The presentation field this asset belongs to.
  final PluginPresentationAssetRole role;

  /// The authored package path exactly as it should appear in the manifest.
  final String packagePath;

  /// The local source file path selected through the file picker.
  final String sourcePath;
}

/// One admitted asset copy assignment.
final class PluginPresentationAssetCopyAssignment {
  const PluginPresentationAssetCopyAssignment({
    required this.role,
    required this.asset,
  });

  /// The presentation field this asset belongs to.
  final PluginPresentationAssetRole role;

  /// The exact bytes planned for the authored package path.
  final PluginPresentationAsset asset;
}

/// The in-memory copy plan for referenced icon/logo assets.
///
/// Planning copies no file into the package destination. It only admits the
/// source and carries exact bytes forward for the emitter, which remains the
/// single byte-exact package-tree construction seam.
final class PluginPresentationAssetCopyPlan {
  PluginPresentationAssetCopyPlan(
    List<PluginPresentationAssetCopyAssignment> assignments,
  ) : assignments = List<PluginPresentationAssetCopyAssignment>.unmodifiable(
        assignments,
      );

  /// Admitted assignments in operator-visible field order.
  final List<PluginPresentationAssetCopyAssignment> assignments;

  /// Aggregate source bytes carried by this plan.
  int get totalBytes => assignments.fold<int>(
    0,
    (total, assignment) => total + assignment.asset.bytes.length,
  );

  /// Returns the admitted asset for [role], or null when that field is absent.
  PluginPresentationAsset? assetFor(PluginPresentationAssetRole role) {
    for (final assignment in assignments) {
      if (assignment.role == role) return assignment.asset;
    }
    return null;
  }
}

/// A value-free presentation asset admission failure.
final class PluginPresentationAssetIssue {
  const PluginPresentationAssetIssue({
    required this.role,
    required this.code,
    required this.message,
    required this.targetsPackagePath,
  });

  /// The presentation field this issue belongs to.
  final PluginPresentationAssetRole role;

  /// Machine-readable validation category.
  final String code;

  /// Human-readable problem text. The text may name paths and budgets but
  /// never includes source file bytes.
  final String message;

  /// Whether this issue targets the package-path field rather than the
  /// source-picker field.
  final bool targetsPackagePath;

  @override
  String toString() => message;
}

/// Base type for asset copy planning.
sealed class PluginPresentationAssetCopyResolution {
  const PluginPresentationAssetCopyResolution();
}

/// Every selected asset is safe, regular, within budget and admitted.
final class PluginPresentationAssetCopyAccepted
    extends PluginPresentationAssetCopyResolution {
  const PluginPresentationAssetCopyAccepted(this.plan);

  /// The resulting byte-exact copy plan.
  final PluginPresentationAssetCopyPlan plan;
}

/// At least one asset cannot be admitted.
final class PluginPresentationAssetCopyRejected
    extends PluginPresentationAssetCopyResolution {
  PluginPresentationAssetCopyRejected(List<PluginPresentationAssetIssue> issues)
    : issues = List<PluginPresentationAssetIssue>.unmodifiable(issues);

  /// Validation issues in deterministic detection order.
  final List<PluginPresentationAssetIssue> issues;
}

/// Admits icon/logo source files into safe byte-exact package copy plans.
///
/// This service is UI-independent. The composition layer hands it picker path
/// strings; it never sees picker widgets and never writes to the package
/// destination. Source admission uses `followLinks: false`, accepts only
/// regular files, bounds each file and the aggregate plan, and keeps file
/// bytes out of every diagnostic message.
final class PluginPresentationAssetService {
  const PluginPresentationAssetService({
    this.fileSystem = const local.LocalFileSystem(),
    this.maxFileBytes = pluginPresentationAssetMaxFileBytes,
    this.maxAggregateBytes = pluginPresentationAssetMaxAggregateBytes,
  });

  /// The filesystem used for read-only source admission.
  final fslib.FileSystem fileSystem;

  /// The largest single asset source that may be copied.
  final int maxFileBytes;

  /// The largest aggregate byte count of one presentation copy plan.
  final int maxAggregateBytes;

  /// Validates and reads every selected source, returning a byte-exact plan
  /// or all deterministic admission failures discovered for this operation.
  PluginPresentationAssetCopyResolution planCopies(
    List<PluginPresentationAssetSelection> selections,
  ) {
    final issues = <PluginPresentationAssetIssue>[];
    final candidates = <_AssetCandidate>[];
    final seenRoles = <PluginPresentationAssetRole>{};

    for (final selection in selections) {
      if (!seenRoles.add(selection.role)) {
        issues.add(
          PluginPresentationAssetIssue(
            role: selection.role,
            code: 'duplicate-asset-role',
            message: 'Each presentation asset field may be copied only once.',
            targetsPackagePath: false,
          ),
        );
        continue;
      }
      final packagePath = selection.packagePath.trim();
      final pathErrorCode = _assetPackagePathErrorCode(
        packagePath,
        selection.role,
      );
      final normalized = pathErrorCode == null
          ? _normalizeAssetPackagePath(packagePath)
          : null;
      final packagePathValid = normalized != null;
      if (pathErrorCode != null) {
        issues.add(
          PluginPresentationAssetIssue(
            role: selection.role,
            code: pathErrorCode,
            message: pathErrorCode == 'invalid-asset-type'
                ? 'The presentation asset path must end in png, svg, jpg, '
                      'jpeg, or webp.'
                : 'The presentation asset path must be a safe package path '
                      "under assets/ with the target's conventional prefix.",
            targetsPackagePath: true,
          ),
        );
      }
      final sourcePath = selection.sourcePath.trim();
      if (sourcePath.isEmpty) {
        issues.add(
          PluginPresentationAssetIssue(
            role: selection.role,
            code: 'invalid-source-file',
            message: 'Select a regular local source file.',
            targetsPackagePath: false,
          ),
        );
        continue;
      }

      final int length;
      try {
        final type = fileSystem.typeSync(sourcePath, followLinks: false);
        if (type != fslib.FileSystemEntityType.file) {
          issues.add(
            PluginPresentationAssetIssue(
              role: selection.role,
              code: 'invalid-source-file',
              message:
                  'The presentation asset source must be a regular non-link '
                  'file.',
              targetsPackagePath: false,
            ),
          );
          continue;
        }
        length = fileSystem.file(sourcePath).lengthSync();
      } on Object {
        issues.add(
          PluginPresentationAssetIssue(
            role: selection.role,
            code: 'invalid-source-file',
            message:
                'The presentation asset source must be a readable regular '
                'non-link file.',
            targetsPackagePath: false,
          ),
        );
        continue;
      }
      if (packagePathValid && length > maxFileBytes) {
        issues.add(
          PluginPresentationAssetIssue(
            role: selection.role,
            code: 'asset-file-budget-exceeded',
            message:
                'The presentation asset source exceeds the per-file copy '
                'budget of $maxFileBytes bytes.',
            targetsPackagePath: false,
          ),
        );
        continue;
      }
      if (packagePathValid) {
        candidates.add(
          _AssetCandidate(
            selection: selection,
            packagePath: packagePath,
            normalizedPackagePath: normalized,
            sourcePath: sourcePath,
            expectedLength: length,
          ),
        );
      }
    }

    _addCollisionIssues(candidates, issues);
    if (issues.isNotEmpty) {
      return PluginPresentationAssetCopyRejected(issues);
    }

    final assignments = <PluginPresentationAssetCopyAssignment>[];
    var aggregate = 0;
    for (final candidate in candidates) {
      final List<int> bytes;
      try {
        bytes = candidate.readBytes(fileSystem, maxFileBytes);
      } on Object {
        issues.add(
          PluginPresentationAssetIssue(
            role: candidate.selection.role,
            code: 'invalid-source-file',
            message:
                'The presentation asset source must remain readable while '
                'its copy is planned.',
            targetsPackagePath: false,
          ),
        );
        continue;
      }
      if (bytes.length > maxFileBytes) {
        issues.add(
          PluginPresentationAssetIssue(
            role: candidate.selection.role,
            code: 'asset-file-budget-exceeded',
            message:
                'The presentation asset source exceeds the per-file copy '
                'budget of $maxFileBytes bytes.',
            targetsPackagePath: false,
          ),
        );
        continue;
      }
      if (bytes.length != candidate.expectedLength) {
        issues.add(
          PluginPresentationAssetIssue(
            role: candidate.selection.role,
            code: 'asset-source-changed',
            message:
                'The presentation asset source changed while its copy was '
                'planned.',
            targetsPackagePath: false,
          ),
        );
        continue;
      }
      aggregate += bytes.length;
      assignments.add(
        PluginPresentationAssetCopyAssignment(
          role: candidate.selection.role,
          asset: PluginPresentationAsset(
            packagePath: candidate.packagePath,
            bytes: bytes,
          ),
        ),
      );
    }

    if (issues.isEmpty && aggregate > maxAggregateBytes) {
      issues.add(
        PluginPresentationAssetIssue(
          role: candidates.last.selection.role,
          code: 'asset-aggregate-budget-exceeded',
          message:
              'The presentation asset copies exceed the aggregate budget of '
              '$maxAggregateBytes bytes.',
          targetsPackagePath: false,
        ),
      );
    }
    if (issues.isNotEmpty) {
      return PluginPresentationAssetCopyRejected(issues);
    }
    return PluginPresentationAssetCopyAccepted(
      PluginPresentationAssetCopyPlan(assignments),
    );
  }

  /// Returns the validation category for an asset package path, or null
  /// when it satisfies the creation workflow's lexical path and type rules.
  static String? _assetPackagePathErrorCode(
    String packagePath,
    PluginPresentationAssetRole role,
  ) {
    if (role == PluginPresentationAssetRole.icon &&
        !packagePath.startsWith('./')) {
      return 'unsafe-asset-path';
    }
    final normalized = _normalizeAssetPackagePath(packagePath);
    if (normalized == null) return 'unsafe-asset-path';
    if (!hasPluginPresentationAssetImageExtension(normalized)) {
      return 'invalid-asset-type';
    }
    return null;
  }

  /// Normalizes a package asset reference for safety checks. The authored
  /// spelling is not rewritten for emission; only the safety/canonical
  /// collision view removes leading `./` segments.
  static String? _normalizeAssetPackagePath(String packagePath) {
    var normalized = packagePath;
    if (normalized.startsWith('./')) {
      normalized = normalized.substring(2);
    }
    if (!normalized.startsWith('assets/')) return null;
    if (!isSafePluginPackagePath(normalized)) return null;
    return normalized;
  }

  static void _addCollisionIssues(
    List<_AssetCandidate> candidates,
    List<PluginPresentationAssetIssue> issues,
  ) {
    final destinationOwners = <String, PluginPresentationAssetRole>{};
    final basenameOwners = <String, PluginPresentationAssetRole>{};
    for (final candidate in candidates) {
      final normalized = candidate.normalizedPackagePath;
      final destinationKey = normalized.toLowerCase();
      final basename = normalized.split('/').last.toLowerCase();
      final role = candidate.selection.role;
      if (!destinationOwners.containsKey(destinationKey)) {
        destinationOwners[destinationKey] = role;
      } else {
        issues.add(
          PluginPresentationAssetIssue(
            role: role,
            code: 'asset-destination-collision',
            message:
                'Two presentation assets resolve to the same package '
                'destination.',
            targetsPackagePath: true,
          ),
        );
      }
      if (!basenameOwners.containsKey(basename)) {
        basenameOwners[basename] = role;
      } else {
        issues.add(
          PluginPresentationAssetIssue(
            role: role,
            code: 'asset-basename-collision',
            message:
                'Two presentation assets use the same destination basename.',
            targetsPackagePath: true,
          ),
        );
      }
    }
  }
}

final class _AssetCandidate {
  const _AssetCandidate({
    required this.selection,
    required this.packagePath,
    required this.normalizedPackagePath,
    required this.sourcePath,
    required this.expectedLength,
  });

  final PluginPresentationAssetSelection selection;
  final String packagePath;
  final String normalizedPackagePath;
  final String sourcePath;
  final int expectedLength;

  /// Reads at most `maxBytes + 1` bytes and always closes the handle. The
  /// extra byte preserves the budget decision even if the source grows after
  /// its initial length check.
  List<int> readBytes(fslib.FileSystem fileSystem, int maxBytes) {
    final handle = fileSystem.file(sourcePath).openSync();
    try {
      return handle.readSync(maxBytes + 1);
    } finally {
      handle.closeSync();
    }
  }
}
