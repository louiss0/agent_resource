import 'package:agent_resource/src/plugin/plugin_conversion_review.dart';
import 'package:test/test.dart';

void main() {
  group('enforcePluginConversionApproval', () {
    test('refuses safety-significant omissions even when approved', () {
      final review = PluginConversionReview(
        resourceName: 'sec-agent',
        fields: const <PluginFieldAccount>[
          PluginFieldAccount(
            field: 'sandboxPolicy',
            status: PluginFieldAccountStatus.omitted,
            safetySignificant: true,
          ),
        ],
      );

      expect(
        () => enforcePluginConversionApproval(
          review,
          approvedResources: const <String>{'sec-agent'},
        ),
        throwsA(
          isA<PluginConversionApprovalException>().having(
            (e) => e.message,
            'message',
            allOf(contains('safety-significant'), contains('sandboxPolicy')),
          ),
        ),
      );
    });

    test('requires exact resource name approval for non-safety omissions', () {
      final review = PluginConversionReview(
        resourceName: 'helper-agent',
        fields: const <PluginFieldAccount>[
          PluginFieldAccount(
            field: 'color',
            status: PluginFieldAccountStatus.unrepresentable,
          ),
        ],
      );

      expect(
        () => enforcePluginConversionApproval(
          review,
          approvedResources: const <String>{'other-agent'},
        ),
        throwsA(
          isA<PluginConversionApprovalException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('helper-agent'),
              contains('--approve-import helper-agent'),
              contains('color'),
            ),
          ),
        ),
      );

      expect(
        () => enforcePluginConversionApproval(
          review,
          approvedResources: const <String>{'helper-agent'},
        ),
        returnsNormally,
      );
    });
  });
}
