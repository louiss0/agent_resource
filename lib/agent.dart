import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'interactive_prompts.dart';

import 'src/agent_inspection.dart';
import 'src/agent_inventory.dart';
import 'src/services/agent_authoring_service.dart';
import 'src/services/agent_conversion_service.dart';
import 'src/services/agent_lifecycle_service.dart';
import 'src/services/agent_graph_service.dart';
import 'src/services/guided_authoring_service.dart';
import 'src/services/lifecycle_state_service.dart';
import 'lifecycle.dart';
import 'src/manual_docs.dart';
import 'agent_config_commands.dart';
import 'agent_create_command.dart';
import 'agent_compose.dart';
import 'agent_clone.dart';
import 'agent_edit.dart';
import 'agent_convert.dart';
import 'src/services/parent_config_service.dart';
import 'src/visualize/instruction_commands.dart';
import 'src/visualize/instruction_document.dart';

/// The output format selected by `--format`.
enum OutputFormat { text, json }

/// The inspection/validation operation shared by the `agent` commands.
typedef AgentInspectionOperation = AgentInspectionReport Function(
  AgentInspectionInput input, {
  required AgentOperation operation,
  fslib.FileSystem fileSystem,
});

/// The inventory operation shared by the `agent list` command.
typedef AgentInventoryOperation = FutureOr<AgentInventoryReport> Function(
  AgentInventoryInput input, {
  fslib.FileSystem fileSystem,
});

/// The `agent` command group owning the native-agent inspection and
/// validation children.
final class AgentCommand extends GroupCommand {
  AgentCommand({
    AgentInspectionOperation operation = inspectNativeAgent,
    AgentInventoryOperation inventory = listNativeAgents,
    AgentLifecycleService? lifecycle,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    AgentGraphService? graph,
    ParentConfigService? parentConfig,
    AgentAuthoringService? authoring,
    AgentConversionService? conversion,
    GuidedAuthoringService? guided,
    LifecycleConfirmation? confirmation,
    InstructionVisualizationSeam? visualization,
  }) : super(
         _children(
           operation,
           inventory,
           lifecycle,
           fileSystem,
           graph,
           parentConfig,
           authoring,
           conversion,
           guided,
           confirmation,
           visualization,
         ),
         longDescription:
             'Agents are harness-native assistant definitions with their own '
             'instructions, tools, and model choices. Use these commands to '
             'discover, inspect, validate, author, convert, and retire them '
             'across the supported harnesses. Mutating commands always present '
             'a reviewed plan before anything is written. Run `agent_resource '
             'support` for the operations available to each resource.',
       );

  static List<Command> _children(
    AgentInspectionOperation operation,
    AgentInventoryOperation inventory,
    AgentLifecycleService? lifecycle,
    fslib.FileSystem fileSystem,
    AgentGraphService? graph,
    ParentConfigService? parentConfig,
    AgentAuthoringService? authoring,
    AgentConversionService? conversion,
    GuidedAuthoringService? guided,
    LifecycleConfirmation? confirmation,
    InstructionVisualizationSeam? visualization,
  ) {
    final service =
        lifecycle ??
        AgentLifecycleService(
          fileSystem:
              authoring?.fileSystem ?? conversion?.fileSystem ?? fileSystem,
        );
    final authoringService =
        authoring ?? AgentAuthoringService(fileSystem: service.fileSystem);
    final conversionService =
        conversion ??
        AgentConversionService(
          fileSystem: service.fileSystem,
          authoring: authoringService,
        );
    return [
      AgentListCommand(inventory, service, guided: guided),
      AgentConfigCommand(
        parentConfig ?? ParentConfigService(fileSystem: service.fileSystem),
      ),
      AgentCreateCommand(
        guided:
            guided ??
            GuidedAuthoringService(
              fileSystem: service.fileSystem,
              ask: interactiveGuidedValue,
              confirm: interactiveGuidedConfirmation,
            ),
      ),
      AgentComposeCommand(service: authoringService),
      AgentCloneCommand(service: authoringService),
      AgentEditCommand(service: authoringService),
      AgentConvertCommand(service: conversionService),
      AgentInspectCommand(
        operation,
        graph: graph ?? AgentGraphService(fileSystem: service.fileSystem),
      ),
      AgentValidateCommand(operation, fileSystem: service.fileSystem),
      LifecycleActionCommand.agentAdopt(service, confirmation: confirmation),
      LifecycleActionCommand.agentReplace(service, confirmation: confirmation),
      LifecycleActionCommand.agentRemove(service, confirmation: confirmation),
      LifecycleBackupCommand.agent(
        service,
        confirmation: confirmation,
        parentConfig:
            parentConfig ?? ParentConfigService(fileSystem: service.fileSystem),
      ),
      LifecycleActionCommand.agentRecover(service, confirmation: confirmation),
      if (visualization != null) ...<Command>[
        InstructionTokensCommand(
          kind: InstructionResourceKind.agent,
          groupName: 'agent',
          service: visualization.service,
          discovery: visualization.discovery,
          picker: visualization.picker,
          hasTerminal: visualization.hasTerminal,
          fileSystem: fileSystem,
        ),
        InstructionViewCommand(
          kind: InstructionResourceKind.agent,
          groupName: 'agent',
          service: visualization.service,
          discovery: visualization.discovery,
          picker: visualization.picker,
          hasTerminal: visualization.hasTerminal,
          fileSystem: fileSystem,
        ),
      ],
    ];
  }

  @override
  String get name => 'agent';

  @override
  String get shortDescription =>
      'Discover, inspect, and validate native agent definitions.';
}

final class AgentInspectCommand(
  final AgentInspectionOperation _operation, {
  AgentGraphService? graph,
}) extends Command {
  final AgentGraphService _graphService = graph ?? AgentGraphService();

  this
    : super(
        discretionaryPositionals: [_nativeFile],
        options: [_request, _harness, _format, _cwd],
        flags: [_showInstructions],
        conflicts: const {
          'request': ['harness'],
        },
        longDescription:
            'Examine one native agent definition or one Codex config-bound '
            'role without changing anything. The report covers structure, '
            'validity, and readiness, keeping instruction bodies and '
            'sensitive values out of view unless you pass '
            '--show-instructions. Use it to understand exactly what an agent '
            'declares before trusting, editing, or converting it.',
        examples: const [
          DocumentationExample(
            literal: 'agent_resource agent inspect ./my-agent.md',
            description: 'Inspect a native agent definition file.',
          ),
          DocumentationExample(
            literal: 'agent_resource agent inspect ./my-agent.md --format json',
            description: 'Emit agent inspection details as JSON.',
          ),
        ],
        exitStatuses: [
          ManualDocs.status1Usage(),
          ManualDocs.status2Invalid(),
          ManualDocs.status3Incomplete(),
          ManualDocs.status4Refused(),
        ],
        seeAlso: [
          ManualDocs.commandRef(['agent']),
          ManualDocs.commandRef(['agent', 'validate']),
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          ManualDocs.outputContract(
            'Text mode prints structure, validity, and readiness without '
            'instruction bodies unless `--show-instructions` is set. JSON '
            'mode emits a stable envelope ordered by field; empty diagnostic '
            'lists are empty arrays.',
          ),
        ],
      );

  static final _nativeFile = FilePathPositional.optional(
    'native-file',
    suffixes: const ['.md', '.toml'],
    description: 'Native agent definition file to inspect.',
  );

  static final _request = FilePathOption(
    'request',
    suffixes: const ['.json'],
    description:
        'Version-1 JSON request envelope selecting a Codex config-bound role.',
  );

  static final _harness = ChoiceOption(
    'harness',
    choices: AgentHarness.values,
    description: 'Native harness contract for a native file (never inferred).',
  );

  static final _format = ChoiceOption.withDefault(
    'format',
    choices: OutputFormat.values,
    defaultValue: OutputFormat.text,
    description: 'Report format.',
  );

  static final _cwd = FolderPathOption(
    'operation-dir',
    description:
        'Operation directory that relative native and request paths '
        'resolve against.',
  );

  static const _showInstructions = BooleanFlag(
    'show-instructions',
    description:
        'Include the exact instruction text in the report; instructions '
        'may be private.',
  );

  @override
  String get name => 'inspect';

  @override
  String get shortDescription =>
      'Inspect a native agent definition or bound role.';

  @override
  String run(ValueOf valueOf, List<String> args) {
    final input = _inspectionInput(
      nativeFile: valueOf(_nativeFile),
      requestFile: valueOf(_request),
      harness: valueOf(_harness),
      cwd: valueOf(_cwd),
      showInstructions: valueOf(_showInstructions),
    );

    const operation = AgentOperation.inspect;
    final report = _operation(
      input,
      operation: operation,
      fileSystem: _graphService.fileSystem,
    );
    final graph = _graphService.analyzeInspection(report);
    return switch (valueOf(_format)) {
      OutputFormat.json => jsonEncode(<String, Object?>{
        ...report.envelope(operation),
        'data': <String, Object?>{
          ...report.envelope(operation)['data']! as Map<String, Object?>,
          'ready': graph.ready,
          'graph': graph.toJson(),
        },
      }),
      OutputFormat.text =>
        '${report.renderText(operation)}${graph.renderText()}',
    };
  }
}

final class AgentValidateCommand(
  final AgentInspectionOperation _operation, {
  fslib.FileSystem fileSystem = const local.LocalFileSystem(),
}) extends Command {
  final fslib.FileSystem _fileSystem = fileSystem;
  this
    : super(
        discretionaryPositionals: [_nativeFile],
        options: [_request, _harness, _format, _cwd],
        conflicts: const {
          'request': ['harness'],
        },
        longDescription:
            'Check one native agent definition or one Codex config-bound role '
            'against the correctness rules of its harness. Invalid input '
            'fails with status 2 and human-readable diagnostics. Use it as a '
            'gate before publishing or converting an agent. Validation is '
            'read-only.',
        examples: const [
          DocumentationExample(
            literal: 'agent_resource agent validate ./my-agent.md',
            description: 'Validate a native agent definition file.',
          ),
        ],
        exitStatuses: [
          ManualDocs.status1Usage(),
          ManualDocs.status2Invalid(),
          ManualDocs.status3Incomplete(),
          ManualDocs.status4Refused(),
        ],
        seeAlso: [
          ManualDocs.commandRef(['agent']),
          ManualDocs.commandRef(['agent', 'inspect']),
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          ManualDocs.outputContract(
            'Text mode prints validation results. JSON mode emits a stable '
            'envelope with ordered diagnostic arrays; an empty list '
            'indicates no errors were found.',
          ),
        ],
      );

  static final _nativeFile = FilePathPositional.optional(
    'native-file',
    suffixes: const ['.md', '.toml'],
    description: 'Native agent definition file to validate.',
  );

  static final _request = FilePathOption(
    'request',
    suffixes: const ['.json'],
    description:
        'Version-1 JSON request envelope selecting a Codex config-bound role.',
  );

  static final _harness = ChoiceOption(
    'harness',
    choices: AgentHarness.values,
    description: 'Native harness contract for a native file (never inferred).',
  );

  static final _format = ChoiceOption.withDefault(
    'format',
    choices: OutputFormat.values,
    defaultValue: OutputFormat.text,
    description: 'Report format for a passed validation.',
  );

  static final _cwd = FolderPathOption(
    'operation-dir',
    description:
        'Operation directory that relative native and request paths '
        'resolve against.',
  );

  @override
  String get name => 'validate';

  @override
  String get shortDescription =>
      'Validate a native agent definition or bound role.';

  @override
  String run(ValueOf valueOf, List<String> args) {
    final input = _inspectionInput(
      nativeFile: valueOf(_nativeFile),
      requestFile: valueOf(_request),
      harness: valueOf(_harness),
      cwd: valueOf(_cwd),
      showInstructions: false,
    );

    const operation = AgentOperation.validate;
    final report = _operation(
      input,
      operation: operation,
      fileSystem: _fileSystem,
    );
    if (report.hasErrors) {
      throw MambaException(report.renderText(operation), exitCode: 2);
    }
    return switch (valueOf(_format)) {
      OutputFormat.json => jsonEncode(report.envelope(operation)),
      OutputFormat.text => report.renderText(operation),
    };
  }
}

/// Resolves the shared source-selection rules for both `agent` children.
///
/// A native positional and `--request` are mutually exclusive, a request
/// rejects `--harness`, a native file requires an explicit harness, and one
/// source must be present. Violations are usage failures with status 1.
AgentInspectionInput _inspectionInput({
  required String? nativeFile,
  required String? requestFile,
  required AgentHarness? harness,
  required String? cwd,
  required bool showInstructions,
}) {
  if (nativeFile != null && requestFile != null) {
    throw MambaException(
      'Provide either a native file or --request, not both.',
    );
  }
  if (nativeFile == null && requestFile == null) {
    throw MambaException(
      'Provide a native file or a --request envelope to select a source.',
    );
  }
  if (nativeFile != null && harness == null) {
    throw MambaException(
      'A native file requires an explicit --harness (claude, codex, pi, or '
      'antigravity); Markdown is never auto-detected.',
    );
  }

  return AgentInspectionInput(
    nativeFile: nativeFile,
    requestFile: requestFile,
    cwd: cwd,
    harness: harness,
    showInstructions: showInstructions,
  );
}

final class AgentListCommand(
  final AgentInventoryOperation _inventory,
  final AgentLifecycleService _lifecycle, {
  GuidedAuthoringService? guided,
}) extends Command {
  this
    : _guided =
          guided ??
          GuidedAuthoringService(
            fileSystem: _lifecycle.fileSystem,
            ask: interactiveGuidedValue,
            confirm: interactiveGuidedConfirmation,
          ),
      super(
        options: [
          _scope,
          _listHarness,
          _listFormat,
          _listCwd,
          _projectRoot,
          _home,
          _claudeConfigDir,
          _codexHome,
          _piAgentDir,
          _geminiDir,
          _readRoots,
          _stateDir,
        ],
        flags: [_verify],
        longDescription:
            'Inventory the native agent definitions visible at project or '
            'user scope across the supported harnesses. Each occurrence is '
            'reported with its harness relationship and its management state: '
            'managed, unmanaged, or ownership-unverified. Use it to discover '
            'what exists before inspecting or managing one entry. The '
            'inventory never executes or probes anything it finds.',
        examples: const [
          DocumentationExample(
            literal: 'agent_resource agent list',
            description: 'Inventory native agent definitions.',
          ),
          DocumentationExample(
            literal: 'agent_resource agent list --format json',
            description: 'Emit agent inventory as JSON.',
          ),
        ],
        exitStatuses: [
          ManualDocs.status1Usage(),
          ManualDocs.status3Incomplete(),
          ManualDocs.status4Refused(),
          ManualDocs.status7Cancelled(),
        ],
        environmentVariables: [
          ...ManualDocs.stateDiscoveryEnvs,
          ...ManualDocs.harnessRootEnvs,
        ],
        seeAlso: [
          ManualDocs.commandRef(['agent']),
          ManualDocs.commandRef(['agent', 'inspect']),
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          ManualDocs.outputContract(
            'Text mode lists discovered agent occurrences and management '
            'states. JSON mode (`--format json`) emits a stable envelope '
            'ordered by harness, scope, and name; when no agents exist, the '
            'collection is an empty array.',
          ),
        ],
      );

  final GuidedAuthoringService _guided;

  static final _scope = ChoiceOption(
    'scope',
    choices: AgentScope.values,
    description: 'Installation scopes to inventory; project is the default.',
  );

  static final _listHarness = ChoiceOption(
    'harness',
    choices: AgentHarness.values,
    description: 'Optional native harness presentation filter.',
  );

  static final _listFormat = ChoiceOption.withDefault(
    'format',
    choices: OutputFormat.values,
    defaultValue: OutputFormat.text,
    description: 'Inventory format.',
  );

  static final _listCwd = FolderPathOption(
    'scan-dir',
    description: 'Scan directory for project discovery and inventory context.',
  );

  static final _projectRoot = FolderPathOption(
    'project-root',
    description: 'Explicit project boundary containing the scan directory.',
  );

  static final _home = FolderPathOption(
    'home',
    description: 'Home directory for user-scope context.',
  );

  static final _claudeConfigDir = FolderPathOption(
    'claude-config-dir',
    description: 'Claude personal configuration directory.',
  );

  static final _codexHome = FolderPathOption(
    'codex-home',
    description: 'Codex home directory.',
  );

  static final _piAgentDir = FolderPathOption(
    'pi-agent-dir',
    description: 'Pi user Agent directory.',
  );

  static final _geminiDir = FolderPathOption(
    'gemini-dir',
    description: 'Antigravity user root; config/agents is its Agent root.',
  );

  static final _readRoots = RepeatableFolderPathOption(
    'read-root',
    description: 'Additional read-only Claude project root.',
  );

  static final _stateDir = FolderPathOption(
    'state-dir',
    description: 'User lifecycle state directory.',
  );

  static const _verify = BooleanFlag(
    'verify',
    description: 'Request managed baseline comparison when available.',
  );

  @override
  String get name => 'list';

  @override
  String get shortDescription => 'Inventory native Agent occurrences.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final options = await resolveInteractiveUserScope(
      fileSystem: _lifecycle.fileSystem,
      interactive:
          valueOf(_listFormat) == OutputFormat.text && _guided.hasTerminal,
      scopeExplicit: valueOf(_scope) != null,
      offerUserScope: () async =>
          (await _guided.valueQuestion?.call(
            'Project context is unavailable. Type user to inventory user scope:',
          ))?.trim() ==
          'user',
      options: LifecycleOptions(
        processWorkingDirectory: _lifecycle.fileSystem.currentDirectory.path,
        environment: Platform.environment,
        scope: valueOf(_scope) == AgentScope.user
            ? LifecycleScope.user
            : LifecycleScope.project,
        cwd: valueOf(_listCwd),
        projectRoot: valueOf(_projectRoot),
        home: valueOf(_home),
        claudeConfigDir: valueOf(_claudeConfigDir),
        codexHome: valueOf(_codexHome),
        piAgentDir: valueOf(_piAgentDir),
        geminiDir: valueOf(_geminiDir),
        readRoots: valueOf(_readRoots) ?? const <String>[],
        stateDir: valueOf(_stateDir),
      ),
    );
    final selectedScope =
        valueOf(_scope) ??
        (options.scope == LifecycleScope.user
            ? AgentScope.user
            : AgentScope.project);
    final report = await _inventory(
      AgentInventoryInput(
        processWorkingDirectory: options.processWorkingDirectory,
        environment: Platform.environment,
        scope: selectedScope,
        harness: valueOf(_listHarness),
        verify: valueOf(_verify),
        cwd: options.cwd,
        projectRoot: options.projectRoot,
        home: valueOf(_home),
        claudeConfigDir: valueOf(_claudeConfigDir),
        codexHome: valueOf(_codexHome),
        piAgentDir: valueOf(_piAgentDir),
        geminiDir: valueOf(_geminiDir),
        readRoots: valueOf(_readRoots) ?? const <String>[],
        stateDir: valueOf(_stateDir),
      ),
      fileSystem: _lifecycle.fileSystem,
    );
    final managed = _lifecycle.managementAware(
      report,
      AgentInventoryInput(
        processWorkingDirectory: options.processWorkingDirectory,
        environment: Platform.environment,
        scope: selectedScope,
        harness: valueOf(_listHarness),
        verify: valueOf(_verify),
        cwd: options.cwd,
        projectRoot: options.projectRoot,
        home: valueOf(_home),
        claudeConfigDir: valueOf(_claudeConfigDir),
        codexHome: valueOf(_codexHome),
        piAgentDir: valueOf(_piAgentDir),
        geminiDir: valueOf(_geminiDir),
        readRoots: valueOf(_readRoots) ?? const <String>[],
        stateDir: valueOf(_stateDir),
      ),
    );
    return switch (valueOf(_listFormat)) {
      OutputFormat.json => jsonEncode(managed.envelope()),
      OutputFormat.text => managed.renderText(),
    };
  }
}
