import 'package:mamba/mamba.dart';

import 'conversion_action.dart';
import 'src/services/conversion_coordinator_service.dart';
import 'src/services/conversion_restore_service.dart';

final class ConversionCommand extends GroupCommand {
  ConversionCommand(
    ConversionCoordinator coordinator, {
    ConversionRestoreService? restore,
  }) : super(
         [
           for (final action in ConversionAction.values)
             ConversionActionCommand(coordinator, action, restore: restore),
         ],
         longDescription:
             'Manage recorded conversion transaction evidence for Prompts and '
             'Skills. Use `list` and `inspect` to audit transactions, `recover` '
             'to finish interrupted work, `restore` to invert a completed '
             'conversion, and `cleanup` to prune retained copies.',
       );

  @override
  String get name => 'conversion';

  @override
  String get shortDescription =>
      'List, inspect, recover, or clean conversion evidence.';
}
