import 'package:agent_resource/src/harness/harness_catalog.dart';
import 'package:agent_resource/src/pack/pack_configuration.dart';
import 'package:agent_resource/src/pack/pack_models.dart';
import 'package:agent_resource/src/pack/pack_operation_support.dart';
import 'package:agent_resource/src/pack/pack_requests.dart';
import 'package:agent_resource/src/pack/pack_state.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  late fslib.FileSystem fs;
  late LifecycleStateService state;
  late PackOperationSupport support;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/sandbox/project').createSync(recursive: true);
    fs.directory('/sandbox/home').createSync(recursive: true);
    state = LifecycleStateService(io: LifecycleIO(fs: fs));
    support = PackOperationSupport(
      fileSystem: fs,
      lifecycleState: state,
      stateSerializer: PackStateSerializer(
        fileSystem: fs,
        observeBaseline: state.observeBaseline,
      ),
      prompts: const PackPrompts(),
    );
  });

  PackLifecycleRequest request({
    PackOperation operation = PackOperation.validate,
    PackResourceType type = PackResourceType.skill,
    String? target,
    List<String> only = const <String>[],
    bool dryRun = false,
    bool yes = false,
    bool interactive = false,
  }) => PackLifecycleRequest(
    operation: operation,
    resourceType: type,
    processWorkingDirectory: '/sandbox',
    target: target,
    only: only,
    dryRun: dryRun,
    yes: yes,
    interactive: interactive,
  );

  PackDefinition pack({List<String> targets = const <String>[]}) =>
      PackDefinition(
        key: 'local/demo',
        source: const LocalPackSource(path: '/sandbox/source'),
        install: PackInstall(targets: targets),
        update: const PackUpdate(track: LocalTrack()),
        resources: PackResources.empty,
        discovery: const PackDiscovery(
          skillsDirectory: '.',
          agentsDirectory: 'agents',
          promptsDirectory: 'prompts',
        ),
      );

  PackConfiguration configuration({List<String> targets = const <String>[]}) {
    fs.file('/config/config.toml').createSync(recursive: true);
    final cli = targets.isEmpty
        ? ''
        : 'targets = [${targets.map((t) => '"$t"').join(', ')}]\n';
    // ignore: lines_longer_than_80_chars
    return PackConfiguration.parse(
      'schema_version = 1\n[cli.install]\nskill_method = "copy"\n$cli',
      configPath: '/config/config.toml',
    );
  }

  group('PackOperationSupport.recordTypeOf', () {
    test('prompt resources keep skill ownership records', () {
      expect(
        PackOperationSupport.recordTypeOf(PackResourceType.prompt),
        PackResourceType.skill,
      );
      expect(
        PackOperationSupport.recordTypeOf(PackResourceType.skill),
        PackResourceType.skill,
      );
      expect(
        PackOperationSupport.recordTypeOf(PackResourceType.agent),
        PackResourceType.agent,
      );
    });
  });

  group('PackOperationSupport.targetAgentProfile', () {
    test('maps harness names to native agent profiles', () {
      expect(
        PackOperationSupport.targetAgentProfile('claude'),
        NativeAgentProfile.claude,
      );
      expect(
        PackOperationSupport.targetAgentProfile('codex'),
        NativeAgentProfile.codex,
      );
      expect(
        PackOperationSupport.targetAgentProfile('pi'),
        NativeAgentProfile.piCommon,
      );
      expect(
        PackOperationSupport.targetAgentProfile('antigravity'),
        NativeAgentProfile.antigravity,
      );
    });

    test('returns null for absent or non-agent targets', () {
      expect(PackOperationSupport.targetAgentProfile(null), isNull);
      expect(PackOperationSupport.targetAgentProfile('shared'), isNull);
      expect(PackOperationSupport.targetAgentProfile('unknown'), isNull);
    });
  });

  group('PackOperationSupport.recordMethod and methodName', () {
    test('maps artifact kinds to recorded method names', () {
      expect(
        PackOperationSupport.recordMethod(ArtifactKind.skillCanonical),
        'canonical',
      );
      expect(
        PackOperationSupport.recordMethod(ArtifactKind.skillLink),
        'source-link',
      );
      expect(PackOperationSupport.recordMethod(ArtifactKind.skillCopy), 'copy');
      expect(PackOperationSupport.recordMethod(ArtifactKind.agentFile), 'copy');
    });

    test('maps wire method names back to record spellings', () {
      expect(PackOperationSupport.methodName('source-link'), 'sourceLink');
      expect(PackOperationSupport.methodName('copy'), 'copy');
      expect(PackOperationSupport.methodName('canonical'), 'canonical');
    });
  });

  group('PackOperationSupport prompt delegation', () {
    test('returns safe defaults without injected prompts', () async {
      expect(await support.promptYesNo('label'), isFalse);
      expect(await support.promptMultiChoice('label', ['a']), isNull);
      expect(await support.promptChoice('label', ['a']), isNull);
    });

    test(
      'forwards labels, choices, and defaults to injected prompts',
      () async {
        final seen = <String>[];
        final prompting = PackOperationSupport(
          fileSystem: fs,
          lifecycleState: state,
          stateSerializer: PackStateSerializer(
            fileSystem: fs,
            observeBaseline: state.observeBaseline,
          ),
          prompts: PackPrompts(
            confirmation: (label) async {
              seen.add('yes:$label');
              return true;
            },
            multiChoice: (label, choices, [defaults]) async {
              seen.add(
                'multi:$label:${choices.join(',')}:${defaults?.join(',')}',
              );
              return const [1];
            },
            choice: (label, choices) async {
              seen.add('choice:$label:${choices.join(',')}');
              return choices.first;
            },
          ),
        );
        expect(await prompting.promptYesNo('apply?'), isTrue);
        expect(
          await prompting.promptMultiChoice(
            'pick',
            ['a', 'b'],
            defaults: const [0],
          ),
          [1],
        );
        expect(await prompting.promptChoice('pick one', ['x', 'y']), 'x');
        expect(seen, ['yes:apply?', 'multi:pick:a,b:0', 'choice:pick one:x,y']);
      },
    );
  });

  group('PackOperationSupport target resolution', () {
    test('request target wins over pack and configuration targets', () {
      final resolved = support.requestedTargets(
        request(target: 'codex'),
        pack(targets: const ['claude']),
        configuration(targets: const ['pi']),
      );
      expect(resolved, ['codex']);
    });

    test('pack targets win over configuration targets', () {
      final resolved = support.requestedTargets(
        request(),
        pack(targets: const ['claude', 'codex']),
        configuration(targets: const ['pi']),
      );
      expect(resolved, ['claude', 'codex']);
    });

    test('configuration targets apply when nothing else names one', () {
      final resolved = support.requestedTargets(
        request(),
        pack(),
        configuration(targets: const ['shared']),
      );
      expect(resolved, ['shared']);
    });

    test('deduplicates resolved targets', () {
      final resolved = support.requestedTargets(
        request(target: 'codex'),
        pack(targets: const ['codex', 'claude']),
        configuration(),
      );
      expect(resolved, ['codex']);
    });

    test('validation targets reject unknown harness names', () {
      expect(
        () => support.validationTargets(
          request(target: 'not-a-harness'),
          pack(),
          configuration(),
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('skill target choices always include shared', () {
      expect(support.skillTargetChoices(), contains('shared'));
      expect(support.skillHarnessTargetChoices(), isNot(contains('shared')));
      expect(
        support.skillHarnessTargetChoices(),
        everyElement(
          isIn(
            HarnessCatalog.instance.skillInstallationTargets.map(
              (id) => id.wireName,
            ),
          ),
        ),
      );
    });
  });

  group('PackOperationSupport context and JSON helpers', () {
    test('contextJson carries scope, root, target, and config path', () {
      final context = support.resolveContext(
        processWorkingDirectory: '/sandbox',
        environment: const {},
        scope: LifecycleScope.project,
        cwd: '/sandbox/project',
        projectRoot: '/sandbox/project',
      );
      final json = support.contextJson(
        request(target: 'codex'),
        context,
        configuration(),
      );
      expect(json['scope'], 'project');
      expect(json['projectRoot'], '/sandbox/project');
      expect(json['target'], 'codex');
      expect(json['configPath'], '/config/config.toml');
    });

    test('trackJson renders every track kind', () {
      expect(support.trackJson(const LocalTrack()), {'kind': 'local'});
      expect(support.trackJson(const DownloadTrack()), {'kind': 'download'});
      expect(support.trackJson(const BranchTrack('main')), {
        'kind': 'branch',
        'name': 'main',
      });
      expect(support.trackJson(const TagTrack('v1')), {
        'kind': 'tag',
        'name': 'v1',
      });
      expect(support.trackJson(const CommitTrack('abc123')), {
        'kind': 'commit',
        'commit': 'abc123',
      });
    });
  });

  group('PackOperationSupport record queries', () {
    test('targetedRecords returns all records without a target', () {
      final records = support.targetedRecords(request(), const []);
      expect(records, isEmpty);
    });

    test('packRecords reads live records through lifecycle state', () {
      final context = support.resolveContext(
        processWorkingDirectory: '/sandbox',
        environment: const {},
      );
      expect(
        support.packRecords(context, 'local/demo', PackResourceType.skill),
        isEmpty,
      );
    });
  });

  group('PackOperationSupport.confirmPlan', () {
    test('returns early for non-interactive requests', () async {
      await support.confirmPlan(
        request(),
        PackPlan.create(
          operation: 'skills.validate',
          context: const <String, Object?>{},
          source: const <String, Object?>{},
          resources: const [],
        ),
      );
    });
  });
}
