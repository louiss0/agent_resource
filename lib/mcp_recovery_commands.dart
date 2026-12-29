import 'dart:io' show Platform;

import 'package:mamba/mamba.dart';

import 'src/mcp/mcp_envelope.dart';
import 'src/mcp/mcp_recovery_evidence.dart';
import 'src/mcp/mcp_types.dart';
import 'src/manual_docs.dart';
import 'src/services/mcp_recovery_service.dart';

/// The typed inputs shared by the MCP backup and recovery commands. A fresh
/// bundle is created per command so every handle is registered exactly once.
final class McpRecoveryInputs {
  final _name = StringOption('name', regex: RegExp(r'.+'));
  final _harness = ChoiceOption('harness', choices: McpHarness.values);
  final _scope = ChoiceOption('scope', choices: McpScope.values);
  final _backupId = StringOption('backup-id', regex: RegExp(r'.+'));
  final _transactionId = StringOption('transaction-id', regex: RegExp(r'.+'));
  final _action = ChoiceOption('action', choices: McpRecoveryAction.values);
  final _planId = StringOption('plan-id', regex: RegExp(r'.+'));
  final _format = ChoiceOption.withDefault(
    'format',
    choices: McpOutputFormat.values,
    defaultValue: McpOutputFormat.text,
  );
  final _cwd = FolderPathOption('project-dir');
  final _projectRoot = FolderPathOption('project-root');
  final _home = FolderPathOption('home');
  final _claudeConfigDir = FolderPathOption('claude-config-dir');
  final _codexHome = FolderPathOption('codex-home');
  final _piAgentDir = FolderPathOption('pi-agent-dir');
  final _geminiDir = FolderPathOption('gemini-dir');
  final _stateDir = FolderPathOption('state-dir');
  final _dryRun = BooleanFlag(
    'dry-run',
    description: 'Preview a fresh reviewed plan without writing.',
  );
  final _yes = BooleanFlag('yes', description: 'Unattended reviewed apply.');
  final _interactive = BooleanFlag(
    'interactive',
    description: 'Force interactive review and approval.',
  );
  final _ackMcpRisk = BooleanFlag(
    'ack-mcp-risk',
    description: 'Acknowledge the risk of restoring an executable or endpoint.',
  );

  List<Option<Object?>> get _contextOptions => <Option<Object?>>[
    _format,
    _cwd,
    _projectRoot,
    _home,
    _claudeConfigDir,
    _codexHome,
    _piAgentDir,
    _geminiDir,
    _stateDir,
  ];

  List<Option<Object?>> get _selectionOptions => <Option<Object?>>[
    _name,
    _harness,
    _scope,
  ];

  List<Flag<Object?>> get _reviewFlags => <Flag<Object?>>[
    _dryRun,
    _yes,
    _interactive,
  ];
}

/// Appended to `McpCommand._children`: the `backup` group and `recover` leaf.
List<Command> mcpRecoveryCommands(McpRecoveryService service) => <Command>[
  McpBackupCommand(service),
  McpRecoverCommand(service),
];

/// `mcp backup` owns only protected entry evidence; it never lists or handles
/// whole native configuration files.
final class McpBackupCommand extends GroupCommand {
  McpBackupCommand(McpRecoveryService service)
    : super(
        <Command>[
          McpBackupListCommand(service),
          McpBackupRestoreCommand(service),
          McpBackupCleanupCommand(service),
        ],
        longDescription:
            'Manage protected entry-only backups retained for MCP server '
            'registrations. Use `list` to discover backups, `restore` to '
            'recover a prior entry after review, and `cleanup` to remove '
            'unreferenced backups.',
      );

  @override
  String get name => 'backup';

  @override
  String get shortDescription =>
      'List, restore, and clean up protected MCP entry evidence.';
}

final class McpBackupListCommand extends Command {
  McpBackupListCommand(McpRecoveryService service)
    : this._(service, McpRecoveryInputs());

  McpBackupListCommand._(this._service, McpRecoveryInputs inputs)
    : _inputs = inputs,
      super(
        options: <Option<Object?>>[
          ...inputs._contextOptions,
          inputs._harness,
          inputs._scope,
        ],
        longDescription:
            'List the protected backups retained for MCP entries, with '
            'credential values redacted. Use it to find a backup before '
            'restoring one.',
        examples: const [
          DocumentationExample(
            literal: 'agent_resource mcp backup list',
            description: 'List retained MCP entry backups.',
          ),
          DocumentationExample(
            literal: 'agent_resource mcp backup list --format json',
            description: 'Emit retained MCP entry backups as JSON.',
          ),
        ],
        exitStatuses: [ManualDocs.status1Usage(), ManualDocs.status6Recovery()],
        environmentVariables: [
          ...ManualDocs.stateDiscoveryEnvs,
          ...ManualDocs.harnessRootEnvs,
        ],
        seeAlso: [
          ManualDocs.commandRef(['mcp', 'backup']),
          ManualDocs.commandRef(['mcp']),
          ManualDocs.stateRef,
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          ManualDocs.outputContract(
            'Text mode prints redacted backup summaries. JSON mode '
            '(`--format json`) emits a stable envelope ordered by backup '
            'identifier; when no backups exist, the list is an empty array.',
          ),
          ManualDocs.stateAndRecovery(
            'Reads retained MCP backup evidence under the selected state root '
            'without modifying native configuration files.',
          ),
        ],
      );

  final McpRecoveryService _service;
  final McpRecoveryInputs _inputs;

  @override
  String get name => 'list';

  @override
  String get shortDescription =>
      'List protected MCP entry backups with redaction.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final inputs = _inputs;
    final outputFormat = valueOf(inputs._format);
    final envelope = await _service.listBackups(
      McpRecoveryRequest(
        environment: Map<String, String>.unmodifiable(Platform.environment),
        harness: valueOf(inputs._harness),
        scope: valueOf(inputs._scope),
        cwd: valueOf(inputs._cwd),
        projectRoot: valueOf(inputs._projectRoot),
        home: valueOf(inputs._home),
        claudeConfigDir: valueOf(inputs._claudeConfigDir),
        codexHome: valueOf(inputs._codexHome),
        piAgentDir: valueOf(inputs._piAgentDir),
        geminiDir: valueOf(inputs._geminiDir),
        stateDir: valueOf(inputs._stateDir),
      ),
    );
    return renderMcpEnvelope(envelope, outputFormat);
  }
}

/// Shared argv marshalling for reviewed, entry-only evidence actions.
abstract base class McpEvidenceCommand extends Command {
  McpEvidenceCommand(
    this._service,
    McpRecoveryInputs inputs,
    String longDescription, {
    required String action,
  }) : _inputs = inputs,
       super(
         options: <Option<Object?>>[
           ...inputs._selectionOptions,
           inputs._backupId,
           inputs._planId,
           ...inputs._contextOptions,
         ],
         flags: <Flag<Object?>>[...inputs._reviewFlags, inputs._ackMcpRisk],
         longDescription: longDescription,
         examples: [
           DocumentationExample(
             literal:
                 'agent_resource mcp backup $action --name my-server '
                 '--harness claude --scope project --backup-id bak_123 '
                 '--dry-run',
             description: 'Preview MCP backup $action without writing.',
           ),
         ],
         exitStatuses: [
           ManualDocs.status1Usage(),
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
           ManualDocs.commandRef(['mcp', 'backup']),
           ManualDocs.commandRef(['mcp', 'backup', 'list']),
           ManualDocs.lifecycleRef,
           ManualDocs.stateRef,
           ManualDocs.exitStatusesRef,
         ],
         additionalSections: [
           ManualDocs.reviewAndSafety(
             'Defaults to preview with `--dry-run`. Applying requires `--yes` '
             'or interactive approval and a matching `--plan-id`. Credentials '
             'remain redacted.',
           ),
           ManualDocs.interaction(
             'Interactive sessions confirm the reviewed backup action. '
             'Declining or cancelling exits with status 7.',
           ),
           ManualDocs.stateAndRecovery(
             'Reads and updates retained MCP backup evidence under the state '
             'root. Referenced or corrupted evidence refuses unsafe cleanup '
             'with status 4 or 6.',
           ),
         ],
       );

  final McpRecoveryService _service;
  final McpRecoveryInputs _inputs;

  McpRecoveryRequest request(ValueOf valueOf) {
    final inputs = _inputs;
    final serverName = valueOf(inputs._name);
    final harness = valueOf(inputs._harness);
    final scope = valueOf(inputs._scope);
    final reviewedBackupId = valueOf(inputs._backupId);
    final reviewedPlanId = valueOf(inputs._planId);
    return McpRecoveryRequest(
      environment: Map<String, String>.unmodifiable(Platform.environment),
      harness: harness,
      scope: scope,
      name: serverName,
      backupId: reviewedBackupId,
      planId: reviewedPlanId,
      dryRun: valueOf(inputs._dryRun),
      yes: valueOf(inputs._yes),
      interactive: valueOf(inputs._interactive),
      ackMcpRisk: valueOf(inputs._ackMcpRisk),
      cwd: valueOf(inputs._cwd),
      projectRoot: valueOf(inputs._projectRoot),
      home: valueOf(inputs._home),
      claudeConfigDir: valueOf(inputs._claudeConfigDir),
      codexHome: valueOf(inputs._codexHome),
      piAgentDir: valueOf(inputs._piAgentDir),
      geminiDir: valueOf(inputs._geminiDir),
      stateDir: valueOf(inputs._stateDir),
    );
  }

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final outputFormat = valueOf(_inputs._format);
    final envelope = await apply(request(valueOf));
    return renderMcpEnvelope(envelope, outputFormat);
  }

  Future<McpEnvelope> apply(McpRecoveryRequest request);

  @override
  String get shortDescription => (longDescription ?? '').split('.').first;
}

final class McpBackupRestoreCommand extends McpEvidenceCommand {
  McpBackupRestoreCommand(McpRecoveryService service)
    : super(
        service,
        McpRecoveryInputs(),
        'Restore one retained MCP entry backup into its native '
        'configuration. Only the selected entry is written; everything '
        'else in the shared file survives. You review a fresh plan '
        'against the current state before anything is restored.',
        action: 'restore',
      );

  @override
  String get name => 'restore';

  @override
  Future<McpEnvelope> apply(McpRecoveryRequest request) =>
      _service.restoreBackup(request);
}

final class McpBackupCleanupCommand extends McpEvidenceCommand {
  McpBackupCleanupCommand(McpRecoveryService service)
    : super(
        service,
        McpRecoveryInputs(),
        'Remove retained MCP backup evidence you no longer need, after '
        'review. Backups still referenced by a recoverable transaction '
        'are never erased. No native configuration file is touched.',
        action: 'cleanup',
      );

  @override
  String get name => 'cleanup';

  @override
  Future<McpEnvelope> apply(McpRecoveryRequest request) =>
      _service.cleanupBackup(request);
}

final class McpRecoverCommand extends Command {
  McpRecoverCommand(McpRecoveryService service)
    : this._(service, McpRecoveryInputs());

  McpRecoverCommand._(this._service, McpRecoveryInputs inputs)
    : _inputs = inputs,
      super(
        options: <Option<Object?>>[
          ...inputs._selectionOptions,
          inputs._transactionId,
          inputs._action,
          inputs._planId,
          ...inputs._contextOptions,
        ],
        flags: <Flag<Object?>>[...inputs._reviewFlags, inputs._ackMcpRisk],
        longDescription:
            'Complete or roll back an interrupted MCP mutation using the '
            'recorded transaction evidence. Run without selecting a '
            'transaction to see what is pending. Only the affected entry is '
            'ever written, and inconsistent evidence is refused rather than '
            'guessed at.',
        examples: const [
          DocumentationExample(
            literal: 'agent_resource mcp recover --dry-run',
            description: 'List or preview pending MCP recovery actions.',
          ),
        ],
        exitStatuses: [
          ManualDocs.status1Usage(),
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
          ManualDocs.commandRef(['mcp']),
          ManualDocs.lifecycleRef,
          ManualDocs.stateRef,
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          ManualDocs.reviewAndSafety(
            'Defaults to read-only inspection/planning. Applying recovery '
            'requires `--yes` or interactive approval, matching `--plan-id`, '
            'and `--ack-mcp-risk` where required.',
          ),
          ManualDocs.interaction(
            'Interactive sessions prompt for approval before applying the '
            'reviewed recovery action. Cancelling exits with status 7.',
          ),
          ManualDocs.stateAndRecovery(
            'Reads and resolves interrupted MCP transaction evidence under the '
            'state root. Inconsistent evidence exits with status 6.',
          ),
        ],
      );

  final McpRecoveryService _service;
  final McpRecoveryInputs _inputs;

  @override
  String get name => 'recover';

  @override
  String get shortDescription =>
      'Recover an interrupted MCP mutation with a reviewed action.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final inputs = _inputs;
    final outputFormat = valueOf(inputs._format);
    final serverName = valueOf(inputs._name);
    final harness = valueOf(inputs._harness);
    final scope = valueOf(inputs._scope);
    final transactionId = valueOf(inputs._transactionId);
    final reviewedAction = valueOf(inputs._action);
    final reviewedPlanId = valueOf(inputs._planId);
    final envelope = await _service.recover(
      McpRecoveryRequest(
        environment: Map<String, String>.unmodifiable(Platform.environment),
        harness: harness,
        scope: scope,
        name: serverName,
        transactionId: transactionId,
        action: reviewedAction,
        planId: reviewedPlanId,
        dryRun: valueOf(inputs._dryRun),
        yes: valueOf(inputs._yes),
        interactive: valueOf(inputs._interactive),
        ackMcpRisk: valueOf(inputs._ackMcpRisk),
        cwd: valueOf(inputs._cwd),
        projectRoot: valueOf(inputs._projectRoot),
        home: valueOf(inputs._home),
        claudeConfigDir: valueOf(inputs._claudeConfigDir),
        codexHome: valueOf(inputs._codexHome),
        piAgentDir: valueOf(inputs._piAgentDir),
        geminiDir: valueOf(inputs._geminiDir),
        stateDir: valueOf(inputs._stateDir),
      ),
    );
    return renderMcpEnvelope(envelope, outputFormat);
  }
}
