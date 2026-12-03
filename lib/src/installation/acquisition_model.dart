import 'resource_catalog.dart';

/// The source-acquisition request and provenance model shared by acquisition
/// and installation planning. These types intentionally carry no service
/// behavior; the concrete network/filesystem acquisition implementation lives
/// in `services/acquisition_service.dart`.

const acquisitionDeadline = Duration(seconds: 120);

enum AcquisitionSourceKind { collection, resource }

enum AcquisitionLocatorKind { local, git, http, archive }

final class AcquisitionRequest {
  const AcquisitionRequest({
    required this.locator,
    required this.cwd,
    required this.resourceType,
    this.sourceKind,
    this.ref,
    this.subpath,
    this.deadline = acquisitionDeadline,
  });

  final String locator;
  final String cwd;
  final CatalogResourceType resourceType;
  final AcquisitionSourceKind? sourceKind;
  final String? ref;
  final String? subpath;
  final Duration deadline;
}

final class AcquisitionProvenance {
  const AcquisitionProvenance({
    required this.kind,
    required this.requestedLocator,
    required this.resolvedLocator,
    required this.subpath,
    required this.temporary,
    required this.directFile,
    required this.durableLocalDirectory,
    this.requestedRef,
    this.resolvedCommit,
    this.downloadDigest,
    this.configDigest,
  });

  factory AcquisitionProvenance.fromJson(Object? value) {
    if (value is! Map) {
      throw const FormatException('Invalid acquisition provenance.');
    }
    String requiredText(String key) {
      final field = value[key];
      if (field is! String || field.isEmpty) {
        throw FormatException('Invalid provenance $key.');
      }
      return field;
    }

    String? optionalText(String key) {
      final field = value[key];
      if (field == null) return null;
      if (field is! String || field.isEmpty) {
        throw FormatException('Invalid provenance $key.');
      }
      return field;
    }

    final kind = AcquisitionLocatorKind.values.where(
      (item) => item.name == requiredText('kind'),
    );
    if (kind.length != 1 ||
        value['temporary'] is! bool ||
        value['durableLocalDirectory'] is! bool ||
        (value['packageBoundary'] != null &&
            value['packageBoundary'] != 'single-file')) {
      throw const FormatException('Invalid acquisition provenance.');
    }
    return AcquisitionProvenance(
      kind: kind.single,
      requestedLocator: requiredText('requestedLocator'),
      resolvedLocator: requiredText('resolvedLocator'),
      subpath: optionalText('subpath'),
      temporary: value['temporary'] as bool,
      directFile: value['packageBoundary'] == 'single-file',
      durableLocalDirectory: value['durableLocalDirectory'] as bool,
      requestedRef: optionalText('requestedRef'),
      resolvedCommit: optionalText('resolvedCommit'),
      downloadDigest: optionalText('downloadDigest'),
      configDigest: optionalText('configDigest'),
    );
  }

  final AcquisitionLocatorKind kind;
  final String requestedLocator;
  final String resolvedLocator;
  final String? subpath;
  final bool temporary;
  final bool directFile;
  final bool durableLocalDirectory;
  final String? requestedRef;
  final String? resolvedCommit;
  final String? downloadDigest;
  final String? configDigest;

  AcquisitionProvenance withConfigDigest(String digest) =>
      AcquisitionProvenance(
        kind: kind,
        requestedLocator: requestedLocator,
        resolvedLocator: resolvedLocator,
        subpath: subpath,
        temporary: temporary,
        directFile: directFile,
        durableLocalDirectory: durableLocalDirectory,
        requestedRef: requestedRef,
        resolvedCommit: resolvedCommit,
        downloadDigest: downloadDigest,
        configDigest: digest,
      );

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.name,
    'requestedLocator': requestedLocator,
    'resolvedLocator': resolvedLocator,
    if (subpath != null) 'subpath': subpath,
    'temporary': temporary,
    if (directFile) 'packageBoundary': 'single-file',
    if (requestedRef != null) 'requestedRef': requestedRef,
    if (resolvedCommit != null) 'resolvedCommit': resolvedCommit,
    if (downloadDigest != null) 'downloadDigest': downloadDigest,
    if (configDigest != null) 'configDigest': configDigest,
  };
}
