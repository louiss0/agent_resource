@Tags(['host-integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/services/pack_lifecycle_service.dart';
import 'package:agent_resource/src/services/skill_lifecycle_service.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/trusted_temp.dart';

void main() {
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
  });
}
