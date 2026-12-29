import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'lifecycle.dart' show LifecycleOutputFormat;
import 'src/manual_docs.dart';
import 'src/authoring/instruction_draft.dart';
import 'src/services/instruction_draft_service.dart';
import 'src/services/lifecycle_state_service.dart';

enum AuthoringDraftAction { list, inspect, resume, discard }

/// Draft recovery never publishes or reuses an earlier publication approval.
final class AuthoringDraftActionCommand extends Command {
  AuthoringDraftActionCommand(
    this._drafts,
    this._action, {
    fslib.FileSystem? fileSystem,
  }) : _fileSystem = fileSystem ?? const local.LocalFileSystem(),
       super(
         mandatoryPositionals: [if (_action != AuthoringDraftAction.list) _id],
         options: [_scope, _format, _cwd, _projectRoot, _home, _stateDir],
         flags: [
           if (_action == AuthoringDraftAction.discard) ...[
             _apply,
             _yes,
             _dryRun,
           ],
         ],
         conflicts: {
           if (_action == AuthoringDraftAction.discard)
             'apply': const ['dry-run'],
         },
         longDescription:
             'Find, inspect, resume, or discard retained instruction drafts. '
             'Resuming a draft rebuilds a fresh plan against the current state '
             'rather than reusing old decisions. Drafts are protected editing '
             'copies, not published resources, and discarding one never '
             'touches your original files.',
         examples: [
           DocumentationExample(
             literal: switch (_action) {
               AuthoringDraftAction.list =>
                 'agent_resource authoring draft list',
               AuthoringDraftAction.inspect =>
                 'agent_resource authoring draft inspect <draft-id>',
               AuthoringDraftAction.resume =>
                 'agent_resource authoring draft resume <draft-id>',
               AuthoringDraftAction.discard =>
                 'agent_resource authoring draft discard <draft-id> --dry-run',
             },
             description: 'Run or preview this retained-draft action.',
           ),
         ],
         exitStatuses: [
           ManualDocs.status1Usage(),
           ManualDocs.status2Invalid(),
           ManualDocs.status4Refused(),
           ManualDocs.status6Recovery(),
           if (_action == AuthoringDraftAction.resume)
             ManualDocs.status7Cancelled(),
         ],
         environmentVariables: ManualDocs.stateDiscoveryEnvs,
         seeAlso: [
           ManualDocs.commandRef(['authoring', 'draft']),
           ManualDocs.commandRef(['authoring']),
           ManualDocs.stateRef,
           ManualDocs.exitStatusesRef,
         ],
         additionalSections: [
           if (_action == AuthoringDraftAction.list ||
               _action == AuthoringDraftAction.inspect)
             ManualDocs.outputContract(
               'Text mode prints draft metadata without instruction text. JSON '
               'mode (`--format json`) emits a stable envelope ordered by '
               'draft identifier; when no drafts exist, the list is an empty '
               'array.',
             )
           else
             ManualDocs.reviewAndSafety(
               'Never publishes or reuses earlier publication approvals. '
               'Discarding requires `--apply --yes` and verifies draft '
               'ownership before removal.',
             ),
           if (_action == AuthoringDraftAction.resume)
             ManualDocs.interaction(
               'Resuming rebuilds a fresh plan against current state and '
               'prompts for review before any publication. Cancelling exits '
               'with status 7.',
             ),
           ManualDocs.stateAndRecovery(
             'Reads and updates retained instruction draft records under the '
             'selected state root. Corrupted drafts fail with status 6.',
           ),
         ],
       );

  final InstructionDraftService _drafts;
  final AuthoringDraftAction _action;
  final fslib.FileSystem _fileSystem;

  static final _id = NormalPositional('draft-id');
  static final _scope = ChoiceOption.withDefault(
    'scope',
    choices: const [LifecycleScope.project, LifecycleScope.user],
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
  static const _apply = BooleanFlag('apply');
  static const _yes = BooleanFlag('yes');
  static const _dryRun = BooleanFlag('dry-run');

  @override
  String get name => _action.name;

  @override
  String get shortDescription => switch (_action) {
    AuthoringDraftAction.list =>
      'Find retained drafts without instruction text.',
    AuthoringDraftAction.inspect => 'Inspect retained draft metadata.',
    AuthoringDraftAction.resume =>
      'Build a fresh read-only plan from a retained draft.',
    AuthoringDraftAction.discard =>
      'Review or explicitly discard one verified owned draft.',
  };

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final discarding = _action == AuthoringDraftAction.discard;
    final apply = discarding && valueOf(_apply);
    if (apply && !valueOf(_yes)) {
      throw MambaException(
        'Draft discard requires --apply --yes.',
        exitCode: 4,
      );
    }
    final options = LifecycleOptions(
      processWorkingDirectory: _fileSystem.currentDirectory.path,
      environment: Platform.environment,
      cwd: valueOf(_cwd),
      projectRoot: valueOf(_projectRoot),
      home: valueOf(_home),
      stateDir: valueOf(_stateDir),
      scope: valueOf(_scope),
      dryRun: !apply,
      approved: apply,
    );
    final Map<String, Object?> data;
    switch (_action) {
      case AuthoringDraftAction.list:
        final entries = await _drafts.list(options);
        data = {
          'drafts': [for (final entry in entries) _summary(entry)],
          'count': entries.length,
        };
      case AuthoringDraftAction.inspect:
        data = _metadata(await _drafts.inspect(options, valueOf(_id)));
      case AuthoringDraftAction.resume:
        final resumed = await _drafts.resume(options, valueOf(_id));
        data = {
          ..._metadata(resumed.draft),
          'plan': {
            'operation': resumed.plan.operation.name,
            'kind': resumed.plan.kind.name,
            'profile': resumed.plan.profile.name,
            'ownership': resumed.plan.ownership.name,
            'output': resumed.plan.output,
            'candidate': {
              'sha256': sha256
                  .convert(utf8.encode(resumed.plan.candidate ?? ''))
                  .toString(),
              'byteLength': utf8.encode(resumed.plan.candidate ?? '').length,
            },
            'body': {
              'sha256': resumed.body.sha256,
              'byteLength': resumed.body.byteLength,
              'edited': resumed.body.edited,
            },
          },
          'planId': resumed.plan.planId,
          'ready': resumed.plan.ready,
          'diagnostics': resumed.plan.diagnostics,
          'publicationApprovalRequired': true,
          'published': false,
        };
      case AuthoringDraftAction.discard:
        if (!apply) {
          data = {
            ..._metadata(await _drafts.inspect(options, valueOf(_id))),
            'applyRequired': true,
            'cleaned': false,
          };
        } else {
          final result = await _drafts.discard(options, valueOf(_id));
          if (!result.cleaned) {
            throw MambaException(
              'Draft retained: ${result.draftId}. ${result.reason ?? 'Cleanup failed.'}',
              exitCode: 6,
            );
          }
          data = {'draftId': result.draftId, 'cleaned': true};
        }
    }
    final result = LifecycleResult(
      command: 'authoring draft ${_action.name}',
      outcome: discarding && apply ? 'discarded' : 'reviewed',
      data: data,
    );
    return valueOf(_format) == LifecycleOutputFormat.json
        ? jsonEncode(result.envelope())
        : result.renderText();
  }

  Map<String, Object?> _metadata(InstructionDraft draft) => {
    'draftId': draft.draftId,
    'path': draft.path,
    'operation': draft.intent.operation.name,
    'kind': draft.intent.kind.name,
    'profile': draft.intent.profile.name,
    'scope': draft.intent.scope.name,
    'bodyOrigin': draft.bodyOrigin.name,
    'bodyByteLength': draft.bodyByteLength,
    'bodySha256': draft.bodySha256,
    'hasWorkingCopy': draft.hasWorkingCopy,
    'createdAt': draft.createdAt,
    'retained': true,
  };

  Map<String, Object?> _summary(InstructionDraftSummary draft) => {
    'draftId': draft.draftId,
    'operation': draft.operation,
    'kind': draft.kind,
    'profile': draft.profile,
    'scope': draft.scope,
    'bodyOrigin': draft.bodyOrigin?.name,
    'bodyByteLength': draft.bodyByteLength,
    'bodySha256': draft.bodySha256,
    'resolved': draft.resolved,
    'hasWorkingCopy': draft.hasWorkingCopy,
    if (draft.reason != null) 'reason': draft.reason,
  };
}
