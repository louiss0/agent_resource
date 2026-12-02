import 'package:agent_resource/src/installation/installation_plan.dart';
import 'package:agent_resource/src/installation/installation_route.dart';
import 'package:agent_resource/src/lifecycle/lifecycle_models.dart';
import 'package:agent_resource/src/services/acquisition_service.dart';
import 'package:test/test.dart';

String hexId(String prefix, int seed) =>
    '${prefix}_${seed.toRadixString(16).padLeft(32, '0')}';

BaselineEntry fileEntry({
  String path = 'SKILL.md',
  int length = 12,
  String? sha256,
}) => BaselineEntry(
  path: path,
  type: 'file',
  length: length,
  sha256: sha256,
  executable: false,
  readOnly: false,
);

BaselineEntry linkEntry() => const BaselineEntry(
  path: '.',
  type: 'link',
  length: 0,
  sha256: null,
  executable: false,
  readOnly: false,
  target: '/source/skill',
  nativeKind: 'symlink',
  originalParent: '/native',
);

InstallationRecord record({
  ArtifactKind kind = ArtifactKind.skillCopy,
  LifecycleScope scope = LifecycleScope.project,
  String location = '/native/root/skill-a',
  String nativeRoot = '/native/root',
  List<ExposureRecord> exposures = const <ExposureRecord>[],
  List<DerivedPromptRecord> derivedPrompts = const <DerivedPromptRecord>[],
  InstallationRoute? installationRoute,
}) => InstallationRecord(
  installationId: hexId('ins', 1),
  kind: kind,
  scope: scope,
  nativeDestination: '/native/root/skill-a',
  nativeForm: 'directory',
  location: location,
  nativeRoot: nativeRoot,
  name: 'skill-a',
  nativeProfile: null,
  validatedProfiles: const <String>['claude'],
  knownConsumers: const <String>['codex'],
  baseline: ArtifactBaseline([fileEntry()]),
  lifecycle: 'live',
  origin: const <String, Object?>{'source': 'test'},
  backupIds: <String>[hexId('bak', 2)],
  transactionId: hexId('trx', 3),
  exposures: exposures,
  derivedPrompts: derivedPrompts,
  installationRoute: installationRoute,
);

void main() {
  group('ArtifactKind wire helpers', () {
    test('every kind round-trips through its wire name', () {
      for (final kind in ArtifactKind.values) {
        expect(artifactKindFromWire(kind.wireName), kind);
      }
    });

    test('wire names are stable', () {
      expect(
        ArtifactKind.values.map((kind) => kind.wireName).toList(),
        <String>[
          'skill-copy',
          'skill-link',
          'skill-canonical',
          'agent-file',
          'prompt-template',
        ],
      );
    });

    test('unknown wire names are rejected', () {
      expect(
        () => artifactKindFromWire('nope'),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Unsupported artifact kind: nope',
          ),
        ),
      );
    });
  });

  group('BaselineEntry', () {
    test('wire-valued entry types are stable and exposed as a typed view', () {
      expect(
        BaselineEntryType.values.map((type) => type.wireName).toList(),
        <String>['file', 'directory', 'link'],
      );
      expect(fileEntry().entryType, BaselineEntryType.file);
      expect(linkEntry().entryType, BaselineEntryType.link);
    });

    test('file entries round-trip through json', () {
      final entry = fileEntry(sha256: 'a' * 64);
      final decoded = BaselineEntry.fromJson(entry.toJson());
      expect(decoded.path, entry.path);
      expect(decoded.type, 'file');
      expect(decoded.entryType, BaselineEntryType.file);
      expect(decoded.sha256, 'a' * 64);
      expect(decoded.target, isNull);
    });

    test('link evidence is rejected on file entries', () {
      final json = fileEntry().toJson()..['target'] = '/somewhere';
      expect(
        () => BaselineEntry.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });

    test('link entries round-trip when complete', () {
      final decoded = BaselineEntry.fromJson(linkEntry().toJson());
      expect(decoded.type, 'link');
      expect(decoded.target, '/source/skill');
      expect(decoded.nativeKind, 'symlink');
      expect(decoded.originalParent, '/native');
    });

    test('incomplete link entries are rejected', () {
      final json = linkEntry().toJson()..remove('target');
      expect(
        () => BaselineEntry.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });

    test('negative lengths are rejected', () {
      final json = fileEntry().toJson()..['length'] = -1;
      expect(
        () => BaselineEntry.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('ArtifactBaseline', () {
    test('round-trips through json', () {
      final baseline = ArtifactBaseline([fileEntry(), fileEntry(path: 'b.md')]);
      final decoded = ArtifactBaseline.fromJson(baseline.toJson());
      expect(decoded.entries.length, 2);
      expect(decoded.digest, baseline.digest);
    });

    test('digest is stable and order-sensitive', () {
      final a = fileEntry(path: 'a.md');
      final b = fileEntry(path: 'b.md');
      expect(
        ArtifactBaseline([a, b]).digest,
        isNot(ArtifactBaseline([b, a]).digest),
      );
      expect(ArtifactBaseline([a, b]).digest, ArtifactBaseline([a, b]).digest);
      expect(
        ArtifactBaseline([a, b]).digest,
        matches(RegExp(r'^[a-f0-9]{64}$')),
      );
    });
  });

  group('ExposureRecord', () {
    test('round-trips through json', () {
      final exposure = ExposureRecord(
        path: '/exposed/skill-a',
        target: 'claude',
        nativeKind: 'junction',
        baseline: ArtifactBaseline([fileEntry()]),
      );
      final decoded = ExposureRecord.fromJson(exposure.toJson());
      expect(decoded.path, '/exposed/skill-a');
      expect(decoded.target, 'claude');
      expect(decoded.nativeKind, 'junction');
    });

    test('rejects unknown exposure targets', () {
      final exposure = ExposureRecord(
        path: '/exposed/skill-a',
        target: 'claude',
        nativeKind: 'junction',
        baseline: ArtifactBaseline([fileEntry()]),
      );
      final json = exposure.toJson()..['target'] = 'pi';
      expect(
        () => ExposureRecord.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('DerivedPromptRecord', () {
    test('round-trips through json', () {
      final prompt = DerivedPromptRecord(
        path: '/prompts/skill-a.md',
        baseline: ArtifactBaseline([fileEntry()]),
      );
      final decoded = DerivedPromptRecord.fromJson(prompt.toJson());
      expect(decoded.path, '/prompts/skill-a.md');
      expect(decoded.baseline.digest, prompt.baseline.digest);
    });
  });

  group('InstallationRecord', () {
    test('copy records round-trip through json', () {
      final original = record();
      final decoded = InstallationRecord.fromJson(original.toJson());
      expect(decoded.installationId, original.installationId);
      expect(decoded.kind, ArtifactKind.skillCopy);
      expect(decoded.scope, LifecycleScope.project);
      expect(decoded.location, '/native/root/skill-a');
      expect(decoded.validatedProfiles, <String>['claude']);
      expect(decoded.knownConsumers, <String>['codex']);
      expect(decoded.backupIds, <String>[hexId('bak', 2)]);
      expect(decoded.transactionId, hexId('trx', 3));
      expect(decoded.exposures, isEmpty);
    });

    test(
      'canonical records round-trip with exposures and schema version 2',
      () {
        final original = record(
          kind: ArtifactKind.skillCanonical,
          exposures: <ExposureRecord>[
            ExposureRecord(
              path: '/exposed/skill-a',
              target: 'codex',
              nativeKind: 'symlink',
              baseline: ArtifactBaseline([linkEntry()]),
            ),
          ],
        );
        final json = original.toJson();
        expect(json['recordSchemaVersion'], 2);
        expect(json.containsKey('exposures'), isTrue);
        final decoded = InstallationRecord.fromJson(json);
        expect(decoded.kind, ArtifactKind.skillCanonical);
        expect(decoded.exposures.single.target, 'codex');
      },
    );

    test('non-canonical records reject canonical evidence', () {
      final json = record().toJson()
        ..['recordSchemaVersion'] = 2
        ..['exposures'] = <Object?>[];
      expect(
        () => InstallationRecord.fromJson(json),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Unexpected canonical installation evidence.',
          ),
        ),
      );
    });

    test('canonical records require schema version 2 and exposures', () {
      final json = record(kind: ArtifactKind.skillCanonical).toJson()
        ..remove('exposures');
      expect(
        () => InstallationRecord.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });

    test('locations escaping the native root are rejected', () {
      final json = record(location: '/elsewhere/skill-a').toJson();
      expect(
        () => InstallationRecord.fromJson(json),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Installation location escapes native root.',
          ),
        ),
      );
    });

    test('malformed installation ids are rejected', () {
      final json = record().toJson()..['installationId'] = 'ins_nope';
      expect(
        () => InstallationRecord.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });

    test('wire-valued installation lifecycle states are stable and typed', () {
      expect(
        InstallationLifecycle.values.map((state) => state.wireName).toList(),
        <String>['live', 'removed'],
      );
      expect(record().lifecycleState, InstallationLifecycle.live);
      final decoded = InstallationRecord.fromJson(
        record().copyWith(lifecycle: 'removed').toJson(),
      );
      expect(decoded.lifecycle, 'removed');
      expect(decoded.lifecycleState, InstallationLifecycle.removed);
    });

    test('copyWith preserves untouched fields and clears the transaction', () {
      final original = record();
      final cleared = original.copyWith(clearTransaction: true);
      expect(cleared.transactionId, isNull);
      expect(cleared.installationId, original.installationId);
      expect(cleared.baseline.digest, original.baseline.digest);
      final updated = original.copyWith(lifecycle: 'removed');
      expect(updated.lifecycle, 'removed');
      expect(updated.lifecycleState, InstallationLifecycle.removed);
      expect(updated.transactionId, original.transactionId);
      expect(
        () => original.copyWith(lifecycle: 'unvalidated'),
        throwsA(isA<FormatException>()),
      );
    });

    test('routes matching the record round-trip', () {
      final route = InstallationRoute(
        source: const AcquisitionProvenance(
          kind: AcquisitionLocatorKind.local,
          requestedLocator: '/src',
          resolvedLocator: '/src',
          subpath: null,
          temporary: false,
          directFile: false,
          durableLocalDirectory: true,
        ),
        sourceKind: AcquisitionSourceKind.resource,
        sourceRelativePath: 'skill-a',
        scope: LifecycleScope.project,
        targets: const <InstallationRouteTarget>[
          InstallationRouteTarget.claude,
        ],
        method: InstallationMethod.copy,
        derivedArtifacts: const <ManagedDerivedArtifact>[],
      );
      final original = record(installationRoute: route);
      final decoded = InstallationRecord.fromJson(original.toJson());
      expect(decoded.installationRoute?.method, InstallationMethod.copy);
    });

    test('routes contradicting the record kind are rejected', () {
      final route = InstallationRoute(
        source: const AcquisitionProvenance(
          kind: AcquisitionLocatorKind.local,
          requestedLocator: '/src',
          resolvedLocator: '/src',
          subpath: null,
          temporary: false,
          directFile: false,
          durableLocalDirectory: true,
        ),
        sourceKind: AcquisitionSourceKind.resource,
        sourceRelativePath: 'skill-a',
        scope: LifecycleScope.project,
        targets: const <InstallationRouteTarget>[
          InstallationRouteTarget.claude,
        ],
        method: InstallationMethod.sourceLink,
        derivedArtifacts: const <ManagedDerivedArtifact>[],
      );
      final json = record(installationRoute: route).toJson();
      expect(
        () => InstallationRecord.fromJson(json),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Installation route does not match its record.',
          ),
        ),
      );
    });
  });

  group('LifecycleResult', () {
    test('envelope carries schema version and sections', () {
      final result = LifecycleResult(
        command: 'install',
        outcome: 'applied',
        data: const <String, Object?>{'id': 'x'},
      );
      expect(result.envelope(), <String, Object?>{
        'schemaVersion': 1,
        'command': 'install',
        'outcome': 'applied',
        'data': const <String, Object?>{'id': 'x'},
        'diagnostics': const <Map<String, Object?>>[],
      });
    });

    test('renderText sanitizes control characters', () {
      final result = LifecycleResult(
        command: 'verify',
        outcome: 'ok',
        data: const <String, Object?>{'note': 'bad\nvalue'},
      );
      final text = result.renderText();
      expect(text, contains('verify: ok'));
      expect(text, contains('bad?value'));
      expect(text, isNot(contains('bad\nvalue')));
    });
  });
}
