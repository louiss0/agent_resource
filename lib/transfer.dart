import 'dart:io' show Platform;

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'src/harness/harness_catalog.dart';
import 'src/plugin/interaction/noctua_form_session_adapter.dart';
import 'src/services/lifecycle_state_service.dart';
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

const String _legacyMoveMessage =
    'The modal --move occurrence interface was removed. Use '
    '`agent-resource transfer <skill|prompt|agent|mcp> --name <name> '
    '--from <harness> --from-scope <scope> --to <harness> '
    '--to-scope <scope>` instead.';
const String _legacyVersionMessage =
    'Harness versions are not accepted; transfer profiles target the latest '
    'official documentation baseline. Remove --harness-version.';
const String _legacyRecoveryMessage =
    'Use `agent-resource transfer recovery <list|inspect|rollback|complete>` '
    'instead of the removed --recovery flag.';
const String _legacyApplyMessage =
    'Direct transfer applies immediately once inputs are sufficient and has '
    'no --apply or --yes. Use --dry-run for a read-only rehearsal.';
const String _legacyInteractiveMessage =
    'The transfer board is bare `agent-resource transfer`. Direct commands '
    'prompt only on a TTY for missing conversion decisions.';
const String _legacyScopeMessage =
    'The --scope filter was removed; use explicit --from-scope and '
    '--to-scope selectors.';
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
  final _scope = StringOption(
    'scope',
    hidden: true,
    description: 'Removed board scope filter.',
  );

  List<Option<Object?>> get options => <Option<Object?>>[
    _move,
    _harnessVersion,
    _recovery,
    _scope,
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
    if (valueOf(_scope) != null) return _legacyScopeMessage;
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

  TransferCommand._({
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
         options: <Option<Object?>>[...context.options, ...legacy.options],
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
    final lane = _interactiveLane ?? _defaultInteractiveLane;
    final selected = await lane(inventory);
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
      if (entry.key == TransferResourceKind.skill ||
          entry.key == TransferResourceKind.prompt) {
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
        );
        final report = await coordinator.execute(
          TransferRequest(
            sourceKind: view.kind,
            names: <String>[view.name],
            from: view.harness,
            fromScope: TransferScope.fromWire(view.scope.name),
            to: namespace.harness,
            toScope: TransferScope.fromWire(namespace.scope.name),
            asKind: namespace.kind,
            unattended: true,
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

  Future<List<TransferMoveRequest>?> _defaultInteractiveLane(
    TransferInventory inventory,
  ) async {
    final forms = TransferInteractiveForm(
      forms: NoctuaFormSessionAdapter(hasTerminal: _hasTerminal),
    );
    final result = await forms.run(inventory);
    return result.isComplete ? result.value : null;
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
        exitCode: 4,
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

abstract class _TransferRecoveryActionCommand extends Command {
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
