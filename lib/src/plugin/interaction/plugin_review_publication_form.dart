import 'package:nocterm/nocterm.dart';
import 'package:noctua/noctua.dart';

import '../plugin_interactive_review.dart';
import 'noctua_form_session_adapter.dart';

/// The stable label of the final publication confirmation.
const pluginPublishConfirmLabel = 'Publish the package now';

/// The stable label of the merge-into-existing-directory confirmation.
const pluginMergeConfirmLabel =
    'Merge the package into the existing directory contents';

/// Builds and interprets the compact fixed review and final publication
/// confirmation.
///
/// Noctua deliberately excludes `FormReview.fixed` from form children and
/// form-registered live reviews: fixed reviews are rendered outside the form.
/// This surface therefore composes the fixed review as a sibling immediately
/// above the isolated default-no confirmation form. The visual/order contract
/// is review first and final confirmation second, while both live in one
/// adapter-owned terminal episode and cancellation scope.
///
/// The form only captures the final decision. Publication is intentionally
/// outside the Noctua retryable submission pipeline: after this surface
/// completes the command-layer workflow performs the filesystem side effect
/// exactly once through the verified no-replace boundary.
final class PluginReviewPublicationForm {
  const PluginReviewPublicationForm({required this.review});

  /// The value-conscious fixed review data.
  final PluginInteractiveReview review;

  /// Builds the fixed review component exactly as Noctua intends fixed
  /// reviews to be rendered: outside a live submission form.
  FormReview buildFixedReview() {
    return FormReview.fixed(
      values: review.fixedValues(),
      heading: 'Review package',
      emptyMarker: '(none)',
    );
  }

  /// Builds the isolated final publication confirmation.
  ///
  /// This is exactly the kind of single-step confirmation surface for which
  /// the interaction contract permits `SingleForm`. The explicit default is
  /// no; anything other than yes declines publication. When the package
  /// merges into an existing non-empty directory, a second default-no
  /// confirmation precedes the publish decision so overwriting same-path
  /// files is never implicit.
  SingleForm buildConfirmationForm({
    required SubmissionSuccessHandler<Map<String, Object?>> onSuccess,
  }) {
    return SingleForm(
      onSuccess: onSuccess,
      submitLabel: 'Finish review',
      children: <Component>[
        if (review.mergesIntoExistingDirectory)
          ConfirmField(
            label: pluginMergeConfirmLabel,
            initialValue: YesNo.no.name,
          ),
        ConfirmField(
          label: pluginPublishConfirmLabel,
          initialValue: YesNo.no.name,
        ),
      ],
    );
  }

  /// Builds the complete review-first/confirmation-second terminal surface.
  Component build({
    required SubmissionSuccessHandler<Map<String, Object?>> onSuccess,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Component>[
        buildFixedReview(),
        buildConfirmationForm(onSuccess: onSuccess),
      ],
    );
  }

  /// Runs the complete fixed-review publication surface through [adapter].
  Future<FormSessionResult<bool>> run(NoctuaFormSessionAdapter adapter) {
    return adapter.runPaginatedForm<bool>(
      buildForm: (onSuccess) => build(onSuccess: onSuccess),
      interpret: interpretSubmission,
    );
  }

  /// Converts the fixed decision. Anything other than an explicit affirmative
  /// answer is a decline because publication defaults to false. When the
  /// merge confirmation is present it must also be an explicit yes.
  static bool interpretSubmission(Map<String, Object?> submission) {
    if (submission[pluginPublishConfirmLabel] != YesNo.yes.name) {
      return false;
    }
    final merge = submission[pluginMergeConfirmLabel];
    return merge == null || merge == YesNo.yes.name;
  }
}
