import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'agent.dart';
import 'authoring.dart';
import 'config.dart';
import 'skill.dart';
import 'support.dart';
import 'pack.dart';
import 'prompt.dart';
import 'mcp.dart';
import 'src/services/conversion_coordinator_service.dart';
import 'src/services/conversion_restore_service.dart';
import 'src/services/lifecycle_state_service.dart';
import 'src/services/agent_authoring_service.dart';
import 'src/services/agent_conversion_service.dart';
import 'src/services/agent_graph_service.dart';
import 'src/services/agent_lifecycle_service.dart';
import 'src/services/authoring_recovery_service.dart';
import 'src/services/guided_authoring_service.dart';
import 'src/services/instruction_draft_service.dart';
import 'src/services/mcp_conversion_service.dart';
import 'src/services/mcp_inspection_service.dart';
import 'src/services/mcp_mutation_service.dart';
import 'src/services/mcp_recovery_service.dart';
import 'src/services/mcp_validation_service.dart';
import 'src/services/pack_lifecycle_service.dart';
import 'src/services/parent_config_service.dart';
import 'src/services/prompt_read_service.dart';
import 'src/crt_help_formatter.dart';
import 'src/services/skill_lifecycle_service.dart';

import 'context.dart';
import 'context_inject.dart';
import 'context_read_commands.dart';
import 'plugin.dart';
import 'src/services/plugin_scaffold_service.dart';
import 'src/services/context_injection_service.dart';
import 'src/services/context_template_service.dart';
import 'src/services/context_template_authoring_service.dart';
import 'components/installation_approval.dart';
import 'interactive_prompts.dart';

const applicationVersion = String.fromEnvironment(
  'AGENT_RESOURCE_VERSION',
  defaultValue: '0.1.0',
);

/// Creates a fresh executor for the Agent Resource command-line application.
///
/// Keeping composition here lets the production executable and application
/// tests exercise the same metadata and command registration.
Executor createExecutor({
  fslib.FileSystem fileSystem = const local.LocalFileSystem(),
  SkillLifecycleService? skillLifecycle,
  AgentLifecycleService? agentLifecycle,
  AgentGraphService? agentGraph,
  ParentConfigService? parentConfig,
  AgentAuthoringService? agentAuthoring,
  AgentConversionService? agentConversion,
  ConversionCoordinator? conversionRecovery,
  ConversionRestoreService? conversionRestore,
  AuthoringRecoveryService? authoringRecovery,
  InstructionDraftService? instructionDrafts,
  GuidedAuthoringService? guided,
  PromptReadService? promptRead,
  PackLifecycleService? packLifecycle,
  McpInspectionService? mcpInspection,
  McpValidationService? mcpValidation,
  McpMutationService? mcpMutation,
  McpRecoveryService? mcpRecovery,
  McpConversionService? mcpConversion,
  ContextTemplateService? contextTemplates,
  ContextInjectionService? contextInjection,
  ContextInjectCommand? contextInject,
  ContextTemplateAuthoringService? contextAuthoring,
  PluginScaffoldService? pluginScaffold,
  InstallationApprovalComponent? contextDeleteApproval,
  InstallationApprovalComponent? contextInjectApproval,
  ContextTemplateSelection? contextTemplateSelection,
  bool Function()? contextHasTerminal,
  HelpPresentation? helpPresentation,
  Map<String, String>? configurationEnvironment,
  String? configurationOperatingSystem,
}) {
  final guidedService =
      guided ??
      GuidedAuthoringService(
        fileSystem: fileSystem,
        ask: interactiveGuidedValue,
        confirm: interactiveGuidedConfirmation,
      );
  return Executor(
    'agent_resource',
    'Manage resources consumed by AI coding harnesses.',
    applicationVersion,
    helpFormatter: CrtHelpFormatter(
      version: applicationVersion,
      presentation: helpPresentation,
    ),
    longDescription: '''
Manage resources consumed by AI coding harnesses.

Common first tasks:
  Install a Pack or Skill:
    agent-resource pack install <pack-or-path>
  Add an MCP registration:
    agent-resource mcp register --name <svc> --harness claude --scope project
  Inject a Context template:
    agent-resource context inject <name>
  Show effective preferences:
    agent-resource config effective
  Update a managed Skill:
    agent-resource skill update <installation-id>
  Migrate a Skill route:
    agent-resource skill migrate <installation-id> --method canonical
  Inspect recovery actions:
    agent-resource skill recover

Run `agent-resource support` for the supported and deferred lifecycle
operations of every resource, or `agent-resource <group> --help` for the
registered surface of one group.''',
    [
      PromptCommand(
        conversionRecovery ??
            ConversionCoordinator(
              io: LifecycleIO(fs: fileSystem),
              state: LifecycleStateService(io: LifecycleIO(fs: fileSystem)),
            ),
        restore:
            conversionRestore ??
            ConversionRestoreService(
              io: LifecycleIO(fs: fileSystem),
              state: LifecycleStateService(io: LifecycleIO(fs: fileSystem)),
            ),
        read: promptRead,
        guided: guidedService,
        fileSystem: fileSystem,
      ),
      AuthoringCommand(
        authoringRecovery ??
            AuthoringRecoveryService(
              fileSystem: fileSystem,
              state: LifecycleStateService(io: LifecycleIO(fs: fileSystem)),
            ),
        drafts: instructionDrafts,
        fileSystem: fileSystem,
      ),
      SkillCommand(
        lifecycle: skillLifecycle,
        guided: guidedService,
        fileSystem: fileSystem,
      ),
      AgentCommand(
        fileSystem: fileSystem,
        lifecycle: agentLifecycle,
        graph: agentGraph,
        parentConfig: parentConfig,
        authoring: agentAuthoring,
        conversion: agentConversion,
        guided: guidedService,
      ),
      SupportCommand(),
      PackCommand(service: packLifecycle, fileSystem: fileSystem),
      ConfigCommand(
        service: packLifecycle,
        fileSystem: fileSystem,
        environment: configurationEnvironment,
        operatingSystem: configurationOperatingSystem,
      ),
      McpCommand(
        inspection: mcpInspection,
        validation:
            mcpValidation ?? McpValidationService(fileSystem: fileSystem),
        mutation: mcpMutation,
        recovery: mcpRecovery,
        conversion: mcpConversion,
        fileSystem: fileSystem,
      ),
      ContextCommand(
        contextTemplates: contextTemplates,
        contextInjection: contextInjection,
        inject: contextInject,
        contextAuthoring: contextAuthoring,
        fileSystem: fileSystem,
        deleteApproval: contextDeleteApproval,
        injectApproval: contextInjectApproval,
        templateSelection: contextTemplateSelection,
        hasTerminal: contextHasTerminal,
      ),
      PluginCommand(scaffold: pluginScaffold, fileSystem: fileSystem),
    ],
  );
}
