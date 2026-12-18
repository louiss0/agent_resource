import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'src/diagnostics/app_diagnostics.dart';
import 'plugin_scaffold.dart';
import 'plugin_validate.dart';
import 'src/services/plugin_publication_service.dart';
import 'src/services/plugin_scaffold_setup_service.dart';

/// The `plugin` command group: creation-focused scaffolding and package
/// validation of generic and harness-native plugin envelopes.
final class PluginCommand extends GroupCommand {
  PluginCommand({
    PluginScaffoldCommand? scaffold,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    void Function(int verbosity)? recordVerbosity,
    AppDiagnostics? diagnostics,
  }) : super(
         <Command>[
           scaffold ??
               PluginScaffoldCommand(
                 fileSystem: fileSystem,
                 setup: PluginScaffoldSetupService(fileSystem: fileSystem),
                 publication: PluginPublicationService(fileSystem: fileSystem),
                 recordVerbosity: recordVerbosity,
               ),
           PluginValidateCommand(
             fileSystem: fileSystem,
             recordVerbosity: recordVerbosity,
             diagnostics: diagnostics,
           ),
         ],
         longDescription: '''Plugins are portable packages of skills, agents and MCP servers conforming to the Agent Plugins specification or one harness's native envelope.
Use `plugin scaffold` to author one package through the creation forms or to create deterministic placeholders with --no-interactive, and `plugin validate` to check a package directory against its target shape.
''',
       );

  @override
  String get name => 'plugin';

  @override
  String get shortDescription => 'Create and validate plugin packages.';
}
