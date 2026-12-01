import 'dart:convert';
import 'dart:io';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'lifecycle.dart' show LifecycleOutputFormat;
import 'components/installation_approval.dart';
import 'components/installation_scope.dart';
import 'src/installation/installation_plan.dart';
import 'src/pack/release_policy.dart';
import 'src/services/lifecycle_state_service.dart';
import 'src/services/pack_lifecycle_service.dart';
import 'src/plugin/plugin_install_plan.dart' show pluginReviewAcknowledgement;

List<Command> packLifecycleCommands(
  PackResourceType resourceType,
  PackLifecycleService service, {
  bool canonical = false,
  fslib.FileSystem fileSystem = const local.LocalFileSystem(),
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
  static final cwd = FolderPathOption('cwd');
  static final projectRoot = FolderPathOption('project-root');
  static final home = FolderPathOption('home');
  static final geminiDir = FolderPathOption('gemini-dir');
  static final state = FolderPathOption('state-dir');
  static final config = FilePathOption('config');
}

final class PackActionCommand extends Command {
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
    Future<bool> Function(String review, String acknowledgement)?
    confirmPluginPlan,
  }) : _offerUserScope = offerUserScope ?? _defaultOfferUserScope,
       _confirmPluginPlan = confirmPluginPlan ?? _defaultConfirmPluginPlan,
       _stdinIsTerminal = stdinIsTerminal ?? (() => stdin.hasTerminal),
       _stdoutIsTerminal = stdoutIsTerminal ?? (() => stdout.hasTerminal),
       _selectScope =
           selectScope ??
           (() =>
               const InstallationScopeComponent(options: ['project', 'user'])
                   .render()),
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
           if (_operation == PackOperation.migrate ||
               (canonical && _operation == PackOperation.install))
             _reviewedPlan,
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
           if (canonical && _operation == PackOperation.install) ...const [
             _clientInstall,
             _ackClientsStopped,
             _ackSharedActivation,
             _allowIncompatibleTargets,
           ],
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
  final Future<bool> Function(String review, String acknowledgement)
  _confirmPluginPlan;
  static Future<bool> _defaultConfirmPluginPlan(
    String review,
    String acknowledgement,
  ) {
    stdout.writeln(review);
    return InstallationApprovalComponent(label: acknowledgement).render();
  }

  static Future<bool> _defaultOfferUserScope() =>
      const InstallationApprovalComponent(
        label: 'Project context is unavailable. Use user scope instead?',
      ).render();

  final bool _canonical;
  final PackResourceType _resourceType;
  final PackOperation _operation;
  final PackLifecycleService _service;
  static final _target = RepeatableStringOption(
    'target',
    regex: RegExp(r'^\s*\S[\s\S]*$'),
    description:
        'The consuming harness. Repeat with --type plugin to select several '
        'of codex, claude and antigravity; other operations take one.',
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
        'installation. The plugin kind is opt-in and installs explicitly '
        'selected intact Portable Plugins into explicit --target harnesses.',
  );
  static final _method = ChoiceOption(
    'method',
    choices: InstallationMethod.values,
  );
  static final _reviewedPlan = StringOption(
    'reviewed-plan',
    description:
        'The plan ID of a reviewed migration or Plugin install preview; '
        'required to apply without confirmation.',
  );
  static const _clientInstall = BooleanFlag(
    'client-install',
    description:
        'Request the Plugin activation handoff; without it a Plugin is only '
        'published for availability and is not installed.',
  );
  static const _ackClientsStopped = BooleanFlag(
    'ack-clients-stopped',
    description:
        'Acknowledge that the affected harness clients are stopped before '
        'Plugin activation.',
  );
  static const _ackSharedActivation = BooleanFlag(
    'ack-shared-activation',
    description:
        'Acknowledge a Plugin publication or activation that writes '
        'committed repository content or configuration.',
  );
  static const _allowIncompatibleTargets = BooleanFlag(
    'allow-incompatible-targets',
    description:
        'Skip incompatible Plugin × harness lanes and proceed with '
        'compatible ones; the result stays nonzero.',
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
        'A user-scope fallback with unavailable cwd requires an absolute --config path.',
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
    final pluginInstall =
        _canonical &&
        _operation == PackOperation.install &&
        (valueOf(_type)?.contains(PackResourceType.plugin) ?? false);
    if (!pluginInstall && targets.length > 1) {
      throw MambaException(
        '--target accepts one harness; repeat it only with --type plugin.',
        exitCode: 4,
      );
    }
    if (pluginInstall && valueOf(_harness) != null) {
      throw MambaException(
        '--type plugin selects harnesses with repeatable --target values; '
        'do not use --harness.',
        exitCode: 4,
      );
    }
    final installFlags = _canonical && _operation == PackOperation.install;
    if (installFlags) _requirePluginOptionScope(valueOf, pluginInstall);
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
        targets: pluginInstall ? targets : const <String>[],
        clientInstall: installFlags && valueOf(_clientInstall),
        ackClientsStopped: installFlags && valueOf(_ackClientsStopped),
        ackSharedActivation: installFlags && valueOf(_ackSharedActivation),
        allowIncompatibleTargets:
            installFlags && valueOf(_allowIncompatibleTargets),
        pluginReview: (plan) => _confirmPluginPlan(
          plan.renderText().join('\n'),
          pluginReviewAcknowledgement(plan),
        ),
        only: only,
        method: mutating ? valueOf(_method)?.wireName : null,
        reviewedPlan:
            _operation == PackOperation.migrate ||
                (_canonical && _operation == PackOperation.install)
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

  /// Refuses, before effects, a `pack install` option outside the lane it
  /// belongs to: activation flags exist only for `--type plugin`, and the
  /// standalone-resource options do not apply to a Plugin install.
  static void _requirePluginOptionScope(ValueOf valueOf, bool pluginInstall) {
    if (!pluginInstall) {
      final pluginOnly = [
        for (final flag in const [
          _clientInstall,
          _ackClientsStopped,
          _ackSharedActivation,
          _allowIncompatibleTargets,
        ])
          if (valueOf(flag)) '--${flag.name}',
        // Only the Plugin install checks a reviewed plan; a native install
        // would silently ignore a stale one.
        if (valueOf(_reviewedPlan) != null) '--${_reviewedPlan.name}',
      ];
      if (pluginOnly.isNotEmpty) {
        throw MambaException(
          '${pluginOnly.join(', ')} applies only to pack install --type '
          'plugin.',
          exitCode: 4,
        );
      }
      return;
    }
    final unsupported = [
      if (valueOf(_method) != null) '--method',
      for (final flag in const [
        _includeNew,
        _skipNew,
        _savePolicy,
        _noSave,
        _localEdits,
      ])
        if (valueOf(flag)) '--${flag.name}',
      for (final option in [
        _keepLocal,
        _replaceLocal,
        _approveRemoval,
        _allowFolder,
        _approveMcpCollision,
      ])
        if (valueOf(option)?.isNotEmpty ?? false) '--${option.name}',
    ];
    if (unsupported.isNotEmpty) {
      throw MambaException(
        '${unsupported.join(', ')} does not apply to pack install --type '
        'plugin.',
        exitCode: 4,
      );
    }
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
        'The mcp and plugin kinds are explicit opt-ins reported on their own; '
        'plugin inventories Portable Plugin packages with their validation.',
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
