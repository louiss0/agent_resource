@Tags(['host-integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/src/plugin/plugin_package_detection.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/plugin/portable_plugin_package_report.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/trusted_temp.dart';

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

void main() {
  late String sandbox;
  late String root;

  setUp(() {
    sandbox = createTrustedTempPathSync('plugin_detection_');
    root = p.join(sandbox, 'package');
    Directory(root).createSync();
  });

  tearDown(() {
    Directory(sandbox).deleteSync(recursive: true);
  });

  group('pluginPackageRootStatus', () {
    test('accepts a directory carrying .claude-plugin/', () {
      Directory(p.join(root, '.claude-plugin')).createSync();

      expect(pluginPackageRootStatus(root), PluginPackageRootStatus.eligible);
    });

    test('accepts a directory carrying .claude-plugin/plugin.json', () {
      _writeJson(p.join(root, '.claude-plugin', 'plugin.json'), {
        r'$schema': _claudeSchema,
        'name': 'demo-plugin',
      });

      expect(pluginPackageRootStatus(root), PluginPackageRootStatus.eligible);
    });

    test('accepts a directory carrying a root plugin.json of any type', () {
      Directory(p.join(root, 'plugin.json')).createSync();

      expect(pluginPackageRootStatus(root), PluginPackageRootStatus.eligible);
    });

    test('refuses a missing root', () {
      expect(
        pluginPackageRootStatus(p.join(sandbox, 'missing')),
        PluginPackageRootStatus.missing,
      );
    });

    test('refuses a file root', () {
      _writeText(p.join(sandbox, 'file'), '');

      expect(
        pluginPackageRootStatus(p.join(sandbox, 'file')),
        PluginPackageRootStatus.notDirectory,
      );
    });

    test('refuses a linked root even when it resolves to a directory', () {
      final target = p.join(sandbox, 'target');
      Directory(target).createSync();
      _writeJson(p.join(target, 'plugin.json'), {
        r'$schema': portablePluginManifestSchema,
        'name': 'demo-plugin',
      });
      final alias = p.join(sandbox, 'alias');
      Link(alias).createSync(target);

      expect(pluginPackageRootStatus(alias), PluginPackageRootStatus.linked);
    });

    test('refuses a directory without any target marker', () {
      expect(pluginPackageRootStatus(root), PluginPackageRootStatus.noMarker);
    });

    test('refuses a directory with only unrecognized content', () {
      _writeJson(p.join(root, 'skills', 'demo', 'SKILL.md'), {
        'name': 'demo',
        'description': 'A skill.',
      });
      _writeText(p.join(root, 'README.md'), '');

      expect(pluginPackageRootStatus(root), PluginPackageRootStatus.noMarker);
    });

    test('a .claude-plugin file is not a marker', () {
      _writeText(p.join(root, '.claude-plugin'), '');

      expect(pluginPackageRootStatus(root), PluginPackageRootStatus.noMarker);
    });
  });

  group('detectPluginPackageTarget', () {
    test('detects claude from .claude-plugin/plugin.json', () {
      _writeJson(p.join(root, '.claude-plugin', 'plugin.json'), {
        r'$schema': _claudeSchema,
        'name': 'demo-plugin',
      });

      final detection = detectPluginPackageTarget(root);

      expect(detection.kind, PluginTargetDetectionKind.detected);
      expect(detection.target, PluginTarget.claude);
    });

    test('detects claude from a .claude-plugin directory alone', () {
      Directory(p.join(root, '.claude-plugin')).createSync();

      final detection = detectPluginPackageTarget(root);

      expect(detection.kind, PluginTargetDetectionKind.detected);
      expect(detection.target, PluginTarget.claude);
    });

    test('detects portable from the canonical portable \$schema', () {
      _writeJson(p.join(root, 'plugin.json'), {
        r'$schema': portablePluginManifestSchema,
        'name': 'demo-plugin',
      });

      final detection = detectPluginPackageTarget(root);

      expect(detection.kind, PluginTargetDetectionKind.detected);
      expect(detection.target, PluginTarget.portable);
    });

    test('detects antigravity from the Antigravity \$schema', () {
      _writeJson(p.join(root, 'plugin.json'), {
        r'$schema': _antigravitySchema,
        'name': 'demo-plugin',
      });

      final detection = detectPluginPackageTarget(root);

      expect(detection.kind, PluginTargetDetectionKind.detected);
      expect(detection.target, PluginTarget.antigravity);
    });

    test('reports ambiguous when claude and portable markers coexist', () {
      Directory(p.join(root, '.claude-plugin')).createSync();
      _writeJson(p.join(root, 'plugin.json'), {
        r'$schema': portablePluginManifestSchema,
        'name': 'demo-plugin',
      });

      final detection = detectPluginPackageTarget(root);

      expect(detection.kind, PluginTargetDetectionKind.ambiguous);
      expect(detection.target, isNull);
    });

    test('reports ambiguous when claude and antigravity markers coexist', () {
      _writeJson(p.join(root, '.claude-plugin', 'plugin.json'), {
        'name': 'demo-plugin',
      });
      _writeJson(p.join(root, 'plugin.json'), {
        r'$schema': _antigravitySchema,
        'name': 'demo-plugin',
      });

      final detection = detectPluginPackageTarget(root);

      expect(detection.kind, PluginTargetDetectionKind.ambiguous);
      expect(detection.target, isNull);
    });

    for (final (description, document) in <(String, String)>[
      ('a missing \$schema', '{"name": "demo-plugin"}'),
      ('a non-string \$schema', '{"\$schema": 1, "name": "demo-plugin"}'),
      (
        'an unrecognized \$schema',
        '{"\$schema": "https://example.com/other.schema.json", "name": "x"}',
      ),
      (
        'a different Agent Plugins version',
        '{"\$schema": "https://agent-plugins.org/schemas/2.0.0/'
            'plugin.schema.json", "name": "x"}',
      ),
      (
        'the Claude SchemaStore \$schema at the root',
        '{"\$schema": "$_claudeSchema", "name": "demo-plugin"}',
      ),
      ('malformed JSON', '{'),
      ('a non-object document', '["demo-plugin"]'),
    ]) {
      test('reports undetected for $description', () {
        _writeText(p.join(root, 'plugin.json'), document);

        final detection = detectPluginPackageTarget(root);

        expect(detection.kind, PluginTargetDetectionKind.undetected);
        expect(detection.target, isNull);
      });
    }

    test('reports undetected when plugin.json is absent', () {
      final detection = detectPluginPackageTarget(root);

      expect(detection.kind, PluginTargetDetectionKind.undetected);
      expect(detection.target, isNull);
    });

    test('reports undetected when plugin.json is a directory', () {
      Directory(p.join(root, 'plugin.json')).createSync();

      final detection = detectPluginPackageTarget(root);

      expect(detection.kind, PluginTargetDetectionKind.undetected);
    });

    test('does not read a linked plugin.json for detection', () {
      _writeJson(p.join(sandbox, 'real.json'), {
        r'$schema': portablePluginManifestSchema,
        'name': 'demo-plugin',
      });
      Link(p.join(root, 'plugin.json')).createSync(p.join('..', 'real.json'));

      final detection = detectPluginPackageTarget(root);

      expect(detection.kind, PluginTargetDetectionKind.undetected);
    });

    test('detects antigravity from .antigravity-plugin/plugin.json', () {
      _writeJson(p.join(root, '.antigravity-plugin', 'plugin.json'), {
        r'$schema': _antigravitySchema,
        'name': 'demo-plugin',
      });

      expect(pluginPackageRootStatus(root), PluginPackageRootStatus.eligible);
      final detection = detectPluginPackageTarget(root);

      expect(detection.kind, PluginTargetDetectionKind.detected);
      expect(detection.target, PluginTarget.antigravity);
    });

    test(
      'nested antigravity evidence combines with a portable root marker',
      () {
        _writeJson(p.join(root, 'plugin.json'), {
          r'$schema': portablePluginManifestSchema,
          'name': 'demo-plugin',
        });
        _writeJson(p.join(root, '.antigravity-plugin', 'plugin.json'), {
          r'$schema': _antigravitySchema,
          'name': 'demo-plugin',
        });

        final detection = detectPluginPackageTarget(root);

        expect(detection.kind, PluginTargetDetectionKind.ambiguous);
      },
    );

    test('detects claude even when a root plugin.json carries another '
        '\$schema', () {
      Directory(p.join(root, '.claude-plugin')).createSync();
      _writeJson(p.join(root, 'plugin.json'), {
        r'$schema': 'https://example.com/other.schema.json',
        'name': 'demo-plugin',
      });

      final detection = detectPluginPackageTarget(root);

      expect(detection.kind, PluginTargetDetectionKind.detected);
      expect(detection.target, PluginTarget.claude);
    });
  });
}
