import 'dart:io' show Platform;

import 'package:mamba/mamba.dart';

import 'src/mcp/mcp_envelope.dart';
import 'src/mcp/mcp_types.dart';
import 'src/manual_docs.dart';
import 'src/services/mcp_mutation_service.dart';

/// All typed inputs shared by the four MCP lifecycle commands. A fresh bundle
/// is created per command so every declaration handle is registered once.
final class McpMutationInputs {
  final _name = StringOption.required(
    'name',
    regex: RegExp(r'.+'),
    description: 'The MCP server name to select.',
  );
  final _harness = ChoiceOption.required(
    'harness',
    choices: McpHarness.values,
    description: 'The explicit harness that owns the registration.',
  );
  final _scope = ChoiceOption.required(
    'scope',
    choices: McpScope.values,
    description: 'The explicit native scope of the registration.',
  );
  final _command = StringOption(
    'command',
    regex: RegExp(r'.+'),
    description: 'The stdio executable (exactly one of --command/--url).',
  );
  final _args = RepeatableStringOption(
    'args',
    description: 'A stdio argument; repeat for each argument.',
  );
  final _env = RepeatableStringOption(
    'env',
    description: 'A stdio env KEY=reference (harness restrictions apply).',
  );
  final _url = StringOption(
    'url',
    regex: RegExp(r'.+'),
    description: 'The HTTP endpoint (exactly one of --command/--url).',
  );
  final _header = RepeatableStringOption(
    'header',
    description: 'An HTTP header KEY=reference (harness restrictions apply).',
  );
  final _type = StringOption(
    'type',
    regex: RegExp(r'^[a-z][a-z0-9-]*$'),
    description:
        'The native transport type (stdio, http, streamable-http, ws).',
  );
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
  final _planId = StringOption(
    'plan-id',
    regex: RegExp(r'.+'),
    description: 'A reviewed plan identity from --dry-run.',
  );
  final _dryRun = BooleanFlag(
    'dry-run',
    description: 'Preview the complete reviewed plan without writing.',
  );
  final _yes = BooleanFlag(
    'yes',
    description: 'Unattended apply (requires --ack-mcp-risk).',
  );
  final _interactive = BooleanFlag(
    'interactive',
    description: 'Force interactive review and approval.',
  );
  final _ackMcpRisk = BooleanFlag(
    'ack-mcp-risk',
    description: 'Acknowledge the risk of registering an executable/endpoint.',
  );
  final _allowDrift = BooleanFlag(
    'allow-drift',
    description: 'Allow a reviewed resolution of externally drifted state.',
  );

  List<Option<Object?>> get _options => <Option<Object?>>[
    _name,
    _harness,
    _scope,
    _command,
    _args,
    _env,
    _url,
    _header,
    _type,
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
  ];

  List<Flag<Object?>> get _flags => <Flag<Object?>>[
    _dryRun,
    _yes,
    _interactive,
    _ackMcpRisk,
    _allowDrift,
  ];
}

/// Shared argv marshalling for one reviewed MCP lifecycle mutation. Selection
/// is by --name plus explicit --harness and --scope; occurrences and paths are
/// never selectors (path options only resolve the bounded native location).
abstract base class McpMutationCommand extends Command {
  McpMutationCommand(
    this._service,
    this._operation,
    McpMutationInputs inputs,
    String longDescription,
  ) : _inputs = inputs,
      super(
        options: inputs._options,
        flags: inputs._flags,
        longDescription: longDescription,
        examples: [
          DocumentationExample(
            literal:
                'agent_resource mcp ${_operation.name} --name my-server '
                '--harness claude --scope project --dry-run',
            description: 'Preview MCP ${_operation.name} without writing.',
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
          ManualDocs.commandRef(['mcp']),
          ManualDocs.commandRef(['mcp', 'recover']),
          ManualDocs.lifecycleRef,
          ManualDocs.stateRef,
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          ManualDocs.reviewAndSafety(
            'Defaults to entry-only planning/review with `--dry-run`. Applying '
            'changes requires `--yes` or interactive approval, risk '
            'acknowledgement (`--ack-mcp-risk`) where applicable, and a '
            'matching `--plan-id`. Credentials are redacted in output.',
          ),
          ManualDocs.interaction(
            'Interactive sessions present the redacted plan for confirmation. '
            'Declining or cancelling exits with status 7 without modifying '
            'native config files.',
          ),
          ManualDocs.stateAndRecovery(
            'Records backups and transaction evidence under the state root. '
            'Interrupted or invalid evidence exits with status 6; resolve it '
            'with `mcp recover`.',
          ),
        ],
      );

  final McpMutationService _service;
  final McpMutationOperation _operation;
  final McpMutationInputs _inputs;

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final inputs = _inputs;
    final serverName = valueOf(inputs._name);
    final harness = valueOf(inputs._harness);
    final scope = valueOf(inputs._scope);
    final executable = valueOf(inputs._command);
    final arguments = valueOf(inputs._args) ?? const <String>[];
    final environmentValues = valueOf(inputs._env) ?? const <String>[];
    final endpoint = valueOf(inputs._url);
    final headerValues = valueOf(inputs._header) ?? const <String>[];
    final transportType = valueOf(inputs._type);
    final outputFormat = valueOf(inputs._format);
    final workingDirectory = valueOf(inputs._cwd);
    final projectRoot = valueOf(inputs._projectRoot);
    final home = valueOf(inputs._home);
    final claudeConfigDir = valueOf(inputs._claudeConfigDir);
    final codexHome = valueOf(inputs._codexHome);
    final piAgentDir = valueOf(inputs._piAgentDir);
    final geminiDir = valueOf(inputs._geminiDir);
    final stateDir = valueOf(inputs._stateDir);
    final reviewedPlanId = valueOf(inputs._planId);

    final request = McpMutationRequest(
      operation: _operation,
      environment: Map<String, String>.unmodifiable(Platform.environment),
      harness: harness,
      scope: scope,
      name: serverName,
      command: executable,
      args: arguments,
      envValues: environmentValues,
      url: endpoint,
      headerValues: headerValues,
      type: transportType,
      dryRun: valueOf(inputs._dryRun),
      yes: valueOf(inputs._yes),
      interactive: valueOf(inputs._interactive),
      planId: reviewedPlanId,
      ackMcpRisk: valueOf(inputs._ackMcpRisk),
      allowDrift: valueOf(inputs._allowDrift),
      cwd: workingDirectory,
      projectRoot: projectRoot,
      home: home,
      claudeConfigDir: claudeConfigDir,
      codexHome: codexHome,
      piAgentDir: piAgentDir,
      geminiDir: geminiDir,
      stateDir: stateDir,
    );
    final envelope = await _service.execute(request);
    return renderMcpEnvelope(envelope, outputFormat);
  }
}

final class McpRegisterCommand extends McpMutationCommand {
  McpRegisterCommand(McpMutationService service)
    : super(
        service,
        McpMutationOperation.register,
        McpMutationInputs(),
        'Register a new MCP server for a selected harness and scope. '
        'Supply a stdio command with its arguments and environment '
        'references, or an HTTP endpoint with its headers; newly supplied '
        'credentials must be environment-variable or command references '
        'rather than literal secrets. You review the complete redacted '
        'entry before anything is written.',
      );

  @override
  String get name => 'register';

  @override
  String get shortDescription =>
      'Register a new MCP server with a reviewed plan.';
}

final class McpReplaceCommand extends McpMutationCommand {
  McpReplaceCommand(McpMutationService service)
    : super(
        service,
        McpMutationOperation.replace,
        McpMutationInputs(),
        'Replace one managed MCP server registration with a complete new '
        'definition. Because the entry is rewritten wholesale, supply '
        'every field you want to keep: omitted fields, including '
        'credentials, are dropped. You review the old and new entries '
        'side by side before anything is written.',
      );

  @override
  String get name => 'replace';

  @override
  String get shortDescription =>
      'Edit a managed MCP server with a reviewed plan.';
}

final class McpAdoptCommand extends McpMutationCommand {
  McpAdoptCommand(McpMutationService service)
    : super(
        service,
        McpMutationOperation.adopt,
        McpMutationInputs(),
        'Bring an existing untracked MCP registration under management '
        'without rewriting it. After approval the tool records ownership, '
        'so future mutations are protected by drift detection. Use it '
        'when you want lifecycle protection for a registration you '
        'already have.',
      );

  @override
  String get name => 'adopt';

  @override
  String get shortDescription =>
      'Adopt an existing registration without rewriting it.';
}

final class McpUnregisterCommand extends McpMutationCommand {
  McpUnregisterCommand(McpMutationService service)
    : super(
        service,
        McpMutationOperation.unregister,
        McpMutationInputs(),
        'Remove one managed MCP server registration after review. Only '
        'the selected entry is removed from the shared configuration '
        'file, and its ownership record is dropped. A drift check '
        'protects edits made outside the tool.',
      );

  @override
  String get name => 'unregister';

  @override
  String get shortDescription =>
      'Unregister a managed MCP server with a drift check.';
}
