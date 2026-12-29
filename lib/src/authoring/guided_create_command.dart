import 'dart:io';

import 'package:file/file.dart' as fslib;
import 'package:mamba/mamba.dart';

import '../../interactive_prompts.dart';
import '../../lifecycle.dart' show LifecycleOutputFormat;
import '../services/guided_authoring_service.dart';
import '../services/lifecycle_state_service.dart';
import 'authoring_inputs.dart';
import '../manual_docs.dart';
import 'guided_create_fields.dart';

const String _selectedFieldsOmission =
    'Explicit command omitted: selected fields cannot be represented safely.';

/// The shared base of the guided create commands.
///
/// The base owns the named native vocabulary, the interaction boundary and
/// the rendering of the reviewed proposal. A concrete command owns its
/// resource kind, its supported profiles and its own long description.
abstract base class GuidedCreateCommand extends Command with HookRunner {
  GuidedCreateCommand({
    required this.kind,
    required this.guided,
    List<Option<Object?>> options = const <Option<Object?>>[],
    List<Flag<Object?>> flags = const <Flag<Object?>>[],
    List<DiscretionaryPositional<Object?>> positionals =
        const <DiscretionaryPositional<Object?>>[],
    Map<String, List<String>>? conflicts,
    this.terminal,
    super.longDescription,
  }) : super(
         discretionaryPositionals: positionals,
         options: <Option<Object?>>[
           ...GuidedCreateCommand.sharedOptions,
           ...options,
         ],
         flags: <Flag<Object?>>[...GuidedCreateCommand.sharedFlags, ...flags],
         examples: [
           DocumentationExample(
             literal:
                 'agent_resource ${kind.name} create --name example '
                 '--body-text "Instructions" --dry-run',
             description: 'Preview creating a native ${kind.name}.',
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
           ...ManualDocs.editorEnvs,
         ],
         seeAlso: [
           ManualDocs.commandRef([kind.name]),
           ManualDocs.lifecycleRef,
           ManualDocs.exitStatusesRef,
         ],
         additionalSections: [
           ManualDocs.reviewAndSafety(
             'Defaults to planning/preview unless `--apply` and explicit '
             'approval (`--yes` or interactive confirmation) are supplied. '
             'Validates profile, fields, and plan identity before writing.',
           ),
           ManualDocs.interaction(
             'Interactive sessions prompt for missing values or launch '
             '`VISUAL`/`EDITOR` when `--editor` is omitted. Cancelling exits '
             'with status 7 without writing. Pass `--unattended` to disable '
             'prompts.',
           ),
         ],
         conflicts: conflicts ?? GuidedCreateCommand.sharedConflicts,
       );

  /// The native resource kind of the command.
  final AuthoringKind kind;

  /// The guided authoring flow of the command.
  final GuidedAuthoringService guided;

  /// Whether the session of the process has a usable terminal.
  ///
  /// The check is injected so a test can state the capability of the
  /// session instead of depending on the terminal of the test runner.
  final bool Function()? terminal;

  /// The buffered standard input of the current invocation.
  String? _standardInput;

  /// The file system of the run.
  fslib.FileSystem get fileSystem => guided.fileSystem;

  /// The shared named options of the guided create commands.
  static final List<Option<Object?>> sharedOptions = <Option<Object?>>[
    GuidedCreateFields.profile,
    GuidedCreateFields.harness,
    GuidedCreateFields.scope,
    GuidedCreateFields.format,
    GuidedCreateFields.cwd,
    GuidedCreateFields.projectRoot,
    GuidedCreateFields.home,
    GuidedCreateFields.claudeConfigDir,
    GuidedCreateFields.codexHome,
    GuidedCreateFields.piAgentDir,
    GuidedCreateFields.geminiDir,
    GuidedCreateFields.stateDir,
    GuidedCreateFields.bodyFile,
    GuidedCreateFields.bodyText,
    GuidedCreateFields.name,
    GuidedCreateFields.description,
    GuidedCreateFields.model,
    GuidedCreateFields.tools,
    GuidedCreateFields.allowedTools,
    GuidedCreateFields.disallowedTools,
    GuidedCreateFields.metadata,
    GuidedCreateFields.skills,
    GuidedCreateFields.argumentHint,
    GuidedCreateFields.license,
    GuidedCreateFields.compatibility,
    GuidedCreateFields.output,
    GuidedCreateFields.planId,
    GuidedCreateFields.editor,
  ];

  /// The shared flags of the guided create commands.
  static final List<Flag<Object?>> sharedFlags = <Flag<Object?>>[
    GuidedCreateFields.bodyStdin,
    GuidedCreateFields.mainAgent,
    GuidedCreateFields.manage,
    GuidedCreateFields.apply,
    GuidedCreateFields.yes,
    GuidedCreateFields.dryRun,
    GuidedCreateFields.interactive,
    GuidedCreateFields.unattended,
    GuidedCreateFields.showInstructions,
  ];

  /// The incompatible explicit occurrences of the guided create commands.
  static const Map<String, List<String>> sharedConflicts =
      GuidedCreateFields.conflicts;

  /// The native profiles that the command supports.
  List<AuthoringProfile> get supportedProfiles;

  /// The canonical command path of the create route.
  String get commandPath;

  /// The authoring operation performed by this route.
  AuthoringOperation get operation => AuthoringOperation.create;

  /// The selected source of an edit, clone or compose route.
  String? sourcePath(ValueOf valueOf) => null;

  /// The question that confirms the publication.
  ///
  /// The guided flow and the bound-role route share one confirmation, so a
  /// caller never sees two different consent questions.
  GuidedConfirmationRequest get confirmation =>
      guided.confirmation ?? interactiveGuidedConfirmation;

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final format = valueOf(GuidedCreateFields.format);
    final interactive = resolveInteractive(valueOf, format);
    validatePublicationScope(valueOf, interactive);
    final options = await resolveOptions(valueOf, interactive);
    final inputs = await buildInputs(valueOf, interactive, options.scope);
    final outcome = await guided.run(
      GuidedAuthoringRequest(
        command: commandPath,
        inputs: inputs,
        apply: valueOf(GuidedCreateFields.apply),
        planId: valueOf(GuidedCreateFields.planId),
        interactive: interactive,
        editorChoice: valueOf(GuidedCreateFields.editor),
        showInstructions: valueOf(GuidedCreateFields.showInstructions),
        standardInput: _standardInput,
      ),
      options,
    );
    final rendered = renderOutcome(outcome, format);
    if (outcome.rejected) {
      throw MambaException(rendered, exitCode: 4);
    }
    if (!interactive || format != LifecycleOutputFormat.text) return rendered;
    return '$rendered\n${_explicitCommand(valueOf, inputs, options, outcome)}';
  }

  String _explicitCommand(
    ValueOf valueOf,
    AuthoringInputs inputs,
    LifecycleOptions options,
    GuidedAuthoringOutcome outcome,
  ) {
    final body = inputs.body;
    if (operation != AuthoringOperation.create &&
        operation != AuthoringOperation.clone &&
        operation != AuthoringOperation.edit) {
      return 'Explicit command omitted: this authoring operation cannot be represented safely.';
    }
    if (operation != AuthoringOperation.create && inputs.source.path == null) {
      return 'Explicit command omitted: the selected source cannot be represented safely.';
    }
    final useBodyFile =
        body?.kind == BodyInputKind.file && body?.filePath != null;
    final needsBody = operation != AuthoringOperation.clone;
    final fields = outcome.data['fields'];
    if (fields is! Map) {
      return _selectedFieldsOmission;
    }
    const supported = {
      'name',
      'description',
      'model',
      'tools',
      'mainAgent',
      'skills',
      'allowed-tools',
      'disallowed-tools',
      'metadata',
      'argument-hint',
      'license',
      'compatibility',
    };
    final intents = outcome.data['fieldIntents'];
    if (intents is! Map || intents.values.any((value) => value != 'supplied')) {
      return 'Explicit command omitted: selected field intents cannot be represented safely.';
    }
    if (intents.keys.any((key) => key is! String || !supported.contains(key))) {
      return _selectedFieldsOmission;
    }
    final words = <String>[
      ...commandPath.split(' '),
      '--profile',
      inputs.profile.name,
      '--scope',
      options.scope.name,
      if (operation != AuthoringOperation.create) ...[
        '--source',
        inputs.source.path!,
      ],
      if (needsBody && useBodyFile) ...[
        '--body-file',
        body!.filePath!,
      ] else if (needsBody)
        '--body-stdin',
    ];
    for (final entry in fields.entries) {
      if (intents[entry.key] != 'supplied') continue;
      final name = entry.key as String;
      final value = entry.value;
      final option = name == 'mainAgent' ? 'main-agent' : name;
      if (value is String) {
        words.addAll(['--$option', value]);
      } else if (value is List && value.every((item) => item is String)) {
        for (final item in value) {
          words.addAll(['--$option', item as String]);
        }
      } else if (name == 'mainAgent' && value == true) {
        words.add('--main-agent');
      } else if (name == 'metadata' &&
          value is Map &&
          value.values.every((item) => item is String)) {
        for (final item in value.entries) {
          words.addAll(['--metadata', '${item.key}=${item.value}']);
        }
      } else {
        return _selectedFieldsOmission;
      }
    }
    if (inputs.output != null) words.addAll(['--output', inputs.output!]);
    if (inputs.manage) words.add('--manage');
    for (final pair in <(String, String?)>[
      ('operation-dir', options.cwd),
      ('project-root', options.projectRoot),
      ('home', options.home),
      ('claude-config-dir', options.claudeConfigDir),
      ('codex-home', options.codexHome),
      ('pi-agent-dir', options.piAgentDir),
      ('gemini-dir', options.geminiDir),
      ('state-dir', options.stateDir),
    ]) {
      if (pair.$2 != null) words.addAll(['--${pair.$1}', pair.$2!]);
    }
    if (options.dryRun) words.add('--dry-run');
    if (valueOf(GuidedCreateFields.apply) && !options.dryRun) {
      words.addAll(['--apply', '--yes']);
    }
    words.add('--unattended');
    String quote(String value) {
      if (RegExp(r'^[A-Za-z0-9_./:-]+$').hasMatch(value)) return value;
      return Platform.isWindows
          ? "'${value.replaceAll("'", "''")}'"
          : "'${value.replaceAll("'", "'\\''")}'";
    }

    final guidance = !needsBody || useBodyFile
        ? ''
        : 'To replay, provide the original instruction text on stdin; it is not disclosed here.\n';
    return '${guidance}Explicit command (${Platform.isWindows ? 'PowerShell' : 'POSIX shell'}): '
        'agent_resource ${words.map(quote).join(' ')}';
  }

  @override
  Future<void> preRun(
    ValueOf valueOf,
    MambaReadContext context,
    ProcessedStandardInput? input,
  ) async {
    // The buffered standard input of this invocation. It is used only when
    // the body selection is the explicitly selected standard input.
    _standardInput = input?.utf8Text;
  }

  /// Whether the run may ask the operator a question.
  ///
  /// A machine-readable output never prompts, and an unattended run never
  /// prompts. The guided flow is the default on a usable terminal.
  bool resolveInteractive(ValueOf valueOf, LifecycleOutputFormat format) {
    final explicit = valueOf(GuidedCreateFields.interactive);
    final unattended = valueOf(GuidedCreateFields.unattended);
    if (explicit && unattended) {
      throw MambaException(
        '--interactive and --unattended conflict.',
        exitCode: 1,
      );
    }
    if (explicit && format == LifecycleOutputFormat.json) {
      throw MambaException(
        '--interactive and --format json conflict.',
        exitCode: 1,
      );
    }
    final hasTerminal = terminal?.call() ?? guided.hasTerminal;
    if (explicit && !hasTerminal) {
      throw MambaException(
        'The guided flow needs a usable terminal; supply every value '
        'explicitly with --unattended.',
        exitCode: 4,
      );
    }
    if (unattended || format == LifecycleOutputFormat.json) return false;
    return explicit || hasTerminal;
  }

  /// Require an explicit scope for unattended publication.
  void validatePublicationScope(ValueOf valueOf, bool interactive) {
    if (!interactive &&
        valueOf(GuidedCreateFields.apply) &&
        !valueOf(GuidedCreateFields.dryRun) &&
        valueOf(GuidedCreateFields.scope) == null) {
      throw MambaException(
        'Unattended publication requires explicit --scope project|user.',
        exitCode: 4,
      );
    }
  }

  /// Offers a separately resolvable user context when project context fails.
  Future<LifecycleOptions> resolveOptions(
    ValueOf valueOf,
    bool interactive,
  ) async {
    final options = buildOptions(valueOf);
    final resolved = await resolveInteractiveUserScope(
      options: options,
      fileSystem: fileSystem,
      interactive: interactive,
      scopeExplicit: valueOf(GuidedCreateFields.scope) != null,
      offerUserScope: () async =>
          (await guided.valueQuestion?.call(
            'Project context is unavailable. Use user scope instead? Type user to continue:',
          ))?.trim() ==
          'user',
    );
    if (resolved.cwd != options.cwd) {
      final paths = [
        valueOf(GuidedCreateFields.bodyFile),
        valueOf(GuidedCreateFields.output),
        sourcePath(valueOf),
      ].whereType<String>();
      if (paths.any((path) => !fileSystem.path.isAbsolute(path))) {
        throw MambaException(
          'User-scope fallback requires absolute source, body and output paths when the operation directory is unavailable.',
          exitCode: 4,
        );
      }
    }
    return resolved;
  }

  /// The lifecycle context of the run.
  LifecycleOptions buildOptions(ValueOf valueOf) => LifecycleOptions(
    processWorkingDirectory: fileSystem.currentDirectory.path,
    environment: Map<String, String>.unmodifiable(Platform.environment),
    scope: valueOf(GuidedCreateFields.scope) ?? LifecycleScope.project,
    cwd: valueOf(GuidedCreateFields.cwd),
    projectRoot: valueOf(GuidedCreateFields.projectRoot),
    home: valueOf(GuidedCreateFields.home),
    claudeConfigDir: valueOf(GuidedCreateFields.claudeConfigDir),
    codexHome: valueOf(GuidedCreateFields.codexHome),
    piAgentDir: valueOf(GuidedCreateFields.piAgentDir),
    geminiDir: valueOf(GuidedCreateFields.geminiDir),
    stateDir: valueOf(GuidedCreateFields.stateDir),
    dryRun: valueOf(GuidedCreateFields.dryRun),
    approved: valueOf(GuidedCreateFields.yes),
  );

  /// The named native inputs of the run.
  Future<AuthoringInputs> buildInputs(
    ValueOf valueOf,
    bool interactive,
    LifecycleScope scope,
  ) async {
    var profile =
        valueOf(GuidedCreateFields.profile) ??
        valueOf(GuidedCreateFields.harness);
    if (profile == null && interactive) {
      for (var attempt = 0; attempt < maxGuidedCorrectionAttempts; attempt++) {
        final answer = await guided.valueQuestion?.call(
          '${attempt == 0 ? '' : 'Invalid profile. '}'
          'Select a native profile '
          '(${supportedProfiles.map((value) => value.name).join(', ')}):',
        );
        if (answer == null || answer.trim().isEmpty) {
          throw MambaException('Profile selection cancelled.', exitCode: 7);
        }
        profile = supportedProfiles
            .where((value) => value.name == answer.trim())
            .firstOrNull;
        if (profile != null) break;
      }
    }
    if (profile == null) {
      throw MambaException(
        'Select the native profile explicitly with --profile or --harness '
        '(${supportedProfiles.map((value) => value.name).join(', ')}).',
        exitCode: 4,
      );
    }
    final matrix = NativeFieldMatrix.forKind(kind, profile);
    final skills = valueOf(GuidedCreateFields.skills);
    final skillsSpec = matrix.specFor('skills');
    if (skills != null &&
        skillsSpec != null &&
        skillsSpec.valueKind == NativeFieldValueKind.map) {
      throw MambaException(
        'The ${profile.name} ${kind.name} profile declares skills as a '
        'native table; the authoring input accepts a list of skill names '
        'only where the native form is a list.',
        exitCode: 4,
      );
    }
    return parseAuthoringInputs(
      operation: operation,
      kind: kind,
      profile: profile,
      scope: scope,
      sourcePath: sourcePath(valueOf),
      bodyFile: valueOf(GuidedCreateFields.bodyFile),
      bodyStandardInput: valueOf(GuidedCreateFields.bodyStdin),
      bodyText: valueOf(GuidedCreateFields.bodyText),
      fields: GuidedCreateFields.nativeFields(
        name: valueOf(GuidedCreateFields.name),
        description: valueOf(GuidedCreateFields.description),
        model: valueOf(GuidedCreateFields.model),
        tools: valueOf(GuidedCreateFields.tools),
        mainAgent: valueOf(GuidedCreateFields.mainAgent),
        skills: skills,
        allowedTools: valueOf(GuidedCreateFields.allowedTools),
        disallowedTools: valueOf(GuidedCreateFields.disallowedTools),
        metadata: valueOf(GuidedCreateFields.metadata),
        argumentHint: valueOf(GuidedCreateFields.argumentHint),
        license: valueOf(GuidedCreateFields.license),
        compatibility: valueOf(GuidedCreateFields.compatibility),
      ),
      manage: valueOf(GuidedCreateFields.manage),
      output: valueOf(GuidedCreateFields.output),
      allowDeferredBody: true,
    );
  }

  /// The rendered outcome of the run.
  String renderOutcome(
    GuidedAuthoringOutcome outcome,
    LifecycleOutputFormat format,
  ) {
    if (format == LifecycleOutputFormat.json) {
      return encodeGuidedOutcome(outcome);
    }
    final result = LifecycleResult(
      command: outcome.command,
      outcome: outcome.outcome,
      data: outcome.data,
      diagnostics: outcome.diagnostics,
    );
    return result.renderText();
  }
}
