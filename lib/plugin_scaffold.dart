import 'package:mamba/mamba.dart';

import 'diagnostic_executor.dart';
import 'lifecycle.dart' show LifecycleOutputFormat;
import 'src/lifecycle/lifecycle_models.dart';
import 'src/plugin/plugin_target.dart';
import 'src/services/plugin_scaffold_service.dart';

final _targetOption = ChoiceOption<PluginTarget>(
  'target',
  choices: PluginTarget.values,
  description: 'The package envelope to scaffold.',
);
final _nameOption = StringOption(
  'name',
  description: 'The manifest name; validated against the target rule.',
);
final _parentOption = StringOption(
  'parent',
  description: 'The parent directory; defaults to the working directory.',
);
final _planIdOption = StringOption(
  'plan-id',
  description: 'The reviewed plan identity; required with --apply.',
);
final _formatOption = ChoiceOption.withDefault(
  'format',
  choices: LifecycleOutputFormat.values,
  defaultValue: LifecycleOutputFormat.text,
);

const _dryRunFlag = BooleanFlag(
  'dry-run',
  description: 'Print the plan without review.',
);
const _applyFlag = BooleanFlag(
  'apply',
  description: 'Publish the reviewed plan (requires --plan-id).',
);
const _yesFlag = BooleanFlag(
  'yes',
  description: 'Skip the final publication confirmation.',
);
const _showContentFlag = BooleanFlag(
  'show-content',
  description: 'Include the exact proposed file bytes.',
);

/// The interactive `plugin scaffold` command.
///
/// Scaffold is always interactive: there is no request file, no
/// noninteractive content input and no unattended mode. `--target`, `--name`
/// and `--parent` are pre-answers that skip their questions; every other
/// content decision is an answered prompt. Planning is read-only and is the
/// default; `--dry-run` prints the plan without review.
final class PluginScaffoldCommand extends AppCommand {
  PluginScaffoldCommand(
    this._service, {
    this._hasTerminal,
    super.recordVerbosity,
  }) : super(
         options: [
           _targetOption,
           _nameOption,
           _parentOption,
           _planIdOption,
           _formatOption,
         ],
         flags: [_dryRunFlag, _applyFlag, _yesFlag, _showContentFlag],
         conflicts: const <String, List<String>>{
           'apply': <String>['dry-run'],
         },
         longDescription: '''Author one portable plugin package interactively.

The flow asks for the target, the manifest name, the destination, and the component decision, then collects the content you select: fresh authoring, imports from local skills, packs, or MCP files, or remote sources you explicitly authorize.
Credentials and unsafe values are refused rather than carried into the package.

Planning writes nothing: you review the complete plan, then publish it with --apply.
''',
       );

  final PluginScaffoldService _service;
  final bool Function()? _hasTerminal;

  @override
  String get name => 'scaffold';

  @override
  String get shortDescription =>
      'Interactively scaffold a plugin package for one target.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final format = valueOf(_formatOption);
    if (format == LifecycleOutputFormat.json) {
      throw MambaException(
        'JSON output and interactivity conflict for plugin scaffold; '
        '--format json is not supported.',
        exitCode: 4,
      );
    }
    final apply = valueOf(_applyFlag);
    final planId = valueOf(_planIdOption);
    if (apply != (planId != null)) {
      throw MambaException(
        '--apply and --plan-id must be supplied together.',
        exitCode: 4,
      );
    }
    final terminal = _hasTerminal?.call() ?? _service.hasTerminal;
    if (!terminal) {
      throw MambaException(
        'plugin scaffold requires a usable terminal; there is no '
        'noninteractive content mode.',
        exitCode: 4,
      );
    }
    final outcome = await _service.scaffold(
      PluginScaffoldRequest(
        target: valueOf(_targetOption),
        name: valueOf(_nameOption),
        parent: valueOf(_parentOption),
        dryRun: valueOf(_dryRunFlag),
        showContent: valueOf(_showContentFlag),
        apply: apply,
        planId: planId,
        yes: valueOf(_yesFlag),
      ),
    );
    final result = LifecycleResult(
      command: outcome.command,
      outcome: outcome.outcome,
      data: outcome.data,
      diagnostics: outcome.diagnostics,
    );
    // --format json is refused above: JSON output conflicts with the
    // interactive flow, so only the text rendering remains.
    final rendered = _renderText(result, outcome);
    if (outcome.outcome == 'recovery-required') {
      // An uncertain placement is a recovery-required report, never a
      // success: the rendered report travels on stderr with status 1.
      throw MambaException(rendered, exitCode: 1);
    }
    return rendered;
  }

  String _renderText(LifecycleResult result, PluginScaffoldOutcome outcome) {
    final buffer = StringBuffer(result.renderText());
    final content = outcome.displayContent;
    if (content != null) {
      buffer.writeln('Proposed content:');
      for (final MapEntry(:key, :value) in content.entries) {
        buffer.writeln('$key:');
        buffer.writeln(value);
      }
    }
    return buffer.toString();
  }
}
