import 'package:trelis/trelis.dart';

import 'trelis_prompt_session.dart';

final class AgentProfileComponent {
  AgentProfileComponent({
    this.label = 'Native agent profile (Ctrl+C to cancel)',
    TrelisPromptSession? session,
  }) : session = session ?? TrelisPromptSession();

  final String label;
  final TrelisPromptSession session;

  Future<String?> render() async {
    const options = ['claude', 'codex', 'pi-common', 'antigravity'];
    final result = await session.select<String>(label, [
      for (final option in options) Choice<String>(option, option),
    ]);
    return session.valueOrNull(result);
  }
}
