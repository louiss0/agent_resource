import 'src/authoring/authoring_inputs.dart';
import 'src/authoring/guided_create_command.dart';

/// The `skill create` command.
///
/// The command creates one native Skill from named native selections and a
/// plain-text instruction body. It never accepts a JSON operation request.
final class SkillCreateCommand extends GuidedCreateCommand {
  SkillCreateCommand({required super.guided, super.terminal})
    : super(
        kind: AuthoringKind.skill,
        longDescription:
            'Author one native skill from a plain-text instruction body. '
            'Supply the body from a file, standard input, or inline text, or '
            'compose it in your editor when running interactively. You review '
            'the proposed skill, its target, and its ownership before '
            'anything is published. The result is a plain native file unless '
            'you explicitly choose a managed installation.',
      );

  @override
  String get name => 'create';

  @override
  String get commandPath => 'skill create';

  @override
  List<AuthoringProfile> get supportedProfiles => const <AuthoringProfile>[
    AuthoringProfile.claude,
    AuthoringProfile.codex,
    AuthoringProfile.pi,
    AuthoringProfile.antigravity,
  ];

  @override
  String get shortDescription => 'Create a native Skill from plain text.';
}
