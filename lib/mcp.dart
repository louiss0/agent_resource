import 'dart:convert';
import 'dart:io' show Platform;

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'interactive_prompts.dart';
import 'src/diagnostics/app_diagnostics.dart';
import 'src/manual_docs.dart';

import 'mcp_convert.dart';
import 'mcp_lifecycle_commands.dart';
import 'mcp_recovery_commands.dart';
import 'src/mcp/mcp_envelope.dart' show McpEnvelope, renderMcpEnvelope;
import 'src/mcp/mcp_types.dart';
import 'src/mcp/mcp_validation.dart';
import 'src/services/mcp_conversion_service.dart';
import 'src/services/mcp_inspection_service.dart';
import 'src/services/mcp_mutation_service.dart';
import 'src/services/mcp_recovery_service.dart';
import 'src/services/mcp_validation_service.dart';

/// The singular `mcp` command group and its read-only discovery and
/// validation children. Mirrors the singular `skill` group: services default
/// to the same injected [fslib.FileSystem] used by the rest of the application.
final class McpCommand extends GroupCommand {
  McpCommand({
    McpInspectionService? inspection,
    McpValidationService? validation,
    McpMutationService? mutation,
    McpRecoveryService? recovery,
    McpConversionService? conversion,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    Future<bool> Function(String)? planApproval,
    Future<bool> Function(String)? conversionApproval,
    AppDiagnostics? diagnostics,
  }) : super(
         _children(
           inspection,
           validation,
           mutation,
           recovery,
           conversion,
           fileSystem,
           planApproval,
           conversionApproval,
           diagnostics,
         ),
         longDescription:
             'MCP server registrations connect a coding harness to external '
             'tool and data servers. Use these commands to inventory, inspect, '
             'validate, register, convert, and remove them across the '
             'supported harnesses. Credential values are redacted in every '
             'report, and no server is ever contacted. Mutating commands '
             'present a reviewed plan before anything is written.',
       );

  static List<Command> _children(
    McpInspectionService? inspection,
    McpValidationService? validation,
    McpMutationService? mutation,
    McpRecoveryService? recovery,
    McpConversionService? conversion,
    fslib.FileSystem fileSystem,
    Future<bool> Function(String)? planApproval,
    Future<bool> Function(String)? conversionApproval,
    AppDiagnostics? diagnostics,
  ) {
    final service = inspection ?? McpInspectionService(fileSystem: fileSystem);
    final validationService =
        validation ??
        McpValidationService(fileSystem: fileSystem, log: diagnostics);
    final mutationService =
        mutation ??
        McpMutationService(
          fileSystem: fileSystem,
          approve: planApproval ?? interactiveMcpPlanApproval,
          log: diagnostics,
        );
    final recoveryService =
        recovery ??
        McpRecoveryService(
          fileSystem: fileSystem,
          mutation: mutationService,
          approve: planApproval ?? interactiveMcpPlanApproval,
        );
    final conversionService =
        conversion ??
        McpConversionService(
          fileSystem: fileSystem,
          approve: conversionApproval ?? interactiveMcpConversionApproval,
          log: diagnostics,
        );
    return <Command>[
      McpListCommand(service),
      McpInspectCommand(service),
      McpValidateCommand(validationService),
      McpRegisterCommand(recoveryService),
      McpReplaceCommand(recoveryService),
      McpAdoptCommand(recoveryService),
      McpUnregisterCommand(recoveryService),
      ...mcpRecoveryCommands(recoveryService),
      McpConvertCommand(conversionService),
    ];
  }

  @override
  String get name => 'mcp';

  @override
  String get shortDescription =>
      'Discover, validate, and manage MCP server registrations.';
}

final class McpListCommand extends Command {
  McpListCommand(this._service)
    : super(
        options: [
          _harness,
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
        ],
        flags: [_verify],
        longDescription:
            'Inventory the MCP server registrations visible across the '
            'supported harnesses and scopes. Each entry is classified as '
            'managed, unmanaged, or ownership-unverified. Use it to see what '
            'is registered where before operating on one server. Discovery is '
            'passive: no server is ever contacted.',
        examples: const [
          DocumentationExample(
            literal: 'agent_resource mcp list',
            description: 'Inventory MCP server registrations across harnesses.',
          ),
          DocumentationExample(
            literal: 'agent_resource mcp list --format json',
            description: 'Emit MCP registration inventory as JSON.',
          ),
        ],
        exitStatuses: [
          ManualDocs.status1Usage(),
          ManualDocs.status3Incomplete(),
          ManualDocs.status4Refused(),
        ],
        environmentVariables: [
          ...ManualDocs.stateDiscoveryEnvs,
          ...ManualDocs.harnessRootEnvs,
        ],
        seeAlso: [
          ManualDocs.commandRef(['mcp']),
          ManualDocs.commandRef(['mcp', 'inspect']),
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          ManualDocs.outputContract(
            'Text mode prints discovered MCP registrations with secrets '
            'redacted. JSON mode (`--format json`) emits a stable envelope '
            'ordered by harness, scope, and server name; when none are found, '
            'the collection is an empty array.',
          ),
        ],
      );

  static final _harness = ChoiceOption(
    'harness',
    choices: McpHarness.values,
    description: 'Limit discovery to one harness.',
  );
  static final _scope = ChoiceOption(
    'scope',
    choices: McpScope.values,
    description: 'Limit discovery to one native scope.',
  );
  static final _format = ChoiceOption.withDefault(
    'format',
    choices: McpOutputFormat.values,
    defaultValue: McpOutputFormat.text,
  );
  static final _cwd = FolderPathOption('scan-dir');
  static final _projectRoot = FolderPathOption('project-root');
  static final _home = FolderPathOption('home');
  static final _claudeConfigDir = FolderPathOption('claude-config-dir');
  static final _codexHome = FolderPathOption('codex-home');
  static final _piAgentDir = FolderPathOption('pi-agent-dir');
  static final _geminiDir = FolderPathOption('gemini-dir');
  static final _stateDir = FolderPathOption('state-dir');
  static const _verify = BooleanFlag('verify');

  final McpInspectionService _service;

  @override
  String get name => 'list';

  @override
  String get shortDescription =>
      'List observed MCP registrations across harnesses and scopes.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final envelope = await _service.list(
      McpInspectionRequest(
        environment: Map<String, String>.unmodifiable(Platform.environment),
        harness: valueOf(_harness),
        scope: valueOf(_scope),
        discloseDigest: valueOf(_verify),
        cwd: valueOf(_cwd),
        projectRoot: valueOf(_projectRoot),
        home: valueOf(_home),
        claudeConfigDir: valueOf(_claudeConfigDir),
        codexHome: valueOf(_codexHome),
        piAgentDir: valueOf(_piAgentDir),
        geminiDir: valueOf(_geminiDir),
        stateDir: valueOf(_stateDir),
      ),
    );
    return renderMcpEnvelope(envelope, valueOf(_format));
  }
}

final class McpInspectCommand extends Command {
  McpInspectCommand(this._service)
    : super(
        options: [
          _name,
          _harness,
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
        ],
        longDescription:
            'Examine one MCP server registration selected by name, harness, '
            'and scope. The report shows the native shape with credential '
            'values redacted. Use it to review exactly what a harness will '
            'use before changing or converting the registration.',
        examples: const [
          DocumentationExample(
            literal:
                'agent_resource mcp inspect --name my-server '
                '--harness claude --scope project',
            description: 'Inspect one MCP registration with redaction.',
          ),
          DocumentationExample(
            literal:
                'agent_resource mcp inspect --name my-server '
                '--harness claude --scope project --format json',
            description: 'Emit redacted MCP inspection details as JSON.',
          ),
        ],
        exitStatuses: [
          ManualDocs.status1Usage(),
          ManualDocs.status2Invalid(),
          ManualDocs.status4Refused(),
        ],
        environmentVariables: [
          ...ManualDocs.stateDiscoveryEnvs,
          ...ManualDocs.harnessRootEnvs,
        ],
        seeAlso: [
          ManualDocs.commandRef(['mcp']),
          ManualDocs.commandRef(['mcp', 'validate']),
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          ManualDocs.outputContract(
            'Text mode prints redacted registration metadata. JSON mode '
            '(`--format json`) emits a stable envelope with fields in '
            'deterministic order; empty collections are returned as empty '
            'arrays.',
          ),
        ],
      );

  static final _name = StringOption(
    'name',
    description: 'The MCP server name to inspect.',
  );
  static final _harness = ChoiceOption(
    'harness',
    choices: McpHarness.values,
    description: 'The explicit harness that owns the registration.',
  );
  static final _scope = ChoiceOption(
    'scope',
    choices: McpScope.values,
    description: 'The explicit native scope of the registration.',
  );
  static final _format = ChoiceOption.withDefault(
    'format',
    choices: McpOutputFormat.values,
    defaultValue: McpOutputFormat.text,
  );
  static final _cwd = FolderPathOption('project-dir');
  static final _projectRoot = FolderPathOption('project-root');
  static final _home = FolderPathOption('home');
  static final _claudeConfigDir = FolderPathOption('claude-config-dir');
  static final _codexHome = FolderPathOption('codex-home');
  static final _piAgentDir = FolderPathOption('pi-agent-dir');
  static final _geminiDir = FolderPathOption('gemini-dir');
  static final _stateDir = FolderPathOption('state-dir');

  final McpInspectionService _service;

  @override
  String get name => 'inspect';

  @override
  String get shortDescription =>
      'Inspect one MCP registration with credential redaction.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final envelope = await _service.inspect(
      McpInspectionRequest(
        environment: Map<String, String>.unmodifiable(Platform.environment),
        name: valueOf(_name),
        harness: valueOf(_harness),
        scope: valueOf(_scope),
        cwd: valueOf(_cwd),
        projectRoot: valueOf(_projectRoot),
        home: valueOf(_home),
        claudeConfigDir: valueOf(_claudeConfigDir),
        codexHome: valueOf(_codexHome),
        piAgentDir: valueOf(_piAgentDir),
        geminiDir: valueOf(_geminiDir),
        stateDir: valueOf(_stateDir),
      ),
    );
    return renderMcpEnvelope(envelope, valueOf(_format));
  }
}

final class McpValidateCommand extends Command {
  McpValidateCommand(this._service)
    : super(
        options: [
          _name,
          _harness,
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
        ],
        longDescription:
            'Check one MCP server registration against the static contract of '
            'its harness. Diagnostics never disclose secret values. Use it as '
            'a gate before trusting or converting a registration. Validation '
            'is read-only and never contacts the server.',
        examples: const [
          DocumentationExample(
            literal:
                'agent_resource mcp validate --name my-server '
                '--harness claude --scope project',
            description: 'Validate one MCP registration offline.',
          ),
          DocumentationExample(
            literal:
                'agent_resource mcp validate --name my-server '
                '--harness claude --scope project --format json',
            description: 'Emit MCP validation diagnostics as JSON.',
          ),
        ],
        exitStatuses: [
          ManualDocs.status1Usage(),
          ManualDocs.status2Invalid(),
          ManualDocs.status4Refused(),
        ],
        environmentVariables: [
          ...ManualDocs.stateDiscoveryEnvs,
          ...ManualDocs.harnessRootEnvs,
        ],
        seeAlso: [
          ManualDocs.commandRef(['mcp']),
          ManualDocs.commandRef(['mcp', 'inspect']),
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          ManualDocs.outputContract(
            'Text mode prints static validation results without secret values. '
            'JSON mode (`--format json`) emits a stable envelope with ordered '
            'diagnostic arrays; an empty list means no errors were found.',
          ),
        ],
      );

  static final _name = StringOption.required(
    'name',
    regex: RegExp(r'.+'),
    description: 'The MCP server name to validate.',
  );
  static final _harness = ChoiceOption.required(
    'harness',
    choices: McpHarness.values,
    description: 'The explicit harness that owns the registration.',
  );
  static final _scope = ChoiceOption.required(
    'scope',
    choices: McpScope.values,
    description: 'The explicit native scope of the registration.',
  );
  static final _format = ChoiceOption.withDefault(
    'format',
    choices: McpOutputFormat.values,
    defaultValue: McpOutputFormat.text,
  );
  static final _cwd = FolderPathOption('project-dir');
  static final _projectRoot = FolderPathOption('project-root');
  static final _home = FolderPathOption('home');
  static final _claudeConfigDir = FolderPathOption('claude-config-dir');
  static final _codexHome = FolderPathOption('codex-home');
  static final _piAgentDir = FolderPathOption('pi-agent-dir');
  static final _geminiDir = FolderPathOption('gemini-dir');
  static final _stateDir = FolderPathOption('state-dir');

  final McpValidationService _service;

  @override
  String get name => 'validate';

  @override
  String get shortDescription =>
      'Validate one MCP registration against its static native contract.';

  @override
  String run(ValueOf valueOf, List<String> args) {
    final harness = valueOf(_harness);
    final scope = valueOf(_scope);
    final name = valueOf(_name);
    final format = valueOf(_format);
    final McpValidationReport report = _service.validateSelection(
      McpValidationSelectionRequest(
        environment: Map<String, String>.unmodifiable(Platform.environment),
        harness: harness,
        scope: scope,
        name: name,
        cwd: valueOf(_cwd),
        projectRoot: valueOf(_projectRoot),
        home: valueOf(_home),
        claudeConfigDir: valueOf(_claudeConfigDir),
        codexHome: valueOf(_codexHome),
        piAgentDir: valueOf(_piAgentDir),
        geminiDir: valueOf(_geminiDir),
        stateDir: valueOf(_stateDir),
      ),
    );
    if (!report.valid) {
      final output = switch (format) {
        McpOutputFormat.json => jsonEncode(report.toJson()),
        McpOutputFormat.text => report.renderText(),
      };
      throw MambaException(output, exitCode: 2);
    }
    final envelope = McpEnvelope(
      command: 'mcp.validate',
      outcome: 'validated',
      data: <String, Object?>{
        'harness': harness.wireName,
        'scope': scope.wireName,
        'name': name,
        'valid': report.valid,
        'verification': 'static',
        'claim':
            'static schema/reference correctness only; no server was '
            'launched, connected to, or authenticated, and no runtime '
            'success is claimed',
        'report': report.toJson(),
      },
      diagnostics: const <Map<String, Object?>>[
        <String, Object?>{
          'code': 'STATIC_CONFIGURATION_ONLY',
          'severity': 'info',
          'message':
              'Native configuration was read only; no server was launched, '
              'connected to, or authenticated, and no runtime success is '
              'claimed.',
        },
      ],
    );
    return renderMcpEnvelope(envelope, format);
  }
}
