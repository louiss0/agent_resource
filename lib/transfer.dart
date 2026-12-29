import 'dart:io' show Platform;

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'src/harness/harness_catalog.dart';
import 'src/plugin/interaction/noctua_form_session_adapter.dart';
import 'src/services/lifecycle_state_service.dart';
import 'src/manual_docs.dart';
import 'src/transfer/transfer_coordinator.dart';
import 'src/transfer/transfer_discovery.dart';
import 'src/transfer/transfer_interaction.dart';
import 'src/transfer/transfer_interactive_form.dart';
import 'src/transfer/transfer_occurrence.dart';
import 'src/transfer/transfer_orchestration_service.dart';
import 'src/transfer/transfer_profile.dart';
import 'src/transfer/transfer_recovery_coordinator.dart';
import 'src/transfer/transfer_report.dart';
import 'src/transfer/transfer_request.dart';

/// A composition callback for the terminal transfer board.
typedef TransferInteractiveLane = Future<List<TransferMoveRequest>?> Function(
  TransferInventory inventory,
);

/// The visibility filter of the transfer board.
///
/// Filtering changes only which occurrences the board displays; discovery
/// still covers both user and project scopes.
enum TransferBoardScope { all, user, project }

final _boardScope = ChoiceOption.withDefault(
  'scope',
  choices: TransferBoardScope.values,
  defaultValue: TransferBoardScope.all,
  description: 'Scope visible on the transfer board.',
);

const String _legacyMoveMessage =
    'The modal --move occurrence interface was removed. Use '
    '`agent_resource transfer <skill|prompt|agent|mcp> --name <name> '
    '--from <harness> --from-scope <scope> --to <harness> '
    '--to-scope <scope>` instead.';
const String _legacyVersionMessage =
    'Harness versions are not accepted; transfer profiles target the latest '
    'official documentation baseline. Remove --harness-version.';
const String _legacyRecoveryMessage =
    'Use `agent_resource transfer recovery <list|inspect|rollback|complete>` '
    'instead of the removed --recovery flag.';
const String _legacyApplyMessage =
    'Direct transfer applies immediately once inputs are sufficient and has '
    'no --apply or --yes. Use --dry-run for a read-only rehearsal.';
const String _legacyInteractiveMessage =
    'The transfer board is bare `agent_resource transfer`. Direct commands '
    'prompt only on a TTY for missing conversion decisions.';
const String _legacyUnattendedMessage =
    'The inventory-oriented bare --unattended mode was removed. Use a direct '
    'transfer subcommand with --unattended or --dry-run.';

final class _TransferContextInputs {
  final _format = ChoiceOption.withDefault(
    'format',
    choices: TransferOutputFormat.values,
    defaultValue: TransferOutputFormat.text,
    description: 'Report output format.',
  );
  final _operationDir = FolderPathOption(
    'operation-dir',
    description: 'Directory used to resolve operation and project context.',
  );
  final _projectRoot = FolderPathOption('project-root');
  final _home = FolderPathOption('home');
  final _claudeConfigDir = FolderPathOption('claude-config-dir');
  final _codexHome = FolderPathOption('codex-home');
  final _piAgentDir = FolderPathOption('pi-agent-dir');
  final _geminiDir = FolderPathOption('gemini-dir');
  final _stateDir = FolderPathOption('state-dir');

  List<Option<Object?>> get options => <Option<Object?>>[
    _format,
    _operationDir,
    _projectRoot,
    _home,
    _claudeConfigDir,
    _codexHome,
    _piAgentDir,
    _geminiDir,
    _stateDir,
  ];

  TransferOutputFormat format(ValueOf valueOf) => valueOf(_format);

  LifecycleOptions lifecycleOptions(ValueOf valueOf, fslib.FileSystem fs) =>
      LifecycleOptions(
        processWorkingDirectory: fs.currentDirectory.path,
        environment: Map<String, String>.unmodifiable(Platform.environment),
        cwd: valueOf(_operationDir),
        projectRoot: valueOf(_projectRoot),
        home: valueOf(_home),
        claudeConfigDir: valueOf(_claudeConfigDir),
        codexHome: valueOf(_codexHome),
        piAgentDir: valueOf(_piAgentDir),
        geminiDir: valueOf(_geminiDir),
        stateDir: valueOf(_stateDir),
      );
}

final class _LegacyInputs {
  final _move = RepeatableStringOption(
    'move',
    hidden: true,
    description: 'Removed modal occurrence-id move interface.',
  );
  final _harnessVersion = RepeatableStringOption(
    'harness-version',
    hidden: true,
    description: 'Removed harness-version input.',
  );
  final _recovery = StringOption(
    'recovery',
    hidden: true,
    description: 'Removed modal recovery interface.',
  );
  final _apply = BooleanFlag(
    'apply',
    hidden: true,
    description: 'Removed modal apply flag.',
  );
  final _interactive = BooleanFlag(
    'interactive',
    hidden: true,
    description: 'Removed modal interactive flag.',
  );

  List<Option<Object?>> get options => <Option<Object?>>[
    _move,
    _harnessVersion,
    _recovery,
  ];

  List<Flag<Object?>> get flags => <Flag<Object?>>[_apply, _interactive];

  String? legacyFlag(ValueOf valueOf) {
    if ((valueOf(_move) ?? const <String>[]).isNotEmpty) {
      return _legacyMoveMessage;
    }
    if ((valueOf(_harnessVersion) ?? const <String>[]).isNotEmpty) {
      return _legacyVersionMessage;
    }
    if (valueOf(_recovery) != null) return _legacyRecoveryMessage;
    if (valueOf(_apply)) return _legacyApplyMessage;
    if (valueOf(_interactive)) return _legacyInteractiveMessage;
    return null;
  }
}

final class _TransferDirectInputs {
  _TransferDirectInputs() {
    context = _TransferContextInputs();
    legacy = _LegacyInputs();
  }

  late final _TransferContextInputs context;
  late final _LegacyInputs legacy;

  final _name = RepeatableStringOption(
    'name',
    regex: RegExp(r'.+'),
    description: 'Logical resource name; repeat for a same-kind batch.',
  );
  final _from = ChoiceOption(
    'from',
    choices: HarnessId.values,
    description: 'Explicit source harness.',
  );
  final _fromScope = ChoiceOption(
    'from-scope',
    choices: TransferScope.values,
    description: 'Explicit source scope.',
  );
  final _to = ChoiceOption(
    'to',
    choices: HarnessId.values,
    description: 'Explicit destination harness.',
  );
  final _toScope = ChoiceOption(
    'to-scope',
    choices: TransferScope.values,
    description: 'Explicit destination scope.',
  );
  final _as = ChoiceOption(
    'as',
    choices: const <TransferResourceKind>[
      TransferResourceKind.skill,
      TransferResourceKind.prompt,
      TransferResourceKind.agent,
    ],
    description: 'Resulting resource kind; omitted preserves the source kind.',
  );
  final _model = StringOption(
    'model',
    regex: RegExp(r'.+'),
    description: 'Target Agent model replacement.',
  );
  final _tools = RepeatableStringOption(
    'tools',
    regex: RegExp(r'.+'),
    description: 'Target Agent tool; repeat for each tool.',
  );
  final _effort = StringOption(
    'effort',
    regex: RegExp(r'.+'),
    description: 'Target Agent reasoning effort replacement.',
  );
  final _set = RepeatableStringOption(
    'set',
    regex: RegExp(r'.+'),
    description: 'Target-native field as <field>=<json-value>.',
  );
  final _decision = RepeatableStringOption(
    'decision',
    regex: RegExp(r'.+'),
    description: 'Conversion decision such as omit:field or map:field.',
  );
  final _reference = RepeatableStringOption(
    'reference',
    regex: RegExp(r'.+'),
    description: 'Reference mapping <kind>:<source>=<target>.',
  );
  final _omitField = RepeatableStringOption(
    'omit-field',
    regex: RegExp(r'.+'),
    description: 'MCP source field to omit explicitly.',
  );
  final _dryRun = BooleanFlag(
    'dry-run',
    description: 'Validate the exact transfer without writing.',
  );
  final _unattended = BooleanFlag(
    'unattended',
    description: 'Never prompt for missing conversion decisions.',
  );

  List<Option<Object?>> get options => <Option<Object?>>[
    ...context.options,
    ...legacy.options,
    _name,
    _from,
    _fromScope,
    _to,
    _toScope,
    _as,
    _model,
    _tools,
    _effort,
    _set,
    _decision,
    _reference,
    _omitField,
  ];

  List<Flag<Object?>> get flags => <Flag<Object?>>[
    ...legacy.flags,
    _dryRun,
    _unattended,
  ];
}

/// The expanded `transfer` command group.
///
/// Bare `transfer` opens the board. Direct subcommands (`skill`, `prompt`,
/// `agent`, `mcp`) transfer by logical name and explicit selectors. Recovery
/// is a visible subcommand hierarchy.
final class TransferCommand extends GroupCommand {
  factory TransferCommand({
    required LifecycleStateService state,
    TransferInteractiveLane? interactiveLane,
    bool Function()? hasTerminal,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    TransferInteraction? interaction,
    TransferDecisionPrompt? decisionPrompt,
    void Function(int)? recordVerbosity,
  }) {
    final context = _TransferContextInputs();
    final legacy = _LegacyInputs();
    final legacyUnattended = BooleanFlag(
      'unattended',
      hidden: true,
      description: 'Removed inventory-oriented unattended mode.',
    );
    final resolvedInteraction =
        interaction ??
        ConsoleTransferInteraction(
          hasTerminal: hasTerminal ?? (() => false),
          prompt: decisionPrompt,
        );
    final children = <Command>[
      for (final kind in const <TransferResourceKind>[
        TransferResourceKind.skill,
        TransferResourceKind.prompt,
        TransferResourceKind.agent,
        TransferResourceKind.mcp,
      ])
        TransferDirectCommand(
          kind: kind,
          state: state,
          fileSystem: fileSystem,
          interaction: resolvedInteraction,
        ),
      TransferRecoveryCommand(state: state, fileSystem: fileSystem),
    ];
    return TransferCommand._(
      resolvedInteraction,
      state: state,
      interactiveLane: interactiveLane,
      hasTerminal: hasTerminal,
      fileSystem: fileSystem,
      context: context,
      legacy: legacy,
      legacyUnattended: legacyUnattended,
      children: children,
    );
  }

  TransferCommand._(
    this._interaction, {
    required LifecycleStateService state,
    required TransferInteractiveLane? interactiveLane,
    required bool Function()? hasTerminal,
    required fslib.FileSystem fileSystem,
    required _TransferContextInputs context,
    required _LegacyInputs legacy,
    required BooleanFlag legacyUnattended,
    required List<Command> children,
  }) : _state = state,
       _interactiveLane = interactiveLane,
       _hasTerminal = hasTerminal,
       _fileSystem = fileSystem,
       _context = context,
       _legacy = legacy,
       _legacyUnattended = legacyUnattended,
       super(
         children,
         options: <Option<Object?>>[
           ...context.options,
           ...legacy.options,
           _boardScope,
         ],
         flags: <Flag<Object?>>[...legacy.flags, legacyUnattended],
         longDescription:
             'Transfer Skills, Prompts, Agents, and MCP registrations between '
             'harnesses and scopes. Bare `transfer` opens the interactive '
             'board. Direct subcommands select resources by logical --name '
             'plus explicit source and destination harness/scope selectors, '
             'apply immediately when inputs are sufficient, and retain '
             '--dry-run for a read-only rehearsal.',
       );

  final LifecycleStateService _state;
  final TransferInteractiveLane? _interactiveLane;
  final bool Function()? _hasTerminal;
  final fslib.FileSystem _fileSystem;
  final _TransferContextInputs _context;
  final _LegacyInputs _legacy;
  final BooleanFlag _legacyUnattended;
  final TransferInteraction _interaction;

  @override
  String get name => 'transfer';

  @override
  String get shortDescription =>
      'Transfer Skills, Prompts, Agents, and MCP registrations.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final legacy = _legacy.legacyFlag(valueOf);
    if (legacy != null) {
      throw MambaException(legacy, exitCode: 4);
    }
    if (valueOf(_legacyUnattended)) {
      throw MambaException(_legacyUnattendedMessage, exitCode: 4);
    }
    final options = _context.lifecycleOptions(valueOf, _fileSystem);
    final discovery = TransferDiscoveryService(state: _state, fs: _fileSystem);
    final inventory = await discovery.discover(
      TransferDiscoveryInput(options: options),
    );
    final visibleInventory = _filterInventory(inventory, valueOf(_boardScope));
    final lane = _interactiveLane;
    final selected = lane != null
        ? await lane(visibleInventory)
        : await _defaultInteractiveLane(visibleInventory, options);
    if (selected == null) {
      throw MambaException('Transfer cancelled.', exitCode: 7);
    }
    if (selected.isEmpty) {
      throw MambaException(
        'No occurrences were moved; live state is unchanged.',
        exitCode: 7,
      );
    }
    final views = <String, TransferOccurrenceView>{
      for (final view in inventory.occurrences) view.occurrenceId: view,
    };
    final byKind = <TransferResourceKind, List<TransferMoveRequest>>{};
    for (final request in selected) {
      final view = views[request.occurrenceId];
      if (view == null) {
        throw MambaException(
          'The selected transfer occurrence is no longer in the inventory.',
          exitCode: 4,
        );
      }
      byKind.putIfAbsent(view.kind, () => <TransferMoveRequest>[]).add(request);
    }
    final committed = <String>[];
    for (final entry in byKind.entries) {
      final targetsAgent = entry.value.any(
        (request) =>
            TransferNamespace.parse(request.destinationNamespace)?.kind ==
            TransferResourceKind.agent,
      );
      if ((entry.key == TransferResourceKind.skill ||
              entry.key == TransferResourceKind.prompt) &&
          !targetsAgent) {
        final service = TransferOrchestrationService(
          state: _state,
          options: options,
          fs: _fileSystem,
        );
        final result = await service.commitRequests(entry.value);
        if (!result.committed) {
          throw MambaException(
            'The transfer plan is not ready: '
            '${result.plan.blocks.map((b) => b.code).join(', ')}.',
            exitCode: 4,
          );
        }
        committed.add(result.transaction!.transactionId);
        continue;
      }
      for (final request in entry.value) {
        final view = views[request.occurrenceId]!;
        final namespace = TransferNamespace.parse(request.destinationNamespace);
        if (namespace == null) {
          throw MambaException(
            'The selected destination namespace is invalid.',
            exitCode: 4,
          );
        }
        final coordinator = TransferCoordinator(
          state: _state,
          options: options,
          fs: _fileSystem,
          interaction: _interaction,
        );
        final report = await coordinator.execute(
          TransferRequest(
            sourceKind: view.kind,
            names: <String>[view.name],
            from: view.harness,
            fromScope: TransferScope.fromWire(view.scope.name),
            to: namespace.harness,
            toScope: TransferScope.fromWire(namespace.scope.name),
            asKind: view.kind == TransferResourceKind.mcp
                ? null
                : namespace.kind,
            agent: request.agent,
            omitFields: request.omitFields,
          ),
        );
        if (report.failed) {
          throw MambaException(
            renderTransferReport(report, TransferOutputFormat.text),
            exitCode: 4,
          );
        }
        final id = report.data['transactionId'];
        if (id is String) committed.add(id);
        if (id is List) committed.addAll(id.whereType<String>());
      }
    }
    return 'Transfer committed (${committed.join(', ')}).';
  }

  TransferInventory _filterInventory(
    TransferInventory inventory,
    TransferBoardScope scope,
  ) {
    if (scope == TransferBoardScope.all) return inventory;
    final selected = scope == TransferBoardScope.user
        ? LifecycleScope.user
        : LifecycleScope.project;
    return TransferInventory(
      occurrences: <TransferOccurrenceView>[
        for (final occurrence in inventory.occurrences)
          if (occurrence.scope == selected) occurrence,
      ],
      namespaces: inventory.namespaces,
      coverage: <String, Object?>{
        ...inventory.coverage,
        'visibleScope': selected.name,
      },
    );
  }

  Future<List<TransferMoveRequest>?> _defaultInteractiveLane(
    TransferInventory inventory,
    LifecycleOptions options,
  ) async {
    final formAdapter = NoctuaFormSessionAdapter(hasTerminal: _hasTerminal);
    final forms = TransferInteractiveForm(forms: formAdapter);
    final selection = await forms.run(inventory);
    if (!selection.isComplete) return null;
    final selected = selection.value ?? const <TransferMoveRequest>[];
    if (selected.isEmpty) return selected;

    final views = <String, TransferOccurrenceView>{
      for (final view in inventory.occurrences) view.occurrenceId: view,
    };
    final prepared = <TransferMoveRequest>[];
    final partition = <String>[];
    final decisions = <String>{};
    final validationDiagnostics = <String>[];
    final credentialDisclosures = <String>{};
    final transactionBoundaries = <String, int>{};

    void collectDecisions(Object? node, Set<String> output) {
      if (node is Map) {
        final decision = node['decision'];
        if (decision is String &&
            RegExp(r'^(omit|map|inherit|widen|reference|field):')
                .hasMatch(decision)) {
          output.add(decision);
        }
        for (final value in node.values) {
          collectDecisions(value, output);
        }
      } else if (node is List) {
        for (final value in node) {
          collectDecisions(value, output);
        }
      }
    }

    void collectRefusedMcpFields(Object? node, Set<String> output) {
      if (node is Map) {
        final sourcePath = node['sourcePath'];
        if (sourcePath is String && node['outcome'] == 'refused') {
          output.add(sourcePath);
        }
        for (final value in node.values) {
          collectRefusedMcpFields(value, output);
        }
      } else if (node is List) {
        for (final value in node) {
          collectRefusedMcpFields(value, output);
        }
      }
    }

    bool containsCredentialDisclosure(Object? node) {
      if (node is Map) {
        if (node['reauthenticationRequired'] == true ||
            node['code'] == 'REAUTHENTICATION_MAY_BE_REQUIRED') {
          return true;
        }
        final refusals = node['credentialRefusals'];
        if (refusals is List && refusals.isNotEmpty) return true;
        return node.values.any(containsCredentialDisclosure);
      }
      if (node is List) return node.any(containsCredentialDisclosure);
      return false;
    }

    TransferAgentInputs mergeAgentDecisions(
      TransferAgentInputs inputs,
      Iterable<String> additional,
    ) => TransferAgentInputs(
      model: inputs.model,
      tools: inputs.tools,
      effort: inputs.effort,
      sets: inputs.sets,
      decisions: <String>{...inputs.decisions, ...additional}.toList()..sort(),
      references: inputs.references,
    );

    for (final move in selected) {
      final view = views[move.occurrenceId];
      if (view == null) {
        throw MambaException(
          'The selected transfer occurrence is no longer in the inventory.',
          exitCode: 4,
        );
      }
      final namespace = TransferNamespace.parse(move.destinationNamespace);
      if (namespace == null) {
        throw MambaException(
          'The selected destination namespace is invalid.',
          exitCode: 4,
        );
      }
      final coordinator = TransferCoordinator(
        state: _state,
        options: options,
        fs: _fileSystem,
        interaction: _interaction,
      );
      var reviewedOmitFields = move.omitFields;
      TransferRequest previewRequest() => TransferRequest(
        sourceKind: view.kind,
        names: <String>[view.name],
        from: view.harness,
        fromScope: TransferScope.fromWire(view.scope.name),
        to: namespace.harness,
        toScope: TransferScope.fromWire(namespace.scope.name),
        asKind: view.kind == TransferResourceKind.mcp ? null : namespace.kind,
        agent: move.agent,
        omitFields: reviewedOmitFields,
        dryRun: true,
      );
      var preview = await coordinator.execute(previewRequest());
      final isMcp = view.kind == TransferResourceKind.mcp;
      for (
        var attempt = 0;
        preview.failed && isMcp && attempt < 12;
        attempt++
      ) {
        final refused = <String>{};
        collectRefusedMcpFields(preview.envelope(), refused);
        final missing = refused
            .where((field) => !reviewedOmitFields.contains(field))
            .toList();
        if (missing.isEmpty) break;
        for (final field in missing) {
          final answer = await requireTransferDecision(
            field: field,
            prompt:
                'MCP field $field has no target equivalent. Type '
                'omit:$field to omit it:',
            interaction: _interaction,
            nonInteractive: false,
            command: 'transfer mcp',
          );
          final normalized = answer.trim();
          final lower = normalized.toLowerCase();
          if (lower != 'omit:$field'.toLowerCase() &&
              lower != 'omit' &&
              lower != 'o' &&
              lower != 'yes' &&
              lower != 'y') {
            throw MambaException(
              'MCP field $field requires an explicit omission decision.',
              exitCode: 4,
            );
          }
          reviewedOmitFields = <String>{...reviewedOmitFields, field}.toList()
            ..sort();
        }
        preview = await coordinator.execute(previewRequest());
      }
      if (preview.failed) {
        throw MambaException(
          'Transfer review failed before submission.\n'
          '${renderTransferReport(preview, TransferOutputFormat.text)}',
          exitCode: 4,
        );
      }
      final envelope = preview.envelope();
      final foundDecisions = <String>{};
      collectDecisions(envelope, foundDecisions);
      decisions.addAll(foundDecisions);
      final diagnosticValue = envelope['diagnostics'];
      if (diagnosticValue is List) {
        for (final raw in diagnosticValue) {
          if (raw is! Map) continue;
          final code = raw['code'] ?? 'DIAGNOSTIC';
          final severity = raw['severity'] ?? 'info';
          final message = raw['message'] ?? 'See the transfer report.';
          validationDiagnostics.add('$severity $code: $message');
        }
      }
      if (containsCredentialDisclosure(envelope)) {
        credentialDisclosures.add(
          '${view.name}: re-authentication or manual credential configuration '
          'may be required at the target harness.',
        );
      }

      final involvesAgent =
          view.kind == TransferResourceKind.agent ||
          namespace.kind == TransferResourceKind.agent;
      if (isMcp) {
        reviewedOmitFields = <String>{
          ...reviewedOmitFields,
          for (final decision in foundDecisions)
            if (decision.startsWith('omit:'))
              decision.substring('omit:'.length),
        }.toList()..sort();
      }
      prepared.add(
        TransferMoveRequest(
          occurrenceId: move.occurrenceId,
          destinationNamespace: move.destinationNamespace,
          agent: involvesAgent
              ? mergeAgentDecisions(move.agent, foundDecisions)
              : move.agent,
          omitFields: reviewedOmitFields,
        ),
      );
      partition.add(
        '${view.kind.name}/${view.name} -> ${move.destinationNamespace}',
      );
      final boundary = isMcp ? 'mcp' : view.kind.name;
      transactionBoundaries[boundary] =
          (transactionBoundaries[boundary] ?? 0) + 1;
    }

    final reviewValues = <String, Object?>{
      'Transfer partition': List<String>.unmodifiable(partition),
      'Transaction boundaries': <String>[
        for (final entry in transactionBoundaries.entries)
          '${entry.key}: ${entry.value} request(s); independent all-or-nothing transaction',
      ],
      'Conversion decisions': decisions.isEmpty
          ? const <String>['none required']
          : (decisions.toList()..sort()),
      'Validation diagnostics': validationDiagnostics.isEmpty
          ? const <String>['none']
          : List<String>.unmodifiable(validationDiagnostics),
      'MCP credential disclosures': credentialDisclosures.isEmpty
          ? const <String>['none']
          : (credentialDisclosures.toList()..sort()),
      'Transaction consequences': const <String>[
        'Targets are written only after this submit confirmation.',
        'Sources are retired in their kind-specific transfer transaction.',
        'MCP registrations remain separate from Skill, Prompt, and Agent '
            'transfers.',
      ],
    };
    final confirmation = await TransferReviewForm(values: reviewValues)
        .run(formAdapter);
    if (!confirmation.isComplete || confirmation.value != true) return null;
    return List<TransferMoveRequest>.unmodifiable(prepared);
  }
}

/// One direct transfer subcommand for a named source kind.
final class TransferDirectCommand extends Command {
  TransferDirectCommand({
    required TransferResourceKind kind,
    required LifecycleStateService state,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    TransferInteraction interaction = const UnavailableTransferInteraction(),
  }) : this._(
         kind: kind,
         state: state,
         fileSystem: fileSystem,
         interaction: interaction,
         inputs: _TransferDirectInputs(),
       );

  TransferDirectCommand._({
    required this.kind,
    required LifecycleStateService state,
    required fslib.FileSystem fileSystem,
    required TransferInteraction interaction,
    required _TransferDirectInputs inputs,
  }) : _state = state,
       _fileSystem = fileSystem,
       _interaction = interaction,
       _inputs = inputs,
       super(
         options: inputs.options,
         flags: inputs.flags,
         longDescription:
             'Transfer ${kind.name} resources by logical name and explicit '
             'source/destination harness and scope selectors. Inputs apply '
             'immediately when sufficient; --dry-run is read-only, '
             '--unattended never prompts, and JSON output is noninteractive.',
         examples: [
           DocumentationExample(
             literal:
                 'agent_resource transfer ${kind.name} --name example '
                 '--from claude --from-scope project --to codex '
                 '--to-scope project --dry-run',
             description:
                 'Preview transferring a ${kind.name} between harnesses.',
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
         environmentVariables: [
           ...ManualDocs.stateDiscoveryEnvs,
           ...ManualDocs.harnessRootEnvs,
         ],
         seeAlso: [
           ManualDocs.transferRef,
           ManualDocs.commandRef(['transfer']),
           ManualDocs.commandRef(['transfer', 'recovery']),
           ManualDocs.lifecycleRef,
           ManualDocs.exitStatusesRef,
         ],
         additionalSections: [
           ManualDocs.reviewAndSafety(
             'Validates all names, harnesses, scopes, and conversion rules '
             'before reading or writing. Use `--dry-run` to preview without '
             'mutating native files.',
           ),
           ManualDocs.interaction(
             'Prompts for missing conversion or omission decisions in '
             'interactive sessions. Cancelling exits with status 7 without '
             'mutating files. Pass `--unattended` or `--format json` for '
             'noninteractive runs.',
           ),
           ManualDocs.stateAndRecovery(
             'Records transfer transaction evidence under the state root. '
             'Interrupted or invalid evidence exits with status 6 and must be '
             'resolved with `transfer recovery`.',
           ),
         ],
       );

  final TransferResourceKind kind;
  final LifecycleStateService _state;
  final fslib.FileSystem _fileSystem;
  final TransferInteraction _interaction;
  final _TransferDirectInputs _inputs;

  @override
  String get name => kind.name;

  @override
  String get shortDescription =>
      'Transfer ${kind.name} resources between harnesses and scopes.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final legacy = _inputs.legacy.legacyFlag(valueOf);
    if (legacy != null) {
      throw MambaException(legacy, exitCode: 4);
    }
    final format = _inputs.context.format(valueOf);
    final options = _inputs.context.lifecycleOptions(valueOf, _fileSystem);
    final names = valueOf(_inputs._name) ?? const <String>[];
    final from = valueOf(_inputs._from);
    final fromScope = valueOf(_inputs._fromScope);
    final to = valueOf(_inputs._to);
    final toScope = valueOf(_inputs._toScope);
    if (names.isEmpty ||
        from == null ||
        fromScope == null ||
        to == null ||
        toScope == null) {
      throw MambaException(
        'Direct transfer requires --name, --from, --from-scope, --to, and '
        '--to-scope.',
        exitCode: 1,
      );
    }
    final request = TransferRequest(
      sourceKind: kind,
      names: names,
      from: from,
      fromScope: fromScope,
      to: to,
      toScope: toScope,
      asKind: valueOf(_inputs._as),
      agent: TransferAgentInputs(
        model: valueOf(_inputs._model),
        tools: valueOf(_inputs._tools) ?? const <String>[],
        effort: valueOf(_inputs._effort),
        sets: TransferAgentInputs.parseSets(
          valueOf(_inputs._set) ?? const <String>[],
        ),
        decisions: valueOf(_inputs._decision) ?? const <String>[],
        references: TransferAgentInputs.parseReferences(
          valueOf(_inputs._reference) ?? const <String>[],
        ),
      ),
      omitFields: valueOf(_inputs._omitField) ?? const <String>[],
      dryRun: valueOf(_inputs._dryRun),
      unattended: valueOf(_inputs._unattended),
      json: format == TransferOutputFormat.json,
    );
    final interaction = request.nonInteractive
        ? const UnavailableTransferInteraction()
        : _interaction;
    final coordinator = TransferCoordinator(
      state: _state,
      options: options,
      fs: _fileSystem,
      interaction: interaction,
    );
    final report = await coordinator.execute(request);
    final rendered = renderTransferReport(report, format);
    if (report.failed) {
      throw MambaException(
        rendered,
        exitCode: report.outcome == 'blocked' ? 4 : 2,
      );
    }
    return rendered;
  }
}

/// The visible recovery command hierarchy.
final class TransferRecoveryCommand extends GroupCommand {
  TransferRecoveryCommand({
    required LifecycleStateService state,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
  }) : super(
         <Command>[
           TransferRecoveryListCommand(state: state, fileSystem: fileSystem),
           TransferRecoveryInspectCommand(state: state, fileSystem: fileSystem),
           TransferRecoveryRollbackCommand(
             state: state,
             fileSystem: fileSystem,
           ),
           TransferRecoveryCompleteCommand(
             state: state,
             fileSystem: fileSystem,
           ),
         ],
         longDescription:
             'List, inspect, roll back, or complete interrupted transfers. '
             '`list` and `inspect` are read-only. `rollback` and `complete` '
             'build a fresh reviewed plan and mutate only when --apply is '
             'present.',
       );

  @override
  String get name => 'recovery';

  @override
  String get shortDescription =>
      'List, inspect, roll back, or complete transfer evidence.';
}

TransferRecoveryCoordinator _recovery(
  LifecycleStateService state,
  fslib.FileSystem fs,
  LifecycleOptions options,
) => TransferRecoveryCoordinator(state: state, options: options, fs: fs);

final class TransferRecoveryListCommand extends Command {
  factory TransferRecoveryListCommand({
    required LifecycleStateService state,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
  }) {
    final context = _TransferContextInputs();
    return TransferRecoveryListCommand._(state, fileSystem, context);
  }

  TransferRecoveryListCommand._(
    this._state,
    this._fileSystem,
    _TransferContextInputs context,
  ) : _context = context,
      super(
        options: context.options,
        longDescription:
            'List retained transfer evidence across every resource kind. '
            'Read-only.',
        examples: const [
          DocumentationExample(
            literal: 'agent_resource transfer recovery list',
            description: 'List retained transfer recovery transactions.',
          ),
          DocumentationExample(
            literal: 'agent_resource transfer recovery list --format json',
            description: 'Emit transfer recovery transactions as JSON.',
          ),
        ],
        exitStatuses: [ManualDocs.status1Usage(), ManualDocs.status6Recovery()],
        environmentVariables: [
          ...ManualDocs.stateDiscoveryEnvs,
          ...ManualDocs.harnessRootEnvs,
        ],
        seeAlso: [
          ManualDocs.transferRef,
          ManualDocs.commandRef(['transfer', 'recovery']),
          ManualDocs.stateRef,
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          ManualDocs.outputContract(
            'Text mode prints retained transaction summaries. JSON mode '
            '(`--format json`) emits a stable envelope ordered by transaction '
            'identifier; when none exist, the list is an empty array.',
          ),
          ManualDocs.stateAndRecovery(
            'Reads redacted transfer transaction evidence under the selected '
            'state root without modifying state.',
          ),
        ],
      );

  final LifecycleStateService _state;
  final fslib.FileSystem _fileSystem;
  final _TransferContextInputs _context;

  @override
  String get name => 'list';

  @override
  String get shortDescription => 'List transfer recovery evidence.';

  @override
  String run(ValueOf valueOf, List<String> args) {
    final options = _context.lifecycleOptions(valueOf, _fileSystem);
    final report = _recovery(_state, _fileSystem, options).list();
    return renderTransferReport(report, _context.format(valueOf));
  }
}

final class TransferRecoveryInspectCommand extends Command {
  factory TransferRecoveryInspectCommand({
    required LifecycleStateService state,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
  }) {
    final context = _TransferContextInputs();
    final transactionId = StringOption.required(
      'transaction-id',
      regex: RegExp(r'^trx_[a-f0-9]{24}$'),
      description: 'Transfer transaction identity to inspect.',
    );
    return TransferRecoveryInspectCommand._(
      state,
      fileSystem,
      context,
      transactionId,
    );
  }

  TransferRecoveryInspectCommand._(
    this._state,
    this._fileSystem,
    this._context,
    RequiredOption<String> transactionId,
  ) : _transactionId = transactionId,
      super(
        options: <Option<Object?>>[..._context.options, transactionId],
        longDescription:
            'Inspect one retained transfer transaction and its redacted '
            'recovery evidence. Read-only.',
        examples: const [
          DocumentationExample(
            literal:
                'agent_resource transfer recovery inspect '
                '--transaction-id trx_0123456789abcdef01234567',
            description: 'Inspect one transfer transaction.',
          ),
        ],
        exitStatuses: [
          ManualDocs.status1Usage(),
          ManualDocs.status4Refused(),
          ManualDocs.status6Recovery(),
        ],
        environmentVariables: [
          ...ManualDocs.stateDiscoveryEnvs,
          ...ManualDocs.harnessRootEnvs,
        ],
        seeAlso: [
          ManualDocs.transferRef,
          ManualDocs.commandRef(['transfer', 'recovery']),
          ManualDocs.stateRef,
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          ManualDocs.outputContract(
            'Text mode prints redacted transaction details. JSON mode '
            '(`--format json`) emits a stable envelope with fields in '
            'deterministic order; empty diagnostic arrays remain empty arrays.',
          ),
          ManualDocs.stateAndRecovery(
            'Reads redacted transfer evidence for the specified transaction. '
            'Invalid or interrupted evidence exits with status 6.',
          ),
        ],
      );

  final LifecycleStateService _state;
  final fslib.FileSystem _fileSystem;
  final _TransferContextInputs _context;
  final RequiredOption<String> _transactionId;

  @override
  String get name => 'inspect';

  @override
  String get shortDescription => 'Inspect one transfer transaction.';

  @override
  String run(ValueOf valueOf, List<String> args) {
    final options = _context.lifecycleOptions(valueOf, _fileSystem);
    final report = _recovery(
      _state,
      _fileSystem,
      options,
    ).inspect(valueOf(_transactionId));
    return renderTransferReport(report, _context.format(valueOf));
  }
}

abstract base class _TransferRecoveryActionCommand extends Command {
  _TransferRecoveryActionCommand({
    required LifecycleStateService state,
    required fslib.FileSystem fileSystem,
    required String name,
    required String actionDescription,
    required _TransferContextInputs context,
    required RequiredOption<String> transactionId,
    required BooleanFlag apply,
  }) : _state = state,
       _fileSystem = fileSystem,
       _context = context,
       _transactionId = transactionId,
       _apply = apply,
       _actionName = name,
       super(
         options: <Option<Object?>>[...context.options, transactionId],
         flags: <Flag<Object?>>[apply],
         longDescription: actionDescription,
         examples: [
           DocumentationExample(
             literal:
                 'agent_resource transfer recovery $name '
                 '--transaction-id trx_0123456789abcdef01234567',
             description: 'Preview recovering a transfer transaction ($name).',
           ),
         ],
         exitStatuses: [
           ManualDocs.status1Usage(),
           ManualDocs.status4Refused(),
           ManualDocs.status5Restored(),
           ManualDocs.status6Recovery(),
         ],
         environmentVariables: [
           ...ManualDocs.stateDiscoveryEnvs,
           ...ManualDocs.harnessRootEnvs,
         ],
         seeAlso: [
           ManualDocs.transferRef,
           ManualDocs.commandRef(['transfer', 'recovery']),
           ManualDocs.lifecycleRef,
           ManualDocs.stateRef,
           ManualDocs.exitStatusesRef,
         ],
         additionalSections: [
           ManualDocs.reviewAndSafety(
             'Defaults to read-only preview unless `--apply` is supplied. '
             'Refuses stale or mismatched transaction state before writing.',
           ),
           ManualDocs.stateAndRecovery(
             'Drives an interrupted transfer transaction toward a terminal '
             'state ($name) using recorded state-root evidence.',
           ),
         ],
       );

  final LifecycleStateService _state;
  final fslib.FileSystem _fileSystem;
  final _TransferContextInputs _context;
  final RequiredOption<String> _transactionId;
  final BooleanFlag _apply;
  final String _actionName;

  @override
  String get name => _actionName;

  @override
  String get shortDescription =>
      'Recover a transfer transaction ($_actionName).';

  Future<TransferReport> act(
    TransferRecoveryCoordinator coordinator,
    String transactionId, {
    required bool apply,
  });

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final options = _context.lifecycleOptions(valueOf, _fileSystem);
    final coordinator = _recovery(_state, _fileSystem, options);
    final report = await act(
      coordinator,
      valueOf(_transactionId),
      apply: valueOf(_apply),
    );
    return renderTransferReport(report, _context.format(valueOf));
  }
}

final class TransferRecoveryRollbackCommand
    extends _TransferRecoveryActionCommand {
  factory TransferRecoveryRollbackCommand({
    required LifecycleStateService state,
    required fslib.FileSystem fileSystem,
  }) {
    final context = _TransferContextInputs();
    final transactionId = StringOption.required(
      'transaction-id',
      regex: RegExp(r'^trx_[a-f0-9]{24}$'),
      description: 'Transfer transaction identity.',
    );
    final apply = BooleanFlag(
      'apply',
      description: 'Apply the fresh reviewed recovery plan.',
    );
    return TransferRecoveryRollbackCommand._(
      state: state,
      fileSystem: fileSystem,
      context: context,
      transactionId: transactionId,
      apply: apply,
    );
  }

  TransferRecoveryRollbackCommand._({
    required super.state,
    required super.fileSystem,
    required super.context,
    required super.transactionId,
    required super.apply,
  }) : super(
         name: 'rollback',
         actionDescription:
             'Build a fresh reviewed rollback plan for an interrupted transfer '
             'and mutate only when --apply is present.',
       );

  @override
  Future<TransferReport> act(
    TransferRecoveryCoordinator coordinator,
    String transactionId, {
    required bool apply,
  }) => coordinator.rollback(transactionId, apply: apply);
}

final class TransferRecoveryCompleteCommand
    extends _TransferRecoveryActionCommand {
  factory TransferRecoveryCompleteCommand({
    required LifecycleStateService state,
    required fslib.FileSystem fileSystem,
  }) {
    final context = _TransferContextInputs();
    final transactionId = StringOption.required(
      'transaction-id',
      regex: RegExp(r'^trx_[a-f0-9]{24}$'),
      description: 'Transfer transaction identity.',
    );
    final apply = BooleanFlag(
      'apply',
      description: 'Apply the fresh reviewed recovery plan.',
    );
    return TransferRecoveryCompleteCommand._(
      state: state,
      fileSystem: fileSystem,
      context: context,
      transactionId: transactionId,
      apply: apply,
    );
  }

  TransferRecoveryCompleteCommand._({
    required super.state,
    required super.fileSystem,
    required super.context,
    required super.transactionId,
    required super.apply,
  }) : super(
         name: 'complete',
         actionDescription:
             'Build a fresh reviewed forward-completion plan for an '
             'interrupted transfer and mutate only when --apply is present.',
       );

  @override
  Future<TransferReport> act(
    TransferRecoveryCoordinator coordinator,
    String transactionId, {
    required bool apply,
  }) => coordinator.complete(transactionId, apply: apply);
}
