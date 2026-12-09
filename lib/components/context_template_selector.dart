import 'package:trelis/trelis.dart';

import 'trelis_prompt_session.dart';

/// Encapsulates a Trelis template selector behind one async `render`.
final class ContextTemplateSelectorComponent {
  ContextTemplateSelectorComponent({
    required this.options,
    this.label = 'Select a context template',
    TrelisPromptSession? session,
  }) : session = session ?? TrelisPromptSession();

  final List<String> options;
  final String label;
  final TrelisPromptSession session;

  Future<String?> render() async {
    if (options.isEmpty) return null;
    final result = await session.select<String>(label, [
      for (final option in options) Choice<String>(option, option),
    ]);
    return session.valueOrNull(result);
  }
}
