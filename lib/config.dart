import 'dart:convert';
import 'dart:io';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import 'interactive_prompts.dart';
import 'src/diagnostics/app_diagnostics.dart';

import 'lifecycle.dart' show LifecycleOutputFormat;
import 'src/configuration/effective_configuration.dart';
import 'src/manual_docs.dart';
import 'src/pack/pack_configuration.dart' show PackConfigurationScope;
import 'src/services/configuration_workflow_service.dart';
import 'src/services/lifecycle_state_service.dart';
import 'src/services/pack_lifecycle_service.dart';

final class ConfigCommand extends GroupCommand {
  new({
    PackLifecycleService? service,
    ConfigurationWorkflowService? workflow,
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    Map<String, String>? environment,
    String? operatingSystem,
    AppDiagnostics? diagnostics,
  }) : super(
         _children(
           service,
           workflow,
           fileSystem,
           environment,
           operatingSystem,
           diagnostics,
         ),
         longDescription:
             'Preferences govern how Agent Resource resolves every operation. '
             'Use `config effective` to see what is in effect and where each '
             'value came from, `config prefer` to change safe preferences, '
             'and `config validate` to check configuration files.',
       );

  static List<Command> _children(
    PackLifecycleService? service,
    ConfigurationWorkflowService? workflow,
    fslib.FileSystem fileSystem,
    Map<String, String>? environment,
    String? operatingSystem,
    AppDiagnostics? diagnostics,
  ) {
    final validateService =
        service ??
        PackLifecycleService(
          fileSystem: fileSystem,
          prompts: interactivePackPrompts,
        );
    final workflowService =
        workflow ??
        ConfigurationWorkflowService(
          fileSystem: fileSystem,
          environment: environment,
          operatingSystem: operatingSystem,
          log: diagnostics,
        );
    return [
      ConfigValidateCommand(validateService, fileSystem: fileSystem),
      ConfigEffectiveCommand(workflowService),
      ConfigPreferCommand(workflowService),
    ];
  }

  @override
  String get name => 'config';

  @override
  String get shortDescription =>
      'Inspect effective configuration and manage preferences.';
}

final class ConfigValidateCommand extends Command {
  ConfigValidateCommand(
    this._service, {
    this._fileSystem = const local.LocalFileSystem(),
  }) : super(
         options: [_scope, _cwd, _projectRoot, _home, _config, _format],
         flags: const [_resolve],
         longDescription:
             'Validate user or project TOML configuration files against the '
             'supported schema. Validation runs offline by default; pass '
             '`--resolve` to explicitly resolve configured sources and pack '
             'references without modifying files.',
         examples: const [
           DocumentationExample(
             literal: 'agent_resource config validate --scope project',
             description: 'Validate project configuration offline.',
           ),
           DocumentationExample(
             literal:
                 'agent_resource config validate --scope user --format json',
             description: 'Validate user configuration and emit JSON.',
           ),
         ],
         exitStatuses: [
           ManualDocs.status1Usage(),
           ManualDocs.status2Invalid(),
           ManualDocs.status3Incomplete(),
         ],
         environmentVariables: ManualDocs.configDiscoveryEnvs,
         seeAlso: [
           ManualDocs.configurationRef,
           ManualDocs.commandRef(['config']),
           ManualDocs.commandRef(['config', 'effective']),
           ManualDocs.exitStatusesRef,
         ],
         additionalSections: [
           ManualDocs.outputContract(
             'Text mode prints validation status and diagnostics. JSON mode '
             '(`--format json`) emits the structured validation envelope with '
             'stable status, scope, and ordered diagnostic arrays; an empty '
             'diagnostic list indicates no errors were found.',
           ),
         ],
       );

  final PackLifecycleService _service;
  final fslib.FileSystem _fileSystem;

  static final _scope = ChoiceOption(
    'scope',
    choices: const [LifecycleScope.project, LifecycleScope.user],
  );
  static final _cwd = FolderPathOption('operation-dir');
  static final _projectRoot = FolderPathOption('project-root');
  static final _home = FolderPathOption('home');
  static final _config = FilePathOption('config');
  static final _format = ChoiceOption.withDefault(
    'format',
    choices: LifecycleOutputFormat.values,
    defaultValue: LifecycleOutputFormat.text,
  );
  static const _resolve = BooleanFlag('resolve');

  @override
  String get name => 'validate';

  @override
  String get shortDescription =>
      'Validate configuration offline, or explicitly resolve sources.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final format = valueOf(_format);
    final result = await _service.execute(
      PackLifecycleRequest(
        operation: PackOperation.configValidate,
        resourceType: PackResourceType.skill,
        processWorkingDirectory: _fileSystem.currentDirectory.path,
        environment: Map<String, String>.unmodifiable(Platform.environment),
        scope: valueOf(_scope),
        cwd: valueOf(_cwd),
        projectRoot: valueOf(_projectRoot),
        home: valueOf(_home),
        configPath: valueOf(_config),
        resolve: valueOf(_resolve),
      ),
    );
    return switch (format) {
      LifecycleOutputFormat.json => jsonEncode(result.envelope()),
      LifecycleOutputFormat.text => result.renderText(),
    };
  }
}

final class _ConfigWorkflowOptions {
  static final effectiveScope = ChoiceOption.withDefault(
    'scope',
    choices: PackConfigurationScope.values,
    defaultValue: PackConfigurationScope.project,
    description: 'Configuration scope whose effective settings are resolved.',
  );
  static final requiredScope = ChoiceOption.required(
    'scope',
    choices: PackConfigurationScope.values,
    description: 'User or project configuration that will own the preference.',
  );
  static final cwd = FolderPathOption('operation-dir');
  static final projectRoot = FolderPathOption('project-root');
  static final home = FolderPathOption('home');
  static final userConfig = FilePathOption(
    'user-config',
    suffixes: const ['.toml'],
    description: 'Explicit user configuration path.',
  );
  static final projectConfig = FilePathOption(
    'project-config',
    suffixes: const ['.toml'],
    description: 'Explicit project configuration path.',
  );
  static final config = FilePathOption(
    'config',
    suffixes: const ['.toml'],
    description: 'Explicit path for the selected configuration scope.',
  );
  static final format = ChoiceOption.withDefault(
    'format',
    choices: LifecycleOutputFormat.values,
    defaultValue: LifecycleOutputFormat.text,
    description: 'Success output format.',
  );
  static final set = RepeatableStringOption.required(
    'set',
    regex: RegExp(r'^\s*[A-Za-z][A-Za-z0-9_.-]*\s*=\s*\S[\s\S]*$'),
    description:
        'Eligible preference assignment, such as '
        'cli.install.targets=claude,codex.',
  );
  static final target = RepeatableStringOption(
    'target',
    regex: RegExp(r'^[a-z][a-z0-9]*(?:-[a-z0-9]+)*$'),
    description: 'Explicit installation target override.',
  );
  static final method = StringOption(
    'method',
    regex: RegExp(r'^(canonical|copy|source-link)$'),
    description: 'Explicit Skill installation method override.',
  );
  static final snapshotDays = IntOption(
    'snapshot-days',
    range: (min: 1, max: 36500),
    description: 'Explicit snapshot retention override.',
  );
  static final pack = StringOption(
    'pack',
    regex: RegExp(r'^\s*\S[\s\S]*$'),
    description: 'Configured pack key whose install overrides are reported.',
  );
  static const apply = BooleanFlag(
    'apply',
    description:
        'Write the reviewed eligible preferences to the selected '
        'configuration. Without this flag the command only previews.',
  );
}

final class ConfigEffectiveCommand extends Command {
  ConfigEffectiveCommand(this._service)
    : super(
        options: [
          _ConfigWorkflowOptions.effectiveScope,
          _ConfigWorkflowOptions.cwd,
          _ConfigWorkflowOptions.projectRoot,
          _ConfigWorkflowOptions.home,
          _ConfigWorkflowOptions.userConfig,
          _ConfigWorkflowOptions.projectConfig,
          _ConfigWorkflowOptions.config,
          _ConfigWorkflowOptions.pack,
          _ConfigWorkflowOptions.target,
          _ConfigWorkflowOptions.method,
          _ConfigWorkflowOptions.snapshotDays,
          _ConfigWorkflowOptions.format,
        ],
        conflicts: const {
          'config': ['user-config', 'project-config'],
        },
        longDescription:
            'Show the preferences currently in effect, where each value came '
            'from, and which configuration files participate. Pass --pack to '
            'include pack-level install overrides. Use it before changing '
            'preferences or scripting against the tool. The command is '
            'read-only.',
        examples: const [
          DocumentationExample(
            literal: 'agent_resource config effective',
            description: 'Show effective preferences for the active scope.',
          ),
          DocumentationExample(
            literal:
                'agent_resource config effective --scope user --format json',
            description: 'Emit effective user configuration as JSON.',
          ),
        ],
        exitStatuses: [ManualDocs.status1Usage(), ManualDocs.status2Invalid()],
        environmentVariables: ManualDocs.configDiscoveryEnvs,
        seeAlso: [
          ManualDocs.configurationRef,
          ManualDocs.commandRef(['config']),
          ManualDocs.commandRef(['config', 'validate']),
          ManualDocs.commandRef(['config', 'prefer']),
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          ManualDocs.outputContract(
            'Text mode prints participating files, effective values, and '
            'value origins. JSON mode (`--format json`) emits a stable '
            'envelope containing effective settings and origins in '
            'deterministic key order; missing optional settings or empty pack '
            'overrides are explicitly represented as empty collections or null.',
          ),
        ],
      );

  final ConfigurationWorkflowService _service;

  @override
  String get name => 'effective';

  @override
  String get shortDescription =>
      'Show effective settings, paths, and value origins.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final result = await _service.execute(
      ConfigurationWorkflowRequest(
        operation: ConfigurationWorkflowOperation.effective,
        scope: valueOf(_ConfigWorkflowOptions.effectiveScope),
        cwd: valueOf(_ConfigWorkflowOptions.cwd),
        projectRoot: valueOf(_ConfigWorkflowOptions.projectRoot),
        home: valueOf(_ConfigWorkflowOptions.home),
        userConfigPath: valueOf(_ConfigWorkflowOptions.userConfig),
        projectConfigPath: valueOf(_ConfigWorkflowOptions.projectConfig),
        configPath: valueOf(_ConfigWorkflowOptions.config),
        packKey: valueOf(_ConfigWorkflowOptions.pack),
        explicitTargets:
            valueOf(_ConfigWorkflowOptions.target) ?? const <String>[],
        explicitMethod: valueOf(_ConfigWorkflowOptions.method),
        explicitSnapshotDays: valueOf(_ConfigWorkflowOptions.snapshotDays),
      ),
    );
    return renderConfigurationWorkflowResult(
      result,
      valueOf(_ConfigWorkflowOptions.format),
    );
  }
}

final class ConfigPreferCommand extends Command {
  ConfigPreferCommand(this._service)
    : super(
        options: [
          _ConfigWorkflowOptions.requiredScope,
          _ConfigWorkflowOptions.cwd,
          _ConfigWorkflowOptions.projectRoot,
          _ConfigWorkflowOptions.home,
          _ConfigWorkflowOptions.userConfig,
          _ConfigWorkflowOptions.projectConfig,
          _ConfigWorkflowOptions.config,
          _ConfigWorkflowOptions.set,
          _ConfigWorkflowOptions.format,
        ],
        flags: const [_ConfigWorkflowOptions.apply],
        conflicts: const {
          'config': ['user-config', 'project-config'],
        },
        longDescription:
            'Change user- or project-level preferences through a previewed, '
            'reviewed write. Without --apply the command only shows what '
            'would change. Only safe preference keys are eligible, and the '
            'edit preserves the rest of your configuration file, comments '
            'included.',
        examples: const [
          DocumentationExample(
            literal:
                'agent_resource config prefer --scope project '
                '--set cli.install.targets=claude,codex',
            description: 'Preview updating a project preference.',
          ),
        ],
        exitStatuses: [
          ManualDocs.status1Usage(),
          ManualDocs.status2Invalid(),
          ManualDocs.status4Refused(),
          ManualDocs.status5Restored(),
          ManualDocs.status6Recovery(),
        ],
        environmentVariables: ManualDocs.configDiscoveryEnvs,
        seeAlso: [
          ManualDocs.configurationRef,
          ManualDocs.lifecycleRef,
          ManualDocs.commandRef(['config']),
          ManualDocs.commandRef(['config', 'effective']),
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          ManualDocs.reviewAndSafety(
            'Defaults to preview mode and writes nothing unless `--apply` is '
            'supplied. Rejects non-durable keys such as approvals, destructive '
            'consent, credentials, and credential-like values. Comments and '
            'unrelated keys in the target TOML file are preserved.',
          ),
        ],
      );

  final ConfigurationWorkflowService _service;

  @override
  String get name => 'prefer';

  @override
  String get shortDescription =>
      'Preview or apply eligible user or project preferences.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final result = await _service.execute(
      ConfigurationWorkflowRequest(
        operation: ConfigurationWorkflowOperation.prefer,
        scope: valueOf(_ConfigWorkflowOptions.requiredScope),
        apply: valueOf(_ConfigWorkflowOptions.apply),
        cwd: valueOf(_ConfigWorkflowOptions.cwd),
        projectRoot: valueOf(_ConfigWorkflowOptions.projectRoot),
        home: valueOf(_ConfigWorkflowOptions.home),
        userConfigPath: valueOf(_ConfigWorkflowOptions.userConfig),
        projectConfigPath: valueOf(_ConfigWorkflowOptions.projectConfig),
        configPath: valueOf(_ConfigWorkflowOptions.config),
        preferences: valueOf(_ConfigWorkflowOptions.set),
      ),
    );
    return renderConfigurationWorkflowResult(
      result,
      valueOf(_ConfigWorkflowOptions.format),
    );
  }
}

String renderConfigurationWorkflowResult(
  ConfigurationWorkflowResult result,
  LifecycleOutputFormat format,
) => switch (format) {
  LifecycleOutputFormat.json => jsonEncode(result.envelope()),
  LifecycleOutputFormat.text => result.renderText(),
};
