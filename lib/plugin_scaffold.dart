import 'dart:convert';

import 'package:mamba/mamba.dart';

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
final class PluginScaffoldCommand extends Command {
  PluginScaffoldCommand(this._service, {this._hasTerminal})
    : super(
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
        longDescription: '''
Interactively scaffold one plugin package for a single target.

The flow asks the required questions first — target, manifest name (checked
against the selected target's name rule), parent directory (defaulting to
the working directory) and the component decision — then collects the
selected content. The component decision offers fresh authoring, imports
from local sources, or both: a local import admits an explicit Skill
directory, a Pack directory, or a named native MCP file with a declared
profile, inventories it without selecting, and maps only the components
the operator selects — each field through its documented mapping decision,
with credentials and unsafe values refused rather than asked about. Remote
imports are admitted only after explicit acquisition authorization: the
operator chooses a qualified provider profile and an explicit repository
or artifact selector, supplies or confirms the expected artifact digest
before any payload download, and the acquired content lands in a private
expiring snapshot before it flows through the same inventory and mapping
pipeline. Harness-exclusive manifest fields, component types beyond Skills
and MCP, and hooks remain deferred capabilities: they are explained in the
plan report, never offered.

Planning is the default and writes nothing: no destination, staging,
management state, plan store, backup or log. Every non-dry-run invocation
reviews the plan — a value-free summary of the destination, target, plan
identity, file observations, components, import accounts and remote
snapshots — and offers publication confirmation; declining keeps the
plan. --dry-run prints the plan without review. --show-content includes
the exact proposed bytes with credential-bearing values redacted.

--apply publishes a reviewed plan and requires --plan-id; either flag alone
is a usage error. The apply invocation replans through the same guided
flow — remote sources bind only the reviewed private snapshots, never a
re-fetch — compares the supplied identity with the recomputed plan (a
stale token is refused with the current identity, never repaired), and
rechecks every reviewed snapshot offline before placement. Publication
stages the exact reviewed bytes beside the destination, revalidates them
against the target shape, refuses an occupied or unsafe destination
without replacing or merging, and moves the complete directory through a
verified no-replace primitive; when that guarantee cannot be established
the invocation refuses. A verified placement writes the authoring receipt
and cleans the consumed snapshots; an uncertain placement is reported as
a recovery-required failure, never a success; every pre-placement failure
leaves the filesystem as found. --yes skips only the final publication
confirmation. JSON output conflicts with the interactive flow.''',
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
    final rendered = switch (format) {
      LifecycleOutputFormat.json => jsonEncode(<String, Object?>{
        ...result.envelope(),
        'data': <String, Object?>{
          ...result.data,
          if (outcome.displayContent != null) 'content': outcome.displayContent,
        },
      }),
      LifecycleOutputFormat.text => _renderText(result, outcome),
    };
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
