import 'package:agent_resource/components/acquisition_progress.dart';
import 'package:agent_resource/components/trelis_prompt_session.dart';
import 'package:test/test.dart';
import 'package:trelis/trelis.dart';

void main() {
  TrelisPromptSession sessionFor(StringBuffer output) => TrelisPromptSession(
    theme: RailTheme(
      io: IoRecipe.scripted(
        input: const Stream<String>.empty(),
        output: output,
      ),
      interaction: const InteractionPreferences(mode: PromptMode.linear),
    ),
  );

  test('completes Trelis progress and returns the work result', () async {
    final output = StringBuffer();
    final component = AcquisitionProgressComponent(
      label: 'Acquiring',
      session: sessionFor(output),
    );

    expect(await component.render(() async => 42), 42);
    expect(output.toString(), contains('Acquiring'));
  });

  test('fails Trelis progress and preserves the work exception', () async {
    final output = StringBuffer();
    final component = AcquisitionProgressComponent(
      label: 'Acquiring',
      session: sessionFor(output),
    );
    final failure = StateError('acquisition failed');

    await expectLater(
      component.render<void>(() async => throw failure),
      throwsA(same(failure)),
    );
    expect(output.toString(), contains('Acquiring'));
  });

  test(
    'non-terminal suppression performs work without progress output',
    () async {
      final output = StringBuffer();
      final component = AcquisitionProgressComponent(
        label: 'Acquiring',
        session: TrelisPromptSession(
          theme: RailTheme(
            io: IoRecipe.scripted(
              input: const Stream<String>.empty(),
              output: output,
            ),
          ),
          hasTerminal: () => false,
        ),
      );

      expect(await component.render(() async => 7), 7);
      expect(output.toString(), isEmpty);
    },
  );
}
