import 'dart:io';

import 'package:mamba/mamba.dart';

import 'lifecycle_models.dart';
import 'lifecycle_validation.dart';
import 'management_documents.dart';

/// The private directories a state root may hold beside its ledger.
///
/// The conversion-restore and authoring directory names are frozen on-disk
/// layout values owned by `conversion_restore_evidence.dart` and
/// `authoring_transaction.dart` (`conversionRestoreDirectoryName`,
/// `authoringTransactionDirectoryName`, `authoringRecoveryDirectoryName`,
/// `authoringStagingDirectoryName`). They are inlined here because a rename
/// would break the recovery of existing state, and the ledger store — the
/// lowest layer — must not import the conversion or authoring evidence
/// layers for a layout constant.
const Set<String> _privateStateDirectories = <String>{
  'coordination',
  'conversions',
  'conversion-participants',
  // The private storage of the completed conversion inverse restore. It is
  // evidence of an inverse restore, not an installation ledger.
  'conversion-restores',
  // The private storage of the ordinary authoring authority. It is evidence
  // of an authoring act, not an installation ledger.
  'authoring-transactions',
  'authoring-recovery',
  'authoring-staging',
  // The protected storage of the retained instruction drafts. It holds
  // private instruction text, not an installation ledger.
  'instruction-drafts',
  'authoring-receipts',
  // The harness-neutral, user-scope storage of named context templates. It
  // holds instruction text, not an installation ledger.
  'context-templates',
};

/// The installation-record ledger store.
///
/// The store owns initialization, bounded reading and validation, upsert,
/// deletion and lookup of `installations.json`. It deliberately knows nothing
/// about lifecycle orchestration. Every write must be called inside the
/// engine's coordinated mutation zone; this module performs persistence only
/// and does not serialize concurrent mutations itself.
final class LedgerStore {
  LedgerStore(this.io) : _documents = ManagementDocuments(io);

  final LifecycleIO io;
  final ManagementDocuments _documents;

  /// Refuses state containing anything other than known private directories
  /// when ownership evidence is absent.
  void _requireOnlyPrivateStateEntries(
    String state,
    String missingEvidenceMessage,
  ) {
    final unexpected = io
        .list(state)
        .where(
          (entry) => !_privateStateDirectories.contains(
            io.fs.path.basename(entry.path),
          ),
        );
    if (unexpected.isNotEmpty) {
      throw MambaException(missingEvidenceMessage, exitCode: 4);
    }
  }

  /// Ensures that [state] contains a valid schema-versioned empty ledger.
  ///
  /// A non-empty state root without ownership evidence is refused, except for
  /// the known private state directories that may legitimately precede the
  /// first installation.
  void ensure(String state) {
    final path = io.fs.path.join(state, 'installations.json');
    if (io.type(path, followLinks: false) != FileSystemEntityType.notFound) {
      read(state);
      return;
    }
    if (io.type(state, followLinks: false) != FileSystemEntityType.notFound) {
      _requireOnlyPrivateStateEntries(
        state,
        'Installation ownership evidence is missing from non-empty state: $path',
      );
    }
    _documents.write(path, <String, Object?>{
      'schemaVersion': managementSchemaVersion,
      'installations': const <Object?>[],
    });
  }

  /// Reads and validates every installation record in [state].
  ///
  /// Missing state and state containing only known private directories read
  /// as an empty ledger. Malformed documents, unsupported schemas, duplicate
  /// identities and overlapping live ownership are all refused unchanged.
  List<InstallationRecord> read(String state) {
    final path = io.fs.path.join(state, 'installations.json');
    if (io.type(path, followLinks: false) == FileSystemEntityType.notFound) {
      if (io.type(state, followLinks: false) == FileSystemEntityType.notFound) {
        return <InstallationRecord>[];
      }
      _requireOnlyPrivateStateEntries(
        state,
        'Installation ownership evidence is missing: $path',
      );
      return <InstallationRecord>[];
    }
    final Object? document;
    final Map<String, Object?> map;
    try {
      document = _documents.read(path);
      map = requireObject(document, 'installation ledger');
    } on FormatException catch (error) {
      throw MambaException(
        'Invalid installation ledger $path: ${error.message}',
        exitCode: 4,
      );
    }
    if (map['schemaVersion'] != managementSchemaVersion) {
      throw MambaException(
        'Unsupported installation ledger schema: $path. Use a compatible '
        'previous Agent Resource CLI to recover or remove this state; it was '
        'not modified.',
        exitCode: 4,
      );
    }
    final List<InstallationRecord> records;
    try {
      records = [
        for (final value in requireList(map['installations'], 'installations'))
          InstallationRecord.fromJson(value),
      ];
    } on FormatException catch (error) {
      throw MambaException(
        'Invalid installation record in $path: ${error.message}',
        exitCode: 4,
      );
    }
    final ids = <String>{};
    final locations = <String>{};
    for (final record in records) {
      if (!ids.add(record.installationId)) {
        throw MambaException(
          'Duplicate installation identity in $path.',
          exitCode: 4,
        );
      }
      if (record.lifecycleState == InstallationLifecycle.live &&
          !locations.add(pathKey(record.location))) {
        throw MambaException(
          'Overlapping installation authority in $path.',
          exitCode: 4,
        );
      }
    }
    return records;
  }

  /// Finds zero or one record in [state] matching every supplied selector.
  ///
  /// More than one match is evidence corruption and is refused rather than
  /// guessed.
  InstallationRecord? find(
    String state, {
    String? installationId,
    String? location,
    bool liveOnly = false,
  }) {
    final matches = read(state).where(
      (record) =>
          (installationId == null || record.installationId == installationId) &&
          (location == null || io.fs.path.equals(record.location, location)) &&
          (!liveOnly || record.lifecycleState == InstallationLifecycle.live),
    );
    if (matches.length > 1) {
      throw MambaException(
        'Ambiguous managed installation records.',
        exitCode: 4,
      );
    }
    return matches.isEmpty ? null : matches.single;
  }

  /// Inserts or replaces [upsert] in the ledger and writes records sorted by
  /// installation identity.
  ///
  /// Unknown top-level document keys are preserved. A live upsert may not take
  /// authority over a location already owned live by a different identity.
  void commit(String state, List<InstallationRecord> upsert) {
    final records = read(state).toList();
    for (final record in upsert) {
      final index = records.indexWhere(
        (current) => current.installationId == record.installationId,
      );
      final conflictingAuthority = records.any(
        (current) =>
            current.installationId != record.installationId &&
            current.lifecycleState == InstallationLifecycle.live &&
            record.lifecycleState == InstallationLifecycle.live &&
            io.fs.path.equals(current.location, record.location),
      );
      if (conflictingAuthority) {
        throw MambaException(
          'A different managed installation already owns ${record.location}.',
          exitCode: 4,
        );
      }
      if (index < 0) {
        records.add(record);
      } else {
        records[index] = record;
      }
    }
    records.sort(
      (left, right) => left.installationId.compareTo(right.installationId),
    );
    final path = io.fs.path.join(state, 'installations.json');
    final existing =
        io.type(path, followLinks: false) == FileSystemEntityType.notFound
        ? const <String, Object?>{}
        : requireObject(_documents.read(path), 'installation ledger');
    _documents.write(path, <String, Object?>{
      ...existing,
      'schemaVersion': managementSchemaVersion,
      'installations': [for (final record in records) record.toJson()],
    });
  }

  /// Replaces the ledger contents with exactly [records].
  ///
  /// This is the primitive for coordinated multi-record transactions whose
  /// caller has already validated membership, ordering and ownership. It
  /// deliberately performs no sorting, validation, insertion or deletion:
  /// the supplied row order is the persisted row order. When
  /// [preserveUnknownKeys] is true, unknown top-level keys already present in
  /// the document are retained; when false, the persisted document contains
  /// exactly the schema version and installation rows.
  void writeAll(
    String state,
    List<InstallationRecord> records, {
    required bool preserveUnknownKeys,
  }) {
    final path = io.fs.path.join(state, 'installations.json');
    final existing =
        preserveUnknownKeys &&
            io.type(path, followLinks: false) != FileSystemEntityType.notFound
        ? requireObject(_documents.read(path), 'installation ledger')
        : const <String, Object?>{};
    _documents.write(path, <String, Object?>{
      ...existing,
      'schemaVersion': managementSchemaVersion,
      'installations': [for (final record in records) record.toJson()],
    });
  }

  /// Deletes one installation identity from the ledger.
  ///
  /// The deletion document intentionally has exactly the ledger schema and
  /// installation rows, matching the rollback path that owns this operation.
  void delete(String state, String installationId) {
    final records = read(state)
        .where((record) => record.installationId != installationId)
        .toList();
    _documents.write(
      io.fs.path.join(state, 'installations.json'),
      <String, Object?>{
        'schemaVersion': managementSchemaVersion,
        'installations': [for (final record in records) record.toJson()],
      },
    );
  }

  /// Refuses ownership when the same physical installation is live in another
  /// installation scope.
  ///
  /// Cross-scope state-root resolution is injected as a narrow callback so the
  /// store never imports the lifecycle facade or its context type. A scope
  /// whose root cannot be resolved is skipped, as is a state root that does
  /// not exist or contains only its coordination lock directory.
  void refuseCrossScopeOwnership(
    String location, {
    required LifecycleScope currentScope,
    required String Function(LifecycleScope scope) stateRoot,
  }) {
    for (final scope in const [LifecycleScope.project, LifecycleScope.user]) {
      if (scope == currentScope) continue;
      final String otherState;
      try {
        otherState = stateRoot(scope);
      } on MambaException {
        continue;
      }
      final ledger = io.fs.path.join(otherState, 'installations.json');
      if (io.type(ledger, followLinks: false) ==
          FileSystemEntityType.notFound) {
        final stateType = io.type(otherState, followLinks: false);
        final lockOnly =
            stateType != FileSystemEntityType.notFound &&
            io
                .list(otherState)
                .every(
                  (entry) => io.fs.path.basename(entry.path) == 'coordination',
                );
        if (stateType == FileSystemEntityType.notFound || lockOnly) {
          continue;
        }
      }
      final other = find(otherState, location: location);
      if (other != null && other.lifecycleState == InstallationLifecycle.live) {
        throw MambaException(
          'Another scope already owns this physical installation; authority is ambiguous.',
          exitCode: 4,
        );
      }
    }
  }
}
