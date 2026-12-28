@Tags(['host-integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/src/plugin/plugin_package_report.dart';
import 'package:agent_resource/src/plugin/plugin_package_validator.dart';
import 'package:agent_resource/src/plugin/portable_plugin_package_report.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/skill_validation.dart';
import 'package:mamba/mamba.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/trusted_temp.dart';

const _validator = PluginPackageValidator();

const _claudeSchema =
    'https://json.schemastore.org/claude-code-plugin-manifest.json';
const _antigravitySchema = 'https://antigravity.google/schemas/v1/plugin.json';

Map<String, Object?> _portableManifest({String name = 'demo-plugin'}) =>
    <String, Object?>{r'$schema': portablePluginManifestSchema, 'name': name};

Map<String, Object?> _claudeManifest({String name = 'demo-plugin'}) =>
    <String, Object?>{
      r'$schema': _claudeSchema,
      'name': name,
      'version': '1.0.0',
      'description': 'A demo.',
      'author': <String, Object?>{'name': 'A'},
    };

Map<String, Object?> _antigravityManifest({String name = 'demo-plugin'}) =>
    <String, Object?>{
      r'$schema': _antigravitySchema,
      'name': name,
      'version': '1.0.0',
      'description': 'A demo.',
      'author': <String, Object?>{'name': 'A'},
    };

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

void _writeSkill(String root, String name, [String? frontmatter]) {
  _writeText(
    p.join(root, 'skills', name, 'SKILL.md'),
    frontmatter ??
        '---\nname: $name\n'
            'description: A skill.\n---\n',
  );
}

List<String> _codes(PluginPackageReport report) => [
  for (final diagnostic in report.diagnostics) diagnostic.code,
];

List<String> _errorCodes(PluginPackageReport report) => [
  for (final diagnostic in report.diagnostics)
    if (diagnostic.severity == DiagnosticSeverity.error) diagnostic.code,
];

List<String> _notAssessedPaths(PluginPackageReport report) => [
  for (final entry in report.notAssessed) entry.path,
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
    sandbox = createTrustedTempPathSync('plugin_package_validator_');
    root = p.join(sandbox, 'demo-plugin');
    Directory(root).createSync();
  });

  tearDown(() {
    Directory(sandbox).deleteSync(recursive: true);
  });

  group('portable adaptation', () {
    test('validates an intact portable package into the common report', () {
      _writeJson(p.join(root, 'plugin.json'), _portableManifest());
      _writeSkill(root, 'demo');
      _writeJson(p.join(root, 'mcp.json'), {
        r'$schema': portablePluginMcpSchema,
        'mcpServers': {
          'local': {'type': 'stdio', 'command': 'demo'},
        },
      });
      Directory(p.join(root, 'com.example.client')).createSync();

      final report = _validator.validate(root, PluginTarget.portable);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect(report.diagnostics, isEmpty);
      expect(report.target, PluginTarget.portable);
      expect(report.manifestName, 'demo-plugin');
      expect(report.skills, hasLength(1));
      expect(report.skills.single.name, 'demo');
      expect(report.skills.single.path, 'skills/demo');
      expect(report.mcpState, PluginPackageMcpState.nonEmpty);
      expect(report.mcpServerNames, ['local']);
      expect(_notAssessedPaths(report), ['com.example.client/']);
    });

    test('keeps portable diagnostic codes for a corrupted manifest', () {
      _writeJson(p.join(root, 'plugin.json'), <String, Object?>{});

      final report = _validator.validate(root, PluginTarget.portable);

      expect(report.valid, isFalse);
      expect(_errorCodes(report), [
        'PLUGIN_SCHEMA_MISSING',
        'PLUGIN_NAME_MISSING',
      ]);
    });

    test(
      'appends skill frontmatter diagnostics re-anchored to the package',
      () {
        _writeJson(p.join(root, 'plugin.json'), _portableManifest());
        _writeSkill(root, 'demo', '---\nname: demo\n---\n');

        final report = _validator.validate(root, PluginTarget.portable);

        expect(report.valid, isFalse);
        expect(report.diagnostics, hasLength(1));
        final diagnostic = report.diagnostics.single;
        expect(diagnostic.code, 'DESCRIPTION_REQUIRED');
        expect(diagnostic.field, 'skills/demo/SKILL.md:description');
      },
    );

    test('reads a contained SKILL.md link through for frontmatter', () {
      _writeJson(p.join(root, 'plugin.json'), _portableManifest());
      _writeText(p.join(root, 'skills', 'demo', 'real.md'), 'not a marker');
      Link(p.join(root, 'skills', 'demo', 'SKILL.md'))
          .createSync(p.join('real.md'));

      final report = _validator.validate(root, PluginTarget.portable);

      // The link resolves inside the package, so the marker is read; its
      // content is not frontmatter, producing the structural diagnostic.
      expect(_errorCodes(report), ['FRONTMATTER_MISSING']);
      expect(report.diagnostics.single.field, 'skills/demo/SKILL.md');
    });
  });

  group('claude', () {
    void writeClaudePackage() {
      _writeJson(
        p.join(root, '.claude-plugin', 'plugin.json'),
        _claudeManifest(),
      );
      _writeJson(p.join(root, '.mcp.json'), {
        'mcpServers': {
          'web': {'type': 'http', 'url': 'https://example.com'},
        },
      });
      _writeSkill(root, 'demo');
    }

    test('validates an intact claude package', () {
      writeClaudePackage();
      Directory(p.join(root, 'commands')).createSync();
      _writeJson(p.join(root, '.claude-plugin', 'plugin.json'), {
        ..._claudeManifest(),
        'userConfig': <String, Object?>{},
      });

      final report = _validator.validate(root, PluginTarget.claude);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect(report.diagnostics, isEmpty);
      expect(report.target, PluginTarget.claude);
      expect(report.manifestName, 'demo-plugin');
      expect(report.mcpState, PluginPackageMcpState.nonEmpty);
      expect(report.mcpServerNames, ['web']);
      expect(
        _notAssessedPaths(report),
        containsAll(<String>[
          'commands',
          '.claude-plugin/plugin.json:"userConfig"',
        ]),
      );
    });

    test('reports a missing claude manifest', () {
      Directory(p.join(root, '.claude-plugin')).createSync();

      final report = _validator.validate(root, PluginTarget.claude);

      expect(_errorCodes(report), ['PLUGIN_MANIFEST_MISSING']);
    });

    test('treats claude \$schema as an optional editor convenience', () {
      _writeJson(p.join(root, '.claude-plugin', 'plugin.json'), {
        'name': 'demo-plugin',
      });
      var report = _validator.validate(root, PluginTarget.claude);
      expect(report.diagnostics, isEmpty);

      _writeJson(p.join(root, '.claude-plugin', 'plugin.json'), {
        ..._claudeManifest(),
        r'$schema': 'https://example.com/schema.json',
      });
      report = _validator.validate(root, PluginTarget.claude);
      expect(report.diagnostics, isEmpty);

      _writeJson(p.join(root, '.claude-plugin', 'plugin.json'), {
        ..._claudeManifest(),
        r'$schema': 4,
      });
      report = _validator.validate(root, PluginTarget.claude);
      expect(_errorCodes(report), ['PLUGIN_MANIFEST_FIELD_INVALID']);
    });

    test('enforces the kebab-case name without a length bound', () {
      for (final name in <String>[
        'Demo-Plugin',
        'demo.plugin',
        'demo_plugin',
      ]) {
        _writeJson(p.join(root, '.claude-plugin', 'plugin.json'), {
          ..._claudeManifest(),
          'name': name,
        });
        final report = _validator.validate(root, PluginTarget.claude);
        expect(_errorCodes(report), ['PLUGIN_NAME_INVALID'], reason: name);
        expect(report.manifestName, isNull);
      }

      _writeJson(p.join(root, '.claude-plugin', 'plugin.json'), {
        ..._claudeManifest(),
        'name': 'x' * 65,
      });
      final report = _validator.validate(root, PluginTarget.claude);
      expect(report.diagnostics, isEmpty);
      expect(report.manifestName, 'x' * 65);
    });

    test('rejects manifest fields outside the documented set', () {
      _writeJson(p.join(root, '.claude-plugin', 'plugin.json'), {
        ..._claudeManifest(),
        'bogus': 1,
      });

      final report = _validator.validate(root, PluginTarget.claude);

      expect(_errorCodes(report), ['PLUGIN_MANIFEST_UNKNOWN_FIELD']);
    });

    test('requires author.name when author is present', () {
      for (final author in <Object?>[
        <String, Object?>{'email': 'a@b.c'},
        'a string',
        42,
      ]) {
        _writeJson(p.join(root, '.claude-plugin', 'plugin.json'), {
          ..._claudeManifest(),
          'author': author,
        });
        final report = _validator.validate(root, PluginTarget.claude);
        expect(_errorCodes(report), [
          'PLUGIN_MANIFEST_FIELD_INVALID',
        ], reason: '$author');
      }

      _writeJson(p.join(root, '.claude-plugin', 'plugin.json'), {
        ..._claudeManifest(),
        'author': <String, Object?>{'name': 'A', 'email': 'a@b.c'},
      });
      final report = _validator.validate(root, PluginTarget.claude);
      expect(report.diagnostics, isEmpty);
    });

    test('type-checks the shared metadata core', () {
      _writeJson(p.join(root, '.claude-plugin', 'plugin.json'), {
        ..._claudeManifest(),
        'version': 1,
        'keywords': <Object?>['a', 2],
      });

      final report = _validator.validate(root, PluginTarget.claude);

      expect(_errorCodes(report), [
        'PLUGIN_MANIFEST_FIELD_INVALID',
        'PLUGIN_MANIFEST_FIELD_INVALID',
      ]);
      expect(report.diagnostics[0].field, 'version');
      expect(report.diagnostics[1].field, 'keywords[1]');
    });

    test('enforces the .mcp.json envelope', () {
      _writeJson(
        p.join(root, '.claude-plugin', 'plugin.json'),
        _claudeManifest(),
      );
      _writeJson(p.join(root, '.mcp.json'), <String, Object?>{});
      var report = _validator.validate(root, PluginTarget.claude);
      expect(_errorCodes(report), ['PLUGIN_MCP_SERVERS_MISSING']);
      expect(report.mcpState, PluginPackageMcpState.invalid);

      _writeJson(p.join(root, '.mcp.json'), {
        'mcpServers': <Object?>[],
        'extra': 1,
      });
      report = _validator.validate(root, PluginTarget.claude);
      expect(_errorCodes(report), [
        'PLUGIN_MCP_UNKNOWN_FIELD',
        'PLUGIN_MCP_SERVERS_TYPE',
      ]);
    });

    test('validates MCP entries with the claude contract', () {
      _writeJson(
        p.join(root, '.claude-plugin', 'plugin.json'),
        _claudeManifest(),
      );
      _writeJson(p.join(root, '.mcp.json'), {
        'mcpServers': {
          'web': {'url': 'https://example.com'},
          'broken': 5,
        },
      });

      final report = _validator.validate(root, PluginTarget.claude);

      // Server entries are validated in sorted key order: "broken" then
      // "web".
      expect(_errorCodes(report), [
        'PLUGIN_MCP_SERVER_INVALID',
        'MCP_TYPE_REQUIRED',
      ]);
      expect(report.mcpServerNames, ['broken', 'web']);
      expect(report.diagnostics[1].field, '.mcp.json:mcpServers."web"."type"');
    });

    test('inventories every harness-exclusive member as not assessed', () {
      _writeJson(p.join(root, '.claude-plugin', 'plugin.json'), {
        ..._claudeManifest(),
        'commands': <String, Object?>{},
        'hooks': <String, Object?>{},
        'defaultEnabled': true,
      });
      for (final directory in <String>['commands', 'hooks']) {
        Directory(p.join(root, directory)).createSync();
      }

      final report = _validator.validate(root, PluginTarget.claude);

      expect(report.diagnostics, isEmpty);
      expect(report.valid, isTrue);
      expect(_notAssessedPaths(report), <String>[
        '.claude-plugin/plugin.json:"commands"',
        '.claude-plugin/plugin.json:"defaultEnabled"',
        '.claude-plugin/plugin.json:"hooks"',
        'commands',
        'hooks',
      ]);
    });
  });

  group('antigravity', () {
    void writeAntigravityPackage() {
      _writeJson(p.join(root, 'plugin.json'), {
        ..._antigravityManifest(),
        'displayName': 'Demo',
        'suggestedPrompts': <String>['one'],
      });
      _writeJson(p.join(root, 'mcp_config.json'), {
        'mcpServers': {
          'local': {
            'command': 'demo',
            'args': <String>['run'],
            'cwd': r'${PLUGIN_ROOT}/bin',
          },
          'remote': {'serverUrl': 'https://example.com'},
        },
      });
      _writeSkill(root, 'demo');
      Directory(p.join(root, 'rules')).createSync();
    }

    test('validates an intact antigravity package', () {
      writeAntigravityPackage();

      final report = _validator.validate(root, PluginTarget.antigravity);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect(report.diagnostics, isEmpty);
      expect(report.target, PluginTarget.antigravity);
      expect(report.manifestName, 'demo-plugin');
      expect(report.mcpState, PluginPackageMcpState.nonEmpty);
      expect(report.mcpServerNames, ['local', 'remote']);
      expect(_notAssessedPaths(report), ['rules']);
    });

    test('uses .antigravity-plugin/plugin.json as the effective manifest', () {
      _writeJson(p.join(root, 'plugin.json'), {
        ..._antigravityManifest(),
        'name': 'root-name',
      });
      _writeJson(p.join(root, '.antigravity-plugin', 'plugin.json'), {
        ..._antigravityManifest(),
        'name': 'nested-name',
      });

      final report = _validator.validate(root, PluginTarget.antigravity);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect(report.manifestName, 'nested-name');
    });

    test('enforces strict kebab-case without a length bound', () {
      for (final name in <String>['demo.plugin', 'Demo-Plugin']) {
        _writeJson(p.join(root, 'plugin.json'), {
          ..._antigravityManifest(),
          'name': name,
        });
        final report = _validator.validate(root, PluginTarget.antigravity);
        expect(_errorCodes(report), ['PLUGIN_NAME_INVALID'], reason: name);
      }

      _writeJson(p.join(root, 'plugin.json'), {
        ..._antigravityManifest(),
        'name': 'x' * 65,
      });
      final report = _validator.validate(root, PluginTarget.antigravity);
      expect(report.diagnostics, isEmpty);
    });

    test('accepts string or object author per the antigravity schema', () {
      _writeJson(p.join(root, 'plugin.json'), {
        ..._antigravityManifest(),
        'author': 'A User',
      });
      var report = _validator.validate(root, PluginTarget.antigravity);
      expect(report.diagnostics, isEmpty);

      _writeJson(p.join(root, 'plugin.json'), {
        ..._antigravityManifest(),
        'author': <String, Object?>{'name': 'A', 'bogus': 1},
      });
      report = _validator.validate(root, PluginTarget.antigravity);
      expect(_errorCodes(report), ['PLUGIN_MANIFEST_FIELD_INVALID']);

      _writeJson(p.join(root, 'plugin.json'), {
        ..._antigravityManifest(),
        'author': 42,
      });
      report = _validator.validate(root, PluginTarget.antigravity);
      expect(_errorCodes(report), ['PLUGIN_MANIFEST_FIELD_INVALID']);
    });

    test('validates mcp_config.json entries with the antigravity contract', () {
      _writeJson(p.join(root, 'plugin.json'), _antigravityManifest());
      _writeJson(p.join(root, 'mcp_config.json'), {
        'mcpServers': {
          'typed': {'type': 'stdio', 'command': 'demo'},
          'conflicted': {
            'serverUrl': 'https://a.example',
            'url': 'https://b.example',
          },
        },
      });

      final report = _validator.validate(root, PluginTarget.antigravity);

      expect(_errorCodes(report), ['MCP_TRANSPORT_CONFLICT', 'UNKNOWN_FIELD']);
      expect(report.mcpState, PluginPackageMcpState.invalid);
    });

    test(r'checks ${PLUGIN_ROOT} and ${PLUGIN_DATA} cwd containment', () {
      _writeJson(p.join(root, 'plugin.json'), _antigravityManifest());
      _writeJson(p.join(root, 'mcp_config.json'), {
        'mcpServers': {
          'escape': {'command': 'demo', 'cwd': r'${PLUGIN_ROOT}/../out'},
          'data': {'command': 'demo', 'cwd': r'${PLUGIN_DATA}/../../out'},
          'ok': {'command': 'demo', 'cwd': r'${PLUGIN_DATA}/state'},
        },
      });

      final report = _validator.validate(root, PluginTarget.antigravity);

      // Server entries are validated in sorted key order: "data" then
      // "escape"; "ok" stays clean.
      expect(_errorCodes(report), [
        'PLUGIN_MCP_PATH_ESCAPE',
        'PLUGIN_MCP_PATH_ESCAPE',
      ]);
      expect(report.diagnostics[0].field, contains('data'));
      expect(report.diagnostics[1].field, contains('escape'));
    });

    test('inventories harness-exclusive fields and directories', () {
      _writeJson(p.join(root, 'plugin.json'), {
        ..._antigravityManifest(),
        'extensions': <String, Object?>{},
        'skills': 'demo',
        'disabled': true,
      });
      for (final directory in <String>['rules', 'hooks']) {
        Directory(p.join(root, directory)).createSync();
      }

      final report = _validator.validate(root, PluginTarget.antigravity);

      expect(report.diagnostics, isEmpty);
      expect(_notAssessedPaths(report), <String>[
        'hooks',
        'plugin.json:"disabled"',
        'plugin.json:"extensions"',
        'plugin.json:"skills"',
        'rules',
      ]);
    });
  });

  group('containment', () {
    // The harness targets share the portable containment walk: every link
    // in the tree must resolve inside the package root, and reads through
    // contained links are followed. These are the claude/antigravity halves
    // of the portable containment matrix.
    test('claude: refuses a manifest link that resolves outside the root', () {
      _writeJson(p.join(sandbox, 'manifest.json'), _claudeManifest());
      Directory(p.join(root, '.claude-plugin')).createSync();
      Link(p.join(root, '.claude-plugin', 'plugin.json'))
          .createSync(p.join(sandbox, 'manifest.json'));

      final report = _validator.validate(root, PluginTarget.claude);

      expect(report.valid, isFalse);
      expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
      expect(report.diagnostics.single.field, '.claude-plugin/plugin.json');
      expect(report.manifestName, isNull);
    });

    test(
      'claude: refuses an .mcp.json link that resolves outside the root',
      () {
        _writeJson(
          p.join(root, '.claude-plugin', 'plugin.json'),
          _claudeManifest(),
        );
        _writeJson(p.join(sandbox, 'mcp.json'), <String, Object?>{
          'mcpServers': <String, Object?>{},
        });
        Link(p.join(root, '.mcp.json')).createSync(p.join(sandbox, 'mcp.json'));

        final report = _validator.validate(root, PluginTarget.claude);

        expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
        expect(report.diagnostics.single.field, '.mcp.json');
        expect(report.mcpState, PluginPackageMcpState.invalid);
      },
    );

    test('claude: refuses a skills link that resolves outside the root', () {
      _writeJson(
        p.join(root, '.claude-plugin', 'plugin.json'),
        _claudeManifest(),
      );
      _writeSkill(p.join(sandbox, 'elsewhere'), 'stolen');
      Link(p.join(root, 'skills')).createSync(p.join(sandbox, 'elsewhere'));

      final report = _validator.validate(root, PluginTarget.claude);

      expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
      expect(report.diagnostics.single.field, 'skills');
      expect(report.skills, isEmpty);
    });

    test('claude: skips a Skill whose directory link escapes the root', () {
      _writeJson(
        p.join(root, '.claude-plugin', 'plugin.json'),
        _claudeManifest(),
      );
      _writeSkill(root, 'kept');
      _writeSkill(sandbox, 'stolen');
      Link(p.join(root, 'skills', 'stolen'))
          .createSync(p.join(sandbox, 'skills', 'stolen'));

      final report = _validator.validate(root, PluginTarget.claude);

      expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
      expect(report.diagnostics.single.field, 'skills/stolen');
      expect([for (final skill in report.skills) skill.name], ['kept']);
    });

    test('claude: refuses any nested package link that escapes the root', () {
      _writeJson(
        p.join(root, '.claude-plugin', 'plugin.json'),
        _claudeManifest(),
      );
      _writeSkill(root, 'alpha');
      _writeText(p.join(sandbox, 'secret.txt'), 'x');
      Link(p.join(root, 'skills', 'alpha', 'references', 'secret'))
          .createSync(p.join(sandbox, 'secret.txt'), recursive: true);

      final report = _validator.validate(root, PluginTarget.claude);

      expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
      expect(report.diagnostics.single.field, 'skills/alpha/references/secret');
    });

    test('claude: follows package links that stay inside the root', () {
      _writeJson(p.join(root, 'meta', 'manifest.json'), _claudeManifest());
      Directory(p.join(root, '.claude-plugin')).createSync();
      // The link lives in .claude-plugin/, so its target is relative to
      // that directory.
      Link(p.join(root, '.claude-plugin', 'plugin.json'))
          .createSync(p.join('..', 'meta', 'manifest.json'));
      _writeJson(p.join(root, 'meta', 'mcp.json'), <String, Object?>{
        'mcpServers': <String, Object?>{
          'web': <String, Object?>{
            'type': 'http',
            'url': 'https://example.com',
          },
        },
      });
      Link(p.join(root, '.mcp.json')).createSync(p.join('meta', 'mcp.json'));
      _writeSkill(root, 'demo');

      final report = _validator.validate(root, PluginTarget.claude);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect(report.manifestName, 'demo-plugin');
      expect(report.mcpState, PluginPackageMcpState.nonEmpty);
      expect(report.mcpServerNames, ['web']);
    });

    test('antigravity: refuses a plugin.json link outside the root', () {
      _writeJson(p.join(sandbox, 'plugin.json'), _antigravityManifest());
      Link(p.join(root, 'plugin.json')).createSync(p.join('..', 'plugin.json'));

      final report = _validator.validate(root, PluginTarget.antigravity);

      expect(report.valid, isFalse);
      expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
      expect(report.diagnostics.single.field, 'plugin.json');
      expect(report.manifestName, isNull);
    });

    test('antigravity: refuses an mcp_config.json link outside the root', () {
      _writeJson(p.join(root, 'plugin.json'), _antigravityManifest());
      _writeJson(p.join(sandbox, 'mcp_config.json'), <String, Object?>{
        'mcpServers': <String, Object?>{},
      });
      Link(p.join(root, 'mcp_config.json'))
          .createSync(p.join(sandbox, 'mcp_config.json'));

      final report = _validator.validate(root, PluginTarget.antigravity);

      expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
      expect(report.diagnostics.single.field, 'mcp_config.json');
      expect(report.mcpState, PluginPackageMcpState.invalid);
    });

    test('antigravity: refuses a skills link outside the root', () {
      _writeJson(p.join(root, 'plugin.json'), _antigravityManifest());
      _writeSkill(p.join(sandbox, 'elsewhere'), 'stolen');
      Link(p.join(root, 'skills')).createSync(p.join(sandbox, 'elsewhere'));

      final report = _validator.validate(root, PluginTarget.antigravity);

      expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
      expect(report.diagnostics.single.field, 'skills');
      expect(report.skills, isEmpty);
    });

    test('antigravity: refuses a dangling link outside the root', () {
      _writeJson(p.join(root, 'plugin.json'), _antigravityManifest());
      Link(p.join(root, 'ghost')).createSync(p.join('..', 'missing', 'target'));

      final report = _validator.validate(root, PluginTarget.antigravity);

      expect(_errorCodes(report), ['PLUGIN_PATH_ESCAPE']);
      expect(report.diagnostics.single.field, 'ghost');
    });
  });

  group('common', () {
    test('refuses a blank root for every target', () {
      for (final target in PluginTarget.values) {
        expect(
          () => _validator.validate('  ', target),
          throwsA(isA<MambaException>()),
          reason: target.name,
        );
      }
    });

    test('reports a missing root as a verdict, not a refusal', () {
      final report = _validator.validate(
        p.join(sandbox, 'missing'),
        PluginTarget.claude,
      );

      expect(report.valid, isFalse);
      expect(_errorCodes(report), ['PLUGIN_ROOT_MISSING']);
    });

    test('reports a file root as a verdict, not a refusal', () {
      _writeText(p.join(sandbox, 'file'), '');

      final report = _validator.validate(
        p.join(sandbox, 'file'),
        PluginTarget.antigravity,
      );

      expect(report.valid, isFalse);
      expect(_errorCodes(report), ['PLUGIN_ROOT_TYPE']);
    });

    test('leaves the package tree byte-identical', () {
      _writeJson(
        p.join(root, '.claude-plugin', 'plugin.json'),
        _claudeManifest(),
      );
      _writeJson(p.join(root, '.mcp.json'), {
        'mcpServers': {
          'web': {'type': 'http', 'url': 'https://example.com'},
        },
      });
      _writeSkill(root, 'demo');
      Directory(p.join(root, 'commands')).createSync();
      final before = _snapshot(root);

      _validator.validate(root, PluginTarget.claude);

      expect(_snapshot(root), before);
    });
  });
}
