import 'trelis_prompt_session.dart';

/// Trelis progress with completion on success and failure propagation.
final class AcquisitionProgressComponent {
  AcquisitionProgressComponent({
    this.label = 'Acquiring source',
    TrelisPromptSession? session,
  }) : session = session ?? TrelisPromptSession();

  final String label;
  final TrelisPromptSession session;

  Future<T> render<T>(Future<T> Function() work) =>
      session.withSpinner(label, work);
}

/// Runs acquisition work with optional progress presentation.
typedef AcquisitionProgress = Future<T> Function<T>(
  String label,
  Future<T> Function() work,
);
