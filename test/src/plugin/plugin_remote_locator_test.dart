import 'package:agent_resource/src/plugin/plugin_remote_locator.dart';
import 'package:test/test.dart';

void main() {
  group('parsePluginRemoteLocator', () {
    test('parses GitHub tree URL', () {
      final parsed = parsePluginRemoteLocator(
        'https://github.com/org/repo/tree/feature/foo/skills/reviewer',
      );
      expect(parsed.kind, PluginRemoteLocatorKind.tree);
      expect(parsed.repoUrl, 'https://github.com/org/repo.git');
      expect(parsed.refAndPathSegments, <String>[
        'feature',
        'foo',
        'skills',
        'reviewer',
      ]);
    });

    test('parses GitLab /-/tree/ URL', () {
      final parsed = parsePluginRemoteLocator(
        'https://gitlab.com/group/sub/repo/-/tree/main/skills/reviewer',
      );
      expect(parsed.kind, PluginRemoteLocatorKind.tree);
      expect(parsed.repoUrl, 'https://gitlab.com/group/sub/repo.git');
      expect(parsed.refAndPathSegments, <String>['main', 'skills', 'reviewer']);
    });

    test('parses Bitbucket /src/ URL', () {
      final parsed = parsePluginRemoteLocator(
        'https://bitbucket.org/org/repo/src/main/skills/reviewer',
      );
      expect(parsed.kind, PluginRemoteLocatorKind.tree);
      expect(parsed.isBitbucket, isTrue);
      expect(parsed.repoUrl, 'https://bitbucket.org/org/repo.git');
      expect(parsed.refAndPathSegments, <String>['main', 'skills', 'reviewer']);
    });

    test('parses blob URL with #server-key fragment', () {
      final parsed = parsePluginRemoteLocator(
        'https://github.com/org/repo/blob/main/mcp.json#my%20server',
      );
      expect(parsed.kind, PluginRemoteLocatorKind.blobWithKey);
      expect(parsed.entryKey, 'my server');
    });

    test('parses arbitrary git URL with #<ref>:<path>@<key> fragment', () {
      final parsed = parsePluginRemoteLocator(
        'git@example.com:org/repo.git#feature/x:configs/mcp.json@alpha',
      );
      expect(parsed.kind, PluginRemoteLocatorKind.fragmentWithKey);
      expect(parsed.repoUrl, 'git@example.com:org/repo.git');
      expect(parsed.explicitRef, 'feature/x');
      expect(parsed.explicitPath, 'configs/mcp.json');
      expect(parsed.entryKey, 'alpha');
    });

    test('classifies repo root and clone URLs as containers', () {
      final root = parsePluginRemoteLocator('https://github.com/org/repo');
      final clone = parsePluginRemoteLocator(
        'https://example.com/org/repo.git',
      );
      expect(root.isContainer, isTrue);
      expect(clone.isContainer, isTrue);
    });
  });

  group('resolveRefPathSplit', () {
    test('uses longest matching ref for slashy branches', () {
      final resolved = resolveRefPathSplit(
        <String>['feature', 'foo', 'skills', 'reviewer'],
        <String>{'feature', 'feature/foo', 'main'},
      );
      expect(resolved.ref, 'feature/foo');
      expect(resolved.path, 'skills/reviewer');
    });

    test('throws refResolutionFailed when no ref matches', () {
      expect(
        () => resolveRefPathSplit(
          <String>['missing', 'skills', 'reviewer'],
          <String>{'main'},
        ),
        throwsA(
          isA<PluginRemoteLocatorException>().having(
            (e) => e.category,
            'category',
            PluginRemoteFailureCategory.refResolutionFailed,
          ),
        ),
      );
    });
  });
}
