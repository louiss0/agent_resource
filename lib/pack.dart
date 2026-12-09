import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'components/trelis_prompt_session.dart';
import 'interactive_prompts.dart';

import 'pack_action.dart';
import 'source.dart';
import 'src/services/pack_lifecycle_service.dart';

final class PackCommand extends GroupCommand {
  new({
    PackLifecycleService? service,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    void Function(int verbosity)? recordVerbosity,
    TrelisPromptSession? promptSession,
  }) : this._(
         service ??
             PackLifecycleService(
               fileSystem: fileSystem,
               prompts: interactivePackPrompts,
             ),
         fileSystem,
         recordVerbosity,
         promptSession,
       );

  PackCommand._(
    PackLifecycleService service,
    fslib.FileSystem fileSystem,
    void Function(int)? recordVerbosity,
    TrelisPromptSession? promptSession,
  ) : super(
        [
          ...packLifecycleCommands(
            PackResourceType.skill,
            service,
            canonical: true,
            fileSystem: fileSystem,
            recordVerbosity: recordVerbosity,
            promptSession: promptSession,
          ),
          PackSourceCommand(
            PackResourceType.skill,
            service,
            canonical: true,
            fileSystem: fileSystem,
          ),
          PackDiscoverCommand(service, fileSystem: fileSystem),
        ],
        longDescription:
            'Packs are configured collections of resources you install as a '
            'unit. Use these commands to install a pack, discover what it '
            'contributes, and manage its source association. Installation '
            'flows through the same reviewed safety machinery as individual '
            'resources.',
      );

  @override
  String get name => 'pack';

  @override
  String get shortDescription =>
      'Manage configured packs of skills and agents.';
}
