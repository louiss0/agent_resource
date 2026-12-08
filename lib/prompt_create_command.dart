import 'src/authoring/authoring_inputs.dart';
import 'src/authoring/guided_create_command.dart';

/// The `prompt create` command.
///
/// The command creates one native Prompt from named native selections and a
/// plain-text instruction body. It never accepts a JSON operation request.
final class PromptCreateCommand extends GuidedCreateCommand {
  PromptCreateCommand({required super.guided, super.terminal})
    : super(
        kind: AuthoringKind.prompt,
        longDescription:
            'Author one native prompt from a plain-text instruction body. '
            'Supply the body from a file, standard input, or inline text, or '
            'compose it in your editor when running interactively. You review '
            'the proposed prompt before anything is published. A prompt is '
            'always a plain native file: there is no managed installation '
            'lifecycle for prompts.',
      );

  @override
  String get name => 'create';

  @override
  String get commandPath => 'prompt create';

  @override
  List<AuthoringProfile> get supportedProfiles => const <AuthoringProfile>[
    AuthoringProfile.claude,
    AuthoringProfile.codex,
    AuthoringProfile.pi,
    AuthoringProfile.global,
  ];

  @override
  String get shortDescription => 'Create a native Prompt from plain text.';
}
