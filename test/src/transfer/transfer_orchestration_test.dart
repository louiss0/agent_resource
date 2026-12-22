import 'dart:convert';

import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/transfer/transfer_discovery.dart';
import 'package:agent_resource/src/transfer/transfer_fingerprint.dart';
import 'package:agent_resource/src/transfer/transfer_occurrence.dart';
import 'package:agent_resource/src/transfer/transfer_orchestration_service.dart';
import 'package:agent_resource/src/transfer/transfer_profile.dart';
import 'package:file/file.dart' as fslib;
import 'package:mamba/mamba.dart';
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  late fslib.FileSystem fs;
  late fslib.Directory project;
  late fslib.Directory home;
  late LifecycleOptions options;

  const versions = <String, String>{
    'claude': '2.0.0',
    'codex': '1.0.0',
    'pi': '1.0.0',
  };

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    final sandbox = fs.directory('/sandbox')..createSync();
    project = fs.directory('${sandbox.path}/project')..createSync();
    home = fs.directory('${sandbox.path}/home')..createSync();
    fs.directory('${project.path}/.git').createSync();
    fs.directory('/sandbox/state').createSync();
    options = LifecycleOptions(
      processWorkingDirectory: project.path,
      scope: LifecycleScope.project,
      cwd: project.path,
      projectRoot: project.path,
      home: home.path,
      stateDir: '/sandbox/state',
    );
  });

  TransferOrchestrationService service() => TransferOrchestrationService(
    state: LifecycleStateService(io: LifecycleIO(fs: fs)),
    options: options,
    fs: fs,
    fingerprint: TransferFingerprint(fs: fs),
  );

  void skill(String root, String name, {String fields = ''}) {
    final dir = fs.directory('$root/$name')..createSync(recursive: true);
    fs
        .file('${dir.path}/SKILL.md')
        .writeAsStringSync(
          '---\nname: $name\ndescription: Test skill.$fields\n---\nBody.\n',
        );
  }

  Future<TransferOccurrenceView> occurrence(
    String harness,
    String name, {
    TransferResourceKind kind = TransferResourceKind.skill,
  }) async {
    final inventory = await service().discovery.discover(
      TransferDiscoveryInput(options: options, harnessVersions: versions),
    );
    for (final view in inventory.occurrences) {
      if (view.harness.wireName == harness &&
          view.name == name &&
          view.kind == kind) {
        return view;
      }
    }
    fail('no occurrence for $harness/$name/$kind');
  }

  test(
    'moves a project Skill to the user scope and retires the source',
    () async {
      skill('${project.path}/.claude/skills', 'move-me');
      final view = await occurrence('claude', 'move-me');

      final result = await service().commitRequests(<TransferMoveRequest>[
        TransferMoveRequest(
          occurrenceId: view.occurrenceId,
          destinationNamespace: 'user/claude/skill',
        ),
      ], harnessVersions: versions);

      expect(result.committed, isTrue, reason: result.plan.toJson().toString());
      expect(result.plan.ready, isTrue);
      final target = '${home.path}/.claude/skills/move-me';
      expect(
        fs.file('$target/SKILL.md').readAsStringSync(),
        contains('name: move-me'),
      );
      expect(fs.typeSync(view.path), fslib.FileSystemEntityType.notFound);
    },
  );

  test('converts a Skill to a same-harness Prompt in place', () async {
    skill('${project.path}/.claude/skills', 'become-prompt');
    final view = await occurrence('claude', 'become-prompt');

    final result = await service().commitRequests(<TransferMoveRequest>[
      TransferMoveRequest(
        occurrenceId: view.occurrenceId,
        destinationNamespace: 'project/claude/prompt',
      ),
    ], harnessVersions: versions);

    expect(result.committed, isTrue, reason: result.plan.toJson().toString());
    final skillMd = fs.file('${view.path}/SKILL.md').readAsStringSync();
    expect(skillMd, contains('disable-model-invocation: true'));
    // The account discloses the altered invocation control.
    final account = result.plan.destinations.single.conversions.single;
    expect(
      account.entries.any((entry) => entry.field == 'disable-model-invocation'),
      isTrue,
    );
  });

  test('blocks a conversion with an unrepresentable safety field', () async {
    skill(
      '${project.path}/.claude/skills',
      'risky',
      fields: '\nallowed-tools: Bash',
    );
    final view = await occurrence('claude', 'risky');

    final result = await service().commitRequests(<TransferMoveRequest>[
      TransferMoveRequest(
        occurrenceId: view.occurrenceId,
        destinationNamespace: 'project/pi/prompt',
      ),
    ], harnessVersions: versions);

    expect(result.committed, isFalse);
    expect(result.plan.ready, isFalse);
    final codes = result.plan.blocks.map((block) => block.code);
    expect(codes, contains('UNREPRESENTABLE_FIELD'));
    // The source is untouched.
    expect(fs.typeSync(view.path), fslib.FileSystemEntityType.directory);
  });

  test('allows one occurrence to fan out to two destinations', () async {
    skill('${project.path}/.claude/skills', 'fan-out');
    final view = await occurrence('claude', 'fan-out');

    final result = await service().plan(<TransferMoveRequest>[
      TransferMoveRequest(
        occurrenceId: view.occurrenceId,
        destinationNamespace: 'user/claude/skill',
      ),
      TransferMoveRequest(
        occurrenceId: view.occurrenceId,
        destinationNamespace: 'user/codex/skill',
      ),
    ], harnessVersions: versions);

    expect(result.ready, isTrue, reason: result.toJson().toString());
    expect(result.destinations, hasLength(2));
    expect(
      result.destinations.map((destination) => destination.namespace.id),
      containsAll(<String>['user/claude/skill', 'user/codex/skill']),
    );
  });

  test('refuses a destination that already exists', () async {
    skill('${project.path}/.claude/skills', 'first');
    skill('${home.path}/.claude/skills', 'taken');
    final view = await occurrence('claude', 'first');
    // Rename the source so the destination name collides: move 'first'
    // into user scope under the name of an existing user skill is not
    // possible through namespaces; instead occupy the target directly.
    fs
        .directory('${home.path}/.claude/skills/first')
        .createSync(recursive: true);

    final result = await service().commitRequests(<TransferMoveRequest>[
      TransferMoveRequest(
        occurrenceId: view.occurrenceId,
        destinationNamespace: 'user/claude/skill',
      ),
    ], harnessVersions: versions);

    expect(result.committed, isFalse);
    expect(
      result.plan.blocks.map((block) => block.code),
      contains('TARGET_OCCUPIED'),
    );
  });

  test(
    'refuses a commit when a protected source changes after planning',
    () async {
      skill('${project.path}/.claude/skills', 'drift');
      final view = await occurrence('claude', 'drift');
      final transfer = service();
      final plan = await transfer.plan(<TransferMoveRequest>[
        TransferMoveRequest(
          occurrenceId: view.occurrenceId,
          destinationNamespace: 'user/claude/skill',
        ),
      ], harnessVersions: versions);
      fs
          .file('${view.path}/SKILL.md')
          .writeAsStringSync(
            '---\nname: drift\ndescription: Changed.\n---\nChanged.\n',
          );

      await expectLater(
        transfer.commit(plan, harnessVersions: versions),
        throwsA(isA<MambaException>()),
      );
      expect(fs.typeSync(view.path), fslib.FileSystemEntityType.directory);
    },
  );

  test('recovers a published target from durable transfer evidence', () async {
    final target = '${home.path}/.claude/skills/recovery';
    fs.directory(target).createSync(recursive: true);
    fs.file('$target/SKILL.md').writeAsStringSync('recovery');
    final observation = TransferFingerprint(fs: fs).observe(target);
    final transaction = TransferTransaction(
      transactionId: 'trx_${'a' * 24}',
      planId: 'plan-recovery',
      phase: 'recovery-required',
      groups: const <Map<String, Object?>>[],
      destinations: <Map<String, Object?>>[
        <String, Object?>{
          'namespace': 'user/claude/skill',
          'targetPath': target,
        },
      ],
      createdAt: '2026-01-01T00:00:00Z',
      stagingRoot: '${project.path}/.agent-resource/stale-stage',
      publishedPaths: <String>[target],
      stagedDestinations: <String, TransferSourceObservation>{
        target: observation,
      },
    );
    final evidence = fs.directory('${project.path}/.agent-resource/transfers')
      ..createSync(recursive: true);
    fs
        .file('${evidence.path}/${transaction.transactionId}.json')
        .writeAsStringSync(jsonEncode(transaction.toJson()));

    final recovered = await service().recover(
      transaction.transactionId,
      action: TransferRecoveryAction.rollback,
    );

    expect(recovered.phase, 'rolled-back');
    expect(fs.typeSync(target), fslib.FileSystemEntityType.notFound);
  });
}
