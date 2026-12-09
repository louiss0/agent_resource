import 'dart:io';

import 'package:logsmith/logsmith.dart';
import 'package:mamba/mamba.dart';

/// Application-owned diagnostic logger with a count-based verbosity gate.
///
/// Records are discarded at verbosity zero. `-V` enables operational records,
/// `-VV` enables external-effect debug records, and `-VVV` enables trace
/// transaction/store evidence. This is a side channel: callers still return
/// their contractual command output and throw their normal domain failures.
final class AppDiagnostics extends Logger {
  AppDiagnostics.silent({super.name})
    : _configuredVerbosity = 0,
      _executorContext = null,
      _callback = null,
      _terminal = false,
      _delegate = null;

  /// Creates a logger delivering eligible records to [onRecord].
  AppDiagnostics.capturing(
    void Function(Record record) onRecord, {
    int verbosity = 0,
    super.name,
  }) : _configuredVerbosity = verbosity,
       _executorContext = null,
       _callback = onRecord,
       _terminal = false,
       _delegate = null;

  /// Creates a single-line terminal logger. Every level goes to stderr.
  AppDiagnostics.terminal({int verbosity = 0, super.name})
    : _configuredVerbosity = verbosity,
      _executorContext = null,
      _callback = null,
      _terminal = true,
      _delegate = null;

  /// Creates a terminal logger gated by the retained executor context.
  AppDiagnostics.executor(this._executorContext, {super.name})
    : _configuredVerbosity = 0,
      _callback = null,
      _terminal = true,
      _delegate = null;

  AppDiagnostics._(
    this._configuredVerbosity,
    this._executorContext,
    this._callback,
    this._terminal, {
    required super.name,
    required this._delegate,
  });

  final int _configuredVerbosity;
  final MambaContext? _executorContext;
  final void Function(Record record)? _callback;
  final bool _terminal;
  final Logger? _delegate;

  Logger get _activeDelegate => _delegate ?? _createDelegate();

  /// The shared no-op logger for code without an injected diagnostic session.
  static final sharedSilent = AppDiagnostics.silent();

  /// The retained executor-context slot for the parsed verbose count.
  static final diagnosticsVerbosityKey = MambaContextKey<int>();

  /// Reads verbosity recorded by the executor's persistent pre-run hook.
  static int verbosityFrom(MambaReadContext context) =>
      context.get(diagnosticsVerbosityKey) ?? 0;

  int get _verbosity =>
      _executorContext?.get(diagnosticsVerbosityKey) ?? _configuredVerbosity;

  bool _enabled(Level level) => switch (level) {
    Level.trace => _verbosity >= 3,
    Level.debug => _verbosity >= 2,
    _ => _verbosity >= 1,
  };

  Logger _createDelegate() {
    if (_terminal) {
      return TerminalLogger.singleLine(
        name: name,
        stderrThreshold: Level.trace,
      );
    }
    final callback = _callback;
    return callback == null
        ? SilentLogger(name: name)
        : CallbackLogger(callback);
  }

  @override
  void log(
    Level level,
    String message, {
    Map<String, Object?> attrs = const {},
    Object? error,
    StackTrace? stackTrace,
  }) {
    if (!_enabled(level)) return;
    _activeDelegate.log(
      level,
      message,
      attrs: attrs,
      error: error,
      stackTrace: stackTrace,
    );
  }

  /// Emits an operational failure without serializing an arbitrary exception.
  void failure(String message, {Map<String, Object?> attrs = const {}}) =>
      error(message, attrs: attrs);

  @override
  AppDiagnostics withAttrs(Map<String, Object?> attrs) => AppDiagnostics._(
    _configuredVerbosity,
    _executorContext,
    _callback,
    _terminal,
    name: name,
    delegate: _activeDelegate.withAttrs(attrs),
  );
}

/// Writes a single-line diagnostic directly to stderr.
///
/// This narrow escape hatch is useful while migrating subsystems to injected
/// loggers. Prefer [AppDiagnostics] at new seams.
void writeDiagnosticLine(String message) {
  final escaped = message
      .replaceAll(r'\', r'\\')
      .replaceAll('\r', r'\r')
      .replaceAll('\n', r'\n');
  stderr.writeln(escaped);
}
