import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/src/plugin/portable_plugin_package_report.dart';
import 'package:agent_resource/src/plugin/portable_plugin_package_validator.dart';
import 'package:agent_resource/src/skill_validation.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/trusted_temp.dart';

const _validator = PortablePluginPackageValidator();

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
