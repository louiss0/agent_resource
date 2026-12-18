import 'dart:async';
import 'dart:io' show stdin, stdout;

import 'package:nocterm/nocterm.dart';
import 'package:noctua/noctua.dart';

/// Process status used by the command layer for controlled cancellation.
const formSessionCancellationExitCode = 7;

/// Process status used when an interactive form requires an unavailable terminal.
const formTerminalUnavailableExitCode = 4;

/// The completion classification of one Noctua form session.
enum FormSessionStatus {
  /// Validation succeeded and the fixed submission was captured.
  completed,

  /// Escape or Ctrl+C requested controlled cancellation.
  cancelled,

  /// Nocterm shut down before submission or controlled cancellation.
  incomplete,
}

/// The adapter result of one form session.
///
/// Cancellation is represented out of band because Noctua submissions model
/// only successful values. [exitCode] is 7 exactly for cancellation; the
/// command layer applies that status after the terminal has been restored.
final class FormSessionResult<T> {
  const FormSessionResult._({required this.status, this.value});

  /// A successfully captured and converted submission.
  factory FormSessionResult.completed(T value) =>
      FormSessionResult._(status: FormSessionStatus.completed, value: value);

  /// Controlled user cancellation.
  factory FormSessionResult.cancelled() =>
      const FormSessionResult._(status: FormSessionStatus.cancelled);

  /// Terminal shutdown without a domain completion signal.
  factory FormSessionResult.incomplete() =>
      const FormSessionResult._(status: FormSessionStatus.incomplete);

  /// The completion classification.
  final FormSessionStatus status;

  /// The converted domain value when [status] is completed.
  final T? value;

  /// Whether the form completed successfully.
  bool get isComplete => status == FormSessionStatus.completed;

  /// Whether the form was cancelled in a controlled way.
  bool get isCancelled => status == FormSessionStatus.cancelled;

  /// The process status semantics represented by this result.
  int? get exitCode => isCancelled ? formSessionCancellationExitCode : null;
}

/// Interactive forms cannot start because no usable terminal is present.
final class FormTerminalUnavailableException implements Exception {
  const FormTerminalUnavailableException(this.message);

  /// Human-readable problem text.
  final String message;

  /// Usage-error status a command adapter should use.
  int get exitCode => formTerminalUnavailableExitCode;

  @override
  String toString() => message;
}

/// Cancellation key scope placed above a Noctua form.
///
/// Noctua consumes Escape for some transient field interaction and Nocterm's
/// Ctrl+C fallback is unmediated application shutdown. This scope therefore
/// handles only events that bubble out of the form: Escape and Ctrl+C become
/// one idempotent domain cancellation signal, then Nocterm is shut down
/// cleanly with terminal state restoration.
final class FormCancellationScope extends StatelessComponent {
  const FormCancellationScope({
    super.key,
    required this.onCancel,
    required this.child,
    this.shutdown = shutdownApp,
  });

  /// Domain cancellation callback. Implementations must make it idempotent.
  final void Function() onCancel;

  /// The form subtree protected by this scope.
  final Component child;

  /// Terminal shutdown seam, injectable for tests.
  final void Function() shutdown;

  /// Requests cancellation through the same path as a cancellation key.
  ///
  /// This is primarily a composition/test seam; real interaction normally
  /// arrives through [Focusable.onKeyEvent].
  void requestCancellation() {
    onCancel();
    shutdown();
  }

  bool _handleKeyEvent(KeyboardEvent event) {
    final isCancellation =
        event.logicalKey == LogicalKey.escape ||
        (event.logicalKey == LogicalKey.keyC && event.isControlPressed);
    if (!isCancellation) return false;
    requestCancellation();
    return true;
  }

  @override
  Component build(BuildContext context) {
    return Focusable(focused: true, onKeyEvent: _handleKeyEvent, child: child);
  }
}

/// One type-erased step in a chain of Noctua paginated forms.
///
/// Later steps receive the converted domain values of every earlier completed
/// step, allowing generated authoring forms to be constructed from setup
/// values without letting services depend on UI types.
abstract interface class NoctuaPaginatedFormStep {
  /// Builds this step's form using the adapter-supplied success handler.
  PaginatedForm Function(
    List<Object?> priorValues,
    SubmissionSuccessHandler<Map<String, Object?>> onSuccess,
  )
  get buildForm;

  /// Converts this step's fixed submission to its domain value.
  Object? Function(Map<String, Object?> submission) get interpret;
}

/// A typed [NoctuaPaginatedFormStep].
final class NoctuaFormStep<T> implements NoctuaPaginatedFormStep {
  const NoctuaFormStep({required this.buildForm, required this.interpret});

  @override
  final PaginatedForm Function(
    List<Object?> priorValues,
    SubmissionSuccessHandler<Map<String, Object?>> onSuccess,
  )
  buildForm;

  @override
  final T Function(Map<String, Object?> submission) interpret;
}

/// Runs Noctua forms and converts fixed submissions into domain values.
///
/// This is the composition layer's Nocterm/Noctua boundary. Services remain
/// UI-independent: they receive extracted values or validation callbacks and
/// never import either UI package. The adapter owns terminal requirement
/// checks, form execution, controlled cancellation, fixed-map capture,
/// completion detection and post-form conversion. Shutting down after a form
/// is the suspension boundary between interaction and ordinary terminal work;
/// later editor handoff can compose additional runs through this same seam.
final class NoctuaFormSessionAdapter {
  NoctuaFormSessionAdapter({
    bool Function()? hasTerminal,
    Future<void> Function(Component component)? runApplication,
    void Function()? shutdown,
  }) : _hasTerminal =
           hasTerminal ?? (() => stdin.hasTerminal && stdout.hasTerminal),
       _runApplication =
           runApplication ??
           ((component) => runApp(component, enableHotReload: false)),
       _shutdown = shutdown ?? shutdownApp;

  final bool Function() _hasTerminal;
  final Future<void> Function(Component component) _runApplication;
  final void Function() _shutdown;

  /// Runs one paginated form and interprets its fixed submission.
  ///
  /// [buildForm] receives the adapter-owned success handler and must install
  /// it as the form's `onSuccess`. The handler captures an unmodifiable copy
  /// of Noctua's fixed label-keyed map, then shuts the TUI down so completion
  /// is adapter-controlled rather than inferred from a key press.
  Future<FormSessionResult<T>> runPaginatedForm<T>({
    required PaginatedForm Function(
      SubmissionSuccessHandler<Map<String, Object?>> onSuccess,
    )
    buildForm,
    required T Function(Map<String, Object?> submission) interpret,
    bool requiresTerminal = true,
  }) async {
    if (requiresTerminal && !_hasTerminal()) {
      throw const FormTerminalUnavailableException(
        'Interactive plugin scaffolding requires a usable terminal.',
      );
    }

    var cancelled = false;
    var completed = false;
    Map<String, Object?>? submission;

    String? captureSuccess(Map<String, Object?> values) {
      if (!cancelled && !completed) {
        submission = Map<String, Object?>.unmodifiable(
          Map<String, Object?>.of(values),
        );
        completed = true;
        _shutdown();
      }
      return null;
    }

    void cancel() {
      if (!cancelled && !completed) {
        cancelled = true;
      }
    }

    final form = buildForm(captureSuccess);
    await _runApplication(
      FormCancellationScope(onCancel: cancel, shutdown: _shutdown, child: form),
    );

    if (cancelled) return FormSessionResult<T>.cancelled();
    final captured = submission;
    if (completed && captured != null) {
      return FormSessionResult<T>.completed(interpret(captured));
    }
    return FormSessionResult<T>.incomplete();
  }

  /// Runs [steps] in list order, threading every converted value forward.
  ///
  /// Each step boundary is a controlled Nocterm suspension point: the TUI is
  /// shut down after one successful form before the next form is constructed
  /// and run. Cancellation or incomplete shutdown stops the chain
  /// immediately, so later resource-specific forms are never built after a
  /// cancelled setup or authoring step.
  Future<FormSessionResult<List<Object?>>> runPaginatedFormSequence(
    List<NoctuaPaginatedFormStep> steps, {
    bool requiresTerminal = true,
  }) async {
    final values = <Object?>[];
    for (final step in steps) {
      final result = await runPaginatedForm<Object?>(
        buildForm: (onSuccess) =>
            step.buildForm(List<Object?>.unmodifiable(values), onSuccess),
        interpret: step.interpret,
        requiresTerminal: requiresTerminal,
      );
      if (!result.isComplete) {
        return FormSessionResult<List<Object?>>._(status: result.status);
      }
      values.add(result.value);
    }
    return FormSessionResult<List<Object?>>.completed(
      List<Object?>.unmodifiable(values),
    );
  }
}
