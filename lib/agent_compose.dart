import 'dart:async';
import 'dart:io';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'authoring_command_support.dart';
import 'src/manual_docs.dart';
import 'lifecycle.dart' show LifecycleOutputFormat;
import 'src/services/agent_authoring_service.dart';
import 'src/services/lifecycle_state_service.dart';

final class AgentComposeCommand extends Command {
  AgentComposeCommand({
    AgentAuthoringService? service,
    this._confirmation = defaultAuthoringConfirmation,
  }) : _fileSystem = service?.fileSystem ?? const local.LocalFileSystem(),
       _service = service ?? AgentAuthoringService(),
       super(
         discretionaryPositionals: [_requestFile],
         options: [
           _request,
           _scope,
           _format,
           _cwd,
           _projectRoot,
           _home,
           _claudeConfigDir,
           _codexHome,
           _piAgentDir,
           _geminiDir,
           _stateDir,
           _planId,
           authoringHarnessOption,
         ],
         flags: const [_apply, _dryRun, _yes, _interactive, _showInstructions],
         examples: const [
           DocumentationExample(
             literal: 'agent_resource agent compose --request ./request.json --dry-run',
             description:
                 'Preview composing a native agent from a request file.',
           ),
         ],
         exitStatuses: [
           ManualDocs.status1Usage(),
           ManualDocs.status2Invalid(),
           ManualDocs.status4Refused(),
           ManualDocs.status5Restored(),
           ManualDocs.status6Recovery(),
           ManualDocs.status7Cancelled(),
         ],
         environmentVariables: [
           ...ManualDocs.stateDiscoveryEnvs,
           ...ManualDocs.harnessRootEnvs,
         ],
         seeAlso: [
           ManualDocs.commandRef(['agent']),
           ManualDocs.lifecycleRef,
           ManualDocs.exitStatusesRef,
         ],
         additionalSections: [
           ManualDocs.reviewAndSafety(
             'Defaults to planning/preview unless `--apply`, `--yes` (or '
             'interactive confirmation), and a matching `--plan-id` are '
             'supplied.',
           ),
           ManualDocs.interaction(
             'Interactive sessions confirm the reviewed plan before writing. '
             'Declining or cancelling exits with status 7.',
           ),
         ],
         conflicts: const {
           'apply': ['dry-run'],
         },
         longDescription:
             'Assemble a new native agent from explicit declarations, an '
             'optional compatible base, and ordered instruction parts. You '
             'review the composed plan first; nothing is written until you '
             'apply it. Use it when building an agent out of reusable pieces '
             'rather than cloning a single source.',
       );

  final AgentAuthoringService _service;
  final fslib.FileSystem _fileSystem;
  final AuthoringConfirmation _confirmation;

  static final _requestFile = FilePathPositional.optional(
    'operation-request',
    suffixes: const ['.json'],
    description: 'Version-1 compose operation request.',
  );
  static final _request = FilePathOption(
    'request',
    suffixes: const ['.json'],
    description: 'Compatibility alias for the operation request positional.',
  );
  static final _scope = ChoiceOption.withDefault(
    'scope',
    choices: const [LifecycleScope.project, LifecycleScope.user],
    defaultValue: LifecycleScope.project,
    description: 'Installation scope for the composed target.',
  );
  static final _format = ChoiceOption.withDefault(
    'format',
    choices: LifecycleOutputFormat.values,
    defaultValue: LifecycleOutputFormat.text,
    description: 'Success output format.',
  );
  static final _cwd = FolderPathOption('operation-dir');
  static final _projectRoot = FolderPathOption('project-root');
  static final _home = FolderPathOption('home');
  static final _claudeConfigDir = FolderPathOption('claude-config-dir');
  static final _codexHome = FolderPathOption('codex-home');
  static final _piAgentDir = FolderPathOption('pi-agent-dir');
  static final _geminiDir = FolderPathOption('gemini-dir');
  static final _stateDir = FolderPathOption('state-dir');
  static final _planId = StringOption(
    'plan-id',
    description: 'Exact reviewed plan identity required for apply.',
  );
  static const _apply = BooleanFlag(
    'apply',
    description: 'Publish the reviewed plan instead of only planning.',
  );
  static const _dryRun = BooleanFlag(
    'dry-run',
    description: 'Force read-only planning with no management artifacts.',
  );
  static const _yes = BooleanFlag(
    'yes',
    description: 'Approve the exact reviewed publication.',
  );
  static const _interactive = BooleanFlag(
    'interactive',
    description: 'Explicitly review and confirm a fresh plan.',
  );
  static const _showInstructions = BooleanFlag(
    'show-instructions',
    description: 'Include private instruction text deliberately.',
  );

  @override
  String get name => 'compose';

  @override
  String get shortDescription => 'Plan or publish a native Agent composition.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final format = valueOf(_format);
    final interactive = valueOf(_interactive);
    validateAuthoringMode(interactive: interactive, format: format);
    final requestFile = selectOperationRequest(
      valueOf(_requestFile),
      valueOf(_request),
    );
    var options = LifecycleOptions(
      processWorkingDirectory: _fileSystem.currentDirectory.path,
      environment: Map<String, String>.unmodifiable(Platform.environment),
      scope: valueOf(_scope),
      cwd: valueOf(_cwd),
      projectRoot: valueOf(_projectRoot),
      home: valueOf(_home),
      claudeConfigDir: valueOf(_claudeConfigDir),
      codexHome: valueOf(_codexHome),
      piAgentDir: valueOf(_piAgentDir),
      geminiDir: valueOf(_geminiDir),
      stateDir: valueOf(_stateDir),
      dryRun: valueOf(_dryRun),
      approved: valueOf(_yes),
    );
    final request = parseAuthoringRequest(
      requestFile,
      options.cwd ?? options.processWorkingDirectory,
      fileSystem: _fileSystem,
      harnessOverride: authoringHarnessOverride(valueOf),
    );
    if (request.operation != AuthoringOperation.compose) {
      throw MambaException('The request operation must be compose.');
    }
    final apply = valueOf(_apply);
    var planId = valueOf(_planId);
    if (interactive && apply && !options.approved) {
      final planned = await _service.plan(
        request,
        options,
        showInstructions: valueOf(_showInstructions),
      );
      if (!await _confirmation(
        'Apply agent compose plan ${planned.result.data['planId']}?',
      )) {
        throw MambaException(
          'Operation cancelled; live state is unchanged.',
          exitCode: 7,
        );
      }
      final freshPlanId = planned.result.data['planId']! as String;
      if (planId != null && planId != freshPlanId) {
        throw MambaException('The supplied plan ID is stale.', exitCode: 4);
      }
      planId = freshPlanId;
      options = options.copyWith(approved: true);
    }
    final result = await _service.run(
      request,
      options,
      apply: apply,
      planId: planId,
      showInstructions: valueOf(_showInstructions),
    );
    return renderAuthoringResult(result, format);
  }
}
