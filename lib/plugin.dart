import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'interactive_prompts.dart';
import 'src/diagnostics/app_diagnostics.dart';
import 'plugin_scaffold.dart';
import 'plugin_validate.dart';
import 'src/services/plugin_scaffold_service.dart';

/// The `plugin` command group: interactive scaffolding and package
/// validation of portable and harness-native plugin envelopes.
final class PluginCommand extends GroupCommand {
  PluginCommand({
    PluginScaffoldService? scaffold,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    void Function(int verbosity)? recordVerbosity,
    AppDiagnostics? diagnostics,
  }) : super(
         <Command>[
           PluginScaffoldCommand(
             scaffold ??
                 PluginScaffoldService(
                   fileSystem: fileSystem,
                   ask: interactiveGuidedValue,
                   confirm: interactiveGuidedConfirmation,
                   presentReview: interactivePluginReviewDisclosure,
                 ),
             recordVerbosity: recordVerbosity,
           ),
           PluginValidateCommand(
             fileSystem: fileSystem,
             recordVerbosity: recordVerbosity,
             diagnostics: diagnostics,
           ),
         ],
         longDescription: '''Plugins are portable packages of skills and MCP servers conforming to the Agent Plugins specification.
Use `plugin scaffold` to author one interactively and `plugin validate` to check a package directory against its target shape.
Scaffolding always produces a reviewed plan before anything is written.
''',
       );

  @override
  String get name => 'plugin';

  @override
  String get shortDescription => 'Create and validate plugin packages.';
}
