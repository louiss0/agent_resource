import 'package:agent_resource/components/acquisition_progress.dart';
import 'package:agent_resource/components/guided_value.dart';
import 'package:agent_resource/components/installation_approval.dart';
import 'package:agent_resource/components/installation_source.dart';
import 'package:agent_resource/components/resource_selector.dart';
import 'package:agent_resource/components/trelis_prompt_adapter.dart';
import 'package:agent_resource/components/trelis_prompt_session.dart';
import 'package:agent_resource/src/diagnostics/app_diagnostics.dart';
import 'package:trelis/trelis.dart';
import 'package:test/test.dart';

void main() {
  RailTheme themeFor(String input) => RailTheme(
    io: IoRecipe.scripted(input: Stream.value(input), output: StringBuffer()),
  );

  test(
    'maps accepted text and blank answers to the existing nullable contract',
    () async {
      final accepted = GuidedValueComponent(
        label: 'Name',
        session: TrelisPromptSession(theme: themeFor('Ada\n')),
      );
      expect(await accepted.render(), 'Ada');

      final blank = GuidedValueComponent(
        label: 'Name',
        session: TrelisPromptSession(theme: themeFor('\n')),
      );
      expect(await blank.render(), isNull);
    },
  );

  test(
    'maps Trelis cancellation and unavailable confirmation to false',
    () async {
      final cancelled = InstallationApprovalComponent(
        label: 'Apply?',
        session: TrelisPromptSession(theme: themeFor('/cancel\n')),
      );
      expect(await cancelled.render(), isFalse);

      final unavailable = InstallationApprovalComponent(
        label: 'Apply?',
        session: TrelisPromptSession(
          theme: RailTheme(
            io: IoRecipe.scripted(
              input: const Stream<String>.empty(),
              output: StringBuffer(),
            ),
          ),
        ),
      );
      expect(await unavailable.render(), isFalse);
    },
  );

  test('maps a choice through the shared adapter session', () async {
    final adapter = TrelisPromptAdapter(
      session: TrelisPromptSession(theme: themeFor('2\r')),
    );
    expect(await adapter.packChoice('Choice', ['one', 'two']), 'two');
  });

  test('maps source input through the shared adapter session', () async {
    final adapter = TrelisPromptAdapter(
      session: TrelisPromptSession(theme: themeFor('source path\n')),
    );
    expect(
      await InstallationSourceComponent(session: adapter.session).render(),
      'source path',
    );
  });

  test('records prompt outcomes without typed answer contents', () async {
    final events = <Object?>[];
    final diagnostics = AppDiagnostics.capturing(
      (record) => events.add(record.attrs),
      verbosity: 1,
    );
    final session = TrelisPromptSession(
      theme: themeFor('secret answer\n'),
      diagnostics: diagnostics,
    );

    expect(
      await GuidedValueComponent(session: session).render(),
      'secret answer',
    );
    expect(events, hasLength(1));
    final attrs = events.single as Map<String, Object?>;
    expect(attrs['event'], 'prompt.completed');
    expect(attrs['prompt_kind'], 'text_input');
    expect(attrs['outcome'], 'accepted');
    expect(attrs.values, isNot(contains('secret answer')));
  });

  test(
    'verbose suppression bypasses spinner presentation but preserves work',
    () async {
      var verbose = false;
      final session = TrelisPromptSession(
        theme: themeFor(''),
        suppressProgress: () => verbose,
      );
      var calls = 0;
      expect(
        await AcquisitionProgressComponent(
          label: 'Acquire',
          session: session,
        ).render(() async {
          calls++;
          return 42;
        }),
        42,
      );
      expect(calls, 1);

      verbose = true;
      expect(
        await AcquisitionProgressComponent(
          label: 'Acquire',
          session: session,
        ).render(() async => 43),
        43,
      );
    },
  );

  test('empty resource selection retains empty-selection semantics', () async {
    final result = await ResourceSelectorComponent(
      options: const [],
      session: TrelisPromptSession(theme: themeFor('')),
    ).render();
    expect(result, isEmpty);
  });
}
