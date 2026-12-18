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

/// Resolves the process-wide keyboard events of the active Nocterm binding.
///
/// Nocterm exposes this stream before key routing. That is the only reliable
/// Noctua 1.0.0 cancellation seam because fields, navigation mode, help and
/// transient pickers may consume the bubbled Escape key. Test bindings do not
/// expose the terminal stream, so absence simply leaves bubbling cancellation
/// in place unless a test injects [FormCancellationScope.keyboardEvents].
Stream<KeyboardEvent>? _defaultTerminalKeyboardEvents() {
  try {
    final binding = NoctermBinding.instance;
    return binding is TerminalBinding ? binding.keyboardEvents : null;
  } on Object {
    return null;
  }
}

/// Cancellation key scope placed above a Noctua form.
///
/// Escape and Ctrl+C are controlled cancellation in every form state. The
/// scope keeps the legacy bubbling handler for test backends and additionally
/// observes Nocterm's pre-routing keyboard stream. The raw observation is
/// deliberate: Noctua consumes Escape while dismissing navigation mode, help,
/// suggestions and picker state, so bubble-only cancellation is opportunistic
/// rather than a product guarantee. Cancellation remains idempotent at the
/// adapter callback, and terminal shutdown is performed through the normal
/// clean Nocterm path.
final class FormCancellationScope extends StatefulComponent {
  const FormCancellationScope({
    super.key,
    required this.onCancel,
    required this.child,
    this.shutdown = shutdownApp,
    this.keyboardEvents = _defaultTerminalKeyboardEvents,
  });

  /// Domain cancellation callback. Implementations must make it idempotent.
  final void Function() onCancel;

  /// The form subtree protected by this scope.
  final Component child;

  /// Terminal shutdown seam, injectable for tests.
  final void Function() shutdown;

  /// Pre-routing keyboard events, when the active backend exposes them.
  ///
  /// This is a resolver rather than a fixed stream because the terminal
  /// binding exists only once Nocterm begins mounting the application.
  final Stream<KeyboardEvent>? Function() keyboardEvents;

  /// Requests cancellation through the same path as a cancellation key.
  ///
  /// This is primarily a composition/test seam; real interaction normally
  /// arrives through the raw keyboard monitor or [Focusable.onKeyEvent].
  void requestCancellation() {
    onCancel();
    shutdown();
  }

  bool _handleKeyEvent(KeyboardEvent event) {
    if (!isFormCancellationKey(event)) return false;
    requestCancellation();
    return true;
  }

  @override
  State<FormCancellationScope> createState() => _FormCancellationScopeState();
}

/// Whether [event] is one controlled-cancellation chord.
bool isFormCancellationKey(KeyboardEvent event) {
  return event.logicalKey == LogicalKey.escape ||
      (event.logicalKey == LogicalKey.keyC && event.isControlPressed);
}

final class _FormCancellationScopeState extends State<FormCancellationScope> {
  StreamSubscription<KeyboardEvent>? _keyboardSubscription;

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateComponent(covariant FormCancellationScope oldComponent) {
    super.didUpdateComponent(oldComponent);
    if (!identical(oldComponent.keyboardEvents, component.keyboardEvents)) {
      unawaited(_keyboardSubscription?.cancel());
      _keyboardSubscription = null;
      _subscribe();
    }
  }

  void _subscribe() {
    final stream = component.keyboardEvents();
    if (stream == null) return;
    _keyboardSubscription = stream.listen((event) {
      if (isFormCancellationKey(event) && mounted) {
        component.requestCancellation();
      }
    });
  }

  @override
  void dispose() {
    unawaited(_keyboardSubscription?.cancel());
    super.dispose();
  }

  @override
  Component build(BuildContext context) {
    return Focusable(
      focused: true,
      onKeyEvent: component._handleKeyEvent,
      child: component.child,
    );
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
    Stream<KeyboardEvent>? Function()? keyboardEvents,
  }) : _hasTerminal =
           hasTerminal ?? (() => stdin.hasTerminal && stdout.hasTerminal),
       _runApplication =
           runApplication ??
           ((component) => runApp(component, enableHotReload: false)),
       _shutdown = shutdown ?? shutdownApp,
       _keyboardEvents = keyboardEvents ?? _defaultTerminalKeyboardEvents;

  final bool Function() _hasTerminal;
  final Future<void> Function(Component component) _runApplication;
  final void Function() _shutdown;
  final Stream<KeyboardEvent>? Function() _keyboardEvents;

  /// Runs one paginated form and interprets its fixed submission.
  ///
  /// [buildForm] receives the adapter-owned success handler and must install
  /// it as the form's `onSuccess`. The handler captures an unmodifiable copy
  /// of Noctua's fixed label-keyed map, then shuts the TUI down so completion
  /// is adapter-controlled rather than inferred from a key press.
  Future<FormSessionResult<T>> runPaginatedForm<T>({
    required Component Function(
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
    var shutdownRequested = false;
    Map<String, Object?>? submission;

    void shutdownOnce() {
      if (shutdownRequested) return;
      shutdownRequested = true;
      _shutdown();
    }

    String? captureSuccess(Map<String, Object?> values) {
      if (!cancelled && !completed) {
        submission = Map<String, Object?>.unmodifiable(
          Map<String, Object?>.of(values),
        );
        completed = true;
        shutdownOnce();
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
      FormCancellationScope(
        onCancel: cancel,
        shutdown: shutdownOnce,
        keyboardEvents: _keyboardEvents,
        child: form,
      ),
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
