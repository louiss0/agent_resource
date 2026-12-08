import 'package:agent_resource/src/diagnostics/app_diagnostics.dart';
import 'package:mamba/executor.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

import 'package:agent_resource/diagnostic_executor.dart';

final class _ProbeCommand extends AppCommand {
  _ProbeCommand(this.onRun, {super.recordVerbosity});

  final void Function(MambaReadContext context) onRun;

  @override
  String get name => 'probe';

  @override
  String get shortDescription => 'Probe executor context.';

  @override
  String run(ValueOf valueOf, List<String> args) {
    onRun(context);
    return 'contractual output';
  }
}

void main() {
  group('executor diagnostics', () {
    for (final verbosity in [0, 1, 2, 3]) {
      test('records verbosity $verbosity before command execution', () async {
        final context = MambaContext();
        var observed = -1;
        final executor = Executor(
          'probe',
          'Probe.',
          '1.0.0',
          [
            _ProbeCommand(
              (readContext) =>
                  observed = AppDiagnostics.verbosityFrom(readContext),
              recordVerbosity: (count) => context.set(
                AppDiagnostics.diagnosticsVerbosityKey,
                MambaContextInt(count),
              ),
            ),
          ],
          flags: const [MambaPreparedFlags.verbose],
          context: context,
        );

        final result = await executor.fake().execute([
          for (var index = 0; index < verbosity; index++) '-V',
          'probe',
        ]);

        expect(
          result,
          isA<MambaSuccessResult>()
              .having((value) => value.exitCode, 'exit code', 0)
              .having((value) => value.output, 'output', 'contractual output'),
        );
        expect(observed, verbosity);
      });
    }
  });
}
