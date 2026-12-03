import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../installation/installation_plan.dart';
import '../installation/installation_route.dart';
import 'lifecycle_scope.dart';
import 'lifecycle_validation.dart';

// LifecycleScope lives in the lower-level lifecycle_scope module so the
// installation-route layer can depend on it without closing an import cycle
// through this record model. The re-export keeps every existing consumer of
// this module unchanged.
export 'lifecycle_scope.dart' show LifecycleScope;

/// The shared lifecycle record model. Both halves of the lifecycle split —
/// the store modules (ledger, backup, journal) and the engine — parse and
/// serialize these types, so they live in a lifecycle-owned module no store
/// or engine needs the facade to import. The facade re-exports every type
/// here; serialization and validation behavior is unchanged.

/// The kind of artifact an installation manages.
enum ArtifactKind {
  skillCopy('skill-copy'),
  skillLink('skill-link'),
  skillCanonical('skill-canonical'),
  agentFile('agent-file'),

  /// A tracked Pi prompt template. It exists only for an approved tracked
  /// conversion; there is no generic Pi prompt installation.
  promptTemplate('prompt-template');

  const ArtifactKind(this.wireName);
  final String wireName;
}

/// The observed modification state of one verified artifact.
enum ModificationStatus {
  unchanged,
  changed,
  missing,
  unableToVerify,
  notVerified,
}

/// Parses an artifact kind wire name back into its enum value.
ArtifactKind artifactKindFromWire(String value) => switch (value) {
  'skill-copy' => ArtifactKind.skillCopy,
  'skill-link' => ArtifactKind.skillLink,
  'skill-canonical' => ArtifactKind.skillCanonical,
  'agent-file' => ArtifactKind.agentFile,
  'prompt-template' => ArtifactKind.promptTemplate,
  _ => throw FormatException('Unsupported artifact kind: $value'),
};

/// The type of one baseline entry. Public model fields and persisted JSON
/// retain their historical strings; these wire-valued enums are additive typed
/// views for validation and new store code.
enum BaselineEntryType {
  file('file'),
  directory('directory'),
  link('link');

  const BaselineEntryType(this.wireName);

  final String wireName;
}

/// The lifecycle state of one installation row. The public string field and
/// persisted JSON are the compatibility boundary; this enum is the typed view.
enum InstallationLifecycle {
  live('live'),
  removed('removed');

  const InstallationLifecycle(this.wireName);

  final String wireName;
}

BaselineEntryType _baselineEntryTypeFromWire(String value) =>
    BaselineEntryType.values.firstWhere(
      (type) => type.wireName == value,
      orElse: () =>
          throw FormatException('Unsupported baseline entry type: $value'),
    );

InstallationLifecycle _installationLifecycleFromWire(String value) =>
    InstallationLifecycle.values.firstWhere(
      (state) => state.wireName == value,
      orElse: () =>
          throw FormatException('Unsupported installation lifecycle: $value'),
    );

/// The outcome of one lifecycle command, rendered either as a json envelope
/// or as terminal text.
final class LifecycleResult {
  const new({
    required this.command,
    required this.outcome,
    required this.data,
    this.diagnostics = const <Map<String, Object?>>[],
  });

  final String command;
  final String outcome;
  final Map<String, Object?> data;
  final List<Map<String, Object?>> diagnostics;

  Map<String, Object?> envelope() => <String, Object?>{
    'schemaVersion': 1,
    'command': command,
    'outcome': outcome,
    'data': data,
    'diagnostics': diagnostics,
  };

  String renderText() {
    final buffer = StringBuffer()..writeln('$command: $outcome');
    void render(Object? value, String indent) {
      if (value is Map) {
        for (final entry in value.entries) {
          if (entry.value is Map || entry.value is List) {
            buffer.writeln('$indent${entry.key}:');
            render(entry.value, '$indent  ');
          } else {
            buffer.writeln('$indent${entry.key}: ${terminalSafe(entry.value)}');
          }
        }
      } else if (value is List) {
        if (value.isEmpty) buffer.writeln('$indent[]');
        for (final item in value) {
          buffer.writeln('$indent-');
          render(item, '$indent  ');
        }
      } else {
        buffer.writeln('$indent${terminalSafe(value)}');
      }
    }

    render(data, '');
    render(<String, Object?>{'diagnostics': diagnostics}, '');
    return buffer.toString();
  }
}

/// The validated native artifact one lifecycle mutation operates on.
final class LifecycleCandidate {
  const new({
    required this.name,
    required this.nativeForm,
    this.validatedProfiles = const <String>[],
    this.knownConsumers = const <String>[],
    this.nativeLinkKind,
    this.linkTarget,
    this.targetResolved,
  });

  final String name;
  final String nativeForm;
  final List<String> validatedProfiles;
  final List<String> knownConsumers;
  final String? nativeLinkKind;
  final String? linkTarget;
  final String? targetResolved;
}

/// One entry of a content baseline: the digest-verifiable shape of one file,
/// directory, or link inside a managed artifact.
final class BaselineEntry {
  const new({
    required this.path,
    required this.type,
    required this.length,
    required this.sha256,
    required this.executable,
    required this.readOnly,
    this.target,
    this.nativeKind,
    this.originalParent,
  });

  factory BaselineEntry.fromJson(Object? value) {
    final map = requireObject(value, 'baseline entry');
    final entry = BaselineEntry(
      path: requireRelativePath(requireString(map, 'path')),
      type: _baselineEntryTypeFromWire(
        requireEnumValue(requireString(map, 'type'), const [
          'file',
          'directory',
          'link',
        ]),
      ).wireName,
      length: requireNonNegativeInteger(map, 'length'),
      sha256: requireDigest(map['sha256']),
      executable: requireBool(map, 'executable'),
      readOnly: requireBool(map, 'readOnly'),
      target: requireNullableString(map, 'target'),
      nativeKind: requireNullableString(map, 'nativeKind'),
      originalParent: map['originalParent'] == null
          ? null
          : requireAbsolutePath(requireString(map, 'originalParent')),
    );
    if (entry.entryType == BaselineEntryType.link) {
      if (entry.path != '.' ||
          entry.length != 0 ||
          entry.sha256 != null ||
          entry.target == null ||
          entry.nativeKind == null ||
          entry.originalParent == null) {
        throw const FormatException('Invalid linked-entry baseline.');
      }
    } else if (entry.target != null ||
        entry.nativeKind != null ||
        entry.originalParent != null) {
      throw const FormatException('Unexpected link evidence in file baseline.');
    }
    return entry;
  }

  final String path;

  /// The persisted entry-type spelling. This constructor parameter remains a
  /// string for source and const-constructor compatibility; validation is the
  /// responsibility of [BaselineEntry.fromJson] and callers that read the
  /// typed [entryType] view.
  final String type;
  final int length;
  final String? sha256;
  final bool executable;
  final bool readOnly;
  final String? target;
  final String? nativeKind;
  final String? originalParent;

  /// The typed view of [type]. The string field remains the compatibility
  /// boundary for existing callers and persisted baseline documents.
  BaselineEntryType get entryType => _baselineEntryTypeFromWire(type);

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'type': type,
    'length': length,
    'sha256': sha256,
    'executable': executable,
    'readOnly': readOnly,
    if (target != null) 'target': target,
    if (nativeKind != null) 'nativeKind': nativeKind,
    if (originalParent != null) 'originalParent': originalParent,
  };
}

/// The ordered content baseline of one managed artifact.
final class ArtifactBaseline {
  const new(this.entries);

  factory ArtifactBaseline.fromJson(Object? value) {
    final list = requireList(value, 'baseline');
    return ArtifactBaseline([
      for (final entry in list) BaselineEntry.fromJson(entry),
    ]);
  }

  final List<BaselineEntry> entries;

  String get digest => sha256
      .convert(utf8.encode(jsonEncode([for (final e in entries) e.toJson()])))
      .toString();

  List<Map<String, Object?>> toJson() => [
    for (final entry in entries) entry.toJson(),
  ];
}

/// One published exposure of a canonical Skill into a consuming harness.
final class ExposureRecord {
  const ExposureRecord({
    required this.path,
    required this.target,
    required this.nativeKind,
    required this.baseline,
  });

  factory ExposureRecord.fromJson(Object? value) {
    final map = requireObject(value, 'canonical exposure');
    return ExposureRecord(
      path: requireAbsolutePath(requireString(map, 'path')),
      target: requireEnumValue(requireString(map, 'target'), const [
        'claude',
        'codex',
        'antigravity',
      ]),
      nativeKind: requireString(map, 'nativeKind'),
      baseline: ArtifactBaseline.fromJson(map['baseline']),
    );
  }

  final String path;
  final String target;
  final String nativeKind;
  final ArtifactBaseline baseline;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'target': target,
    'nativeKind': nativeKind,
    'baseline': baseline.toJson(),
  };
}

/// One derived Prompt file rewritten inside a parent replacement.
typedef DerivedPromptWrite = ({String path, String content, String nativeRoot});

/// A derived native Prompt template published alongside a managed Skill.
final class DerivedPromptRecord {
  const DerivedPromptRecord({required this.path, required this.baseline});

  factory DerivedPromptRecord.fromJson(Object? value) {
    final map = requireObject(value, 'derived prompt');
    return DerivedPromptRecord(
      path: requireAbsolutePath(requireString(map, 'path')),
      baseline: ArtifactBaseline.fromJson(map['baseline']),
    );
  }

  final String path;
  final ArtifactBaseline baseline;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'baseline': baseline.toJson(),
  };
}

/// One row of the installation ledger: the durable record of one managed
/// artifact, its content baseline, and its lifecycle state.
final class InstallationRecord {
  const new({
    required this.installationId,
    required this.kind,
    required this.scope,
    required this.nativeDestination,
    required this.nativeForm,
    required this.location,
    required this.nativeRoot,
    required this.name,
    required this.nativeProfile,
    required this.validatedProfiles,
    required this.knownConsumers,
    required this.baseline,
    required this.lifecycle,
    required this.origin,
    required this.backupIds,
    required this.transactionId,
    this.exposures = const <ExposureRecord>[],
    this.derivedPrompts = const <DerivedPromptRecord>[],
    this.installationRoute,
  });

  factory InstallationRecord.fromJson(Object? value) {
    final map = requireObject(value, 'installation');
    final scope = requireEnumValue(requireString(map, 'scope'), const [
      'project',
      'user',
    ]);
    final kind = requireEnumValue(
      requireString(map, 'artifactKind'),
      ArtifactKind.values.map((value) => value.wireName).toList(),
    );
    final canonical = kind == 'skill-canonical';
    if (canonical) {
      if (requireInteger(map, 'recordSchemaVersion') != 2 ||
          !map.containsKey('exposures')) {
        throw const FormatException(
          'Unsupported canonical installation schema.',
        );
      }
    } else if (map.containsKey('recordSchemaVersion') ||
        map.containsKey('exposures')) {
      throw const FormatException(
        'Unexpected canonical installation evidence.',
      );
    }
    final location = requireAbsolutePath(requireString(map, 'location'));
    final nativeRoot = requireAbsolutePath(requireString(map, 'nativeRoot'));
    final path = p.posix.isAbsolute(nativeRoot) ? p.posix : p.context;
    if (!path.isWithin(nativeRoot, location)) {
      throw const FormatException('Installation location escapes native root.');
    }
    final route = map.containsKey('installationRoute')
        ? InstallationRoute.fromJson(map['installationRoute'])
        : null;
    if (route != null &&
        (route.scope.name != scope ||
            switch (route.method) {
              InstallationMethod.canonical => kind != 'skill-canonical',
              InstallationMethod.copy => kind != 'skill-copy',
              InstallationMethod.sourceLink => kind != 'skill-link',
            })) {
      throw const FormatException(
        'Installation route does not match its record.',
      );
    }
    return InstallationRecord(
      installationId: requireId(requireString(map, 'installationId'), 'ins'),
      kind: ArtifactKind.values.firstWhere((value) => value.wireName == kind),
      scope: LifecycleScope.values.firstWhere((value) => value.name == scope),
      nativeDestination: requireString(map, 'nativeDestination'),
      nativeForm: requireString(map, 'nativeForm'),
      location: location,
      nativeRoot: nativeRoot,
      name: requireString(map, 'name'),
      nativeProfile: requireNullableString(map, 'nativeProfile'),
      validatedProfiles: requireStringList(map['validatedProfiles']),
      knownConsumers: requireStringList(map['knownConsumers']),
      baseline: ArtifactBaseline.fromJson(map['baseline']),
      lifecycle: _installationLifecycleFromWire(
        requireEnumValue(requireString(map, 'lifecycle'), const [
          'live',
          'removed',
        ]),
      ).wireName,
      origin: requireObject(map['origin'], 'origin'),
      backupIds: [
        for (final id in requireStringList(map['backupIds']))
          requireId(id, 'bak'),
      ],
      transactionId: requireNullableId(map['transactionId'], 'trx'),
      installationRoute: route,
      exposures: map['exposures'] == null
          ? const <ExposureRecord>[]
          : [
              for (final exposure in requireList(map['exposures'], 'exposures'))
                ExposureRecord.fromJson(exposure),
            ],
      derivedPrompts: map['derivedPrompts'] == null
          ? const <DerivedPromptRecord>[]
          : [
              for (final prompt in requireList(
                map['derivedPrompts'],
                'derivedPrompts',
              ))
                DerivedPromptRecord.fromJson(prompt),
            ],
    );
  }

  final String installationId;
  final ArtifactKind kind;
  final LifecycleScope scope;
  final String nativeDestination;
  final String nativeForm;
  final String location;
  final String nativeRoot;
  final String name;
  final String? nativeProfile;
  final List<String> validatedProfiles;
  final List<String> knownConsumers;
  final ArtifactBaseline baseline;

  /// The persisted lifecycle spelling. [lifecycleState] is the typed view;
  /// this string remains source- and wire-compatible with existing callers.
  final String lifecycle;
  final Map<String, Object?> origin;
  final List<String> backupIds;
  final String? transactionId;
  final List<ExposureRecord> exposures;
  final List<DerivedPromptRecord> derivedPrompts;
  final InstallationRoute? installationRoute;

  /// The typed view of [lifecycle]. Documents decoded through
  /// [InstallationRecord.fromJson] have already been validated against the
  /// same wire values.
  InstallationLifecycle get lifecycleState =>
      _installationLifecycleFromWire(lifecycle);

  /// Copies the record, validating any replacement lifecycle wire value.
  ///
  /// The parameter remains the historical string spelling for source and
  /// wire compatibility; invalid values are rejected at this typed boundary
  /// rather than being allowed to leak into a persisted document.
  InstallationRecord copyWith({
    ArtifactKind? kind,
    String? nativeForm,
    ArtifactBaseline? baseline,
    String? lifecycle,
    List<String>? backupIds,
    String? transactionId,
    List<ExposureRecord>? exposures,
    List<DerivedPromptRecord>? derivedPrompts,
    List<String>? knownConsumers,
    List<String>? validatedProfiles,
    Map<String, Object?>? origin,
    InstallationRoute? installationRoute,
    bool clearTransaction = false,
    bool clearInstallationRoute = false,
  }) => InstallationRecord(
    installationId: installationId,
    kind: kind ?? this.kind,
    scope: scope,
    nativeDestination: nativeDestination,
    nativeForm: nativeForm ?? this.nativeForm,
    location: location,
    nativeRoot: nativeRoot,
    name: name,
    nativeProfile: nativeProfile,
    validatedProfiles: validatedProfiles ?? this.validatedProfiles,
    knownConsumers: knownConsumers ?? this.knownConsumers,
    baseline: baseline ?? this.baseline,
    lifecycle: lifecycle == null
        ? this.lifecycle
        : _installationLifecycleFromWire(lifecycle).wireName,
    origin: origin ?? this.origin,
    backupIds: backupIds ?? this.backupIds,
    transactionId: clearTransaction
        ? null
        : transactionId ?? this.transactionId,
    exposures: exposures ?? this.exposures,
    derivedPrompts: derivedPrompts ?? this.derivedPrompts,
    installationRoute: clearInstallationRoute
        ? null
        : installationRoute ?? this.installationRoute,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'installationId': installationId,
    'artifactKind': kind.wireName,
    'scope': scope.name,
    'nativeDestination': nativeDestination,
    'nativeForm': nativeForm,
    'location': location,
    'nativeRoot': nativeRoot,
    'name': name,
    'nativeProfile': nativeProfile,
    'validatedProfiles': validatedProfiles,
    'knownConsumers': knownConsumers,
    'baseline': baseline.toJson(),
    'origin': origin,
    'lifecycle': lifecycle,
    'backupIds': backupIds,
    'transactionId': transactionId,
    if (installationRoute != null)
      'installationRoute': installationRoute!.toJson(),
    if (kind == ArtifactKind.skillCanonical) ...<String, Object?>{
      'recordSchemaVersion': 2,
      'exposures': [for (final exposure in exposures) exposure.toJson()],
    },
    if (derivedPrompts.isNotEmpty)
      'derivedPrompts': [for (final prompt in derivedPrompts) prompt.toJson()],
  };
}
