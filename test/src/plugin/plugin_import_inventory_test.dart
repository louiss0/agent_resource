import 'package:agent_resource/src/plugin/plugin_import_inventory.dart';
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  group('scanPluginImportContainer', () {
    test('discovers skills, agents, and MCP entries recursively with qualified IDs', () {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/repo/skills/reviewer').createSync(recursive: true);
      fs.file('/repo/skills/reviewer/SKILL.md').writeAsStringSync('# skill');
      fs.directory('/repo/agents').createSync(recursive: true);
      fs
          .file('/repo/agents/sec.md')
          .writeAsStringSync(
            '---\nname: sec\ndescription: Security\n---\nBody\n',
          );
      fs
          .file('/repo/mcp.json')
          .writeAsStringSync(
            '{"mcpServers":{"alpha":{"url":"https://example.com"}}}',
          );

      final result = scanPluginImportContainer('/repo', fileSystem: fs);
      final ids = result.items.map((item) => item.qualifiedId).toSet();

      expect(result.truncated, isFalse);
      expect(
        ids,
        containsAll(<String>[
          'skill:skills/reviewer',
          'agent:agents/sec.md',
          'mcp:mcp.json#alpha',
        ]),
      );
    });

    test('reports budget exhaustion honestly when maxEntries is exceeded', () {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/repo').createSync(recursive: true);
      for (var i = 0; i < 5; i++) {
        fs.file('/repo/file_$i.txt').writeAsStringSync('x');
      }

      final result = scanPluginImportContainer(
        '/repo',
        maxEntries: 2,
        fileSystem: fs,
      );
      expect(result.truncated, isTrue);
    });
  });
}
