@Tags(['host-integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/src/plugin/portable_plugin_package_report.dart';
import 'package:agent_resource/src/plugin/portable_plugin_package_validator.dart';
import 'package:agent_resource/src/skill_validation.dart';
import 'package:mamba/mamba.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/trusted_temp.dart';

const _validator = PortablePluginPackageValidator();

/// Permission tests need POSIX modes and a user that modes actually bind.
final Object _permissionSkip = Platform.isWindows
    ? 'POSIX permissions are not available on Windows.'
    : _runningAsRoot()
    ? 'File modes do not restrict the root user.'
    : false;

bool _runningAsRoot() {
  final result = Process.runSync('id', ['-u']);
  return result.exitCode == 0 && (result.stdout as String).trim() == '0';
}

Map<String, Object?> _manifest({String name = 'demo-plugin'}) =>
    <String, Object?>{r'$schema': portablePluginManifestSchema, 'name': name};

void _writeJson(String path, Object? value) {
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(jsonEncode(value));
}

void _writeText(String path, String content) {
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(content);
}

void _writeSkill(String root, String name) => _writeText(
  p.join(root, 'skills', name, 'SKILL.md'),
  '---\nname: $name\n'
  'description: A skill.\n---\n',
);

List<String> _codes(PortablePluginPackageReport report) => [
  for (final diagnostic in report.diagnostics) diagnostic.code,
];

List<String> _errorCodes(PortablePluginPackageReport report) => [
  for (final diagnostic in report.diagnostics)
    if (diagnostic.severity == DiagnosticSeverity.error) diagnostic.code,
];

/// A snapshot of every path, type and file content under [root].
Map<String, String> _snapshot(String root) => {
  for (final entity in Directory(
    root,
  ).listSync(recursive: true, followLinks: false))
    p.relative(entity.path, from: root): switch (entity) {
      File() => 'file:${entity.readAsStringSync()}',
      Link() => 'link:${entity.targetSync()}',
      _ => 'directory',
    },
};

void main() {
  late String sandbox;
  late String root;

  setUp(() {
    sandbox = createTrustedTempPathSync('portable_plugin_validator_');
    root = p.join(sandbox, 'demo-plugin');
    Directory(root).createSync();
  });

  tearDown(() {
    Directory(sandbox).deleteSync(recursive: true);
  });

  group('manifest', () {
    test('accepts a minimal 1.0.0 manifest', () {
      _writeJson(p.join(root, 'plugin.json'), _manifest());

      final report = _validator.validate(root);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect(report.diagnostics, isEmpty);
      expect(report.root, root);
      expect(report.manifestName, 'demo-plugin');
      expect(report.skills, isEmpty);
      expect(report.mcpState, PortablePluginMcpState.absent);
      expect(report.extensionNamespaces, isEmpty);
    });

    test('accepts every permitted metadata field', () {
      _writeJson(p.join(root, 'plugin.json'), {
        ..._manifest(),
        'version': 'not-semver',
        'description': 'A demo.',
        'author': {'name': 'A', 'email': 'nope', 'url': 'nope'},
        'homepage': 'nope',
        'repository': 'nope',
        'license': 'nope',
        'keywords': ['a', 'b'],
        'extensions': <String, Object?>{},
      });

      final report = _validator.validate(root);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
    });

    test('requires a root plugin.json', () {
      final report = _validator.validate(root);

      expect(report.valid, isFalse);
      expect(_errorCodes(report), ['PLUGIN_MANIFEST_MISSING']);
      expect(report.manifestName, isNull);
    });

    test('requires plugin.json to be a regular file', () {
      Directory(p.join(root, 'plugin.json')).createSync();

      final report = _validator.validate(root);

      expect(_errorCodes(report), ['PLUGIN_MANIFEST_TYPE']);
    });

    test('diagnoses malformed JSON', () {
      _writeText(p.join(root, 'plugin.json'), '{"name": ');

      final report = _validator.validate(root);

      expect(_errorCodes(report), ['PLUGIN_MANIFEST_JSON']);
    });

    test('diagnoses invalid UTF-8 as malformed JSON', () {
      File(p.join(root, 'plugin.json')).writeAsBytesSync([0x7b, 0xff, 0x7d]);

      final report = _validator.validate(root);

      expect(_errorCodes(report), ['PLUGIN_MANIFEST_JSON']);
    });

    test('requires a top-level object', () {
      _writeJson(p.join(root, 'plugin.json'), ['demo-plugin']);

      final report = _validator.validate(root);

      expect(_errorCodes(report), ['PLUGIN_MANIFEST_OBJECT']);
    });

    test('requires the canonical 1.0.0 schema', () {
      _writeJson(p.join(root, 'plugin.json'), {'name': 'demo-plugin'});

      final report = _validator.validate(root);

      expect(_errorCodes(report), ['PLUGIN_SCHEMA_MISSING']);
      expect(report.diagnostics.single.field, r'$schema');
    });

    test('refuses an unsupported Agent Plugins version', () {
      _writeJson(p.join(root, 'plugin.json'), {
        r'$schema':
            'https://agent-plugins.org/schemas/1.1.0/plugin.schema.json',
        'name': 'demo-plugin',
      });

      final report = _validator.validate(root);

      expect(_errorCodes(report), ['PLUGIN_SCHEMA_UNSUPPORTED']);
      expect(report.diagnostics.single.message, contains('1.1.0'));
    });

    test('refuses a non-string schema', () {
      _writeJson(p.join(root, 'plugin.json'), {
        r'$schema': 1,
        'name': 'demo-plugin',
      });

      final report = _validator.validate(root);

      expect(_errorCodes(report), ['PLUGIN_SCHEMA_UNSUPPORTED']);
    });

    test('requires a name', () {
      _writeJson(p.join(root, 'plugin.json'), {
        r'$schema': portablePluginManifestSchema,
      });

      final report = _validator.validate(root);

      expect(_errorCodes(report), ['PLUGIN_NAME_MISSING']);
      expect(report.manifestName, isNull);
    });

    for (final name in ['my-plugin', 'acme.tools', 'lint3r', 'a', 'a' * 64]) {
      test('accepts the name "$name"', () {
        _writeJson(p.join(root, 'plugin.json'), _manifest(name: name));

        final report = _validator.validate(root);

        expect(report.valid, isTrue, reason: _codes(report).join(', '));
        expect(report.manifestName, name);
      });
    }

    for (final name in [
      'My-Plugin',
      '-start',
      'end-',
      '.start',
      'has--double',
      'too.many..dots',
      '',
      'a' * 65,
      'under_score',
      'spa ce',
    ]) {
      test('refuses the name "$name"', () {
        _writeJson(p.join(root, 'plugin.json'), _manifest(name: name));

        final report = _validator.validate(root);

        expect(_errorCodes(report), ['PLUGIN_NAME_INVALID']);
        expect(report.diagnostics.single.field, 'name');
        expect(report.manifestName, isNull);
      });
    }

    test('refuses a non-string name', () {
      _writeJson(p.join(root, 'plugin.json'), {
        r'$schema': portablePluginManifestSchema,
        'name': 7,
      });

      final report = _validator.validate(root);

      expect(_errorCodes(report), ['PLUGIN_NAME_INVALID']);
    });

    test('diagnoses a top-level hooks key as nonconforming', () {
      _writeJson(p.join(root, 'plugin.json'), {
        ..._manifest(),
        'hooks': {'PreToolUse': <Object?>[]},
      });

      final report = _validator.validate(root);

      expect(report.valid, isFalse);
      expect(_errorCodes(report), ['PLUGIN_MANIFEST_UNKNOWN_FIELD']);
      expect(report.diagnostics.single.field, 'hooks');
      expect(report.manifestName, 'demo-plugin');
    });

    test('diagnoses every nonconforming top-level key', () {
      _writeJson(p.join(root, 'plugin.json'), {
        ..._manifest(),
        'skills': './skills',
        'mcpServers': <String, Object?>{},
      });

      final report = _validator.validate(root);

      expect(
        [for (final diagnostic in report.diagnostics) diagnostic.field],
        ['skills', 'mcpServers'],
      );
    });

    for (final (field, value) in <(String, Object?)>[
      ('version', 1),
      ('description', false),
      ('homepage', <Object?>[]),
      ('repository', 2),
      ('license', <String, Object?>{}),
      ('keywords', 'a'),
      ('keywords', [1]),
      ('author', 'A'),
      ('author', {'name': 1}),
      ('author', {'twitter': 'a'}),
      ('extensions', 'com.example'),
      ('extensions', {'com.example.client': true}),
    ]) {
      test('refuses $field = ${jsonEncode(value)}', () {
        _writeJson(p.join(root, 'plugin.json'), {..._manifest(), field: value});

        final report = _validator.validate(root);

        expect(report.valid, isFalse);
        expect(_errorCodes(report), hasLength(1));
        expect(report.diagnostics.single.field, startsWith(field));
      });
    }
  });

  group('skills', () {
    setUp(() => _writeJson(p.join(root, 'plugin.json'), _manifest()));

    test('treats an absent skills directory as no Skills', () {
      final report = _validator.validate(root);

      expect(report.valid, isTrue);
      expect(report.skills, isEmpty);
    });

    test('inventories immediate children with SKILL.md, sorted', () {
      _writeSkill(root, 'zeta');
      _writeSkill(root, 'alpha');
      _writeText(p.join(root, 'skills', 'alpha', 'references', 'a.md'), '');

      final report = _validator.validate(root);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect(
        [for (final skill in report.skills) (skill.name, skill.path)],
        [('alpha', 'skills/alpha'), ('zeta', 'skills/zeta')],
      );
    });

    test('does not search deeper descendants', () {
      _writeSkill(p.join(root, 'skills', 'group'), 'nested');

      final report = _validator.validate(root);

      expect(report.skills, isEmpty);
      expect(_codes(report), ['PLUGIN_SKILL_MARKER_MISSING']);
      expect(report.valid, isTrue);
    });

    test('ignores files directly inside skills', () {
      _writeText(p.join(root, 'skills', 'README.md'), '');

      final report = _validator.validate(root);

      expect(report.skills, isEmpty);
      expect(report.diagnostics, isEmpty);
    });

    test('does not count a SKILL.md that is not a regular file', () {
      Directory(p.join(root, 'skills', 'odd', 'SKILL.md'))
          .createSync(recursive: true);

      final report = _validator.validate(root);

      expect(report.skills, isEmpty);
      expect(_codes(report), ['PLUGIN_SKILL_MARKER_TYPE']);
    });

    test('refuses a skills path that is not a directory', () {
      _writeText(p.join(root, 'skills'), '');

      final report = _validator.validate(root);

      expect(_errorCodes(report), ['PLUGIN_SKILLS_TYPE']);
    });

    test('follows a SKILL.md link that stays inside the root', () {
      _writeText(p.join(root, 'shared', 'SKILL.md'), '---\n---\n');
      Directory(p.join(root, 'skills', 'linked')).createSync(recursive: true);
      Link(p.join(root, 'skills', 'linked', 'SKILL.md'))
          .createSync(p.join('..', '..', 'shared', 'SKILL.md'));

      final report = _validator.validate(root);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect([for (final skill in report.skills) skill.name], ['linked']);
    });
  });

  group('mcp.json', () {
    setUp(() => _writeJson(p.join(root, 'plugin.json'), _manifest()));

    Map<String, Object?> mcp(Object? servers) => <String, Object?>{
      r'$schema': portablePluginMcpSchema,
      'mcpServers': servers,
    };

    PortablePluginPackageReport validateMcp(Object? config) {
      _writeJson(p.join(root, 'mcp.json'), config);
      return _validator.validate(root);
    }

    test('reports absent', () {
      final report = _validator.validate(root);

      expect(report.mcpState, PortablePluginMcpState.absent);
      expect(report.mcpServerNames, isEmpty);
    });

    test('reports empty for an empty mcpServers object', () {
      final report = validateMcp(mcp(<String, Object?>{}));

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect(report.mcpState, PortablePluginMcpState.empty);
    });

    test('reports non-empty with sorted server names', () {
      final report = validateMcp(
        mcp({
          'remote': {
            'type': 'streamable-http',
            'url': 'https://example.com/mcp',
            'headers': {'X-Tenant': 'public'},
          },
          'legacy': {'type': 'sse', 'url': 'http://127.0.0.1:8080/sse'},
          'local': {
            'type': 'stdio',
            'command': 'npx',
            'args': ['--data', r'${PLUGIN_DATA}/x'],
            'env': {'CONFIG': r'${PLUGIN_ROOT}/config.json'},
            'cwd': r'${PLUGIN_ROOT}',
          },
          'bundled': {
            'type': 'stdio',
            'command': './bin/server',
            'cwd': './data',
          },
          'loopback': {'type': 'streamable-http', 'url': 'http://localhost/'},
        }),
      );

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect(report.mcpState, PortablePluginMcpState.nonEmpty);
      expect(report.mcpServerNames, [
        'bundled',
        'legacy',
        'local',
        'loopback',
        'remote',
      ]);
    });

    for (final (description, config, code) in <(String, Object?, String)>[
      ('malformed JSON', null, 'PLUGIN_MCP_JSON'),
      ('a non-object document', <Object?>[], 'PLUGIN_MCP_OBJECT'),
      (
        'a missing schema',
        {'mcpServers': <String, Object?>{}},
        'PLUGIN_MCP_SCHEMA_MISSING',
      ),
      (
        'an unsupported schema version',
        {
          r'$schema': 'https://agent-plugins.org/schemas/1.1.0/mcp.schema.json',
          'mcpServers': <String, Object?>{},
        },
        'PLUGIN_MCP_SCHEMA_UNSUPPORTED',
      ),
      (
        'the manifest schema in mcp.json',
        {
          r'$schema': portablePluginManifestSchema,
          'mcpServers': <String, Object?>{},
        },
        'PLUGIN_MCP_SCHEMA_UNSUPPORTED',
      ),
      (
        'missing mcpServers',
        {r'$schema': portablePluginMcpSchema},
        'PLUGIN_MCP_SERVERS_MISSING',
      ),
      (
        'a non-object mcpServers',
        {r'$schema': portablePluginMcpSchema, 'mcpServers': <Object?>[]},
        'PLUGIN_MCP_SERVERS_TYPE',
      ),
      (
        'an unknown top-level field',
        {
          r'$schema': portablePluginMcpSchema,
          'mcpServers': <String, Object?>{},
          'servers': <String, Object?>{},
        },
        'PLUGIN_MCP_UNKNOWN_FIELD',
      ),
    ]) {
      test('reports invalid for $description', () {
        if (config == null) {
          _writeText(p.join(root, 'mcp.json'), '{');
        } else {
          _writeJson(p.join(root, 'mcp.json'), config);
        }

        final report = _validator.validate(root);

        expect(report.mcpState, PortablePluginMcpState.invalid);
        expect(report.valid, isFalse);
        expect(_errorCodes(report), [code]);
      });
    }

    test('reports invalid when mcp.json is not a regular file', () {
      Directory(p.join(root, 'mcp.json')).createSync();

      final report = _validator.validate(root);

      expect(report.mcpState, PortablePluginMcpState.invalid);
      expect(_errorCodes(report), ['PLUGIN_MCP_TYPE']);
    });

    test('reports a version mismatch with plugin.json', () {
      _writeJson(p.join(root, 'plugin.json'), {
        r'$schema':
            'https://agent-plugins.org/schemas/1.1.0/plugin.schema.json',
        'name': 'demo-plugin',
      });

      final report = validateMcp(mcp(<String, Object?>{}));

      expect(report.mcpState, PortablePluginMcpState.invalid);
      expect(_errorCodes(report), [
        'PLUGIN_SCHEMA_UNSUPPORTED',
        'PLUGIN_MCP_SCHEMA_MISMATCH',
      ]);
    });

    for (final (description, server) in <(String, Object?)>[
      ('a non-object entry', 'npx'),
      ('a missing type', {'command': 'npx'}),
      ('an unknown type', {'type': 'websocket', 'url': 'wss://a.example'}),
      ('a missing stdio command', {'type': 'stdio'}),
      ('an empty stdio command', {'type': 'stdio', 'command': ''}),
      ('a path command without ./', {'type': 'stdio', 'command': 'bin/x'}),
      (
        'a field from another variant',
        {'type': 'stdio', 'command': 'npx', 'url': 'https://example.com'},
      ),
      (
        'non-string args',
        {
          'type': 'stdio',
          'command': 'npx',
          'args': [1],
        },
      ),
      (
        'a reserved env name',
        {
          'type': 'stdio',
          'command': 'npx',
          'env': {'PLUGIN_ROOT': '/'},
        },
      ),
      (
        'a non-string env value',
        {
          'type': 'stdio',
          'command': 'npx',
          'env': {'A': 1},
        },
      ),
      ('an unrooted cwd', {'type': 'stdio', 'command': 'npx', 'cwd': 'data'}),
      ('a missing url', {'type': 'streamable-http'}),
      ('a non-HTTP url', {'type': 'sse', 'url': 'ftp://example.com'}),
      (
        'plain HTTP to a remote host',
        {'type': 'streamable-http', 'url': 'http://example.com/mcp'},
      ),
      (
        'url user information',
        {'type': 'streamable-http', 'url': 'https://user@example.com/mcp'},
      ),
      (
        'a url fragment',
        {'type': 'streamable-http', 'url': 'https://example.com/mcp#x'},
      ),
      (
        'duplicate header casing',
        {
          'type': 'streamable-http',
          'url': 'https://example.com/mcp',
          'headers': {'X-A': '1', 'x-a': '2'},
        },
      ),
      (
        'an invalid header name',
        {
          'type': 'streamable-http',
          'url': 'https://example.com/mcp',
          'headers': {'X A': '1'},
        },
      ),
      (
        'a stdio field on a remote server',
        {
          'type': 'streamable-http',
          'url': 'https://example.com/mcp',
          'command': 'npx',
        },
      ),
    ]) {
      test('reports invalid for $description', () {
        final report = validateMcp(mcp({'server': server}));

        expect(report.mcpState, PortablePluginMcpState.invalid);
        expect(report.mcpServerNames, ['server']);
        expect(_errorCodes(report).toSet(), {'PLUGIN_MCP_SERVER_INVALID'});
        expect(report.diagnostics.first.field, startsWith('mcp.json:'));
      });
    }

    for (final (field, value) in <(String, String)>[
      ('command', './../outside'),
      ('cwd', './../outside'),
      ('cwd', r'${PLUGIN_ROOT}/../outside'),
      ('cwd', r'${PLUGIN_DATA}/../outside'),
      ('cwd', r'${PLUGIN_DATA}/cache/../../../etc'),
    ]) {
      test('diagnoses a $field "$value" that escapes the root', () {
        final report = validateMcp(
          mcp({
            'server': {'type': 'stdio', 'command': 'npx', field: value},
          }),
        );

        expect(report.mcpState, PortablePluginMcpState.invalid);
        expect(_errorCodes(report), ['PLUGIN_MCP_PATH_ESCAPE']);
      });
    }

    for (final cwd in [
      r'${PLUGIN_DATA}',
      r'${PLUGIN_DATA}/',
      r'${PLUGIN_DATA}/cache/../state/./x',
    ]) {
      test('accepts a cwd "$cwd" that stays inside the data directory', () {
        final report = validateMcp(
          mcp({
            'server': {'type': 'stdio', 'command': 'npx', 'cwd': cwd},
          }),
        );

        expect(report.mcpState, PortablePluginMcpState.nonEmpty);
        expect(report.diagnostics, isEmpty);
      });
    }

    test('diagnoses a command that escapes through a link', () {
      Link(p.join(root, 'bin')).createSync(sandbox);

      final report = validateMcp(
        mcp({
          'server': {'type': 'stdio', 'command': './bin/server'},
        }),
      );

      expect(report.mcpState, PortablePluginMcpState.invalid);
      expect(_errorCodes(report), [
        'PLUGIN_PATH_ESCAPE',
        'PLUGIN_MCP_PATH_ESCAPE',
      ]);
    });
  });

  group('extensions', () {
    test('reports manifest namespaces without interpreting them', () {
      _writeJson(p.join(root, 'plugin.json'), {
        ..._manifest(),
        'extensions': {
          'com.example.client': {
            'hooks': 'anything',
            'nested': {'deep': true},
          },
          'dev.agent-resource': <String, Object?>{},
        },
      });

      final report = _validator.validate(root);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect(
        [
          for (final namespace in report.extensionNamespaces)
            namespace.toJson(),
        ],
        [
          {
            'namespace': 'com.example.client',
            'sources': ['manifest'],
          },
          {
            'namespace': 'dev.agent-resource',
            'sources': ['manifest'],
          },
        ],
      );
    });

    test('reports top-level extension directories and merges sources', () {
      _writeJson(p.join(root, 'plugin.json'), {
        ..._manifest(),
        'extensions': {'com.example.client': <String, Object?>{}},
      });
      _writeText(p.join(root, 'com.example.client', 'hooks', 'h.json'), '{}');
      _writeText(p.join(root, 'io.other.tool', 'x'), '');
      _writeText(p.join(root, 'CHANGELOG.md'), '');
      Directory(p.join(root, '.github')).createSync();
      Directory(p.join(root, 'docs')).createSync();

      final report = _validator.validate(root);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect(
        [
          for (final namespace in report.extensionNamespaces)
            namespace.toJson(),
        ],
        [
          {
            'namespace': 'com.example.client',
            'sources': ['manifest', 'directory'],
          },
          {
            'namespace': 'io.other.tool',
            'sources': ['directory'],
          },
        ],
      );
    });

    for (final namespace in ['example', 'hooks', '.com.example', 'com..x']) {
      test('refuses the non-reverse-domain namespace "$namespace"', () {
        _writeJson(p.join(root, 'plugin.json'), {
          ..._manifest(),
          'extensions': {namespace: <String, Object?>{}},
        });

        final report = _validator.validate(root);

        expect(_errorCodes(report), ['PLUGIN_EXTENSION_NAMESPACE_INVALID']);
        expect(report.extensionNamespaces, isEmpty);
      });
    }
  });

  group('containment', () {
    test('refuses a plugin.json link that resolves outside the root', () {
      _writeJson(p.join(sandbox, 'plugin.json'), _manifest());
      Link(p.join(root, 'plugin.json')).createSync(p.join('..', 'plugin.json'));

      final report = _validator.validate(root);

      expect(report.valid, isFalse);
      expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
      expect(report.diagnostics.single.field, 'plugin.json');
      expect(report.manifestName, isNull);
    });

    test('follows a plugin.json link that stays inside the root', () {
      _writeJson(p.join(root, 'meta', 'manifest.json'), _manifest());
      Link(p.join(root, 'plugin.json'))
          .createSync(p.join('meta', 'manifest.json'));

      final report = _validator.validate(root);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect(report.manifestName, 'demo-plugin');
    });

    test('refuses a skills link that resolves outside the root', () {
      _writeJson(p.join(root, 'plugin.json'), _manifest());
      _writeSkill(p.join(sandbox, 'elsewhere'), 'stolen');
      Link(p.join(root, 'skills')).createSync(p.join(sandbox, 'elsewhere'));

      final report = _validator.validate(root);

      expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
      expect(report.diagnostics.single.field, 'skills');
      expect(report.skills, isEmpty);
    });

    test('skips a Skill whose directory link escapes the root', () {
      _writeJson(p.join(root, 'plugin.json'), _manifest());
      _writeSkill(root, 'kept');
      _writeSkill(sandbox, 'stolen');
      Link(p.join(root, 'skills', 'stolen'))
          .createSync(p.join(sandbox, 'skills', 'stolen'));

      final report = _validator.validate(root);

      expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
      expect(report.diagnostics.single.field, 'skills/stolen');
      expect([for (final skill in report.skills) skill.name], ['kept']);
    });

    test('skips a Skill whose SKILL.md link escapes the root', () {
      _writeJson(p.join(root, 'plugin.json'), _manifest());
      _writeText(p.join(sandbox, 'SKILL.md'), '---\n---\n');
      Directory(p.join(root, 'skills', 'stolen')).createSync(recursive: true);
      Link(p.join(root, 'skills', 'stolen', 'SKILL.md'))
          .createSync(p.join('..', '..', '..', 'SKILL.md'));

      final report = _validator.validate(root);

      expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
      expect(report.diagnostics.single.field, 'skills/stolen/SKILL.md');
      expect(report.skills, isEmpty);
    });

    test('refuses an mcp.json link that resolves outside the root', () {
      _writeJson(p.join(root, 'plugin.json'), _manifest());
      _writeJson(p.join(sandbox, 'mcp.json'), {
        r'$schema': portablePluginMcpSchema,
        'mcpServers': <String, Object?>{},
      });
      Link(p.join(root, 'mcp.json')).createSync(p.join('..', 'mcp.json'));

      final report = _validator.validate(root);

      expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
      expect(report.mcpState, PortablePluginMcpState.invalid);
    });

    test('refuses an extension directory link that escapes the root', () {
      _writeJson(p.join(root, 'plugin.json'), _manifest());
      Link(p.join(root, 'com.example.client')).createSync(sandbox);

      final report = _validator.validate(root);

      expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
      expect(report.extensionNamespaces, isEmpty);
    });

    test('refuses any nested package link that escapes the root', () {
      _writeJson(p.join(root, 'plugin.json'), _manifest());
      _writeSkill(root, 'alpha');
      Link(p.join(root, 'skills', 'alpha', 'references', 'secret'))
          .createSync('/etc/hostname', recursive: true);

      final report = _validator.validate(root);

      expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
      expect(report.diagnostics.single.field, 'skills/alpha/references/secret');
    });

    test('refuses a dangling link whose target is outside the root', () {
      _writeJson(p.join(root, 'plugin.json'), _manifest());
      Link(p.join(root, 'ghost')).createSync(p.join('..', 'missing', 'target'));

      final report = _validator.validate(root);

      expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
      expect(report.diagnostics.single.field, 'ghost');
    });

    test('accepts links that stay inside the root', () {
      _writeJson(p.join(root, 'plugin.json'), _manifest());
      _writeSkill(root, 'alpha');
      Link(p.join(root, 'skills', 'beta')).createSync('alpha');
      Link(p.join(root, 'self')).createSync('.');
      Link(p.join(root, 'pending')).createSync('not-yet');

      final report = _validator.validate(root);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect(
        [for (final skill in report.skills) skill.name],
        ['alpha', 'beta'],
      );
    });

    test('tolerates a link loop inside the root', () {
      _writeJson(p.join(root, 'plugin.json'), _manifest());
      Link(p.join(root, 'loop-a')).createSync('loop-b');
      Link(p.join(root, 'loop-b')).createSync('loop-a');

      final report = _validator.validate(root);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
    });

    test('refuses a link loop that passes outside the root', () {
      _writeJson(p.join(root, 'plugin.json'), _manifest());
      final outside = p.join(sandbox, 'x');
      Link(p.join(root, 'a')).createSync(outside);
      Link(outside).createSync(p.join(root, 'a'));

      final report = _validator.validate(root);

      expect(report.valid, isFalse);
      expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
      expect(report.diagnostics.single.field, 'a');
    });

    test('validates a root reached through a link against its target', () {
      _writeJson(p.join(root, 'plugin.json'), _manifest());
      _writeSkill(root, 'alpha');
      final alias = p.join(sandbox, 'alias');
      Link(alias).createSync(root);

      final report = _validator.validate(alias);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect(report.root, alias);
      expect([for (final skill in report.skills) skill.name], ['alpha']);
    });
  });

  group('validation', () {
    test('never writes to the package', () {
      _writeJson(p.join(root, 'plugin.json'), {..._manifest(), 'hooks': 1});
      _writeSkill(root, 'alpha');
      _writeJson(p.join(root, 'mcp.json'), {'mcpServers': 1});
      Link(p.join(root, 'escape')).createSync(sandbox);
      final before = _snapshot(root);

      _validator.validate(root);

      expect(_snapshot(root), before);
    });

    for (final (label, file, prefix) in [
      ('plugin.json', 'plugin.json', 'PLUGIN_MANIFEST'),
      ('mcp.json', 'mcp.json', 'PLUGIN_MCP'),
    ]) {
      test('refuses a $label larger than 1 MiB', () {
        _writeJson(p.join(root, 'plugin.json'), _manifest());
        final document = jsonEncode(
          file == 'plugin.json'
              ? {..._manifest(), 'description': 'x' * 1048576}
              : {
                  r'$schema': portablePluginMcpSchema,
                  'mcpServers': <String, Object?>{},
                  'padding': 'x' * 1048576,
                },
        );
        _writeText(p.join(root, file), document);

        final report = _validator.validate(root);

        expect(report.valid, isFalse);
        expect(_errorCodes(report), ['${prefix}_SIZE_LIMIT']);
        expect(report.diagnostics.single.field, file);
        if (file == 'mcp.json') {
          expect(report.mcpState, PortablePluginMcpState.invalid);
        }
      });

      test('fails with status 1 for an unreadable $label', () {
        _writeJson(p.join(root, 'plugin.json'), _manifest());
        if (file == 'mcp.json') {
          _writeJson(p.join(root, 'mcp.json'), {
            r'$schema': portablePluginMcpSchema,
            'mcpServers': <String, Object?>{},
          });
        }
        final target = File(p.join(root, file));
        Process.runSync('chmod', ['000', target.path]);
        addTearDown(() => Process.runSync('chmod', ['644', target.path]));

        expect(
          () => _validator.validate(root),
          throwsA(
            isA<MambaException>()
                .having((error) => error.exitCode, 'exit code', 1)
                .having(
                  (error) => error.message,
                  'message',
                  contains('could not be read'),
                ),
          ),
        );
      }, skip: _permissionSkip);
    }

    test('fails with status 1 for an unreadable package directory', () {
      _writeJson(p.join(root, 'plugin.json'), _manifest());
      final locked = Directory(p.join(root, 'docs'))..createSync();
      Process.runSync('chmod', ['000', locked.path]);
      addTearDown(() => Process.runSync('chmod', ['755', locked.path]));

      expect(
        () => _validator.validate(root),
        throwsA(
          isA<MambaException>()
              .having((error) => error.exitCode, 'exit code', 1)
              .having(
                (error) => error.message,
                'message',
                contains('could not be listed'),
              ),
        ),
      );
    }, skip: _permissionSkip);

    test('fails with status 1 for an unreadable skills directory', () {
      _writeJson(p.join(root, 'plugin.json'), _manifest());
      final skills = Directory(p.join(root, 'skills'))..createSync();
      Process.runSync('chmod', ['000', skills.path]);
      addTearDown(() => Process.runSync('chmod', ['755', skills.path]));

      expect(
        () => _validator.validate(root),
        throwsA(
          isA<MambaException>()
              .having((error) => error.exitCode, 'exit code', 1)
              .having(
                (error) => error.message,
                'message',
                contains('could not be listed'),
              ),
        ),
      );
    }, skip: _permissionSkip);

    test('refuses a blank root before reading anything', () {
      expect(() => _validator.validate('  '), throwsA(isA<MambaException>()));
    });

    test('reports a missing root as invalid', () {
      final report = _validator.validate(p.join(sandbox, 'missing'));

      expect(_errorCodes(report), ['PLUGIN_ROOT_MISSING']);
    });

    test('reports a file root as invalid', () {
      _writeText(p.join(sandbox, 'file'), '');

      final report = _validator.validate(p.join(sandbox, 'file'));

      expect(_errorCodes(report), ['PLUGIN_ROOT_TYPE']);
    });

    test('serializes the typed report', () {
      _writeJson(p.join(root, 'plugin.json'), _manifest());
      _writeSkill(root, 'alpha');

      final json = _validator.validate(root).toJson();

      expect(json, containsPair('valid', true));
      expect(json, containsPair('specificationVersion', '1.0.0'));
      expect(json, containsPair('manifestName', 'demo-plugin'));
      expect(json['skills'], [
        {'name': 'alpha', 'path': 'skills/alpha'},
      ]);
      expect(json['mcp'], {'state': 'absent', 'servers': <String>[]});
      expect(json['extensionNamespaces'], isEmpty);
      expect(json['diagnostics'], isEmpty);
    });
  });
}
