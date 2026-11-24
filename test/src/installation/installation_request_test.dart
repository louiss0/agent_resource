import 'package:agent_resource/src/installation/installation_plan.dart';
import 'package:agent_resource/src/installation/installation_request.dart';
import 'package:agent_resource/src/installation/resource_catalog.dart';
import 'package:agent_resource/src/services/acquisition_service.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

import '../../support/installation_test_support.dart';

void main() {
  late fslib.FileSystem fs;
  late fslib.Directory root;
  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    root = fs.directory('/sandbox')..createSync();
  });

  Future<InstallationCandidateSet?> resolve({
    List<String> omitted = const [],
    String? subpath,
    AcquisitionSourceKind? kind,
  }) {
    return resolveInstallationCandidates(
      workspace: AcquisitionWorkspace(
        selectedRoot: root.path,
        selectedFile: null,
        omittedLinkPaths: omitted,
        provenance: AcquisitionProvenance(
          kind: AcquisitionLocatorKind.git,
          requestedLocator: 'owner/repo',
          resolvedLocator: 'https://github.com/owner/repo',
          subpath: subpath,
          temporary: true,
          directFile: false,
          durableLocalDirectory: false,
        ),
        fileSystem: fs,
      ),
      request: InstallationWorkflowRequest(
        source: 'owner/repo',
        options: LifecycleOptions(processWorkingDirectory: root.path),
        sourceKind: kind,
        resourceIds: const [],
        allResources: kind != AcquisitionSourceKind.resource,
        targets: const [],
        method: null,
        profile: null,
        ref: null,
        subpath: subpath,
        scopeExplicit: true,
      ),
      interaction: ScriptedInstallationInteraction(interactive: false),
      resourceType: CatalogResourceType.skill,
      interactive: false,
      fileSystem: fs,
    );
  }

  void marker(String relative) {
    final directory = fs.directory(fs.path.join(root.path, relative))
      ..createSync(recursive: true);
    fs
        .file(fs.path.join(directory.path, 'SKILL.md'))
        .writeAsStringSync(
          '---\nname: review\ndescription: Reviews.\n---\nBody.\n',
        );
  }

  test(
    'unrelated omitted Git symlink does not block discovered Skill',
    () async {
      marker('skills/review');
      final result = await resolve(omitted: ['AGENTS.md']);
      expect(result!.candidates.single.id, 'skills/review');
    },
  );

  for (final subpath in [null, 'packages/catalog']) {
    test('selected package symlink is refused with subpath $subpath', () async {
      marker('skills/review');
      final link = [?subpath, 'skills/review/reference.md'].join('/');
      await expectLater(
        resolve(omitted: [link], subpath: subpath),
        throwsA(
          isA<MambaException>()
              .having((e) => e.exitCode, 'status', 4)
              .having(
                (e) => e.message,
                'message',
                contains('unsupported Git symlink'),
              ),
        ),
      );
    });
  }

  test(
    'exact root Skill cannot silently lose an omitted Git symlink',
    () async {
      marker('.');
      await expectLater(
        resolve(
          omitted: ['reference.md'],
          kind: AcquisitionSourceKind.resource,
        ),
        throwsA(
          isA<MambaException>()
              .having((e) => e.exitCode, 'status', 4)
              .having(
                (e) => e.message,
                'message',
                contains('unsupported Git symlink'),
              ),
        ),
      );
    },
  );

  test('empty tree explains expected Skill marker', () async {
    await expectLater(
      resolve(),
      throwsA(
        isA<MambaException>()
            .having((e) => e.exitCode, 'status', 2)
            .having((e) => e.message, 'message', contains('No Skills found')),
      ),
    );
  });

  group('detectSkillInstallationTargets', () {
    LifecycleContext detectionContext({
      LifecycleScope scope = LifecycleScope.project,
      Map<String, String> environment = const <String, String>{},
      String? piAgentDir = '/sandbox/pi-agent',
    }) {
      fs.directory('/sandbox/home').createSync(recursive: true);
      return LifecycleContext.resolve(
        LifecycleOptions(
          processWorkingDirectory: root.path,
          cwd: root.path,
          projectRoot: root.path,
          home: '/sandbox/home',
          scope: scope,
          environment: environment,
          piAgentDir: piAgentDir,
        ),
        fileSystem: fs,
      );
    }

    test('detects nothing on an empty installation surface', () {
      expect(
        detectSkillInstallationTargets(detectionContext(), fs),
        isEmpty,
      );
    });

    test('detects pi from the project skills root', () {
      fs.directory('/sandbox/.pi/skills').createSync(recursive: true);
      expect(
        detectSkillInstallationTargets(detectionContext(), fs),
        <InstallationTarget>{InstallationTarget.pi},
      );
    });

    test('detects pi from the user skills root in user scope', () {
      fs.directory('/sandbox/pi-agent/skills').createSync(recursive: true);
      expect(
        detectSkillInstallationTargets(
          detectionContext(scope: LifecycleScope.user),
          fs,
        ),
        <InstallationTarget>{InstallationTarget.pi},
      );
    });

    test('the project skills root does not detect pi in user scope', () {
      fs.directory('/sandbox/.pi/skills').createSync(recursive: true);
      expect(
        detectSkillInstallationTargets(
          detectionContext(scope: LifecycleScope.user),
          fs,
        ),
        isEmpty,
      );
    });

    test('detects pi from the user config root without a skills dir', () {
      fs.directory('/sandbox/pi-agent').createSync(recursive: true);
      expect(
        detectSkillInstallationTargets(detectionContext(), fs),
        <InstallationTarget>{InstallationTarget.pi},
      );
    });

    test('detects pi from a CLI executable on PATH', () {
      fs.directory('/sandbox/bin').createSync(recursive: true);
      fs.file('/sandbox/bin/pi').writeAsStringSync('#!/bin/sh\n');
      expect(
        detectSkillInstallationTargets(
          detectionContext(
            environment: const <String, String>{'PATH': '/sandbox/bin'},
          ),
          fs,
        ),
        <InstallationTarget>{InstallationTarget.pi},
      );
    });
  });

  group('resolveInstallationScope', () {
    late ScriptedInstallationInteraction interaction;

    setUp(() {
      interaction = ScriptedInstallationInteraction();
      fs.directory('/sandbox/home').createSync(recursive: true);
    });

    InstallationWorkflowRequest scopeRequest({
      bool explicit = false,
      String? projectRoot = '/sandbox',
    }) => InstallationWorkflowRequest(
      source: 'owner/repo',
      options: LifecycleOptions(
        processWorkingDirectory: root.path,
        cwd: root.path,
        projectRoot: projectRoot,
        home: '/sandbox/home',
        scope: LifecycleScope.project,
      ),
      sourceKind: null,
      resourceIds: const <String>[],
      allResources: false,
      targets: const <InstallationTarget>[],
      method: null,
      profile: null,
      ref: null,
      subpath: null,
      scopeExplicit: explicit,
    );

    test('prompts for scope and honours the user answer', () async {
      interaction.scopeAnswers.add(LifecycleScope.user);
      final result = await resolveInstallationScope(
        scopeRequest(),
        interaction,
        fs,
        interactive: true,
      );
      expect(interaction.scopePrompts, hasLength(1));
      expect(result.options.scope, LifecycleScope.user);
    });

    test('prompts for scope and keeps the project answer', () async {
      interaction.scopeAnswers.add(LifecycleScope.project);
      final result = await resolveInstallationScope(
        scopeRequest(),
        interaction,
        fs,
        interactive: true,
      );
      expect(interaction.scopePrompts, hasLength(1));
      expect(result.options.scope, LifecycleScope.project);
    });

    test('a cancelled scope prompt fails with status seven', () async {
      interaction.scopeAnswers.add(null);
      await expectLater(
        resolveInstallationScope(
          scopeRequest(),
          interaction,
          fs,
          interactive: true,
        ),
        throwsA(
          isA<MambaException>()
              .having((e) => e.exitCode, 'status', 7)
              .having(
                (e) => e.message,
                'message',
                contains('Scope selection cancelled'),
              ),
        ),
      );
    });

    test('an explicit scope never prompts', () async {
      final request = scopeRequest(explicit: true);
      final result = await resolveInstallationScope(
        request,
        interaction,
        fs,
        interactive: true,
      );
      expect(interaction.scopePrompts, isEmpty);
      expect(identical(result, request), isTrue);
    });

    test('unattended resolution never prompts', () async {
      final request = scopeRequest();
      final result = await resolveInstallationScope(
        request,
        interaction,
        fs,
        interactive: false,
      );
      expect(interaction.scopePrompts, isEmpty);
      expect(identical(result, request), isTrue);
    });

    test(
      'an unusable project root offers only the user-scope fallback',
      () async {
        interaction.userScopeFallbacks.add(true);
        final result = await resolveInstallationScope(
          scopeRequest(projectRoot: '/sandbox/missing'),
          interaction,
          fs,
          interactive: true,
        );
        expect(interaction.userScopeFallbacks, isEmpty);
        expect(interaction.scopePrompts, isEmpty);
        expect(result.options.scope, LifecycleScope.user);
        expect(result.options.projectRoot, isNull);
      },
    );
  });
}
