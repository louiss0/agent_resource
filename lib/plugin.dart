import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'interactive_prompts.dart';
import 'plugin_scaffold.dart';
import 'plugin_validate.dart';
import 'src/services/plugin_scaffold_service.dart';

/// The `plugin` command group: interactive scaffolding and package
/// validation of portable and harness-native plugin envelopes.
final class PluginCommand extends GroupCommand {
  PluginCommand({
    PluginScaffoldService? scaffold,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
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
           ),
           PluginValidateCommand(fileSystem: fileSystem),
         ],
         longDescription: '''
Create and validate plugin packages.

`plugin scaffold` is the interactive authoring workflow: it asks the
required questions, collects fresh Skills, MCP servers and opt-in metadata,
and reports a read-only plan. `plugin validate` verifies one package
directory against one target shape without writing anything.''',
       );

  @override
  String get name => 'plugin';

  @override
  String get shortDescription => 'Create and validate plugin packages.';
}
