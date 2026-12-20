import 'dart:io' show ProcessResult;

import 'package:agent_resource/src/plugin/plugin_remote_acquisition.dart';
import 'package:agent_resource/src/plugin/plugin_remote_locator.dart';
import 'package:test/test.dart';

void main() {
  group('PluginRemoteAcquisitionService', () {
    test('pins Bitbucket slashy branches to commit SHA', () async {
      final service = PluginRemoteAcquisitionService(
        runGit: (args) async =>
            ProcessResult(0, 0, 'abc123\trefs/heads/feature/foo\n', ''),
      );
      final locator = parsePluginRemoteLocator(
        'https://bitbucket.org/org/repo/src/feature/foo/skills/reviewer',
      );
      final resolved = await service.resolve(locator);
      expect(resolved.ref, 'abc123');
      expect(resolved.pinnedCommitSha, 'abc123');
      expect(resolved.path, 'skills/reviewer');
    });

    test('refuses container locators with containerUnsupported', () async {
      final service = PluginRemoteAcquisitionService(
        runGit: (args) async => throw StateError('git should not run'),
      );
      final locator = parsePluginRemoteLocator('https://github.com/org/repo');
      await expectLater(
        () => service.resolve(locator),
        throwsA(
          isA<PluginRemoteLocatorException>().having(
            (e) => e.category,
            'category',
            PluginRemoteFailureCategory.containerUnsupported,
          ),
        ),
      );
    });

    test(
      'classifies authentication and unreachable failures distinctly',
      () async {
        final authService = PluginRemoteAcquisitionService(
          runGit: (args) async => ProcessResult(
            0,
            128,
            '',
            'fatal: Authentication failed for https://example.com/repo.git',
          ),
        );
        final hostService = PluginRemoteAcquisitionService(
          runGit: (args) async => ProcessResult(
            0,
            128,
            '',
            'fatal: Could not resolve host: example.com',
          ),
        );
        final locator = parsePluginRemoteLocator(
          'https://github.com/org/repo/tree/main/skills/a',
        );

        await expectLater(
          () => authService.resolve(locator),
          throwsA(
            isA<PluginRemoteLocatorException>().having(
              (e) => e.category,
              'category',
              PluginRemoteFailureCategory.authenticationFailed,
            ),
          ),
        );
        await expectLater(
          () => hostService.resolve(locator),
          throwsA(
            isA<PluginRemoteLocatorException>().having(
              (e) => e.category,
              'category',
              PluginRemoteFailureCategory.unreachableHost,
            ),
          ),
        );
      },
    );
  });
}
