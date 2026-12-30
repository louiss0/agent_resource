import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'interactive_prompts.dart';

import 'context_inject.dart';
import 'context_read_commands.dart';
import 'src/services/context_injection_service.dart';
import 'src/services/context_template_service.dart';
import 'context_authoring_commands.dart';
import 'src/services/context_template_authoring_service.dart';
import 'context_delete_command.dart';
import 'components/installation_approval.dart';
import 'components/trelis_prompt_session.dart';
import 'src/visualize/instruction_commands.dart';
import 'src/visualize/instruction_document.dart';

/// The singular `context` group for reusable templates and injection.
final class ContextCommand extends GroupCommand {
  ContextCommand({
    ContextTemplateService? contextTemplates,
    ContextInjectionService? contextInjection,
    ContextInjectCommand? inject,
    ContextTemplateAuthoringService? contextAuthoring,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    InstallationApprovalComponent? deleteApproval,
    InstallationApprovalComponent? injectApproval,
    ContextTemplateSelection? templateSelection,
    bool Function()? hasTerminal,
    TrelisPromptSession? promptSession,
    InstructionVisualizationSeam? visualization,
  }) : super(
         _children(
           contextTemplates,
           contextInjection,
           inject,
           contextAuthoring,
           fileSystem,
           deleteApproval,
           injectApproval,
           templateSelection,
           hasTerminal,
           promptSession,
           visualization,
         ),
         longDescription:
             'Context templates are reusable Markdown bodies you inject into '
             'the context files a coding harness reads. Use these commands to '
             'create, edit, list, inspect, and delete templates, and to inject '
             'them where you work. Injecting writes only the harness-native '
             'context file you select.',
       );

  static List<Command> _children(
    ContextTemplateService? contextTemplates,
    ContextInjectionService? contextInjection,
    ContextInjectCommand? inject,
    ContextTemplateAuthoringService? contextAuthoring,
    fslib.FileSystem fileSystem,
    InstallationApprovalComponent? deleteApproval,
    InstallationApprovalComponent? injectApproval,
    ContextTemplateSelection? templateSelection,
    bool Function()? hasTerminal,
    TrelisPromptSession? promptSession,
    InstructionVisualizationSeam? visualization,
  ) {
    final service =
        contextTemplates ?? ContextTemplateService(fileSystem: fileSystem);
    final authoring =
        contextAuthoring ??
        ContextTemplateAuthoringService(
          fileSystem: fileSystem,
          templates: service,
          ask: interactiveGuidedValue,
          select: interactiveContextTemplateSelect,
          confirm: interactiveContextTemplateConfirm,
        );
    return <Command>[
      ContextListCommand(service),
      ContextInspectCommand(
        service,
        selectTemplate: templateSelection,
        hasTerminal: hasTerminal,
      ),
      ContextCreateCommand(authoring),
      ContextEditCommand(authoring),
      ContextDeleteCommand(
        service,
        approval: deleteApproval,
        selectTemplate: templateSelection,
        hasTerminal: hasTerminal,
      ),
      inject ??
          ContextInjectCommand(
            contextInjection ?? ContextInjectionService(fileSystem: fileSystem),
            service,
            selectTemplate: templateSelection,
            hasTerminal: hasTerminal,
            approval: injectApproval,
            promptSession: promptSession,
          ),
      if (visualization != null) ...<Command>[
        InstructionTokensCommand(
          kind: InstructionResourceKind.context,
          groupName: 'context',
          service: visualization.service,
          discovery: visualization.discovery,
          picker: visualization.picker,
          hasTerminal: visualization.hasTerminal,
          fileSystem: fileSystem,
        ),
        InstructionViewCommand(
          kind: InstructionResourceKind.context,
          groupName: 'context',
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
  String get name => 'context';

  @override
  String get shortDescription =>
      'Manage reusable context templates and inject context files.';
}
