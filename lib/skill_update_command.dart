import 'dart:convert';
import 'dart:io';

import 'package:mamba/mamba.dart';

import 'diagnostic_executor.dart';
import 'src/manual_docs.dart';
import 'src/services/lifecycle_state_service.dart';
import 'src/services/skill_lifecycle_service.dart';

/// Replays the recorded direct Skill installation route.
final class SkillUpdateCommand extends AppCommand {
  SkillUpdateCommand(this._service, {super.recordVerbosity})
    : super(
        mandatoryPositionals: [_id],
        options: [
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
        flags: [_dryRun, _yes],
        longDescription:
            'Update a managed direct Skill installation by replaying its '
            'recorded installation route and source.',
        examples: const [
          DocumentationExample(
            literal: 'agent_resource skill update inst_example --dry-run',
            description: 'Preview updating a managed skill installation.',
          ),
        ],
        exitStatuses: [
          ManualDocs.status1Usage(),
          ManualDocs.status2Invalid(),
          ManualDocs.status3Incomplete(),
          ManualDocs.status4Refused(),
          ManualDocs.status5Restored(),
          ManualDocs.status6Recovery(),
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
          ManualDocs.commandRef(['skill', 'recover']),
          ManualDocs.lifecycleRef,
          ManualDocs.exitStatusesRef,
        ],
        additionalSections: [
          ManualDocs.reviewAndSafety(
            'Use `--dry-run` to preview the update plan. Applying changes '
            'requires `--yes` or interactive confirmation.',
          ),
          ManualDocs.interaction(
            'May prompt for confirmation when run interactively. Declining or '
            'cancelling exits with status 7.',
          ),
          ManualDocs.acquisition(
            'Acquires the updated skill from its recorded local or Git source. '
            'Unavailable or incomplete sources exit with status 3.',
          ),
        ],
      );

  final SkillLifecycleService _service;
  static final _id = NormalPositional('installation-id');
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
  static const _yes = BooleanFlag('yes');

  @override
  String get name => 'update';
  @override
  String get shortDescription =>
      'Update a direct Skill from its recorded route.';

  @override
  Future<String> run(ValueOf valueOf, List<String> args) async {
    final scope = valueOf(_scope);
    if (scope == null || scope == LifecycleScope.all) {
      throw MambaException('Skill update requires --scope project or user.');
    }
    final format = valueOf(_format);
    if (format != 'text' && format != 'json') {
      throw MambaException('Format must be text or json.');
    }
    final result = await _service.update(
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
    );
    return format == 'json'
        ? jsonEncode(result.envelope())
        : result.renderText();
  }
}
