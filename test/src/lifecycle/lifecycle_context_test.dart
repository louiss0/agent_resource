import 'package:agent_resource/src/lifecycle/lifecycle_context.dart';
import 'package:agent_resource/src/lifecycle/lifecycle_scope.dart';
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  test('project-scope native roots do not require user home resolution', () {
    final fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/project/.git').createSync(recursive: true);
    final context = LifecycleContext.resolve(
      const LifecycleOptions(
        processWorkingDirectory: '/project',
        environment: <String, String>{},
      ),
      fileSystem: fs,
    );

    expect(context.claudeSkillsRoot(), '/project/.claude/skills');
    expect(context.codexSkillsRoot(), '/project/.codex/skills');
    expect(context.sharedSkillsRoot(), '/project/.agents/skills');
    expect(context.piAgentsRoot(), '/project/.pi/agents');
    expect(context.piSkillsRoot(), '/project/.pi/skills');
  });

  test('user-scope native roots retain their harness-owned locations', () {
    final fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/home/user').createSync(recursive: true);
    fs.directory('/project').createSync(recursive: true);
    final context = LifecycleContext.resolve(
      const LifecycleOptions(
        processWorkingDirectory: '/project',
        environment: <String, String>{'HOME': '/home/user'},
        scope: LifecycleScope.user,
      ),
      fileSystem: fs,
    );

    expect(context.claudeSkillsRoot(), '/home/user/.claude/skills');
    expect(context.codexSkillsRoot(), '/home/user/.codex/skills');
    expect(context.sharedSkillsRoot(), '/home/user/.agents/skills');
    expect(context.piAgentsRoot(), '/home/user/.pi/agent/agents');
    expect(context.piSkillsRoot(), '/home/user/.pi/agent/skills');
  });
}
