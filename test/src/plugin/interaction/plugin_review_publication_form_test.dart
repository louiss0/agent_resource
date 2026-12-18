import 'package:agent_resource/src/plugin/interaction/noctua_form_session_adapter.dart';
import 'package:agent_resource/src/plugin/interaction/plugin_review_publication_form.dart';
import 'package:agent_resource/src/plugin/plugin_interactive_review.dart';
import 'package:nocterm/nocterm.dart' hide isEmpty, isNotEmpty;
import 'package:noctua/noctua.dart';
import 'package:test/test.dart';

void main() {
  const review = PluginInteractiveReview(
    targetSpelling: 'claude',
    destination: '/packages/demo',
    packageName: 'demo',
    skillNames: <String>['alpha'],
    mcpServerNames: <String>['backend'],
    assetPaths: <String>['assets/icon.png'],
    validationSummary: 'valid (0 errors, 0 warnings)',
    warnings: <String>['static validation warning'],
    supportingFileCounts: <String, int>{'scripts': 1},
  );

  group('PluginReviewPublicationForm', () {
    test('renders FormReview.fixed before the confirmation and defaults publication to no', () {
      final surface = PluginReviewPublicationForm(review: review);
      final fixedReview = surface.buildFixedReview();
      final confirmation = surface.buildConfirmationForm(
        onSuccess: (_) => null,
      );
      final composed = surface.build(onSuccess: (_) => null);

      expect(fixedReview.fixedValues, review.fixedValues());
      expect(fixedReview.submitLabel, isNull);
      expect(fixedReview.showsSubmissionStatus, isFalse);
      expect(composed, isA<Column>());
      expect((composed as Column).children.first, isA<FormReview>());
      final confirm = confirmation.children.whereType<ConfirmField>().single;
      expect(confirm.label, pluginPublishConfirmLabel);
      expect(confirm.initialValue, YesNo.no.name);
    });

    test(
      'renders the fixed review values without a live submission review',
      () async {
        await testNocterm('fixed plugin review', (tester) async {
          await tester.pumpComponent(
            PluginReviewPublicationForm(review: review)
                .build(onSuccess: (_) => null),
          );
          await tester.pump();

          expect(tester.terminalState, containsText('/packages/demo'));
          expect(tester.terminalState, containsText('alpha'));
          expect(
            tester.terminalState,
            containsText('valid (0 errors, 0 warnings)'),
          );
        });
      },
    );

    test(
      'harness interaction captures an explicit yes before publication',
      () async {
        await testNocterm('fixed publication decision', (tester) async {
          final submissions = <Map<String, Object?>>[];
          await tester.pumpComponent(
            FormCancellationScope(
              onCancel: () {},
              shutdown: () {},
              child: PluginReviewPublicationForm(review: review).build(
                onSuccess: (submission) {
                  submissions.add(Map<String, Object?>.of(submission));
                  return null;
                },
              ),
            ),
          );

          await tester.sendKey(LogicalKey.arrowLeft);
          await tester.sendEnter(); // choose the highlighted affirmative answer
          await tester.sendTab();
          await tester.sendEnter();
          await tester.pump(const Duration(milliseconds: 50));

          expect(submissions, hasLength(1));
          expect(
            PluginReviewPublicationForm.interpretSubmission(submissions.single),
            isTrue,
          );
        });
      },
    );

    test(
      'harness submission without an affirmative choice remains a decline',
      () async {
        await testNocterm('fixed publication default', (tester) async {
          final submissions = <Map<String, Object?>>[];
          await tester.pumpComponent(
            PluginReviewPublicationForm(review: review).build(
              onSuccess: (submission) {
                submissions.add(Map<String, Object?>.of(submission));
                return null;
              },
            ),
          );

          await tester.sendTab();
          await tester.sendEnter();
          await tester.pump(const Duration(milliseconds: 50));

          expect(submissions, hasLength(1));
          expect(
            PluginReviewPublicationForm.interpretSubmission(submissions.single),
            isFalse,
          );
        });
      },
    );

    test('only an explicit yes is publication consent', () {
      expect(
        PluginReviewPublicationForm.interpretSubmission(const <String, Object?>{
          pluginPublishConfirmLabel: 'yes',
        }),
        isTrue,
      );
      expect(
        PluginReviewPublicationForm.interpretSubmission(const <String, Object?>{
          pluginPublishConfirmLabel: 'no',
        }),
        isFalse,
      );
      expect(
        PluginReviewPublicationForm.interpretSubmission(
          const <String, Object?>{},
        ),
        isFalse,
      );
    });

    group('merge into an existing directory', () {
      const mergeReview = PluginInteractiveReview(
        targetSpelling: 'claude',
        destination: '/packages/demo',
        packageName: 'demo',
        validationSummary: 'valid (0 errors, 0 warnings)',
        mergesIntoExistingDirectory: true,
      );

      test(
        'adds a default-no merge confirmation before the publish decision',
        () {
          final confirmation = PluginReviewPublicationForm(
            review: mergeReview,
          ).buildConfirmationForm(onSuccess: (_) => null);

          final confirms = confirmation.children
              .whereType<ConfirmField>()
              .toList();
          expect(confirms, hasLength(2));
          expect(confirms[0].label, pluginMergeConfirmLabel);
          expect(confirms[0].initialValue, YesNo.no.name);
          expect(confirms[1].label, pluginPublishConfirmLabel);
          expect(confirms[1].initialValue, YesNo.no.name);
        },
      );

      test('requires both the merge and publish answers to be yes', () {
        expect(
          PluginReviewPublicationForm.interpretSubmission(const <
              String,
              Object?>{
            pluginMergeConfirmLabel: 'yes',
            pluginPublishConfirmLabel: 'yes',
          }),
          isTrue,
        );
        expect(
          PluginReviewPublicationForm.interpretSubmission(const <
              String,
              Object?>{
            pluginMergeConfirmLabel: 'no',
            pluginPublishConfirmLabel: 'yes',
          }),
          isFalse,
        );
        expect(
          PluginReviewPublicationForm.interpretSubmission(const <
              String,
              Object?>{
            pluginMergeConfirmLabel: 'yes',
            pluginPublishConfirmLabel: 'no',
          }),
          isFalse,
        );
      });
    });
  });
}
