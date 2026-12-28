import 'dart:async';

import 'package:mamba/mamba.dart';

/// Command base recording parsed verbosity into an injected executor context.
abstract base class AppCommand extends Command with HookRunner {
  AppCommand({
    this.recordVerbosity,
    super.flags,
    super.options,
    super.mandatoryPositionals,
    super.discretionaryPositionals,
    super.variadic,
    super.aliases,
    super.longDescription,
    super.examples,
    super.exitStatuses,
    super.environmentVariables,
    super.files,
    super.seeAlso,
    super.additionalSections,
    super.pairedOptions,
    super.selectedOptions,
    super.accessors,
    super.conflicts,
  });

  /// Composition supplies a write callback over the retained MambaContext.
  /// The callback runs in preRun, before command behavior.
  final void Function(int verbosity)? recordVerbosity;

  MambaReadContext? _diagnosticsContext;

  MambaReadContext get context => _diagnosticsContext!;

  @override
  FutureOr<void> preRun(
    ValueOf valueOf,
    MambaReadContext context,
    ProcessedStandardInput? input,
  ) {
    _diagnosticsContext = context;
    recordVerbosity?.call(valueOf(MambaPreparedFlags.verbose));
  }
}
