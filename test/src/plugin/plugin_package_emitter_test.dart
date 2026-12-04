import 'dart:convert';

import 'package:agent_resource/src/mcp/mcp_types.dart';
import 'package:agent_resource/src/plugin/plugin_package_emitter.dart';
import 'package:agent_resource/src/plugin/plugin_package_source.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

const _emitter = PluginPackageEmitter();

List<int> _bytes(String content) => utf8.encode(content);

PluginPackageSource _source({
  String name = 'demo-plugin',
  PluginMetadata? metadata,
  List<PluginSkill> skills = const <PluginSkill>[],
  List<PluginMcpServer> mcpServers = const <PluginMcpServer>[],
}) => PluginPackageSource(
  metadata: metadata ?? PluginMetadata(name: name),
  skills: skills,
  mcpServers: mcpServers,
);

Map<String, String> _files(PluginEmittedPackage package) => <String, String>{
  for (final file in package.files) file.path: utf8.decode(file.bytes),
};

void _expectPackage(
  PluginEmittedPackage package,
  PluginTarget target,
  Map<String, String> expected,
) {
  expect(package.target, target);
  expect([
    for (final file in package.files) file.path,
  ], expected.keys.toList()..sort());
  final files = _files(package);
  for (final MapEntry(:key, :value) in expected.entries) {
    expect(files[key], value, reason: key);
  }
}

void main() {
  group('minimal name-only packages', () {
    test('emits exactly root plugin.json for portable', () {
      final package = _emitter.emit(_source(), PluginTarget.portable);

      _expectPackage(package, PluginTarget.portable, <String, String>{
        'plugin.json': '''
{
  "\$schema": "https://agent-plugins.org/schemas/1.0.0/plugin.schema.json",
  "name": "demo-plugin"
}
''',
      });
    });

    test('emits exactly .claude-plugin/plugin.json for claude', () {
      final package = _emitter.emit(_source(), PluginTarget.claude);

      _expectPackage(package, PluginTarget.claude, <String, String>{
        '.claude-plugin/plugin.json': '''
{
  "\$schema": "https://json.schemastore.org/claude-code-plugin-manifest.json",
  "name": "demo-plugin"
}
''',
      });
    });

    test('emits exactly root plugin.json for antigravity', () {
      final package = _emitter.emit(_source(), PluginTarget.antigravity);

      _expectPackage(package, PluginTarget.antigravity, <String, String>{
        'plugin.json': '''
{
  "\$schema": "https://antigravity.google/schemas/v1/plugin.json",
  "name": "demo-plugin"
}
''',
      });
    });
  });

  group('full metadata', () {
    final metadata = PluginMetadata(
      name: 'demo-plugin',
      version: '1.2.0',
      description: 'A demo plugin.',
      author: const PluginAuthor(
        name: 'Ada Lovelace',
        email: 'ada@example.com',
        url: 'https://ada.example.com',
      ),
      homepage: 'https://example.com/docs',
      repository: 'https://github.com/example/demo',
      license: 'MIT',
      keywords: const <String>['demo', 'tools'],
    );

    String manifestBody(String schemaValue) =>
        '''
{
  "\$schema": "$schemaValue",
  "name": "demo-plugin",
  "version": "1.2.0",
  "description": "A demo plugin.",
  "author": {
    "name": "Ada Lovelace",
    "email": "ada@example.com",
    "url": "https://ada.example.com"
  },
  "homepage": "https://example.com/docs",
  "repository": "https://github.com/example/demo",
  "license": "MIT",
  "keywords": [
    "demo",
    "tools"
  ]
}
''';

    test('emits every supported key in answer order for portable', () {
      final package = _emitter.emit(
        _source(metadata: metadata),
        PluginTarget.portable,
      );

      _expectPackage(package, PluginTarget.portable, <String, String>{
        'plugin.json': manifestBody(
          'https://agent-plugins.org/schemas/1.0.0/plugin.schema.json',
        ),
      });
    });

    test('emits every supported key in answer order for claude', () {
      final package = _emitter.emit(
        _source(metadata: metadata),
        PluginTarget.claude,
      );

      _expectPackage(package, PluginTarget.claude, <String, String>{
        '.claude-plugin/plugin.json': manifestBody(
          'https://json.schemastore.org/claude-code-plugin-manifest.json',
        ),
      });
    });

    test('emits every supported key in answer order for antigravity', () {
      final package = _emitter.emit(
        _source(metadata: metadata),
        PluginTarget.antigravity,
      );

      _expectPackage(package, PluginTarget.antigravity, <String, String>{
        'plugin.json': manifestBody(
          'https://antigravity.google/schemas/v1/plugin.json',
        ),
      });
    });

    test('omits unset metadata keys and emits a name-only author', () {
      final package = _emitter.emit(
        _source(
          metadata: const PluginMetadata(
            name: 'demo-plugin',
            author: PluginAuthor(name: 'Ada Lovelace'),
          ),
        ),
        PluginTarget.portable,
      );

      _expectPackage(package, PluginTarget.portable, <String, String>{
        'plugin.json': '''
{
  "\$schema": "https://agent-plugins.org/schemas/1.0.0/plugin.schema.json",
  "name": "demo-plugin",
  "author": {
    "name": "Ada Lovelace"
  }
}
''',
      });
    });
  });

  group('skills', () {
    final skills = <PluginSkill>[
      PluginSkill(
        name: 'reviewer',
        files: <String, List<int>>{
          'SKILL.md': _bytes(
            '---\nname: reviewer\ndescription: Reviews code.\n---\n',
          ),
          'references/api.md': _bytes('# API\n'),
          'scripts/check.sh': _bytes('#!/bin/sh\necho ok\n'),
        },
      ),
    ];

    Map<String, String> skillFiles(PluginEmittedPackage package) =>
        <String, String>{
          for (final MapEntry(:key, :value) in _files(package).entries)
            if (key.startsWith('skills/')) key: value,
        };

    test('emits identical skills bytes for every target', () {
      final portable = _emitter.emit(
        _source(skills: skills),
        PluginTarget.portable,
      );
      final claude = _emitter.emit(
        _source(skills: skills),
        PluginTarget.claude,
      );
      final antigravity = _emitter.emit(
        _source(skills: skills),
        PluginTarget.antigravity,
      );

      final expected = <String, String>{
        'skills/reviewer/SKILL.md':
            '---\nname: reviewer\ndescription: Reviews code.\n---\n',
        'skills/reviewer/references/api.md': '# API\n',
        'skills/reviewer/scripts/check.sh': '#!/bin/sh\necho ok\n',
      };
      expect(skillFiles(portable), expected);
      expect(skillFiles(claude), expected);
      expect(skillFiles(antigravity), expected);
      expect(
        [for (final file in portable.files) file.path],
        containsAll(<String>[
          'plugin.json',
          'skills/reviewer/SKILL.md',
          'skills/reviewer/references/api.md',
          'skills/reviewer/scripts/check.sh',
        ]),
      );
    });
  });

  group('mcp', () {
    final servers = <PluginMcpServer>[
      PluginMcpServer(
        name: 'local-tools',
        transport: McpTransport.stdio,
        command: 'node',
        args: const <String>['server.js'],
        env: const <String, String>{'API_TOKEN': 'literal'},
      ),
      PluginMcpServer(
        name: 'remote-api',
        transport: McpTransport.http,
        url: 'https://mcp.example.com/v1',
        headers: const <String, String>{'Authorization': 'Bearer token'},
      ),
    ];

    test('emits the portable mcp.json envelope', () {
      final package = _emitter.emit(
        _source(mcpServers: servers),
        PluginTarget.portable,
      );
      final files = _files(package);

      expect([for (final file in package.files) file.path]..sort(), <String>[
        'mcp.json',
        'plugin.json',
      ]);
      expect(files['plugin.json'], contains('"name": "demo-plugin"'));
      expect(files['mcp.json'], '''
{
  "\$schema": "https://agent-plugins.org/schemas/1.0.0/mcp.schema.json",
  "mcpServers": {
    "local-tools": {
      "type": "stdio",
      "command": "node",
      "args": [
        "server.js"
      ],
      "env": {
        "API_TOKEN": "literal"
      }
    },
    "remote-api": {
      "type": "streamable-http",
      "url": "https://mcp.example.com/v1",
      "headers": {
        "Authorization": "Bearer token"
      }
    }
  }
}
''');
    });

    test('emits the claude .mcp.json envelope', () {
      final package = _emitter.emit(
        _source(mcpServers: servers),
        PluginTarget.claude,
      );
      final files = _files(package);

      expect([for (final file in package.files) file.path]..sort(), <String>[
        '.claude-plugin/plugin.json',
        '.mcp.json',
      ]);
      expect(files['.mcp.json'], '''
{
  "mcpServers": {
    "local-tools": {
      "type": "stdio",
      "command": "node",
      "args": [
        "server.js"
      ],
      "env": {
        "API_TOKEN": "literal"
      }
    },
    "remote-api": {
      "type": "http",
      "url": "https://mcp.example.com/v1",
      "headers": {
        "Authorization": "Bearer token"
      }
    }
  }
}
''');
    });

    test('emits the antigravity mcp_config.json envelope', () {
      final package = _emitter.emit(
        _source(mcpServers: servers),
        PluginTarget.antigravity,
      );
      final files = _files(package);

      expect([for (final file in package.files) file.path]..sort(), <String>[
        'mcp_config.json',
        'plugin.json',
      ]);
      expect(files['mcp_config.json'], '''
{
  "mcpServers": {
    "local-tools": {
      "command": "node",
      "args": [
        "server.js"
      ],
      "env": {
        "API_TOKEN": "literal"
      }
    },
    "remote-api": {
      "serverUrl": "https://mcp.example.com/v1",
      "headers": {
        "Authorization": "Bearer token"
      }
    }
  }
}
''');
    });

    test('omits the MCP file when no servers are authored', () {
      for (final target in PluginTarget.values) {
        final package = _emitter.emit(_source(), target);
        expect([
          for (final file in package.files) file.path,
        ], isNot(contains(PluginTargetDescriptor.of(target).mcpFileName)));
      }
    });

    test('emits cwd for portable and antigravity stdio entries', () {
      final withCwd = <PluginMcpServer>[
        PluginMcpServer(
          name: 'tools',
          transport: McpTransport.stdio,
          command: 'node',
          cwd: './tools',
        ),
      ];

      final portable = _files(
        _emitter.emit(_source(mcpServers: withCwd), PluginTarget.portable),
      );
      expect(portable['mcp.json'], contains('"cwd": "./tools"'));

      final antigravity = _files(
        _emitter.emit(_source(mcpServers: withCwd), PluginTarget.antigravity),
      );
      expect(antigravity['mcp_config.json'], contains('"cwd": "./tools"'));
    });

    test('refuses cwd for claude, which has no documented equivalent', () {
      final withCwd = <PluginMcpServer>[
        PluginMcpServer(
          name: 'tools',
          transport: McpTransport.stdio,
          command: 'node',
          cwd: './tools',
        ),
      ];

      expect(
        () => _emitter.emit(_source(mcpServers: withCwd), PluginTarget.claude),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exitCode',
            2,
          ),
        ),
      );
    });
  });

  group('refusals', () {
    test('rejects a manifest name invalid for the selected target', () {
      // "demo.plugin" is valid portable but not strict kebab-case.
      expect(
        () => _emitter.emit(
          _source(name: 'demo.plugin'),
          PluginTarget.antigravity,
        ),
        throwsA(isA<MambaException>()),
      );
      expect(
        () =>
            _emitter.emit(_source(name: 'demo.plugin'), PluginTarget.portable),
        returnsNormally,
      );
    });

    test('rejects a blank manifest name', () {
      expect(
        () => _emitter.emit(_source(name: ''), PluginTarget.portable),
        throwsA(isA<MambaException>()),
      );
    });

    test('rejects a stdio server without a command', () {
      expect(
        () => _emitter.emit(
          _source(
            mcpServers: <PluginMcpServer>[
              PluginMcpServer(name: 'broken', transport: McpTransport.stdio),
            ],
          ),
          PluginTarget.portable,
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('rejects an http server without a url', () {
      expect(
        () => _emitter.emit(
          _source(
            mcpServers: <PluginMcpServer>[
              PluginMcpServer(name: 'broken', transport: McpTransport.http),
            ],
          ),
          PluginTarget.portable,
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('rejects transport-inconsistent server fields', () {
      expect(
        () => _emitter.emit(
          _source(
            mcpServers: <PluginMcpServer>[
              PluginMcpServer(
                name: 'mixed',
                transport: McpTransport.stdio,
                command: 'node',
                url: 'https://mcp.example.com',
              ),
            ],
          ),
          PluginTarget.portable,
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('rejects duplicate MCP server names', () {
      PluginMcpServer server() => PluginMcpServer(
        name: 'dup',
        transport: McpTransport.stdio,
        command: 'node',
      );
      expect(
        () => _emitter.emit(
          _source(mcpServers: <PluginMcpServer>[server(), server()]),
          PluginTarget.portable,
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('rejects duplicate skill names', () {
      PluginSkill skill() => PluginSkill(
        name: 'dup',
        files: <String, List<int>>{'SKILL.md': _bytes('---\n---\n')},
      );
      expect(
        () => _emitter.emit(
          _source(skills: <PluginSkill>[skill(), skill()]),
          PluginTarget.portable,
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('rejects a skill name that escapes the skills directory', () {
      expect(
        () => _emitter.emit(
          _source(
            skills: <PluginSkill>[
              PluginSkill(
                name: '..',
                files: const <String, List<int>>{'SKILL.md': <int>[]},
              ),
            ],
          ),
          PluginTarget.portable,
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('rejects a skill without SKILL.md', () {
      expect(
        () => _emitter.emit(
          _source(
            skills: <PluginSkill>[
              PluginSkill(
                name: 'empty',
                files: const <String, List<int>>{'notes.md': <int>[]},
              ),
            ],
          ),
          PluginTarget.portable,
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('rejects a skill file path that escapes the package', () {
      expect(
        () => _emitter.emit(
          _source(
            skills: <PluginSkill>[
              PluginSkill(
                name: 'reviewer',
                files: const <String, List<int>>{
                  'SKILL.md': <int>[],
                  '../escape.txt': <int>[],
                },
              ),
            ],
          ),
          PluginTarget.portable,
        ),
        throwsA(isA<MambaException>()),
      );
    });
  });
}
