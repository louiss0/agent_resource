import 'dart:convert';

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/plugin_scaffold.dart';
import 'package:agent_resource/src/lifecycle/management_documents.dart';
import 'package:agent_resource/src/plugin/plugin_import_collisions.dart';
import 'package:agent_resource/src/plugin/plugin_skill_import.dart';
import 'package:agent_resource/src/services/plugin_publication_service.dart';
import 'package:agent_resource/src/services/plugin_scaffold_setup_service.dart';
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:test/test.dart';

import '../../support/memory_no_replace_move.dart';

void main() {
  group('loadLocalExactSkill', () {
    test('loads SKILL.md and nested supporting files byte-preserved', () {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/src/reviewer/scripts').createSync(recursive: true);
      final skillMdBytes = utf8.encode('---\nname: reviewer\n---\nBody\r\n');
      final scriptBytes = <int>[0, 1, 2, 255, 10];
      fs.file('/src/reviewer/SKILL.md').writeAsBytesSync(skillMdBytes);
      fs.file('/src/reviewer/scripts/check.bin').writeAsBytesSync(scriptBytes);

      final imported = loadLocalExactSkill('/src/reviewer', fileSystem: fs);

      expect(imported.name, 'reviewer');
      expect(imported.sourcePath, '/src/reviewer');
      expect(imported.skill.files.keys.toList(), <String>[
        'SKILL.md',
        'scripts/check.bin',
      ]);
      expect(imported.skill.files['SKILL.md'], skillMdBytes);
      expect(imported.skill.files['scripts/check.bin'], scriptBytes);
    });

    test('refuses container directory missing SKILL.md', () {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/src/container/reviewer').createSync(recursive: true);
      fs.file('/src/container/reviewer/SKILL.md').writeAsStringSync('# hi');

      expect(
        () => loadLocalExactSkill('/src/container', fileSystem: fs),
        throwsA(
          isA<PluginSkillImportException>().having(
            (e) => e.message,
            'message',
            allOf(contains('SKILL.md'), contains('container')),
          ),
        ),
      );
    });

    test('refuses missing path, file path, and blank path', () {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.file('/src/file.md').createSync(recursive: true);

      expect(
        () => loadLocalExactSkill('', fileSystem: fs),
        throwsA(isA<PluginSkillImportException>()),
      );
      expect(
        () => loadLocalExactSkill('/src/missing', fileSystem: fs),
        throwsA(isA<PluginSkillImportException>()),
      );
      expect(
        () => loadLocalExactSkill('/src/file.md', fileSystem: fs),
        throwsA(isA<PluginSkillImportException>()),
      );
    });
  });

  group('checkPluginSkillCollisions', () {
    test(
      'detects import-to-import and fresh-to-import case-variant collisions',
      () {
        final fs = MemoryFileSystem(style: FileSystemStyle.posix);
        fs.directory('/a/Reviewer').createSync(recursive: true);
        fs.file('/a/Reviewer/SKILL.md').writeAsStringSync('# a');
        fs.directory('/b/reviewer').createSync(recursive: true);
        fs.file('/b/reviewer/SKILL.md').writeAsStringSync('# b');

        final a = loadLocalExactSkill('/a/Reviewer', fileSystem: fs);
        final b = loadLocalExactSkill('/b/reviewer', fileSystem: fs);

        final collisions = checkPluginSkillCollisions(
          imported: <PluginImportedSkill>[a, b],
          freshNames: <String>['REVIEWER', 'other'],
        );

        expect(collisions, hasLength(2));
        expect(collisions[0].kind, PluginImportCollisionKind.importToImport);
        expect(collisions[1].kind, PluginImportCollisionKind.freshToImport);
      },
    );
  });

  group('plugin scaffold --import-skill', () {
    MambaExecutor<MambaExecutionResult> buildExecutor(MemoryFileSystem fs) {
      return createExecutor(
        fileSystem: fs,
        pluginScaffold: PluginScaffoldCommand(
          fileSystem: fs,
          setup: PluginScaffoldSetupService(fileSystem: fs),
          publication: PluginPublicationService(
            fileSystem: fs,
            io: LifecycleIO(fs: fs),
            move: MemoryNoReplaceMove(fs),
          ),
        ),
      ).fake();
    }

    test('publishes byte-preserved imported skill in --no-interactive mode', () async {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/out').createSync(recursive: true);
      fs.directory('/imports/reviewer').createSync(recursive: true);
      final skillBytes = utf8.encode(
        '---\nname: reviewer\ndescription: Reviews code.\n---\n\nExact body.\n',
      );
      fs.file('/imports/reviewer/SKILL.md').writeAsBytesSync(skillBytes);

      final result = await buildExecutor(fs).execute(<String>[
        'plugin',
        'scaffold',
        'demo-plugin',
        '--target',
        'generic',
        '--parent',
        '/out',
        '--no-interactive',
        '--import-skill',
        '/imports/reviewer',
      ]);

      expect(result, isA<MambaSuccessResult>());
      final published = fs
          .file('/out/demo-plugin/skills/reviewer/SKILL.md')
          .readAsBytesSync();
      expect(published, skillBytes);
    });

    test(
      'fails with diagnostic on fresh vs import collision non-interactively',
      () async {
        final fs = MemoryFileSystem(style: FileSystemStyle.posix);
        fs.directory('/out').createSync(recursive: true);
        fs.directory('/imports/reviewer').createSync(recursive: true);
        fs.file('/imports/reviewer/SKILL.md').writeAsStringSync('# hi\n');

        final result = await buildExecutor(fs).execute(<String>[
          'plugin',
          'scaffold',
          'demo-plugin',
          '--target',
          'generic',
          '--parent',
          '/out',
          '--no-interactive',
          '--skill',
          'reviewer',
          '--import-skill',
          '/imports/reviewer',
        ]);

        expect(result.exitCode, 4);
        expect(result, isA<MambaFailureResult>());
        expect((result as MambaFailureResult).message, contains('reviewer'));
        expect(fs.directory('/out/demo-plugin').existsSync(), isFalse);
      },
    );
  });
}
