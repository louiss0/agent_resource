import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'pack_action.dart';
import 'src/services/pack_lifecycle_service.dart';

final class PackSourceCommand extends GroupCommand {
  new(
    PackResourceType resourceType,
    PackLifecycleService service, {
    bool canonical = false,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
  }) : super(
         [
           PackActionCommand(
             resourceType,
             PackOperation.sourceAssociate,
             service,
             canonical: canonical,
             fileSystem: fileSystem,
           ),
           PackActionCommand(
             resourceType,
             PackOperation.sourceChange,
             service,
             canonical: canonical,
             fileSystem: fileSystem,
           ),
         ],
         longDescription:
             'Manage the recorded origin source associated with an installed '
             'pack. Use `associate` to link an unmanaged or local installation '
             'to a pack source and `change` to migrate it to a new source.',
       );

  @override
  String get name => 'source';

  @override
  String get shortDescription =>
      'Review Resource origin association or change.';
}
