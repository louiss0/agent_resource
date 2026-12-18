import 'package:agent_resource/src/plugin/plugin_interactive_review.dart';
import 'package:test/test.dart';

void main() {
  group('PluginInteractiveReview', () {
    test('fixed values are compact, complete, and value-conscious', () {
      const review = PluginInteractiveReview(
        targetSpelling: 'claude',
        destination: '/packages/demo',
        packageName: 'demo',
        skillNames: <String>['alpha', 'beta'],
        agentNames: <String>['reviewer'],
        mcpServerNames: <String>['backend'],
        assetPaths: <String>['skills/alpha/assets/logo.png', 'assets/icon.png'],
        metadataSummary: <String>[
          'version',
          'description',
          'author (with email, URL)',
          'keywords (3)',
        ],
        validationSummary: 'valid (0 errors, 1 warning)',
        warnings: <String>['SKILL_OPTIONAL: optional field absent'],
        supportingFileCounts: <String, int>{
          'scripts': 1,
          'references': 2,
          'assets': 1,
        },
        draftNotes: <String>[
          'skill alpha draft dr_alpha',
          'agent reviewer draft dr_reviewer',
        ],
      );

      expect(review.fixedValues(), <String, Object?>{
        pluginReviewTargetLabel: 'claude',
        pluginReviewDestinationLabel: '/packages/demo',
        pluginReviewPackageNameLabel: 'demo',
        pluginReviewSkillCountLabel: 2,
        pluginReviewSkillNamesLabel: <String>['alpha', 'beta'],
        pluginReviewAgentCountLabel: 1,
        pluginReviewAgentNamesLabel: <String>['reviewer'],
        pluginReviewMcpServerCountLabel: 1,
        pluginReviewMcpServerNamesLabel: <String>['backend'],
        pluginReviewAssetPathsLabel: <String>[
          'skills/alpha/assets/logo.png',
          'assets/icon.png',
        ],
        pluginReviewMetadataSummaryLabel: <String>[
          'version',
          'description',
          'author (with email, URL)',
          'keywords (3)',
        ],
        pluginReviewValidationLabel: 'valid (0 errors, 1 warning)',
        pluginReviewWarningsLabel: <String>[
          'SKILL_OPTIONAL: optional field absent',
        ],
        pluginReviewSupportingFileCountsLabel: <String, int>{
          'scripts': 1,
          'references': 2,
          'assets': 1,
        },
        pluginReviewDraftNotesLabel: <String>[
          'skill alpha draft dr_alpha',
          'agent reviewer draft dr_reviewer',
        ],
      });
    });

    test(
      'zero-resource categories stay compact instead of rendering empty rows',
      () {
        const review = PluginInteractiveReview(
          targetSpelling: 'generic',
          destination: '/packages/demo',
          packageName: 'demo',
          skillNames: <String>['alpha'],
          validationSummary: 'valid (0 errors, 0 warnings)',
        );

        final values = review.fixedValues();
        expect(values, isNot(contains(pluginReviewAgentCountLabel)));
        expect(values, isNot(contains(pluginReviewAgentNamesLabel)));
        expect(values, isNot(contains(pluginReviewMcpServerCountLabel)));
        expect(values[pluginReviewWarningsLabel], isEmpty);
        expect(values[pluginReviewSupportingFileCountsLabel], isEmpty);
        expect(values[pluginReviewDraftNotesLabel], isEmpty);
      },
    );
  });
}
