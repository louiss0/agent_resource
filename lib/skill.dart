import 'dart:convert';
import 'dart:io';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'interactive_prompts.dart';

import 'src/skill_files.dart';
import 'src/services/guided_authoring_service.dart';
import 'src/services/prompt_read_service.dart';
import 'src/services/prompt_inspection_service.dart';
import 'src/services/lifecycle_state_service.dart';
import 'src/services/skill_lifecycle_service.dart';
import 'lifecycle.dart';
import 'skill_create_command.dart';
import 'skill_edit_command.dart';
import 'skill_clone_command.dart';
import 'skill_lifecycle_commands.dart';
import 'skill_update_command.dart';
import 'src/manual_docs.dart';
import 'src/visualize/instruction_commands.dart';
import 'src/visualize/instruction_document.dart';
import 'skill_migrate_command.dart';

typedef InspectOperation = String Function(String skill);

/// The `skill` command group and its discovery, inspection, and validation
/// children.
final class SkillCommand extends GroupCommand {
  SkillCommand({
    InspectOperation? inspect,
    PromptReadService? read,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    SkillLifecycleService? lifecycle,
    GuidedAuthoringService? guided,
    void Function(int verbosity)? recordVerbosity,
    LifecycleConfirmation? confirmation,
    InstructionVisualizationSeam? visualization,
  }) : super(
         _children(
           inspect ?? ((skill) => inspectSkill(skill, fs: fileSystem)),
           read,
           lifecycle,
           guided,
           fileSystem,
           recordVerbosity,
           confirmation,
           visualization,
         ),
         longDescription:
             'Skills are reusable instruction packages that a coding harness '
             'invokes when their description matches the task at hand. Use '
             'these commands to author, inspect, validate, install, update, '
             'and retire them across the supported harnesses. Mutating '
             'commands always present a reviewed plan before anything is '
             'written. Run `agent_resource support` for the operations '
             'available to each resource.',
       );

  static List<Command> _children(
    InspectOperation inspect,
    PromptReadService? read,
    SkillLifecycleService? lifecycle,
    GuidedAuthoringService? guided,
    fslib.FileSystem fileSystem,
    void Function(int)? recordVerbosity,
    LifecycleConfirmation? confirmation,
    InstructionVisualizationSeam? visualization,
  ) {
    final service = lifecycle ?? SkillLifecycleService(fileSystem: fileSystem);
    final reader = read ?? PromptReadService(fileSystem: fileSystem);
    return [
      SkillCreateCommand(
        guided:
            guided ??
            GuidedAuthoringService(
              fileSystem: fileSystem,
              ask: interactiveGuidedValue,
              confirm: interactiveGuidedConfirmation,
            ),
      ),
      SkillEditCommand(
        guided:
            guided ??
            GuidedAuthoringService(
              fileSystem: fileSystem,
              ask: interactiveGuidedValue,
              confirm: interactiveGuidedConfirmation,
            ),
      ),
      SkillCloneCommand(
        guided:
            guided ??
            GuidedAuthoringService(
              fileSystem: fileSystem,
              ask: interactiveGuidedValue,
              confirm: interactiveGuidedConfirmation,
            ),
      ),
      SkillListCommand(service, guided: guided),
      InspectCommand(
        inspect,
        read: reader,
        lifecycle: service,
        fileSystem: fileSystem,
      ),
      ValidateCommand(read: reader, lifecycle: service, fileSystem: fileSystem),
      SkillAdoptCommand(service),
      SkillReplaceCommand(
        service,
        confirmation: confirmation ?? interactiveGuidedConfirmation,
      ),
      SkillUpdateCommand(service, recordVerbosity: recordVerbosity),
      SkillMigrateCommand(service, recordVerbosity: recordVerbosity),
      SkillRemoveCommand(
        service,
        confirmation: confirmation ?? interactiveGuidedConfirmation,
      ),
      SkillBackupCommand(
        service,
        confirmation: confirmation ?? interactiveGuidedConfirmation,
      ),
      SkillRecoverCommand(
        service,
        confirmation: confirmation ?? interactiveGuidedConfirmation,
      ),
      if (visualization != null) ...<Command>[
        InstructionTokensCommand(
          kind: InstructionResourceKind.skill,
          groupName: 'skill',
          service: visualization.service,
          discovery: visualization.discovery,
          picker: visualization.picker,
          hasTerminal: visualization.hasTerminal,
          fileSystem: fileSystem,
        ),
        InstructionViewCommand(
          kind: InstructionResourceKind.skill,
          groupName: 'skill',
          service: visualization.service,
          discovery: visualization.discovery,
          picker: visualization.picker,
          hasTerminal: visualization.hasTerminal,
          fileSystem: fileSystem,
        ),
      ],
    ];
  }

  @override
  String get name => 'skill';

  @override
  String get shortDescription => 'Manage skills.';
}

final class SkillListCommand(
  final SkillLifecycleService _lifecycle, {
  GuidedAuthoringService? guided,
}) extends Command {
  this
    : _guided =
          guided ??
          GuidedAuthoringService(
            fileSystem: _lifecycle.state.io.fs,
            ask: interactiveGuidedValue,
            confirm: interactiveGuidedConfirmation,
          ),
      super(
        options: [
          _scope,
          _destination,
          _format,
          _cwd,
          _projectRoot,
          _home,
          _claudeConfigDir,
          _codexHome,
          _stateDir,
          _geminiDir,
          _readRoots,
        ],
        flags: [_verify],
        longDescription:
            'Inventory the skills visible at project or user scope, with '
            'their destinations and management states. Managed, unmanaged, '
            'and ownership-unverified occurrences are reported distinctly. '
            'Pass --verify for a fresh comparison against the recorded '
            'baselines. The inventory is read-only.',
        examples: const [
          DocumentationExample(
            literal: 'agent_resource skill list',
            description: 'Inventory skills visible in the active scope.',
          ),
          DocumentationExample(
            literal: 'agent_resource skill list --format json',
            description: 'Emit skill inventory as JSON.',
          ),
        ],
        exitStatuses: [
          ManualDocs.status1Usage(),
          ManualDocs.status3Incomplete(),
          ManualDocs.status4Refused(),
          ManualDocs.status7Cancelled(),
        ],
        environmentVariables: [
          ...ManualDocs.stateDiscoveryEnvs,
          ManualDocs.envClaudeConfigDir,
          ManualDocs.envCodexHome,
          ManualDocs.envGeminiConfigDir,
          ManualDocs.envGeminiHome,
        ],
        seeAlso: [
          ManualDocs.commandRef(['skill']),
          ManualDocs.commandRef(['skill', 'inspect']),
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          ManualDocs.outputContract(
            'Text mode lists discovered skill occurrences and management '
            'states. JSON mode (`--format json`) emits a stable envelope '
            'ordered by scope and skill name; when no skills are found, the '
            'collection is an empty array.',
          ),
        ],
      );

  final GuidedAuthoringService _guided;

  static final _scope = ChoiceOption('scope', choices: LifecycleScope.values);
  static final _destination = ChoiceOption(
    'destination',
    choices: SkillDestination.values,
  );
  static final _format = ChoiceOption.withDefault(
    'format',
    choices: LifecycleOutputFormat.values,
    defaultValue: LifecycleOutputFormat.text,
  );
  static final _cwd = FolderPathOption('scan-dir');
  static final _projectRoot = FolderPathOption('project-root');
  static final _home = FolderPathOption('home');
  static final _claudeConfigDir = FolderPathOption('claude-config-dir');
  static final _codexHome = FolderPathOption('codex-home');
  static final _geminiDir = FolderPathOption('gemini-dir');
  static final _stateDir = FolderPathOption('state-dir');
  static final _readRoots = RepeatableFolderPathOption('read-root');
  static const _verify = BooleanFlag('verify');

  @override
  String get name => 'list';

  @override
  String get shortDescription => 'Inventory managed and unmanaged Skills.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final options = await resolveInteractiveUserScope(
      fileSystem: _lifecycle.state.io.fs,
      interactive:
          valueOf(_format) == LifecycleOutputFormat.text && _guided.hasTerminal,
      scopeExplicit: valueOf(_scope) != null,
      offerUserScope: () async =>
          (await _guided.valueQuestion?.call(
            'Project context is unavailable. Type user to inventory user scope:',
          ))?.trim() ==
          'user',
      options: LifecycleOptions(
        processWorkingDirectory: _lifecycle.state.io.fs.currentDirectory.path,
        environment: Platform.environment,
        scope: valueOf(_scope) ?? LifecycleScope.project,
        cwd: valueOf(_cwd),
        projectRoot: valueOf(_projectRoot),
        home: valueOf(_home),
        claudeConfigDir: valueOf(_claudeConfigDir),
        codexHome: valueOf(_codexHome),
        geminiDir: valueOf(_geminiDir),
        stateDir: valueOf(_stateDir),
        readRoots: valueOf(_readRoots) ?? const <String>[],
      ),
    );
    final result = await _lifecycle.list(
      options,
      destination: valueOf(_destination),
      verify: valueOf(_verify),
    );
    return switch (valueOf(_format)) {
      LifecycleOutputFormat.json => jsonEncode(result.envelope()),
      LifecycleOutputFormat.text => result.renderText(),
    };
  }
}

const _maxSkillFileBytes = 1048576;

final class InspectCommand extends Command {
  InspectCommand(
    this._inspect, {
    PromptReadService? read,
    SkillLifecycleService? lifecycle,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
  }) : _read = read ?? PromptReadService(fileSystem: fileSystem),
       _lifecycle = lifecycle ?? SkillLifecycleService(fileSystem: fileSystem),
       _fileSystem = fileSystem,
       super(
         options: [_inspectSkill, _target],
         flags: [_content],
         longDescription:
             'Examine one skill directory: how each consuming harness sees '
             'its SKILL.md marker, whether it passes validation, and whether '
             'it can be installed. The instruction content stays out of the '
             'report unless you pass --content. Use it to understand a skill '
             'before installing or editing it.',
         examples: const [
           DocumentationExample(
             literal: 'agent_resource skill inspect --skill ./my-skill',
             description: 'Inspect a skill directory across consumers.',
           ),
         ],
         exitStatuses: [
           ManualDocs.status1Usage(),
           ManualDocs.status2Invalid(),
           ManualDocs.status3Incomplete(),
           ManualDocs.status4Refused(),
         ],
         seeAlso: [
           ManualDocs.commandRef(['skill']),
           ManualDocs.commandRef(['skill', 'validate']),
           ManualDocs.exitStatusesRef,
         ],
         additionalSections: [
           ManualDocs.outputContract(
             'Text mode prints per-consumer inspection views (omitting bodies '
             'unless `--content` is passed). JSON mode emits a stable envelope '
             'ordered by consumer; empty diagnostic lists are empty arrays.',
           ),
         ],
       );

  final InspectOperation _inspect;
  final PromptReadService _read;
  final SkillLifecycleService _lifecycle;
  final fslib.FileSystem _fileSystem;
  static final _inspectSkill = StringOption.required(
    'skill',
    regex: RegExp(r'^\s*\S[\s\S]*$'),
    description: 'Skill directory to inspect.',
  );
  static final _target = ChoiceOption('target', choices: PromptConsumer.values);
  static const _content = BooleanFlag('content');

  @override
  String get name => 'inspect';
  @override
  String get shortDescription => 'Inspect one explicit skill directory.';
  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final skill = valueOf(_inspectSkill);
    if (valueOf(_content)) {
      if (valueOf(_target) != null) {
        throw MambaException(
          '--content cannot be combined with --target.',
          exitCode: 2,
        );
      }
      return _inspect(skill);
    }
    _requireInspectDirectory(
      _fileSystem.path.normalize(_fileSystem.directory(skill).absolute.path),
      _fileSystem,
    );
    final target = valueOf(_target);
    if (target == PromptConsumer.antigravity) {
      return jsonEncode(await _lifecycle.antigravityView(skill));
    }
    final views = await _read.inspect(skill, consumer: target);
    final report = views.toJson();
    if (target != null) {
      report['views'] = [
        if (views.views[target] != null) views.views[target]!.toJson(),
      ];
    }
    report['installationAdmission'] = await _lifecycle.installationAdmission(
      skill,
    );
    return jsonEncode(report);
  }
}

String inspectSkill(
  String skill, {
  fslib.FileSystem fs = const local.LocalFileSystem(),
}) {
  final skillPath = fs.path.normalize(fs.directory(skill).absolute.path);
  _requireInspectDirectory(skillPath, fs);

  final markerPath = fs.path.join(skillPath, 'SKILL.md');
  final markerType = skillEntityType(markerPath, followLinks: false, fs: fs);
  if (markerType != FileSystemEntityType.file) {
    return jsonEncode({
      'path': skillPath,
      'hasSkillFile': false,
      'content': null,
    });
  }

  final bytes = readBoundedSkillMarker(
    markerPath,
    maxBytes: _maxSkillFileBytes,
    fs: fs,
  );
  if (bytes.length > _maxSkillFileBytes) {
    throw MambaException(
      'SKILL.md exceeds the maximum size of $_maxSkillFileBytes bytes.',
    );
  }

  final String content;
  try {
    content = utf8.decode(bytes, allowMalformed: false);
  } on FormatException catch (error) {
    throw MambaException('SKILL.md is not valid UTF-8: ${error.message}');
  }
  return jsonEncode({
    'path': skillPath,
    'hasSkillFile': true,
    'content': content,
  });
}

void _requireInspectDirectory(String skillPath, fslib.FileSystem fs) {
  final type = skillEntityType(skillPath, followLinks: true, fs: fs);
  if (type == FileSystemEntityType.directory) {
    return;
  }

  if (type == FileSystemEntityType.notFound) {
    throw MambaException('Skill directory does not exist: $skillPath');
  }
  throw MambaException('Skill path is not a directory: $skillPath');
}

final class ValidateCommand extends Command {
  ValidateCommand({
    PromptReadService? read,
    SkillLifecycleService? lifecycle,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
  }) : _read = read ?? PromptReadService(fileSystem: fileSystem),
       _lifecycle = lifecycle ?? SkillLifecycleService(fileSystem: fileSystem),
       _fileSystem = fileSystem,
       super(
         options: [_validateSkill, _target],
         longDescription:
             'Check the SKILL.md of one skill directory against the native '
             'rules of each consuming harness. Invalid or unclassified views fail with '
             'status 2. Use it as a gate before installing or distributing a '
             'skill. Validation is read-only.',
         examples: const [
           DocumentationExample(
             literal: 'agent_resource skill validate --skill ./my-skill',
             description: 'Validate a skill directory against native rules.',
           ),
         ],
         exitStatuses: [
           ManualDocs.status1Usage(),
           ManualDocs.status2Invalid(),
           ManualDocs.status3Incomplete(),
           ManualDocs.status4Refused(),
         ],
         seeAlso: [
           ManualDocs.commandRef(['skill']),
           ManualDocs.commandRef(['skill', 'inspect']),
           ManualDocs.exitStatusesRef,
         ],
         additionalSections: [
           ManualDocs.outputContract(
             'Text mode prints validation results per consumer. JSON mode '
             'emits a stable envelope ordered by consumer; an empty '
             'diagnostic list means no errors were found.',
           ),
         ],
       );
  final PromptReadService _read;
  final SkillLifecycleService _lifecycle;
  final fslib.FileSystem _fileSystem;
  static final _validateSkill = StringOption.required(
    'skill',
    regex: RegExp(r'^\s*\S[\s\S]*$'),
    description: 'Skill directory to validate.',
  );
  static final _target = ChoiceOption('target', choices: PromptConsumer.values);
  @override
  String get name => 'validate';
  @override
  String get shortDescription => 'Validate one skill directory.';
  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final skill = valueOf(_validateSkill);
    _requireInspectDirectory(
      _fileSystem.path.normalize(_fileSystem.directory(skill).absolute.path),
      _fileSystem,
    );
    final target = valueOf(_target);
    if (target == PromptConsumer.antigravity) {
      final report = await _lifecycle.antigravityView(skill);
      report['installationAdmission'] = await _lifecycle.installationAdmission(
        skill,
      );
      final view = (report['views'] as List).single as Map<String, Object?>;
      if (view['valid'] == true) return jsonEncode(report);
      throw MambaException(jsonEncode(report), exitCode: 2);
    }
    final views = await _read.inspect(skill, consumer: target);
    final rendered = <Map<String, Object?>>[];
    final selected = views.views.values.where(
      (view) => target == null || view.consumer == target,
    );
    var failed = selected.isEmpty;
    for (final view in selected) {
      final item = view.toJson();
      switch (view.classification) {
        case PromptClassification.nonPrompt:
        case PromptClassification.prompt:
          if (!view.valid) failed = true;
        case PromptClassification.malformed:
        case PromptClassification.unclassified:
          item['valid'] = false;
          failed = true;
      }
      rendered.add(item);
    }
    final output = jsonEncode({
      ...views.toJson(),
      'views': rendered,
      'installationAdmission': await _lifecycle.installationAdmission(skill),
    });
    if (failed) throw MambaException(output, exitCode: 2);
    return output;
  }
}
