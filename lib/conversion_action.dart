import 'dart:convert';
import 'dart:io';

import 'package:mamba/mamba.dart';

import 'lifecycle.dart' show LifecycleOutputFormat;
import 'src/manual_docs.dart';
import 'src/services/conversion_coordinator_service.dart';
import 'src/services/conversion_restore_service.dart';
import 'src/services/lifecycle_state_service.dart';

enum ConversionAction { list, inspect, recover, restore, cleanup }

/// Recovery never accepts a caller-selected rollback/complete override.
final class ConversionActionCommand extends Command {
  ConversionActionCommand(this._coordinator, this._action, {this._restore})
    : super(
        mandatoryPositionals: [if (_action != ConversionAction.list) _id],
        options: [
          _scope,
          _format,
          _cwd,
          _projectRoot,
          _home,
          _stateDir,
          if (_action == ConversionAction.recover ||
              _action == ConversionAction.restore ||
              _action == ConversionAction.cleanup)
            _plan,
        ],
        flags: [
          if (_action == ConversionAction.recover ||
              _action == ConversionAction.restore ||
              _action == ConversionAction.cleanup) ...[
            _apply,
            _yes,
            _dryRun,
          ],
          if (_action == ConversionAction.restore) _cleanup,
        ],
        conflicts: {
          if (_action == ConversionAction.recover ||
              _action == ConversionAction.restore ||
              _action == ConversionAction.cleanup)
            'apply': const ['dry-run'],
        },
        longDescription:
            'Inspect the recorded evidence of one conversion, restore the '
            'original source, or clean up retained copies after a finished '
            'conversion. Nothing is written until you apply a freshly '
            'reviewed plan. Use it to audit a conversion or to undo one you '
            'no longer want.',
        examples: [
          DocumentationExample(
            literal: switch (_action) {
              ConversionAction.list =>
                'agent_resource prompt conversion list',
              ConversionAction.inspect =>
                'agent_resource prompt conversion inspect <transaction-id>',
              ConversionAction.recover =>
                'agent_resource prompt conversion recover <transaction-id> '
                    '--dry-run',
              ConversionAction.restore =>
                'agent_resource prompt conversion restore <transaction-id> '
                    '--dry-run',
              ConversionAction.cleanup =>
                'agent_resource prompt conversion cleanup <transaction-id> '
                    '--dry-run',
            },
            description: 'Run or preview this conversion evidence action.',
          ),
        ],
        exitStatuses: [
          ManualDocs.status1Usage(),
          ManualDocs.status2Invalid(),
          ManualDocs.status4Refused(),
          if (_action != ConversionAction.list &&
              _action != ConversionAction.inspect)
            ManualDocs.status5Restored(),
          ManualDocs.status6Recovery(),
        ],
        environmentVariables: ManualDocs.stateDiscoveryEnvs,
        seeAlso: [
          ManualDocs.commandRef(['prompt', 'conversion']),
          ManualDocs.lifecycleRef,
          ManualDocs.stateRef,
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          if (_action == ConversionAction.list ||
              _action == ConversionAction.inspect)
            ManualDocs.outputContract(
              'Text mode prints conversion evidence summaries. JSON mode '
              '(`--format json`) emits a stable envelope ordered by '
              'transaction identifier; when no transactions exist, the list '
              'is an empty array.',
            )
          else
            ManualDocs.reviewAndSafety(
              'Defaults to read-only planning unless `--apply`, `--yes`, and '
              'a matching fresh `--plan-id` are supplied. Does not accept a '
              'caller-selected rollback/complete direction override.',
            ),
          ManualDocs.stateAndRecovery(
            'Reads and updates conversion evidence scoped to the selected '
            'user or project state root. Corrupted or interrupted evidence '
            'exits with status 6 and requires explicit recovery.',
          ),
        ],
      );

  final ConversionCoordinator _coordinator;
  final ConversionRestoreService? _restore;
  final ConversionAction _action;

  /// The inverse restore service of the restore action.
  ConversionRestoreService _restoreService() {
    final restore = _restore;
    if (restore == null) {
      throw MambaException(
        'The completed conversion restore is not available.',
        exitCode: 4,
      );
    }
    return restore;
  }

  static final _id = NormalPositional('transaction-id');
  static final _scope = ChoiceOption.withDefault(
    'scope',
    choices: LifecycleScope.values,
    defaultValue: LifecycleScope.project,
  );
  static final _format = ChoiceOption.withDefault(
    'format',
    choices: LifecycleOutputFormat.values,
    defaultValue: LifecycleOutputFormat.text,
  );
  static final _cwd = FolderPathOption('project-dir');
  static final _projectRoot = FolderPathOption('project-root');
  static final _home = FolderPathOption('home');
  static final _stateDir = FolderPathOption('state-dir');
  static final _plan = StringOption(
    'plan-id',
    description: 'Exact fresh recovery/cleanup plan identity.',
  );
  static const _apply = BooleanFlag('apply');
  static const _yes = BooleanFlag('yes');
  static const _dryRun = BooleanFlag('dry-run');
  static const _cleanup = BooleanFlag(
    'cleanup',
    description:
        'Clean the retained private copies of a terminal inverse restore '
        'instead of restoring the conversion.',
  );

  @override
  String get name => _action.name;

  @override
  String get shortDescription => switch (_action) {
    ConversionAction.list =>
      'List retained transactions, including unresolved evidence.',
    ConversionAction.inspect =>
      'Inspect current evidence and decision-bound recovery.',
    ConversionAction.recover =>
      'Review or apply interruption recovery, not inverse restore.',
    ConversionAction.restore =>
      'Review or apply the inverse restore of a completed conversion.',
    ConversionAction.cleanup =>
      'Review or delete verified terminal private payloads.',
  };

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final mutator =
        _action == ConversionAction.recover ||
        _action == ConversionAction.restore ||
        _action == ConversionAction.cleanup;
    final apply = mutator && valueOf(_apply);
    final options = LifecycleOptions(
      processWorkingDirectory: _coordinator.state.io.fs.currentDirectory.path,
      environment: Map<String, String>.unmodifiable(Platform.environment),
      scope: valueOf(_scope),
      cwd: valueOf(_cwd),
      projectRoot: valueOf(_projectRoot),
      home: valueOf(_home),
      stateDir: valueOf(_stateDir),
      approved: mutator && valueOf(_yes),
      dryRun: !apply,
    );
    final result = switch (_action) {
      ConversionAction.list => await _coordinator.inventory(options),
      ConversionAction.inspect => await _coordinator.inspectRecovery(
        options,
        valueOf(_id),
      ),
      ConversionAction.recover => await _coordinator.recoverReviewed(
        options,
        valueOf(_id),
        planId: valueOf(_plan),
      ),
      ConversionAction.restore =>
        valueOf(_cleanup)
            ? await _restoreService().cleanupReviewed(
                options,
                valueOf(_id),
                planId: valueOf(_plan),
              )
            : await _restoreService().restoreReviewed(
                options,
                valueOf(_id),
                planId: valueOf(_plan),
              ),
      ConversionAction.cleanup => await _coordinator.cleanupReviewed(
        options,
        valueOf(_id),
        planId: valueOf(_plan),
      ),
    };
    return valueOf(_format) == LifecycleOutputFormat.json
        ? jsonEncode(result.envelope())
        : result.renderText();
  }
}
