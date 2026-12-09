import 'package:logsmith/logsmith.dart';

import 'trelis_prompt_session.dart';

final class InstallationApprovalComponent {
  InstallationApprovalComponent({
    this.label = 'Apply this reviewed installation plan? (Ctrl+C to cancel)',
    this.hasTerminal,
    TrelisPromptSession? session,
  }) : session = session ?? TrelisPromptSession();

  final String label;
  final bool Function()? hasTerminal;
  final TrelisPromptSession session;

  Future<bool> render() async {
    if (hasTerminal?.call() == false) {
      session.diagnostics.info(
        'interactive prompt completed',
        attrs: const <String, Object?>{
          'event': 'prompt.completed',
          'prompt_kind': 'confirm',
          'outcome': 'unavailable',
        },
      );
      return false;
    }
    final result = await session.confirm(label);
    return session.valueOrNull(result) ?? false;
  }
}
