import 'package:agent_resource/components/agent_profile.dart';
import 'package:agent_resource/components/installation_approval.dart';
import 'package:agent_resource/components/installation_source.dart';
import 'package:agent_resource/components/resource_selector.dart';
import 'package:agent_resource/components/skill_target_selector.dart';
import 'package:agent_resource/components/trelis_prompt_session.dart';
import 'package:test/test.dart';
import 'package:trelis/trelis.dart';

void main() {
  TrelisPromptSession sessionFor(String input) => TrelisPromptSession(
    theme: RailTheme(
      io: IoRecipe.scripted(input: Stream.value(input), output: StringBuffer()),
      interaction: const InteractionPreferences(mode: PromptMode.linear),
    ),
  );

  test('profile maps accepted selection and cancellation', () async {
    expect(
      await AgentProfileComponent(session: sessionFor('2\r')).render(),
      'codex',
    );
    expect(
      await AgentProfileComponent(session: sessionFor('/cancel\n')).render(),
      isNull,
    );
  });

  test('approval preserves affirmative and unavailable results', () async {
    expect(
      await InstallationApprovalComponent(
        hasTerminal: () => true,
        session: sessionFor('y\r'),
      ).render(),
      isTrue,
    );
    expect(
      await InstallationApprovalComponent(
        hasTerminal: () => false,
        session: sessionFor(''),
      ).render(),
      isFalse,
    );
  });

  test(
    'source trims accepted input and treats blank as cancellation',
    () async {
      expect(
        await InstallationSourceComponent(session: sessionFor('  path  \n'))
            .render(),
        'path',
      );
      expect(
        await InstallationSourceComponent(session: sessionFor('  \n')).render(),
        isNull,
      );
    },
  );

  test('resource selection preserves defaults and empty options', () async {
    expect(
      await ResourceSelectorComponent(
        options: const ['a'],
        defaults: const [0],
        session: sessionFor('/done\r'),
      ).render(),
      [0],
    );
    expect(
      await ResourceSelectorComponent(
        options: const [],
        session: sessionFor(''),
      ).render(),
      isEmpty,
    );
  });

  test('target defaults survive the Trelis selection contract', () async {
    expect(
      await SkillTargetSelectorComponent(
        options: const ['a', 'b', 'c'],
        defaults: const [0, 2],
        session: sessionFor('/done\r'),
      ).render(),
      [0, 2],
    );
    expect(
      await SkillTargetSelectorComponent(
        options: const [],
        session: sessionFor(''),
      ).render(),
      isEmpty,
    );
  });
}
