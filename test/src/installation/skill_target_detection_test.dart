import 'package:agent_resource/src/installation/installation_plan.dart';
import 'package:agent_resource/src/installation/skill_target_detection.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  late fslib.FileSystem fs;
  late fslib.Directory root;
  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    root = fs.directory('/sandbox')..createSync();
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
}
