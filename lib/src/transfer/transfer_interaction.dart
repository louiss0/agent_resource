import 'dart:io' show stdin, stdout;

import 'package:mamba/mamba.dart';

/// The narrow seam for missing conversion decisions on an interactive TTY.
///
/// Unattended and JSON invocations never reach an interactive implementation;
/// they fail closed with missing-decision diagnostics. Tests inject a
/// scripted implementation at the command seam.
abstract interface class TransferInteraction {
  bool get available;

  /// Asks one conversion question and returns the answer, or null when the
  /// user cancels.
  Future<String?> ask(String prompt);
}

final class UnavailableTransferInteraction implements TransferInteraction {
  const UnavailableTransferInteraction();

  @override
  bool get available => false;

  @override
  Future<String?> ask(String prompt) async => null;
}

final class ScriptedTransferInteraction implements TransferInteraction {
  ScriptedTransferInteraction(this.answers, {this.available = true});

  final List<String> answers;
  var _index = 0;

  @override
  final bool available;

  @override
  Future<String?> ask(String prompt) async {
    if (_index >= answers.length) return null;
    return answers[_index++];
  }
}

/// Resolves one required decision: an explicit value, or an interactive
/// answer, or a fail-closed missing-decision refusal.
Future<String> requireTransferDecision({
  required String field,
  required String prompt,
  required TransferInteraction interaction,
  required bool nonInteractive,
  required String command,
}) async {
  if (nonInteractive || !interaction.available) {
    throw MambaException(
      'Conversion requires an explicit decision for $field. Supply the '
      'typed conversion input or --decision; noninteractive transfer never '
      'prompts. Command: $command.',
      exitCode: 4,
    );
  }
  final answer = await interaction.ask(prompt);
  if (answer == null) {
    throw MambaException('Transfer cancelled.', exitCode: 7);
  }
  final trimmed = answer.trim();
  if (trimmed.isEmpty) {
    throw MambaException(
      'Conversion requires an explicit decision for $field; the answer was blank.',
      exitCode: 4,
    );
  }
  return trimmed;
}

typedef TransferDecisionPrompt = Future<String?> Function(String prompt);

/// Interactive TTY implementation. JSON and --unattended invocations never
/// construct an available instance, so they fail closed instead of blocking.
final class ConsoleTransferInteraction implements TransferInteraction {
  ConsoleTransferInteraction({
    required bool Function() hasTerminal,
    this.prompt,
  }) : _hasTerminal = hasTerminal;

  final bool Function() _hasTerminal;
  final TransferDecisionPrompt? prompt;

  @override
  bool get available => _hasTerminal();

  @override
  Future<String?> ask(String question) async {
    if (!available) return null;
    final callback = prompt;
    if (callback != null) return callback(question);
    stdout.write('$question ');
    return stdin.readLineSync();
  }
}
