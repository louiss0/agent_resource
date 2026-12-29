import 'dart:io' show stdin, stdout;

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'diagnostic_executor.dart';
import 'src/manual_docs.dart';
import 'src/plugin/plugin_package_emitter.dart';
import 'src/plugin/plugin_package_report.dart';
import 'src/plugin/plugin_package_source.dart';
import 'src/plugin/plugin_package_validator.dart';
import 'src/plugin/plugin_placeholder_source.dart';
import 'src/plugin/interaction/plugin_interactive_scaffold_workflow.dart';
import 'src/plugin/plugin_agent_import.dart';
import 'src/plugin/plugin_creation_setup.dart';
import 'src/plugin/plugin_import_resolver.dart';
import 'src/plugin/plugin_mcp_import.dart';
import 'src/plugin/plugin_remote_locator.dart';
import 'src/plugin/plugin_schema_parser.dart';
import 'src/plugin/plugin_skill_import.dart';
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
final _skillOption = RepeatableStringOption(
  'skill',
  description:
      'Commit one Skill name, or one Skill JSON object in --schema mode.',
);
final _agentOption = RepeatableStringOption(
  'agent',
  description:
      'Commit one Agent name, or one Agent JSON object in --schema mode.',
);
final _mcpOption = RepeatableStringOption(
  'mcp',
  description:
      'Commit one MCP server name, or one MCP JSON object in --schema mode.',
);
final _importSkillOption = RepeatableStringOption(
  'import-skill',
  description: 'Import one Skill from an exact local skill folder path.',
);
final _importAgentOption = RepeatableStringOption(
  'import-agent',
  description: 'Import one Agent from an exact local agent file path.',
);
final _importMcpOption = RepeatableStringOption(
  'import-mcp',
  description: 'Import one MCP server entry from a local MCP config file.',
);
final _approveImportOption = RepeatableStringOption(
  'approve-import',
  description: 'Approve non-safety conversion omissions for one named imported resource.',
);

const _cwdFlag = BooleanFlag(
  'cwd',
  description:
      'Use the current working directory as the plugin root; cannot be '
      'combined with --parent.',
);
const _noInteractiveFlag = BooleanFlag(
  'no-interactive',
  description: 'Create resources without any terminal interaction (placeholders by default, or authored JSON with --schema).',
);
const _schemaFlag = BooleanFlag(
  'schema',
  description: 'With --no-interactive, accept one JSON object per --skill, --agent, or --mcp.',
);

/// The fixed invocation handed to the interactive forms lane.
///
/// The lane is owned by the creation-forms tickets: this command only
/// parses, validates and gates before delegating. [seed] carries the
/// positional name and every validated pre-answer; [description] is the
/// optional positional manifest description seed.
final class PluginScaffoldInteractiveInvocation {
  const PluginScaffoldInteractiveInvocation({
    required this.seed,
    this.description,
    this.importSkillLocators = const <String>[],
    this.importAgentLocators = const <String>[],
    this.importMcpLocators = const <String>[],
    this.approvedImportNames = const <String>[],
  });

  /// The validated positional and committed flag pre-answers.
  final PluginScaffoldSetupSeed seed;

  /// The optional positional manifest description seed.
  final String? description;

  /// Repeatable `--import-skill` locators passed on the command line.
  final List<String> importSkillLocators;

  /// Repeatable `--import-agent` locators passed on the command line.
  final List<String> importAgentLocators;

  /// Repeatable `--import-mcp` locators passed on the command line.
  final List<String> importMcpLocators;

  /// Repeatable `--approve-import` resource names passed on the command line.
  final List<String> approvedImportNames;
}

/// The interactive forms lane contract. Implementations own every Noctua
/// form, review and the interactive publication flow; they are composed
/// outside this command.
typedef PluginScaffoldInteractiveLane = Future<String> Function(
  PluginScaffoldInteractiveInvocation invocation,
);

/// The `plugin scaffold` command surface.
///
/// The exact surface is the positional `<name> [description]`, `--target`,
/// `--parent`, `--cwd`, the repeatable `--skill`, `--agent` and `--mcp`
/// resource flags and `--no-interactive`/`--schema`. Every prior scaffold
/// control —
/// `--mode`, `--name`, `--editor`, TOML fragments,
/// metadata/presentation/asset flags, `--unattended`, `--format`,
/// `--dry-run`, `--apply`, `--plan-id`, `--yes`, `--show-content` and every
/// import or migration control — is removed and rejected by the parser as
/// an unknown option.
///
/// `--no-interactive` is the deterministic terminal-free path: it requires
/// an explicit `--target` and at least one resource flag, never asks
/// questions and publishes through the verified no-replace publication
/// boundary. Without `--schema` the resource flags carry bare names and
/// the inert placeholder tree is published; with `--schema` each flag
/// occurrence carries one JSON object describing a fully authored
/// resource, which is validated before anything is written. Interactive
/// invocation requires a usable terminal and delegates to the creation
/// forms lane after parsing, pre-answer validation and terminal gating.
final class PluginScaffoldCommand extends AppCommand {
  PluginScaffoldCommand({
    PluginScaffoldSetupService? setup,
    PluginPublicationService? publication,
    this._hasTerminal,
    this._interactiveLane,
    this._fileSystem = const local.LocalFileSystem(),
    super.recordVerbosity,
  }) : _setup = setup ?? PluginScaffoldSetupService(fileSystem: _fileSystem),
       _publication =
           publication ?? PluginPublicationService(fileSystem: _fileSystem),
       super(
         mandatoryPositionals: [_namePositional],
         discretionaryPositionals: [_descriptionPositional],
         options: [
           _targetOption,
           _parentOption,
           _skillOption,
           _agentOption,
           _mcpOption,
           _importSkillOption,
           _importAgentOption,
           _importMcpOption,
           _approveImportOption,
         ],
         flags: [_cwdFlag, _noInteractiveFlag, _schemaFlag],
         longDescription: '''Author one plugin package for one target.

The positional <name> is the manifest name; [description] seeds the manifest description.

Operation modes:
1. Interactive authoring (default): presents guided forms with multiline instruction-body fields for Skills and Agents. Repeatable --skill, --agent and --mcp flags commit resource names only before the forms begin.
2. Placeholder creation (--no-interactive): writes deterministic inert placeholder skeletons for bare resource names without a terminal. Placeholders may fail `plugin validate` until edited.
3. Schema authoring (--no-interactive --schema): accepts one complete JSON object per --skill, --agent or --mcp occurrence, validates the authored package before writing, and publishes without prompts or review.

Destination: by default the package is created as <parent>/<name>/ under --parent or the working directory. With --cwd the current working directory itself is the plugin root and the package merges into it — same-path files are overwritten, unrelated entries are preserved, and a non-empty directory asks for confirmation interactively while --no-interactive proceeds. --cwd and --parent cannot be combined.

Schema-mode JSON examples (quote JSON carefully for your shell, e.g. single quotes in POSIX shells, and never pass real credential values in command-line arguments):
  Skill:
    --skill '{"name":"reviewer","description":"Reviews code.","body":"# Review instructions\\n\\nRead the diff carefully.","modelInvocable":false,"scriptFiles":["./tools/review.sh"],"referenceFiles":["./docs/review-policy.md"],"assetFiles":["./images/example.png"]}'
  Agent:
    --agent '{"name":"security-reviewer","description":"Reviews changes for security issues.","body":"# Security instructions\\n\\nLook for vulnerabilities.","tools":["read_file","grep"]}'
  MCP stdio:
    --mcp '{"name":"local-tools","transport":"stdio","command":"node","args":["./server.js"],"env":{"LOG_LEVEL":"info"},"cwd":"\${PLUGIN_ROOT}"}'
  MCP HTTP:
    --mcp '{"name":"remote-search","transport":"http","url":"https://example.com/mcp","headers":{"Accept":"application/json"}}'
''',
         examples: const [
           DocumentationExample(
             literal:
                 'agent_resource plugin scaffold demo --target generic '
                 '--no-interactive --skill alpha',
             description: 'Create a generic placeholder plugin package.',
           ),
         ],
         exitStatuses: [
           ManualDocs.status1Usage(),
           ManualDocs.status2Invalid(),
           ManualDocs.status4Refused(),
           ManualDocs.status6Recovery(),
           ManualDocs.status7Cancelled(),
         ],
         seeAlso: [
           ManualDocs.pluginRef,
           ManualDocs.commandRef(['plugin']),
           ManualDocs.commandRef(['plugin', 'validate']),
           ManualDocs.exitStatusesRef,
         ],
         additionalSections: [
           ManualDocs.reviewAndSafety(
             'Refuses occupied destinations when `--cwd` is not set. In `--cwd` '
             'mode, same-path files are overwritten while unrelated entries are '
             'preserved. `--schema` validates all authored JSON objects, '
             'rejects credential-like keys without echoing values, and refuses '
             'duplicate names or budget violations before writing.',
           ),
           ManualDocs.interaction(
             'Interactive authoring requires a usable terminal and guides '
             'through forms with multiline instruction bodies. Cancelling exits '
             'with status 7 without writing. Pass `--no-interactive` for '
             'unattended placeholder or `--schema` creation.',
           ),
         ],
       );

  final PluginScaffoldSetupService _setup;
  final PluginPublicationService _publication;
  final bool Function()? _hasTerminal;
  final PluginScaffoldInteractiveLane? _interactiveLane;
  final fslib.FileSystem _fileSystem;

  late final PluginImportResolver _imports = PluginImportResolver(
    fileSystem: _fileSystem,
  );

  @override
  String get name => 'scaffold';

  @override
  String get shortDescription =>
      'Author one plugin package through guided forms, placeholders, or JSON.';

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
    final cwd = valueOf(_cwdFlag);
    final skills = valueOf(_skillOption) ?? const <String>[];
    final agents = valueOf(_agentOption) ?? const <String>[];
    final mcps = valueOf(_mcpOption) ?? const <String>[];
    final importSkills = valueOf(_importSkillOption) ?? const <String>[];
    final importAgents = valueOf(_importAgentOption) ?? const <String>[];
    final importMcps = valueOf(_importMcpOption) ?? const <String>[];
    final approvedImports = valueOf(_approveImportOption) ?? const <String>[];
    final noInteractive = valueOf(_noInteractiveFlag);
    final schema = valueOf(_schemaFlag);

    if (target != null && importAgents.isNotEmpty) {
      try {
        ensureTargetSupportsAgentImport(target);
      } on PluginAgentImportException catch (error) {
        throw MambaException(error.message, exitCode: error.exitCode);
      }
    }

    if (schema && !noInteractive) {
      throw MambaException('--schema requires --no-interactive.', exitCode: 1);
    }

    if (noInteractive) {
      if (target == null) {
        throw MambaException(
          '--no-interactive requires an explicit --target.',
          exitCode: 1,
        );
      }
      if (skills.isEmpty &&
          agents.isEmpty &&
          mcps.isEmpty &&
          importSkills.isEmpty &&
          importAgents.isEmpty &&
          importMcps.isEmpty) {
        throw MambaException(
          '--no-interactive requires at least one of --skill, --agent, '
          '--mcp, --import-skill, --import-agent or --import-mcp; it creates '
          'resources only for explicit resource flags.',
          exitCode: 1,
        );
      }
    }

    if (schema) {
      return _publishSchema(
        packageName: name,
        target: target!,
        parent: parent,
        cwd: cwd,
        description: description,
        skillJsonList: skills,
        agentJsonList: agents,
        mcpJsonList: mcps,
        importSkillLocators: importSkills,
        importAgentLocators: importAgents,
        importMcpLocators: importMcps,
        approvedImportNames: approvedImports,
      );
    }

    final seed = PluginScaffoldSetupSeed(
      packageName: name,
      target: target,
      parent: parent,
      explicitParent: parent != null,
      cwd: cwd,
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
      return _runInteractive(
        seed,
        description,
        importSkills,
        importAgentLocators: importAgents,
        importMcpLocators: importMcps,
        approvedImportNames: approvedImports,
      );
    }
    return _publishPlaceholders(
      seed: seed,
      target: target!,
      parent: parent,
      cwd: cwd,
      description: description,
      importSkillLocators: importSkills,
      importAgentLocators: importAgents,
      importMcpLocators: importMcps,
      approvedImportNames: approvedImports,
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
    List<String> importSkillLocators, {
    List<String> importAgentLocators = const <String>[],
    List<String> importMcpLocators = const <String>[],
    List<String> approvedImportNames = const <String>[],
  }) async {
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
            PluginInteractiveScaffoldWorkflow(
              fileSystem: _fileSystem,
              publication: _publication,
              setupService: _setup,
            ).run(
              seed: invocation.seed,
              description: invocation.description,
              importSkillLocators: invocation.importSkillLocators,
              importAgentLocators: invocation.importAgentLocators,
              importMcpLocators: invocation.importMcpLocators,
              approvedImportNames: invocation.approvedImportNames,
            );
    return lane(
      PluginScaffoldInteractiveInvocation(
        seed: seed,
        description: description,
        importSkillLocators: importSkillLocators,
        importAgentLocators: importAgentLocators,
        importMcpLocators: importMcpLocators,
        approvedImportNames: approvedImportNames,
      ),
    );
  }

  /// The deterministic `--no-interactive` placeholder publication.
  ///
  /// Builds the inert placeholder source for exactly the committed resource
  /// names, emits the target tree and publishes it through the verified
  /// boundary — the no-replace move, or the directory merge under `--cwd`.
  /// Nothing is written before the publication boundary accepts, and an
  /// uncertain placement is recovery-required, never a success.
  Future<String> _publishPlaceholders({
    required PluginScaffoldSetupSeed seed,
    required PluginTarget target,
    required String? parent,
    required bool cwd,
    required String? description,
    List<String> importSkillLocators = const <String>[],
    List<String> importAgentLocators = const <String>[],
    List<String> importMcpLocators = const <String>[],
    List<String> approvedImportNames = const <String>[],
  }) async {
    final approvedNames = approvedImportNames.toSet();
    final List<PluginImportedSkill> importedSkills;
    final List<PluginImportedAgent> importedAgents;
    final List<PluginImportedMcpServer> importedMcps;
    try {
      importedSkills = <PluginImportedSkill>[
        for (final locator in importSkillLocators)
          await _imports.resolveSkill(locator),
      ];
      throwIfPluginSkillCollisions(
        checkPluginSkillCollisions(
          imported: importedSkills,
          freshNames: seed.committedSkillNames,
        ),
      );
      importedAgents = <PluginImportedAgent>[
        for (final locator in importAgentLocators)
          await _imports.resolveAgent(
            locator,
            target: target,
            approvedNames: approvedNames,
          ),
      ];
      throwIfPluginAgentCollisions(
        imported: importedAgents,
        freshNames: seed.committedAgentNames,
      );
      importedMcps = <PluginImportedMcpServer>[
        for (final locator in importMcpLocators)
          await _imports.resolveMcp(locator),
      ];
      throwIfPluginMcpCollisions(
        imported: importedMcps,
        freshNames: seed.committedMcpServerNames,
      );
    } on PluginSkillImportException catch (error) {
      throw MambaException(error.message, exitCode: error.exitCode);
    } on PluginAgentImportException catch (error) {
      throw MambaException(error.message, exitCode: error.exitCode);
    } on PluginMcpImportException catch (error) {
      throw MambaException(error.message, exitCode: error.exitCode);
    } on PluginRemoteLocatorException catch (error) {
      throw MambaException(error.message, exitCode: error.exitCode);
    }
    _ensureApprovalsBound(approvedNames, <String>{
      for (final i in importedSkills) i.name,
      for (final i in importedAgents) i.name,
      for (final i in importedMcps) i.name,
    });
    final destination = _resolveDestination(parent, cwd, seed.packageName);
    final placeholderSource = const PluginPlaceholderSourceBuilder().build(
      name: seed.packageName,
      target: target,
      description: description,
      skillNames: seed.committedSkillNames,
      agentNames: seed.committedAgentNames,
      mcpNames: seed.committedMcpServerNames,
    );
    final hasImports =
        importedSkills.isNotEmpty ||
        importedAgents.isNotEmpty ||
        importedMcps.isNotEmpty;
    final source = !hasImports
        ? placeholderSource
        : PluginPackageSource(
            metadata: placeholderSource.metadata,
            skills: <PluginSkill>[
              ...placeholderSource.skills,
              for (final imported in importedSkills) imported.skill,
            ],
            mcpServers: <PluginMcpServer>[
              ...placeholderSource.mcpServers,
              for (final imported in importedMcps) imported.server,
            ],
            supportingFiles: placeholderSource.supportingFiles,
            authoredSkills: placeholderSource.authoredSkills,
            agents: <PluginAuthoredAgent>[
              ...placeholderSource.agents,
              for (final imported in importedAgents) imported.agent,
            ],
            presentation: placeholderSource.presentation,
          );
    final package = const PluginPackageEmitter().emit(source, target);
    final result = await _publish(
      PluginPublicationRequest.forPackage(
        destination: destination,
        package: package,
      ),
      merge: cwd,
    );
    if (result.status == PluginPublicationStatus.uncertain) {
      // An uncertain placement is recovery-required, never a success: the
      // report travels on stderr inside the exception with status 1.
      throw MambaException(
        pluginPublicationUncertainMessage(result),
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
    for (final line in _imports.evidence) {
      buffer.writeln('Import evidence: $line');
    }
    buffer.writeln(
      'Warning: placeholders are incomplete author-only skeletons; they '
      'carry no real instructions, name no real executable or endpoint, and '
      'may fail `plugin validate` until edited.',
    );
    return buffer.toString();
  }

  /// The terminal-free `--no-interactive --schema` authored publication.
  Future<String> _publishSchema({
    required String packageName,
    required PluginTarget target,
    required String? parent,
    required bool cwd,
    required String? description,
    required List<String> skillJsonList,
    required List<String> agentJsonList,
    required List<String> mcpJsonList,
    List<String> importSkillLocators = const <String>[],
    List<String> importAgentLocators = const <String>[],
    List<String> importMcpLocators = const <String>[],
    List<String> approvedImportNames = const <String>[],
  }) async {
    final approvedNames = approvedImportNames.toSet();
    final PluginParsedSchemaResources parsed;
    final List<PluginImportedSkill> importedSkills;
    final List<PluginImportedAgent> importedAgents;
    final List<PluginImportedMcpServer> importedMcps;
    try {
      _setup.preflightSeed(
        PluginScaffoldSetupSeed(
          packageName: packageName,
          target: target,
          parent: parent,
          explicitParent: parent != null,
          cwd: cwd,
        ),
      );
      parsed = PluginSchemaParser(fileSystem: _fileSystem).parse(
        target: target,
        skillJsonList: skillJsonList,
        agentJsonList: agentJsonList,
        mcpJsonList: mcpJsonList,
      );
      importedSkills = <PluginImportedSkill>[
        for (final locator in importSkillLocators)
          await _imports.resolveSkill(locator),
      ];
      throwIfPluginSkillCollisions(
        checkPluginSkillCollisions(
          imported: importedSkills,
          freshNames: <String>[for (final skill in parsed.skills) skill.name],
        ),
      );
      importedAgents = <PluginImportedAgent>[
        for (final locator in importAgentLocators)
          await _imports.resolveAgent(
            locator,
            target: target,
            approvedNames: approvedNames,
          ),
      ];
      throwIfPluginAgentCollisions(
        imported: importedAgents,
        freshNames: <String>[for (final agent in parsed.agents) agent.name],
      );
      importedMcps = <PluginImportedMcpServer>[
        for (final locator in importMcpLocators)
          await _imports.resolveMcp(locator),
      ];
      throwIfPluginMcpCollisions(
        imported: importedMcps,
        freshNames: <String>[
          for (final server in parsed.mcpServers) server.name,
        ],
      );
      _setup.preflightSeed(
        PluginScaffoldSetupSeed(
          packageName: packageName,
          target: target,
          parent: parent,
          explicitParent: parent != null,
          cwd: cwd,
          committedSkillNames: <String>[
            for (final skill in parsed.skills) skill.name,
          ],
          committedAgentNames: <String>[
            for (final agent in parsed.agents) agent.name,
          ],
          committedMcpServerNames: <String>[
            for (final server in parsed.mcpServers) server.name,
          ],
        ),
      );
    } on PluginScaffoldSetupUsageException catch (error) {
      throw MambaException(error.message, exitCode: error.exitCode);
    } on PluginSchemaParseException catch (error) {
      throw MambaException(error.message, exitCode: error.exitCode);
    } on PluginSkillImportException catch (error) {
      throw MambaException(error.message, exitCode: error.exitCode);
    } on PluginAgentImportException catch (error) {
      throw MambaException(error.message, exitCode: error.exitCode);
    } on PluginMcpImportException catch (error) {
      throw MambaException(error.message, exitCode: error.exitCode);
    } on PluginRemoteLocatorException catch (error) {
      throw MambaException(error.message, exitCode: error.exitCode);
    }
    _ensureApprovalsBound(approvedNames, <String>{
      for (final i in importedSkills) i.name,
      for (final i in importedAgents) i.name,
      for (final i in importedMcps) i.name,
    });

    final destination = _resolveDestination(parent, cwd, packageName);

    final source = PluginPackageSource(
      metadata: PluginMetadata(name: packageName, description: description),
      skills: <PluginSkill>[
        for (final imported in importedSkills) imported.skill,
      ],
      authoredSkills: parsed.skills,
      agents: <PluginAuthoredAgent>[
        ...parsed.agents,
        for (final imported in importedAgents) imported.agent,
      ],
      mcpServers: <PluginMcpServer>[
        ...parsed.mcpServers,
        for (final imported in importedMcps) imported.server,
      ],
    );
    final PluginEmittedPackage package;
    try {
      package = const PluginPackageEmitter().emit(source, target);
    } on MambaException catch (error) {
      throw MambaException(error.message, exitCode: 4);
    }

    final validation = validatePluginPackageInMemory(package);
    if (!validation.valid) {
      throw MambaException(
        _renderSchemaValidationFailure(validation),
        exitCode: 4,
      );
    }

    final result = await _publish(
      PluginPublicationRequest.forPackage(
        destination: destination,
        package: package,
        validateStaged: (stagedRoot) async {
          final report = PluginPackageValidator(fileSystem: _fileSystem)
              .validate(stagedRoot, target);
          if (!report.valid) {
            throw MambaException(
              'The staged package no longer passes static validation; '
              'nothing was published.\n'
              '${_renderSchemaValidationFailure(report)}',
              exitCode: 4,
            );
          }
        },
      ),
      merge: cwd,
    );
    if (result.status == PluginPublicationStatus.uncertain) {
      throw MambaException(
        pluginPublicationUncertainMessage(result),
        exitCode: 1,
      );
    }

    final buffer = StringBuffer()
      ..writeln(
        'Scaffolded authored plugin package '
        '"$packageName" for ${target.spelling} at $destination.',
      )
      ..writeln('Files:');
    for (final file in package.files) {
      buffer.writeln('  ${file.path}');
    }
    for (final line in _imports.evidence) {
      buffer.writeln('Import evidence: $line');
    }
    return buffer.toString();
  }

  /// `--approve-import` binds to a resource name precisely, so an approval
  /// can never cover an unknown or unreviewed resource.
  void _ensureApprovalsBound(
    Set<String> approvedNames,
    Set<String> importedNames,
  ) {
    for (final name in approvedNames) {
      if (!importedNames.contains(name)) {
        throw MambaException(
          '--approve-import "$name" does not name any imported resource.',
          exitCode: 4,
        );
      }
    }
  }

  /// Publishes [request] through the boundary matching the destination
  /// mode: the verified no-replace move, or the directory merge when `--cwd`
  /// made an existing directory the plugin root.
  Future<PluginPublicationResult> _publish(
    PluginPublicationRequest request, {
    required bool merge,
  }) {
    return merge
        ? _publication.publishIntoDirectory(request)
        : _publication.publish(request);
  }

  /// Resolves the absolute publish destination for a terminal-free run:
  /// the current working directory under `--cwd`, or `<parent>/<name>`
  /// otherwise.
  String _resolveDestination(String? parent, bool cwd, String packageName) {
    try {
      return cwd
          ? _setup.resolveNonInteractivePluginDirectory()
          : _setup.resolveNonInteractiveDestination(parent, packageName);
    } on PluginScaffoldSetupUsageException catch (error) {
      throw MambaException(error.message, exitCode: error.exitCode);
    }
  }

  static String _renderSchemaValidationFailure(PluginPackageReport report) {
    final buffer = StringBuffer(
      'Static plugin package validation failed; nothing was published.\n'
      'Diagnostics:',
    );
    for (final diagnostic in report.diagnostics) {
      buffer.write(
        '\n  [${diagnostic.severity.name}] ${diagnostic.code}'
        '${diagnostic.field == null ? '' : ' ${diagnostic.field}'}: '
        '${diagnostic.message}',
      );
    }
    return buffer.toString();
  }
}
