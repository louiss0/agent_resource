import 'dart:convert';
import 'dart:io' show Platform;

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'diagnostic_executor.dart';
import 'lifecycle.dart' show LifecycleOutputFormat;
import 'src/services/lifecycle_state_service.dart';
import 'src/plugin/interaction/noctua_form_session_adapter.dart';
import 'src/transfer/transfer_discovery.dart';
import 'src/transfer/transfer_interactive_form.dart';
import 'src/transfer/transfer_orchestration_service.dart';

/// A composition callback for the terminal transfer board.
typedef TransferInteractiveLane = Future<List<TransferMoveRequest>?> Function(
  TransferInventory inventory,
);

enum TransferScopeFilter { user, project, all }

enum TransferRecoveryMode { list, inspect, rollback, complete }

final class TransferCommand extends AppCommand {
  TransferCommand({
    required LifecycleStateService state,
    TransferInteractiveLane? interactiveLane,
    bool Function()? hasTerminal,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    super.recordVerbosity,
  }) : _state = state,
       _interactiveLane = interactiveLane,
       _hasTerminal = hasTerminal,
       _fileSystem = fileSystem,
       super(
         options: [
           _moves,
           _versions,
           _scope,
           _format,
           _recovery,
           _transactionId,
           _operationDir,
           _projectRoot,
           _home,
           _claudeConfigDir,
           _codexHome,
           _piAgentDir,
           _stateDir,
         ],
         flags: const [_apply, _interactive, _unattended],
         conflicts: const {
           'interactive': ['unattended'],
         },
       );

  final LifecycleStateService _state;
  final TransferInteractiveLane? _interactiveLane;
  final bool Function()? _hasTerminal;
  final fslib.FileSystem _fileSystem;

  static final _moves = RepeatableStringOption(
    'move',
    description:
        'Move one occurrence: <occurrence-id>=<scope>/<harness>/<kind>.',
  );
  static final _versions = RepeatableStringOption(
    'harness-version',
    description: 'Known harness release, for example claude=2.0.0.',
  );
  static final _scope = ChoiceOption.withDefault(
    'scope',
    choices: TransferScopeFilter.values,
    defaultValue: TransferScopeFilter.all,
    description: 'Scope visible on the transfer board.',
  );
  static final _format = ChoiceOption.withDefault(
    'format',
    choices: LifecycleOutputFormat.values,
    defaultValue: LifecycleOutputFormat.text,
  );
  static final _recovery = ChoiceOption(
    'recovery',
    choices: TransferRecoveryMode.values,
    description: 'Inspect or recover a persisted transfer: list, inspect, rollback, or complete.',
  );
  static final _transactionId = StringOption(
    'transaction-id',
    regex: RegExp(r'^trx_[a-f0-9]{24}$'),
    description: 'Transfer transaction identity for recovery.',
  );
  static final _operationDir = FolderPathOption(
    'operation-dir',
    description: 'Directory used to discover project-scoped resources.',
  );
  static final _projectRoot = FolderPathOption('project-root');
  static final _home = FolderPathOption('home');
  static final _claudeConfigDir = FolderPathOption('claude-config-dir');
  static final _codexHome = FolderPathOption('codex-home');
  static final _piAgentDir = FolderPathOption('pi-agent-dir');
  static final _stateDir = FolderPathOption('state-dir');
  static const _apply = BooleanFlag('apply');
  static const _interactive = BooleanFlag('interactive');
  static const _unattended = BooleanFlag('unattended');

  @override
  String get name => 'transfer';

  @override
  String get shortDescription =>
      'Move Skills and Prompts between harness namespaces.';

  @override
  String get longDescription => '''Discover and transfer native Skills and Prompts across harnesses and scopes.

With no --move values, the default text invocation opens the Noctua transfer
board. Drag or keyboard-move occurrences between literal
scope/harness/kind namespaces, then submit the reviewed partition. Use
--unattended to print the discovered inventory instead.

Automation supplies one or more --move values in the form
<occurrence-id>=<scope>/<harness>/<kind>. Without --apply this prints a
read-only plan; --apply performs the complete preflight and commit. Use
--scope user|project to filter the board without changing discovery. Supply
--harness-version <harness>=<version> before using Prompt destinations because
unknown harness versions never receive a fabricated Prompt form.

Use --recovery list or --recovery inspect --transaction-id <id> to review
interrupted transfer evidence. Destructive --recovery rollback and
--recovery complete actions require --apply.''';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final format = valueOf(_format);
    final hasInteractiveFormat = format == LifecycleOutputFormat.text;
    final moves = _parseMoves(valueOf(_moves) ?? const <String>[]);
    final scope = valueOf(_scope);
    final versions = _parseVersions(valueOf(_versions) ?? const <String>[]);
    if (valueOf(_interactive) && !hasInteractiveFormat) {
      throw MambaException(
        '--interactive and --format json conflict.',
        exitCode: 4,
      );
    }
    if (moves.isNotEmpty && valueOf(_interactive)) {
      throw MambaException(
        '--interactive cannot be combined with --move.',
        exitCode: 4,
      );
    }
    final requestedRecovery = valueOf(_recovery);
    if (requestedRecovery != null &&
        (moves.isNotEmpty || valueOf(_interactive) || valueOf(_unattended))) {
      throw MambaException(
        '--recovery cannot be combined with --move, --interactive, or --unattended.',
        exitCode: 4,
      );
    }

    final options = LifecycleOptions(
      processWorkingDirectory: _fileSystem.currentDirectory.path,
      environment: Map<String, String>.unmodifiable(Platform.environment),
      cwd: valueOf(_operationDir),
      projectRoot: valueOf(_projectRoot),
      home: valueOf(_home),
      claudeConfigDir: valueOf(_claudeConfigDir),
      codexHome: valueOf(_codexHome),
      piAgentDir: valueOf(_piAgentDir),
      stateDir: valueOf(_stateDir),
    );
    final service = TransferOrchestrationService(
      state: _state,
      options: options,
      fs: _fileSystem,
    );
    final recovery = requestedRecovery;
    if (recovery != null) {
      return _runRecovery(
        service,
        recovery,
        valueOf(_transactionId),
        valueOf(_apply),
        format,
      );
    }
    final inventory = await service.discovery.discover(
      TransferDiscoveryInput(options: options, harnessVersions: versions),
    );

    final visibleInventory = _filterInventory(inventory, scope);
    if (moves.isEmpty &&
        !valueOf(_unattended) &&
        format == LifecycleOutputFormat.text) {
      final lane = _interactiveLane ?? _defaultInteractiveLane;
      final selected = await lane(visibleInventory);
      if (selected == null) {
        throw MambaException('Transfer cancelled.', exitCode: 7);
      }
      if (selected.isEmpty) {
        throw MambaException(
          'No occurrences were moved; live state is unchanged.',
          exitCode: 7,
        );
      }
      final result = await service.commitRequests(
        selected,
        harnessVersions: versions,
      );
      if (!result.committed) {
        throw MambaException(
          'The transfer plan is not ready: ${result.plan.blocks.map((b) => b.code).join(', ')}.',
          exitCode: 4,
        );
      }
      return _renderCommit(result, format);
    }

    if (moves.isEmpty) return _renderInventory(visibleInventory, format);

    final plan = await service.plan(moves, harnessVersions: versions);
    if (valueOf(_apply)) {
      final result = await service.commit(plan, harnessVersions: versions);
      return _renderCommit(
        TransferCommitResult(plan: plan, transaction: result),
        format,
      );
    }
    return _renderPlan(plan, format);
  }

  Future<String> _runRecovery(
    TransferOrchestrationService service,
    TransferRecoveryMode mode,
    String? transactionId,
    bool apply,
    LifecycleOutputFormat format,
  ) async {
    if (mode == TransferRecoveryMode.list) {
      final transactions = service.listTransactions();
      return _renderRecovery(
        <String, Object?>{
          'command': 'transfer recovery',
          'status': 'listed',
          'transactions': [for (final item in transactions) item.toJson()],
        },
        transactions
            .map(
              (item) => '${item.transactionId} ${item.phase} ${item.createdAt}',
            )
            .join('\n'),
        format,
      );
    }
    if (transactionId == null) {
      throw MambaException(
        '--transaction-id is required for transfer recovery inspection or action.',
        exitCode: 4,
      );
    }
    final transaction = service.transactionById(transactionId);
    if (mode == TransferRecoveryMode.inspect) {
      return _renderRecovery(
        <String, Object?>{
          'command': 'transfer recovery',
          'status': 'inspected',
          'transaction': transaction.toJson(),
        },
        '${transaction.transactionId} ${transaction.phase}',
        format,
      );
    }
    if (!apply) {
      throw MambaException(
        'Transfer recovery actions require --apply after reviewing the transaction.',
        exitCode: 4,
      );
    }
    final recovered = await service.recover(
      transactionId,
      action: mode == TransferRecoveryMode.rollback
          ? TransferRecoveryAction.rollback
          : TransferRecoveryAction.complete,
    );
    return _renderRecovery(
      <String, Object?>{
        'command': 'transfer recovery',
        'status': 'recovered',
        'transaction': recovered.toJson(),
      },
      'Transfer ${recovered.transactionId}: ${recovered.phase}',
      format,
    );
  }

  String _renderRecovery(
    Map<String, Object?> value,
    String text,
    LifecycleOutputFormat format,
  ) => format == LifecycleOutputFormat.json ? jsonEncode(value) : text;

  TransferInventory _filterInventory(
    TransferInventory inventory,
    TransferScopeFilter scope,
  ) {
    if (scope == TransferScopeFilter.all) return inventory;
    final selected = scope == TransferScopeFilter.user
        ? LifecycleScope.user
        : LifecycleScope.project;
    return TransferInventory(
      occurrences: [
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
  ) async {
    final forms = TransferInteractiveForm(
      forms: NoctuaFormSessionAdapter(hasTerminal: _hasTerminal),
    );
    final result = await forms.run(inventory);
    return result.isComplete ? result.value : null;
  }

  List<TransferMoveRequest> _parseMoves(List<String> values) {
    final requests = <TransferMoveRequest>[];
    for (final raw in values) {
      final separator = raw.indexOf('=');
      if (separator <= 0 || separator == raw.length - 1) {
        throw MambaException(
          'Each --move must be <occurrence-id>=<scope>/<harness>/<kind>.',
          exitCode: 4,
        );
      }
      requests.add(
        TransferMoveRequest(
          occurrenceId: raw.substring(0, separator),
          destinationNamespace: raw.substring(separator + 1),
        ),
      );
    }
    return requests;
  }

  Map<String, String> _parseVersions(List<String> values) {
    final versions = <String, String>{};
    for (final raw in values) {
      final separator = raw.indexOf('=');
      if (separator <= 0 || separator == raw.length - 1) {
        throw MambaException(
          'Each --harness-version must be <harness>=<version>.',
          exitCode: 4,
        );
      }
      final harness = raw.substring(0, separator).trim();
      final version = raw.substring(separator + 1).trim();
      if (harness.isEmpty || version.isEmpty) {
        throw MambaException(
          'Harness versions must contain nonblank harness and version values.',
          exitCode: 4,
        );
      }
      if (versions.containsKey(harness)) {
        throw MambaException(
          'The harness version for $harness was supplied more than once.',
          exitCode: 4,
        );
      }
      versions[harness] = version;
    }
    return Map<String, String>.unmodifiable(versions);
  }

  String _renderInventory(
    TransferInventory inventory,
    LifecycleOutputFormat format,
  ) {
    if (format == LifecycleOutputFormat.json) {
      return jsonEncode(<String, Object?>{
        'schemaVersion': 1,
        'command': 'transfer',
        'inventory': inventory.toJson(),
      });
    }
    final buffer = StringBuffer()
      ..writeln('Transfer inventory')
      ..writeln('Occurrences: ${inventory.occurrences.length}')
      ..writeln(
        'Namespaces: ${inventory.availableNamespaces.length} available',
      );
    for (final occurrence in inventory.occurrences) {
      buffer.writeln(
        '${occurrence.occurrenceId}  ${occurrence.namespace}  '
        '${occurrence.name} [${occurrence.nativeForm}] ${occurrence.path}',
      );
    }
    return buffer.toString().trimRight();
  }

  String _renderPlan(TransferPlan plan, LifecycleOutputFormat format) {
    if (format == LifecycleOutputFormat.json) {
      return jsonEncode(<String, Object?>{
        'schemaVersion': 1,
        'command': 'transfer',
        'status': plan.ready ? 'ready' : 'blocked',
        'plan': plan.toJson(),
      });
    }
    final buffer = StringBuffer()
      ..writeln('Transfer plan ${plan.planId}')
      ..writeln(
        plan.ready
            ? 'Ready; no files were changed.'
            : 'Blocked; no files were changed.',
      )
      ..writeln('Sources: ${plan.groups.length}')
      ..writeln('Destinations: ${plan.destinations.length}');
    for (final block in plan.blocks) {
      buffer.writeln('BLOCK ${block.code}: ${block.message}');
    }
    for (final destination in plan.destinations) {
      buffer.writeln(
        '${destination.namespace.wire} -> ${destination.targetPath}',
      );
    }
    return buffer.toString().trimRight();
  }

  String _renderCommit(
    TransferCommitResult result,
    LifecycleOutputFormat format,
  ) {
    final transaction = result.transaction!;
    if (format == LifecycleOutputFormat.json) {
      return jsonEncode(<String, Object?>{
        'schemaVersion': 1,
        'command': 'transfer',
        'status': 'committed',
        'plan': result.plan.toJson(),
        'transaction': transaction.toJson(),
      });
    }
    return 'Transfer committed (${transaction.transactionId}); '
        '${result.plan.groups.length} source group(s), '
        '${result.plan.destinations.length} destination(s).';
  }
}
