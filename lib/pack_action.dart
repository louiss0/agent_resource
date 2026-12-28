import 'dart:convert';
import 'dart:io';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'diagnostic_executor.dart';
import 'lifecycle.dart' show LifecycleOutputFormat;
import 'components/installation_approval.dart';
import 'components/installation_scope.dart';
import 'components/trelis_prompt_session.dart';
import 'src/installation/installation_plan.dart';
import 'src/manual_docs.dart';
import 'src/pack/release_policy.dart';
import 'src/services/lifecycle_state_service.dart';
import 'src/services/pack_lifecycle_service.dart';

List<Command> packLifecycleCommands(
  PackResourceType resourceType,
  PackLifecycleService service, {
  bool canonical = false,
  fslib.FileSystem fileSystem = const local.LocalFileSystem(),
  void Function(int verbosity)? recordVerbosity,
  TrelisPromptSession? promptSession,
}) => [
  for (final operation in [
    PackOperation.install,
    PackOperation.update,
    if (resourceType == PackResourceType.skill) PackOperation.migrate,
    PackOperation.remove,
    PackOperation.rollback,
    PackOperation.cleanup,
    if (canonical) PackOperation.validate,
  ])
    PackActionCommand(
      resourceType,
      operation,
      service,
      canonical: canonical,
      fileSystem: fileSystem,
      recordVerbosity: recordVerbosity,
      promptSession: promptSession,
    ),
];

/// The options that every pack command shares.
final class _PackContextOptions {
  static final pack = NormalPositional(
    'pack',
    regex: RegExp(r'^\s*\S[\s\S]*$'),
    description:
        'Configured pack key, such as owner/repository, or a local directory.',
  );
  static final scope = ChoiceOption(
    'scope',
    choices: const [LifecycleScope.project, LifecycleScope.user],
  );
  static final cwd = FolderPathOption('operation-dir');
  static final projectRoot = FolderPathOption('project-root');
  static final home = FolderPathOption('home');
  static final geminiDir = FolderPathOption('gemini-dir');
  static final state = FolderPathOption('state-dir');
  static final config = FilePathOption('config');
}

final class PackActionCommand extends AppCommand {
  PackActionCommand(
    this._resourceType,
    this._operation,
    this._service, {
    bool canonical = false,
    this._fileSystem = const local.LocalFileSystem(),
    bool Function()? stdinIsTerminal,
    bool Function()? stdoutIsTerminal,
    Future<bool> Function()? offerUserScope,
    Future<String?> Function()? selectScope,
    super.recordVerbosity,
    TrelisPromptSession? promptSession,
  }) : _offerUserScope =
           offerUserScope ?? (() => _defaultOfferUserScope(promptSession)),
       _stdinIsTerminal = stdinIsTerminal ?? (() => stdin.hasTerminal),
       _stdoutIsTerminal = stdoutIsTerminal ?? (() => stdout.hasTerminal),
       _selectScope =
           selectScope ??
           (() => InstallationScopeComponent(
             options: const ['project', 'user'],
             session: promptSession,
           ).render()),
       _canonical = canonical,
       super(
         mandatoryPositionals: [_PackContextOptions.pack],
         options: [
           _PackContextOptions.scope,
           _PackContextOptions.cwd,
           _PackContextOptions.projectRoot,
           _PackContextOptions.home,
           _PackContextOptions.geminiDir,
           _PackContextOptions.state,
           _PackContextOptions.config,
           if (_operation != PackOperation.validate) ...[_target, _harness],
           switch (_operation) {
             PackOperation.rollback => _rollbackOnly,
             PackOperation.migrate ||
             PackOperation.remove ||
             PackOperation.sourceAssociate => _requiredOnly,
             _ => _only,
           },
           if (canonical) _type,
           if (_operation != PackOperation.validate) _method,
           if (_operation == PackOperation.migrate) _reviewedPlan,
           if (_operation == PackOperation.install &&
               (_resourceType == PackResourceType.skill ||
                   _resourceType == PackResourceType.prompt))
             _promptTargets,
           _release,
           if (_operation != PackOperation.validate) _bump,
           if (_operation != PackOperation.validate) ...[
             _keepLocal,
             _replaceLocal,
             _approveRemoval,
             _allowFolder,
           ],
           if (_operation == PackOperation.sourceChange) _requiredTo,
           if (_operation == PackOperation.rollback) _requiredSnapshot,
           _approveMcpCollision,
           _format,
         ],
         flags: [
           _includePrerelease,
           if (_operation != PackOperation.validate) ...const [
             _savePolicy,
             _noSave,
             _skipNew,
             _includeNew,
             _localEdits,
           ],
           _dryRun,
           if (_operation == PackOperation.migrate) _dropPromptTargets,
           if (_operation != PackOperation.validate) _yes,
         ],
         longDescription: switch (_operation) {
          PackOperation.install =>
            'Install a pack from a configured source key or local directory '
                'into the selected scope and target harnesses.',
          PackOperation.update =>
            'Check for and apply updates to an installed pack while preserving '
                'reviewed local-edit policies.',
          PackOperation.migrate =>
            'Migrate an installed pack between installation methods using a '
                'reviewed migration plan.',
          PackOperation.remove =>
            'Remove managed resources installed by a pack after review and '
                'approval.',
          PackOperation.rollback =>
            'Restore an installed pack to a recorded snapshot after review.',
          PackOperation.cleanup =>
            'Prune obsolete snapshots, backups, and retained copies for an '
                'installed pack.',
          PackOperation.validate =>
            'Validate a pack source or local pack directory without modifying '
                'managed installations.',
          PackOperation.sourceAssociate =>
            'Associate existing resources with a pack source origin.',
          PackOperation.sourceChange =>
            'Change the recorded origin source of an installed pack to a new '
                'source.',
          PackOperation.configValidate =>
            'Validate pack configuration files.',
        },
        examples: [
          DocumentationExample(
            literal: switch (_operation) {
              PackOperation.install =>
                'agent_resource pack install ./my-pack --dry-run',
              PackOperation.update =>
                'agent_resource pack update my-pack --dry-run',
              PackOperation.migrate =>
                'agent_resource pack migrate my-pack --method canonical '
                    '--dry-run',
              PackOperation.remove =>
                'agent_resource pack remove my-pack --dry-run',
              PackOperation.rollback =>
                'agent_resource pack rollback my-pack --dry-run',
              PackOperation.cleanup =>
                'agent_resource pack cleanup my-pack --dry-run',
              PackOperation.validate =>
                'agent_resource pack validate ./my-pack --format json',
              PackOperation.sourceAssociate =>
                'agent_resource pack source associate ./my-pack --dry-run',
              PackOperation.sourceChange =>
                'agent_resource pack source change my-pack --to ./new-pack '
                    '--dry-run',
              PackOperation.configValidate =>
                'agent_resource config validate',
            },
            description: 'Preview or run this pack operation.',
          ),
        ],
        exitStatuses: [
          ManualDocs.status1Usage(),
          ManualDocs.status2Invalid(),
          ManualDocs.status3Incomplete(),
          ManualDocs.status4Refused(),
          if (_operation != PackOperation.validate) ManualDocs.status5Restored(),
          ManualDocs.status6Recovery(),
          if (_operation == PackOperation.install ||
              _operation == PackOperation.update ||
              _operation == PackOperation.sourceAssociate ||
              _operation == PackOperation.sourceChange)
            ManualDocs.status7Cancelled(),
        ],
        environmentVariables: [
          ...ManualDocs.stateDiscoveryEnvs,
          ManualDocs.envGeminiConfigDir,
          ManualDocs.envGeminiHome,
        ],
        seeAlso: [
          ManualDocs.commandRef(['pack']),
          ManualDocs.configurationRef,
          ManualDocs.lifecycleRef,
          ManualDocs.stateRef,
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          if (_operation == PackOperation.validate)
            ManualDocs.outputContract(
              'Text mode prints validation status and diagnostics. JSON mode '
              '(`--format json`) emits a stable envelope with ordered '
              'diagnostic arrays; an empty diagnostic list indicates a valid '
              'pack.',
            )
          else
            ManualDocs.reviewAndSafety(
              'Use `--dry-run` to preview planned changes without writing. '
              'Destructive or mutating actions require `--yes` or interactive '
              'approval, and honor local-edit and collision protections.',
            ),
          if (_operation == PackOperation.install ||
              _operation == PackOperation.update ||
              _operation == PackOperation.sourceAssociate ||
              _operation == PackOperation.sourceChange) ...[
            ManualDocs.interaction(
              'Interactive sessions may prompt for scope selection and plan '
              'approval. Declining or cancelling exits with status 7 without '
              'committing changes.',
            ),
            ManualDocs.acquisition(
              'Acquires pack contents from local directories or configured Git '
              'sources using hardened child-process execution. Acquisition or '
              'network failures exit with status 3 without mutating managed '
              'installations.',
            ),
          ] else if (_operation == PackOperation.validate)
            ManualDocs.acquisition(
              'Acquires pack metadata from local directories or configured '
              'sources read-only. Unavailable sources exit with status 3.',
            )
          else
            ManualDocs.stateAndRecovery(
              'Reads and updates pack lifecycle records under the selected '
              'state root. Interrupted or corrupted evidence exits with '
              'status 6 and requires explicit recovery.',
            ),
        ],
        conflicts: {
           if (_operation != PackOperation.validate)
             'include-new': const ['skip-new'],
           if (_operation == PackOperation.install ||
               _operation == PackOperation.update ||
               _operation == PackOperation.cleanup ||
               _operation == PackOperation.sourceChange)
             'only': const ['skip-new'],
         },
       );

  final fslib.FileSystem _fileSystem;
  final Future<bool> Function() _offerUserScope;
  final bool Function() _stdinIsTerminal;
  final bool Function() _stdoutIsTerminal;
  final Future<String?> Function() _selectScope;
  static Future<bool> _defaultOfferUserScope(TrelisPromptSession? session) =>
      InstallationApprovalComponent(
        label: 'Project context is unavailable. Use user scope instead?',
        session: session,
      ).render();

  final bool _canonical;
  final PackResourceType _resourceType;
  final PackOperation _operation;
  final PackLifecycleService _service;
  static final _target = RepeatableStringOption(
    'target',
    regex: RegExp(r'^\s*\S[\s\S]*$'),
    description: 'The consuming harness of the pack operation.',
  );
  static final _harness = StringOption(
    'harness',
    description: 'The consuming harness of the pack operation.',
  );
  static final _only = RepeatableStringOption(
    'only',
    regex: RegExp(r'^\s*\S[\s\S]*$'),
    description: 'Filter by native item name; requires exactly one --type.',
  );
  static final _requiredOnly = RepeatableStringOption.required(
    'only',
    regex: RegExp(r'^\s*\S[\s\S]*$'),
    description: 'Filter by native item name; requires exactly one --type.',
  );
  static final _rollbackOnly = RepeatableStringOption.required(
    'only',
    regex: RegExp(r'^\s*\S[\s\S]*$'),
    description: 'Select exactly one native item; requires exactly one --type.',
  );
  static final _type = RepeatableChoiceOption(
    'type',
    PackResourceType.values,
    unique: true,
    description:
        'Select resource kinds; defaults to skill and agent. The prompt '
        'kind installs valid skill-backed Prompts through the native Skill '
        'installation.',
  );
  static final _method = ChoiceOption(
    'method',
    choices: InstallationMethod.values,
  );
  static final _reviewedPlan = StringOption(
    'reviewed-plan',
    description:
        'The plan ID of a reviewed migration preview; required to apply '
        'without confirmation.',
  );
  static final _release = StringOption('release');
  static final _bump = ChoiceOption('bump', choices: ReleaseBump.values);
  static final _keepLocal = RepeatableStringOption(
    'keep-local',
    regex: RegExp(r'^\s*\S[\s\S]*$'),
  );
  static final _replaceLocal = RepeatableStringOption(
    'replace-local',
    regex: RegExp(r'^\s*\S[\s\S]*$'),
  );
  static final _approveRemoval = RepeatableStringOption(
    'approve-removal',
    regex: RegExp(r'^\s*\S[\s\S]*$'),
  );
  static final _allowFolder = RepeatableStringOption(
    'allow-folder',
    regex: RegExp(r'^\s*\S[\s\S]*$'),
  );
  static final _approveMcpCollision = RepeatableStringOption(
    'approve-mcp-collision',
    regex: RegExp(r'^\s*\S[\s\S]*$'),
    description:
        'Explicitly resolve a reviewed MCP name collision by server name.',
  );
  static final _requiredTo = StringOption.required(
    'to',
    regex: RegExp(r'^\s*\S[\s\S]*$'),
  );
  static final _requiredSnapshot = StringOption.required(
    'snapshot',
    regex: RegExp(r'^\s*\S[\s\S]*$'),
  );
  static final _format = ChoiceOption.withDefault(
    'format',
    choices: LifecycleOutputFormat.values,
    defaultValue: LifecycleOutputFormat.text,
  );
  static const _includePrerelease = BooleanFlag('include-prerelease');
  static const _savePolicy = BooleanFlag('save-policy');
  static const _noSave = BooleanFlag('no-save');
  static const _skipNew = BooleanFlag('skip-new');
  static const _includeNew = BooleanFlag(
    'include-new',
    description: 'Include newly discovered resources.',
  );
  static const _localEdits = BooleanFlag('local-edits');
  static const _dropPromptTargets = BooleanFlag('drop-prompt-targets');
  static const _dryRun = BooleanFlag('dry-run');
  static const _yes = BooleanFlag('yes');
  static final _promptTargets = RepeatableStringOption(
    'prompt-target',
    description:
        'Also publish a native Prompt template for eligible manual-only '
        'Skills on this prompt-capable harness; repeat to select several.',
  );

  @override
  String get name => switch (_operation) {
    PackOperation.install => 'install',
    PackOperation.update => 'update',
    PackOperation.migrate => 'migrate',
    PackOperation.sourceAssociate => 'associate',
    PackOperation.sourceChange => 'change',
    PackOperation.remove => 'remove',
    PackOperation.rollback => 'rollback',
    PackOperation.cleanup => 'cleanup',
    PackOperation.validate => 'validate',
    PackOperation.configValidate => throw StateError('Not a pack action.'),
  };

  @override
  String get shortDescription => switch (_operation) {
    PackOperation.install =>
      'Install resources from an exact configured pack lock.',
    PackOperation.update => 'Review and apply source-aware pack updates.',
    PackOperation.migrate =>
      'Preview and apply an explicit Pack Skill route change.',
    PackOperation.sourceAssociate =>
      'Associate adopted resources with a configured source.',
    PackOperation.sourceChange => 'Review a pack source or track change.',
    PackOperation.remove =>
      'Remove explicitly selected managed pack resources.',
    PackOperation.rollback => 'Restore one resource by Recorded snapshot ref.',
    PackOperation.cleanup => 'Review and prune eligible retained pack content.',
    PackOperation.validate => 'Validate a configured pack.',
    PackOperation.configValidate => throw StateError('Not a pack action.'),
  };

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final format = valueOf(_format);
    final mutating = _operation != PackOperation.validate;
    final yes = mutating && valueOf(_yes);
    final interactive =
        _stdinIsTerminal() &&
        _stdoutIsTerminal() &&
        !yes &&
        format == LifecycleOutputFormat.text;
    final flagScope = valueOf(_PackContextOptions.scope);
    var requestedScope = flagScope;
    final scopePrompted = interactive && requestedScope == null && mutating;
    if (scopePrompted) {
      final selected = await _selectScope();
      if (selected == null) {
        throw MambaException('Scope selection cancelled.', exitCode: 7);
      }
      requestedScope = LifecycleScope.values.asNameMap()[selected];
    }
    final resolvedOptions = await resolveInteractiveUserScope(
      fileSystem: _fileSystem,
      interactive: interactive,
      scopeExplicit: flagScope != null,
      offerUserScope: _offerUserScope,
      options: LifecycleOptions(
        processWorkingDirectory: _fileSystem.currentDirectory.path,
        environment: Map<String, String>.unmodifiable(Platform.environment),
        scope: requestedScope ?? LifecycleScope.project,
        cwd: valueOf(_PackContextOptions.cwd),
        projectRoot: valueOf(_PackContextOptions.projectRoot),
        home: valueOf(_PackContextOptions.home),
        geminiDir: valueOf(_PackContextOptions.geminiDir),
        stateDir: valueOf(_PackContextOptions.state),
      ),
    );
    final config = valueOf(_PackContextOptions.config);
    if (resolvedOptions.cwd != valueOf(_PackContextOptions.cwd) &&
        config != null &&
        !_fileSystem.path.isAbsolute(config)) {
      throw MambaException(
        'A user-scope fallback without an operation directory requires an absolute --config path.',
        exitCode: 4,
      );
    }
    final only = switch (_operation) {
      PackOperation.rollback => valueOf(_rollbackOnly),
      PackOperation.migrate ||
      PackOperation.remove ||
      PackOperation.sourceAssociate => valueOf(_requiredOnly),
      _ => valueOf(_only) ?? const <String>[],
    };
    if (_canonical && only.isNotEmpty) {
      final selectedTypes = valueOf(_type);
      if (selectedTypes == null || selectedTypes.length != 1) {
        throw MambaException(
          '--only requires exactly one --type selection.',
          exitCode: 4,
        );
      }
    }
    final targets = mutating
        ? valueOf(_target) ?? const <String>[]
        : const <String>[];
    if (targets.length > 1) {
      throw MambaException('--target accepts one harness.', exitCode: 4);
    }
    final result = await _service.execute(
      PackLifecycleRequest(
        operation: _operation,
        resourceType: _resourceType,
        resourceTypes: _canonical
            ? (valueOf(_type) ?? packDefaultResourceTypes)
            : [_resourceType],
        includeNew: mutating && valueOf(_includeNew),
        pack: valueOf(_PackContextOptions.pack),
        processWorkingDirectory: resolvedOptions.processWorkingDirectory,
        environment: Map<String, String>.unmodifiable(Platform.environment),
        scopeExplicit: flagScope != null,
        scope: flagScope != null
            ? requestedScope
            : scopePrompted
            ? resolvedOptions.scope
            : requestedScope ??
                  (resolvedOptions.scope == LifecycleScope.user
                      ? LifecycleScope.user
                      : null),
        cwd: resolvedOptions.cwd,
        projectRoot: resolvedOptions.projectRoot,
        home: valueOf(_PackContextOptions.home),
        geminiDir: valueOf(_PackContextOptions.geminiDir),
        stateDir: valueOf(_PackContextOptions.state),
        configPath: valueOf(_PackContextOptions.config),
        target: mutating
            ? valueOf(_harness) ?? (targets.isEmpty ? null : targets.first)
            : null,
        only: only,
        method: mutating ? valueOf(_method)?.wireName : null,
        reviewedPlan: _operation == PackOperation.migrate
            ? valueOf(_reviewedPlan)
            : null,
        dropPromptTargets:
            _operation == PackOperation.migrate && valueOf(_dropPromptTargets),
        release: valueOf(_release),
        bump: mutating ? valueOf(_bump)?.name : null,
        includePrerelease: valueOf(_includePrerelease),
        savePolicy: mutating && valueOf(_savePolicy),
        noSave: mutating && valueOf(_noSave),
        skipNew: mutating && valueOf(_skipNew),
        keepLocal: mutating
            ? valueOf(_keepLocal) ?? const <String>[]
            : const <String>[],
        replaceLocal: mutating
            ? valueOf(_replaceLocal) ?? const <String>[]
            : const <String>[],
        approveRemoval: mutating
            ? valueOf(_approveRemoval) ?? const <String>[]
            : const <String>[],
        allowFolder: mutating
            ? valueOf(_allowFolder) ?? const <String>[]
            : const <String>[],
        approveMcpCollision: valueOf(_approveMcpCollision) ?? const <String>[],
        to: _operation == PackOperation.sourceChange
            ? valueOf(_requiredTo)
            : null,
        snapshot: _operation == PackOperation.rollback
            ? valueOf(_requiredSnapshot)
            : null,
        localEdits: mutating && valueOf(_localEdits),
        dryRun: valueOf(_dryRun),
        promptTargets: _operation == PackOperation.install
            ? valueOf(_promptTargets) ?? const <String>[]
            : const <String>[],
        yes: yes,
        interactive: interactive,
      ),
    );
    final output = switch (format) {
      LifecycleOutputFormat.json => jsonEncode(result.envelope()),
      LifecycleOutputFormat.text => result.renderText(),
    };
    if (result.exitCode != 0) {
      throw MambaException(output, exitCode: result.exitCode);
    }
    return output;
  }
}

/// Reports the discovered candidates of a configured pack.
///
/// The discovery is a bounded read-only view: it never writes a management
/// state, never enrolls a membership and never advances an inventory.
final class PackDiscoverCommand extends Command {
  PackDiscoverCommand(
    this._service, {
    this._fileSystem = const local.LocalFileSystem(),
  }) : super(
         longDescription:
             'Discover candidate resources inside a configured pack or local '
             'directory without writing management state, enrolling '
             'memberships, or advancing inventory.',
         examples: const [
           DocumentationExample(
             literal: 'agent_resource pack discover ./my-pack',
             description: 'List discoverable resources in a local pack.',
           ),
           DocumentationExample(
             literal: 'agent_resource pack discover ./my-pack --format json',
             description: 'Emit discovered pack candidates as JSON.',
           ),
         ],
         exitStatuses: [
           ManualDocs.status1Usage(),
           ManualDocs.status2Invalid(),
           ManualDocs.status3Incomplete(),
           ManualDocs.status4Refused(),
         ],
         environmentVariables: [
           ...ManualDocs.stateDiscoveryEnvs,
           ManualDocs.envGeminiConfigDir,
           ManualDocs.envGeminiHome,
         ],
         seeAlso: [
           ManualDocs.commandRef(['pack']),
           ManualDocs.commandRef(['pack', 'validate']),
           ManualDocs.configurationRef,
           ManualDocs.exitStatusesRef,
         ],
         additionalSections: [
           ManualDocs.outputContract(
             'Text mode lists discovered candidates grouped by resource kind. '
             'JSON mode (`--format json`) emits a stable envelope with '
             'candidates in deterministic order; when nothing matches, the '
             'collection is an empty array.',
           ),
           ManualDocs.acquisition(
             'Reads local directories or acquires configured sources read-only. '
             'Unavailable or incomplete sources exit with status 3.',
           ),
         ],
         mandatoryPositionals: [_PackContextOptions.pack],
         options: [
           _PackContextOptions.scope,
           _PackContextOptions.cwd,
           _PackContextOptions.projectRoot,
           _PackContextOptions.home,
           _PackContextOptions.geminiDir,
           _PackContextOptions.state,
           _PackContextOptions.config,
           _target,
           PackActionCommand._harness,
           _type,
           _format,
         ],
       );

  final fslib.FileSystem _fileSystem;
  final PackLifecycleService _service;
  static final _target = StringOption(
    'target',
    description:
        'The consuming harness of the discovery. A standalone template needs '
        'an explicit target or a declared native profile.',
  );
  static final _type = RepeatableChoiceOption(
    'type',
    PackResourceType.values,
    unique: true,
    description:
        'Select resource kinds; defaults to skill, agent and prompt. The '
        'prompt kind reports the sources that are a Prompt in a consumer view. '
        'The mcp kind is an explicit opt-in reported on its own.',
  );
  static final _format = ChoiceOption.withDefault(
    'format',
    choices: LifecycleOutputFormat.values,
    defaultValue: LifecycleOutputFormat.text,
  );

  @override
  String get name => 'discover';

  @override
  String get shortDescription =>
      'Report the discovered candidates of a configured pack.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final format = valueOf(_format);
    final report = await _service.discover(
      PackDiscoveryRequest(
        pack: valueOf(_PackContextOptions.pack),
        types: valueOf(_type) ?? const <PackResourceType>[],
        target: valueOf(PackActionCommand._harness) ?? valueOf(_target),
        processWorkingDirectory: _fileSystem.currentDirectory.path,
        environment: Map<String, String>.unmodifiable(Platform.environment),
        scope: valueOf(_PackContextOptions.scope),
        cwd: valueOf(_PackContextOptions.cwd),
        projectRoot: valueOf(_PackContextOptions.projectRoot),
        home: valueOf(_PackContextOptions.home),
        geminiDir: valueOf(_PackContextOptions.geminiDir),
        stateDir: valueOf(_PackContextOptions.state),
        configPath: valueOf(_PackContextOptions.config),
      ),
    );
    return switch (format) {
      LifecycleOutputFormat.json => jsonEncode(report.toJson()),
      LifecycleOutputFormat.text => report.renderText(),
    };
  }
}
