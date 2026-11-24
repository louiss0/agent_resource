import 'package:interact2/interact2.dart' as interact;

import 'prompt_support.dart';

final class InstallationScopeComponent {
  const InstallationScopeComponent({
    required this.options,
    this.label = 'Installation scope (Ctrl+C to cancel)',
    this.select,
  });

  final List<String> options;
  final String label;
  final int Function(interact.Select)? select;

  Future<String?> render() async {
    final prompt = interact.Select(prompt: label, options: options);
    final index = runPrompt(
      () => select == null ? prompt.interact() : select!(prompt),
    );
    return index < 0 ? null : options[index];
  }
}
