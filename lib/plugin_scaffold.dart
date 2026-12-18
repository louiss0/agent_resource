import 'dart:io' show stdin, stdout;

import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'diagnostic_executor.dart';
import 'src/plugin/plugin_package_emitter.dart';
import 'src/plugin/plugin_placeholder_source.dart';
import 'src/plugin/plugin_file_observation.dart';
import 'src/plugin/interaction/plugin_interactive_scaffold_workflow.dart';
import 'src/plugin/plugin_creation_setup.dart';
import 'src/plugin/plugin_target.dart';
import 'src/services/plugin_publication_service.dart';
import 'src/services/plugin_scaffold_setup_service.dart';

final _namePositional = NormalPositional(
  'name',
  description: 'The manifest name; validated against the target rule.',
);
final _descriptionPositional = NormalPositional.optional(
  'description',
  description: 'The optional manifest description seed.',
);
final _targetOption = ChoiceOption<PluginTarget>(
  'target',
  choices: PluginTarget.values,
  description: 'The package envelope to scaffold.',
);
final _parentOption = StringOption(
  'parent',
  description: 'The parent directory; defaults to the working directory.',
);
final _editorOption = StringOption(
  'editor',
  description: 'The editor command pre-answer for instruction authoring.',
);
final _skillOption = RepeatableStringOption(
  'skill',
  description: 'Commit one Skill resource name; repeatable, name-only.',
);
final _agentOption = RepeatableStringOption(
  'agent',
  description: 'Commit one Agent resource name; repeatable, name-only.',
);
final _mcpOption = RepeatableStringOption(
  'mcp',
  description: 'Commit one MCP server entry name; repeatable, name-only.',
);

const _noInteractiveFlag = BooleanFlag(
  'no-interactive',
  description:
      'Create deterministic placeholder resources without any interaction.',
);

/// The fixed invocation handed to the interactive forms lane.
///
/// The lane is owned by the creation-forms tickets: this command only
/// parses, validates and gates before delegating. [seed] carries the
/// positional name and every validated pre-answer; [description] is the
/// optional positional manifest description seed; [editor] is the optional
/// `--editor` pre-answer.
final class PluginScaffoldInteractiveInvocation {
  const PluginScaffoldInteractiveInvocation({
    required this.seed,
    this.description,
    this.editor,
  });

  /// The validated positional and committed flag pre-answers.
  final PluginScaffoldSetupSeed seed;

  /// The optional positional manifest description seed.
  final String? description;

  /// The optional `--editor` pre-answer.
  final String? editor;
}

/// The interactive forms lane contract. Implementations own every Noctua
/// form, the editor handoff, review and the interactive publication flow;
/// they are composed outside this command.
typedef PluginScaffoldInteractiveLane = Future<String> Function(
  PluginScaffoldInteractiveInvocation invocation,
);

/// The `plugin scaffold` command surface.
///
/// The exact surface is the positional `<name> [description]`, `--target`,
/// `--parent`, the repeatable name-only `--skill`, `--agent` and `--mcp`
/// resource commitments, `--editor` and `--no-interactive`. Every prior
/// scaffold control — `--mode`, `--name`, TOML fragments,
/// metadata/presentation/asset flags, `--unattended`, `--format`,
/// `--dry-run`, `--apply`, `--plan-id`, `--yes`, `--show-content` and every
/// import or migration control — is removed and rejected by the parser as
/// an unknown option.
///
/// `--no-interactive` is the deterministic placeholder path: it requires an
/// explicit `--target` and at least one resource flag, conflicts with
/// `--editor`, never asks questions and publishes the inert placeholder
/// tree through the verified no-replace publication boundary. Interactive
/// invocation requires a usable terminal and delegates to the creation
/// forms lane after parsing, pre-answer validation and terminal gating.
final class PluginScaffoldCommand extends AppCommand {
  PluginScaffoldCommand({
    PluginScaffoldSetupService? setup,
    PluginPublicationService? publication,
    this._hasTerminal,
    this._interactiveLane,
    this._interactiveWorkflow,
    this._fileSystem = const local.LocalFileSystem(),
    super.recordVerbosity,
  }) : _setup = setup ?? PluginScaffoldSetupService(),
       _publication = publication ?? PluginPublicationService(),
       super(
         mandatoryPositionals: [_namePositional],
         discretionaryPositionals: [_descriptionPositional],
         options: [
           _targetOption,
           _parentOption,
           _editorOption,
           _skillOption,
           _agentOption,
           _mcpOption,
         ],
         flags: [_noInteractiveFlag],
         longDescription: '''Author one plugin package for one target.

The positional <name> is the manifest name; [description] seeds the manifest description. The repeatable --skill, --agent and --mcp flags commit resource names only — never content — before the forms begin.
Interactive operation presents the creation forms; --no-interactive instead writes deterministic placeholder files for exactly the committed resource names and never asks questions. Placeholders are incomplete author-only skeletons and may fail `plugin validate` until edited.
''',
       );

  final PluginScaffoldSetupService _setup;
  final PluginPublicationService _publication;
  final bool Function()? _hasTerminal;
  final PluginScaffoldInteractiveLane? _interactiveLane;
  final PluginInteractiveScaffoldWorkflow? _interactiveWorkflow;
  final fslib.FileSystem _fileSystem;

  @override
  String get name => 'scaffold';

  @override
  String get shortDescription =>
      'Author one plugin package through guided forms or placeholders.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final name = valueOf(_namePositional).trim();
    if (name.isEmpty) {
      throw MambaException('The plugin name must not be blank.', exitCode: 4);
    }
    final rawDescription = valueOf(_descriptionPositional);
    final description = rawDescription == null || rawDescription.isEmpty
        ? null
        : rawDescription;
    final target = valueOf(_targetOption);
    final parent = valueOf(_parentOption);
    final editor = valueOf(_editorOption);
    final skills = valueOf(_skillOption) ?? const <String>[];
    final agents = valueOf(_agentOption) ?? const <String>[];
    final mcps = valueOf(_mcpOption) ?? const <String>[];
    final noInteractive = valueOf(_noInteractiveFlag);

    if (noInteractive) {
      if (target == null) {
        throw MambaException(
          '--no-interactive requires an explicit --target.',
          exitCode: 4,
        );
      }
      if (editor != null) {
        throw MambaException(
          '--no-interactive conflicts with --editor; placeholders never '
          'open an editor.',
          exitCode: 4,
        );
      }
      if (skills.isEmpty && agents.isEmpty && mcps.isEmpty) {
        throw MambaException(
          '--no-interactive requires at least one of --skill, --agent or '
          '--mcp; it creates placeholders only for committed resource names.',
          exitCode: 4,
        );
      }
    }

    final seed = PluginScaffoldSetupSeed(
      packageName: name,
      target: target,
      parent: parent,
      explicitParent: parent != null,
      committedSkillNames: skills,
      committedAgentNames: agents,
      committedMcpServerNames: mcps,
    );
    try {
      _setup.preflightSeed(seed);
    } on PluginScaffoldSetupUsageException catch (error) {
      throw MambaException(error.message, exitCode: error.exitCode);
    }

    if (!noInteractive) {
      return _runInteractive(seed, description, editor);
    }
    return _publishPlaceholders(
      seed: seed,
      target: target!,
      parent: parent,
      description: description,
    );
  }

  /// Gates and delegates the interactive run to the creation forms lane.
  ///
  /// The terminal gate is part of this command: interactive authoring is
  /// impossible without one, and `--no-interactive` is the only terminal-
  /// free path. Unless a test lane is injected, the run composes the
  /// complete interactive workflow; there is never a line-prompt fallback.
  Future<String> _runInteractive(
    PluginScaffoldSetupSeed seed,
    String? description,
    String? editor,
  ) async {
    final terminal =
        _hasTerminal?.call() ?? (stdin.hasTerminal && stdout.hasTerminal);
    if (!terminal) {
      throw MambaException(
        'plugin scaffold requires a usable terminal for interactive '
        'authoring; use --no-interactive with explicit resource flags for '
        'terminal-free placeholder creation.',
        exitCode: 4,
      );
    }
    final lane =
        _interactiveLane ??
        (invocation) =>
            (_interactiveWorkflow ??
                    PluginInteractiveScaffoldWorkflow(
                      fileSystem: _fileSystem,
                      publication: _publication,
                      setupService: _setup,
                    ))
                .run(
                  seed: invocation.seed,
                  description: invocation.description,
                  editor: invocation.editor,
                );
    return lane(
      PluginScaffoldInteractiveInvocation(
        seed: seed,
        description: description,
        editor: editor,
      ),
    );
  }

  /// The deterministic `--no-interactive` placeholder publication.
  ///
  /// Builds the inert placeholder source for exactly the committed resource
  /// names, emits the target tree and publishes it through the verified
  /// no-replace boundary. Nothing is written before the publication
  /// boundary accepts, and an uncertain placement is recovery-required,
  /// never a success.
  Future<String> _publishPlaceholders({
    required PluginScaffoldSetupSeed seed,
    required PluginTarget target,
    required String? parent,
    required String? description,
  }) async {
    final String destination;
    try {
      destination = _setup.resolveNonInteractiveDestination(
        parent,
        seed.packageName,
      );
    } on PluginScaffoldSetupUsageException catch (error) {
      throw MambaException(error.message, exitCode: error.exitCode);
    }
    final source = const PluginPlaceholderSourceBuilder().build(
      name: seed.packageName,
      target: target,
      description: description,
      skillNames: seed.committedSkillNames,
      agentNames: seed.committedAgentNames,
      mcpNames: seed.committedMcpServerNames,
    );
    final package = const PluginPackageEmitter().emit(source, target);
    final expected = <PluginScaffoldFileObservation>[
      for (final file in package.files)
        PluginScaffoldFileObservation(
          path: file.path,
          byteLength: file.bytes.length,
          sha256: sha256.convert(file.bytes).toString(),
        ),
    ];
    final result = await _publication.publish(
      PluginPublicationRequest(
        destination: destination,
        package: package,
        expected: expected,
      ),
    );
    if (result.status == PluginPublicationStatus.uncertain) {
      // An uncertain placement is recovery-required, never a success: the
      // report travels on stderr inside the exception with status 1.
      throw MambaException(
        'The publication outcome is uncertain and requires reviewed '
        'recovery: ${result.detail ?? 'the placement could not be verified'}'
        '${result.stagedPath != null ? ' Staging evidence remains at ${result.stagedPath}.' : ''}',
        exitCode: 1,
      );
    }
    final buffer = StringBuffer()
      ..writeln(
        'Scaffolded placeholder plugin package '
        '"${seed.packageName}" for ${target.spelling} at $destination.',
      )
      ..writeln('Files:');
    for (final file in package.files) {
      buffer.writeln('  ${file.path}');
    }
    buffer.writeln(
      'Warning: placeholders are incomplete author-only skeletons; they '
      'carry no real instructions, name no real executable or endpoint, and '
      'may fail `plugin validate` until edited.',
    );
    return buffer.toString();
  }
}
