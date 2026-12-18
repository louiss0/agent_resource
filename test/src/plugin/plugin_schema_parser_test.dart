import 'dart:convert';

import 'package:agent_resource/src/mcp/mcp_types.dart';
import 'package:agent_resource/src/plugin/plugin_schema_parser.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  late MemoryFileSystem fileSystem;

  setUp(() {
    fileSystem = MemoryFileSystem(style: FileSystemStyle.posix);
    fileSystem.currentDirectory = fileSystem.directory('/workspace')
      ..createSync(recursive: true);
  });

  PluginSchemaParser buildParser() =>
      PluginSchemaParser(fileSystem: fileSystem);

  void expectParseError(
    PluginSchemaParser parser, {
    required PluginTarget target,
    List<String> skills = const <String>[],
    List<String> agents = const <String>[],
    List<String> mcps = const <String>[],
    required String containing,
  }) {
    try {
      parser.parse(
        target: target,
        skillJsonList: skills,
        agentJsonList: agents,
        mcpJsonList: mcps,
      );
      fail('expected PluginSchemaParseException');
    } on PluginSchemaParseException catch (error) {
      expect(error.exitCode, 4);
      expect(error.message, contains(containing));
    }
  }

  group('PluginSchemaParser decode rules', () {
    test('rejects malformed JSON, non-objects, arrays, scalars, and null', () {
      final parser = buildParser();
      for (final bad in <String>[
        'alpha',
        '{not json',
        '[]',
        '[{}]',
        '"text"',
        '42',
        'true',
        'null',
        '{"name":"a"}{"name":"b"}',
      ]) {
        expectParseError(
          parser,
          target: PluginTarget.portable,
          skills: <String>[bad],
          containing: '--skill #1',
        );
      }
    });

    test('numbers occurrences per flag in declaration order', () {
      final parser = buildParser();
      expectParseError(
        parser,
        target: PluginTarget.portable,
        skills: <String>[
          '{"name":"a","description":"d","body":"b"}',
          'not-json',
        ],
        containing: '--skill #2',
      );
      expectParseError(
        parser,
        target: PluginTarget.portable,
        mcps: <String>[
          '{"name":"a","transport":"stdio","command":"x"}',
          '{"name":"b","transport":"stdio","command":"x"}',
          'bad',
        ],
        containing: '--mcp #3',
      );
    });

    test('rejects unknown fields, wrong types, explicit null, and missing required fields', () {
      final parser = buildParser();
      for (final bad in <String>[
        '{"name":"a","description":"d","body":"b","extra":1}',
        '{"name":"a","description":"d","body":"b","modelInvocable":"yes"}',
        '{"name":"a","description":"d","body":"b","modelInvocable":null}',
        '{"name":"a","description":"d","body":"b","scriptFiles":"x"}',
        '{"name":"a","description":"d","body":"b","scriptFiles":[1]}',
        '{"name":"a","description":"d","body":"b","scriptFiles":[" "]}',
        '{"name":"a","description":"d"}',
        '{"name":"a","body":"b"}',
        '{"description":"d","body":"b"}',
        '{"name":" ","description":"d","body":"b"}',
        '{"name":"a","description":"d","body":"  \\n\\t"}',
      ]) {
        expectParseError(
          parser,
          target: PluginTarget.portable,
          skills: <String>[bad],
          containing: '--skill #1',
        );
      }
    });

    test('rejects lone-surrogate strings that cannot encode as UTF-8', () {
      final parser = buildParser();
      expectParseError(
        parser,
        target: PluginTarget.portable,
        skills: <String>[
          '{"name":"a","description":"d","body":"\\uD800"}',
        ],
        containing: 'valid Unicode',
      );
      // A valid surrogate pair is fine.
      final parsed = parser.parse(
        target: PluginTarget.portable,
        skillJsonList: <String>[
          '{"name":"a","description":"d","body":"\\uD83D\\uDE00 ok"}',
        ],
        agentJsonList: const <String>[],
        mcpJsonList: const <String>[],
      );
      expect(parsed.skills.single.name, 'a');
    });
  });

  group('PluginSchemaParser resource parsing', () {
    test('parses a full Skill object with exact body bytes and defaults', () {
      fileSystem.file('/workspace/tool.sh').writeAsBytesSync(<int>[9, 8]);
      final parsed = buildParser().parse(
        target: PluginTarget.claude,
        skillJsonList: <String>[
          jsonEncode(<String, Object?>{
            'name': 'reviewer',
            'description': '  Reviews code.  ',
            'body': '  # Review\r\n\nExact.\n',
            'modelInvocable': true,
            'scriptFiles': <String>['/workspace/tool.sh'],
          }),
          '{"name":"plain","description":"d","body":"b"}',
        ],
        agentJsonList: const <String>[],
        mcpJsonList: const <String>[],
      );

      expect(parsed.skills, hasLength(2));
      final first = parsed.skills.first;
      expect(first.name, 'reviewer');
      expect(first.description, 'Reviews code.');
      expect(first.modelInvocable, isTrue);
      expect(utf8.decode(first.bodyBytes), '  # Review\r\n\nExact.\n');
      expect(first.scriptFiles.single.basename, 'tool.sh');
      expect(first.scriptFiles.single.bytes, <int>[9, 8]);
      final second = parsed.skills.last;
      expect(second.modelInvocable, isFalse);
      expect(second.scriptFiles, isEmpty);
    });

    test('parses Agent objects with ordered tools and omits empty tools', () {
      final parsed = buildParser().parse(
        target: PluginTarget.antigravity,
        skillJsonList: const <String>[],
        agentJsonList: <String>[
          '{"name":"sec","description":"d","body":"b","tools":["read_file"," grep "]}',
          '{"name":"plain","description":"d","body":"b"}',
        ],
        mcpJsonList: const <String>[],
      );

      expect(parsed.agents.first.tools, <String>['read_file', 'grep']);
      expect(parsed.agents.last.tools, isNull);
    });

    test('rejects Agents for the generic target', () {
      expectParseError(
        buildParser(),
        target: PluginTarget.portable,
        agents: <String>[
          '{"name":"a","description":"d","body":"b"}',
        ],
        containing: 'Agent',
      );
    });

    test('parses stdio and HTTP MCP objects and rejects cross-transport fields', () {
      final parsed = buildParser().parse(
        target: PluginTarget.antigravity,
        skillJsonList: const <String>[],
        agentJsonList: const <String>[],
        mcpJsonList: <String>[
          '{"name":"local","transport":"stdio","command":"node","args":["./s.js"],"env":{"A":"1"},"cwd":"./sub"}',
          '{"name":"remote","transport":"http","url":"https://example.com/mcp","headers":{"X-A":"1"}}',
        ],
      );

      final stdio = parsed.mcpServers.first;
      expect(stdio.transport, McpTransport.stdio);
      expect(stdio.command, 'node');
      expect(stdio.args, <String>['./s.js']);
      expect(stdio.env, <String, String>{'A': '1'});
      expect(stdio.cwd, './sub');
      final http = parsed.mcpServers.last;
      expect(http.transport, McpTransport.http);
      expect(http.url, 'https://example.com/mcp');
      expect(http.headers, <String, String>{'X-A': '1'});

      expectParseError(
        buildParser(),
        target: PluginTarget.antigravity,
        mcps: <String>[
          '{"name":"m","transport":"stdio","command":"node","url":"https://x"}',
        ],
        containing: 'url',
      );
      expectParseError(
        buildParser(),
        target: PluginTarget.antigravity,
        mcps: <String>[
          '{"name":"m","transport":"http","url":"https://x","command":"node"}',
        ],
        containing: 'command',
      );
      expectParseError(
        buildParser(),
        target: PluginTarget.antigravity,
        mcps: <String>[
          '{"name":"m","transport":"grpc","command":"node"}',
        ],
        containing: 'transport',
      );
    });

    test('treats a blank stdio cwd as omitted like the interactive form', () {
      final parsed = buildParser().parse(
        target: PluginTarget.antigravity,
        skillJsonList: const <String>[],
        agentJsonList: const <String>[],
        mcpJsonList: <String>[
          '{"name":"m","transport":"stdio","command":"node","cwd":"  "}',
        ],
      );
      expect(parsed.mcpServers.single.cwd, isNull);
    });

    test('rejects Claude stdio cwd and reports field-targeted issues', () {
      expectParseError(
        buildParser(),
        target: PluginTarget.claude,
        mcps: <String>[
          '{"name":"m","transport":"stdio","command":"node","cwd":"./sub"}',
        ],
        containing: 'cwd',
      );
      // Multiple violations are all reported with code and label.
      try {
        buildParser().parse(
          target: PluginTarget.claude,
          skillJsonList: const <String>[],
          agentJsonList: const <String>[],
          mcpJsonList: <String>[
            '{"name":"m","transport":"stdio","command":"  ","cwd":"./sub"}',
          ],
        );
        fail('expected PluginSchemaParseException');
      } on PluginSchemaParseException catch (error) {
        expect(error.message, contains('[required-command]'));
        expect(error.message, contains('mcp_m_cwd'));
      }
    });
  });
}
