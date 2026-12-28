import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/src/diagnostics/app_diagnostics.dart';
import 'package:agent_resource/src/installation/installation_plan.dart';
import 'package:agent_resource/src/pack/github_release_resolver.dart';
import 'package:agent_resource/src/pack/pack_configuration.dart';
import 'package:agent_resource/src/pack/pack_models.dart';
import 'package:agent_resource/src/pack/release_policy.dart';
import 'package:agent_resource/src/services/acquisition_service.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/services/pack_lifecycle_service.dart';
import 'package:agent_resource/src/services/skill_lifecycle_service.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:logsmith/logsmith.dart';
import 'package:mamba/mamba.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/trusted_temp.dart';

void main() {
  group('PackLifecycleService', () {
    late fslib.FileSystem fs;
    late fslib.Directory sandbox;
    late fslib.Directory project;
    late fslib.Directory home;
    late fslib.Directory source;

    setUp(() {
      fs = MemoryFileSystem(style: FileSystemStyle.posix);
      sandbox = fs.directory('/sandbox')..createSync();
      project = fs.directory(fs.path.join(sandbox.path, 'project'))
        ..createSync();
      home = fs.directory(fs.path.join(sandbox.path, 'home'))..createSync();
      source = fs.directory(fs.path.join(sandbox.path, 'source'))..createSync();
      fs
          .file(fs.path.join(source.path, 'agent-resources.toml'))
          .writeAsStringSync('''
schema_version = 1
[[catalog.skills]]
path = "skills/reviewer"
[[catalog.agents]]
path = "agents/reviewer.md"
profile = "claude"
''');
      final skill = fs.directory(
        fs.path.join(source.path, 'skills', 'reviewer'),
      )..createSync(recursive: true);
      fs.file(fs.path.join(skill.path, 'SKILL.md')).writeAsStringSync('''---
name: reviewer
description: Reviews code.
---
# Reviewer
''');
      fs.file(fs.path.join(source.path, 'agents', 'reviewer.md'))
        ..createSync(recursive: true)
        ..writeAsStringSync('''---
name: reviewer
description: Reviews code.
---
Review changes.
''');
      fs
          .file(fs.path.join(project.path, 'agent-resources.toml'))
          .writeAsStringSync('''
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
    });

    tearDown(() {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });

    PackLifecycleRequest request(
      PackOperation operation,
      PackResourceType type, {
      List<String> only = const [],
      bool dryRun = false,
      List<String> allowFolder = const [],
      List<String> keepLocal = const [],
      List<String> replaceLocal = const [],
      List<String> approveRemoval = const [],
      String? to,
      String? snapshot,
      String? method,
      String? target,
      String? reviewedPlan,
      bool localEdits = false,
      bool yes = true,
      bool interactive = false,
      List<String> promptTargets = const <String>[],
      bool dropPromptTargets = false,
      bool noSave = false,
      bool useDefaultTarget = true,
      bool skipNew = false,
      bool savePolicy = false,
      List<PackResourceType>? resourceTypes,
      Future<bool> Function(PackPlan plan)? planReview,
    }) {
      final selectedTypes = resourceTypes ?? [type];
      return PackLifecycleRequest(
        operation: operation,
        resourceType: type,
        resourceTypes: resourceTypes ?? const [],
        planReview: planReview,
        pack: 'local/demo',
        processWorkingDirectory: sandbox.path,
        environment: {
          'HOME': home.path,
          'USERPROFILE': home.path,
          'APPDATA': fs.path.join(home.path, 'AppData', 'Roaming'),
          'LOCALAPPDATA': fs.path.join(home.path, 'AppData', 'Local'),
        },
        scope: LifecycleScope.project,
        cwd: project.path,
        projectRoot: project.path,
        home: home.path,
        only: only,
        method:
            !selectedTypes.contains(PackResourceType.agent) &&
                type == PackResourceType.skill
            ? method ?? 'copy'
            : null,
        reviewedPlan: reviewedPlan,
        target:
            !selectedTypes.contains(PackResourceType.agent) &&
                type == PackResourceType.skill &&
                useDefaultTarget
            ? target ?? 'codex'
            : target,
        allowFolder: allowFolder,
        keepLocal: keepLocal,
        replaceLocal: replaceLocal,
        approveRemoval: approveRemoval,
        to: to,
        snapshot: snapshot,
        localEdits: localEdits,
        noSave: noSave,
        skipNew: skipNew,
        savePolicy: savePolicy,
        dryRun: dryRun,
        yes: yes,
        interactive: interactive,
        promptTargets: promptTargets,
        dropPromptTargets: dropPromptTargets,
      );
    }

    group('derived prompts', () {
      PackLifecycleRequest derivedRequest({
        List<String> promptTargets = const <String>[],
        bool yes = true,
        bool interactive = false,
      }) => PackLifecycleRequest(
        operation: PackOperation.install,
        resourceType: PackResourceType.skill,
        pack: 'local/demo',
        processWorkingDirectory: sandbox.path,
        environment: {
          'HOME': home.path,
          'USERPROFILE': home.path,
          'APPDATA': fs.path.join(home.path, 'AppData', 'Roaming'),
          'LOCALAPPDATA': fs.path.join(home.path, 'AppData', 'Local'),
        },
        scope: LifecycleScope.project,
        cwd: project.path,
        projectRoot: project.path,
        home: home.path,
        method: 'copy',
        target: 'codex',
        dryRun: false,
        yes: yes,
        interactive: interactive,
        promptTargets: promptTargets,
      );

      void makeManualOnly(String name) {
        fs
            .file(fs.path.join(source.path, 'skills', name, 'SKILL.md'))
            .writeAsStringSync('''---
name: $name
description: Reviews code.
disable-model-invocation: true
---
Manual body.
''');
      }

      String promptPath(String name) =>
          fs.path.join(project.path, '.pi', 'prompts', '$name.md');

      test('--prompt-target publishes the pi template', () async {
        makeManualOnly('reviewer');
        final service = PackLifecycleService(fileSystem: fs);
        final result = await service.execute(
          derivedRequest(promptTargets: const ['pi']),
        );
        expect(result.outcome, isNot('failed'));
        final prompt = fs.file(promptPath('reviewer'));
        expect(prompt.existsSync(), isTrue);
        expect(prompt.readAsStringSync(), endsWith('Manual body.\n'));
      });

      test('--prompt-target fails an ineligible Skill before writes', () async {
        makeManualOnly('reviewer');
        fs
            .directory(
              fs.path.join(source.path, 'skills', 'reviewer', 'references'),
            )
            .createSync();
        await expectLater(
          PackLifecycleService(fileSystem: fs)
              .execute(derivedRequest(promptTargets: const ['pi'])),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('ineligible'),
            ),
          ),
        );
        expect(fs.file(promptPath('reviewer')).existsSync(), isFalse);
        expect(
          fs
              .file(
                fs.path.join(
                  project.path,
                  '.codex',
                  'skills',
                  'reviewer',
                  'SKILL.md',
                ),
              )
              .existsSync(),
          isFalse,
        );
      });

      test('interactive asks once and publishes on approval', () async {
        makeManualOnly('reviewer');
        final confirmations = <String>[];
        final service = PackLifecycleService.withDependencies(
          fileSystem: fs,
          prompts: PackPrompts(
            confirmation: (label) async {
              confirmations.add(label);
              return true;
            },
          ),
        );
        final result = await service.execute(
          derivedRequest(yes: false, interactive: true),
        );
        expect(result.outcome, isNot('failed'));
        final derived = confirmations
            .where((label) => label.contains('Prompt templates'))
            .toList();
        expect(derived, hasLength(1));
        expect(derived.single, contains('reviewer'));
        expect(derived.single, contains('pi'));
        expect(fs.file(promptPath('reviewer')).existsSync(), isTrue);
      });

      test('interactive does not ask without a manual-only Skill', () async {
        final confirmations = <String>[];
        final service = PackLifecycleService.withDependencies(
          fileSystem: fs,
          prompts: PackPrompts(
            confirmation: (label) async {
              confirmations.add(label);
              return true;
            },
          ),
        );
        await service.execute(derivedRequest(yes: false, interactive: true));
        expect(
          confirmations.where((label) => label.contains('Prompt templates')),
          isEmpty,
        );
        expect(fs.file(promptPath('reviewer')).existsSync(), isFalse);
      });

      test('migrate --drop-prompt-targets removes the template', () async {
        makeManualOnly('reviewer');
        final service = PackLifecycleService(fileSystem: fs);
        await service.execute(derivedRequest(promptTargets: const ['pi']));
        expect(fs.file(promptPath('reviewer')).existsSync(), isTrue);
        final preview = await service.execute(
          request(
            PackOperation.migrate,
            PackResourceType.skill,
            only: ['reviewer'],
            method: 'copy',
            target: 'claude',
            dropPromptTargets: true,
            dryRun: true,
          ),
        );
        expect(preview.plan!.planId, isNotNull);
        final applied = await service.execute(
          request(
            PackOperation.migrate,
            PackResourceType.skill,
            only: ['reviewer'],
            method: 'copy',
            target: 'claude',
            dropPromptTargets: true,
            reviewedPlan: preview.plan!.planId,
          ),
        );
        expect(applied.outcome, 'completed');
        expect(fs.file(promptPath('reviewer')).existsSync(), isFalse);
        final context = LifecycleContext.resolve(
          LifecycleOptions(
            processWorkingDirectory: project.path,
            cwd: project.path,
            projectRoot: project.path,
            home: home.path,
          ),
          fileSystem: fs,
        );
        final migrated = LifecycleStateService(io: LifecycleIO(fs: fs))
            .records(context)
            .single;
        expect(migrated.derivedPrompts, isEmpty);
        expect(migrated.installationRoute!.promptTargets, isEmpty);
      });

      test('--prompt-target fails before writes when no selected Skill is '
          'manual-only', () async {
        await expectLater(
          PackLifecycleService(fileSystem: fs)
              .execute(derivedRequest(promptTargets: const ['pi'])),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              allOf(contains('has no effect'), contains('manual-only')),
            ),
          ),
        );
        expect(fs.file(promptPath('reviewer')).existsSync(), isFalse);
        expect(
          fs
              .file(
                fs.path.join(
                  project.path,
                  '.agents',
                  'skills',
                  'reviewer',
                  'SKILL.md',
                ),
              )
              .existsSync(),
          isFalse,
        );
      });

      test('--prompt-target reports non-manual-only Skills and still installs '
          'them without derivatives', () async {
        makeManualOnly('reviewer');
        final added = fs.directory(
          fs.path.join(source.path, 'skills', 'writer'),
        )..createSync(recursive: true);
        fs.file(fs.path.join(added.path, 'SKILL.md')).writeAsStringSync('''---
name: writer
description: Writes docs.
---
# Writer
''');
        final catalog = fs.file(
          fs.path.join(source.path, 'agent-resources.toml'),
        );
        catalog.writeAsStringSync(
          '${catalog.readAsStringSync()}\n'
          '[[catalog.skills]]\npath = "skills/writer"\n',
        );
        final result = await PackLifecycleService(fileSystem: fs)
            .execute(derivedRequest(promptTargets: const ['pi']));
        expect(result.outcome, 'completed');
        bool reports(PackWarning warning) =>
            warning.id == 'derived-prompt-not-manual-only' &&
            warning.message.contains('writer') &&
            warning.message.contains('not manual-only');
        expect(result.warnings.any(reports), isTrue);
        expect(result.plan!.warnings.any(reports), isTrue);
        expect(
          jsonEncode(result.envelope()),
          contains('derived-prompt-not-manual-only'),
        );
        expect(result.plan!.renderText(), contains('not manual-only'));
        expect(fs.file(promptPath('reviewer')).existsSync(), isTrue);
        expect(fs.file(promptPath('writer')).existsSync(), isFalse);
        expect(
          fs
              .file(
                fs.path.join(
                  project.path,
                  '.agents',
                  'skills',
                  'writer',
                  'SKILL.md',
                ),
              )
              .existsSync(),
          isTrue,
        );
      });

      test('update fails before writes when a recorded prompt target becomes '
          'ineligible', () async {
        makeManualOnly('reviewer');
        final service = PackLifecycleService(fileSystem: fs);
        await service.execute(derivedRequest(promptTargets: const ['pi']));
        fs
            .file(fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'))
            .writeAsStringSync('''---
name: reviewer
description: Reviews code.
---
Manual body.
''');
        await expectLater(
          service.execute(
            request(PackOperation.update, PackResourceType.skill),
          ),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('reviewer'),
                contains('can no longer publish a derived Prompt'),
                contains('migrate --drop-prompt-targets'),
              ),
            ),
          ),
        );
        expect(
          fs.file(promptPath('reviewer')).readAsStringSync(),
          endsWith('Manual body.\n'),
        );
      });

      test('migrate fails before writes when a recorded prompt target becomes '
          'ineligible', () async {
        makeManualOnly('reviewer');
        final service = PackLifecycleService(fileSystem: fs);
        await service.execute(derivedRequest(promptTargets: const ['pi']));
        fs
            .file(fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'))
            .writeAsStringSync('''---
name: reviewer
description: Reviews code.
---
Manual body.
''');
        await expectLater(
          service.execute(
            request(
              PackOperation.migrate,
              PackResourceType.skill,
              only: ['reviewer'],
              method: 'copy',
              target: 'claude',
              dryRun: true,
            ),
          ),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('reviewer'),
                contains('can no longer publish a derived Prompt'),
                contains('migrate --drop-prompt-targets'),
              ),
            ),
          ),
        );
        expect(
          fs.file(promptPath('reviewer')).readAsStringSync(),
          endsWith('Manual body.\n'),
        );
      });
    });

    test('migrates a managed Pack Skill across native roots', () async {
      final service = PackLifecycleService(fileSystem: fs);
      await service.execute(
        request(PackOperation.install, PackResourceType.skill),
      );
      final context = LifecycleContext.resolve(
        LifecycleOptions(
          processWorkingDirectory: project.path,
          cwd: project.path,
          projectRoot: project.path,
          home: home.path,
        ),
        fileSystem: fs,
      );
      final state = LifecycleStateService(io: LifecycleIO(fs: fs));
      final before = state.records(context).single;
      final oldPath = before.location;
      final preview = await service.execute(
        request(
          PackOperation.migrate,
          PackResourceType.skill,
          only: ['reviewer'],
          method: 'copy',
          target: 'claude',
          dryRun: true,
        ),
      );
      expect(preview.dryRun, isTrue);
      expect(preview.plan!.operation, 'skills.migrate');
      expect(preview.plan!.resources.single.action, 'migrate');
      expect(fs.directory(before.location).existsSync(), isTrue);

      await expectLater(
        service.execute(
          request(
            PackOperation.migrate,
            PackResourceType.skill,
            only: ['reviewer'],
            method: 'copy',
            target: 'claude',
          ),
        ),
        throwsA(isA<MambaException>()),
      );
      await expectLater(
        service.execute(
          request(
            PackOperation.migrate,
            PackResourceType.skill,
            only: ['reviewer'],
            method: 'copy',
            target: 'claude',
            reviewedPlan: 'stale-plan',
          ),
        ),
        throwsA(isA<MambaException>()),
      );

      final applied = await service.execute(
        request(
          PackOperation.migrate,
          PackResourceType.skill,
          only: ['reviewer'],
          method: 'copy',
          target: 'claude',
          reviewedPlan: preview.plan!.planId,
        ),
      );
      expect(applied.outcome, 'completed');
      final migrated = state.records(context).single;
      expect(migrated.installationRoute?.method, InstallationMethod.copy);
      expect(migrated.installationRoute?.targets.map((t) => t.name).toList(), [
        'claude',
      ]);
      expect(
        migrated.location,
        fs.path.join(project.path, '.claude', 'skills', 'reviewer'),
      );
      expect(
        fs.file(fs.path.join(migrated.location, 'SKILL.md')).readAsStringSync(),
        contains('name: reviewer'),
      );
      expect(
        fs.file(fs.path.join(migrated.location, 'SKILL.md')).readAsStringSync(),
        contains('Reviews code.'),
      );
      expect(
        fs.typeSync(oldPath, followLinks: false),
        FileSystemEntityType.notFound,
      );
      // The verified old artifact was quarantined during publication, then
      // removed by cleanup once its recorded baseline re-verified.
      final quarantine = fs.directory(
        fs.path.join(project.path, '.agents', '.agent-resource', 'quarantine'),
      );
      expect(
        !quarantine.existsSync() ||
            quarantine.listSync(recursive: true).isEmpty,
        isTrue,
      );
    });

    test('upstream removals require explicit removal approval', () async {
      final service = PackLifecycleService(fileSystem: fs);
      await service.execute(
        request(PackOperation.install, PackResourceType.skill),
      );
      // Remove the skill from the upstream catalog.
      final catalog = fs.file(
        fs.path.join(source.path, 'agent-resources.toml'),
      );
      catalog.writeAsStringSync(
        catalog.readAsStringSync().replaceFirst(
          '\n[[catalog.skills]]\npath = "skills/reviewer"',
          '',
        ),
      );
      await expectLater(
        service.execute(request(PackOperation.update, PackResourceType.skill)),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('removal approval'),
          ),
        ),
      );
      // The managed artifact is preserved until explicitly approved.
      expect(
        fs
            .file(
              fs.path.join(
                project.path,
                '.agents',
                'skills',
                'reviewer',
                'SKILL.md',
              ),
            )
            .existsSync(),
        isTrue,
      );
    });

    test('new upstream resources remain opt-in', () async {
      final service = PackLifecycleService(fileSystem: fs);
      await service.execute(
        request(PackOperation.install, PackResourceType.skill),
      );
      final added = fs.directory(fs.path.join(source.path, 'skills', 'writer'))
        ..createSync(recursive: true);
      fs.file(fs.path.join(added.path, 'SKILL.md')).writeAsStringSync('''---
name: writer
description: Writes docs.
---
# Writer
''');
      final catalog = fs.file(
        fs.path.join(source.path, 'agent-resources.toml'),
      );
      catalog.writeAsStringSync(
        '${catalog.readAsStringSync()}\n'
        '[[catalog.skills]]\npath = "skills/writer"\n',
      );
      await service.execute(
        request(PackOperation.update, PackResourceType.skill),
      );
      // Without opt-in the new upstream resource is not published.
      expect(
        fs
            .directory(
              fs.path.join(project.path, '.agents', 'skills', 'writer'),
            )
            .existsSync(),
        isFalse,
      );
      // Explicit selection via --only opts the new resource in.
      await service.execute(
        request(
          PackOperation.update,
          PackResourceType.skill,
          only: const ['writer'],
        ),
      );
      expect(
        fs
            .file(
              fs.path.join(
                project.path,
                '.agents',
                'skills',
                'writer',
                'SKILL.md',
              ),
            )
            .existsSync(),
        isTrue,
      );
    });

    test('migrates a multi-target Pack Skill group across roots', () async {
      final config = fs.file(
        fs.path.join(project.path, 'agent-resources.toml'),
      );
      config.writeAsStringSync(
        config.readAsStringSync().replaceFirst(
          'targets = ["codex"]',
          'targets = ["codex", "claude"]',
        ),
      );
      final service = PackLifecycleService(fileSystem: fs);
      await service.execute(
        request(
          PackOperation.install,
          PackResourceType.skill,
          useDefaultTarget: false,
        ),
      );
      final context = LifecycleContext.resolve(
        LifecycleOptions(
          processWorkingDirectory: project.path,
          cwd: project.path,
          projectRoot: project.path,
          home: home.path,
        ),
        fileSystem: fs,
      );
      final state = LifecycleStateService(io: LifecycleIO(fs: fs));
      final initial =
          state
              .records(context)
              .where((record) => record.name == 'reviewer')
              .toList()
            ..sort(
              (left, right) =>
                  left.installationId.compareTo(right.installationId),
            );
      expect(
        initial,
        hasLength(2),
        reason: 'a multi-target pack install must record one ledger record per target',
      );
      final oldIds = [for (final record in initial) record.installationId];

      final preview = await service.execute(
        request(
          PackOperation.migrate,
          PackResourceType.skill,
          only: ['reviewer'],
          method: 'copy',
          target: 'claude',
          useDefaultTarget: false,
          dryRun: true,
        ),
      );
      expect(preview.dryRun, isTrue);
      final applied = await service.execute(
        request(
          PackOperation.migrate,
          PackResourceType.skill,
          only: ['reviewer'],
          method: 'copy',
          target: 'claude',
          useDefaultTarget: false,
          reviewedPlan: preview.plan!.planId,
        ),
      );
      expect(applied.outcome, 'completed');
      final migrated = state
          .records(context)
          .where((record) => record.name == 'reviewer')
          .toList();
      expect(migrated, hasLength(1));
      expect(migrated.single.kind, ArtifactKind.skillCopy);
      expect(migrated.single.installationId, isIn(oldIds));
      expect(
        migrated.single.installationRoute?.method,
        InstallationMethod.copy,
      );
      expect(
        migrated.single.location,
        fs.path.join(project.path, '.claude', 'skills', 'reviewer'),
      );
      expect(
        fs
            .file(fs.path.join(migrated.single.location, 'SKILL.md'))
            .existsSync(),
        isTrue,
      );
      // Both old artifacts were retired by the single group transaction.
      expect(
        fs.typeSync(
          fs.path.join(project.path, '.agents', 'skills', 'reviewer'),
          followLinks: false,
        ),
        FileSystemEntityType.notFound,
      );
    });

    test('refuses a Pack Skill migration that changes nothing', () async {
      final service = PackLifecycleService(fileSystem: fs);
      await service.execute(
        request(PackOperation.install, PackResourceType.skill),
      );
      await expectLater(
        service.execute(
          request(
            PackOperation.migrate,
            PackResourceType.skill,
            only: ['reviewer'],
            method: 'copy',
            target: 'codex',
            dryRun: true,
          ),
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('interactive Skill pack ignores shared preferred target like direct install', () async {
      final config = fs.file(
        fs.path.join(project.path, 'agent-resources.toml'),
      );
      config.writeAsStringSync(
        config.readAsStringSync().replaceFirst(
          'targets = ["codex"]',
          'targets = ["shared"]',
        ),
      );
      final service = PackLifecycleService.withDependencies(
        fileSystem: fs,
        prompts: PackPrompts(
          multiChoice: (label, choices, [defaults]) async => [
            choices.indexOf('codex'),
          ],
        ),
      );
      final result = await service.execute(
        PackLifecycleRequest(
          operation: PackOperation.install,
          resourceType: PackResourceType.skill,
          pack: 'local/demo',
          processWorkingDirectory: project.path,
          scope: LifecycleScope.project,
          cwd: project.path,
          projectRoot: project.path,
          home: home.path,
          interactive: true,
          dryRun: true,
        ),
      );
      expect(result.plan!.resources.single.targets, ['codex']);
      expect(
        result.plan!.resources.single.targetOrigin,
        'interactive-selection',
      );
    });

    test(
      'interactive Skill pack retains supported targets alongside shared',
      () async {
        final config = fs.file(
          fs.path.join(project.path, 'agent-resources.toml'),
        );
        config.writeAsStringSync(
          config.readAsStringSync().replaceFirst(
            'targets = ["codex"]',
            'targets = ["shared", "codex"]',
          ),
        );
        final result = await PackLifecycleService(fileSystem: fs).execute(
          PackLifecycleRequest(
            operation: PackOperation.install,
            resourceType: PackResourceType.skill,
            pack: 'local/demo',
            processWorkingDirectory: project.path,
            scope: LifecycleScope.project,
            cwd: project.path,
            projectRoot: project.path,
            home: home.path,
            interactive: true,
            dryRun: true,
          ),
        );
        expect(result.plan!.resources.single.targets, ['codex']);
        expect(result.plan!.resources.single.targetOrigin, 'project-config');
      },
    );

    test(
      'interactive Skill pack ignores ineligible preferred targets',
      () async {
        final config = fs.file(
          fs.path.join(project.path, 'agent-resources.toml'),
        );
        config.writeAsStringSync(
          config.readAsStringSync().replaceFirst(
            'targets = ["codex"]',
            'targets = ["shared"]',
          ),
        );
        final service = PackLifecycleService.withDependencies(
          fileSystem: fs,
          prompts: PackPrompts(
            multiChoice: (label, choices, [defaults]) async => [
              choices.indexOf('codex'),
            ],
          ),
        );
        final result = await service.execute(
          PackLifecycleRequest(
            operation: PackOperation.install,
            resourceType: PackResourceType.skill,
            pack: 'local/demo',
            processWorkingDirectory: project.path,
            scope: LifecycleScope.project,
            cwd: project.path,
            projectRoot: project.path,
            home: home.path,
            interactive: true,
            dryRun: true,
          ),
        );
        expect(result.plan!.resources.single.targets, ['codex']);
        expect(
          result.plan!.resources.single.targetOrigin,
          'interactive-selection',
        );
      },
    );

    test(
      'interactive Skill pack uses a single detected target default',
      () async {
        final config = fs.file(
          fs.path.join(project.path, 'agent-resources.toml'),
        );
        config.writeAsStringSync(
          config.readAsStringSync().replaceFirst('targets = ["codex"]\n', ''),
        );
        fs
            .directory('${project.path}/.claude/skills')
            .createSync(recursive: true);
        final service = PackLifecycleService.withDependencies(
          fileSystem: fs,
          prompts: PackPrompts(
            choice: (_, _) async =>
                throw StateError('unexpected target prompt'),
            multiChoice: (_, _, [defaults]) async =>
                throw StateError('unexpected target prompt'),
          ),
        );
        final result = await service.execute(
          PackLifecycleRequest(
            operation: PackOperation.install,
            resourceType: PackResourceType.skill,
            pack: 'local/demo',
            processWorkingDirectory: project.path,
            scope: LifecycleScope.project,
            cwd: project.path,
            projectRoot: project.path,
            home: home.path,
            interactive: true,
            dryRun: true,
          ),
        );
        expect(result.plan!.resources.single.targets, ['claude']);
        expect(result.plan!.resources.single.targetOrigin, 'detection');
      },
    );

    test(
      'interactive Skill pack offers shared with detected defaults',
      () async {
        final config = fs.file(
          fs.path.join(project.path, 'agent-resources.toml'),
        );
        config.writeAsStringSync(
          config.readAsStringSync().replaceFirst('targets = ["codex"]\n', ''),
        );
        fs
            .directory('${project.path}/.claude/skills')
            .createSync(recursive: true);
        fs.directory('${project.path}/.pi/skills').createSync(recursive: true);
        List<String>? seenChoices;
        List<int>? seenDefaults;
        final service = PackLifecycleService.withDependencies(
          fileSystem: fs,
          prompts: PackPrompts(
            multiChoice: (label, choices, [defaults]) async {
              seenChoices = choices;
              seenDefaults = defaults;
              return [choices.indexOf('shared (.agents/skills)')];
            },
          ),
        );
        final result = await service.execute(
          PackLifecycleRequest(
            operation: PackOperation.install,
            resourceType: PackResourceType.skill,
            pack: 'local/demo',
            processWorkingDirectory: project.path,
            scope: LifecycleScope.project,
            cwd: project.path,
            projectRoot: project.path,
            home: home.path,
            interactive: true,
            dryRun: true,
          ),
        );
        expect(seenChoices, isNotNull);
        expect(seenChoices!.last, 'shared (.agents/skills)');
        expect(
          seenDefaults,
          containsAll(<int>[
            seenChoices!.indexOf('claude'),
            seenChoices!.indexOf('pi'),
          ]),
        );
        expect(result.plan!.resources.single.targets, ['shared']);
      },
    );

    test(
      'interactive Skill pack drops shared-root harnesses beside shared',
      () async {
        final config = fs.file(
          fs.path.join(project.path, 'agent-resources.toml'),
        );
        config.writeAsStringSync(
          config.readAsStringSync().replaceFirst('targets = ["codex"]\n', ''),
        );
        final service = PackLifecycleService.withDependencies(
          fileSystem: fs,
          prompts: PackPrompts(
            multiChoice: (label, choices, [defaults]) async => [
              choices.indexOf('codex'),
              choices.indexOf('shared (.agents/skills)'),
            ],
          ),
        );
        final result = await service.execute(
          PackLifecycleRequest(
            operation: PackOperation.install,
            resourceType: PackResourceType.skill,
            pack: 'local/demo',
            processWorkingDirectory: project.path,
            scope: LifecycleScope.project,
            cwd: project.path,
            projectRoot: project.path,
            home: home.path,
            interactive: true,
            dryRun: true,
          ),
        );
        expect(result.plan!.resources.single.targets, ['shared']);
      },
    );

    test('Skill pack installs the shared target into .agents/skills', () async {
      final result = await PackLifecycleService(fileSystem: fs).execute(
        PackLifecycleRequest(
          operation: PackOperation.install,
          resourceType: PackResourceType.skill,
          pack: 'local/demo',
          processWorkingDirectory: project.path,
          scope: LifecycleScope.project,
          cwd: project.path,
          projectRoot: project.path,
          home: home.path,
          target: 'shared',
          only: const ['reviewer'],
          yes: true,
        ),
      );
      expect(result.outcome, 'completed');
      expect(
        fs
            .file(
              fs.path.join(
                project.path,
                '.agents',
                'skills',
                'reviewer',
                'SKILL.md',
              ),
            )
            .existsSync(),
        isTrue,
      );
    });

    test(
      'interactive Skill pack shares the canonical method default',
      () async {
        final config = fs.file(
          fs.path.join(project.path, 'agent-resources.toml'),
        );
        config.writeAsStringSync(
          config.readAsStringSync().replaceFirst('skill_method = "copy"\n', ''),
        );
        final service = PackLifecycleService.withDependencies(
          fileSystem: fs,
          prompts: PackPrompts(
            choice: (_, _) async =>
                throw StateError('unexpected method prompt'),
          ),
        );
        final result = await service.execute(
          PackLifecycleRequest(
            operation: PackOperation.install,
            resourceType: PackResourceType.skill,
            pack: 'local/demo',
            processWorkingDirectory: project.path,
            scope: LifecycleScope.project,
            cwd: project.path,
            projectRoot: project.path,
            home: home.path,
            target: 'codex',
            interactive: true,
            dryRun: true,
          ),
        );
        expect(result.plan!.resources.single.method, 'canonical');
        expect(result.plan!.resources.single.methodOrigin, 'built-in-default');
      },
    );

    test(
      'interactive Agent pack refuses an incompatible preferred target',
      () async {
        await expectLater(
          PackLifecycleService(fileSystem: fs).execute(
            PackLifecycleRequest(
              operation: PackOperation.install,
              resourceType: PackResourceType.agent,
              pack: 'local/demo',
              processWorkingDirectory: project.path,
              scope: LifecycleScope.project,
              cwd: project.path,
              projectRoot: project.path,
              home: home.path,
              interactive: true,
              dryRun: true,
            ),
          ),
          throwsA(
            isA<MambaException>().having(
              (e) => e.message,
              'message',
              contains('No Agent resources match'),
            ),
          ),
        );
      },
    );

    test(
      'successful interactive pack install offers to save eligible preferences',
      () async {
        final offers = <String>[];
        final service = PackLifecycleService.withDependencies(
          fileSystem: fs,
          prompts: PackPrompts(
            confirmation: (label) async {
              offers.add(label);
              return true;
            },
          ),
        );
        final result = await service.execute(
          PackLifecycleRequest(
            operation: PackOperation.install,
            resourceType: PackResourceType.skill,
            pack: 'local/demo',
            processWorkingDirectory: project.path,
            scope: LifecycleScope.project,
            cwd: project.path,
            projectRoot: project.path,
            home: home.path,
            only: const ['reviewer'],
            target: 'claude',
            method: 'copy',
            interactive: true,
            planReview: (_) async => true,
          ),
        );
        expect(result.outcome, 'completed');
        expect(offers.where((offer) => offer.contains('Save')).length, 1);
        expect(
          fs.file('${project.path}/agent-resources.toml').readAsStringSync(),
          contains('targets = ["claude"]'),
        );
      },
    );

    test(
      'validates consumer configuration without reading the source',
      () async {
        final result = await PackLifecycleService(fileSystem: fs).execute(
          PackLifecycleRequest(
            operation: PackOperation.configValidate,
            resourceType: PackResourceType.skill,
            processWorkingDirectory: sandbox.path,
            environment: {
              'HOME': home.path,
              'APPDATA': fs.path.join(home.path, 'AppData', 'Roaming'),
            },
            scope: LifecycleScope.project,
            cwd: project.path,
            projectRoot: project.path,
          ),
        );

        expect(result.outcome, 'valid');
        expect(result.context['resolved'], isFalse);
        expect(
          fs
              .directory(fs.path.join(project.path, '.agent-resource'))
              .existsSync(),
          isFalse,
        );
      },
    );

    test('the explicit home discovers the user configuration without the environment', () async {
      final service = PackLifecycleService(fileSystem: fs);

      // The environment declares no home: the explicit home of the
      // request discovers the user configuration.
      final result = await service.execute(
        PackLifecycleRequest(
          operation: PackOperation.validate,
          resourceType: PackResourceType.skill,
          pack: 'local/demo',
          processWorkingDirectory: sandbox.path,
          environment: const <String, String>{},
          scope: LifecycleScope.project,
          cwd: project.path,
          projectRoot: project.path,
          home: home.path,
          target: 'codex',
        ),
      );

      expect(result.outcome, 'valid');
    });

    test(
      'validate separates native validity from installation eligibility',
      () async {
        final service = PackLifecycleService(fileSystem: fs);

        // A natively invalid Skill reports its native diagnostics.
        fs
            .file(fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'))
            .writeAsStringSync('''---
name: reviewer
---
# Reviewer
''');
        await expectLater(
          service.execute(
            request(PackOperation.validate, PackResourceType.skill),
          ),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              allOf(contains('native:'), isNot(contains('eligibility:'))),
            ),
          ),
        );

        // A natively valid Skill with an inadmissible source tree reports
        // installation eligibility, not a native failure.
        fs
            .file(fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'))
            .writeAsStringSync('''---
name: reviewer
description: Reviews code.
---
# Reviewer
''');
        fs
            .file(
              fs.path.join(source.path, 'skills', 'reviewer', 'metadata.json'),
            )
            .writeAsStringSync('{}');
        await expectLater(
          service.execute(
            request(PackOperation.validate, PackResourceType.skill),
          ),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('eligibility: SKILL_SOURCE_REJECTED'),
            ),
          ),
        );
      },
    );

    test('records a pack Skill route and managed migration outputs', () async {
      fs
          .file(fs.path.join(source.path, 'skills', 'reviewer', 'guide.md'))
          .writeAsStringSync('Guide');
      final result = await PackLifecycleService(fileSystem: fs)
          .execute(request(PackOperation.install, PackResourceType.skill));
      expect(result.resources.single.disposition.wireName, 'installed');
      final context = LifecycleContext.resolve(
        LifecycleOptions(
          processWorkingDirectory: sandbox.path,
          scope: LifecycleScope.project,
          cwd: project.path,
          projectRoot: project.path,
          home: home.path,
        ),
        fileSystem: fs,
      );
      final record = LifecycleStateService(io: LifecycleIO(fs: fs))
          .records(context)
          .single;
      final route = record.toJson()['installationRoute'] as Map;
      expect(route['sourceKind'], 'collection');
      expect(route['sourceRelativePath'], 'skills/reviewer');
      expect(route['targets'], ['codex']);
      expect(route['method'], 'copy');
      expect(route['packKey'], 'local/demo');
      expect(
        route['derivedArtifacts'],
        contains(
          predicate(
            (item) =>
                item is Map && item['outputPath'] == 'references/guide.md',
          ),
        ),
      );
      fs
          .file(fs.path.join(source.path, 'skills', 'reviewer', 'guide.md'))
          .writeAsStringSync('Updated guide');
      await PackLifecycleService(fileSystem: fs)
          .execute(request(PackOperation.update, PackResourceType.skill));
      final updated = LifecycleStateService(io: LifecycleIO(fs: fs))
          .records(context)
          .single;
      expect(updated.installationRoute, isNotNull);
      expect(
        updated.installationRoute!.derivedArtifacts.single.outputPath,
        'references/guide.md',
      );
    });

    test(
      'update refuses a Skill moved to a different upstream route',
      () async {
        final service = PackLifecycleService(fileSystem: fs);
        await service.execute(
          request(PackOperation.install, PackResourceType.skill),
        );
        final ledger = fs.file(
          fs.path.join(project.path, '.agent-resource', 'installations.json'),
        );
        final before = ledger.readAsStringSync();
        final installed = fs.file(
          fs.path.join(
            project.path,
            '.agents',
            'skills',
            'reviewer',
            'SKILL.md',
          ),
        );
        final installedBefore = installed.readAsStringSync();
        final original = fs.file(
          fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'),
        );
        fs.file(fs.path.join(source.path, 'skills', 'moved', 'SKILL.md'))
          ..createSync(recursive: true)
          ..writeAsStringSync(
            original.readAsStringSync().replaceFirst('# Reviewer', '# Changed'),
          );
        fs
            .file(fs.path.join(source.path, 'agent-resources.toml'))
            .writeAsStringSync('''
schema_version = 1
[[catalog.skills]]
path = "skills/moved"
''');
        await expectLater(
          service.execute(
            request(PackOperation.update, PackResourceType.skill),
          ),
          throwsA(isA<MambaException>()),
        );
        expect(ledger.readAsStringSync(), before);
        expect(installed.readAsStringSync(), installedBefore);
      },
    );

    test(
      'update replays the recorded Skill route after preferences change',
      () async {
        final skillFile = fs.file(
          fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'),
        );
        skillFile.writeAsStringSync(
          '---\nname: reviewer\ndescription: Reviews code.\ndisable-model-invocation: true\n---\nSee references/guide.md\n',
        );
        fs.file(
            fs.path.join(
              source.path,
              'skills',
              'reviewer',
              'references',
              'guide.md',
            ),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync('Guide');
        final service = PackLifecycleService(fileSystem: fs);
        await service.execute(
          request(PackOperation.install, PackResourceType.skill),
        );
        final config = fs.file(
          fs.path.join(project.path, 'agent-resources.toml'),
        );
        config.writeAsStringSync(
          config
              .readAsStringSync()
              .replaceFirst('targets = ["codex"]', 'targets = ["claude"]')
              .replaceFirst(
                'skill_method = "copy"',
                'skill_method = "canonical"',
              ),
        );
        skillFile.writeAsStringSync(
          '---\nname: reviewer\ndescription: Reviews code.\ndisable-model-invocation: true\n---\n# Updated\nSee references/guide.md\n',
        );
        final result = await service.execute(
          PackLifecycleRequest(
            operation: PackOperation.update,
            resourceType: PackResourceType.skill,
            pack: 'local/demo',
            processWorkingDirectory: sandbox.path,
            scope: LifecycleScope.project,
            cwd: project.path,
            projectRoot: project.path,
            home: home.path,
            yes: true,
          ),
        );
        expect(result.resources.single.disposition.wireName, 'updated');
        expect(result.plan!.resources.single.targets, ['codex']);
        expect(result.plan!.resources.single.method, 'copy');
        expect(
          fs
              .file(
                fs.path.join(
                  project.path,
                  '.agents',
                  'skills',
                  'reviewer',
                  'SKILL.md',
                ),
              )
              .readAsStringSync(),
          contains('# Updated'),
        );
        expect(
          fs
              .directory(
                fs.path.join(project.path, '.claude', 'skills', 'reviewer'),
              )
              .existsSync(),
          isFalse,
        );
      },
    );

    test('update refuses a legacy Skill without recorded route', () async {
      final service = PackLifecycleService(fileSystem: fs);
      await service.execute(
        request(PackOperation.install, PackResourceType.skill),
      );
      final ledger = fs.file(
        fs.path.join(project.path, '.agent-resource', 'installations.json'),
      );
      final document =
          jsonDecode(ledger.readAsStringSync()) as Map<String, dynamic>;
      final installation =
          (document['installations'] as List).single as Map<String, dynamic>;
      installation.remove('installationRoute');
      ledger.writeAsStringSync(jsonEncode(document));
      final before = ledger.readAsStringSync();
      final installed = fs.file(
        fs.path.join(project.path, '.agents', 'skills', 'reviewer', 'SKILL.md'),
      );
      final installedBefore = installed.readAsStringSync();
      fs
          .file(fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'))
          .writeAsStringSync(
            installedBefore.replaceFirst('# Reviewer', '# Changed'),
          );
      await expectLater(
        service.execute(request(PackOperation.update, PackResourceType.skill)),
        throwsA(isA<MambaException>()),
      );
      expect(ledger.readAsStringSync(), before);
      expect(installed.readAsStringSync(), installedBefore);
    });

    test('installs a native Skill and Agent with source evidence', () async {
      final service = PackLifecycleService(fileSystem: fs);
      final skills = await service.execute(
        request(PackOperation.install, PackResourceType.skill),
      );
      final agents = await service.execute(
        request(PackOperation.install, PackResourceType.agent),
      );

      expect(skills.resources.single.disposition.wireName, 'installed');
      expect(agents.resources.single.disposition.wireName, 'installed');
      expect(
        fs
            .file(
              fs.path.join(
                project.path,
                '.agents',
                'skills',
                'reviewer',
                'SKILL.md',
              ),
            )
            .existsSync(),
        isTrue,
      );
      expect(
        fs
            .file(
              fs.path.join(project.path, '.claude', 'agents', 'reviewer.md'),
            )
            .existsSync(),
        isTrue,
      );
      final lock = jsonDecode(
        fs
            .file(
              fs.path.join(
                project.path,
                '.agent-resource',
                'installations.json',
              ),
            )
            .readAsStringSync(),
      ) as Map<String, Object?>;
      final installations = lock['installations']! as List<Object?>;
      expect(installations, hasLength(2));
      for (final value in installations) {
        final origin =
            (value! as Map<String, Object?>)['origin']! as Map<String, Object?>;
        expect(origin['packKey'], 'local/demo');
      }
    });

    test('mixed interactive approval publishes both types', () async {
      final config = fs.file(
        fs.path.join(project.path, 'agent-resources.toml'),
      );
      config.writeAsStringSync(
        config.readAsStringSync().replaceFirst(
          'targets = ["codex"]',
          'targets = ["codex", "claude"]',
        ),
      );
      final confirmations = <String>[];
      final service = PackLifecycleService.withDependencies(
        fileSystem: fs,
        prompts: PackPrompts(
          confirmation: (label) async {
            confirmations.add(label);
            return !label.startsWith('Save ');
          },
        ),
      );

      final result = await service.execute(
        request(
          PackOperation.install,
          PackResourceType.skill,
          resourceTypes: packDefaultResourceTypes,
          yes: false,
          interactive: true,
        ),
      );

      expect(result.operation, 'pack.install');
      expect(result.resources, hasLength(2));
      expect(confirmations, hasLength(2));
      expect(
        fs
            .file(
              fs.path.join(
                project.path,
                '.agents',
                'skills',
                'reviewer',
                'SKILL.md',
              ),
            )
            .existsSync(),
        isTrue,
      );
      expect(
        fs
            .file(
              fs.path.join(project.path, '.claude', 'agents', 'reviewer.md'),
            )
            .existsSync(),
        isTrue,
      );
    });

    test('mixed interactive cancellation publishes no type or state', () async {
      final config = fs.file(
        fs.path.join(project.path, 'agent-resources.toml'),
      );
      config.writeAsStringSync(
        config.readAsStringSync().replaceFirst(
          'targets = ["codex"]',
          'targets = ["codex", "claude"]',
        ),
      );
      final service = PackLifecycleService.withDependencies(
        fileSystem: fs,
        prompts: const PackPrompts(),
      );

      await expectLater(
        service.execute(
          request(
            PackOperation.install,
            PackResourceType.skill,
            resourceTypes: packDefaultResourceTypes,
            yes: false,
            interactive: true,
          ),
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exit code',
            PackProcessStatus.cancelled.code,
          ),
        ),
      );
      expect(
        fs.directory(fs.path.join(project.path, '.agents')).existsSync(),
        isFalse,
      );
      expect(
        fs.directory(fs.path.join(project.path, '.claude')).existsSync(),
        isFalse,
      );
      expect(
        fs
            .directory(fs.path.join(project.path, '.agent-resource'))
            .existsSync(),
        isFalse,
      );
    });

    test('mixed interactive prompt failure releases every review', () async {
      final config = fs.file(
        fs.path.join(project.path, 'agent-resources.toml'),
      );
      config.writeAsStringSync(
        config.readAsStringSync().replaceFirst(
          'targets = ["codex"]',
          'targets = ["codex", "claude"]',
        ),
      );
      final service = PackLifecycleService.withDependencies(
        fileSystem: fs,
        prompts: PackPrompts(
          confirmation: (label) async =>
              throw StateError('confirmation unavailable'),
        ),
      );

      await expectLater(
        service.execute(
          request(
            PackOperation.install,
            PackResourceType.skill,
            resourceTypes: packDefaultResourceTypes,
            yes: false,
            interactive: true,
          ),
        ),
        throwsStateError,
      );
      expect(
        fs.directory(fs.path.join(project.path, '.agents')).existsSync(),
        isFalse,
      );
      expect(
        fs.directory(fs.path.join(project.path, '.claude')).existsSync(),
        isFalse,
      );
      expect(
        fs
            .directory(fs.path.join(project.path, '.agent-resource'))
            .existsSync(),
        isFalse,
      );
    });

    test('typed requests preserve inapplicable save-policy warnings', () async {
      final result = await PackLifecycleService(fileSystem: fs).execute(
        request(
          PackOperation.install,
          PackResourceType.skill,
          resourceTypes: const [PackResourceType.skill],
          savePolicy: true,
        ),
      );

      expect(
        result.warnings.map((warning) => warning.message),
        contains(contains('--save-policy applies to update')),
      );
    });

    test(
      'ordinary install replays exact lock without reacquiring source',
      () async {
        final service = PackLifecycleService(fileSystem: fs);
        await service.execute(
          request(PackOperation.install, PackResourceType.skill),
        );
        source.deleteSync(recursive: true);

        final replay = await service.execute(
          request(PackOperation.install, PackResourceType.skill),
        );

        expect(replay.outcome, 'no-op');
        expect(replay.resources.single.disposition.wireName, 'unchanged');
        expect(replay.source['exactLockReplay'], isTrue);
        expect(
          replay.plan!.resources.single.targetOrigin,
          'installation-record',
        );
        expect(
          replay.plan!.resources.single.methodOrigin,
          'installation-record',
        );
        expect(replay.plan!.context['scopeOrigin'], 'explicit-argument');
      },
    );

    test(
      'no-save suppresses selection persistence but not operation evidence',
      () async {
        final result = await PackLifecycleService(fileSystem: fs).execute(
          request(PackOperation.install, PackResourceType.skill, noSave: true),
        );
        expect(result.resources.single.disposition.wireName, 'installed');
        final lock = jsonDecode(
          fs
              .file(
                fs.path.join(
                  project.path,
                  '.agent-resource',
                  'installations.json',
                ),
              )
              .readAsStringSync(),
        ) as Map<String, Object?>;
        expect(lock['selections'], isEmpty);
        expect(lock['operations'], isNotEmpty);
      },
    );

    test('rejects unknown native names before any managed write', () async {
      expect(
        () => PackLifecycleService(fileSystem: fs).execute(
          request(
            PackOperation.install,
            PackResourceType.skill,
            only: const ['missing'],
          ),
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('missing'),
          ),
        ),
      );
      expect(
        fs
            .directory(fs.path.join(project.path, '.agent-resource'))
            .existsSync(),
        isFalse,
      );
      expect(
        fs.directory(fs.path.join(project.path, '.agents')).existsSync(),
        isFalse,
      );
    });

    test('dry run publishes neither resources nor lock state', () async {
      final result = await PackLifecycleService(fileSystem: fs).execute(
        request(PackOperation.install, PackResourceType.skill, dryRun: true),
      );

      expect(result.outcome, 'preview');
      expect(result.dryRun, isTrue);
      expect(result.plan, isNotNull);
      expect(result.plan!.planId, startsWith('plan_v1_'));
      expect(result.plan!.source['pack'], 'local/demo');
      expect(result.plan!.resources.single.action, 'install');
      expect(
        result.plan!.resources.single.changedPaths.map((path) => path.path),
        contains('SKILL.md'),
      );
      expect(
        result.resources.single.changedPaths.map((path) => path.path),
        contains('SKILL.md'),
      );
      expect(result.resources.single.changedPaths.single.change, 'added');
      expect(
        fs
            .directory(fs.path.join(project.path, '.agent-resource'))
            .existsSync(),
        isFalse,
      );
      expect(
        fs.directory(fs.path.join(project.path, '.agents')).existsSync(),
        isFalse,
      );
    });

    test('blocked dry-run fails with a review plan and no writes', () async {
      fs
          .directory(fs.path.join(source.path, 'skills', 'reviewer', 'rules'))
          .createSync();
      final before = fs
          .directory(project.path)
          .listSync(recursive: true)
          .length;

      expect(
        () => PackLifecycleService(fileSystem: fs).execute(
          request(PackOperation.install, PackResourceType.skill, dryRun: true),
        ),
        throwsA(
          isA<MambaException>()
              .having(
                (error) => error.message,
                'message',
                allOf(
                  contains('Dry-run is blocked'),
                  contains('review plan plan_v1_'),
                  contains('blocker:'),
                  contains('rules'),
                ),
              )
              .having(
                (error) => error.exitCode,
                'exitCode',
                PackProcessStatus.invalidInput.code,
              ),
        ),
      );
      expect(
        fs.directory(project.path).listSync(recursive: true).length,
        before,
      );
      expect(
        fs
            .directory(fs.path.join(project.path, '.agent-resource'))
            .existsSync(),
        isFalse,
      );
    });

    test('requires bounded approval for an extra Skill root folder', () async {
      fs
          .directory(fs.path.join(source.path, 'skills', 'reviewer', 'rules'))
          .createSync();

      expect(
        () => PackLifecycleService(fileSystem: fs)
            .execute(request(PackOperation.install, PackResourceType.skill)),
        throwsA(isA<MambaException>()),
      );
      expect(
        fs
            .directory(fs.path.join(project.path, '.agent-resource'))
            .existsSync(),
        isFalse,
      );

      final result = await PackLifecycleService(fileSystem: fs).execute(
        request(
          PackOperation.install,
          PackResourceType.skill,
          allowFolder: const ['reviewer:rules'],
        ),
      );
      expect(result.resources.single.disposition.wireName, 'installed');
      expect(
        fs
            .directory(
              fs.path.join(
                project.path,
                '.agents',
                'skills',
                'reviewer',
                'rules',
              ),
            )
            .existsSync(),
        isTrue,
      );

      final upstream = fs.file(
        fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'),
      );
      upstream.writeAsStringSync('${upstream.readAsStringSync()}\nSecond.\n');
      final lockFile = fs.file(
        fs.path.join(project.path, '.agent-resource', 'installations.json'),
      );
      final before =
          jsonDecode(lockFile.readAsStringSync()) as Map<String, Object?>;
      for (final value in before['installations']! as List<Object?>) {
        final origin =
            (value! as Map<String, Object?>)['origin']! as Map<String, Object?>;
        origin.remove('approvedExtraFolders');
      }
      lockFile.writeAsStringSync(jsonEncode(before));
      final updated = await PackLifecycleService(fileSystem: fs)
          .execute(request(PackOperation.update, PackResourceType.skill));
      expect(updated.resources.single.disposition.wireName, 'updated');
      final lock =
          jsonDecode(lockFile.readAsStringSync()) as Map<String, Object?>;
      expect(lock['approvals'], isNotEmpty);
      expect(lock['selections'], isNotEmpty);
      expect(lock['operations'], isNotEmpty);
    });

    test('interactive install prompts for a missing Skill target', () async {
      final config = fs.file(
        fs.path.join(project.path, 'agent-resources.toml'),
      );
      config.writeAsStringSync(
        config.readAsStringSync().replaceFirst('targets = ["codex"]\n', ''),
      );
      final prompts = <String>[];
      final result =
          await PackLifecycleService.withDependencies(
            fileSystem: fs,
            prompts: PackPrompts(
              confirmation: (label) async {
                prompts.add(label);
                return true;
              },
              multiChoice: (label, choices, [defaults]) async {
                prompts.add(label);
                return [choices.indexOf('claude')];
              },
            ),
          ).execute(
            request(
              PackOperation.install,
              PackResourceType.skill,
              yes: false,
              interactive: true,
              useDefaultTarget: false,
            ),
          );

      expect(result.resources.single.disposition.wireName, 'installed');
      expect(prompts, contains(contains('Skill target')));
      expect(
        fs
            .file(
              fs.path.join(
                project.path,
                '.claude',
                'skills',
                'reviewer',
                'SKILL.md',
              ),
            )
            .existsSync(),
        isTrue,
      );
    });

    test(
      'configured extra folders drive the interactive review prompt',
      () async {
        fs
            .directory(fs.path.join(source.path, 'skills', 'reviewer', 'rules'))
            .createSync();
        final config = fs.file(
          fs.path.join(project.path, 'agent-resources.toml'),
        );
        config.writeAsStringSync('''
${config.readAsStringSync()}
[packs."local/demo".resources.skills]
[[packs."local/demo".resources.skills.overrides]]
name = "reviewer"
extra_folders = ["rules"]
''');
        final prompts = <String>[];
        final result =
            await PackLifecycleService.withDependencies(
              fileSystem: fs,
              prompts: PackPrompts(
                confirmation: (label) async {
                  prompts.add(label);
                  return true;
                },
              ),
            ).execute(
              request(
                PackOperation.install,
                PackResourceType.skill,
                yes: false,
                interactive: true,
              ),
            );

        expect(prompts, contains(contains('requests extra root folder rules')));
        expect(result.resources.single.disposition.wireName, 'installed');
        final lock = jsonDecode(
          fs
              .file(
                fs.path.join(
                  project.path,
                  '.agent-resource',
                  'installations.json',
                ),
              )
              .readAsStringSync(),
        ) as Map<String, Object?>;
        expect(
          (lock['approvals']! as List<Object?>)
              .map((value) => value! as Map<String, Object?>)
              .where((value) => value['folder'] == 'rules'),
          isNotEmpty,
        );
      },
    );

    test(
      'ordinary install replays the lock instead of advancing changed source',
      () async {
        final service = PackLifecycleService(fileSystem: fs);
        await service.execute(
          request(PackOperation.install, PackResourceType.skill),
        );
        final marker = fs.file(
          fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'),
        );
        marker.writeAsStringSync(
          '${marker.readAsStringSync()}\nUpstream edit.\n',
        );

        final replay = await service.execute(
          request(PackOperation.install, PackResourceType.skill),
        );

        expect(replay.outcome, 'no-op');
        expect(replay.resources.single.disposition.wireName, 'unchanged');
        final live = fs.file(
          fs.path.join(
            project.path,
            '.agents',
            'skills',
            'reviewer',
            'SKILL.md',
          ),
        );
        expect(live.readAsStringSync(), isNot(contains('Upstream edit.')));

        final updated = await service.execute(
          request(PackOperation.update, PackResourceType.skill),
        );
        expect(updated.resources.single.disposition.wireName, 'updated');
        expect(live.readAsStringSync(), contains('Upstream edit.'));
      },
    );

    test('target selects one same-name Skill installation', () async {
      final config = fs.file(
        fs.path.join(project.path, 'agent-resources.toml'),
      );
      config.writeAsStringSync(
        config.readAsStringSync().replaceFirst(
          'targets = ["codex"]',
          'targets = ["claude", "codex"]',
        ),
      );
      final service = PackLifecycleService(fileSystem: fs);
      await service.execute(
        request(
          PackOperation.install,
          PackResourceType.skill,
          useDefaultTarget: false,
        ),
      );
      final upstream = fs.file(
        fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'),
      );
      upstream.writeAsStringSync('${upstream.readAsStringSync()}\nUpdate.\n');

      final result = await service.execute(
        request(PackOperation.update, PackResourceType.skill, target: 'codex'),
      );

      expect(result.resources.single.disposition.wireName, 'updated');
      expect(
        fs
            .file(
              fs.path.join(
                project.path,
                '.agents',
                'skills',
                'reviewer',
                'SKILL.md',
              ),
            )
            .readAsStringSync(),
        contains('Update.'),
      );
      expect(
        fs
            .file(
              fs.path.join(
                project.path,
                '.claude',
                'skills',
                'reviewer',
                'SKILL.md',
              ),
            )
            .readAsStringSync(),
        isNot(contains('Update.')),
      );

      final rolledBack = await service.execute(
        request(
          PackOperation.rollback,
          PackResourceType.skill,
          only: const ['reviewer'],
          snapshot: result.resources.single.previousSnapshot,
          target: 'codex',
        ),
      );
      expect(rolledBack.resources.single.disposition.wireName, 'rolledBack');
      expect(
        fs
            .file(
              fs.path.join(
                project.path,
                '.agents',
                'skills',
                'reviewer',
                'SKILL.md',
              ),
            )
            .readAsStringSync(),
        isNot(contains('Update.')),
      );
    });

    test(
      'update requires an explicit whole-resource local-edit choice',
      () async {
        final service = PackLifecycleService(fileSystem: fs);
        await service.execute(
          request(PackOperation.install, PackResourceType.skill),
        );
        final upstream = fs.file(
          fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'),
        );
        upstream.writeAsStringSync(
          '${upstream.readAsStringSync()}\nUpstream edit.\n',
        );
        final live = fs.file(
          fs.path.join(
            project.path,
            '.agents',
            'skills',
            'reviewer',
            'SKILL.md',
          ),
        );
        live.writeAsStringSync('${live.readAsStringSync()}\nLocal edit.\n');

        expect(
          () => service.execute(
            request(PackOperation.update, PackResourceType.skill),
          ),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('--keep-local'),
            ),
          ),
        );
        expect(live.readAsStringSync(), contains('Local edit.'));

        final kept = await service.execute(
          request(
            PackOperation.update,
            PackResourceType.skill,
            keepLocal: const ['reviewer'],
          ),
        );
        expect(kept.resources.single.disposition.wireName, 'keptLocal');
        expect(live.readAsStringSync(), contains('Local edit.'));
        expect(live.readAsStringSync(), isNot(contains('Upstream edit.')));
      },
    );

    test(
      'replace-local preserves edited bytes before publishing upstream',
      () async {
        final service = PackLifecycleService(fileSystem: fs);
        await service.execute(
          request(PackOperation.install, PackResourceType.skill),
        );
        final upstream = fs.file(
          fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'),
        );
        upstream.writeAsStringSync(
          '${upstream.readAsStringSync()}\nUpstream edit.\n',
        );
        final live = fs.file(
          fs.path.join(
            project.path,
            '.agents',
            'skills',
            'reviewer',
            'SKILL.md',
          ),
        );
        live.writeAsStringSync('${live.readAsStringSync()}\nLocal edit.\n');

        final result = await service.execute(
          request(
            PackOperation.update,
            PackResourceType.skill,
            replaceLocal: const ['reviewer'],
          ),
        );

        expect(result.resources.single.disposition.wireName, 'updated');
        expect(live.readAsStringSync(), contains('Upstream edit.'));
        expect(live.readAsStringSync(), isNot(contains('Local edit.')));
        final lock = jsonDecode(
          fs
              .file(
                fs.path.join(
                  project.path,
                  '.agent-resource',
                  'installations.json',
                ),
              )
              .readAsStringSync(),
        ) as Map<String, Object?>;
        final installation =
            (lock['installations']! as List<Object?>).single!
                as Map<String, Object?>;
        final backupIds = installation['backupIds']! as List<Object?>;
        expect(backupIds, hasLength(1));
        final backup = fs.file(
          fs.path.join(
            project.path,
            '.agent-resource',
            'backups',
            backupIds.single! as String,
            'artifact',
            'SKILL.md',
          ),
        );
        expect(backup.readAsStringSync(), contains('Local edit.'));
      },
    );

    test('canonical replace-local preserves edits before updating', () async {
      final service = PackLifecycleService(fileSystem: fs);
      await service.execute(
        request(
          PackOperation.install,
          PackResourceType.skill,
          method: 'canonical',
        ),
      );
      final upstream = fs.file(
        fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'),
      );
      upstream.writeAsStringSync('${upstream.readAsStringSync()}\nUpstream.\n');
      final live = fs.file(
        fs.path.join(project.path, '.agents', 'skills', 'reviewer', 'SKILL.md'),
      );
      live.writeAsStringSync('${live.readAsStringSync()}\nLocal edit.\n');

      final result = await service.execute(
        request(
          PackOperation.update,
          PackResourceType.skill,
          replaceLocal: const ['reviewer'],
        ),
      );

      expect(result.resources.single.disposition.wireName, 'updated');
      expect(live.readAsStringSync(), contains('Upstream.'));
      expect(live.readAsStringSync(), isNot(contains('Local edit.')));
      final lock = jsonDecode(
        fs
            .file(
              fs.path.join(
                project.path,
                '.agent-resource',
                'installations.json',
              ),
            )
            .readAsStringSync(),
      ) as Map<String, Object?>;
      expect(
        (lock['snapshots']! as List<Object?>).any(
          (value) =>
              (value! as Map<String, Object?>)['retentionClass'] == 'localEdit',
        ),
        isTrue,
      );

      live.writeAsStringSync('${live.readAsStringSync()}\nRollback edit.\n');
      final rolledBack = await service.execute(
        request(
          PackOperation.rollback,
          PackResourceType.skill,
          only: const ['reviewer'],
          snapshot: result.resources.single.previousSnapshot,
          replaceLocal: const ['reviewer'],
        ),
      );
      expect(rolledBack.resources.single.disposition.wireName, 'rolledBack');
      expect(live.readAsStringSync(), isNot(contains('Upstream.')));
      expect(live.readAsStringSync(), isNot(contains('Rollback edit.')));
    });

    test(
      'changed source configuration requires reviewed source change',
      () async {
        final service = PackLifecycleService(fileSystem: fs);
        await service.execute(
          request(PackOperation.install, PackResourceType.skill),
        );
        final other = fs.directory(fs.path.join(sandbox.path, 'other'))
          ..createSync();
        for (final entity in source.listSync(recursive: true)) {
          final relative = fs.path.relative(entity.path, from: source.path);
          final destination = fs.path.join(other.path, relative);
          if (entity is fslib.Directory) {
            fs.directory(destination).createSync(recursive: true);
          } else if (entity is fslib.File) {
            fs.file(destination)
              ..createSync(recursive: true)
              ..writeAsBytesSync(entity.readAsBytesSync());
          }
        }
        final config = fs.file(
          fs.path.join(project.path, 'agent-resources.toml'),
        );
        config.writeAsStringSync(
          config.readAsStringSync().replaceFirst(
            'path = "../source"',
            'path = "../other"',
          ),
        );

        expect(
          () => service.execute(
            request(PackOperation.install, PackResourceType.skill),
          ),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('source change'),
            ),
          ),
        );
      },
    );

    test('mixed source change preserves an empty public only filter', () async {
      final service = PackLifecycleService(fileSystem: fs);
      await service.execute(
        request(
          PackOperation.install,
          PackResourceType.skill,
          resourceTypes: packDefaultResourceTypes,
        ),
      );
      final other = fs.directory(fs.path.join(sandbox.path, 'other'))
        ..createSync();
      for (final entity in source.listSync(recursive: true)) {
        final relative = fs.path.relative(entity.path, from: source.path);
        final destination = fs.path.join(other.path, relative);
        if (entity is fslib.Directory) {
          fs.directory(destination).createSync(recursive: true);
        } else if (entity is fslib.File) {
          fs.file(destination)
            ..createSync(recursive: true)
            ..writeAsBytesSync(entity.readAsBytesSync());
        }
      }
      final config = fs.file(
        fs.path.join(project.path, 'agent-resources.toml'),
      );
      config.writeAsStringSync('''
${config.readAsStringSync()}
[packs."local/other".source]
kind = "local"
path = "../other"
[packs."local/other".update]
track = { kind = "local" }
''');

      final result = await service.execute(
        request(
          PackOperation.sourceChange,
          PackResourceType.skill,
          resourceTypes: packDefaultResourceTypes,
          to: 'local/other',
          skipNew: true,
        ),
      );

      expect(result.operation, 'pack.source.change');
      expect(result.resources, hasLength(2));
      expect(
        result.resources.map((resource) => resource.type),
        containsAll(['skill', 'agent']),
      );
    });

    test('source associate binds a matching adopted installation', () async {
      final destination = fs.directory(
        fs.path.join(project.path, '.agents', 'skills', 'reviewer'),
      )..createSync(recursive: true);
      final adoptedSource = fs.path.join(source.path, 'skills', 'reviewer');
      for (final entity
          in fs.directory(adoptedSource).listSync(recursive: true)) {
        if (entity is! fslib.File) continue;
        final relative = fs.path.relative(entity.path, from: adoptedSource);
        fs.file(fs.path.join(destination.path, relative))
          ..createSync(recursive: true)
          ..writeAsBytesSync(entity.readAsBytesSync());
      }
      final options = LifecycleOptions(
        processWorkingDirectory: project.path,
        scope: LifecycleScope.project,
        projectRoot: project.path,
        home: home.path,
        approved: true,
      );
      await SkillLifecycleService(fileSystem: fs).adopt(
        SkillInstallInput(
          options: options,
          source: destination.path,
          destination: SkillDestination.shared,
        ),
      );

      final lockFile = fs.file(
        fs.path.join(project.path, '.agent-resource', 'installations.json'),
      );
      final beforePreview = lockFile.readAsBytesSync();
      final preview = await PackLifecycleService(fileSystem: fs).execute(
        request(
          PackOperation.sourceAssociate,
          PackResourceType.skill,
          only: const ['reviewer'],
          dryRun: true,
        ),
      );

      expect(preview.outcome, 'preview');
      expect(lockFile.readAsBytesSync(), beforePreview);

      final result = await PackLifecycleService(fileSystem: fs).execute(
        request(
          PackOperation.sourceAssociate,
          PackResourceType.skill,
          only: const ['reviewer'],
        ),
      );

      expect(result.resources.single.disposition.wireName, 'updated');
      final lock =
          jsonDecode(lockFile.readAsStringSync()) as Map<String, Object?>;
      final installation =
          (lock['installations']! as List<Object?>).single!
              as Map<String, Object?>;
      expect(
        (installation['origin']! as Map<String, Object?>)['packKey'],
        'local/demo',
      );
    });

    test('recovery failure stops removals and preserves its status', () async {
      final writer = fs.directory(fs.path.join(source.path, 'skills', 'writer'))
        ..createSync(recursive: true);
      fs.file(fs.path.join(writer.path, 'SKILL.md')).writeAsStringSync('''---
name: writer
description: Writes docs.
---
# Writer
''');
      final catalog = fs.file(
        fs.path.join(source.path, 'agent-resources.toml'),
      );
      catalog.writeAsStringSync(
        '${catalog.readAsStringSync()}\n'
        '[[catalog.skills]]\npath = "skills/writer"\n',
      );
      await PackLifecycleService(fileSystem: fs)
          .execute(request(PackOperation.install, PackResourceType.skill));
      final upstream = fs.file(
        fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'),
      );
      upstream.writeAsStringSync('${upstream.readAsStringSync()}\nUpdate.\n');
      writer.deleteSync(recursive: true);
      catalog.writeAsStringSync(
        catalog.readAsStringSync().replaceFirst(
          '\n[[catalog.skills]]\npath = "skills/writer"\n',
          '',
        ),
      );
      final service = PackLifecycleService.withDependencies(
        fileSystem: fs,
        state: LifecycleStateService(io: _RecoveryRequiredIO()),
      );

      await expectLater(
        () => service.execute(
          request(
            PackOperation.update,
            PackResourceType.skill,
            approveRemoval: const ['writer'],
          ),
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exitCode',
            PackProcessStatus.recoveryRequired.code,
          ),
        ),
      );
      expect(
        fs
            .file(
              fs.path.join(
                project.path,
                '.agents',
                'skills',
                'writer',
                'SKILL.md',
              ),
            )
            .existsSync(),
        isTrue,
      );
    });

    test('rollback restores one stable Recorded snapshot ref', () async {
      final service = PackLifecycleService(fileSystem: fs);
      final installed = await service.execute(
        request(PackOperation.install, PackResourceType.skill),
      );
      final firstRef = installed.resources.single.snapshot!;
      final upstream = fs.file(
        fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'),
      );
      upstream.writeAsStringSync(
        '${upstream.readAsStringSync()}\nVersion two.\n',
      );
      final updated = await service.execute(
        request(PackOperation.update, PackResourceType.skill),
      );
      expect(updated.resources.single.snapshot, isNot(firstRef));

      final rolledBack = await service.execute(
        request(
          PackOperation.rollback,
          PackResourceType.skill,
          only: const ['reviewer'],
          snapshot: firstRef,
        ),
      );

      expect(rolledBack.resources.single.disposition.wireName, 'rolledBack');
      expect(rolledBack.resources.single.snapshot, firstRef);
      expect(rolledBack.plan!.resources.single.action, 'rollback');
      expect(
        rolledBack.plan!.resources.single.changedPaths.map((path) => path.path),
        contains('SKILL.md'),
      );
      expect(
        fs
            .file(
              fs.path.join(
                project.path,
                '.agents',
                'skills',
                'reviewer',
                'SKILL.md',
              ),
            )
            .readAsStringSync(),
        isNot(contains('Version two.')),
      );
      final lock = jsonDecode(
        fs
            .file(
              fs.path.join(
                project.path,
                '.agent-resource',
                'installations.json',
              ),
            )
            .readAsStringSync(),
      ) as Map<String, Object?>;
      final snapshots = lock['snapshots']! as List<Object?>;
      expect(snapshots, hasLength(2));
      final current = snapshots
          .map((value) => value! as Map<String, Object?>)
          .singleWhere((snapshot) => snapshot['noncurrentAt'] == null);
      expect(current['ref'], firstRef);
    });

    test(
      'a removed resource can be reinstalled with a fresh identity',
      () async {
        final service = PackLifecycleService(fileSystem: fs);
        final installed = await service.execute(
          request(PackOperation.install, PackResourceType.skill),
        );
        final firstLock = jsonDecode(
          fs
              .file(
                fs.path.join(
                  project.path,
                  '.agent-resource',
                  'installations.json',
                ),
              )
              .readAsStringSync(),
        ) as Map<String, Object?>;
        final original =
            ((firstLock['installations']! as List<Object?>).single!
                as Map<String, Object?>)['installationId'];
        await service.execute(
          request(
            PackOperation.remove,
            PackResourceType.skill,
            only: const ['reviewer'],
          ),
        );

        final reinstalled = await service.execute(
          request(PackOperation.install, PackResourceType.skill),
        );

        expect(reinstalled.resources.single.disposition.wireName, 'installed');
        final lock = jsonDecode(
          fs
              .file(
                fs.path.join(
                  project.path,
                  '.agent-resource',
                  'installations.json',
                ),
              )
              .readAsStringSync(),
        ) as Map<String, Object?>;
        final live = (lock['installations']! as List<Object?>)
            .map((value) => value! as Map<String, Object?>)
            .singleWhere((record) => record['lifecycle'] == 'live');
        expect(live['installationId'], isNot(original));
        expect(
          fs
              .file(
                fs.path.join(
                  project.path,
                  '.agents',
                  'skills',
                  'reviewer',
                  'SKILL.md',
                ),
              )
              .existsSync(),
          isTrue,
        );
        expect(installed.resources.single.disposition.wireName, 'installed');
      },
    );

    test(
      'new resources stay unselected until --only requests inclusion',
      () async {
        final service = PackLifecycleService(fileSystem: fs);
        await service.execute(
          request(PackOperation.install, PackResourceType.skill),
        );
        final second = fs.directory(
          fs.path.join(source.path, 'skills', 'writer'),
        )..createSync(recursive: true);
        fs.file(fs.path.join(second.path, 'SKILL.md')).writeAsStringSync('''---
name: writer
description: Writes docs.
---
# Writer
''');
        final catalog = fs.file(
          fs.path.join(source.path, 'agent-resources.toml'),
        );
        catalog.writeAsStringSync(
          '${catalog.readAsStringSync()}\n'
          '[[catalog.skills]]\npath = "skills/writer"\n',
        );

        final ordinary = await service.execute(
          request(PackOperation.update, PackResourceType.skill),
        );
        expect(
          ordinary.resources
              .singleWhere((result) => result.name == 'writer')
              .disposition
              .wireName,
          'observed',
        );
        expect(
          ordinary.warnings.map((warning) => warning.id),
          contains('new-resource-unselected'),
        );
        expect(
          fs
              .directory(
                fs.path.join(project.path, '.agents', 'skills', 'writer'),
              )
              .existsSync(),
          isFalse,
        );

        final selected = await service.execute(
          request(
            PackOperation.update,
            PackResourceType.skill,
            only: const ['writer'],
          ),
        );
        expect(selected.resources.single.disposition.wireName, 'installed');
        expect(
          fs
              .file(
                fs.path.join(
                  project.path,
                  '.agents',
                  'skills',
                  'writer',
                  'SKILL.md',
                ),
              )
              .existsSync(),
          isTrue,
        );

        final next = await service.execute(
          request(PackOperation.update, PackResourceType.skill),
        );
        expect(
          next.resources
              .singleWhere((result) => result.name == 'writer')
              .disposition
              .wireName,
          'unchanged',
        );
      },
    );

    test('cancelling review does not persist a declined addition', () async {
      final service = PackLifecycleService.withDependencies(
        fileSystem: fs,
        prompts: PackPrompts(confirmation: (label) async => false),
      );
      await service.execute(
        request(PackOperation.install, PackResourceType.skill),
      );
      final second = fs.directory(fs.path.join(source.path, 'skills', 'writer'))
        ..createSync(recursive: true);
      fs.file(fs.path.join(second.path, 'SKILL.md')).writeAsStringSync('''---
name: writer
description: Writes docs.
---
# Writer
''');
      final catalog = fs.file(
        fs.path.join(source.path, 'agent-resources.toml'),
      );
      catalog.writeAsStringSync(
        '${catalog.readAsStringSync()}\n'
        '[[catalog.skills]]\npath = "skills/writer"\n',
      );
      final lockFile = fs.file(
        fs.path.join(project.path, '.agent-resource', 'installations.json'),
      );
      final beforeReview = lockFile.readAsBytesSync();

      await expectLater(
        () => service.execute(
          request(
            PackOperation.update,
            PackResourceType.skill,
            yes: false,
            interactive: true,
          ),
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exitCode',
            PackProcessStatus.cancelled.code,
          ),
        ),
      );
      expect(lockFile.readAsBytesSync(), beforeReview);
    });

    test(
      'cleanup protects current and prunes expired history visibly',
      () async {
        final service = PackLifecycleService(fileSystem: fs);
        final installed = await service.execute(
          request(PackOperation.install, PackResourceType.skill),
        );
        final firstRef = installed.resources.single.snapshot!;
        final upstream = fs.file(
          fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'),
        );
        upstream.writeAsStringSync('${upstream.readAsStringSync()}\nSecond.\n');
        await service.execute(
          request(PackOperation.update, PackResourceType.skill),
        );
        final lockFile = fs.file(
          fs.path.join(project.path, '.agent-resource', 'installations.json'),
        );
        final lock =
            jsonDecode(lockFile.readAsStringSync()) as Map<String, Object?>;
        final snapshots = lock['snapshots']! as List<Object?>;
        final oldSnapshot = snapshots
            .map((value) => value! as Map<String, Object?>)
            .singleWhere((snapshot) => snapshot['ref'] == firstRef);
        oldSnapshot['noncurrentAt'] = DateTime.now()
            .toUtc()
            .subtract(const Duration(days: 100))
            .toIso8601String();
        lockFile.writeAsStringSync(jsonEncode(lock));

        final preview = await service.execute(
          request(PackOperation.cleanup, PackResourceType.skill, dryRun: true),
        );
        expect(preview.outcome, 'preview');
        expect(
          (preview.source['prunedSnapshotRefs']! as List<Object?>),
          contains(firstRef),
        );
        final artifact = fs.directory(
          fs.path.join(
            project.path,
            '.agent-resource',
            'snapshots',
            oldSnapshot['contentDigest']! as String,
            'artifact',
          ),
        );
        expect(artifact.existsSync(), isTrue);

        final cleaned = await service.execute(
          request(PackOperation.cleanup, PackResourceType.skill),
        );
        expect(cleaned.outcome, 'completed');
        expect(cleaned.plan!.cleanupRefs, contains(firstRef));
        expect(artifact.existsSync(), isFalse);
        final after =
            jsonDecode(lockFile.readAsStringSync()) as Map<String, Object?>;
        final pruned = (after['snapshots']! as List<Object?>)
            .map((value) => value! as Map<String, Object?>)
            .singleWhere((snapshot) => snapshot['ref'] == firstRef);
        expect(pruned['contentAvailable'], isFalse);

        final current = (after['snapshots']! as List<Object?>)
            .map((value) => value! as Map<String, Object?>)
            .singleWhere((snapshot) => snapshot['noncurrentAt'] == null);
        expect(current['ref'], isNot(firstRef));
      },
    );

    test('local-edit backups require explicit cleanup selection', () async {
      final service = PackLifecycleService(fileSystem: fs);
      await service.execute(
        request(PackOperation.install, PackResourceType.skill),
      );
      final upstream = fs.file(
        fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'),
      );
      upstream.writeAsStringSync('${upstream.readAsStringSync()}\nSecond.\n');
      final live = fs.file(
        fs.path.join(project.path, '.agents', 'skills', 'reviewer', 'SKILL.md'),
      );
      live.writeAsStringSync('${live.readAsStringSync()}\nLocal.\n');
      await service.execute(
        request(
          PackOperation.update,
          PackResourceType.skill,
          replaceLocal: const ['reviewer'],
        ),
      );
      final lockFile = fs.file(
        fs.path.join(project.path, '.agent-resource', 'installations.json'),
      );
      final lock =
          jsonDecode(lockFile.readAsStringSync()) as Map<String, Object?>;
      final edited = (lock['snapshots']! as List<Object?>)
          .map((value) => value! as Map<String, Object?>)
          .singleWhere((snapshot) => snapshot['retentionClass'] == 'localEdit');
      edited['noncurrentAt'] = DateTime.now()
          .toUtc()
          .subtract(const Duration(days: 1000))
          .toIso8601String();
      lockFile.writeAsStringSync(jsonEncode(lock));

      final ordinary = await service.execute(
        request(PackOperation.cleanup, PackResourceType.skill),
      );
      expect(ordinary.outcome, 'no-op');
      expect(ordinary.warnings, isEmpty);

      final explicit = await service.execute(
        request(
          PackOperation.cleanup,
          PackResourceType.skill,
          localEdits: true,
        ),
      );
      expect(explicit.outcome, 'completed');
      expect(explicit.warnings.single.id, 'local-edit-cleanup');
      expect(
        (explicit.source['prunedSnapshotRefs']! as List<Object?>),
        contains(edited['ref']),
      );
    });

    group('admission selection', () {
      void addBrokenSkill() {
        fs
            .file(fs.path.join(source.path, 'agent-resources.toml'))
            .writeAsStringSync('''
schema_version = 1
[[catalog.skills]]
path = "skills/reviewer"
[[catalog.skills]]
path = "skills/broken"
[[catalog.agents]]
path = "agents/reviewer.md"
profile = "claude"
''');
        final broken = fs.directory(
          fs.path.join(source.path, 'skills', 'broken'),
        )..createSync(recursive: true);
        fs.file(fs.path.join(broken.path, 'SKILL.md')).writeAsStringSync('''---
name: broken
description: Broken skill.
---
Body.
''');
        fs
            .file(fs.path.join(broken.path, 'template.sh'))
            .writeAsStringSync('#!/bin/sh\n');
      }

      test('an unselected admission failure does not block install', () async {
        addBrokenSkill();
        final result = await PackLifecycleService(fileSystem: fs).execute(
          request(
            PackOperation.install,
            PackResourceType.skill,
            only: ['reviewer'],
          ),
        );
        expect(result.outcome, isNot('failed'));
        expect(
          fs
              .file(
                fs.path.join(
                  project.path,
                  '.agents',
                  'skills',
                  'reviewer',
                  'SKILL.md',
                ),
              )
              .existsSync(),
          isTrue,
        );
      });

      test('a selected admission failure is reported', () async {
        addBrokenSkill();
        await expectLater(
          PackLifecycleService(fileSystem: fs).execute(
            request(
              PackOperation.install,
              PackResourceType.skill,
              only: ['broken'],
            ),
          ),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('loose Skill root file'),
            ),
          ),
        );
      });
    });

    group('ad-hoc remote sources', () {
      test('catalog-less Agent discovery resolves --only names', () async {
        final agentSource = fs.directory(
          fs.path.join(sandbox.path, 'agent-source'),
        )..createSync();
        fs
            .file(fs.path.join(agentSource.path, 'agents', 'reviewer.md'))
            .createSync(recursive: true);
        fs
            .file(fs.path.join(agentSource.path, 'agents', 'reviewer.md'))
            .writeAsStringSync('''---
name: reviewer
description: Reviews code.
---
Review changes.
''');
        final remote = PackLifecycleRequest(
          operation: PackOperation.install,
          resourceType: PackResourceType.agent,
          resourceTypes: const [],
          pack: agentSource.path,
          processWorkingDirectory: sandbox.path,
          environment: {
            'HOME': home.path,
            'USERPROFILE': home.path,
            'APPDATA': fs.path.join(home.path, 'AppData', 'Roaming'),
            'LOCALAPPDATA': fs.path.join(home.path, 'AppData', 'Local'),
          },
          scope: LifecycleScope.project,
          cwd: project.path,
          projectRoot: project.path,
          home: home.path,
          only: const ['reviewer'],
          target: 'claude',
          dryRun: false,
          yes: true,
        );
        final result = await PackLifecycleService(fileSystem: fs)
            .execute(remote);
        expect(result.outcome, isNot('failed'));
        expect(result.resources.single.name, 'reviewer');
      });

      test(
        'owner/repository resolves past pack lookup to acquisition',
        () async {
          final remote = PackLifecycleRequest(
            operation: PackOperation.install,
            resourceType: PackResourceType.skill,
            resourceTypes: const [],
            pack: 'owner/repo',
            processWorkingDirectory: sandbox.path,
            environment: {
              'HOME': home.path,
              'USERPROFILE': home.path,
              'APPDATA': fs.path.join(home.path, 'AppData', 'Roaming'),
              'LOCALAPPDATA': fs.path.join(home.path, 'AppData', 'Local'),
            },
            scope: LifecycleScope.project,
            cwd: project.path,
            projectRoot: project.path,
            home: home.path,
            method: 'copy',
            target: 'codex',
            dryRun: false,
            yes: true,
          );
          await expectLater(
            PackLifecycleService(fileSystem: fs).execute(remote),
            throwsA(
              isA<MambaException>().having(
                (error) => error.message,
                'message',
                isNot(contains('No configured pack or source matches')),
              ),
            ),
          );
        },
      );
    });
  });

  group('PackLifecycleService host links', () {
    late Directory sandbox;
    late Directory project;
    late Directory home;
    late Directory source;

    setUp(() {
      sandbox = Directory(createTrustedTempPathSync('pack-host-link-'));
      project = Directory(p.join(sandbox.path, 'project'))..createSync();
      home = Directory(p.join(sandbox.path, 'home'))..createSync();
      source = Directory(p.join(sandbox.path, 'source'))..createSync();
      File(p.join(source.path, 'agent-resources.toml')).writeAsStringSync('''
schema_version = 1
[[catalog.skills]]
path = "skills/reviewer"
''');
      File(p.join(source.path, 'skills', 'reviewer', 'SKILL.md'))
        ..createSync(recursive: true)
        ..writeAsStringSync('''---
name: reviewer
description: Reviews code.
---
# Reviewer
''');
      File(p.join(project.path, 'agent-resources.toml')).writeAsStringSync('''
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
    });

    tearDown(() {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });

    PackLifecycleRequest request(
      PackOperation operation,
      PackResourceType type, {
      List<String> only = const [],
      String? snapshot,
      String? method,
      String? target,
      bool useDefaultTarget = true,
      LifecycleScope scope = LifecycleScope.project,
      String? geminiDir,
    }) => PackLifecycleRequest(
      operation: operation,
      resourceType: type,
      pack: 'local/demo',
      processWorkingDirectory: sandbox.path,
      environment: {
        'HOME': home.path,
        'USERPROFILE': home.path,
        'APPDATA': p.join(home.path, 'AppData', 'Roaming'),
        'LOCALAPPDATA': p.join(home.path, 'AppData', 'Local'),
        'CODEX_HOME': p.join(sandbox.path, 'codex'),
        'PI_CODING_AGENT_DIR': p.join(sandbox.path, 'pi'),
      },
      scope: scope,
      geminiDir: geminiDir,
      configPath: scope == LifecycleScope.user
          ? p.join(project.path, 'agent-resources.toml')
          : null,
      cwd: project.path,
      projectRoot: project.path,
      home: home.path,
      only: only,
      method: method ?? 'copy',
      target: useDefaultTarget ? target ?? 'codex' : target,
      snapshot: snapshot,
      yes: true,
    );

    for (final target in ['codex', 'shared']) {
      for (final method in ['copy', 'source-link']) {
        test(
          'user $target pack $method installs and removes from shared storage',
          () async {
            final service = PackLifecycleService();
            final installed = await service.execute(
              request(
                PackOperation.install,
                PackResourceType.skill,
                scope: LifecycleScope.user,
                method: method,
                target: target,
              ),
            );
            expect(
              installed.resources.single.disposition.wireName,
              'installed',
            );
            final nativeFile = File(
              p.join(home.path, '.agents', 'skills', 'reviewer', 'SKILL.md'),
            );
            expect(nativeFile.existsSync(), isTrue);

            final removed = await service.execute(
              request(
                PackOperation.remove,
                PackResourceType.skill,
                scope: LifecycleScope.user,
                only: const ['reviewer'],
              ),
            );
            expect(removed.resources.single.disposition.wireName, 'removed');
            expect(nativeFile.existsSync(), isFalse);
            expect(
              File(p.join(source.path, 'skills', 'reviewer', 'SKILL.md'))
                  .existsSync(),
              isTrue,
            );
          },
        );
      }
    }

    test('user canonical Antigravity pack installs and removes its native exposure', () async {
      final service = PackLifecycleService();
      final gemini = p.join(sandbox.path, 'gemini');
      final installed = await service.execute(
        request(
          PackOperation.install,
          PackResourceType.skill,
          scope: LifecycleScope.user,
          geminiDir: gemini,
          method: 'canonical',
          target: 'antigravity',
        ),
      );
      expect(installed.resources.single.disposition.wireName, 'installed');
      final canonical = p.join(home.path, '.agents', 'skills', 'reviewer');
      final exposure = Link(p.join(gemini, 'config', 'skills', 'reviewer'));
      expect(exposure.existsSync(), isTrue);
      expect(exposure.targetSync(), canonical);
      expect(File(p.join(exposure.path, 'SKILL.md')).existsSync(), isTrue);

      final removed = await service.execute(
        request(
          PackOperation.remove,
          PackResourceType.skill,
          scope: LifecycleScope.user,
          geminiDir: gemini,
          only: const ['reviewer'],
        ),
      );
      expect(removed.resources.single.disposition.wireName, 'removed');
      expect(exposure.existsSync(), isFalse);
      expect(Directory(canonical).existsSync(), isFalse);
    });

    test(
      'canonical rollback restores historical exposures and consumers',
      () async {
        final service = PackLifecycleService();
        final installed = await service.execute(
          request(
            PackOperation.install,
            PackResourceType.skill,
            method: 'canonical',
            target: 'claude',
          ),
        );
        final firstRef = installed.resources.single.snapshot!;
        final exposure = Link(
          p.join(project.path, '.claude', 'skills', 'reviewer'),
        );
        expect(exposure.existsSync(), isTrue);
        final lockFile = File(
          p.join(project.path, '.agent-resource', 'installations.json'),
        );
        final lock =
            jsonDecode(lockFile.readAsStringSync()) as Map<String, Object?>;
        final id =
            (lock['installations']! as List<Object?>)
                    .map((value) => value! as Map<String, Object?>)
                    .singleWhere(
                      (record) => record['artifactKind'] == 'skill-canonical',
                    )['installationId']!
                as String;
        await SkillLifecycleService().remove(
          LifecycleIdInput(
            options: LifecycleOptions(
              processWorkingDirectory: project.path,
              scope: LifecycleScope.project,
              projectRoot: project.path,
              home: home.path,
              approved: true,
            ),
            id: id,
          ),
          target: SkillHarness.claude,
        );
        expect(exposure.existsSync(), isFalse);

        final rolledBack = await service.execute(
          request(
            PackOperation.rollback,
            PackResourceType.skill,
            only: const ['reviewer'],
            snapshot: firstRef,
            useDefaultTarget: false,
          ),
        );

        expect(rolledBack.resources.single.disposition.wireName, 'rolledBack');
        expect(exposure.existsSync(), isTrue);
        expect(File(p.join(exposure.path, 'SKILL.md')).existsSync(), isTrue);
        final after =
            jsonDecode(lockFile.readAsStringSync()) as Map<String, Object?>;
        final canonical = (after['installations']! as List<Object?>)
            .map((value) => value! as Map<String, Object?>)
            .singleWhere(
              (record) => record['artifactKind'] == 'skill-canonical',
            );
        expect(canonical['knownConsumers'], contains('claude'));
      },
    );

    test('source-link rollback restores only the recorded link', () async {
      final service = PackLifecycleService();
      final installed = await service.execute(
        request(
          PackOperation.install,
          PackResourceType.skill,
          method: 'source-link',
        ),
      );
      final firstRef = installed.resources.single.snapshot!;
      final link = Link(p.join(project.path, '.agents', 'skills', 'reviewer'));
      final originalTarget = link.targetSync();
      final target = File(
        p.join(source.path, 'skills', 'reviewer', 'SKILL.md'),
      );
      target.writeAsStringSync(
        '${target.readAsStringSync()}\nEdited target.\n',
      );

      final rolledBack = await service.execute(
        request(
          PackOperation.rollback,
          PackResourceType.skill,
          method: 'source-link',
          only: const ['reviewer'],
          snapshot: firstRef,
        ),
      );

      expect(rolledBack.resources.single.disposition.wireName, 'rolledBack');
      expect(rolledBack.resources.single.linkOnly, isTrue);
      expect(link.targetSync(), originalTarget);
      expect(target.readAsStringSync(), contains('Edited target.'));
    });
  }, tags: ['host-integration']);

  group('PackLifecycleService releases (memory filesystem)', () {
    late fslib.FileSystem fs;
    late fslib.Directory sandbox;
    late fslib.Directory project;
    late fslib.Directory home;
    late fslib.Directory source;

    setUp(() {
      fs = MemoryFileSystem(style: FileSystemStyle.posix);
      sandbox = fs.directory('/sandbox')..createSync();
      project = fs.directory(fs.path.join(sandbox.path, 'project'))
        ..createSync();
      home = fs.directory(fs.path.join(sandbox.path, 'home'))..createSync();
      source = fs.directory(fs.path.join(sandbox.path, 'source'))..createSync();
      fs
          .file(fs.path.join(source.path, 'agent-resources.toml'))
          .writeAsStringSync('''
schema_version = 1
[[catalog.skills]]
path = "skills/reviewer"
''');
      final skill = fs.directory(
        fs.path.join(source.path, 'skills', 'reviewer'),
      )..createSync(recursive: true);
      fs.file(fs.path.join(skill.path, 'SKILL.md')).writeAsStringSync('''---
name: reviewer
description: Reviews code.
---
# Reviewer
''');
      fs
          .file(fs.path.join(project.path, 'agent-resources.toml'))
          .writeAsStringSync('''
schema_version = 1
[cli.install]
targets = ["codex"]
skill_method = "copy"
[packs."owner/demo".source]
kind = "github"
repository = "owner/demo"
[packs."owner/demo".update]
track = { kind = "release", artifact = "archive" }
''');
    });

    tearDown(() {
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });

    PackLifecycleRequest request({
      String pack = 'owner/demo',
      String? release,
      PackOperation operation = PackOperation.install,
      String? bump,
      bool includePrerelease = false,
      bool savePolicy = false,
      bool yes = true,
      bool interactive = false,
      bool noSave = false,
      List<PackResourceType> resourceTypes = const [],
    }) => PackLifecycleRequest(
      operation: operation,
      resourceType: PackResourceType.skill,
      resourceTypes: resourceTypes,
      pack: pack,
      processWorkingDirectory: project.path,
      environment: {
        'HOME': home.path,
        'USERPROFILE': home.path,
        'APPDATA': fs.path.join(home.path, 'AppData', 'Roaming'),
      },
      scope: LifecycleScope.project,
      cwd: project.path,
      projectRoot: project.path,
      home: home.path,
      release: release,
      bump: bump,
      includePrerelease: includePrerelease,
      savePolicy: savePolicy,
      noSave: noSave,
      yes: yes,
      interactive: interactive,
    );

    test('first release install requires an exact literal tag', () async {
      expect(
        () => PackLifecycleService.withDependencies(
          fileSystem: fs,
          acquisition: _LocalAcquisition(source.path, fileSystem: fs),
          releaseResolver: _FakeReleases(),
        ).execute(request()),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('exact literal tag'),
          ),
        ),
      );
    });

    test('records provider, release, and source evidence separately', () async {
      final result = await PackLifecycleService.withDependencies(
        fileSystem: fs,
        acquisition: _LocalAcquisition(source.path, fileSystem: fs),
        releaseResolver: _FakeReleases(),
      ).execute(request(release: 'v1.2.0'));

      expect(result.resources.single.disposition.wireName, 'installed');
      final lock = jsonDecode(
        fs
            .file(
              fs.path.join(
                project.path,
                '.agent-resource',
                'installations.json',
              ),
            )
            .readAsStringSync(),
      ) as Map<String, Object?>;
      final installation =
          (lock['installations']! as List<Object?>).single!
              as Map<String, Object?>;
      final origin = installation['origin']! as Map<String, Object?>;
      expect(origin['provider'], {'host': 'github.com', 'repositoryId': 42});
      expect(
        (origin['release']! as Map<String, Object?>)['literalTag'],
        'v1.2.0',
      );
      expect(
        (origin['release']! as Map<String, Object?>)['commit'],
        '0123456789012345678901234567890123456789',
      );
      expect((origin['source']! as Map<String, Object?>)['kind'], 'local');
    });

    test('records the verified enterprise provider host', () async {
      final config = fs.file(
        fs.path.join(project.path, 'agent-resources.toml'),
      );
      config.writeAsStringSync(
        config
            .readAsStringSync()
            .replaceAll(
              'packs."owner/demo"',
              'packs."github.example.test/owner/demo"',
            )
            .replaceFirst(
              'repository = "owner/demo"',
              'repository = "owner/demo"\nhost = "github.example.test"',
            ),
      );
      await PackLifecycleService.withDependencies(
        fileSystem: fs,
        acquisition: _LocalAcquisition(source.path, fileSystem: fs),
        releaseResolver: _FakeReleases(host: 'github.example.test'),
      ).execute(
        request(pack: 'github.example.test/owner/demo', release: 'v1.2.0'),
      );

      final lock = jsonDecode(
        fs
            .file(
              fs.path.join(
                project.path,
                '.agent-resource',
                'installations.json',
              ),
            )
            .readAsStringSync(),
      ) as Map<String, Object?>;
      final installation =
          (lock['installations']! as List<Object?>).single!
              as Map<String, Object?>;
      final origin = installation['origin']! as Map<String, Object?>;
      expect(origin['provider'], {
        'host': 'github.example.test',
        'repositoryId': 42,
      });
    });

    test('typed requests preserve save-policy conflicts', () async {
      await expectLater(
        PackLifecycleService.withDependencies(
          fileSystem: fs,
          acquisition: _LocalAcquisition(source.path, fileSystem: fs),
          releaseResolver: _FakeReleases(),
        ).execute(
          request(
            operation: PackOperation.update,
            bump: 'minor',
            savePolicy: true,
            noSave: true,
            resourceTypes: const [PackResourceType.skill],
          ),
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('--no-save and --save-policy'),
          ),
        ),
      );
    });

    test('release update requires an explicit or saved bump', () async {
      final service = PackLifecycleService.withDependencies(
        fileSystem: fs,
        acquisition: _LocalAcquisition(source.path, fileSystem: fs),
        releaseResolver: _FakeReleases(),
      );
      await service.execute(request(release: 'v1.2.0'));

      expect(
        () => service.execute(request(operation: PackOperation.update)),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('--bump'),
          ),
        ),
      );
    });

    test('release and bump cannot be combined', () async {
      final service = PackLifecycleService.withDependencies(
        fileSystem: fs,
        acquisition: _LocalAcquisition(source.path, fileSystem: fs),
        releaseResolver: _FakeReleases(),
      );
      await service.execute(request(release: 'v1.2.0'));

      expect(
        () => service.execute(
          request(
            operation: PackOperation.update,
            release: 'v1.3.0',
            bump: 'minor',
          ),
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('--release and --bump'),
          ),
        ),
      );
    });

    test('a new release does not require same-attachment acceptance', () async {
      final config = fs.file(
        fs.path.join(project.path, 'agent-resources.toml'),
      );
      config.writeAsStringSync(
        config.readAsStringSync().replaceFirst(
          'artifact = "archive"',
          'artifact = "attachment", attachment = "bundle.zip"',
        ),
      );
      final releases = _AttachmentReleases('old-digest', advanceOnBump: true);
      final service = PackLifecycleService.withDependencies(
        fileSystem: fs,
        acquisition: _LocalAcquisition(source.path, fileSystem: fs),
        releaseResolver: releases,
      );
      await service.execute(request(release: 'v1.2.0'));

      releases.digest = 'new-digest';
      final updated = await service.execute(
        request(operation: PackOperation.update, bump: 'minor'),
      );

      expect(updated.outcome, 'completed');
      expect(updated.resources.single.disposition.wireName, 'updated');
      final lock = jsonDecode(
        fs
            .file(
              fs.path.join(
                project.path,
                '.agent-resource',
                'installations.json',
              ),
            )
            .readAsStringSync(),
      ) as Map<String, Object?>;
      final installation =
          (lock['installations']! as List<Object?>).single!
              as Map<String, Object?>;
      final origin = installation['origin']! as Map<String, Object?>;
      expect((origin['release']! as Map<String, Object?>)['id'], 101);
      expect(
        (origin['source']! as Map<String, Object?>)['requestedLocator'],
        contains('/v1.3.0/'),
      );
    });

    test(
      'rejects attachment bytes that disagree with provider evidence',
      () async {
        final config = fs.file(
          fs.path.join(project.path, 'agent-resources.toml'),
        );
        config.writeAsStringSync(
          config.readAsStringSync().replaceFirst(
            'artifact = "archive"',
            'artifact = "attachment", attachment = "bundle.zip"',
          ),
        );
        final service = PackLifecycleService.withDependencies(
          fileSystem: fs,
          acquisition: _LocalAcquisition(
            source.path,
            fileSystem: fs,
            downloadDigest: 'actual',
          ),
          releaseResolver: _AttachmentReleases('sha256:expected'),
        );

        await expectLater(
          () => service.execute(request(release: 'v1.2.0')),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('digest'),
            ),
          ),
        );
        expect(
          fs
              .directory(fs.path.join(project.path, '.agent-resource'))
              .existsSync(),
          isFalse,
        );
      },
    );

    test('changed attachment bytes require injected live acceptance', () async {
      final config = fs.file(
        fs.path.join(project.path, 'agent-resources.toml'),
      );
      config.writeAsStringSync(
        config.readAsStringSync().replaceFirst(
          'artifact = "archive"',
          'artifact = "attachment", attachment = "bundle.zip"',
        ),
      );
      final releases = _AttachmentReleases('old-digest');
      final prompts = <String>[];
      final service = PackLifecycleService.withDependencies(
        fileSystem: fs,
        acquisition: _LocalAcquisition(source.path, fileSystem: fs),
        releaseResolver: releases,
        prompts: PackPrompts(
          confirmation: (label) async {
            prompts.add(label);
            return true;
          },
        ),
      );
      await service.execute(request(release: 'v1.2.0'));

      releases.digest = 'new-digest';
      final updated = await service.execute(
        request(
          operation: PackOperation.update,
          bump: 'minor',
          yes: false,
          interactive: true,
        ),
      );

      expect(prompts, contains(contains('changed or unverified bytes')));
      expect(updated.outcome, 'completed');
      expect(updated.resources.single.disposition.wireName, 'updated');

      releases.digest = 'declined-digest';
      final declined = PackLifecycleService.withDependencies(
        fileSystem: fs,
        acquisition: _LocalAcquisition(source.path, fileSystem: fs),
        releaseResolver: releases,
        prompts: PackPrompts(
          confirmation: (label) async =>
              !label.contains('changed or unverified'),
        ),
      );
      expect(
        () => declined.execute(
          request(
            operation: PackOperation.update,
            bump: 'minor',
            yes: false,
            interactive: true,
          ),
        ),
        throwsA(
          isA<MambaException>()
              .having(
                (error) => error.message,
                'message',
                contains('Changed attachment review cancelled'),
              )
              .having(
                (error) => error.exitCode,
                'exitCode',
                PackProcessStatus.cancelled.code,
              ),
        ),
      );
    });

    test(
      'save-policy persists release eligibility only after success',
      () async {
        final service = PackLifecycleService.withDependencies(
          fileSystem: fs,
          acquisition: _LocalAcquisition(source.path, fileSystem: fs),
          releaseResolver: _FakeReleases(),
        );
        await service.execute(request(release: 'v1.2.0'));
        final marker = fs.file(
          fs.path.join(source.path, 'skills', 'reviewer', 'SKILL.md'),
        );
        marker.writeAsStringSync('${marker.readAsStringSync()}\nSecond.\n');

        final updated = await service.execute(
          request(
            operation: PackOperation.update,
            bump: 'minor',
            includePrerelease: true,
            savePolicy: true,
          ),
        );

        expect(updated.resources.single.disposition.wireName, 'updated');
        expect(updated.plan!.policy, isNotNull);
        expect(updated.plan!.policy!.bump, 'minor');
        expect(updated.plan!.policy!.includePrerelease, isTrue);
        final configuration = fs
            .file(fs.path.join(project.path, 'agent-resources.toml'))
            .readAsStringSync();
        expect(configuration, contains('bump = "minor"'));
        expect(configuration, contains('include_prerelease = true'));
        final validated = await PackLifecycleService(fileSystem: fs).execute(
          PackLifecycleRequest(
            operation: PackOperation.configValidate,
            resourceType: PackResourceType.skill,
            processWorkingDirectory: project.path,
            environment: {
              'HOME': home.path,
              'APPDATA': fs.path.join(home.path, 'AppData', 'Roaming'),
            },
            scope: LifecycleScope.project,
            cwd: project.path,
            projectRoot: project.path,
          ),
        );
        expect(validated.outcome, 'valid');
      },
    );

    group('diagnostics', () {
      late List<Record> records;
      late AppDiagnostics diagnostics;

      PackLifecycleRequest diagnosticRequest({
        required bool dryRun,
        required bool interactive,
        required bool yes,
        Future<bool> Function(PackPlan plan)? planReview,
      }) => PackLifecycleRequest(
        operation: PackOperation.install,
        resourceType: PackResourceType.skill,
        pack: 'local/demo',
        processWorkingDirectory: sandbox.path,
        environment: {
          'HOME': home.path,
          'USERPROFILE': home.path,
          'APPDATA': fs.path.join(home.path, 'AppData', 'Roaming'),
          'LOCALAPPDATA': fs.path.join(home.path, 'AppData', 'Local'),
        },
        scope: LifecycleScope.project,
        cwd: project.path,
        projectRoot: project.path,
        home: home.path,
        method: 'copy',
        target: 'codex',
        dryRun: dryRun,
        yes: yes,
        interactive: interactive,
        planReview: planReview,
      );

      setUp(() {
        records = [];
        diagnostics = AppDiagnostics.capturing(records.add, verbosity: 2);
        fs
            .file(fs.path.join(project.path, 'agent-resources.toml'))
            .writeAsStringSync('''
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
      });

      List<Record> events(String name) =>
          records.where((record) => record.attrs['event'] == name).toList();

      test(
        'approval and resource outcomes are categorical and redacted',
        () async {
          final result =
              await PackLifecycleService(
                fileSystem: fs,
                diagnostics: diagnostics,
              ).execute(
                diagnosticRequest(
                  dryRun: false,
                  interactive: true,
                  yes: false,
                  planReview: (_) async => true,
                ),
              );

          expect(result.outcome, 'completed');
          expect(events('pack.plan.built').single.attrs['resource_count'], 1);
          expect(events('pack.plan.presented'), hasLength(1));
          expect(
            events('pack.plan.approval_decided').single.attrs['approved'],
            isTrue,
          );
          expect(
            events('pack.resource.outcome').single.attrs['outcome'],
            'installed',
          );
          expect(
            events('pack.operation.completed').single.attrs['succeeded_count'],
            1,
          );
          final rendered = records
              .map((record) => record.toString())
              .join('\n');
          expect(rendered, isNot(contains('# Reviewer')));
          expect(rendered, isNot(contains('Reviews code.')));
          expect(rendered, isNot(contains('/sandbox/source')));
        },
      );

      test(
        'cancellation records a decision without resource outcomes',
        () async {
          await expectLater(
            PackLifecycleService(
              fileSystem: fs,
              diagnostics: diagnostics,
            ).execute(
              diagnosticRequest(
                dryRun: false,
                interactive: true,
                yes: false,
                planReview: (_) async => false,
              ),
            ),
            throwsA(isA<MambaException>()),
          );

          expect(
            events('pack.plan.approval_decided').single.attrs['approved'],
            isFalse,
          );
          expect(events('pack.plan.cancelled'), hasLength(1));
          expect(
            events('pack.operation.refused').single.attrs['failure_category'],
            'cancelled',
          );
          expect(events('pack.resource.outcome'), isEmpty);
        },
      );

      test(
        'dry run is distinguishable and remains silent by default',
        () async {
          final result =
              await PackLifecycleService(
                fileSystem: fs,
                diagnostics: diagnostics,
              ).execute(
                diagnosticRequest(dryRun: true, interactive: false, yes: true),
              );

          expect(result.dryRun, isTrue);
          expect(events('pack.plan.dry_run'), hasLength(1));
          expect(
            events('pack.operation.completed').single.attrs['dry_run'],
            isTrue,
          );
          await PackLifecycleService(fileSystem: fs).execute(
            diagnosticRequest(dryRun: false, interactive: false, yes: true),
          );
        },
      );
    });
  });
}

final class _RecoveryRequiredIO extends LifecycleIO {
  var _publicationFailed = false;

  @override
  void write(String path, List<int> bytes) {
    if (path.contains('transactions')) {
      final text = String.fromCharCodes(bytes);
      if (!_publicationFailed && text.contains('"phase":"published"')) {
        _publicationFailed = true;
        throw const FileSystemException('Injected publication failure');
      }
      if (text.contains('"phase":"failedRestored"')) {
        throw const FileSystemException('Injected terminal journal failure');
      }
    }
    super.write(path, bytes);
  }
}

final class _LocalAcquisition implements AcquisitionService {
  _LocalAcquisition(this.path, {required this.fileSystem, this.downloadDigest});

  final String path;
  final fslib.FileSystem fileSystem;
  final String? downloadDigest;

  @override
  Future<AcquisitionWorkspace> acquire(AcquisitionRequest request) async {
    return AcquisitionWorkspace(
      selectedRoot: path,
      selectedFile: null,
      fileSystem: fileSystem,
      provenance: AcquisitionProvenance(
        kind: AcquisitionLocatorKind.local,
        requestedLocator: request.locator,
        resolvedLocator: path,
        subpath: request.subpath,
        temporary: false,
        directFile: false,
        durableLocalDirectory: true,
        requestedRef: request.ref,
        resolvedCommit: '0123456789012345678901234567890123456789',
        downloadDigest: downloadDigest,
      ),
    );
  }
}

final class _FakeReleases implements GithubReleaseResolver {
  _FakeReleases({this.host = 'github.com'});

  final String host;

  @override
  Future<GithubReleaseInventory> inspect({
    required GitHubPackSource source,
  }) async => GithubReleaseInventory(
    repository: GithubRepositoryIdentity(
      host: host,
      repository: 'owner/demo',
      id: 42,
    ),
    releases: [
      GithubReleaseEvidence(
        repository: GithubRepositoryIdentity(
          host: host,
          repository: 'owner/demo',
          id: 42,
        ),
        id: 100,
        literalTag: 'v1.2.0',
        isDraft: false,
        isPrerelease: false,
      ),
    ],
  );

  @override
  Future<GithubReleaseResolution> resolve({
    required GitHubPackSource source,
    required ReleaseTrack track,
    required ReleasePolicy policy,
    ReleaseCandidate? current,
    String? exactTag,
  }) async {
    final selected = policy.select(
      candidates: const [
        ReleaseCandidate(literalTag: 'v1.2.0', id: '100'),
        ReleaseCandidate(literalTag: 'v1.3.0', id: '101'),
      ],
      current: current,
      exactTag: exactTag,
    );
    return GithubReleaseResolution(
      release: GithubReleaseEvidence(
        repository: GithubRepositoryIdentity(
          host: host,
          repository: 'owner/demo',
          id: 42,
        ),
        id: int.parse(selected.id!),
        literalTag: selected.literalTag,
        isDraft: selected.isDraft,
        isPrerelease: selected.isPrerelease,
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

final class _AttachmentReleases implements GithubReleaseResolver {
  _AttachmentReleases(this.digest, {this.advanceOnBump = false});

  String digest;
  final bool advanceOnBump;

  static final _download = Uri.parse(
    'https://github.com/owner/demo/releases/download/v1.2.0/bundle.zip',
  );

  @override
  Future<GithubReleaseInventory> inspect({
    required GitHubPackSource source,
  }) async => GithubReleaseInventory(
    repository: const GithubRepositoryIdentity(
      host: 'github.com',
      repository: 'owner/demo',
      id: 42,
    ),
    releases: const [
      GithubReleaseEvidence(
        repository: GithubRepositoryIdentity(
          host: 'github.com',
          repository: 'owner/demo',
          id: 42,
        ),
        id: 100,
        literalTag: 'v1.2.0',
        isDraft: false,
        isPrerelease: false,
      ),
    ],
  );

  @override
  Future<GithubReleaseResolution> resolve({
    required GitHubPackSource source,
    required ReleaseTrack track,
    required ReleasePolicy policy,
    ReleaseCandidate? current,
    String? exactTag,
  }) async {
    final selected = advanceOnBump
        ? policy.select(
            candidates: const [
              ReleaseCandidate(literalTag: 'v1.2.0', id: '100'),
              ReleaseCandidate(literalTag: 'v1.3.0', id: '101'),
            ],
            current: current,
            exactTag: exactTag,
          )
        : null;
    final releaseId = selected == null ? 100 : int.parse(selected.id!);
    final literalTag = selected?.literalTag ?? 'v1.2.0';
    return GithubReleaseResolution(
      release: GithubReleaseEvidence(
        repository: const GithubRepositoryIdentity(
          host: 'github.com',
          repository: 'owner/demo',
          id: 42,
        ),
        id: releaseId,
        literalTag: literalTag,
        isDraft: false,
        isPrerelease: false,
        commit: '0123456789012345678901234567890123456789',
      ),
      acquisition: GithubAttachmentAcquisition(
        id: 7,
        name: 'bundle.zip',
        downloadUri: advanceOnBump
            ? Uri.parse(
                'https://github.com/owner/demo/releases/download/'
                '$literalTag/bundle.zip',
              )
            : _download,
        size: 1,
        digest: digest,
      ),
    );
  }
}
