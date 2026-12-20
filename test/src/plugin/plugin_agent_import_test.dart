import 'dart:convert' show utf8;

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
            allOf(
              contains('customField'),
              contains('--approve-import lossy-agent'),
            ),
          ),
        ),
      );
    });

    test('imports lossy fields when the resource name is approved', () {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/agents').createSync(recursive: true);
      fs.file('/agents/lossy.md').writeAsStringSync('''---
name: lossy-agent
description: Has custom field.
customField: value
---
Body.
''');

      final imported = loadLocalExactAgent(
        '/agents/lossy.md',
        target: PluginTarget.claude,
        fileSystem: fs,
        approvedNames: const {'lossy-agent'},
      );
      expect(imported.name, 'lossy-agent');
      expect(
        imported.review!.fields.any(
          (f) => f.field == 'customField' && f.requiresApproval,
        ),
        isTrue,
      );
    });

    test('imports Codex TOML agents preserving identity and instructions', () {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/agents').createSync(recursive: true);
      fs.file('/agents/Reviewer.toml').writeAsStringSync('''
name = "Reviewer"
description = "Codex review agent."
developer_instructions = "Review every diff carefully."
unknown_key = "dropped"
''');

      final imported = loadLocalExactAgent(
        '/agents/Reviewer.toml',
        target: PluginTarget.claude,
        fileSystem: fs,
        approvedNames: const {'Reviewer'},
      );
      expect(imported.name, 'Reviewer');
      expect(imported.agent.description, 'Codex review agent.');
      expect(
        utf8.decode(imported.agent.bodyBytes),
        'Review every diff carefully.',
      );
    });

    test('Codex TOML import requires name and description', () {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/agents').createSync(recursive: true);
      fs.file('/agents/missing.toml').writeAsStringSync('''
name = "x"
developer_instructions = "y"
''');

      expect(
        () => loadLocalExactAgent(
          '/agents/missing.toml',
          target: PluginTarget.claude,
          fileSystem: fs,
        ),
        throwsA(
          isA<PluginAgentImportException>().having(
            (e) => e.message,
            'message',
            contains('description'),
          ),
        ),
      );
    });
  });
}
