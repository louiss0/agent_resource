/// The resource-centered `tokens` and `view` subcommands shared by the
/// Skill, Prompt, Agent, and Context groups (ADR-0009).
library;

import 'dart:convert';
import 'dart:io';

import 'package:file/file.dart' as fslib;
import 'package:mamba/mamba.dart';
import 'package:nocterm/nocterm.dart' show runApp, shutdownApp;

import '../../lifecycle.dart' show LifecycleOutputFormat;
import '../../tokenizer.dart';
import '../harness/harness_id.dart';
import '../lifecycle/lifecycle_context.dart';
import '../lifecycle/lifecycle_scope.dart';
import '../manual_docs.dart';
import '../services/token_visualization_service.dart';
import 'instruction_discovery.dart';
import 'instruction_document.dart';
import 'token_viewer_app.dart';

/// Selects one discovery candidate interactively, or returns `null` when
/// the operator cancels.
typedef InstructionCandidatePicker = Future<InstructionCandidate?> Function(
  List<InstructionCandidate> candidates,
);

/// The shared visualization seam handed to each resource command group by
/// the composition root.
typedef InstructionVisualizationSeam = ({
  TokenVisualizationService service,
  InstructionDiscoveryService discovery,
  InstructionCandidatePicker picker,
  bool Function() hasTerminal,
});

/// The optional positional resource name or Context file path, shared by
/// both commands of a kind so `valueOf` sees the registered instance.
final _positionals = <InstructionResourceKind, OptionalPositional<String>>{
  for (final kind in InstructionResourceKind.values)
    kind: _resourcePositional(kind),
};

OptionalPositional<String> _resourcePositional(InstructionResourceKind kind) =>
    NormalPositional.optional(
      'resource',
      description: switch (kind) {
        InstructionResourceKind.context =>
          'Context file path to tokenize. Omit for interactive discovery.',
        _ =>
          'Resource name to resolve through native discovery. Omit for '
              'interactive discovery; pass --as-path to treat it as a path.',
      },
    );

final _scopeOption = ChoiceOption(
  'scope',
  choices: LifecycleScope.values,
  description:
      'Discovery scope: project, user, or all (the default when omitted).',
);

final _harnessOption = ChoiceOption(
  'harness',
  choices: HarnessId.values,
  description:
      'Consuming harness lens for discovery, validity, and metadata fields.',
);

final _tokenizerOption = StringOption.withDefault(
  'tokenizer',
  defaultValue: TokenizerRegistry.defaultProfileId,
  description: 'Exact tokenizer profile id.',
);

final _formatOption = ChoiceOption.withDefault(
  'format',
  choices: LifecycleOutputFormat.values,
  defaultValue: LifecycleOutputFormat.text,
  description: 'Report format.',
);

final _scanDirOption = FolderPathOption(
  'scan-dir',
  description:
      'Working directory inside the project for discovery and inventory '
      'context; must end in a path separator.',
);
final _projectRootOption = FolderPathOption(
  'project-root',
  description: 'Explicit project boundary containing the scan directory.',
);
final _homeOption = FolderPathOption(
  'home',
  description: 'Home directory for user-scope context.',
);
final _stateDirOption = FolderPathOption(
  'state-dir',
  description: 'User lifecycle state directory.',
);
final _claudeConfigDirOption = FolderPathOption(
  'claude-config-dir',
  description: 'Claude personal configuration directory.',
);
final _codexHomeOption = FolderPathOption(
  'codex-home',
  description: 'Codex home directory.',
);
final _piAgentDirOption = FolderPathOption(
  'pi-agent-dir',
  description: 'Pi user Agent directory.',
);
final _geminiDirOption = FolderPathOption(
  'gemini-dir',
  description: 'Antigravity user root; config/agents is its Agent root.',
);
final _readRootsOption = RepeatableFolderPathOption(
  'read-root',
  description: 'Additional read-only Claude project root.',
);

List<Option<Object?>> _inventoryOptions() => <Option<Object?>>[
  _scopeOption,
  _harnessOption,
  _scanDirOption,
  _projectRootOption,
  _homeOption,
  _stateDirOption,
  _claudeConfigDirOption,
  _codexHomeOption,
  _piAgentDirOption,
  _geminiDirOption,
  _readRootsOption,
];

/// Shared resolution of the optional positional into a concrete resource
/// path. Returns `null` when omitted-position discovery finds no
/// candidates; the caller renders the success notification.
abstract final class _InstructionResolver {
  static Future<String?> resolve({
    required InstructionResourceKind kind,
    required String? positional,
    required bool asPath,
    required bool scopeExplicit,
    required HarnessId? harness,
    required bool interactive,
    required InstructionDiscoveryService discovery,
    required InstructionCandidatePicker pick,
    required LifecycleOptions Function() options,
  }) async {
    if (kind == InstructionResourceKind.context) {
      if (positional != null) {
        if (scopeExplicit || harness != null) {
          throw MambaException(
            '--scope and --harness are discovery filters and cannot be '
            'combined with an explicit Context path.',
          );
        }
        return positional;
      }
      return _discover(
        kind: kind,
        interactive: interactive,
        discovery: discovery,
        pick: pick,
        options: options(),
        harness: harness,
      );
    }

    if (asPath) {
      if (positional == null) {
        throw MambaException(
          '--as-path requires a resource path as the positional argument.',
        );
      }
      return positional;
    }

    if (positional != null) {
      final name = positional.trim();
      final candidates = await discovery.discover(
        kind: kind,
        options: options(),
        harness: harness,
      );
      final matches = candidates
          .where((candidate) => candidate.names.contains(name))
          .toList(growable: false);
      if (matches.isEmpty) {
        throw MambaException(
          'No ${kind.wireName} named "$name" was found in the selected '
          'scope${harness == null ? '' : ' for harness ${harness.name}'}. '
          'Check the name or broaden --scope/--harness.',
          exitCode: 4,
        );
      }
      return _select(matches, kind: kind, interactive: interactive, pick: pick);
    }

    return _discover(
      kind: kind,
      interactive: interactive,
      discovery: discovery,
      pick: pick,
      options: options(),
      harness: harness,
    );
  }

  static Future<String?> _discover({
    required InstructionResourceKind kind,
    required bool interactive,
    required InstructionDiscoveryService discovery,
    required InstructionCandidatePicker pick,
    required LifecycleOptions options,
    required HarnessId? harness,
  }) async {
    if (!interactive) {
      throw MambaException(
        'Omitted-position ${kind.wireName} discovery requires an '
        'interactive text session; supply a resource '
        '${kind == InstructionResourceKind.context ? 'path' : 'name or --as-path'}.',
      );
    }
    final candidates = await discovery.discover(
      kind: kind,
      options: options,
      harness: harness,
    );
    if (candidates.isEmpty) return null;
    return _select(candidates, kind: kind, interactive: true, pick: pick);
  }

  static Future<String> _select(
    List<InstructionCandidate> candidates, {
    required InstructionResourceKind kind,
    required bool interactive,
    required InstructionCandidatePicker pick,
  }) async {
    if (candidates.length == 1) return candidates.single.path;
    if (!interactive) {
      final listing = candidates
          .map((candidate) => '  ${candidate.path}')
          .join('\n');
      throw MambaException(
        'The ${kind.wireName} name matches ${candidates.length} resources. '
        'Narrow the result with --scope or --harness, or use --as-path '
        'with an explicit path.\n$listing',
        exitCode: 4,
      );
    }
    final selected = await pick(candidates);
    if (selected == null) {
      throw MambaException('Selection cancelled.', exitCode: 7);
    }
    return selected.path;
  }
}

/// `agent_resource <group> tokens` — the non-interactive token report.
final class InstructionTokensCommand extends Command {
  InstructionTokensCommand({
    required this.kind,
    required this.groupName,
    required this.service,
    required this.discovery,
    required this.picker,
    required this.hasTerminal,
    required this.fileSystem,
  }) : super(
         discretionaryPositionals: [_positionals[kind]!],
         options: [_tokenizerOption, _formatOption, ..._inventoryOptions()],
         flags: _commandFlags(kind),
         conflicts: _commandConflicts(kind),
         longDescription: _longDescription(kind, groupName, tokens: true),
         examples: _examples(kind, groupName, tokens: true),
         exitStatuses: [
           ManualDocs.status1Usage(),
           ManualDocs.status2Invalid(),
           ManualDocs.status3Incomplete(),
           ManualDocs.status4Refused(),
           ManualDocs.status7Cancelled(),
         ],
         environmentVariables: _environment(),
         seeAlso: [
           ManualDocs.commandRef([groupName]),
           ManualDocs.commandRef([groupName, 'view']),
           ManualDocs.exitStatusesRef,
         ],
         additionalSections: [
           ManualDocs.outputContract(
             'Text mode prints the resolved path, resource kind, body-only '
             'scope, tokenizer profile and basis, metadata and unknown-field '
             'warnings when `--show-metadata` applies, tool declarations for '
             'Agents, and token/character/byte/line counts with token IDs '
             'and half-open UTF-8 byte offsets. JSON mode (`--format json`) '
             'emits the schema-version-2 report object with `schemaVersion`, '
             '`command`, `counts`, and `tokens` fields in deterministic '
             'order; an empty body reports zero counts and an empty `tokens` '
             'array. Metadata fields are omitted unless `--show-metadata` is '
             'passed.',
           ),
         ],
       );

  final InstructionResourceKind kind;
  final String groupName;
  final TokenVisualizationService service;
  final InstructionDiscoveryService discovery;
  final InstructionCandidatePicker picker;
  final bool Function() hasTerminal;
  final fslib.FileSystem fileSystem;

  @override
  String get name => 'tokens';

  @override
  String get shortDescription =>
      'Tokenize one ${kind.wireName} instruction body exactly.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final format = valueOf(_formatOption);
    final interactive = format == LifecycleOutputFormat.text && hasTerminal();
    final hasMetadataLens = kind != InstructionResourceKind.context;
    final showMetadata =
        hasMetadataLens && (valueOf(_showMetadataOption) ?? false);
    final path = await _InstructionResolver.resolve(
      kind: kind,
      positional: valueOf(_positionals[kind]!),
      asPath: hasMetadataLens && (valueOf(_asPathOption) ?? false),
      scopeExplicit: valueOf(_scopeOption) != null,
      harness: valueOf(_harnessOption),
      interactive: interactive,
      discovery: discovery,
      pick: picker,
      options: () => _lifecycleOptions(valueOf, fileSystem),
    );
    if (path == null) {
      return 'No ${kind.wireName} resources found in the selected scope.';
    }
    final report = _visualizeReport(
      valueOf,
      service: service,
      command: '$groupName tokens',
      kind: kind,
      path: path,
      showMetadata: showMetadata,
    );
    return switch (format) {
      LifecycleOutputFormat.json => jsonEncode(report.toJson()),
      LifecycleOutputFormat.text => report.formatText(),
    };
  }
}

/// Runs the strict tokenization service for one resolved path, mapping
/// domain failures onto `MambaException` for both `tokens` and `view`.
TokenVisualizationReport _visualizeReport(
  ValueOf valueOf, {
  required TokenVisualizationService service,
  required String command,
  required InstructionResourceKind kind,
  required String path,
  required bool showMetadata,
}) {
  try {
    return service.visualize(
      TokenVisualizationRequest(
        path: path,
        command: command,
        resourceKind: kind,
        tokenizerProfile: valueOf(_tokenizerOption),
        showMetadata: showMetadata,
        harness: valueOf(_harnessOption),
      ),
    );
  } on UnsupportedTokenizerException catch (error) {
    throw MambaException(error.message);
  } on TokenVisualizationException catch (error) {
    throw MambaException(error.message);
  }
}

/// `agent_resource <group> view` — the interactive Nocterm token viewer.
final class InstructionViewCommand extends Command {
  InstructionViewCommand({
    required this.kind,
    required this.groupName,
    required this.service,
    required this.discovery,
    required this.picker,
    required this.hasTerminal,
    required this.fileSystem,
  }) : super(
         discretionaryPositionals: [_positionals[kind]!],
         options: [_tokenizerOption, ..._inventoryOptions()],
         flags: _commandFlags(kind),
         conflicts: _commandConflicts(kind),
         longDescription: _longDescription(kind, groupName, tokens: false),
         examples: _examples(kind, groupName, tokens: false),
         exitStatuses: [
           ManualDocs.status1Usage(),
           ManualDocs.status2Invalid(),
           ManualDocs.status3Incomplete(),
           ManualDocs.status4Refused(),
           ManualDocs.status7Cancelled(),
         ],
         environmentVariables: _environment(),
         seeAlso: [
           ManualDocs.commandRef([groupName]),
           ManualDocs.commandRef([groupName, 'tokens']),
           ManualDocs.exitStatusesRef,
         ],
         additionalSections: [
           ManualDocs.outputContract(
             'Renders interactively to the terminal via Nocterm with no '
             'machine-readable stdout output. The metadata panel starts '
             'visible when `--show-metadata` applies and toggles with `m`. '
             'Use `$groupName tokens --format json` for scripted output.',
           ),
           ManualDocs.interaction(
             'Keybindings: arrows, PageUp/PageDown, Home/End scroll the body '
             'in file focus. `g` toggles the line-number and per-line token '
             'gutter. `m` toggles the metadata panel when `--show-metadata` '
             'applies. `tab` or `t` moves focus to the stats-bar tokenizer '
             'control; when focused, arrows or Enter open the vertically '
             'centered exact-profile picker. Inside the picker, arrows '
             're-tokenize live, Enter keeps the selection and refocuses the '
             'file, and Esc cancels and restores the previous profile. `q` '
             'quits.',
           ),
         ],
       );

  final InstructionResourceKind kind;
  final String groupName;
  final TokenVisualizationService service;
  final InstructionDiscoveryService discovery;
  final InstructionCandidatePicker picker;
  final bool Function() hasTerminal;
  final fslib.FileSystem fileSystem;

  @override
  String get name => 'view';

  @override
  String get shortDescription =>
      'Open the interactive Nocterm zebra token viewer.';

  @override
  Future<String?> run(ValueOf valueOf, List<String> args) async {
    if (!hasTerminal()) {
      throw MambaException(
        '$groupName view requires an interactive terminal; use '
        '$groupName tokens for scripted output.',
        exitCode: 4,
      );
    }
    final hasMetadataLens = kind != InstructionResourceKind.context;
    final path = await _InstructionResolver.resolve(
      kind: kind,
      positional: valueOf(_positionals[kind]!),
      asPath: hasMetadataLens && (valueOf(_asPathOption) ?? false),
      scopeExplicit: valueOf(_scopeOption) != null,
      harness: valueOf(_harnessOption),
      interactive: true,
      discovery: discovery,
      pick: picker,
      options: () => _lifecycleOptions(valueOf, fileSystem),
    );
    if (path == null) {
      return 'No ${kind.wireName} resources found in the selected scope.';
    }
    final report = _visualizeReport(
      valueOf,
      service: service,
      command: '$groupName view',
      kind: kind,
      path: path,
      showMetadata: hasMetadataLens && (valueOf(_showMetadataOption) ?? false),
    );
    await runApp(
      TokenViewerApp(
        initialReport: report,
        service: service,
        onQuit: shutdownApp,
      ),
    );
    return null;
  }
}

/// The kind-specific flags: `--as-path` and `--show-metadata` apply only to
/// Skill, Prompt, and Agent lenses.
List<Flag<Object?>> _commandFlags(InstructionResourceKind kind) =>
    <Flag<Object?>>[
      if (kind != InstructionResourceKind.context) ...<Flag<Object?>>[
        _asPathOption,
        _showMetadataOption,
      ],
    ];

/// `--as-path` turns the positional into a filesystem path, so the
/// discovery filters `--scope` and `--harness` cannot combine with it.
/// The Context positional is always a path, but positionals cannot be
/// conflict endpoints; that rule stays in the resolver.
Map<String, List<String>> _commandConflicts(InstructionResourceKind kind) =>
    kind == InstructionResourceKind.context
    ? const <String, List<String>>{}
    : const <String, List<String>>{
        'as-path': <String>['scope', 'harness'],
      };

final _asPathOption = BooleanFlag(
  'as-path',
  description:
      'Interpret the positional resource argument as a filesystem path.',
);

final _showMetadataOption = BooleanFlag(
  'show-metadata',
  description:
      'Include parsed metadata, unknown-field warnings, and declared Agent '
      'tool sections in the report and viewer.',
);

LifecycleOptions _lifecycleOptions(ValueOf valueOf, fslib.FileSystem fs) =>
    LifecycleOptions(
      processWorkingDirectory: fs.currentDirectory.path,
      environment: Platform.environment,
      scope: valueOf(_scopeOption) ?? LifecycleScope.all,
      cwd: valueOf(_scanDirOption),
      projectRoot: valueOf(_projectRootOption),
      home: valueOf(_homeOption),
      claudeConfigDir: valueOf(_claudeConfigDirOption),
      codexHome: valueOf(_codexHomeOption),
      piAgentDir: valueOf(_piAgentDirOption),
      geminiDir: valueOf(_geminiDirOption),
      stateDir: valueOf(_stateDirOption),
      readRoots: valueOf(_readRootsOption) ?? const <String>[],
    );

List<DocumentationExample> _examples(
  InstructionResourceKind kind,
  String groupName, {
  required bool tokens,
}) {
  final command = tokens ? 'tokens' : 'view';
  return switch (kind) {
    InstructionResourceKind.skill => [
      DocumentationExample(
        literal: 'agent_resource skill $command my-skill',
        description: 'Resolve the Skill named my-skill by discovery.',
      ),
      DocumentationExample(
        literal:
            'agent_resource skill $command ./packages/demo --as-path '
            '--show-metadata',
        description: 'Tokenize a Skill package by explicit path.',
      ),
    ],
    InstructionResourceKind.prompt => [
      DocumentationExample(
        literal: 'agent_resource prompt $command review',
        description: 'Resolve the Prompt named review by discovery.',
      ),
      DocumentationExample(
        literal: 'agent_resource prompt $command ./prompts/review.md --as-path',
        description: 'Tokenize a Prompt template by explicit path.',
      ),
    ],
    InstructionResourceKind.agent => [
      DocumentationExample(
        literal: 'agent_resource agent $command helper',
        description: 'Resolve the Agent named helper by discovery.',
      ),
      DocumentationExample(
        literal:
            'agent_resource agent $command ./agents/helper.toml --as-path '
            '--show-metadata',
        description: 'Tokenize an Agent definition by explicit path.',
      ),
    ],
    InstructionResourceKind.context => [
      DocumentationExample(
        literal: 'agent_resource context $command AGENTS.md',
        description: 'Tokenize a Context file by explicit path.',
      ),
      DocumentationExample(
        literal: 'agent_resource context $command --harness codex',
        description: 'Interactively pick a Codex Context file.',
      ),
    ],
  };
}

String _longDescription(
  InstructionResourceKind kind,
  String groupName, {
  required bool tokens,
}) {
  final subject = switch (kind) {
    InstructionResourceKind.skill => 'Skill',
    InstructionResourceKind.prompt => 'Prompt',
    InstructionResourceKind.agent => 'Agent definition',
    InstructionResourceKind.context => 'Context file',
  };
  final mode = tokens
      ? 'tokenizes the instruction body with an exact local profile and '
            'prints the report'
      : 'opens the interactive Nocterm zebra viewer for the instruction '
            'body';
  final discovery = kind == InstructionResourceKind.context
      ? 'With no positional, Context files are discovered by a bounded '
            'project scan and exact harness-recognized user locations.'
      : 'With no positional, or a resource name, candidates come from the '
            'native ${kind.wireName} inventories filtered by --scope and '
            '--harness; --as-path treats the positional as a path instead.';
  return 'Resolves one $subject and $mode. $discovery '
      'Tokenization is strictly exact-or-absent: instruction bodies only, '
      'frontmatter and harness overhead excluded, UTF-8 file-relative '
      'offsets, and no heuristic estimates.';
}

List<DocumentationEnvironmentVariable> _environment() =>
    <DocumentationEnvironmentVariable>[
      ...ManualDocs.stateDiscoveryEnvs,
      ...ManualDocs.harnessRootEnvs,
    ];
