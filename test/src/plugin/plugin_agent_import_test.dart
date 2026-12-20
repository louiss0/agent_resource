import 'package:agent_resource/src/plugin/plugin_agent_import.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  group('plugin_agent_import', () {
    test('refuses generic target immediately', () {
      expect(
        () => ensureTargetSupportsAgentImport(PluginTarget.portable),
        throwsA(
          isA<PluginAgentImportException>().having(
            (e) => e.message,
            'message',
            contains('generic target'),
          ),
        ),
      );
    });

    test('imports losslessly convertible agent preserving exact name case', () {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/agents').createSync(recursive: true);
      fs.file('/agents/wrong-filename.md').writeAsStringSync('''---
name: SecurityReviewer
description: Reviews security changes.
tools: read_file, grep
---
Check every diff.
''');

      final imported = loadLocalExactAgent(
        '/agents/wrong-filename.md',
        target: PluginTarget.claude,
        fileSystem: fs,
      );
      expect(imported.name, 'SecurityReviewer');
      expect(imported.agent.description, 'Reviews security changes.');
      expect(imported.agent.tools, <String>['read_file', 'grep']);
    });

    test('refuses lossy conversion with per-field reasons', () {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/agents').createSync(recursive: true);
      fs.file('/agents/lossy.md').writeAsStringSync('''---
name: lossy-agent
description: Has custom field.
customField: value
---
Body.
''');

      expect(
        () => loadLocalExactAgent(
          '/agents/lossy.md',
          target: PluginTarget.claude,
          fileSystem: fs,
        ),
        throwsA(
          isA<PluginAgentImportException>().having(
            (e) => e.message,
            'message',
            contains('customField'),
          ),
        ),
      );
    });
  });
}
