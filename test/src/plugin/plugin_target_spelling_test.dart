import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  group('user-facing target spelling seam', () {
    test('the portable target spells generic to users', () {
      expect(PluginTarget.portable.spelling, 'generic');
      expect(PluginTarget.claude.spelling, 'claude');
      expect(PluginTarget.antigravity.spelling, 'antigravity');
    });

    test('implements MambaEnumValue so CLI parsing uses the spelling', () {
      expect(PluginTarget.portable, isA<MambaEnumValue>());
      expect((PluginTarget.portable as MambaEnumValue).value, 'generic');
    });

    test('the internal portable member name is preserved', () {
      // The internal model seam keeps the portable spelling; it is never
      // user-facing.
      expect(PluginTarget.portable.name, 'portable');
    });

    test('spellings are unique across all targets', () {
      final spellings = <String>[
        for (final target in PluginTarget.values) target.spelling,
      ];
      expect(spellings.toSet(), hasLength(PluginTarget.values.length));
    });

    test('parse accepts exact user-facing spellings', () {
      expect(PluginTargetSpelling.parse('generic'), PluginTarget.portable);
      expect(PluginTargetSpelling.parse('claude'), PluginTarget.claude);
      expect(
        PluginTargetSpelling.parse('antigravity'),
        PluginTarget.antigravity,
      );
    });

    test('parse rejects the internal portable spelling and other input', () {
      expect(PluginTargetSpelling.parse('portable'), isNull);
      expect(PluginTargetSpelling.parse('Generic'), isNull);
      expect(PluginTargetSpelling.parse('bogus'), isNull);
      expect(PluginTargetSpelling.parse(''), isNull);
    });

    test('agents and presentation support follow the target', () {
      expect(PluginTarget.portable.supportsAgents, isFalse);
      expect(PluginTarget.portable.supportsPresentation, isFalse);
      expect(PluginTarget.claude.supportsAgents, isTrue);
      expect(PluginTarget.claude.supportsPresentation, isTrue);
      expect(PluginTarget.antigravity.supportsAgents, isTrue);
      expect(PluginTarget.antigravity.supportsPresentation, isTrue);
    });
  });
}
