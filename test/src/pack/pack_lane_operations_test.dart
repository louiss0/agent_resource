import 'dart:io';

import 'package:agent_resource/src/configuration/effective_configuration.dart';
import 'package:agent_resource/src/installation/installation_plan.dart';
import 'package:agent_resource/src/pack/github_release_resolver.dart';
import 'package:agent_resource/src/pack/pack_acquisition.dart';
import 'package:agent_resource/src/pack/pack_candidate_assembly.dart';
import 'package:agent_resource/src/pack/pack_configuration.dart';
import 'package:agent_resource/src/pack/pack_install_pipeline.dart';
import 'package:agent_resource/src/pack/pack_lane_operations.dart';
import 'package:agent_resource/src/pack/pack_models.dart';
import 'package:agent_resource/src/pack/pack_operation_support.dart';
import 'package:agent_resource/src/pack/pack_requests.dart';
import 'package:agent_resource/src/pack/pack_selection.dart';
import 'package:agent_resource/src/pack/pack_state.dart';
import 'package:agent_resource/src/pack/pack_validation.dart';
import 'package:agent_resource/src/pack/skill_admission.dart';
import 'package:agent_resource/src/services/acquisition_service.dart';
import 'package:agent_resource/src/services/agent_lifecycle_service.dart';
import 'package:agent_resource/src/services/configuration_workflow_service.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/services/pack_discovery_service.dart';
import 'package:agent_resource/src/services/pack_installation_unit_factory.dart';
import 'package:agent_resource/src/services/pack_prompt_service.dart';
import 'package:agent_resource/src/services/skill_lifecycle_service.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  late fslib.FileSystem fs;
  late LifecycleStateService state;
  late PackOperationSupport support;
  late PackCandidateAssembly assembly;
  late PackAcquisitionCoordinator acquisition;
  late PackLaneOperations lanes;
  late PackInstallPipeline pipeline;
  late String sandbox;
  late String project;
  late String home;

  Future<ConfigurationWorkflowResult> effectiveInstall(
    PackLifecycleRequest request,
    LifecycleContext context,
    PackConfiguration configuration,
    PackDefinition pack,
  ) =>
      ConfigurationWorkflowService(
        fileSystem: fs,
        environment: request.environment,
        operatingSystem: Platform.operatingSystem,
      ).execute(
        ConfigurationWorkflowRequest(
          operation: ConfigurationWorkflowOperation.effective,
          scope: context.scope == LifecycleScope.project
              ? PackConfigurationScope.project
              : PackConfigurationScope.user,
          cwd: context.cwd,
          projectRoot: context.projectRoot,
          home: context.home,
          configPath: request.configPath,
          packKey: configuration.findPack(pack.key) == null ? null : pack.key,
          explicitTargets: [if (request.target != null) request.target!],
          explicitMethod: request.operation == PackOperation.install
              ? request.method
              : null,
        ),
      );

  Future<List<String>> resolveTargets(
    PackLifecycleRequest request,
    PackDefinition pack,
    PackConfiguration configuration,
    PackCandidate candidate,
    InstallationRecord? record,
    List<String> targets,
    Set<InstallationTarget> detectedTargets,
  ) async {
    if (candidate.type == PackResourceType.agent) {
      return [agentHarnessForProfile(candidate.profile!).name];
    }
    if (record != null && targets.isEmpty) return record.validatedProfiles;
    if (targets.isNotEmpty) return targets;
    if (detectedTargets.length == 1) {
      return [detectedTargets.single.name];
    }
    return [for (final target in detectedTargets) target.name];
  }

  Future<SkillInstallMethod?> resolveMethod(
    PackLifecycleRequest request,
    PackDefinition pack,
    PackConfiguration configuration,
    PackCandidate candidate,
    InstallationRecord? record,
    ConfigurationWorkflowResult effective,
  ) async {
    if (candidate.type == PackResourceType.agent) return null;
    if (request.method != null) {
      return SkillInstallMethod.values.firstWhere(
        (method) => method.name == request.method,
      );
    }
    return record == null ? null : SkillInstallMethod.copy;
  }

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    sandbox = '/sandbox';
    project = '$sandbox/project';
    home = '$sandbox/home';
    fs.directory(project).createSync(recursive: true);
    fs.directory(home).createSync(recursive: true);
    final sourcePath = '$sandbox/source';
    fs.directory(sourcePath).createSync(recursive: true);
    fs.file('$sourcePath/agent-resources.toml').writeAsStringSync('''
schema_version = 1
[[catalog.skills]]
path = "skills/reviewer"
''');
    fs.directory('$sourcePath/skills/reviewer').createSync(recursive: true);
    fs.file('$sourcePath/skills/reviewer/SKILL.md').writeAsStringSync('''---
name: reviewer
description: Reviews code.
---
# Reviewer
''');
    fs.file('$project/agent-resources.toml').writeAsStringSync('''
schema_version = 1
[cli.install]
targets = ["codex"]
skill_method = "copy"
[packs."local/demo".source]
kind = "local"
path = "../source"
[packs."local/demo".update]
track = { kind = "local" }
''');

    state = LifecycleStateService(io: LifecycleIO(fs: fs));
    final admission = SkillAdmission(fileSystem: fs);
    final acquirer = AcquisitionService(fileSystem: fs);
    final skills = SkillLifecycleService(
      state: state,
      fileSystem: fs,
      acquisition: acquirer,
    );
    final agents = AgentLifecycleService(state: state, fileSystem: fs);
    final unitFactory = PackInstallationUnitFactory(
      fileSystem: fs,
      skills: skills,
      agents: agents,
      operatingSystem: Platform.operatingSystem,
    );
    final catalogReader = PackCatalogReader(fileSystem: fs);
    final promptService = PackPromptService(fileSystem: fs);
    support = PackOperationSupport(
      fileSystem: fs,
      lifecycleState: state,
      stateSerializer: PackStateSerializer(
        fileSystem: fs,
        observeBaseline: state.observeBaseline,
      ),
      prompts: const PackPrompts(),
    );
    assembly = PackCandidateAssembly(
      fileSystem: fs,
      lifecycleState: state,
      catalogReader: catalogReader,
      validationInspector: PackValidationInspector(
        fileSystem: fs,
        admission: admission,
      ),
      discovery: PackDiscoveryService(fileSystem: fs, prompts: promptService),
      admission: admission,
      agents: agents,
      support: support,
    );
    acquisition = PackAcquisitionCoordinator(
      fileSystem: fs,
      acquirer: acquirer,
      releases: const GithubReleaseResolver(),
      confirm: support.promptYesNo,
      choose: support.promptChoice,
    );
    lanes = PackLaneOperations(
      fileSystem: fs,
      lifecycleState: state,
      unitFactory: unitFactory,
      acquisition: acquisition,
      catalogReader: catalogReader,
      support: support,
      candidateAssembly: assembly,
    );
    pipeline = PackInstallPipeline(
      fileSystem: fs,
      lifecycleState: state,
      unitFactory: unitFactory,
      acquisition: acquisition,
      catalogReader: catalogReader,
      promptService: promptService,
      support: support,
      candidateAssembly: assembly,
      laneOperations: lanes,
      resolveEffectiveInstall: effectiveInstall,
      resolveTargets: resolveTargets,
      resolveMethod: resolveMethod,
    );
  });

  PackLifecycleRequest request({
    PackOperation operation = PackOperation.install,
    PackResourceType type = PackResourceType.skill,
    bool dryRun = false,
    List<String> only = const <String>[],
  }) => PackLifecycleRequest(
    operation: operation,
    resourceType: type,
    resourceTypes: [type],
    pack: 'local/demo',
    processWorkingDirectory: sandbox,
    environment: {'HOME': home, 'USERPROFILE': home},
    scope: LifecycleScope.project,
    cwd: project,
    projectRoot: project,
    home: home,
    only: only,
    method: type == PackResourceType.skill ? 'copy' : null,
    target: type == PackResourceType.skill ? 'codex' : null,
    dryRun: dryRun,
    yes: true,
  );

  Future<(LifecycleContext, PackConfiguration, PackDefinition)> resolved(
    PackLifecycleRequest request,
  ) async {
    final context = support.context(request);
    final configuration = support.loadConfiguration(request, context);
    final pack = configuration.findPack('local/demo');
    expect(pack, isNotNull);
    return (context, configuration, pack!);
  }

  Future<void> installSkill() async {
    final (context, configuration, pack) = await resolved(request());
    await pipeline.installOrUpdate(request(), context, configuration, pack);
  }

  group('PackLaneOperations.remove', () {
    test('removes a live record and reports the removal', () async {
      await installSkill();
      final (context, configuration, pack) = await resolved(
        request(operation: PackOperation.remove, only: ['reviewer']),
      );
      final result = await lanes.remove(
        request(operation: PackOperation.remove, only: ['reviewer']),
        context,
        configuration,
        pack,
      );
      expect(result.outcome, 'completed');
      expect(
        result.resources.map((resource) => resource.disposition.wireName),
        contains('removed'),
      );
      expect(
        state
            .records(context)
            .where(
              (record) =>
                  record.name == 'reviewer' && record.lifecycle == 'live',
            ),
        isEmpty,
      );
    });

    test('rejects removal of an unknown managed name', () async {
      await installSkill();
      final removeRequest = request(
        operation: PackOperation.remove,
        only: ['missing-skill'],
      );
      final (context, configuration, pack) = await resolved(removeRequest);
      expect(
        () => lanes.remove(removeRequest, context, configuration, pack),
        throwsA(isA<MambaException>()),
      );
    });

    test('dry run previews removal without touching records', () async {
      await installSkill();
      final removeRequest = request(
        operation: PackOperation.remove,
        only: ['reviewer'],
        dryRun: true,
      );
      final (context, configuration, pack) = await resolved(removeRequest);
      final result = await lanes.remove(
        removeRequest,
        context,
        configuration,
        pack,
      );
      expect(result.outcome, 'preview');
      expect(
        state.records(context).where((record) => record.name == 'reviewer'),
        hasLength(1),
      );
    });
  });
}
