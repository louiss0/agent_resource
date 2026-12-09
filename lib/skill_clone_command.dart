import 'package:mamba/mamba.dart';

import 'src/authoring/authoring_inputs.dart';
import 'src/authoring/guided_create_command.dart';

/// The `skill clone` route: a reviewed copy of one native Skill.
final class SkillCloneCommand extends GuidedCreateCommand {
  SkillCloneCommand({required super.guided, super.terminal})
    : super(
        kind: AuthoringKind.skill,
        options: <Option<Object?>>[_source],
        longDescription:
            'Copy one native skill into a separate new skill, preserving its '
            'instructions exactly. You review the plan first; nothing is '
            'written until you apply it. Use it to fork a skill you want to '
            'evolve independently.',
      );

  static final _source = StringOption(
    'source',
    description: 'The native Skill directory to clone.',
  );

  @override
  String get name => 'clone';

  @override
  String get commandPath => 'skill clone';

  @override
  AuthoringOperation get operation => AuthoringOperation.clone;

  @override
  List<AuthoringProfile> get supportedProfiles => const <AuthoringProfile>[
    AuthoringProfile.claude,
    AuthoringProfile.codex,
    AuthoringProfile.pi,
    AuthoringProfile.antigravity,
  ];

  @override
  String get shortDescription =>
      'Clone a native Skill through a reviewed plan.';

  @override
  String? sourcePath(ValueOf valueOf) => valueOf(_source);
}
