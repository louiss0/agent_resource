@Tags(['host-integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/src/plugin/plugin_package_report.dart';
import 'package:agent_resource/src/plugin/plugin_package_validator.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/skill_validation.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/trusted_temp.dart';

const _validator = PluginPackageValidator();
const _claudeSchema =
    'https://json.schemastore.org/claude-code-plugin-manifest.json';
const _antigravitySchema = 'https://antigravity.google/schemas/v1/plugin.json';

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

void _writeClaudeManifest(
  String root, [
  Map<String, Object?> extra = const {},
]) {
  _writeJson(p.join(root, '.claude-plugin', 'plugin.json'), <String, Object?>{
    r'$schema': _claudeSchema,
    'name': 'demo-plugin',
    ...extra,
  });
}

void _writeAntigravityManifest(
  String root, [
  Map<String, Object?> extra = const {},
]) {
  _writeJson(p.join(root, 'plugin.json'), <String, Object?>{
    r'$schema': _antigravitySchema,
    'name': 'demo-plugin',
    ...extra,
  });
}

String _agent(String frontmatter) => '---\n$frontmatter---\nBody.\n';

List<String> _codes(PluginPackageReport report) => [
  for (final diagnostic in report.diagnostics) diagnostic.code,
];

List<String> _errors(PluginPackageReport report) => [
  for (final diagnostic in report.diagnostics)
    if (diagnostic.severity == DiagnosticSeverity.error) diagnostic.code,
];

void main() {
  late String sandbox;
  late String root;

  setUp(() {
    sandbox = createTrustedTempPathSync('plugin_agent_validation_');
    root = p.join(sandbox, 'demo-plugin');
    Directory(root).createSync();
  });

  tearDown(() {
    Directory(sandbox).deleteSync(recursive: true);
  });

  group('claude agent inventory', () {
    test(
      'recursively inventories agents with scoped names and schema support',
      () {
        _writeClaudeManifest(root);
        _writeText(
          p.join(root, 'agents', 'review', 'security.md'),
          _agent(
            'name: audit\n'
            'description: Reviews security-sensitive changes.\n'
            'tools: read, grep\n'
            'model: inherit\n'
            'effort: high\n'
            'color: blue\n',
          ),
        );
        _writeText(
          p.join(root, 'agents', 'fallback.md'),
          _agent(
            'description: Uses the documented filename fallback.\n'
            'permissionMode: plan\n',
          ),
        );

        final report = _validator.validate(root, PluginTarget.claude);

        expect(report.valid, isTrue, reason: _codes(report).join(', '));
        expect(_errors(report), isEmpty);
        expect(report.agents.map((agent) => agent.name), [
          'fallback',
          'review:audit',
        ]);
        expect(report.agents.map((agent) => agent.path), [
          'agents/fallback.md',
          'agents/review/security.md',
        ]);
        expect(report.diagnostics.map((diagnostic) => diagnostic.code), [
          'PLUGIN_AGENT_FIELD_IGNORED',
        ]);
      },
    );

    test('manifest agents replace the recursive default scan', () {
      _writeClaudeManifest(root, <String, Object?>{
        'agents': './custom/review/security.md',
      });
      _writeText(
        p.join(root, 'agents', 'ignored.md'),
        _agent('name: ignored\ndescription: Ignored.\n'),
      );
      _writeText(
        p.join(root, 'custom', 'review', 'security.md'),
        _agent('name: audit\ndescription: Audits.\n'),
      );

      final report = _validator.validate(root, PluginTarget.claude);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect(report.agents, hasLength(1));
      expect(report.agents.single.name, 'audit');
      expect(report.agents.single.path, 'custom/review/security.md');
      expect(report.agents.single.layout, 'manifest');
    });

    test('diagnoses duplicate effective agent names deterministically', () {
      _writeClaudeManifest(root);
      for (final name in ['a', 'b']) {
        _writeText(
          p.join(root, 'agents', '$name.md'),
          _agent('name: reviewer\ndescription: Agent $name.\n'),
        );
      }

      final report = _validator.validate(root, PluginTarget.claude);

      expect(report.valid, isFalse);
      expect(_errors(report), ['PLUGIN_AGENT_DUPLICATE_NAME']);
      expect(report.diagnostics.single.field, 'agents/b.md');
    });

    test('validates Claude frontmatter types and enums', () {
      _writeClaudeManifest(root);
      _writeText(
        p.join(root, 'agents', 'broken.md'),
        _agent(
          'name: bad:name\n'
          'description: 4\n'
          'tools: [read, 2]\n'
          'permissionMode: sometimes\n'
          'memory: elsewhere\n'
          'effort: enormous\n'
          'isolation: container\n'
          'color: invisible\n'
          'experimental:\n'
          '  cacheTtl: 10m\n',
        ),
      );

      final report = _validator.validate(root, PluginTarget.claude);

      expect(report.valid, isFalse);
      expect(_errors(report), [
        'PLUGIN_AGENT_NAME_INVALID',
        'PLUGIN_AGENT_DESCRIPTION_INVALID',
        'PLUGIN_AGENT_FIELD_INVALID',
        'PLUGIN_AGENT_FIELD_INVALID',
        'PLUGIN_AGENT_FIELD_INVALID',
        'PLUGIN_AGENT_FIELD_INVALID',
        'PLUGIN_AGENT_FIELD_INVALID',
        'PLUGIN_AGENT_FIELD_INVALID',
      ]);
    });
  });

  group('antigravity agent inventory', () {
    test('inventories flat and exact lowercase agent.md directory forms', () {
      _writeAntigravityManifest(root);
      _writeText(
        p.join(root, 'agents', 'flat.md'),
        _agent(
          'name: flat-agent\n'
          'description: Flat agent.\n'
          'tools:\n'
          '  - read_file\n'
          'model: flash_lite\n'
          'commandExecutionPolicy: sandbox\n'
          'mainAgent: true\n',
        ),
      );
      _writeText(
        p.join(root, 'agents', 'directory-agent', 'agent.md'),
        _agent(
          'name: directory-agent\n'
          'description: Directory agent.\n'
          'inheritMcp: false\n',
        ),
      );

      final report = _validator.validate(root, PluginTarget.antigravity);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect(report.diagnostics, isEmpty);
      expect(report.agents.map((agent) => agent.name), [
        'directory-agent',
        'flat-agent',
      ]);
      expect(report.agents.map((agent) => agent.layout), ['directory', 'flat']);
    });

    test('does not recurse into deeper Antigravity agent directories', () {
      _writeAntigravityManifest(root);
      _writeText(
        p.join(root, 'agents', 'nested', 'deeper', 'agent.md'),
        _agent('name: deep\ndescription: Deep.\n'),
      );

      final report = _validator.validate(root, PluginTarget.antigravity);

      expect(report.agents, isEmpty);
      expect(report.valid, isTrue);
      expect(report.diagnostics.map((diagnostic) => diagnostic.code), [
        'PLUGIN_AGENT_LAYOUT_INVALID',
      ]);
      expect(report.diagnostics.single.severity, DiagnosticSeverity.warning);
    });

    test('requires name and description and validates field shapes', () {
      _writeAntigravityManifest(root);
      _writeText(
        p.join(root, 'agents', 'broken.md'),
        _agent(
          'tools: read_file\n'
          'model: bogus\n'
          'commandExecutionPolicy: sometimes\n'
          'mainAgent: yes\n'
          'skills: deploy-service\n',
        ),
      );

      final report = _validator.validate(root, PluginTarget.antigravity);

      expect(report.valid, isFalse);
      expect(_errors(report), [
        'PLUGIN_AGENT_NAME_MISSING',
        'PLUGIN_AGENT_DESCRIPTION_MISSING',
        'PLUGIN_AGENT_FIELD_INVALID',
        'PLUGIN_AGENT_FIELD_INVALID',
        'PLUGIN_AGENT_FIELD_INVALID',
        'PLUGIN_AGENT_FIELD_INVALID',
        'PLUGIN_AGENT_FIELD_INVALID',
      ]);
    });

    test('diagnoses case-insensitive duplicate Antigravity names', () {
      _writeAntigravityManifest(root);
      _writeText(
        p.join(root, 'agents', 'one.md'),
        _agent('name: Reviewer\ndescription: One.\n'),
      );
      _writeText(
        p.join(root, 'agents', 'two.md'),
        _agent('name: reviewer\ndescription: Two.\n'),
      );

      final report = _validator.validate(root, PluginTarget.antigravity);

      expect(report.valid, isFalse);
      expect(_errors(report), ['PLUGIN_AGENT_DUPLICATE_NAME_CASE']);
    });
  });

  group('presentation validation', () {
    test(
      'accepts safe Claude icon and strict absolute HTTP(S) presentation URLs',
      () {
        _writeClaudeManifest(root, <String, Object?>{
          'displayName': 'Demo Plugin',
          'icon': './assets/icon.png',
          'documentationUrl': 'http://example.com/docs',
          'supportUrl': 'https://example.com/support',
          'privacyPolicyUrl': 'https://example.com/privacy',
          'termsOfServiceUrl': 'https://example.com/terms',
        });
        _writeText(p.join(root, 'assets', 'icon.png'), 'png-bytes');

        final report = _validator.validate(root, PluginTarget.claude);

        expect(report.valid, isTrue, reason: _codes(report).join(', '));
        expect(report.diagnostics, isEmpty);
      },
    );

    test('rejects missing Claude icon assets and non-strict URLs', () {
      _writeClaudeManifest(root, <String, Object?>{
        'icon': './assets/missing.png',
        'documentationUrl': 'ftp://example.com/docs',
        'supportUrl': 'not-a-url',
      });

      final report = _validator.validate(root, PluginTarget.claude);

      expect(report.valid, isFalse);
      expect(_errors(report), [
        'PLUGIN_PRESENTATION_ASSET_MISSING',
        'PLUGIN_PRESENTATION_URL_INVALID',
        'PLUGIN_PRESENTATION_URL_INVALID',
      ]);
    });

    test('rejects non-asset and unsupported-extension Claude icons', () {
      _writeClaudeManifest(root, <String, Object?>{'icon': './icon.png'});
      _writeText(p.join(root, 'icon.png'), 'png');
      var report = _validator.validate(root, PluginTarget.claude);
      expect(_errors(report), ['PLUGIN_PRESENTATION_ASSET_PATH']);

      _writeClaudeManifest(root, <String, Object?>{'icon': './assets/x.gif'});
      _writeText(p.join(root, 'assets', 'x.gif'), 'gif');
      report = _validator.validate(root, PluginTarget.claude);
      expect(_errors(report), ['PLUGIN_PRESENTATION_ASSET_TYPE']);
    });

    test('accepts safe Antigravity logo and validates suggested prompts', () {
      _writeAntigravityManifest(root, <String, Object?>{
        'displayName': 'Demo Plugin',
        'logo': 'assets/logo.webp',
        'suggestedPrompts': <String>['one', 'two', 'three'],
      });
      _writeText(p.join(root, 'assets', 'logo.webp'), 'webp');

      final report = _validator.validate(root, PluginTarget.antigravity);

      expect(report.valid, isTrue, reason: _codes(report).join(', '));
      expect(report.diagnostics, isEmpty);
    });

    test('rejects invalid Antigravity presentation shapes and remote logo', () {
      _writeAntigravityManifest(root, <String, Object?>{
        'displayName': 4,
        'logo': 'https://storage.googleapis.com/logo.png',
        'suggestedPrompts': <Object?>['ok', ' ', 4, 'extra'],
      });

      final report = _validator.validate(root, PluginTarget.antigravity);

      expect(report.valid, isFalse);
      expect(_errors(report), [
        'PLUGIN_MANIFEST_FIELD_INVALID',
        'PLUGIN_PRESENTATION_ASSET_PATH',
        'PLUGIN_PRESENTATION_FIELD_INVALID',
        'PLUGIN_PRESENTATION_FIELD_INVALID',
        'PLUGIN_PRESENTATION_FIELD_INVALID',
      ]);
    });
  });
}
