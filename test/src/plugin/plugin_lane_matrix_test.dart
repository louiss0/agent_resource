import 'package:agent_resource/src/plugin/plugin_lane_matrix.dart';
import 'package:agent_resource/src/plugin/portable_plugin_compatibility.dart';
import 'package:agent_resource/src/plugin/portable_plugin_package_report.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

PortablePluginPackageReport _plugin(
  String name, {
  PortablePluginMcpState mcpState = PortablePluginMcpState.absent,
}) => PortablePluginPackageReport(
  root: '/packs/demo/$name',
  diagnostics: const [],
  manifestName: name,
  skills: [PortablePluginSkill(name: 'review', path: 'skills/review')],
  mcpState: mcpState,
  mcpServerNames: mcpState == PortablePluginMcpState.nonEmpty
      ? const ['server']
      : const [],
  extensionNamespaces: const [],
);

/// A Plugin that Codex accepts and the Compatible portable subset refuses.
PortablePluginPackageReport _mcpPlugin(String name) =>
    _plugin(name, mcpState: PortablePluginMcpState.nonEmpty);

/// Records every driver call, across all lanes, in one ordered journal.
final class _Journal {
  final List<String> events = [];

  Iterable<String> get writes =>
      events.where((event) => !event.startsWith('preflight '));
}

final class _FakeLaneDriver implements PluginLaneDriver {
  _FakeLaneDriver(
    this.journal, {
    this.completion = PluginLaneCompletion.activated,
    this.steps = const ['publish', 'activate'],
    this.failAt = const {},
    this.refuse = const {},
    this.throwOutsideStep = const {},
    this.errorAt = const {},
    this.preflightError = const {},
  });

  final _Journal journal;
  final PluginLaneCompletion completion;
  final List<String> steps;

  /// Plugin name -> step that throws.
  final Map<String, String> failAt;

  /// Plugin names whose preflight refuses.
  final Set<String> refuse;

  /// Plugin names that fail before starting any step.
  final Set<String> throwOutsideStep;

  /// Plugin name -> step that throws an [Error] rather than an [Exception].
  final Map<String, String> errorAt;

  /// Plugin names whose preflight throws an [Error].
  final Set<String> preflightError;

  @override
  Future<void> preflight(PluginLaneTask task) async {
    journal.events.add('preflight ${task.lane.name} ${task.pluginName}');
    if (refuse.contains(task.pluginName)) {
      throw MambaException('client missing');
    }
    if (preflightError.contains(task.pluginName)) {
      throw StateError('preflight bug');
    }
  }

  @override
  Future<PluginLaneCompletion> run(
    PluginLaneTask task,
    PluginLaneSteps progress,
  ) async {
    if (throwOutsideStep.contains(task.pluginName)) {
      throw Exception('boom\u001b[31m');
    }
    for (final step in steps) {
      await progress.run(step, () async {
        journal.events.add('$step ${task.lane.name} ${task.pluginName}');
        if (failAt[task.pluginName] == step) {
          throw MambaException('$step failed');
        }
        if (errorAt[task.pluginName] == step) {
          throw StateError('$step bug');
        }
      });
    }
    return completion;
  }
}

const _unattended = PluginLaneMatrixApproval.unattended();
const _allowIncompatible = PluginLaneMatrixApproval.unattended(
  allowIncompatibleTargets: true,
);

List<String> _statuses(PluginHarnessLaneOutcome lane) => [
  for (final outcome in lane.outcomes) outcome.status.wireName,
];

void main() {
  group('preflight', () {
    test('evaluates the whole matrix before any driver write', () async {
      final journal = _Journal();
      final matrix = PluginLaneMatrix(
        drivers: {
          PortablePluginLane.codex: _FakeLaneDriver(journal),
          PortablePluginLane.antigravity: _FakeLaneDriver(journal),
        },
      );

      await matrix.execute(
        plugins: [_plugin('alpha'), _plugin('beta')],
        lanes: [PortablePluginLane.codex, PortablePluginLane.antigravity],
        approval: _unattended,
      );

      final firstWrite = journal.events.indexWhere(
        (event) => !event.startsWith('preflight '),
      );
      expect(journal.events.take(firstWrite), [
        'preflight codex alpha',
        'preflight codex beta',
        'preflight antigravity alpha',
        'preflight antigravity beta',
      ]);
      expect(
        journal.events.skip(firstWrite),
        everyElement(isNot(startsWith('preflight '))),
      );
    });

    test('reports incompatible lanes without any driver write', () async {
      final journal = _Journal();
      final matrix = PluginLaneMatrix(
        drivers: {
          PortablePluginLane.codex: _FakeLaneDriver(journal),
          PortablePluginLane.claude: _FakeLaneDriver(journal),
        },
      );

      final preflight = await matrix.preflight(
        plugins: [_plugin('alpha'), _mcpPlugin('beta')],
        lanes: [PortablePluginLane.codex, PortablePluginLane.claude],
      );

      expect(journal.writes, isEmpty);
      expect(preflight.hasIncompatibleLanes, isTrue);
      expect(
        [
          for (final cell in preflight.incompatibleLanes)
            '${cell.lane.name} ${cell.pluginName}',
        ],
        ['claude beta'],
      );
      expect(
        preflight.incompatibleLanes.single.compatibility.reasons.single.code,
        PortablePluginIncompatibility.nonEmptyMcpServers,
      );
      // An incompatible Plugin × harness lane is never handed to its driver.
      expect(journal.events, isNot(contains('preflight claude beta')));
    });

    test('collapses repeated targets into one harness lane', () async {
      final matrix = PluginLaneMatrix(
        drivers: {PortablePluginLane.codex: _FakeLaneDriver(_Journal())},
      );

      final preflight = await matrix.preflight(
        plugins: [_plugin('alpha')],
        lanes: [PortablePluginLane.codex, PortablePluginLane.codex],
      );

      expect(preflight.lanes.map((lane) => lane.lane), [
        PortablePluginLane.codex,
      ]);
    });
  });

  group('independent lanes', () {
    test('one Plugin completes end to end before the next', () async {
      final journal = _Journal();
      final matrix = PluginLaneMatrix(
        drivers: {PortablePluginLane.codex: _FakeLaneDriver(journal)},
      );

      await matrix.execute(
        plugins: [_plugin('alpha'), _plugin('beta')],
        lanes: [PortablePluginLane.codex],
        approval: _unattended,
      );

      expect(journal.writes, [
        'publish codex alpha',
        'activate codex alpha',
        'publish codex beta',
        'activate codex beta',
      ]);
    });

    test('a lane stops at its first failure while other lanes continue '
        'without rollback', () async {
      final journal = _Journal();
      final matrix = PluginLaneMatrix(
        drivers: {
          PortablePluginLane.codex: _FakeLaneDriver(
            journal,
            failAt: const {'beta': 'activate'},
          ),
          PortablePluginLane.antigravity: _FakeLaneDriver(journal),
        },
      );

      final result = await matrix.execute(
        plugins: [_plugin('alpha'), _plugin('beta'), _plugin('gamma')],
        lanes: [PortablePluginLane.codex, PortablePluginLane.antigravity],
        approval: _unattended,
      );

      final codex = result.lanes.first;
      final antigravity = result.lanes.last;
      expect(_statuses(codex), ['activated', 'failed', 'untouched']);
      expect(_statuses(antigravity), ['activated', 'activated', 'activated']);
      expect(codex.failed, isTrue);
      expect(codex.stoppedAt!.pluginName, 'beta');
      expect(codex.stoppedAt!.incompleteStep, 'activate');
      expect(codex.stoppedAt!.completedSteps, ['publish']);
      expect(codex.stoppedAt!.message, contains('activate failed'));
      expect(journal.writes, isNot(contains('publish codex gamma')));
      expect(journal.writes, contains('activate antigravity gamma'));
      // Completed work is kept and reported; nothing is rolled back.
      expect(codex.outcomes.first.completedSteps, ['publish', 'activate']);
      expect(result.toJson()['atomic'], isFalse);
      expect(result.toJson()['rolledBack'], isFalse);
      expect(result.succeeded, isFalse);
      expect(result.exitCode, isNonZero);
    });

    test('a failure outside a named step has no incomplete step', () async {
      final matrix = PluginLaneMatrix(
        drivers: {
          PortablePluginLane.codex: _FakeLaneDriver(
            _Journal(),
            throwOutsideStep: const {'alpha'},
          ),
        },
      );

      final result = await matrix.execute(
        plugins: [_plugin('alpha')],
        lanes: [PortablePluginLane.codex],
        approval: _unattended,
      );

      final outcome = result.lanes.single.outcomes.single;
      expect(outcome.status, PluginLaneStatus.failed);
      expect(outcome.incompleteStep, isNull);
      expect(outcome.message, contains(r'boom\u001b[31m'));
      expect(outcome.message, isNot(contains('\u001b')));
    });

    test('a driver preflight refusal fails its lane before any write while '
        'other lanes proceed', () async {
      final journal = _Journal();
      final matrix = PluginLaneMatrix(
        drivers: {
          PortablePluginLane.codex: _FakeLaneDriver(journal),
          PortablePluginLane.antigravity: _FakeLaneDriver(
            journal,
            refuse: const {'beta'},
          ),
        },
      );

      final result = await matrix.execute(
        plugins: [_plugin('alpha'), _plugin('beta')],
        lanes: [PortablePluginLane.codex, PortablePluginLane.antigravity],
        approval: _unattended,
      );

      expect(_statuses(result.lanes.first), ['activated', 'activated']);
      final antigravity = result.lanes.last;
      expect(_statuses(antigravity), ['untouched', 'failed']);
      expect(antigravity.stoppedAt!.incompleteStep, pluginLanePreflightStep);
      expect(antigravity.stoppedAt!.message, contains('client missing'));
      expect(
        journal.writes.where((event) => event.contains('antigravity')),
        isEmpty,
      );
      expect(result.exitCode, isNonZero);
    });

    test('a driver Error fails its lane at the step while other lanes '
        'continue', () async {
      final journal = _Journal();
      final matrix = PluginLaneMatrix(
        drivers: {
          PortablePluginLane.codex: _FakeLaneDriver(
            journal,
            errorAt: const {'alpha': 'activate'},
          ),
          PortablePluginLane.antigravity: _FakeLaneDriver(journal),
        },
      );

      final result = await matrix.execute(
        plugins: [_plugin('alpha'), _plugin('beta')],
        lanes: [PortablePluginLane.codex, PortablePluginLane.antigravity],
        approval: _unattended,
      );

      final codex = result.lanes.first;
      expect(_statuses(codex), ['failed', 'untouched']);
      expect(codex.stoppedAt!.incompleteStep, 'activate');
      expect(codex.stoppedAt!.completedSteps, ['publish']);
      expect(codex.stoppedAt!.message, contains('activate bug'));
      expect(_statuses(result.lanes.last), ['activated', 'activated']);
      expect(result.exitCode, isNonZero);
    });

    test(
      'a driver preflight Error refuses its lane before any write',
      () async {
        final journal = _Journal();
        final matrix = PluginLaneMatrix(
          drivers: {
            PortablePluginLane.codex: _FakeLaneDriver(
              journal,
              preflightError: const {'alpha'},
            ),
            PortablePluginLane.antigravity: _FakeLaneDriver(journal),
          },
        );

        final result = await matrix.execute(
          plugins: [_plugin('alpha')],
          lanes: [PortablePluginLane.codex, PortablePluginLane.antigravity],
          approval: _unattended,
        );

        final codex = result.lanes.first;
        expect(_statuses(codex), ['failed']);
        expect(codex.stoppedAt!.incompleteStep, pluginLanePreflightStep);
        expect(codex.stoppedAt!.message, contains('preflight bug'));
        expect(
          journal.writes.where((event) => event.contains('codex')),
          isEmpty,
        );
        expect(_statuses(result.lanes.last), ['activated']);
      },
    );

    test('an all-incompatible lane without a driver is skipped', () async {
      final journal = _Journal();
      final matrix = PluginLaneMatrix(
        drivers: {PortablePluginLane.codex: _FakeLaneDriver(journal)},
      );

      final result = await matrix.execute(
        plugins: [_mcpPlugin('beta')],
        lanes: [PortablePluginLane.codex, PortablePluginLane.claude],
        approval: _allowIncompatible,
      );

      expect(_statuses(result.lanes.first), ['activated']);
      final claude = result.lanes.last;
      expect(_statuses(claude), ['skipped-incompatible']);
      expect(claude.failed, isFalse);
      expect(result.exitCode, isNonZero);
    });

    test('a lane without a registered driver is refused as a route not yet '
        'available', () async {
      final journal = _Journal();
      final matrix = PluginLaneMatrix(
        drivers: {PortablePluginLane.codex: _FakeLaneDriver(journal)},
      );

      final result = await matrix.execute(
        plugins: [_plugin('alpha')],
        lanes: [PortablePluginLane.claude, PortablePluginLane.codex],
        approval: _unattended,
      );

      final claude = result.lanes.first;
      expect(_statuses(claude), ['failed']);
      expect(claude.stoppedAt!.incompleteStep, pluginLanePreflightStep);
      expect(claude.stoppedAt!.message, contains('not yet available'));
      expect(_statuses(result.lanes.last), ['activated']);
      expect(result.exitCode, isNonZero);
    });
  });

  group('incompatible lanes', () {
    PluginLaneMatrix mixedMatrix(_Journal journal) => PluginLaneMatrix(
      drivers: {
        PortablePluginLane.codex: _FakeLaneDriver(journal),
        PortablePluginLane.claude: _FakeLaneDriver(journal),
      },
    );
    final plugins = [_plugin('alpha'), _mcpPlugin('beta')];
    const lanes = [PortablePluginLane.codex, PortablePluginLane.claude];

    test(
      'unattended mode refuses the whole invocation before any write',
      () async {
        final journal = _Journal();

        await expectLater(
          mixedMatrix(journal)
              .execute(plugins: plugins, lanes: lanes, approval: _unattended),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('Plugin "beta" is incompatible'),
                contains('--allow-incompatible-targets'),
              ),
            ),
          ),
        );
        expect(journal.writes, isEmpty);
      },
    );

    test('allow-incompatible lets compatible lanes proceed but reports the '
        'skipped lane and stays nonzero', () async {
      final journal = _Journal();

      final result = await mixedMatrix(
        journal,
      ).execute(plugins: plugins, lanes: lanes, approval: _allowIncompatible);

      expect(_statuses(result.lanes.first), ['activated', 'activated']);
      expect(_statuses(result.lanes.last), [
        'activated',
        'skipped-incompatible',
      ]);
      expect(journal.writes, isNot(contains('publish claude beta')));
      expect(result.lanes.last.outcomes.last.message, contains('incompatible'));
      expect(result.succeeded, isFalse);
      expect(result.exitCode, isNonZero);
    });

    test(
      'interactive callers may confirm skipping incompatible lanes',
      () async {
        final journal = _Journal();
        PluginLaneMatrixPreflight? shown;

        final result = await mixedMatrix(journal).execute(
          plugins: plugins,
          lanes: lanes,
          approval: PluginLaneMatrixApproval.interactive(
            confirmSkippingIncompatible: (preflight) async {
              shown = preflight;
              expect(journal.writes, isEmpty);
              return true;
            },
          ),
        );

        expect(shown!.incompatibleLanes.single.pluginName, 'beta');
        expect(_statuses(result.lanes.last), [
          'activated',
          'skipped-incompatible',
        ]);
        expect(result.exitCode, isNonZero);
      },
    );

    test('an interactive decline refuses before any write', () async {
      final journal = _Journal();

      await expectLater(
        mixedMatrix(journal).execute(
          plugins: plugins,
          lanes: lanes,
          approval: PluginLaneMatrixApproval.interactive(
            confirmSkippingIncompatible: (_) async => false,
          ),
        ),
        throwsA(isA<MambaException>()),
      );
      expect(journal.writes, isEmpty);
    });

    test('a fully compatible matrix never asks for confirmation', () async {
      final result = await mixedMatrix(_Journal()).execute(
        plugins: [_plugin('alpha')],
        lanes: lanes,
        approval: PluginLaneMatrixApproval.interactive(
          confirmSkippingIncompatible: (_) async =>
              fail('confirmation must not be requested'),
        ),
      );

      expect(result.succeeded, isTrue);
      expect(result.exitCode, 0);
    });
  });

  group('structured result', () {
    test('reports completed, availability-only and activated lanes', () async {
      final matrix = PluginLaneMatrix(
        drivers: {
          PortablePluginLane.codex: _FakeLaneDriver(
            _Journal(),
            completion: PluginLaneCompletion.availabilityOnly,
            steps: const ['publish'],
          ),
          PortablePluginLane.claude: _FakeLaneDriver(_Journal()),
          PortablePluginLane.antigravity: _FakeLaneDriver(
            _Journal(),
            completion: PluginLaneCompletion.completed,
          ),
        },
      );

      final result = await matrix.execute(
        plugins: [_plugin('alpha')],
        lanes: PortablePluginLane.values,
        approval: _unattended,
      );

      expect(result.lanes.map(_statuses), [
        ['availability-only'],
        ['activated'],
        ['completed'],
      ]);
      expect(result.succeeded, isTrue);
      expect(result.exitCode, 0);
    });

    test(
      'serializes every lane with its status and exact incomplete step',
      () async {
        final matrix = PluginLaneMatrix(
          drivers: {
            PortablePluginLane.codex: _FakeLaneDriver(
              _Journal(),
              failAt: const {'alpha': 'publish'},
            ),
            PortablePluginLane.claude: _FakeLaneDriver(_Journal()),
          },
        );

        final result = await matrix.execute(
          plugins: [_plugin('alpha'), _mcpPlugin('beta')],
          lanes: [PortablePluginLane.codex, PortablePluginLane.claude],
          approval: _allowIncompatible,
        );

        final json = result.toJson();
        expect(json['succeeded'], isFalse);
        expect(json['exitCode'], 1);
        final lanes = (json['lanes']! as List).cast<Map<String, Object?>>();
        expect(lanes.first['lane'], 'codex');
        expect(lanes.first['failed'], isTrue);
        expect(lanes.first['incompleteStep'], 'publish');
        final codexPlugins = (lanes.first['plugins']! as List)
            .cast<Map<String, Object?>>();
        expect(codexPlugins.first, containsPair('status', 'failed'));
        expect(codexPlugins.first, containsPair('incompleteStep', 'publish'));
        expect(codexPlugins.first, containsPair('completedSteps', isEmpty));
        expect(codexPlugins.last, containsPair('status', 'untouched'));
        final claudePlugins = (lanes.last['plugins']! as List)
            .cast<Map<String, Object?>>();
        expect(claudePlugins.map((plugin) => plugin['status']), [
          'activated',
          'skipped-incompatible',
        ]);
        expect(
          (claudePlugins.last['compatibility']! as Map)['compatibility'],
          'incompatible',
        );
      },
    );
  });
}
