import 'dart:async';

import 'package:agent_resource/src/plugin/interaction/noctua_form_session_adapter.dart';
import 'package:nocterm/nocterm.dart';
import 'package:noctua/noctua.dart';
import 'package:test/test.dart';

void main() {
  PaginatedForm emptyForm(
    SubmissionSuccessHandler<Map<String, Object?>> onSuccess,
  ) {
    return PaginatedForm(
      onSuccess: onSuccess,
      fieldSets: const <FieldSet>[
        FieldSet(name: 'Only', children: <Component>[]),
      ],
    );
  }

  group('NoctuaFormSessionAdapter', () {
    test('fails before building or running when an interactive terminal is unavailable', () async {
      var built = false;
      var ran = false;
      final adapter = NoctuaFormSessionAdapter(
        hasTerminal: () => false,
        runApplication: (_) async => ran = true,
      );

      await expectLater(
        adapter.runPaginatedForm<Map<String, Object?>>(
          buildForm: (onSuccess) {
            built = true;
            return emptyForm(onSuccess);
          },
          interpret: (values) => values,
        ),
        throwsA(
          isA<FormTerminalUnavailableException>()
              .having((error) => error.exitCode, 'exitCode', 4)
              .having(
                (error) => error.message,
                'message',
                contains('terminal'),
              ),
        ),
      );
      expect(built, isFalse);
      expect(ran, isFalse);
    });

    test('extracts the fixed label-keyed submission and converts it to a domain value', () async {
      final adapter = NoctuaFormSessionAdapter(
        hasTerminal: () => true,
        runApplication: (_) async {},
        shutdown: () {},
      );

      final result = await adapter.runPaginatedForm<String>(
        buildForm: (onSuccess) {
          onSuccess(<String, Object?>{'name': '  demo  '});
          return emptyForm(onSuccess);
        },
        interpret: (values) => (values['name']! as String).trim(),
      );

      expect(result.status, FormSessionStatus.completed);
      expect(result.isComplete, isTrue);
      expect(result.value, 'demo');
      expect(result.exitCode, isNull);
    });

    test(
      'represents controlled cancellation with process status 7 semantics',
      () async {
        final adapter = NoctuaFormSessionAdapter(
          hasTerminal: () => true,
          runApplication: (component) async {
            (component as FormCancellationScope).requestCancellation();
          },
          shutdown: () {},
        );

        final result = await adapter.runPaginatedForm<Object>(
          buildForm: emptyForm,
          interpret: (values) => values,
        );

        expect(result.status, FormSessionStatus.cancelled);
        expect(result.isCancelled, isTrue);
        expect(result.exitCode, formSessionCancellationExitCode);
        expect(formSessionCancellationExitCode, 7);
      },
    );

    test('runs a form sequence in deterministic order and threads fixed maps forward', () async {
      final adapter = NoctuaFormSessionAdapter(
        hasTerminal: () => true,
        runApplication: (_) async {},
        shutdown: () {},
      );
      final events = <String>[];

      final result = await adapter.runPaginatedFormSequence(
        <NoctuaPaginatedFormStep>[
          NoctuaFormStep<String>(
            buildForm: (priorValues, onSuccess) {
              events.add('build-setup');
              onSuccess(<String, Object?>{'step': 'setup'});
              return emptyForm(onSuccess);
            },
            interpret: (values) {
              events.add('interpret-${values['step']}');
              return 'setup-value';
            },
          ),
          NoctuaFormStep<String>(
            buildForm: (priorValues, onSuccess) {
              events.add('build-authoring-after-${priorValues.single}');
              onSuccess(<String, Object?>{'step': 'authoring'});
              return emptyForm(onSuccess);
            },
            interpret: (values) {
              events.add('interpret-${values['step']}');
              return 'authoring-value';
            },
          ),
        ],
      );

      expect(result.status, FormSessionStatus.completed);
      expect(result.value, <Object?>['setup-value', 'authoring-value']);
      expect(events, <String>[
        'build-setup',
        'interpret-setup',
        'build-authoring-after-setup-value',
        'interpret-authoring',
      ]);
    });

    test('stops a form sequence at controlled cancellation', () async {
      var forms = 0;
      final adapter = NoctuaFormSessionAdapter(
        hasTerminal: () => true,
        runApplication: (component) async {
          forms++;
          (component as FormCancellationScope).requestCancellation();
        },
        shutdown: () {},
      );

      final result = await adapter.runPaginatedFormSequence(
        <NoctuaPaginatedFormStep>[
          NoctuaFormStep<Object>(
            buildForm: (_, onSuccess) => emptyForm(onSuccess),
            interpret: (values) => values,
          ),
          NoctuaFormStep<Object>(
            buildForm: (_, onSuccess) => emptyForm(onSuccess),
            interpret: (values) => values,
          ),
        ],
      );

      expect(result.status, FormSessionStatus.cancelled);
      expect(result.exitCode, formSessionCancellationExitCode);
      expect(forms, 1);
    });

    test('detects terminal shutdown without submission or cancellation as incomplete', () async {
      final adapter = NoctuaFormSessionAdapter(
        hasTerminal: () => true,
        runApplication: (_) async {},
        shutdown: () {},
      );

      final result = await adapter.runPaginatedForm<Object>(
        buildForm: emptyForm,
        interpret: (values) => values,
      );

      expect(result.status, FormSessionStatus.incomplete);
      expect(result.isComplete, isFalse);
      expect(result.isCancelled, isFalse);
      expect(result.exitCode, isNull);
    });
  });

  group('FormCancellationScope', () {
    test('Escape is controlled cancellation', () async {
      await testNocterm('setup escape cancellation', (tester) async {
        var cancelled = false;
        await tester.pumpComponent(
          FormCancellationScope(
            onCancel: () => cancelled = true,
            shutdown: () {},
            child: const TextInput(label: 'name'),
          ),
        );

        await tester.sendEscape();
        await tester.pump();

        expect(cancelled, isTrue);
      });
    });

    test('Ctrl+C is controlled cancellation rather than unmediated process shutdown', () async {
      await testNocterm('setup ctrl-c cancellation', (tester) async {
        var cancelled = false;
        await tester.pumpComponent(
          FormCancellationScope(
            onCancel: () => cancelled = true,
            shutdown: () {},
            child: const TextInput(label: 'name'),
          ),
        );

        await tester.sendKeyEvent(
          const KeyboardEvent(
            logicalKey: LogicalKey.keyC,
            modifiers: ModifierKeys(ctrl: true),
          ),
        );
        await tester.pump();

        expect(cancelled, isTrue);
      });
    });

    test('a raw Escape cancels even when Noctua navigation mode consumes the bubbling key', () async {
      await testNocterm('navigation escape cancellation', (tester) async {
        final keys = StreamController<KeyboardEvent>();
        addTearDown(keys.close);
        var cancelled = false;
        await tester.pumpComponent(
          FormCancellationScope(
            onCancel: () => cancelled = true,
            shutdown: () {},
            keyboardEvents: () => keys.stream,
            child: PaginatedForm(
              onSuccess: (_) => null,
              vimNavigation: true,
              fieldSets: const <FieldSet>[
                FieldSet(
                  name: 'Only',
                  children: <Component>[TextInput(label: 'name')],
                ),
              ],
            ),
          ),
        );

        await tester.sendKeyEvent(
          const KeyboardEvent(
            logicalKey: LogicalKey.keyX,
            modifiers: ModifierKeys(ctrl: true),
          ),
        );
        await tester.pump();
        await tester.sendEscape();
        await tester.pump();
        expect(
          cancelled,
          isFalse,
          reason:
              'the pre-existing bubbled Escape is consumed by navigation mode',
        );

        keys.add(const KeyboardEvent(logicalKey: LogicalKey.escape));
        await Future<void>.delayed(Duration.zero);
        await tester.pump();

        expect(cancelled, isTrue);
      });
    });

    test(
      'a raw Escape cancels while the Noctua help modal owns the key',
      () async {
        await testNocterm('help escape cancellation', (tester) async {
          final keys = StreamController<KeyboardEvent>();
          addTearDown(keys.close);
          var cancelled = false;
          await tester.pumpComponent(
            FormCancellationScope(
              onCancel: () => cancelled = true,
              shutdown: () {},
              keyboardEvents: () => keys.stream,
              child: PaginatedForm(
                onSuccess: (_) => null,
                fieldSets: const <FieldSet>[
                  FieldSet(
                    name: 'Only',
                    children: <Component>[TextInput(label: 'name')],
                  ),
                ],
              ),
            ),
          );

          await tester.sendKeyEvent(
            const KeyboardEvent(logicalKey: LogicalKey.f1),
          );
          await tester.pump();
          await tester.sendEscape();
          await tester.pump();
          expect(
            cancelled,
            isFalse,
            reason: 'the pre-existing bubbled Escape only closes form help',
          );

          keys.add(const KeyboardEvent(logicalKey: LogicalKey.escape));
          await Future<void>.delayed(Duration.zero);
          await tester.pump();

          expect(cancelled, isTrue);
        });
      },
    );

    test(
      'a raw Escape cancels while a text suggestion list owns the bubbling key',
      () async {
        await testNocterm('suggestion escape cancellation', (tester) async {
          final keys = StreamController<KeyboardEvent>();
          addTearDown(keys.close);
          var cancelled = false;
          await tester.pumpComponent(
            FormCancellationScope(
              onCancel: () => cancelled = true,
              shutdown: () {},
              keyboardEvents: () => keys.stream,
              child: PaginatedForm(
                onSuccess: (_) => null,
                fieldSets: const <FieldSet>[
                  FieldSet(
                    name: 'Only',
                    children: <Component>[
                      TextInput(
                        label: 'name',
                        suggestions: <TextSuggestion>[
                          TextSuggestion(label: 'alpha'),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );

          await tester.enterText('al');
          await tester.pump();
          await tester.sendEscape();
          await tester.pump();
          expect(
            cancelled,
            isFalse,
            reason:
                'the pre-existing bubbled Escape only dismisses suggestions',
          );

          keys.add(const KeyboardEvent(logicalKey: LogicalKey.escape));
          await Future<void>.delayed(Duration.zero);
          await tester.pump();

          expect(cancelled, isTrue);
        });
      },
    );

    test('a raw Ctrl+C cancels even when a focused control consumes the bubbling key', () async {
      await testNocterm('consumed ctrl-c cancellation', (tester) async {
        final keys = StreamController<KeyboardEvent>();
        addTearDown(keys.close);
        var cancelled = false;
        await tester.pumpComponent(
          FormCancellationScope(
            onCancel: () => cancelled = true,
            shutdown: () {},
            keyboardEvents: () => keys.stream,
            child: Focusable(
              focused: true,
              onKeyEvent: (_) => true,
              child: const Text('consumer'),
            ),
          ),
        );

        await tester.sendKeyEvent(
          const KeyboardEvent(
            logicalKey: LogicalKey.keyC,
            modifiers: ModifierKeys(ctrl: true),
          ),
        );
        await tester.pump();
        expect(cancelled, isFalse);

        keys.add(
          const KeyboardEvent(
            logicalKey: LogicalKey.keyC,
            modifiers: ModifierKeys(ctrl: true),
          ),
        );
        await Future<void>.delayed(Duration.zero);
        await tester.pump();

        expect(cancelled, isTrue);
      });
    });

    test('ordinary raw keys do not cancel', () async {
      await testNocterm('ordinary key is not cancellation', (tester) async {
        final keys = StreamController<KeyboardEvent>();
        addTearDown(keys.close);
        var cancelled = false;
        await tester.pumpComponent(
          FormCancellationScope(
            onCancel: () => cancelled = true,
            shutdown: () {},
            keyboardEvents: () => keys.stream,
            child: const TextInput(label: 'name'),
          ),
        );

        keys.add(const KeyboardEvent(logicalKey: LogicalKey.keyX));
        await Future<void>.delayed(Duration.zero);
        await tester.pump();

        expect(cancelled, isFalse);
      });
    });
  });
}
