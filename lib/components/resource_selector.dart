import 'package:trelis/trelis.dart';

import 'trelis_prompt_session.dart';

/// Native multi-selection. An empty selection is never approval to mutate.
final class ResourceSelectorComponent {
  ResourceSelectorComponent({
    required this.options,
    this.defaults = const <int>[],
    this.label = 'Select resources (Ctrl+C to cancel)',
    TrelisPromptSession? session,
  }) : session = session ?? TrelisPromptSession();

  final List<String> options;
  final List<int> defaults;
  final String label;
  final TrelisPromptSession session;

  Future<List<int>?> render() async {
    if (options.isEmpty) return [];
    final result = await session.multiSelect<int>(
      label,
      [
        for (var index = 0; index < options.length; index++)
          Choice<int>(index, options[index]),
      ],
      defaultValues: [
        for (final index in defaults)
          if (index >= 0 && index < options.length) index,
      ],
    );
    return session.valueOrNull(result);
  }
}
