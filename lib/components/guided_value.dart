import 'trelis_prompt_session.dart';

/// Encapsulates a Trelis text prompt behind one async `render`.
final class GuidedValueComponent {
  GuidedValueComponent({
    this.label = 'Project name',
    TrelisPromptSession? session,
  }) : session = session ?? TrelisPromptSession();

  final String label;
  final TrelisPromptSession session;

  /// Returns null for blank input and every non-accepted interaction outcome.
  Future<String?> render() async {
    final value = session.valueOrNull(await session.textInput(label));
    return value == null || value.trim().isEmpty ? null : value.trim();
  }
}
