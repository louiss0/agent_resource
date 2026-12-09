import 'package:mamba/mamba.dart';

import 'src/authoring/authoring_inputs.dart';
import 'src/authoring/guided_create_command.dart';

/// The `skill edit` route: a reviewed in-place Skill authoring operation.
final class SkillEditCommand extends GuidedCreateCommand {
  SkillEditCommand({required super.guided, super.terminal})
    : super(
        kind: AuthoringKind.skill,
        options: <Option<Object?>>[_source],
        longDescription:
            'Edit one native skill through a reviewed plan. You select the '
            'source directory and target profile, review the proposed '
            'changes, then publish them explicitly. Use it to iterate on a '
            'skill with the same safety review as creating one.',
      );

  static final _source = StringOption(
    'source',
    description: 'The native Skill directory to edit.',
  );

  @override
  String get name => 'edit';

  @override
  String get commandPath => 'skill edit';

  @override
  AuthoringOperation get operation => AuthoringOperation.edit;

  @override
  List<AuthoringProfile> get supportedProfiles => const <AuthoringProfile>[
    AuthoringProfile.claude,
    AuthoringProfile.codex,
    AuthoringProfile.pi,
    AuthoringProfile.antigravity,
  ];

  @override
  String get shortDescription => 'Edit a native Skill through a reviewed plan.';

  @override
  String? sourcePath(ValueOf valueOf) => valueOf(_source);
}
