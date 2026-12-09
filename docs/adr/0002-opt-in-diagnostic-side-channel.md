# Separate opt-in diagnostics from command output

## Context

Agent Resource needs operational diagnostics for acquisition and lifecycle
operations without changing the stdout contract or making ordinary invocations
noisy. Logging must remain injectable so services never depend on terminal UI.

## Decision

- Logsmith owns structured records and terminal rendering. Agent Resource wraps
  it in `AppDiagnostics`, which applies the verbosity gate and exposes a small
  application API including `failure` for value-free failure summaries.
- Diagnostics are silent by default. The root executor registers Mamba's count
  flag: `-V` enables operational records, `-VV` enables external-effect debug
  records, and `-VVV` enables transaction/store trace evidence.
- The parsed count is recorded under `AppDiagnostics.diagnosticsVerbosityKey`
  before command behavior through an injected sink over the retained
  `MambaContext`. Production composition owns that context; there is no global
  mutable logger. `AppDiagnostics.executor` reads the retained count.
- Terminal diagnostics use single-line records and route every level to stderr.
  Command return values and exceptions remain the contractual stdout/failure
  surface. Tests can inject `AppDiagnostics.capturing` without capturing process
  streams.
- Services access an injected logger through `LifecycleContext.log`, defaulting
  to a shared silent logger. `AcquisitionService` accepts an optional logger and
  emits started, completed, and failed envelopes with operation, source kind,
  duration, byte observations, and application-owned failure categories.
- Trelis owns question/answer interaction and terminal restoration. The
  composition root retains one `RailTheme` session and injects it through
  prompt adapters; services receive callbacks and never import UI packages.
  Accepted answers preserve existing values, while cancellation, interruption,
  input end, and unavailability collapse to the established nullable or false
  result. Prompt diagnostics record only kind and outcome category. Live
  progress is suppressed in verbose mode so diagnostic records remain the
  progress channel, and non-terminal runs emit no cursor-control output.
- Event messages are human-readable. Stable dot-separated `event` attributes
  identify events; metadata keys use snake_case. Secrets, credentials, bodies,
  environment values, full argv, and response bodies are never logged.

## Consequences

Subsystem instrumentation can use the same logger and executor context without
another wide constructor migration. Services remain independent of UI
components. Logging callbacks must remain inexpensive and value-free. A future
Trelis migration can share this diagnostic side channel while keeping prompt
answers out of logs.
