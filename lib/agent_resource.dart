import 'dart:io' show stdin, stdout;

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'agent.dart';
import 'authoring.dart';
import 'config.dart';
import 'skill.dart';
import 'support.dart';
import 'transfer.dart';
import 'pack.dart';
import 'prompt.dart';
import 'mcp.dart';
import 'src/diagnostics/app_diagnostics.dart';
import 'src/services/acquisition_service.dart';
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
import 'src/manual_docs.dart';
import 'src/manual_pages.dart';
import 'src/services/skill_lifecycle_service.dart';
import 'src/services/token_visualization_service.dart';
import 'src/transfer/transfer_interaction.dart';
import 'src/visualize/instruction_commands.dart';
import 'src/visualize/instruction_discovery.dart';
import 'src/agent_inventory.dart';

import 'context.dart';
import 'context_inject.dart';
import 'context_read_commands.dart';
import 'plugin.dart';
import 'plugin_scaffold.dart';
import 'src/services/context_injection_service.dart';
import 'src/services/context_template_service.dart';
import 'src/services/context_template_authoring_service.dart';
import 'components/installation_approval.dart';
import 'interactive_prompts.dart';
import 'progress_acquisition_service.dart';

const applicationVersion = String.fromEnvironment(
  'AGENT_RESOURCE_VERSION',
  defaultValue: '0.1.0',
);

const applicationReleaseDate = String.fromEnvironment(
  'AGENT_RESOURCE_RELEASE_DATE',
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
  PluginScaffoldCommand? pluginScaffold,
  TransferInteractiveLane? transferInteractiveLane,
  TransferInteraction? transferInteraction,
  TransferDecisionPrompt? transferDecisionPrompt,
  InstallationApprovalComponent? contextDeleteApproval,
  InstallationApprovalComponent? contextInjectApproval,
  ContextTemplateSelection? contextTemplateSelection,
  TokenVisualizationService? tokenVisualization,
  InstructionDiscoveryService? instructionDiscovery,
  InstructionCandidatePicker? instructionCandidatePicker,
  bool Function()? contextHasTerminal,
  HelpPresentation? helpPresentation,
  Map<String, String>? configurationEnvironment,
  String? configurationOperatingSystem,
}) {
  final executorContext = MambaContext();
  final diagnostics = AppDiagnostics.executor(executorContext);
  final lifecycleState = LifecycleStateService(
    io: LifecycleIO(fs: fileSystem),
    log: diagnostics,
  );
  void recordVerbosity(int verbosity) => executorContext.set(
    AppDiagnostics.diagnosticsVerbosityKey,
    MambaContextInt(verbosity),
  );
  final hasTerminal =
      contextHasTerminal ?? (() => stdin.hasTerminal && stdout.hasTerminal);
  final prompts = createTrelisPromptAdapter(
    diagnostics: diagnostics,
    suppressProgress: () =>
        (executorContext.get(AppDiagnostics.diagnosticsVerbosityKey) ?? 0) > 0,
    hasTerminal: hasTerminal,
  );
  final acquisition = ProgressAcquisitionService(
    delegate: AcquisitionService(fileSystem: fileSystem, log: diagnostics),
    progress: prompts.acquisition,
  );
  final packService =
      packLifecycle ??
      PackLifecycleService.withDependencies(
        fileSystem: fileSystem,
        state: lifecycleState,
        acquisition: acquisition,
        prompts: prompts.packPrompts,
        diagnostics: diagnostics,
      );
  final contextTemplateService =
      contextTemplates ?? ContextTemplateService(fileSystem: fileSystem);
  final contextAuthoringService =
      contextAuthoring ??
      ContextTemplateAuthoringService(
        fileSystem: fileSystem,
        templates: contextTemplateService,
        ask: prompts.guidedValue,
        select: prompts.contextTemplateSelect,
        confirm: prompts.contextTemplateConfirm,
      );
  final guidedService =
      guided ??
      GuidedAuthoringService(
        fileSystem: fileSystem,
        ask: prompts.guidedValue,
        confirm: prompts.confirmation,
        diagnostics: diagnostics,
        state: lifecycleState,
      );
  final skillLifecycleService =
      skillLifecycle ??
      SkillLifecycleService(
        fileSystem: fileSystem,
        log: diagnostics,
        state: lifecycleState,
        acquisition: acquisition,
      );
  final promptReadService =
      promptRead ?? PromptReadService(fileSystem: fileSystem);
  final InstructionVisualizationSeam visualization = (
    service:
        tokenVisualization ?? TokenVisualizationService(fileSystem: fileSystem),
    discovery:
        instructionDiscovery ??
        InstructionDiscoveryService(
          fileSystem: fileSystem,
          skills: skillLifecycleService,
          prompts: promptReadService,
          agents: listNativeAgents,
        ),
    picker: instructionCandidatePicker ?? interactiveInstructionCandidate,
    hasTerminal: hasTerminal,
  );
  return Executor(
    'agent_resource',
    'Manage resources consumed by AI coding harnesses.',
    applicationVersion,
    flags: const [MambaPreparedFlags.verbose],
    context: executorContext,
    helpFormatter: CrtHelpFormatter(
      version: applicationVersion,
      presentation: helpPresentation,
    ),
    manualCommand: ManualCommand(
      date: applicationReleaseDate.isEmpty ? null : applicationReleaseDate,
      source: 'agent_resource $applicationVersion',
      manualTitle: 'Agent Resource Manual',
    ),
    authoredPages: authoredManualPages,
    examples: const [
      DocumentationExample(
        literal: 'agent_resource support --format json',
        description: 'Inspect supported and deferred lifecycle operations.',
      ),
      DocumentationExample(
        literal: 'agent_resource config effective',
        description: 'Show effective preferences and their origins.',
      ),
      DocumentationExample(
        literal: 'agent_resource manual --output-root ./man',
        description: 'Generate the manual reference tree.',
      ),
    ],
    exitStatuses: [
      ManualDocs.status1Usage(),
      ManualDocs.status2Invalid(),
      ManualDocs.status3Incomplete(),
      ManualDocs.status4Refused(),
      ManualDocs.status5Restored(),
      ManualDocs.status6Recovery(),
      ManualDocs.status7Cancelled(),
    ],
    environmentVariables: const [ManualDocs.envNoColor],
    seeAlso: const [
      ManualDocs.configurationRef,
      ManualDocs.stateRef,
      ManualDocs.pluginRef,
      ManualDocs.lifecycleRef,
      ManualDocs.transferRef,
      ManualDocs.exitStatusesRef,
    ],
    longDescription: '''
Manage resources consumed by AI coding harnesses.

Common first tasks:
  Install a Pack or Skill:
    agent_resource pack install <pack-or-path>
  Add an MCP registration:
    agent_resource mcp register --name <svc> --harness claude --scope project
  Inject a Context template:
    agent_resource context inject <name>
  Show effective preferences:
    agent_resource config effective
  Update a managed Skill:
    agent_resource skill update <installation-id>
  Migrate a Skill route:
    agent_resource skill migrate <installation-id> --method canonical
  Inspect recovery actions:
    agent_resource skill recover

Run `agent_resource support` for the supported and deferred lifecycle
operations of every resource, or `agent_resource <group> --help` for the
registered surface of one group.''',
    [
      PromptCommand(
        conversionRecovery ??
            ConversionCoordinator(
              io: LifecycleIO(fs: fileSystem),
              state: lifecycleState,
            ),
        restore:
            conversionRestore ??
            ConversionRestoreService(
              io: LifecycleIO(fs: fileSystem),
              state: lifecycleState,
            ),
        read: promptReadService,
        guided: guidedService,
        fileSystem: fileSystem,
        visualization: visualization,
      ),
      AuthoringCommand(
        authoringRecovery ??
            AuthoringRecoveryService(
              fileSystem: fileSystem,
              state: lifecycleState,
            ),
        drafts: instructionDrafts,
        fileSystem: fileSystem,
      ),
      SkillCommand(
        lifecycle: skillLifecycleService,
        guided: guidedService,
        fileSystem: fileSystem,
        recordVerbosity: recordVerbosity,
        confirmation: prompts.confirmation,
        visualization: visualization,
      ),
      AgentCommand(
        fileSystem: fileSystem,
        lifecycle: agentLifecycle,
        graph: agentGraph,
        parentConfig: parentConfig,
        authoring: agentAuthoring,
        conversion: agentConversion,
        guided: guidedService,
        confirmation: prompts.confirmation,
        visualization: visualization,
      ),
      SupportCommand(),
      TransferCommand(
        state: lifecycleState,
        fileSystem: fileSystem,
        hasTerminal: hasTerminal,
        interactiveLane: transferInteractiveLane,
        interaction: transferInteraction,
        decisionPrompt: transferDecisionPrompt,
        recordVerbosity: recordVerbosity,
      ),
      PackCommand(
        service: packService,
        fileSystem: fileSystem,
        recordVerbosity: recordVerbosity,
        promptSession: prompts.session,
      ),
      ConfigCommand(
        service: packService,
        fileSystem: fileSystem,
        environment: configurationEnvironment,
        operatingSystem: configurationOperatingSystem,
        diagnostics: diagnostics,
      ),
      McpCommand(
        inspection: mcpInspection,
        validation:
            mcpValidation ??
            McpValidationService(fileSystem: fileSystem, log: diagnostics),
        mutation: mcpMutation,
        recovery: mcpRecovery,
        conversion: mcpConversion,
        fileSystem: fileSystem,
        planApproval: prompts.mcpPlanApproval,
        conversionApproval: prompts.mcpConversionApproval,
        diagnostics: diagnostics,
      ),
      ContextCommand(
        contextTemplates: contextTemplateService,
        contextInjection: contextInjection,
        inject: contextInject,
        contextAuthoring: contextAuthoringService,
        fileSystem: fileSystem,
        deleteApproval:
            contextDeleteApproval ??
            InstallationApprovalComponent(session: prompts.session),
        injectApproval:
            contextInjectApproval ??
            InstallationApprovalComponent(session: prompts.session),
        templateSelection:
            contextTemplateSelection ?? prompts.contextTemplateSelect,
        hasTerminal: contextHasTerminal,
        promptSession: prompts.session,
        visualization: visualization,
      ),
      PluginCommand(
        scaffold: pluginScaffold,
        fileSystem: fileSystem,
        recordVerbosity: recordVerbosity,
        diagnostics: diagnostics,
      ),
    ],
  );
}
