import 'package:logsmith/logsmith.dart';
import 'package:trelis/trelis.dart';

import '../src/diagnostics/app_diagnostics.dart';

/// The one composition-owned Trelis interaction session for an invocation.
///
/// A session owns the [RailTheme], so prompts share one terminal lease and
/// interaction configuration. Components receive this object rather than
/// constructing a theme for each question. The diagnostics side channel is
/// deliberately injected and silent by default.
final class TrelisPromptSession {
  TrelisPromptSession({
    RailTheme? theme,
    AppDiagnostics? diagnostics,
    this.suppressProgress,
    this.suppressProgressValue = false,
    this.hasTerminal,
  }) : theme = theme ?? RailTheme(),
       diagnostics = diagnostics ?? AppDiagnostics.sharedSilent;

  /// The theme shared by every prompt and feedback handle in this session.
  final RailTheme theme;

  /// The operational diagnostic sink for prompt outcomes.
  final AppDiagnostics diagnostics;

  /// Dynamically determines whether live progress should be omitted because
  /// verbose diagnostics are carrying the operation's progress story.
  ///
  /// The callback is evaluated when an operation starts, allowing command
  /// pre-run wiring to update verbosity without rebuilding the session.
  final bool Function()? suppressProgress;

  /// Static convenience for callers whose verbosity is known at composition
  /// time. Prefer [suppressProgress] when command pre-run sets it later.
  final bool suppressProgressValue;

  /// Optional terminal availability observation supplied by the composition
  /// boundary. A known unavailable terminal skips live progress entirely.
  final bool Function()? hasTerminal;

  bool get progressSuppressed =>
      suppressProgress?.call() ?? suppressProgressValue;

  Future<PromptResult<String>> textInput(
    String label, {
    bool required = false,
    String initialValue = '',
  }) => _run(
    'text_input',
    theme.textInput(label, required: required, initialValue: initialValue),
  );

  Future<PromptResult<bool>> confirm(
    String label, {
    bool initialValue = false,
  }) => _run('confirm', theme.confirm(label, initialValue: initialValue));

  Future<PromptResult<T>> select<T>(
    String label,
    List<Choice<T>> choices, {
    T? defaultValue,
  }) =>
      _run('select', theme.select(label, choices, defaultValue: defaultValue));

  Future<PromptResult<List<T>>> multiSelect<T>(
    String label,
    List<Choice<T>> choices, {
    List<T> defaultValues = const [],
  }) => _run(
    'multi_select',
    theme.multiSelect(label, choices, defaultValues: defaultValues),
  );

  /// Runs [work] with a Trelis spinner unless progress is suppressed.
  Future<T> withSpinner<T>(String label, Future<T> Function() work) async {
    if (progressSuppressed || (hasTerminal != null && !hasTerminal!())) {
      return work();
    }
    final spinner = await theme.spinner(label).start();
    return spinner.run(work);
  }

  /// Collapses every non-accepted outcome to the application's nullable
  /// contract while preserving accepted false and empty collection values.
  T? valueOrNull<T>(PromptResult<T> result) => switch (result) {
    Accepted<T>(:final value) => value,
    Cancelled<T>() ||
    Interrupted<T>() ||
    InputEnded<T>() ||
    Unavailable<T>() => null,
  };

  Future<PromptResult<T>> _run<T>(
    String promptKind,
    ThemePrompt<T> prompt,
  ) async {
    final result = await prompt.prompt();
    diagnostics.info(
      'interactive prompt completed',
      attrs: <String, Object?>{
        'event': 'prompt.completed',
        'prompt_kind': promptKind,
        'outcome': _outcome(result),
      },
    );
    return result;
  }

  String _outcome<T>(PromptResult<T> result) => switch (result) {
    Accepted<T>() => 'accepted',
    Cancelled<T>() => 'cancelled',
    Interrupted<T>() => 'interrupted',
    InputEnded<T>() => 'input_ended',
    Unavailable<T>() => 'unavailable',
  };
}
