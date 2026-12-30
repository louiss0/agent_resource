import 'dart:async';
import 'dart:convert';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';
import 'package:nocterm/nocterm.dart' show runApp, shutdownApp;

import 'src/manual_docs.dart';
import 'src/services/token_visualization_service.dart';
import 'src/visualize/instruction_document.dart';
import 'src/visualize/token_viewer_app.dart';
import 'src/visualize/tokenizer.dart';

/// Output format for `agent_resource visualize tokens`.
enum VisualizeOutputFormat {
  text('text'),
  json('json');

  const VisualizeOutputFormat(this.wireName);

  final String wireName;
}

/// Command group for inspecting how files tokenize across exact local profiles.
final class VisualizeCommand extends GroupCommand {
  VisualizeCommand({
    TokenVisualizationService? service,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
  }) : super(
         <Command>[
           VisualizeTokensCommand(
             service:
                 service ?? TokenVisualizationService(fileSystem: fileSystem),
           ),
           VisualizeViewCommand(
             service:
                 service ?? TokenVisualizationService(fileSystem: fileSystem),
           ),
         ],
         longDescription:
             'Inspect exact local tokenization for Skills, Prompts, Agent '
             'definitions, and Context files (or explicit raw UTF-8 files). '
             'Tokenization is strictly exact-or-absent with no line-ending '
             'normalization and no heuristic estimates: shipped profiles are '
             '`openai:cl100k_base`, `openai:o200k_base`, and `mistral:tekken`, '
             'each declaring `exact local` basis and full capabilities '
             '(`count`, `ids`, `boundaries`, `offsets`). Requesting an '
             'unsupported profile fails with a plain explanation. Instruction '
             'resources measure body only, with harness overhead and YAML '
             'frontmatter excluded.',
         examples: const [
           DocumentationExample(
             literal: 'agent_resource visualize tokens --path ./skills/demo',
             description: 'Tokenize a Skill SKILL.md body (frontmatter excluded).',
           ),
           DocumentationExample(
             literal:
                 'agent_resource visualize tokens --path ./prompts/review.md '
                 '--tokenizer openai:o200k_base --format json',
             description: 'Emit JSON token spans for a Prompt with o200k_base.',
           ),
           DocumentationExample(
             literal:
                 'agent_resource visualize tokens --path ./agents/helper.toml '
                 '--tokenizer mistral:tekken',
             description: 'Tokenize a TOML Agent definition with Mistral Tekken.',
           ),
           DocumentationExample(
             literal: 'agent_resource visualize view --path ./AGENTS.md',
             description:
                 'Open a Context file in the interactive Nocterm zebra viewer.',
           ),
         ],
         exitStatuses: [
           ManualDocs.status1Usage(),
           ManualDocs.status2Invalid(),
         ],
         seeAlso: const [ManualDocs.rootRef, ManualDocs.exitStatusesRef],
       );

  @override
  String get name => 'visualize';

  @override
  String get shortDescription =>
      'Inspect exact local tokenization of UTF-8 files.';
}

/// Non-TUI command: `agent_resource visualize tokens --path <file>`.
final class VisualizeTokensCommand extends Command {
  VisualizeTokensCommand({required this.service})
    : super(
        options: [_path, _tokenizer, _kind, _format],
        longDescription:
            'Read a UTF-8 file without normalizing line endings, tokenize it '
            'with an exact local byte-level BPE profile, and report token '
            'count, token IDs, UTF-8 file-relative byte offsets, and '
            'character/byte/line counts. Unsupported tokenizer profiles fail '
            'with a plain explanation instead of estimating.',
        examples: const [
          DocumentationExample(
            literal:
                'agent_resource visualize tokens --path ./skills/demo '
                '--format text',
            description: 'Print a human-readable body-only report for a Skill.',
          ),
          DocumentationExample(
            literal:
                'agent_resource visualize tokens --path ./prompts/review.md '
                '--tokenizer openai:o200k_base --format json',
            description: 'Emit stable JSON for a Prompt using o200k_base.',
          ),
          DocumentationExample(
            literal:
                'agent_resource visualize tokens --path ./agents/helper.md '
                '--tokenizer mistral:tekken --format json',
            description: 'Emit stable JSON for an Agent using mistral:tekken.',
          ),
          DocumentationExample(
            literal:
                'agent_resource visualize tokens --path ./AGENTS.md '
                '--format text',
            description: 'Report exact counts for a Context file.',
          ),
        ],
        exitStatuses: [
          ManualDocs.status1Usage(),
          ManualDocs.status2Invalid(),
        ],
        seeAlso: const [ManualDocs.rootRef, ManualDocs.exitStatusesRef],
        additionalSections: [
          ManualDocs.outputContract(
            'Text mode prints `title`, `kind`, `path`, `scope` (`body only, '
            'harness overhead excluded` for instruction resources), active '
            'tokenizer profile and basis, optional `description` length in '
            'characters (never tokenized), `excludedFrontmatterBytes` when '
            'frontmatter was stripped, token/character/byte/line counts, and '
            'token IDs with half-open UTF-8 byte offsets `[startByte, endByte)`. '
            'JSON mode (`--format json`) emits a versioned object with '
            '`schemaVersion` (1), `command` (`visualize tokens`), `path`, '
            '`title`, `resourceKind`, `scope`, optional `description` and '
            '`descriptionChars`, `excludedFrontmatterBytes`, `tokenizer` '
            '(`id`, `displayName`, `basis`, and `capabilities` covering '
            '`count`, `ids`, `boundaries`, and `offsets`), `counts` '
            '(`tokens`, `chars`, `bytes`, `lines`), and `tokens` '
            '(`id`, `startByte`, `endByte`) in file byte order (empty array '
            'when the file is empty).',
          ),
        ],
      );

  final TokenVisualizationService service;

  static final _path = StringOption.required(
    'path',
    description: 'Path to the UTF-8 file to tokenize.',
  );

  static final _tokenizer = StringOption.withDefault(
    'tokenizer',
    defaultValue: TokenizerRegistry.defaultProfileId,
    description: 'Exact tokenizer profile id (default: openai:cl100k_base).',
  );

  static final _kind = ChoiceOption(
    'kind',
    choices: InstructionResourceKind.values,
    description:
        'Explicit resource kind (skill, prompt, agent, context, or raw). '
        'Omit to infer from SKILL.md directories, known Context filenames, '
        'agents/*.md, prompts/*.md, or *.toml.',
  );

  static final _format = ChoiceOption.withDefault(
    'format',
    choices: VisualizeOutputFormat.values,
    defaultValue: VisualizeOutputFormat.text,
    description: 'Output format of the token report.',
  );

  @override
  String get name => 'tokens';

  @override
  String get shortDescription =>
      'Tokenize a UTF-8 file and report IDs, offsets, and counts.';

  @override
  String run(ValueOf valueOf, List<String> args) {
    final TokenVisualizationReport report;
    try {
      report = service.visualize(
        TokenVisualizationRequest(
          path: valueOf(_path),
          tokenizerProfile: valueOf(_tokenizer),
          resourceKind: valueOf(_kind),
        ),
      );
    } on UnsupportedTokenizerException catch (error) {
      throw MambaException(error.message);
    } on TokenVisualizationException catch (error) {
      throw MambaException(error.message);
    }

    return switch (valueOf(_format)) {
      VisualizeOutputFormat.json => jsonEncode(report.toJson()),
      VisualizeOutputFormat.text => report.formatText(),
    };
  }
}

/// Interactive Nocterm TUI command: `agent_resource visualize view --path <file>`.
final class VisualizeViewCommand extends Command {
  VisualizeViewCommand({required this.service})
    : super(
        options: [_path, _tokenizer, _kind],
        longDescription:
            'Open the interactive Nocterm token viewer for a Skill directory, '
            'Prompt, Agent definition, Context file, or explicit raw UTF-8 '
            'file. Renders zebra-alternating exact token spans for the '
            'instruction body only with a pinned stats grid, toggleable line '
            'gutter (g), toggleable description bar (d), passive scrolling, '
            'and a vertically centered tokenizer picker (tab/t).',
        examples: const [
          DocumentationExample(
            literal: 'agent_resource visualize view --path ./skills/demo',
            description: 'Inspect a Skill SKILL.md body in the Nocterm viewer.',
          ),
          DocumentationExample(
            literal:
                'agent_resource visualize view --path ./prompts/review.md '
                '--tokenizer openai:o200k_base',
            description: 'Open a Prompt starting on o200k_base.',
          ),
          DocumentationExample(
            literal:
                'agent_resource visualize view --path ./agents/helper.toml '
                '--tokenizer mistral:tekken',
            description: 'Open a TOML Agent starting on mistral:tekken.',
          ),
          DocumentationExample(
            literal:
                'agent_resource visualize view --path ./AGENTS.md '
                '--tokenizer openai:cl100k_base',
            description: 'Open a Context file with an explicit exact profile.',
          ),
        ],
        exitStatuses: [
          ManualDocs.status1Usage(),
          ManualDocs.status2Invalid(),
        ],
        seeAlso: const [ManualDocs.rootRef, ManualDocs.exitStatusesRef],
        additionalSections: [
          ManualDocs.outputContract(
            'Renders interactively to the terminal via Nocterm with no '
            'machine-readable stdout output. The pinned stats bar always '
            'discloses `scope: body only, harness overhead excluded` and the '
            'active tokenizer profile and exact basis. Use '
            '`agent_resource visualize tokens --format json` for scripted '
            'output.',
          ),
          ManualDocs.interaction(
            'Keybindings: arrows, PageUp/PageDown, Home/End scroll the body '
            'in file focus. `g` toggles the line-number and per-line token '
            'gutter. `d` toggles the frontmatter description bar (measured in '
            'characters, never tokenized). `tab` or `t` moves focus to the '
            'stats-bar tokenizer control; when focused, arrows or Enter open '
            'the vertically centered exact-profile picker. Inside the picker, '
            'arrows re-tokenize live, Enter keeps the selection and refocuses '
            'the file, and Esc cancels and restores the previous profile. `q` '
            'quits.',
          ),
        ],
      );

  final TokenVisualizationService service;

  static final _path = StringOption.required(
    'path',
    description: 'Path to the instruction resource or UTF-8 file to view.',
  );

  static final _tokenizer = StringOption.withDefault(
    'tokenizer',
    defaultValue: TokenizerRegistry.defaultProfileId,
    description: 'Initial exact tokenizer profile id.',
  );

  static final _kind = ChoiceOption(
    'kind',
    choices: InstructionResourceKind.values,
    description:
        'Explicit resource kind (skill, prompt, agent, context, or raw).',
  );

  @override
  String get name => 'view';

  @override
  String get shortDescription =>
      'Open the interactive Nocterm zebra token viewer.';

  @override
  Future<String?> run(ValueOf valueOf, List<String> args) async {
    final TokenVisualizationReport report;
    try {
      report = service.visualize(
        TokenVisualizationRequest(
          path: valueOf(_path),
          tokenizerProfile: valueOf(_tokenizer),
          resourceKind: valueOf(_kind),
        ),
      );
    } on UnsupportedTokenizerException catch (error) {
      throw MambaException(error.message);
    } on TokenVisualizationException catch (error) {
      throw MambaException(error.message);
    }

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
