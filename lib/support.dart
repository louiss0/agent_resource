import 'dart:convert';

import 'package:mamba/mamba.dart';

import 'src/manual_docs.dart';
import 'src/resource_lifecycle_boundaries.dart';

/// The `agent_resource support` command.
///
/// Prints the declared lifecycle boundary matrix for every resource group:
/// which operations are supported, through which registered command, and
/// which are deferred, with the disclosed explanation. The matrix comes from
/// the single boundary contract verified against the command tree.
final class SupportCommand extends Command {
  SupportCommand()
    : super(
        options: [_format],
        longDescription:
            'Report which lifecycle operations each resource group supports '
            'and which are intentionally deferred. Each supported operation '
            'names the command that honours it; each deferred one explains '
            'the boundary. Use it as the map of what the tool can and cannot '
            'do before scripting against it.',
        examples: const [
          DocumentationExample(
            literal: 'agent_resource support',
            description: 'Print the human-readable lifecycle boundary matrix.',
          ),
          DocumentationExample(
            literal: 'agent_resource support --format json',
            description: 'Emit the lifecycle boundary matrix as JSON.',
          ),
        ],
        exitStatuses: [ManualDocs.status1Usage()],
        seeAlso: const [ManualDocs.rootRef, ManualDocs.exitStatusesRef],
        additionalSections: [
          ManualDocs.outputContract(
            'Text mode prints resource groups and their supported or deferred '
            'operations. JSON mode (`--format json`) emits a stable object '
            'describing every registered resource group and operation in '
            'declaration order; empty operation lists are omitted or rendered '
            'as empty arrays rather than null.',
          ),
        ],
      );

  static final _format = ChoiceOption.withDefault(
    'format',
    choices: SupportOutputFormat.values,
    defaultValue: SupportOutputFormat.text,
    description: 'Output format of the support matrix.',
  );

  @override
  String get name => 'support';

  @override
  String get shortDescription =>
      'Report the lifecycle boundary matrix of every resource.';

  @override
  String run(ValueOf valueOf, List<String> args) {
    return switch (valueOf(_format)) {
      SupportOutputFormat.json => jsonEncode(supportMatrixJson()),
      SupportOutputFormat.text => renderSupportMatrixText(),
    };
  }
}

/// The supported output formats of `agent-resource support`.
enum SupportOutputFormat {
  text('text'),
  json('json');

  const SupportOutputFormat(this.wireName);

  /// The wire spelling of the format.
  final String wireName;
}
