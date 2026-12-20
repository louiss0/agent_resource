import 'package:agent_resource/src/pack/pack_candidate_assembly.dart';
import 'package:agent_resource/src/pack/pack_operation_support.dart';
import 'package:agent_resource/src/pack/pack_requests.dart';
import 'package:agent_resource/src/pack/pack_state.dart';
import 'package:agent_resource/src/pack/pack_validation.dart';
import 'package:agent_resource/src/pack/skill_admission.dart';
import 'package:agent_resource/src/services/agent_lifecycle_service.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/services/pack_discovery_service.dart';
import 'package:agent_resource/src/services/pack_prompt_service.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  late fslib.FileSystem fs;
  late PackCandidateAssembly assembly;
  late String skillDir;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/sandbox').createSync(recursive: true);
    skillDir = '/sandbox/skills/reviewer';
    fs.directory(skillDir).createSync(recursive: true);
    fs.file('$skillDir/SKILL.md').writeAsStringSync('''---
name: reviewer
description: Reviews code.
---
# Reviewer
''');

    final state = LifecycleStateService(io: LifecycleIO(fs: fs));
    final admission = SkillAdmission(fileSystem: fs);
    final promptService = PackPromptService(fileSystem: fs);
    final support = PackOperationSupport(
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
      catalogReader: PackCatalogReader(fileSystem: fs),
      validationInspector: PackValidationInspector(
        fileSystem: fs,
        admission: admission,
      ),
      discovery: PackDiscoveryService(fileSystem: fs, prompts: promptService),
      admission: admission,
      agents: AgentLifecycleService(state: state, fileSystem: fs),
      support: support,
    );
  });

  group('PackCandidateAssembly.derivedPromptAssessments', () {
    test('assesses every requested harness against one inspection', () async {
      final assessments = await assembly.derivedPromptAssessments(
        skillDir,
        const ['codex', 'claude'],
      );
      expect(assessments.keys, containsAll(['codex', 'claude']));
    });

    test('returns an empty map without requested harnesses', () async {
      final assessments = await assembly.derivedPromptAssessments(
        skillDir,
        const <String>[],
      );
      expect(assessments, isEmpty);
    });
  });
}
