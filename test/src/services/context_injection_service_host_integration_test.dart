@Tags(['host-integration'])
library;

import 'dart:io' show Directory, Platform, Process;

import 'package:agent_resource/src/context/context_types.dart';
import 'package:agent_resource/src/services/context_injection_service.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:file/local.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

import '../../support/trusted_temp.dart';

void main() {
  test('refuses a Windows junction in a Context destination', () async {
    if (!Platform.isWindows) return;
    final root = Directory(createTrustedTempPathSync('context-junction-'));
    try {
      final project = Directory('${root.path}\\project')..createSync();
      final home = Directory('${root.path}\\home')..createSync();
      final state = Directory('${root.path}\\state')..createSync();
      final outside = Directory('${root.path}\\outside')..createSync();
      final link = '${project.path}\\.claude';
      final created = await Process.run('cmd', [
        '/c',
        'mklink',
        '/J',
        link,
        outside.path,
      ]);
      expect(
        created.exitCode,
        0,
        reason: '${created.stdout} ${created.stderr}',
      );
      final local = const LocalFileSystem();
      local.file('${state.path}\\context-templates\\notes.md')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('rules\n');
      final service = ContextInjectionService();
      expect(
        () => service.plan(
          options: LifecycleOptions(
            processWorkingDirectory: project.path,
            projectRoot: project.path,
            home: home.path,
            stateDir: state.path,
          ),
          templateName: 'notes',
          harnesses: [ContextHarness.claude],
          scope: ContextScope.project,
          variant: ContextVariant.dotClaude,
          folder: null,
          replace: false,
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.toString(),
            'message',
            contains('SYMLINK_REFUSED'),
          ),
        ),
      );
      expect(local.file('${outside.path}\\CLAUDE.md').existsSync(), isFalse);
    } finally {
      root.deleteSync(recursive: true);
    }
  });

  test('replaces an existing target on the local filesystem', () {
    final root = Directory(createTrustedTempPathSync('context-publication-'));
    try {
      final local = const LocalFileSystem();
      final project = local.directory(local.path.join(root.path, 'project'))
        ..createSync();
      final home = local.directory(local.path.join(root.path, 'home'))
        ..createSync();
      final state = local.directory(local.path.join(root.path, 'state'))
        ..createSync();
      local.file(local.path.join(state.path, 'context-templates', 'notes.md'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('new\n');
      final target = local.file(local.path.join(project.path, 'CLAUDE.md'))
        ..writeAsStringSync('old\n');
      final options = LifecycleOptions(
        processWorkingDirectory: project.path,
        projectRoot: project.path,
        home: home.path,
        stateDir: state.path,
      );
      final service = ContextInjectionService();
      final plan = service.plan(
        options: options,
        templateName: 'notes',
        harnesses: [ContextHarness.claude],
        scope: ContextScope.project,
        variant: ContextVariant.standard,
        folder: null,
        replace: true,
      );
      final result = service.publish(
        options: options,
        reviewed: plan,
        suppliedPlanId: null,
      );
      expect(target.readAsStringSync(), 'new\n');
      expect(
        local.file(result.targets.single.recoveryPath!).readAsStringSync(),
        'old\n',
      );
    } finally {
      root.deleteSync(recursive: true);
    }
  });
}
