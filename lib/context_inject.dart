import 'dart:io' show Platform, stdout;

import 'package:mamba/mamba.dart';

import 'components/installation_approval.dart';
import 'components/trelis_prompt_session.dart';
import 'components/skill_target_selector.dart';
import 'src/context/context_types.dart';
import 'src/manual_docs.dart';
import 'src/services/context_injection_service.dart';
import 'src/services/context_template_service.dart';
import 'src/services/lifecycle_state_service.dart';

import 'context_read_commands.dart';

final _nameOption = StringOption('name');
final _harnessOption = RepeatableChoiceOption<ContextHarness>(
  'harness',
  ContextHarness.values,
);
final _scopeOption = ChoiceOption(
  'scope',
  choices: ContextScope.values,
  description: 'Injection scope; project is the interactive default.',
);
final _folderOption = StringOption('folder');
final _variantOption = StringOption('variant');
final _planIdOption = StringOption('plan-id');
final _projectRootOption = FolderPathOption('project-root');
final _claudeConfigDirOption = FolderPathOption('claude-config-dir');
final _codexHomeOption = FolderPathOption('codex-home');
final _piAgentDirOption = FolderPathOption('pi-agent-dir');
final _geminiDirOption = FolderPathOption('gemini-dir');

const _replaceFlag = BooleanFlag('replace');
const _applyFlag = BooleanFlag('apply');
const _yesFlag = BooleanFlag('yes');
const _dryRunFlag = BooleanFlag('dry-run');
const _interactiveFlag = BooleanFlag('interactive');
const _unattendedFlag = BooleanFlag('unattended');
const _showInstructionsFlag = BooleanFlag('show-instructions');

/// Injects a stored context template into harness-recognized context files.
final class ContextInjectCommand extends Command {
  ContextInjectCommand(
    this._injection,
    this._templates, {
    Future<List<ContextHarness>?> Function()? selectHarnesses,
    ContextTemplateSelection? selectTemplate,
    Future<bool> Function()? confirm,
    Future<bool> Function()? offerUserScope,
    void Function(String)? presentPlan,
    bool Function()? hasTerminal,
    InstallationApprovalComponent? approval,
    TrelisPromptSession? promptSession,
  }) : _approval =
           approval ??
           InstallationApprovalComponent(
             label:
                 'Apply this reviewed context injection plan? '
                 '(Ctrl+C to cancel)',
             session: promptSession,
           ),
       _explicitConfirm = confirm,
       _offerUserScope =
           offerUserScope ?? (() => _defaultOfferUserScope(promptSession)),
       _presentPlan = presentPlan ?? stdout.writeln,
       _selectHarnesses =
           selectHarnesses ?? (() => _defaultHarnessSelector(promptSession)),
       _selectTemplate = selectTemplate ?? selectStoredContextTemplate,
       _hasTerminal =
           hasTerminal ??
           (() =>
               approval?.hasTerminal?.call() ??
               contextHasInteractiveTerminal()),
       super(
         discretionaryPositionals: [_nameArgument],
         options: [
           _nameOption,
           _harnessOption,
           _scopeOption,
           _folderOption,
           _variantOption,
           _planIdOption,
           contextFormatOption,
           contextOperationDirOption,
           _projectRootOption,
           contextHomeOption,
           _claudeConfigDirOption,
           _codexHomeOption,
           _piAgentDirOption,
           _geminiDirOption,
           contextStateDirOption,
         ],
         flags: [
           _replaceFlag,
           _applyFlag,
           _yesFlag,
           _dryRunFlag,
           _interactiveFlag,
           _unattendedFlag,
           _showInstructionsFlag,
         ],
         longDescription:
             'Inject a stored context template into harness-recognized context '
             'files for one or more selected harnesses and scopes.',
         examples: const [
           DocumentationExample(
             literal:
                 'agent_resource context inject default --harness claude '
                 '--scope project --dry-run',
             description:
                 'Preview injecting a template into Claude project context.',
           ),
         ],
         exitStatuses: [
           ManualDocs.status1Usage(),
           ManualDocs.status2Invalid(),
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
           ManualDocs.commandRef(['context']),
           ManualDocs.commandRef(['context', 'list']),
           ManualDocs.lifecycleRef,
           ManualDocs.exitStatusesRef,
         ],
         additionalSections: [
           ManualDocs.reviewAndSafety(
             'Plans changes before writing unless `--apply` and explicit '
             'approval (`--yes` or interactive confirmation) are supplied. '
             'Requires `--replace` to overwrite existing managed content.',
           ),
           ManualDocs.interaction(
             'Interactive sessions can select the template, harnesses, scope, '
             'and approve the reviewed plan. Declining or cancelling exits '
             'with status 7. Pass `--unattended` for scripted execution.',
           ),
         ],
         conflicts: <String, List<String>>{
           'interactive': <String>['unattended'],
         },
       );

  static final _nameArgument = NormalPositional.optional(
    'name',
    description: 'The context template name to inject.',
  );

  final ContextInjectionService _injection;
  final ContextTemplateService _templates;
  final Future<List<ContextHarness>?> Function() _selectHarnesses;
  final ContextTemplateSelection _selectTemplate;
  final InstallationApprovalComponent _approval;
  final Future<bool> Function()? _explicitConfirm;
  final Future<bool> Function() _offerUserScope;
  final void Function(String) _presentPlan;
  final bool Function() _hasTerminal;

  @override
  String get name => 'inject';

  @override
  String get shortDescription =>
      'Inject a context template into harness context files.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final format = valueOf(contextFormatOption);
    requireContextInteractiveFormat(valueOf(_interactiveFlag), format);
    final terminal = _hasTerminal();
    if (valueOf(_interactiveFlag) && !terminal) {
      throw _refusal(
        'INTERACTIVE_TERMINAL_REFUSED',
        'No usable input and output terminal for interactive injection.',
      );
    }
    var options = _options(valueOf);
    final interactive =
        !valueOf(_unattendedFlag) &&
        format == ContextOutputFormat.text &&
        terminal;
    if (!interactive &&
        valueOf(_applyFlag) &&
        !valueOf(_dryRunFlag) &&
        valueOf(_scopeOption) == null) {
      throw _refusal(
        'MISSING_SCOPE',
        'Unattended publication requires explicit --scope project|user.',
      );
    }
    var fallbackToUser = false;
    if (interactive &&
        valueOf(_scopeOption) == null &&
        options.projectRoot != null) {
      try {
        LifecycleContext.resolve(options, fileSystem: _injection.fileSystem);
      } on MambaException catch (error, stack) {
        final fallback = options.copyWith(
          scope: LifecycleScope.user,
          clearProjectRoot: true,
        );
        try {
          LifecycleContext.resolve(fallback, fileSystem: _injection.fileSystem);
        } on MambaException {
          Error.throwWithStackTrace(error, stack);
        }
        if (!await _offerUserScope()) throw _cancelled();
        options = fallback;
        fallbackToUser = true;
      }
    }
    final name = await _resolveName(valueOf, options, interactive);
    final harnesses = await _resolveHarnesses(valueOf, interactive);
    final scope =
        valueOf(_scopeOption) ??
        (fallbackToUser ? ContextScope.user : ContextScope.project);
    final folder = valueOf(_folderOption);
    if (folder != null && scope == ContextScope.user) {
      throw _refusal(
        'FOLDER_SCOPE_CONFLICT',
        '--folder is only valid with --scope project.',
      );
    }
    if (folder != null && folder.trim().isEmpty) {
      throw _refusal('INVALID_FOLDER', '--folder must not be blank.');
    }
    final variant = _parseVariant(valueOf(_variantOption));
    final plan = _injection.plan(
      options: options,
      templateName: name,
      harnesses: harnesses,
      scope: scope,
      variant: variant,
      folder: folder,
      replace: valueOf(_replaceFlag),
      showInstructions: valueOf(_showInstructionsFlag),
    );
    final publish = valueOf(_applyFlag) && !valueOf(_dryRunFlag);
    final outcome = publish ? 'published' : 'planned';
    final reported = publish
        ? await _publish(
            options,
            plan,
            valueOf(_planIdOption),
            valueOf(_yesFlag),
            interactive,
          )
        : plan;
    final result = LifecycleResult(
      command: 'context inject',
      outcome: outcome,
      data: reported.toData(),
      diagnostics: _injection.diagnostics(plan),
    );
    final rendered = renderContextResult(result, format);
    if (!interactive) return rendered;
    final tokens = <String>[
      'context',
      'inject',
      name,
      for (final harness in harnesses) ...['--harness', harness.name],
      '--scope',
      scope.name,
      '--variant',
      variant.wireName,
      if (folder != null) ...['--folder', folder],
      if (valueOf(_replaceFlag)) '--replace',
      if (valueOf(_showInstructionsFlag)) '--show-instructions',
      if (valueOf(_dryRunFlag)) '--dry-run',
      if (publish) ...['--apply', '--yes'],
      '--unattended',
      if (options.cwd != null) ...['--operation-dir', options.cwd!],
      if (options.projectRoot != null) ...[
        '--project-root',
        options.projectRoot!,
      ],
      if (options.home != null) ...['--home', options.home!],
      if (options.claudeConfigDir != null) ...[
        '--claude-config-dir',
        options.claudeConfigDir!,
      ],
      if (options.codexHome != null) ...['--codex-home', options.codexHome!],
      if (options.piAgentDir != null) ...[
        '--pi-agent-dir',
        options.piAgentDir!,
      ],
      if (options.geminiDir != null) ...['--gemini-dir', options.geminiDir!],
      if (options.stateDir != null) ...['--state-dir', options.stateDir!],
    ];
    return '$rendered\nExplicit command (${Platform.isWindows ? 'PowerShell' : 'POSIX shell'}): '
        'agent_resource ${tokens.map(_quoteCommandArgument).join(' ')}';
  }

  String _quoteCommandArgument(String value) {
    if (RegExp(r'^[A-Za-z0-9_./:-]+$').hasMatch(value)) return value;
    return Platform.isWindows
        ? "'${value.replaceAll("'", "''")}'"
        : "'${value.replaceAll("'", "'\\''")}'";
  }

  Future<ContextInjectionPlan> _publish(
    LifecycleOptions options,
    ContextInjectionPlan plan,
    String? planId,
    bool approved,
    bool interactive,
  ) async {
    if (!approved) {
      if (!interactive) {
        throw _refusal(
          'MISSING_APPROVAL',
          'Supply --yes to apply a plan in unattended mode.',
        );
      }
      _presentPlan(
        LifecycleResult(
          command: 'context inject',
          outcome: 'planned',
          data: plan.toData(),
          diagnostics: _injection.diagnostics(plan),
        ).renderText(),
      );
      if (!await _confirm()) {
        throw _cancelled();
      }
    }
    return _injection.publish(
      options: options,
      reviewed: plan,
      suppliedPlanId: planId,
    );
  }

  LifecycleOptions _options(ValueOf valueOf) => contextLifecycleOptions(
    fileSystem: _injection.fileSystem,
    environment: Map<String, String>.unmodifiable(Platform.environment),
    cwd: valueOf(contextOperationDirOption),
    projectRoot: valueOf(_projectRootOption),
    home: valueOf(contextHomeOption),
    claudeConfigDir: valueOf(_claudeConfigDirOption),
    codexHome: valueOf(_codexHomeOption),
    piAgentDir: valueOf(_piAgentDirOption),
    geminiDir: valueOf(_geminiDirOption),
    stateDir: valueOf(contextStateDirOption),
  );

  Future<String> _resolveName(
    ValueOf valueOf,
    LifecycleOptions options,
    bool interactive,
  ) async {
    return resolveContextTemplateName(
      positionalName: valueOf(_nameArgument),
      optionName: valueOf(_nameOption),
      interactive: interactive,
      options: options,
      templates: _templates,
      select: _selectTemplate,
    );
  }

  Future<List<ContextHarness>> _resolveHarnesses(
    ValueOf valueOf,
    bool interactive,
  ) async {
    final supplied = valueOf(_harnessOption);
    if (supplied != null && supplied.isNotEmpty) {
      return <ContextHarness>[
        for (final harness in ContextHarness.values)
          if (supplied.contains(harness)) harness,
      ];
    }
    if (!interactive) {
      throw _refusal(
        'MISSING_TARGET_HARNESS',
        'Supply at least one --harness in unattended mode.',
      );
    }
    final chosen = await _selectHarnesses();
    if (chosen == null || chosen.isEmpty) {
      throw _cancelled();
    }
    return <ContextHarness>[
      for (final harness in ContextHarness.values)
        if (chosen.contains(harness)) harness,
    ];
  }

  ContextVariant _parseVariant(String? raw) => switch (raw) {
    null || 'standard' => ContextVariant.standard,
    'local' => ContextVariant.local,
    'override' => ContextVariant.override,
    'dot-claude' => ContextVariant.dotClaude,
    'gemini' => ContextVariant.gemini,
    'dot-agents' => ContextVariant.dotAgents,
    _ => throw _refusal('INVALID_CONTEXT_VARIANT', 'Unknown variant "$raw".'),
  };

  static Future<List<ContextHarness>?> _defaultHarnessSelector(
    TrelisPromptSession? session,
  ) async {
    final choice = await SkillTargetSelectorComponent(
      options: const <String>['claude', 'codex', 'pi', 'antigravity'],
      session: session,
    ).render();
    if (choice == null) return null;
    return <ContextHarness>[
      for (final index in choice) ContextHarness.values[index],
    ];
  }

  static Future<bool> _defaultOfferUserScope(TrelisPromptSession? session) =>
      InstallationApprovalComponent(
        label: 'Project context is unavailable. Use user scope instead?',
        session: session,
      ).render();

  Future<bool> _confirm() => _explicitConfirm?.call() ?? _approval.render();

  MambaException _refusal(String code, String message) =>
      MambaException('$code: $message', exitCode: 4);

  MambaException _cancelled() => MambaException(
    'CANCELLED: Context injection was cancelled.',
    exitCode: 7,
  );
}
