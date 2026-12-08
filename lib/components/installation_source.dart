import 'trelis_prompt_session.dart';

/// Text input for an omitted installation source. Blank cancels.
final class InstallationSourceComponent {
  InstallationSourceComponent({
    this.label = 'Resource source (Ctrl+C to cancel)',
    TrelisPromptSession? session,
  }) : session = session ?? TrelisPromptSession();

  final String label;
  final TrelisPromptSession session;

  Future<String?> render() async {
    final value = session.valueOrNull(await session.textInput(label));
    return value == null || value.trim().isEmpty ? null : value.trim();
  }
}
