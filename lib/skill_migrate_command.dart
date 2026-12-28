import 'dart:convert';
import 'dart:io';

import 'package:mamba/mamba.dart';

import 'diagnostic_executor.dart';
import 'src/installation/installation_plan.dart';
import 'src/manual_docs.dart';
import 'src/services/lifecycle_state_service.dart';
import 'src/services/skill_lifecycle_service.dart';

/// Reviews a direct Skill method migration.
final class SkillMigrateCommand extends AppCommand {
  SkillMigrateCommand(this._service, {super.recordVerbosity})
    : super(
        mandatoryPositionals: [_id],
        options: [
          _method,
          _targets,
          _reviewedPlan,
          _scope,
          _cwd,
          _projectRoot,
          _home,
          _state,
          _claude,
          _codex,
          _gemini,
          _format,
        ],
        flags: [_dryRun, _yes, _dropPromptTargets],
        longDescription:
            'Move a managed skill between installation methods or '
            'destinations, for example from a direct copy to the canonical '
            'shared layout. Preview with --dry-run, then confirm the '
            'unchanged plan to apply it. The skill content itself is '
            'untouched.',
        examples: const [
          DocumentationExample(
            literal:
                'agent_resource skill migrate inst_example '
                '--method canonical --dry-run',
            description: 'Preview migrating a managed skill route.',
          ),
        ],
        exitStatuses: [
          ManualDocs.status1Usage(),
          ManualDocs.status2Invalid(),
          ManualDocs.status4Refused(),
          ManualDocs.status5Restored(),
          ManualDocs.status6Recovery(),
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
          ManualDocs.commandRef(['skill', 'recover']),
          ManualDocs.lifecycleRef,
          ManualDocs.stateRef,
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          ManualDocs.reviewAndSafety(
            'Preview with `--dry-run`, then supply `--yes` and the matching '
            '`--reviewed-plan` identity to apply. Refuses stale or changed '
            'plans before mutation.',
          ),
          ManualDocs.stateAndRecovery(
            'Updates managed installation records under the selected state '
            'root. Interrupted migrations exit with status 6 and require '
            'explicit recovery with `skill recover`.',
          ),
        ],
      );

  final SkillLifecycleService _service;
  static final _id = NormalPositional('installation-id');
  static final _method = ChoiceOption(
    'method',
    choices: InstallationMethod.values,
  );
  static final _targets = RepeatableChoiceOption(
    'target',
    InstallationTarget.values,
  );
  static final _reviewedPlan = StringOption('reviewed-plan');
  static final _scope = ChoiceOption('scope', choices: LifecycleScope.values);
  static final _cwd = FolderPathOption('project-dir');
  static final _projectRoot = FolderPathOption('project-root');
  static final _home = FolderPathOption('home');
  static final _state = FolderPathOption('state-dir');
  static final _claude = FolderPathOption('claude-config-dir');
  static final _codex = FolderPathOption('codex-home');
  static final _gemini = FolderPathOption('gemini-dir');
  static final _format = StringOption.withDefault(
    'format',
    defaultValue: 'text',
  );
  static const _dryRun = BooleanFlag('dry-run');
  static const _dropPromptTargets = BooleanFlag('drop-prompt-targets');
  static const _yes = BooleanFlag('yes');

  @override
  String get name => 'migrate';
  @override
  String get shortDescription => 'Review and migrate a direct Skill route.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final scope = valueOf(_scope);
    if (scope == null || scope == LifecycleScope.all) {
      throw MambaException('Skill migrate requires --scope project or user.');
    }
    final format = valueOf(_format);
    if (format != 'text' && format != 'json') {
      throw MambaException('Format must be text or json.');
    }
    final method = valueOf(_method);
    if (method == null) {
      throw MambaException('Skill migrate requires --method.');
    }
    final result = await _service.migrate(
      LifecycleIdInput(
        id: valueOf(_id),
        options: LifecycleOptions(
          processWorkingDirectory: _service.state.io.fs.currentDirectory.path,
          environment: Platform.environment,
          scope: scope,
          cwd: valueOf(_cwd),
          projectRoot: valueOf(_projectRoot),
          home: valueOf(_home),
          stateDir: valueOf(_state),
          claudeConfigDir: valueOf(_claude),
          codexHome: valueOf(_codex),
          geminiDir: valueOf(_gemini),
          dryRun: valueOf(_dryRun),
          approved: valueOf(_yes),
        ),
      ),
      method: method,
      targets: valueOf(_targets),
      reviewedPlan: valueOf(_reviewedPlan),
      dropPromptTargets: valueOf(_dropPromptTargets),
    );
    return format == 'json'
        ? jsonEncode(result.envelope())
        : result.renderText();
  }
}
