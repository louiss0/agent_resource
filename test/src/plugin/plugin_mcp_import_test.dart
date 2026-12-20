import 'package:agent_resource/src/mcp/mcp_types.dart';
import 'package:agent_resource/src/plugin/plugin_mcp_import.dart';
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  group('plugin_mcp_import', () {
    test('loads single-key local MCP document cleanly', () {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.file('/mcp.json').writeAsStringSync('''
{
  "mcpServers": {
    "local-tools": {
      "command": "node",
      "args": ["./server.js"],
      "env": {"LOG_LEVEL": "info"}
    }
  }
}
''');

      final imported = loadLocalMcpServer('/mcp.json', fileSystem: fs);
      expect(imported.name, 'local-tools');
      expect(imported.server.transport, McpTransport.stdio);
      expect(imported.server.command, 'node');
    });

    test('fails on multi-key document without entryKey', () {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.file('/mcp.json').writeAsStringSync('''
{
  "mcpServers": {
    "alpha": {"url": "https://example.com/a"},
    "beta": {"url": "https://example.com/b"}
  }
}
''');

      expect(
        () => loadLocalMcpServer('/mcp.json', fileSystem: fs),
        throwsA(
          isA<PluginMcpImportException>().having(
            (e) => e.message,
            'message',
            contains('Selection decision required'),
          ),
        ),
      );
    });

    test('refuses unrepresentable fields and credential-like keys', () {
      expect(
        () => convertPluginMcpEntry(
          key: 'bad',
          raw: <String, Object?>{
            'command': 'node',
            'customFlag': true,
          },
          sourceLabel: 'mcp.json#bad',
        ),
        throwsA(
          isA<PluginMcpImportException>().having(
            (e) => e.message,
            'message',
            contains('unrepresentable field'),
          ),
        ),
      );

      expect(
        () => convertPluginMcpEntry(
          key: 'secret',
          raw: <String, Object?>{
            'command': 'node',
            'env': <String, String>{'API_TOKEN': 'do-not-copy'},
          },
          sourceLabel: 'mcp.json#secret',
        ),
        throwsA(
          isA<PluginMcpImportException>().having(
            (e) => e.message,
            'message',
            contains('credentials are never imported'),
          ),
        ),
      );
    });

    test('detects exact-key collisions across imports and fresh entries', () {
      final entry = PluginImportedMcpServer(
        server: convertPluginMcpEntry(
          key: 'dup',
          raw: <String, Object?>{'url': 'https://example.com/mcp'},
          sourceLabel: 'a#dup',
        ),
        sourcePath: 'a#dup',
      );
      expect(
        () => throwIfPluginMcpCollisions(
          imported: <PluginImportedMcpServer>[entry],
          freshNames: <String>['dup'],
        ),
        throwsA(isA<PluginMcpImportException>()),
      );
    });
  });
}
