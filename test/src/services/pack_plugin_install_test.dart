import 'dart:convert';

import 'package:agent_resource/src/pack/github_release_resolver.dart';
import 'package:agent_resource/src/pack/pack_configuration.dart'
    show GitHubPackSource, ReleaseTrack;
import 'package:agent_resource/src/pack/release_policy.dart';
import 'package:agent_resource/src/plugin/plugin_candidate_discovery.dart';
import 'package:agent_resource/src/plugin/plugin_catalog_source.dart';
import 'package:agent_resource/src/plugin/plugin_install_plan.dart';
import 'package:agent_resource/src/plugin/plugin_lane_drivers.dart';
import 'package:agent_resource/src/plugin/plugin_lane_matrix.dart';
import 'package:agent_resource/src/plugin/portable_plugin_compatibility.dart';
import 'package:agent_resource/src/plugin/portable_plugin_package_report.dart';
import 'package:agent_resource/src/services/acquisition_service.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/services/pack_lifecycle_service.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

/// A fake harness lane driver that writes one marker file per Plugin.
final class _FakeDriver implements PluginInstallLaneDriver {
  _FakeDriver(
    this.fs,
    this.context,
    this.journal, {
    this.sharedConsequences = const [],
    this.publicationConsequences = const [],
    this.refuseActivation = false,
    this.failRun = false,
    this.availabilityOnly = false,
  });

  final fslib.FileSystem fs;
  final PluginInstallLaneContext context;
  final List<String> journal;
  final List<String> sharedConsequences;
  final List<String> publicationConsequences;
  final bool refuseActivation;
  final bool failRun;
  final bool availabilityOnly;

  String get lane => context.lane.name;

  @override
  Future<void> preflight(PluginLaneTask task) async {
    journal.add('preflight $lane ${task.pluginName}');
  }

  @override
  Future<List<String>> describePublication(PluginLaneTask task) async {
    journal.add('describe-publication $lane ${task.pluginName}');
    return publicationConsequences;
  }

  @override
  Future<PluginLaneActivation> describeActivation(PluginLaneTask task) async {
    journal.add('describe $lane ${task.pluginName}');
    if (refuseActivation) {
      throw MambaException('the $lane client installer is unavailable');
    }
    // Reactivation reuses an owned current publication, so the disclosed
    // handoff depends on the publication state.
    final published = fs
        .file(fs.path.join(context.cwd, '.fake', lane, task.pluginName))
        .existsSync();
    return PluginLaneActivation(
      handoff: published
          ? '$lane client installs the published ${task.pluginName}'
          : '$lane publishes and client installs ${task.pluginName}',
      sharedConsequences: sharedConsequences,
    );
  }

  @override
  Future<PluginLaneCompletion> run(
    PluginLaneTask task,
    PluginLaneSteps steps,
  ) async {
    await steps.run('publish', () async {
      journal.add('publish $lane ${task.pluginName}');
      if (failRun) throw MambaException('disk full');
      fs.file(fs.path.join(context.cwd, '.fake', lane, task.pluginName))
        ..createSync(recursive: true)
        ..writeAsStringSync('available');
    });
    if (!context.activate || availabilityOnly) {
      return PluginLaneCompletion.availabilityOnly;
    }
    await steps.run('activate', () async {
      journal.add('activate $lane ${task.pluginName}');
    });
    return PluginLaneCompletion.activated;
  }
}

void main() {
  group('pack install --type plugin', () {
    late fslib.FileSystem fs;
    late fslib.Directory sandbox;
    late fslib.Directory project;
    late fslib.Directory home;
    late fslib.Directory source;
    late List<String> journal;

    setUp(() {
      fs = MemoryFileSystem(style: FileSystemStyle.posix);
      sandbox = fs.directory('/sandbox')..createSync();
      project = fs.directory(fs.path.join(sandbox.path, 'project'))
        ..createSync();
      home = fs.directory(fs.path.join(sandbox.path, 'home'))..createSync();
      source = fs.directory(fs.path.join(sandbox.path, 'source'))..createSync();
      journal = [];
      fs
          .file(fs.path.join(project.path, 'agent-resources.toml'))
          .writeAsStringSync('''
schema_version = 1
[packs."local/demo".source]
kind = "local"
path = "../source"
[packs."local/demo".update]
track = { kind = "local" }
''');
      writePlugin(source, 'review-kit');
      writePlugin(source, 'mcp-kit', mcp: true);
    });

    PluginLaneDriverRegistry registry({
      Set<PortablePluginLane> lanes = const {
        PortablePluginLane.codex,
        PortablePluginLane.claude,
        PortablePluginLane.antigravity,
      },
      List<String> sharedConsequences = const [],
      List<String> publicationConsequences = const [],
      bool refuseActivation = false,
      Set<PortablePluginLane> failRun = const {},
      Set<PortablePluginLane> availabilityOnly = const {},
    }) => PluginLaneDriverRegistry({
      for (final lane in lanes)
        lane: (context) => _FakeDriver(
          fs,
          context,
          journal,
          sharedConsequences: sharedConsequences,
          publicationConsequences: publicationConsequences,
          refuseActivation: refuseActivation,
          failRun: failRun.contains(context.lane),
          availabilityOnly: availabilityOnly.contains(context.lane),
        ),
    });

    PackLifecycleService service([PluginLaneDriverRegistry? drivers]) =>
        PackLifecycleService.withDependencies(
          fileSystem: fs,
          pluginDrivers: drivers ?? registry(),
        );

    PackLifecycleRequest request({
      List<String> only = const ['review-kit'],
      List<String> targets = const ['codex'],
      PackOperation operation = PackOperation.install,
      List<PackResourceType> types = const [PackResourceType.plugin],
      bool clientInstall = false,
      bool yes = true,
      bool ackClientsStopped = false,
      bool ackSharedActivation = false,
      bool allowIncompatibleTargets = false,
      bool dryRun = false,
      bool interactive = false,
      String? reviewedPlan,
      Future<bool> Function(PluginInstallPlan plan)? pluginReview,
      String pack = 'local/demo',
      String? release,
      String? bump,
      bool includePrerelease = false,
      String? stateDir,
    }) => PackLifecycleRequest(
      operation: operation,
      resourceType: types.first,
      resourceTypes: types,
      pack: pack,
      processWorkingDirectory: sandbox.path,
      environment: {'HOME': home.path},
      scope: LifecycleScope.project,
      cwd: project.path,
      projectRoot: project.path,
      home: home.path,
      only: only,
      targets: targets,
      clientInstall: clientInstall,
      yes: yes,
      ackClientsStopped: ackClientsStopped,
      ackSharedActivation: ackSharedActivation,
      allowIncompatibleTargets: allowIncompatibleTargets,
      dryRun: dryRun,
      interactive: interactive,
      reviewedPlan: reviewedPlan,
      pluginReview: pluginReview,
      release: release,
      bump: bump,
      includePrerelease: includePrerelease,
      stateDir: stateDir,
    );

    List<String> snapshot() => [
      for (final entity in sandbox.listSync(
        recursive: true,
        followLinks: false,
      ))
        entity is fslib.File
            ? '${entity.path}:${entity.readAsStringSync()}'
            : entity.path,
    ]..sort();

    Iterable<String> writes() => journal.where(
      (event) => event.startsWith('publish ') || event.startsWith('activate '),
    );

    Matcher refusal(String text) => throwsA(
      isA<MambaException>().having(
        (error) => error.message,
        'message',
        contains(text),
      ),
    );

    Future<void> expectRefusedBeforeWrites(
      PackLifecycleRequest request,
      String text, {
      PluginLaneDriverRegistry? drivers,
    }) async {
      final before = snapshot();
      await expectLater(service(drivers).execute(request), refusal(text));
      expect(snapshot(), before);
      expect(writes(), isEmpty);
    }

    Future<String> reviewedPlanId(PackLifecycleRequest dryRun) async {
      final result = await service().execute(dryRun);
      return (result.report! as PluginInstallReport).plan.planId;
    }

    group('selection and targets', () {
      test('requires explicit Plugin selectors', () async {
        await expectRefusedBeforeWrites(
          request(only: const []),
          'requires explicit Plugin selectors',
        );
      });

      test('requires one or more explicit targets with no default', () async {
        await expectRefusedBeforeWrites(
          request(targets: const []),
          'one or more explicit --target values from codex, claude, '
          'antigravity',
        );
      });

      test('refuses a target outside the first-release routes', () async {
        await expectRefusedBeforeWrites(
          request(targets: const ['codex', 'pi']),
          'Unsupported Plugin --target pi',
        );
      });

      test('refuses duplicate targets', () async {
        await expectRefusedBeforeWrites(
          request(targets: const ['claude', 'claude']),
          'Duplicate Plugin --target claude',
        );
      });

      test('refuses combining plugin with other types', () async {
        await expectRefusedBeforeWrites(
          request(
            types: const [PackResourceType.plugin, PackResourceType.skill],
          ),
          'cannot be combined with other resource types',
        );
      });

      test('refuses an unknown Plugin selector', () async {
        await expectRefusedBeforeWrites(
          request(only: const ['missing-kit']),
          'missing-kit',
        );
      });

      test('refuses acknowledgements without --client-install', () async {
        await expectRefusedBeforeWrites(
          request(ackClientsStopped: true),
          'requires --client-install',
        );
      });

      test('Plugin operations other than install stay unavailable', () async {
        await expectRefusedBeforeWrites(
          request(operation: PackOperation.update),
          'Portable Plugin update is not yet available',
        );
      });
    });

    group('availability only', () {
      test('publishes every selected lane but never says installed', () async {
        final result = await service().execute(
          request(
            only: const ['review-kit'],
            targets: const ['codex', 'claude'],
          ),
        );

        expect(result.exitCode, 0);
        expect(result.outcome, 'availability-only');
        expect(writes(), [
          'publish codex review-kit',
          'publish claude review-kit',
        ]);
        final text = result.renderText();
        expect(
          text,
          isNot(contains(RegExp('installed', caseSensitive: false))),
        );
        expect(text, contains('availability-only'));
        expect(text, contains('Activation was not performed'));
        final envelope = jsonEncode(result.envelope());
        expect(
          envelope,
          isNot(contains(RegExp('"installed"', caseSensitive: false))),
        );
      });

      test('gives the exact rerun command that activates', () async {
        final drivers = registry();
        final result = await service(drivers).execute(request());
        final command =
            (result.report! as PluginInstallReport).activationCommand!;
        expect(
          command,
          startsWith(
            'agent-resource pack install local/demo --type plugin --only '
            'review-kit --target codex --scope project',
          ),
        );
        expect(command, contains('--client-install --ack-clients-stopped'));
        expect(command, contains('--yes --reviewed-plan plan_v1_'));

        // The rerun command's plan ID is the current activation plan.
        final planId = RegExp(r'plan_v1_[0-9a-f]+').firstMatch(command)![0]!;
        journal.clear();
        final activated = await service(drivers).execute(
          request(
            clientInstall: true,
            ackClientsStopped: true,
            reviewedPlan: planId,
          ),
        );
        expect(activated.outcome, 'activated');
        expect(writes(), contains('activate codex review-kit'));
      });

      test('the rerun command repeats --state-dir with the Pack option '
          'spelling', () async {
        final state = fs.path.join(sandbox.path, 'state');
        final result = await service().execute(request(stateDir: state));
        final command =
            (result.report! as PluginInstallReport).activationCommand!;
        expect(command, contains(' --state-dir $state '));
        expect(command, isNot(contains(' --state ')));
      });

      test('the rerun command of an unconfigured local Pack names its '
          'source path, not the synthetic Pack key', () async {
        final other = fs.directory(fs.path.join(sandbox.path, 'other'))
          ..createSync();
        writePlugin(other, 'review-kit');
        final drivers = registry();
        final result = await service(drivers)
            .execute(request(pack: other.path));
        final command =
            (result.report! as PluginInstallReport).activationCommand!;
        expect(
          command,
          startsWith('agent-resource pack install ${other.path} --type plugin'),
        );
        expect(command, isNot(contains('adhoc-')));

        // The printed Pack positional resolves to the same reviewed plan.
        final planId = RegExp(r'plan_v1_[0-9a-f]+').firstMatch(command)![0]!;
        journal.clear();
        final activated = await service(drivers).execute(
          request(
            pack: other.path,
            clientInstall: true,
            ackClientsStopped: true,
            reviewedPlan: planId,
          ),
        );
        expect(activated.outcome, 'activated');
      });

      test('the rerun command of an authenticated HTTPS archive omits its '
          'credentials', () async {
        final result =
            await PackLifecycleService.withDependencies(
              fileSystem: fs,
              pluginDrivers: registry(),
              acquisition: _LocalAcquisition(source.path, fileSystem: fs),
            ).execute(
              request(
                pack:
                    'https://operator:s3cret@example.com/kit.tar.gz'
                    '?token=t0ken#part',
                dryRun: true,
              ),
            );
        final command =
            (result.report! as PluginInstallReport).activationCommand!;
        // The locator is redacted like the recorded source provenance,
        // without leaving empty query or fragment delimiters behind.
        final redacted = sanitizeLocator(
          'https://operator:s3cret@example.com/kit.tar.gz?token=t0ken#part',
        );
        expect(redacted, 'https://example.com/kit.tar.gz');
        expect(
          command,
          startsWith('agent-resource pack install $redacted --type plugin'),
        );
        expect(command, isNot(contains('?#')));
        expect(command, isNot(contains('s3cret')));
        expect(command, isNot(contains('operator')));
        expect(command, isNot(contains('t0ken')));
      });

      test('the rerun command of a clean HTTPS archive prints the verbatim '
          'locator and applies the reviewed plan', () async {
        const archive = 'https://example.com/kit.tar.gz';
        PackLifecycleService archiving(PluginLaneDriverRegistry drivers) =>
            PackLifecycleService.withDependencies(
              fileSystem: fs,
              pluginDrivers: drivers,
              acquisition: _LocalAcquisition(source.path, fileSystem: fs),
            );
        final drivers = registry();
        final result = await archiving(drivers)
            .execute(request(pack: archive, dryRun: true));
        final command =
            (result.report! as PluginInstallReport).activationCommand!;
        // A locator without credentials, query or fragment round-trips
        // verbatim: no empty delimiters change the Pack key the rerun
        // resolves.
        expect(
          command,
          startsWith('agent-resource pack install $archive --type plugin'),
        );
        expect(command, isNot(contains('?#')));

        // Feeding the printed archive URL and reviewed plan ID back into
        // the install service applies the original reviewed plan.
        final planId = RegExp(r'plan_v1_[0-9a-f]+').firstMatch(command)![0]!;
        journal.clear();
        final activated = await archiving(drivers).execute(
          request(
            pack: archive,
            clientInstall: true,
            ackClientsStopped: true,
            reviewedPlan: planId,
          ),
        );
        expect(activated.outcome, 'activated');
        expect(writes(), contains('activate codex review-kit'));
      });

      test('a lane left available during activation gets the rerun '
          'command', () async {
        final drivers = registry(
          availabilityOnly: const {PortablePluginLane.claude},
        );
        final targets = const ['codex', 'claude'];
        final id =
            (await service(drivers).execute(
                  request(targets: targets, clientInstall: true, dryRun: true),
                )).report!
                as PluginInstallReport;
        final result = await service(drivers).execute(
          request(
            targets: targets,
            clientInstall: true,
            ackClientsStopped: true,
            reviewedPlan: id.plan.planId,
          ),
        );
        expect(result.outcome, 'completed');
        final report = result.report! as PluginInstallReport;
        expect(report.activationCommand, contains('--client-install'));
        final text = result.renderText();
        expect(text, isNot(contains('Activation was not performed')));
        expect(
          text,
          contains(
            'Some lanes are available but not active. Activate with: '
            '${report.activationCommand}',
          ),
        );
      });

      test('a shared publication is disclosed and needs '
          '--ack-shared-activation', () async {
        final shared = registry(
          publicationConsequences: const ['writes .claude/settings.json'],
        );
        final dryRun = await service(shared).execute(request(dryRun: true));
        final plan = (dryRun.report! as PluginInstallReport).plan;
        expect(plan.activate, isFalse);
        expect(plan.hasSharedActivation, isTrue);
        expect(
          dryRun.renderText(),
          contains('codex review-kit: writes .claude/settings.json'),
        );
        expect(pluginReviewAcknowledgement(plan), contains('shared'));
        journal.clear();
        await expectRefusedBeforeWrites(
          request(),
          '--ack-shared-activation',
          drivers: shared,
        );
        final result = await service(shared)
            .execute(request(ackSharedActivation: true));
        expect(result.outcome, 'availability-only');
        expect(writes(), ['publish codex review-kit']);
      });

      test('a shared publication changes the reviewed plan ID', () async {
        final private = await reviewedPlanId(request(dryRun: true));
        final shared = await service(
          registry(publicationConsequences: const ['writes committed state']),
        ).execute(request(dryRun: true));
        expect(
          (shared.report! as PluginInstallReport).plan.planId,
          isNot(private),
        );
      });

      test('refuses unattended publication without --yes', () async {
        await expectRefusedBeforeWrites(request(yes: false), 'requires --yes');
      });
    });

    group('unattended activation approval', () {
      late String planId;

      setUp(() async {
        planId = await reviewedPlanId(
          request(clientInstall: true, dryRun: true),
        );
        journal.clear();
      });

      test('activates with plan ID, --yes, --client-install and '
          '--ack-clients-stopped', () async {
        final result = await service().execute(
          request(
            clientInstall: true,
            ackClientsStopped: true,
            reviewedPlan: planId,
          ),
        );
        expect(result.exitCode, 0);
        expect(result.outcome, 'activated');
        expect(writes(), [
          'publish codex review-kit',
          'activate codex review-kit',
        ]);
        expect(
          (result.report! as PluginInstallReport).activationCommand,
          isNull,
        );
      });

      for (final missing in ['plan', 'yes', 'ack-clients-stopped']) {
        test('refuses before writes without $missing', () async {
          await expectRefusedBeforeWrites(
            request(
              clientInstall: true,
              yes: missing != 'yes',
              ackClientsStopped: missing != 'ack-clients-stopped',
              reviewedPlan: missing == 'plan' ? null : planId,
            ),
            missing == 'plan' ? '--reviewed-plan $planId' : '--$missing',
          );
        });
      }

      test('refuses a stale reviewed plan ID', () async {
        await expectRefusedBeforeWrites(
          request(
            clientInstall: true,
            ackClientsStopped: true,
            reviewedPlan: 'plan_v1_stale',
          ),
          'is not the current plan $planId',
        );
      });

      test('a plan changed after review is stale', () async {
        fs
            .file(
              fs.path.join(
                source.path,
                'review-kit',
                'skills',
                'review',
                'notes.md',
              ),
            )
            .writeAsStringSync('changed');
        await expectRefusedBeforeWrites(
          request(
            clientInstall: true,
            ackClientsStopped: true,
            reviewedPlan: planId,
          ),
          'is not the current plan',
        );
      });

      test('an availability plan ID does not approve activation', () async {
        final availability = await reviewedPlanId(request(dryRun: true));
        expect(availability, isNot(planId));
        journal.clear();
        await expectRefusedBeforeWrites(
          request(
            clientInstall: true,
            ackClientsStopped: true,
            reviewedPlan: availability,
          ),
          'is not the current plan',
        );
      });

      test('shared activation also requires --ack-shared-activation', () async {
        final shared = registry(
          sharedConsequences: const ['writes .codex/config.toml'],
        );
        final dryRun = await service(shared)
            .execute(request(clientInstall: true, dryRun: true));
        final plan = (dryRun.report! as PluginInstallReport).plan;
        expect(plan.hasSharedActivation, isTrue);
        expect(
          dryRun.renderText(),
          contains('codex review-kit: writes .codex/config.toml'),
        );
        journal.clear();
        await expectRefusedBeforeWrites(
          request(
            clientInstall: true,
            ackClientsStopped: true,
            reviewedPlan: plan.planId,
          ),
          '--ack-shared-activation',
          drivers: shared,
        );
        final result = await service(shared).execute(
          request(
            clientInstall: true,
            ackClientsStopped: true,
            ackSharedActivation: true,
            reviewedPlan: plan.planId,
          ),
        );
        expect(result.outcome, 'activated');
      });

      test(
        'an activation refusal fails only that lane before writes',
        () async {
          final drivers = registry(refuseActivation: true);
          final plan = await service(drivers)
              .execute(request(clientInstall: true, dryRun: true));
          final id = (plan.report! as PluginInstallReport).plan.planId;
          final result = await service(drivers).execute(
            request(
              clientInstall: true,
              ackClientsStopped: true,
              reviewedPlan: id,
            ),
          );
          expect(result.exitCode, 1);
          expect(writes(), isEmpty);
          expect(
            result.renderText(),
            contains('client installer is unavailable'),
          );
        },
      );
    });

    group('incompatible lanes', () {
      test('unattended refuses the whole matrix before writes', () async {
        await expectRefusedBeforeWrites(
          request(
            only: const ['review-kit', 'mcp-kit'],
            targets: const ['codex', 'claude'],
          ),
          '--allow-incompatible-targets',
        );
      });

      test(
        '--allow-incompatible-targets skips them and stays nonzero',
        () async {
          final result = await service().execute(
            request(
              only: const ['review-kit', 'mcp-kit'],
              targets: const ['codex', 'claude'],
              allowIncompatibleTargets: true,
            ),
          );
          expect(result.exitCode, 1);
          expect(result.outcome, 'incomplete');
          expect(writes(), [
            // Plugins run in Pack order within each lane.
            'publish codex mcp-kit',
            'publish codex review-kit',
            'publish claude review-kit',
          ]);
          expect(
            result.renderText(),
            contains('claude mcp-kit: skipped-incompatible'),
          );
        },
      );
    });

    group('unregistered routes', () {
      test(
        'a lane with no driver fails before writes as not yet available',
        () async {
          final drivers = registry(lanes: const {PortablePluginLane.codex});
          final result = await service(drivers)
              .execute(request(targets: const ['codex', 'antigravity']));
          expect(result.exitCode, 1);
          expect(writes(), ['publish codex review-kit']);
          final text = result.renderText();
          expect(text, contains('antigravity review-kit: failed'));
          expect(
            text,
            contains('The antigravity Plugin route is not yet available'),
          );
          expect(
            journal.where((event) => event.contains('antigravity')),
            isEmpty,
          );
        },
      );

      test('with no registered driver at all nothing is written', () async {
        final before = snapshot();
        final result = await service(
          PluginLaneDriverRegistry.empty,
        ).execute(request(targets: const ['codex', 'claude', 'antigravity']));
        expect(snapshot(), before);
        expect(result.exitCode, 1);
        expect(
          'route not yet available'
              .split(' ')
              .every(result.renderText().contains),
          isTrue,
        );
      });
    });

    group('dry run', () {
      test('prints the full plan without any write', () async {
        final before = snapshot();
        final result =
            await service(registry(lanes: const {PortablePluginLane.codex}))
                .execute(
                  request(
                    only: const ['review-kit', 'mcp-kit'],
                    targets: const ['codex', 'claude', 'antigravity'],
                    clientInstall: true,
                    dryRun: true,
                    yes: false,
                  ),
                );
        expect(snapshot(), before);
        expect(writes(), isEmpty);
        expect(result.dryRun, isTrue);
        expect(result.outcome, 'preview');
        final text = result.renderText();
        final plan = (result.report! as PluginInstallReport).plan;
        expect(text, contains('review plan ${plan.planId}'));
        expect(text, contains('lane codex:'));
        expect(text, contains('review-kit: compatible'));
        expect(
          text,
          contains(
            'activation: codex publishes and client installs review-kit',
          ),
        );
        expect(text, contains('lane claude:'));
        expect(text, contains('mcp-kit: incompatible'));
        expect(text, contains('incompatible lanes:'));
        expect(
          text,
          contains(
            'refused before writes: The claude Plugin route is not yet available',
          ),
        );
        expect(
          text,
          contains('Apply with activation: agent-resource pack install'),
        );
        final json = result.envelope();
        expect((json['plugins']! as Map)['plan'], isA<Map<String, Object?>>());
      });

      test('the plan ID is stable across identical reviews', () async {
        final first = await reviewedPlanId(request(dryRun: true));
        final second = await reviewedPlanId(request(dryRun: true));
        expect(first, second);
        expect(first, startsWith('plan_v1_'));
      });
    });

    test(
      'the plan ID binds the destination cwd, project root and home',
      () async {
        final candidates = PluginCandidateDiscovery(fileSystem: fs)
            .discover(source.path, const PluginDiscoveryRoot('.'));
        final planner = PluginInstallPlanner(fileSystem: fs);
        Future<String> planId({
          String cwd = '/sandbox/project',
          String? projectRoot = '/sandbox/project',
          String? home = '/sandbox/home',
        }) async => (await planner.plan(
          PluginInstallPlanRequest(
            pack: 'local/demo',
            source: const {'kind': 'local'},
            plugins: candidates,
            lanes: const [PortablePluginLane.codex],
            scope: LifecycleScope.project,
            activate: false,
            cwd: cwd,
            projectRoot: projectRoot,
            home: home,
          ),
        )).planId;

        final reviewed = await planId();
        expect(await planId(), reviewed);
        expect(await planId(cwd: '/sandbox/other'), isNot(reviewed));
        expect(await planId(projectRoot: '/sandbox/other'), isNot(reviewed));
        expect(await planId(home: '/sandbox/other-home'), isNot(reviewed));
      },
    );

    group('rerun command quoting', () {
      test('POSIX shells get single quotes with escaped apostrophes', () {
        expect(pluginShellQuote('/srv/demo', windows: false), '/srv/demo');
        expect(
          pluginShellQuote("/srv/it's here", windows: false),
          r"'/srv/it'\''s here'",
        );
      });

      test('PowerShell gets single quotes with doubled apostrophes', () {
        expect(
          pluginShellQuote(r'C:\Users\demo\project', windows: true),
          r'C:\Users\demo\project',
        );
        expect(
          pluginShellQuote(r"C:\Users\it's me\project", windows: true),
          r"'C:\Users\it''s me\project'",
        );
        // PowerShell treats a leading @ and a comma as operators.
        expect(pluginShellQuote('@scope/pack', windows: true), "'@scope/pack'");
        expect(pluginShellQuote('a,b', windows: true), "'a,b'");
      });
    });

    group('interactive review', () {
      test('shows matrix, incompatible lanes and shared consequences and '
          'asks for acknowledgement', () async {
        final shared = registry(
          sharedConsequences: const ['writes .claude/settings.json'],
        );
        PluginInstallPlan? reviewed;
        final result = await service(shared).execute(
          request(
            only: const ['review-kit', 'mcp-kit'],
            targets: const ['codex', 'claude'],
            clientInstall: true,
            yes: false,
            interactive: true,
            pluginReview: (plan) async {
              reviewed = plan;
              return true;
            },
          ),
        );
        final plan = reviewed!;
        final text = plan.renderText().join('\n');
        expect(text, contains('lane codex:'));
        expect(text, contains('incompatible lanes:'));
        expect(text, contains('shared activation'));
        expect(text, contains('writes .claude/settings.json'));
        final question = pluginReviewAcknowledgement(plan);
        expect(question, contains('skip 1 incompatible'));
        expect(question, contains('clients are stopped'));
        expect(question, contains('shared activation'));
        expect(result.exitCode, 1);
        expect(writes(), contains('activate codex review-kit'));
      });

      test('an interactive install without a review surface refuses '
          'before writes', () async {
        await expectRefusedBeforeWrites(
          request(clientInstall: true, yes: false, interactive: true),
          'requires the command-line review',
        );
      }, timeout: const Timeout(Duration(seconds: 10)));

      test('a declined review writes nothing', () async {
        await expectRefusedBeforeWrites(
          request(
            clientInstall: true,
            yes: false,
            interactive: true,
            pluginReview: (plan) async => false,
          ),
          'cancelled; nothing was written',
        );
      });

      test('a stale reviewed plan ID is refused before review', () async {
        var asked = false;
        await expectRefusedBeforeWrites(
          request(
            yes: false,
            interactive: true,
            reviewedPlan: 'plan_v1_old',
            pluginReview: (plan) async => asked = true,
          ),
          'is not the current plan',
        );
        expect(asked, isFalse);
      });
    });

    test('a release-track acquisition honours --release, --bump and '
        '--include-prerelease', () async {
      fs
          .file(fs.path.join(project.path, 'agent-resources.toml'))
          .writeAsStringSync('''
schema_version = 1
[packs."owner/demo".source]
kind = "github"
repository = "owner/demo"
[packs."owner/demo".update]
track = { kind = "release", artifact = "archive" }
''');
      final releases = _RecordingReleases();
      final result =
          await PackLifecycleService.withDependencies(
            fileSystem: fs,
            pluginDrivers: registry(),
            acquisition: _LocalAcquisition(source.path, fileSystem: fs),
            releaseResolver: releases,
          ).execute(
            request(
              pack: 'owner/demo',
              dryRun: true,
              release: 'v1.2.0',
              bump: 'minor',
              includePrerelease: true,
            ),
          );

      expect(result.exitCode, 0);
      expect(releases.exactTags, ['v1.2.0']);
      expect(releases.policies.single.bump, ReleaseBump.minor);
      expect(releases.policies.single.includePrerelease, isTrue);
      expect(writes(), isEmpty);
    });

    test('the rerun command keeps the release selection', () async {
      fs
          .file(fs.path.join(project.path, 'agent-resources.toml'))
          .writeAsStringSync('''
schema_version = 1
[packs."owner/demo".source]
kind = "github"
repository = "owner/demo"
[packs."owner/demo".update]
track = { kind = "release", artifact = "archive" }
''');
      final result =
          await PackLifecycleService.withDependencies(
            fileSystem: fs,
            pluginDrivers: registry(),
            acquisition: _LocalAcquisition(source.path, fileSystem: fs),
            releaseResolver: _RecordingReleases(),
          ).execute(
            request(
              pack: 'owner/demo',
              release: 'v1.2.0',
              bump: 'minor',
              includePrerelease: true,
            ),
          );
      expect(result.outcome, 'availability-only');
      expect(
        (result.report! as PluginInstallReport).activationCommand,
        contains('--release v1.2.0 --bump minor --include-prerelease'),
      );
    });

    group('an acquisition that omitted source links', () {
      PackLifecycleService omitting(List<String> omitted, {String? subpath}) =>
          PackLifecycleService.withDependencies(
            fileSystem: fs,
            pluginDrivers: registry(),
            acquisition: _LocalAcquisition(
              source.path,
              fileSystem: fs,
              omittedLinkPaths: omitted,
              subpath: subpath,
            ),
          );

      test('refuses before writes to install a Plugin that lost a '
          'member', () async {
        final before = snapshot();
        await expectLater(
          omitting(const ['review-kit/skills/shared']).execute(request()),
          refusal('review-kit'),
        );
        expect(snapshot(), before);
        expect(writes(), isEmpty);
      });

      test('previews the incomplete Plugin as invalid', () async {
        final report = await omitting(const ['review-kit/skills/shared'])
            .discover(
              PackDiscoveryRequest(
                pack: 'local/demo',
                types: const [PackResourceType.plugin],
                processWorkingDirectory: sandbox.path,
                environment: {'HOME': home.path},
                scope: LifecycleScope.project,
                cwd: project.path,
                projectRoot: project.path,
                home: home.path,
              ),
            );
        final plugins = {
          for (final candidate in report.candidates)
            candidate.plugin!.root: candidate.plugin!,
        };
        expect(plugins['review-kit']!.valid, isFalse);
        expect(
          plugins['review-kit']!.report.diagnostics.map((d) => d.code),
          contains('PLUGIN_LINK_OMITTED'),
        );
        expect(plugins['mcp-kit']!.valid, isTrue);
      });

      test('maps omitted links below a subpath to the Pack root', () async {
        await expectLater(
          omitting(const [
            'packs/demo/review-kit/skills/shared',
          ], subpath: 'packs/demo').execute(request()),
          refusal('review-kit'),
        );
        expect(writes(), isEmpty);
      });

      test('an omitted link matches the Plugin root without regard to '
          'case', () async {
        final before = snapshot();
        await expectLater(
          omitting(const ['Review-Kit/skills/shared']).execute(request()),
          refusal('review-kit'),
        );
        expect(snapshot(), before);
        expect(writes(), isEmpty);
      });

      test(
        'maps omitted links below a subpath without regard to case',
        () async {
          await expectLater(
            omitting(const [
              'Packs/Demo/review-kit/skills/shared',
            ], subpath: 'packs/demo').execute(request()),
            refusal('review-kit'),
          );
          expect(writes(), isEmpty);
        },
      );

      test('a link omitted outside the selected Plugin does not affect '
          'it', () async {
        final result = await omitting(const [
          'mcp-kit/skills/shared',
          'docs/alias',
        ]).execute(request());
        expect(result.outcome, 'availability-only');
        expect(writes(), ['publish codex review-kit']);
      });
    });

    test('a lane write failure leaves other lanes independent', () async {
      final drivers = registry(failRun: const {PortablePluginLane.codex});
      final result = await service(drivers)
          .execute(request(targets: const ['codex', 'claude']));
      expect(result.exitCode, 1);
      expect(writes(), [
        'publish codex review-kit',
        'publish claude review-kit',
      ]);
      final text = result.renderText();
      expect(
        text,
        contains('codex review-kit: failed incomplete-step=publish'),
      );
      expect(text, contains('claude review-kit: availability-only'));
      expect(text, contains('nothing was rolled back'));
    });
  });
}

void writePlugin(fslib.Directory source, String name, {bool mcp = false}) {
  final fs = source.fileSystem;
  final root = fs.path.join(source.path, name);
  fs.file(fs.path.join(root, 'plugin.json'))
    ..createSync(recursive: true)
    ..writeAsStringSync(
      jsonEncode(<String, Object?>{
        r'$schema': portablePluginManifestSchema,
        'name': name,
      }),
    );
  final skill = name.split('-').first;
  fs.file(fs.path.join(root, 'skills', skill, 'SKILL.md'))
    ..createSync(recursive: true)
    ..writeAsStringSync(
      '---\nname: $skill\ndescription: A skill.\n---\n# $skill\n',
    );
  if (mcp) {
    fs
        .file(fs.path.join(root, 'mcp.json'))
        .writeAsStringSync(
          jsonEncode({
            r'$schema': portablePluginMcpSchema,
            'mcpServers': {
              'search': {'type': 'stdio', 'command': 'search-server'},
            },
          }),
        );
  }
}

/// Acquires a fixed local directory as the Pack source.
final class _LocalAcquisition implements AcquisitionService {
  _LocalAcquisition(
    this.path, {
    required this.fileSystem,
    this.omittedLinkPaths = const [],
    this.subpath,
  });

  final String path;
  final fslib.FileSystem fileSystem;
  final List<String> omittedLinkPaths;
  final String? subpath;

  @override
  Future<AcquisitionWorkspace> acquire(AcquisitionRequest request) async =>
      AcquisitionWorkspace(
        selectedRoot: path,
        selectedFile: null,
        fileSystem: fileSystem,
        omittedLinkPaths: omittedLinkPaths,
        provenance: AcquisitionProvenance(
          kind: AcquisitionLocatorKind.local,
          requestedLocator: request.locator,
          resolvedLocator: path,
          subpath: subpath ?? request.subpath,
          temporary: false,
          directFile: false,
          durableLocalDirectory: true,
          requestedRef: request.ref,
          resolvedCommit: '0123456789012345678901234567890123456789',
        ),
      );
}

/// Records the release options it was asked to resolve.
final class _RecordingReleases implements GithubReleaseResolver {
  final List<String?> exactTags = [];
  final List<ReleasePolicy> policies = [];

  static const _repository = GithubRepositoryIdentity(
    host: 'github.com',
    repository: 'owner/demo',
    id: 42,
  );

  @override
  Future<GithubReleaseInventory> inspect({
    required GitHubPackSource source,
  }) async =>
      GithubReleaseInventory(repository: _repository, releases: const []);

  @override
  Future<GithubReleaseResolution> resolve({
    required GitHubPackSource source,
    required ReleaseTrack track,
    required ReleasePolicy policy,
    ReleaseCandidate? current,
    String? exactTag,
  }) async {
    exactTags.add(exactTag);
    policies.add(policy);
    final selected = policy.select(
      candidates: const [ReleaseCandidate(literalTag: 'v1.2.0', id: '100')],
      current: current,
      exactTag: exactTag,
    );
    return GithubReleaseResolution(
      release: GithubReleaseEvidence(
        repository: _repository,
        id: int.parse(selected.id!),
        literalTag: selected.literalTag,
        isDraft: false,
        isPrerelease: false,
        commit: '0123456789012345678901234567890123456789',
      ),
      acquisition: GithubArchiveAcquisition(
        repositoryUri: Uri.parse('https://github.com/owner/demo'),
        gitRef: selected.literalTag,
        commit: '0123456789012345678901234567890123456789',
      ),
    );
  }
}
