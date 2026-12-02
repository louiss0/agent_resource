import 'dart:convert';

import 'package:agent_resource/src/authoring/authoring_receipt.dart';
import 'package:agent_resource/src/authoring/authoring_transaction.dart';
import 'package:agent_resource/src/context/context_template_store.dart';
import 'package:agent_resource/src/conversion/conversion_restore_evidence.dart';
import 'package:agent_resource/src/lifecycle/ledger_store.dart';
import 'package:agent_resource/src/lifecycle/lifecycle_models.dart';
import 'package:agent_resource/src/lifecycle/management_documents.dart';
import 'package:agent_resource/src/services/instruction_draft_service.dart';
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

String hexId(String prefix, int seed) =>
    '${prefix}_${seed.toRadixString(16).padLeft(32, '0')}';

InstallationRecord record({
  int seed = 1,
  LifecycleScope scope = LifecycleScope.project,
  String? location,
  String lifecycle = 'live',
}) {
  final resolvedLocation = location ?? '/native/root/skill-$seed';
  return InstallationRecord(
    installationId: hexId('ins', seed),
    kind: ArtifactKind.skillCopy,
    scope: scope,
    nativeDestination: resolvedLocation,
    nativeForm: 'directory',
    location: resolvedLocation,
    nativeRoot: '/native/root',
    name: 'skill-$seed',
    nativeProfile: null,
    validatedProfiles: const <String>['claude'],
    knownConsumers: const <String>['codex'],
    baseline: const ArtifactBaseline(<BaselineEntry>[
      BaselineEntry(
        path: 'SKILL.md',
        type: 'file',
        length: 12,
        sha256: null,
        executable: false,
        readOnly: false,
      ),
    ]),
    lifecycle: lifecycle,
    origin: const <String, Object?>{'source': 'test'},
    backupIds: const <String>[],
    transactionId: null,
  );
}

void expectMamba(void Function() body, String message, {int exitCode = 4}) {
  try {
    body();
    fail('Expected a MambaException.');
  } on MambaException catch (error) {
    expect(error.message, message);
    expect(error.exitCode, exitCode);
  }
}

void main() {
  late MemoryFileSystem fs;
  late LedgerStore store;
  var counter = 0;

  String sandbox() {
    counter++;
    return '/tmp/ledger-store-$counter';
  }

  void writeLedger(String state, Map<String, Object?> document) {
    final path = fs.path.join(state, 'installations.json');
    fs.file(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(jsonEncode(document), flush: true);
  }

  Map<String, Object?> readLedger(String state) => jsonDecode(
    fs.file(fs.path.join(state, 'installations.json')).readAsStringSync(),
  ) as Map<String, Object?>;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    store = LedgerStore(LifecycleIO(fs: fs));
  });

  group('LedgerStore.ensure', () {
    test('creates an empty schema-versioned ledger in missing state', () {
      final state = sandbox();
      store.ensure(state);
      expect(readLedger(state), <String, Object?>{
        'schemaVersion': 1,
        'installations': const <Object?>[],
      });
    });

    test('accepts an existing valid ledger without rewriting it', () {
      final state = sandbox();
      writeLedger(state, <String, Object?>{
        'schemaVersion': 1,
        'installations': const <Object?>[],
        'preserved': 'yes',
      });
      store.ensure(state);
      expect(readLedger(state)['preserved'], 'yes');
    });

    test('refuses non-empty state whose ownership evidence is missing', () {
      final state = sandbox();
      fs.file('$state/unmanaged.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('occupied');
      final path = fs.path.join(state, 'installations.json');
      expectMamba(
        () => store.ensure(state),
        'Installation ownership evidence is missing from non-empty state: $path',
      );
    });

    test('allows private state directories beside a missing ledger', () {
      final state = sandbox();
      fs.directory('$state/coordination').createSync(recursive: true);
      fs.directory('$state/conversions').createSync(recursive: true);
      expect(() => store.ensure(state), returnsNormally);
      expect(fs.file('$state/installations.json').existsSync(), isTrue);
    });
  });

  group('LedgerStore.read', () {
    test('returns no records for missing or privately empty state', () {
      final missing = sandbox();
      expect(store.read(missing), isEmpty);
      fs.directory('$missing/coordination').createSync(recursive: true);
      expect(store.read(missing), isEmpty);
    });

    test('refuses unexpected state whose ownership evidence is missing', () {
      final state = sandbox();
      fs.file('$state/unmanaged.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('occupied');
      final path = fs.path.join(state, 'installations.json');
      expectMamba(
        () => store.read(state),
        'Installation ownership evidence is missing: $path',
      );
    });

    test('refuses an unsupported schema without modifying state', () {
      final state = sandbox();
      writeLedger(state, <String, Object?>{
        'schemaVersion': 2,
        'installations': const <Object?>[],
      });
      final path = fs.path.join(state, 'installations.json');
      expectMamba(
        () => store.read(state),
        'Unsupported installation ledger schema: $path. Use a compatible '
        'previous Agent Resource CLI to recover or remove this state; it was '
        'not modified.',
      );
    });

    test('wraps invalid installation records with the ledger path', () {
      final state = sandbox();
      final invalid = record().toJson()..remove('name');
      writeLedger(state, <String, Object?>{
        'schemaVersion': 1,
        'installations': <Object?>[invalid],
      });
      final path = fs.path.join(state, 'installations.json');
      expectMamba(
        () => store.read(state),
        'Invalid installation record in $path: name must be a nonempty string.',
      );
    });

    test('refuses duplicate installation identities', () {
      final state = sandbox();
      final first = record(seed: 1);
      final duplicate = record(seed: 1, location: '/native/root/other');
      writeLedger(state, <String, Object?>{
        'schemaVersion': 1,
        'installations': <Object?>[first.toJson(), duplicate.toJson()],
      });
      final path = fs.path.join(state, 'installations.json');
      expectMamba(
        () => store.read(state),
        'Duplicate installation identity in $path.',
      );
    });

    test('refuses overlapping live installation authority', () {
      final state = sandbox();
      final first = record(seed: 1, location: '/native/root/same');
      final second = record(seed: 2, location: '/native/root/same');
      writeLedger(state, <String, Object?>{
        'schemaVersion': 1,
        'installations': <Object?>[first.toJson(), second.toJson()],
      });
      final path = fs.path.join(state, 'installations.json');
      expectMamba(
        () => store.read(state),
        'Overlapping installation authority in $path.',
      );
    });

    test('permits overlapping locations when only one record is live', () {
      final state = sandbox();
      final live = record(seed: 1, location: '/native/root/same');
      final removed = record(
        seed: 2,
        location: '/native/root/same',
        lifecycle: 'removed',
      );
      writeLedger(state, <String, Object?>{
        'schemaVersion': 1,
        'installations': <Object?>[live.toJson(), removed.toJson()],
      });
      expect(store.read(state), hasLength(2));
    });
  });

  group('LedgerStore.commit', () {
    test('inserts records sorted by installation identity', () {
      final state = sandbox();
      final later = record(seed: 2);
      final earlier = record(seed: 1);
      store.commit(state, <InstallationRecord>[later, earlier]);
      expect(
        store.read(state).map((entry) => entry.installationId).toList(),
        <String>[earlier.installationId, later.installationId],
      );
    });

    test('upserts an existing identity', () {
      final state = sandbox();
      final original = record(seed: 1);
      store.commit(state, <InstallationRecord>[original]);
      store.commit(state, <InstallationRecord>[
        original.copyWith(lifecycle: 'removed'),
      ]);
      expect(store.read(state), hasLength(1));
      expect(store.read(state).single.lifecycle, 'removed');
    });

    test('preserves unknown top-level ledger keys', () {
      final state = sandbox();
      writeLedger(state, <String, Object?>{
        'schemaVersion': 1,
        'installations': const <Object?>[],
        'preserved': <String, Object?>{'nested': true},
      });
      store.commit(state, <InstallationRecord>[record()]);
      final document = readLedger(state);
      expect(document['preserved'], <String, Object?>{'nested': true});
      expect(document['schemaVersion'], 1);
    });

    test('refuses conflicting live authority before writing', () {
      final state = sandbox();
      final owner = record(seed: 1, location: '/native/root/same');
      final challenger = record(seed: 2, location: '/native/root/same');
      store.commit(state, <InstallationRecord>[owner]);
      expectMamba(
        () => store.commit(state, <InstallationRecord>[challenger]),
        'A different managed installation already owns ${challenger.location}.',
      );
      expect(store.read(state), hasLength(1));
      expect(store.read(state).single.installationId, owner.installationId);
    });

    test('permits authority over a location owned only by removed records', () {
      final state = sandbox();
      final removed = record(
        seed: 1,
        location: '/native/root/same',
        lifecycle: 'removed',
      );
      final live = record(seed: 2, location: '/native/root/same');
      store.commit(state, <InstallationRecord>[removed]);
      expect(
        () => store.commit(state, <InstallationRecord>[live]),
        returnsNormally,
      );
      expect(store.read(state), hasLength(2));
    });
  });

  group('LedgerStore.writeAll', () {
    test('writes the exact replacement rows without sorting them', () {
      final state = sandbox();
      final later = record(seed: 2);
      final earlier = record(seed: 1);
      store.writeAll(state, <InstallationRecord>[
        later,
        earlier,
      ], preserveUnknownKeys: false);
      expect(readLedger(state)['installations'], <Object?>[
        later.toJson(),
        earlier.toJson(),
      ]);
    });

    test('preserves unknown top-level keys when explicitly requested', () {
      final state = sandbox();
      writeLedger(state, <String, Object?>{
        'schemaVersion': 1,
        'installations': const <Object?>[],
        'preserved': <String, Object?>{'nested': true},
      });
      store.writeAll(state, <InstallationRecord>[
        record(),
      ], preserveUnknownKeys: true);
      final document = readLedger(state);
      expect(document['preserved'], <String, Object?>{'nested': true});
      expect(document['schemaVersion'], 1);
    });

    test(
      'writes the exact schema-only document when preservation is disabled',
      () {
        final state = sandbox();
        writeLedger(state, <String, Object?>{
          'schemaVersion': 1,
          'installations': const <Object?>[],
          'preserved': 'dropped-by-write-all',
        });
        store.writeAll(
          state,
          const <InstallationRecord>[],
          preserveUnknownKeys: false,
        );
        expect(readLedger(state), <String, Object?>{
          'schemaVersion': 1,
          'installations': const <Object?>[],
        });
      },
    );
  });

  group('LedgerStore.delete', () {
    test('deletes only the requested installation identity', () {
      final state = sandbox();
      final deleted = record(seed: 1);
      final retained = record(seed: 2);
      store.commit(state, <InstallationRecord>[deleted, retained]);
      store.delete(state, deleted.installationId);
      expect(
        store.read(state).map((entry) => entry.installationId).toList(),
        <String>[retained.installationId],
      );
    });

    test('writes the exact deletion document shape', () {
      final state = sandbox();
      writeLedger(state, <String, Object?>{
        'schemaVersion': 1,
        'installations': <Object?>[record().toJson()],
        'preserved': 'dropped-by-delete',
      });
      store.delete(state, record().installationId);
      expect(readLedger(state), <String, Object?>{
        'schemaVersion': 1,
        'installations': const <Object?>[],
      });
    });
  });

  group('LedgerStore.find', () {
    test('finds records by identity or location', () {
      final state = sandbox();
      final first = record(seed: 1);
      final second = record(seed: 2);
      store.commit(state, <InstallationRecord>[first, second]);
      expect(
        store.find(state, installationId: first.installationId)?.location,
        first.location,
      );
      expect(
        store.find(state, location: second.location)?.installationId,
        second.installationId,
      );
      expect(store.find(state, installationId: hexId('ins', 99)), isNull);
    });

    test('honors liveOnly and rejects ambiguous unfiltered matches', () {
      final state = sandbox();
      final removed = record(seed: 1, lifecycle: 'removed');
      final live = record(seed: 2);
      store.commit(state, <InstallationRecord>[removed, live]);
      expect(
        store.find(
          state,
          installationId: removed.installationId,
          liveOnly: true,
        ),
        isNull,
      );
      expect(
        store.find(state, installationId: removed.installationId)?.lifecycle,
        'removed',
      );
      expectMamba(
        () => store.find(state),
        'Ambiguous managed installation records.',
      );
    });
  });

  group('LedgerStore.refuseCrossScopeOwnership', () {
    String userStateFor(String projectState) => '$projectState-user';

    test('refuses live ownership of the same location in another scope', () {
      final projectState = sandbox();
      final userState = userStateFor(projectState);
      final location = '/native/root/shared';
      store.commit(userState, <InstallationRecord>[
        record(seed: 7, scope: LifecycleScope.user, location: location),
      ]);
      expectMamba(
        () => store.refuseCrossScopeOwnership(
          location,
          currentScope: LifecycleScope.project,
          stateRoot: (scope) =>
              scope == LifecycleScope.user ? userState : projectState,
        ),
        'Another scope already owns this physical installation; authority is ambiguous.',
      );
    });

    test('ignores removed ownership in another scope', () {
      final projectState = sandbox();
      final userState = userStateFor(projectState);
      final location = '/native/root/shared';
      store.commit(userState, <InstallationRecord>[
        record(
          seed: 7,
          scope: LifecycleScope.user,
          location: location,
          lifecycle: 'removed',
        ),
      ]);
      expect(
        () => store.refuseCrossScopeOwnership(
          location,
          currentScope: LifecycleScope.project,
          stateRoot: (scope) =>
              scope == LifecycleScope.user ? userState : projectState,
        ),
        returnsNormally,
      );
    });

    test('skips an unavailable or lock-only other state root', () {
      final projectState = sandbox();
      final userState = userStateFor(projectState);
      fs.directory('$userState/coordination').createSync(recursive: true);
      expect(
        () => store.refuseCrossScopeOwnership(
          '/native/root/shared',
          currentScope: LifecycleScope.project,
          stateRoot: (scope) =>
              scope == LifecycleScope.user ? userState : projectState,
        ),
        returnsNormally,
      );
      expect(
        () => store.refuseCrossScopeOwnership(
          '/native/root/shared',
          currentScope: LifecycleScope.project,
          stateRoot: (scope) => throw MambaException('unavailable'),
        ),
        returnsNormally,
      );
    });

    test('does not inspect the current scope', () {
      final projectState = sandbox();
      final location = '/native/root/shared';
      store.commit(projectState, <InstallationRecord>[
        record(seed: 7, location: location),
      ]);
      expect(
        () => store.refuseCrossScopeOwnership(
          location,
          currentScope: LifecycleScope.project,
          stateRoot: (scope) {
            if (scope == LifecycleScope.project) {
              fail('The current scope must not be inspected.');
            }
            return '$projectState-user';
          },
        ),
        returnsNormally,
      );
    });
  });

  test('private state directory owners retain the frozen wire spellings', () {
    // The ledger intentionally inlines these values because the lowest
    // lifecycle layer must not import conversion, authoring, or service
    // modules. This regression detector fails if an owner is renamed without
    // migrating the ledger's compatibility list in the same deliberate change.
    expect(conversionRestoreDirectoryName, 'conversion-restores');
    expect(authoringTransactionDirectoryName, 'authoring-transactions');
    expect(authoringRecoveryDirectoryName, 'authoring-recovery');
    expect(authoringStagingDirectoryName, 'authoring-staging');
    expect(instructionDraftDirectoryName, 'instruction-drafts');
    expect(authoringReceiptDirectoryName, 'authoring-receipts');
    expect(contextTemplatesDirectoryName, 'context-templates');
  });
}
