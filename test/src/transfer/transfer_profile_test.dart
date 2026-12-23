import 'package:agent_resource/src/harness/harness_catalog.dart';
import 'package:agent_resource/src/transfer/transfer_profile.dart';
import 'package:test/test.dart';

void main() {
  group('TransferHarnessProfile', () {
    test('every harness declares a documentation-targeted profile', () {
      for (final id in HarnessId.values) {
        final profile = TransferProfileCatalog.profileFor(id);
        expect(profile.harness, id);
        expect(
          profile.compatibility,
          TransferCompatibility.documentationTargeted,
        );
        expect(profile.documentationBaseline, isNotEmpty);
        expect(profile.skillSupported, isTrue);
      }
    });

    test('prompt forms are harness-relative and distinct', () {
      expect(
        TransferProfileCatalog.profileFor(HarnessId.claude).promptForm,
        TransferPromptForm.skillBacked,
      );
      expect(
        TransferProfileCatalog.profileFor(HarnessId.codex).promptForm,
        TransferPromptForm.skillBacked,
      );
      expect(
        TransferProfileCatalog.profileFor(HarnessId.antigravity).promptForm,
        TransferPromptForm.skillBacked,
      );
      expect(
        TransferProfileCatalog.profileFor(HarnessId.pi).promptForm,
        TransferPromptForm.template,
      );
    });

    test('every documented resource kind is available without a version', () {
      for (final id in HarnessId.values) {
        final profile = TransferProfileCatalog.profileFor(id);
        for (final kind in TransferResourceKind.values) {
          expect(
            profile.availabilityOf(kind).available,
            isTrue,
            reason: '${id.wireName}/${kind.name}',
          );
        }
      }
    });
  });

  group('compareHarnessVersions', () {
    test('orders dotted numeric versions', () {
      expect(compareHarnessVersions('2.12.0', '2.9.9'), greaterThan(0));
      expect(compareHarnessVersions('2.9.9', '2.12.0'), lessThan(0));
      expect(compareHarnessVersions('1.0', '1.0.0'), 0);
      expect(compareHarnessVersions('10.0', '9.9'), greaterThan(0));
    });
  });
}
