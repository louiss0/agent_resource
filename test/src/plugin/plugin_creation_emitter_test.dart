import 'dart:convert';

import 'package:agent_resource/src/mcp/mcp_types.dart';
import 'package:agent_resource/src/plugin/plugin_package_emitter.dart';
import 'package:agent_resource/src/plugin/plugin_package_source.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

const _emitter = PluginPackageEmitter();

List<int> _bytes(String content) => utf8.encode(content);

Map<String, String> _files(PluginEmittedPackage package) => <String, String>{
  for (final file in package.files) file.path: utf8.decode(file.bytes),
};

void _expectExactTree(
  PluginEmittedPackage package,
  Map<String, String> expected,
) {
  final files = _files(package);
  expect(
    files.keys.toList(),
    expected.keys.toList()..sort(),
    reason: 'the physical file list is path-sorted',
  );
  for (final MapEntry(:key, :value) in expected.entries) {
    expect(files[key], value, reason: key);
  }
}

void main() {
  group('fresh authored skills', () {
    test(
      'emits exact SKILL.md bytes with the negative extension by default',
      () {
        final package = _emitter.emit(
          PluginPackageSource(
            metadata: PluginMetadata(name: 'demo-plugin'),
            authoredSkills: <PluginAuthoredSkill>[
              PluginAuthoredSkill(
                name: 'review',
                description: 'Review code for correctness',
                bodyBytes: _bytes('Review the diff carefully.\n'),
              ),
            ],
          ),
          PluginTarget.portable,
        );

        _expectExactTree(package, <String, String>{
          'plugin.json': '''
{
  "\$schema": "https://agent-plugins.org/schemas/1.0.0/plugin.schema.json",
  "name": "demo-plugin"
}
''',
          'skills/review/SKILL.md': '''
---
name: "review"
description: "Review code for correctness"
disable-model-invocation: true
---
Review the diff carefully.
''',
        });
      },
    );

    test('omits the negative key when the skill is model-invocable', () {
      final package = _emitter.emit(
        PluginPackageSource(
          metadata: PluginMetadata(name: 'demo-plugin'),
          authoredSkills: <PluginAuthoredSkill>[
            PluginAuthoredSkill(
              name: 'review',
              description: 'Review code',
              bodyBytes: _bytes('Body.\n'),
              modelInvocable: true,
            ),
          ],
        ),
        PluginTarget.claude,
      );

      final skill = _files(package)['skills/review/SKILL.md']!;
      expect(skill, contains('description: "Review code"'));
      expect(skill, isNot(contains('disable-model-invocation')));
    });

    test('preserves exact body bytes without trimming or normalization', () {
      final body = utf8.encode('  leading whitespace\n\n\ntrailing\n\n');
      final package = _emitter.emit(
        PluginPackageSource(
          metadata: PluginMetadata(name: 'demo-plugin'),
          authoredSkills: <PluginAuthoredSkill>[
            PluginAuthoredSkill(
              name: 'exact',
              description: 'Exact bytes',
              bodyBytes: body,
            ),
          ],
        ),
        PluginTarget.portable,
      );

      final file = package.files.firstWhere(
        (file) => file.path == 'skills/exact/SKILL.md',
      );
      final prefix = utf8.encode(
        '---\n'
        'name: "exact"\n'
        'description: "Exact bytes"\n'
        'disable-model-invocation: true\n'
        '---\n',
      );
      expect(file.bytes, <int>[...prefix, ...body]);
    });

    test('escapes YAML-sensitive descriptions', () {
      final package = _emitter.emit(
        PluginPackageSource(
          metadata: PluginMetadata(name: 'demo-plugin'),
          authoredSkills: <PluginAuthoredSkill>[
            PluginAuthoredSkill(
              name: 'quoted',
              description: 'Use "quotes": and # hashes',
              bodyBytes: _bytes('Body.\n'),
            ),
          ],
        ),
        PluginTarget.portable,
      );

      expect(
        _files(package)['skills/quoted/SKILL.md'],
        contains('description: "Use \\"quotes\\": and # hashes"'),
      );
    });

    test('copies supporting files byte-exact under kind directories', () {
      final script = utf8.encode('#!/bin/sh\necho hi\n');
      final reference = utf8.encode('reference bytes');
      final asset = utf8.encode('asset bytes');
      final package = _emitter.emit(
        PluginPackageSource(
          metadata: PluginMetadata(name: 'demo-plugin'),
          authoredSkills: <PluginAuthoredSkill>[
            PluginAuthoredSkill(
              name: 'review',
              description: 'Review code',
              bodyBytes: _bytes('Body.\n'),
              scriptFiles: <PluginSkillFile>[
                PluginSkillFile(basename: 'run.sh', bytes: script),
              ],
              referenceFiles: <PluginSkillFile>[
                PluginSkillFile(basename: 'notes.md', bytes: reference),
              ],
              assetFiles: <PluginSkillFile>[
                PluginSkillFile(basename: 'logo.png', bytes: asset),
              ],
            ),
          ],
        ),
        PluginTarget.portable,
      );

      final files = _files(package);
      expect(utf8.encode(files['skills/review/scripts/run.sh']!), script);
      expect(
        utf8.encode(files['skills/review/references/notes.md']!),
        reference,
      );
      expect(utf8.encode(files['skills/review/assets/logo.png']!), asset);
      expect(files.keys, isNot(contains('skills/review/scripts')));
    });

    test('refuses a blank description', () {
      expect(
        () => _emitter.emit(
          PluginPackageSource(
            metadata: PluginMetadata(name: 'demo-plugin'),
            authoredSkills: <PluginAuthoredSkill>[
              PluginAuthoredSkill(
                name: 'review',
                description: '   ',
                bodyBytes: _bytes('Body.\n'),
              ),
            ],
          ),
          PluginTarget.portable,
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('refuses a blank body', () {
      expect(
        () => _emitter.emit(
          PluginPackageSource(
            metadata: PluginMetadata(name: 'demo-plugin'),
            authoredSkills: <PluginAuthoredSkill>[
              PluginAuthoredSkill(
                name: 'review',
                description: 'Review code',
                bodyBytes: _bytes('  \n '),
              ),
            ],
          ),
          PluginTarget.portable,
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('refuses skill names differing only by case', () {
      PluginAuthoredSkill skill(String name) => PluginAuthoredSkill(
        name: name,
        description: 'A skill',
        bodyBytes: _bytes('Body.\n'),
      );
      expect(
        () => _emitter.emit(
          PluginPackageSource(
            metadata: PluginMetadata(name: 'demo-plugin'),
            authoredSkills: <PluginAuthoredSkill>[
              skill('Review'),
              skill('review'),
            ],
          ),
          PluginTarget.portable,
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('declared twice'),
          ),
        ),
      );
    });

    test('refuses unsafe supporting file basenames', () {
      expect(
        () => _emitter.emit(
          PluginPackageSource(
            metadata: PluginMetadata(name: 'demo-plugin'),
            authoredSkills: <PluginAuthoredSkill>[
              PluginAuthoredSkill(
                name: 'review',
                description: 'Review code',
                bodyBytes: _bytes('Body.\n'),
                scriptFiles: <PluginSkillFile>[
                  PluginSkillFile(basename: '../evil.sh', bytes: _bytes('x')),
                ],
              ),
            ],
          ),
          PluginTarget.portable,
        ),
        throwsA(isA<MambaException>()),
      );
    });
  });

  group('fresh authored agents', () {
    PluginAuthoredAgent agent({
      String name = 'reviewer',
      List<String>? tools,
    }) => PluginAuthoredAgent(
      name: name,
      description: 'Review proposed changes',
      tools: tools,
      bodyBytes: _bytes('Review the supplied changes.\n'),
    );

    test('emits claude agents with comma-separated tools', () {
      final package = _emitter.emit(
        PluginPackageSource(
          metadata: PluginMetadata(name: 'demo-plugin'),
          agents: <PluginAuthoredAgent>[
            agent(tools: <String>['Read', 'Grep']),
          ],
        ),
        PluginTarget.claude,
      );

      expect(_files(package)['agents/reviewer.md'], '''
---
name: "reviewer"
description: "Review proposed changes"
tools: "Read, Grep"
---
Review the supplied changes.
''');
    });

    test('emits antigravity agents with a YAML tools sequence', () {
      final package = _emitter.emit(
        PluginPackageSource(
          metadata: PluginMetadata(name: 'demo-plugin'),
          agents: <PluginAuthoredAgent>[
            agent(tools: <String>['Read', 'Grep']),
          ],
        ),
        PluginTarget.antigravity,
      );

      expect(_files(package)['agents/reviewer.md'], '''
---
name: "reviewer"
description: "Review proposed changes"
tools:
  - "Read"
  - "Grep"
---
Review the supplied changes.
''');
    });

    test('omits the tools key when absent or empty', () {
      for (final tools in <List<String>?>[null, <String>[]]) {
        final package = _emitter.emit(
          PluginPackageSource(
            metadata: PluginMetadata(name: 'demo-plugin'),
            agents: <PluginAuthoredAgent>[agent(tools: tools)],
          ),
          PluginTarget.claude,
        );
        expect(_files(package)['agents/reviewer.md'], isNot(contains('tools')));
      }
    });

    test('refuses agents for the generic target before emission', () {
      expect(
        () => _emitter.emit(
          PluginPackageSource(
            metadata: PluginMetadata(name: 'demo-plugin'),
            agents: <PluginAuthoredAgent>[agent()],
          ),
          PluginTarget.portable,
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('cannot express native Agents'),
          ),
        ),
      );
    });

    test('refuses agent names differing only by case', () {
      expect(
        () => _emitter.emit(
          PluginPackageSource(
            metadata: PluginMetadata(name: 'demo-plugin'),
            agents: <PluginAuthoredAgent>[
              agent(name: 'Reviewer'),
              agent(name: 'reviewer'),
            ],
          ),
          PluginTarget.claude,
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('refuses a blank agent body', () {
      expect(
        () => _emitter.emit(
          PluginPackageSource(
            metadata: PluginMetadata(name: 'demo-plugin'),
            agents: <PluginAuthoredAgent>[
              PluginAuthoredAgent(
                name: 'reviewer',
                description: 'Review things',
                bodyBytes: _bytes(''),
              ),
            ],
          ),
          PluginTarget.claude,
        ),
        throwsA(isA<MambaException>()),
      );
    });
  });

  group('target presentation', () {
    test('emits the claude presentation fields and icon asset', () {
      final iconBytes = utf8.encode('png-bytes');
      final package = _emitter.emit(
        PluginPackageSource(
          metadata: PluginMetadata(name: 'demo-plugin'),
          presentation: PluginTargetPresentation(
            displayName: 'Demo Plugin',
            icon: PluginPresentationAsset(
              packagePath: './assets/icon.png',
              bytes: iconBytes,
            ),
            documentationUrl: 'https://example.com/docs',
            supportUrl: 'https://example.com/support',
            privacyPolicyUrl: 'https://example.com/privacy',
            termsOfServiceUrl: 'https://example.com/terms',
          ),
        ),
        PluginTarget.claude,
      );

      _expectExactTree(package, <String, String>{
        '.claude-plugin/plugin.json': '''
{
  "\$schema": "https://json.schemastore.org/claude-code-plugin-manifest.json",
  "name": "demo-plugin",
  "displayName": "Demo Plugin",
  "icon": "./assets/icon.png",
  "documentationUrl": "https://example.com/docs",
  "supportUrl": "https://example.com/support",
  "privacyPolicyUrl": "https://example.com/privacy",
  "termsOfServiceUrl": "https://example.com/terms"
}
''',
        'assets/icon.png': 'png-bytes',
      });
    });

    test('emits the antigravity presentation fields and logo asset', () {
      final package = _emitter.emit(
        PluginPackageSource(
          metadata: PluginMetadata(name: 'demo-plugin'),
          presentation: PluginTargetPresentation(
            displayName: 'Demo Plugin',
            logo: PluginPresentationAsset(
              packagePath: 'assets/logo.png',
              bytes: utf8.encode('logo-bytes'),
            ),
            suggestedPrompts: <String>['Try this', 'Then this'],
          ),
        ),
        PluginTarget.antigravity,
      );

      _expectExactTree(package, <String, String>{
        'assets/logo.png': 'logo-bytes',
        'plugin.json': '''
{
  "\$schema": "https://antigravity.google/schemas/v1/plugin.json",
  "name": "demo-plugin",
  "displayName": "Demo Plugin",
  "logo": "assets/logo.png",
  "suggestedPrompts": [
    "Try this",
    "Then this"
  ]
}
''',
      });
    });

    test('refuses presentation for the generic target', () {
      expect(
        () => _emitter.emit(
          PluginPackageSource(
            metadata: PluginMetadata(name: 'demo-plugin'),
            presentation: const PluginTargetPresentation(displayName: 'Demo'),
          ),
          PluginTarget.portable,
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('refuses claude presentation fields for antigravity', () {
      expect(
        () => _emitter.emit(
          PluginPackageSource(
            metadata: PluginMetadata(name: 'demo-plugin'),
            presentation: const PluginTargetPresentation(
              documentationUrl: 'https://example.com/docs',
            ),
          ),
          PluginTarget.antigravity,
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('refuses antigravity presentation fields for claude', () {
      expect(
        () => _emitter.emit(
          PluginPackageSource(
            metadata: PluginMetadata(name: 'demo-plugin'),
            presentation: const PluginTargetPresentation(
              suggestedPrompts: <String>['Try this'],
            ),
          ),
          PluginTarget.claude,
        ),
        throwsA(isA<MambaException>()),
      );
    });

    test('accepts an absolute HTTP presentation URL', () {
      final package = _emitter.emit(
        PluginPackageSource(
          metadata: PluginMetadata(name: 'demo-plugin'),
          presentation: const PluginTargetPresentation(
            documentationUrl: 'http://example.com/docs',
          ),
        ),
        PluginTarget.claude,
      );

      expect(
        utf8.decode(
          package.files
              .singleWhere((file) => file.path == '.claude-plugin/plugin.json')
              .bytes,
        ),
        contains('"documentationUrl": "http://example.com/docs"'),
      );
    });

    test('refuses non-strict presentation URLs', () {
      for (final url in <String>[
        'not-a-url',
        'ftp://example.com/docs',
        'https://user@example.com/docs',
        'https://example.com/docs#section',
      ]) {
        expect(
          () => _emitter.emit(
            PluginPackageSource(
              metadata: PluginMetadata(name: 'demo-plugin'),
              presentation: PluginTargetPresentation(documentationUrl: url),
            ),
            PluginTarget.claude,
          ),
          throwsA(isA<MambaException>()),
          reason: url,
        );
      }
    });

    test('refuses invalid suggested prompts', () {
      for (final prompts in <List<String>>[
        <String>['  '],
        <String>['Same', 'Same'],
        <String>['one', 'two', 'three', 'four'],
      ]) {
        expect(
          () => _emitter.emit(
            PluginPackageSource(
              metadata: PluginMetadata(name: 'demo-plugin'),
              presentation: PluginTargetPresentation(suggestedPrompts: prompts),
            ),
            PluginTarget.antigravity,
          ),
          throwsA(isA<MambaException>()),
          reason: '$prompts',
        );
      }
    });

    test('refuses non-image presentation asset extensions', () {
      for (final (target, asset) in <(PluginTarget, PluginPresentationAsset)>[
        (
          PluginTarget.claude,
          PluginPresentationAsset(
            packagePath: './assets/icon.txt',
            bytes: utf8.encode('x'),
          ),
        ),
        (
          PluginTarget.antigravity,
          PluginPresentationAsset(
            packagePath: 'assets/logo.gif',
            bytes: utf8.encode('x'),
          ),
        ),
      ]) {
        expect(
          () => _emitter.emit(
            PluginPackageSource(
              metadata: PluginMetadata(name: 'demo-plugin'),
              presentation: target == PluginTarget.claude
                  ? PluginTargetPresentation(icon: asset)
                  : PluginTargetPresentation(logo: asset),
            ),
            target,
          ),
          throwsA(isA<MambaException>()),
          reason: asset.packagePath,
        );
      }
    });

    test('refuses asset paths outside assets/', () {
      for (final path in <String>[
        '../icon.png',
        'icon.png',
        'assets/icon.png',
        'assets',
        'assets/../../evil.png',
      ]) {
        expect(
          () => _emitter.emit(
            PluginPackageSource(
              metadata: PluginMetadata(name: 'demo-plugin'),
              presentation: PluginTargetPresentation(
                icon: PluginPresentationAsset(
                  packagePath: path,
                  bytes: utf8.encode('x'),
                ),
              ),
            ),
            PluginTarget.claude,
          ),
          throwsA(isA<MambaException>()),
          reason: path,
        );
      }
    });
  });

  group('combined creation-form packages', () {
    test('emits skills, agents, MCP and presentation deterministically', () {
      final source = PluginPackageSource(
        metadata: PluginMetadata(
          name: 'demo-plugin',
          version: '1.0.0',
          description: 'A demo plugin',
          keywords: <String>['demo', 'test'],
        ),
        authoredSkills: <PluginAuthoredSkill>[
          PluginAuthoredSkill(
            name: 'zeta',
            description: 'Zeta skill',
            bodyBytes: _bytes('Zeta body.\n'),
          ),
          PluginAuthoredSkill(
            name: 'alpha',
            description: 'Alpha skill',
            bodyBytes: _bytes('Alpha body.\n'),
          ),
        ],
        agents: <PluginAuthoredAgent>[
          PluginAuthoredAgent(
            name: 'reviewer',
            description: 'Review changes',
            bodyBytes: _bytes('Agent body.\n'),
          ),
        ],
        mcpServers: <PluginMcpServer>[
          PluginMcpServer(
            name: 'server',
            transport: McpTransport.stdio,
            command: 'run-server',
            args: <String>['--flag'],
            env: <String, String>{'MODE': 'fast'},
          ),
        ],
      );

      for (final target in <PluginTarget>[
        PluginTarget.claude,
        PluginTarget.antigravity,
      ]) {
        final first = _emitter.emit(source, target);
        final second = _emitter.emit(source, target);
        expect(
          <String>[for (final file in first.files) file.path],
          <String>[for (final file in second.files) file.path],
        );
        final paths = <String>[for (final file in first.files) file.path];
        expect(paths, paths.toList()..sort(), reason: 'path-sorted output');
        // Logical authoring order is zeta before alpha; the physical list
        // is path-sorted regardless.
        expect(
          paths.indexOf('skills/alpha/SKILL.md'),
          lessThan(paths.indexOf('skills/zeta/SKILL.md')),
        );
      }
    });

    test('MCP entries survive alongside authored resources for claude', () {
      final package = _emitter.emit(
        PluginPackageSource(
          metadata: PluginMetadata(name: 'demo-plugin'),
          mcpServers: <PluginMcpServer>[
            PluginMcpServer(
              name: 'remote',
              transport: McpTransport.http,
              url: 'https://api.example.com/mcp',
              headers: <String, String>{'X-Key': 'value'},
            ),
          ],
        ),
        PluginTarget.claude,
      );

      expect(_files(package)['.mcp.json'], '''
{
  "mcpServers": {
    "remote": {
      "type": "http",
      "url": "https://api.example.com/mcp",
      "headers": {
        "X-Key": "value"
      }
    }
  }
}
''');
    });

    test('still refuses claude stdio cwd', () {
      expect(
        () => _emitter.emit(
          PluginPackageSource(
            metadata: PluginMetadata(name: 'demo-plugin'),
            mcpServers: <PluginMcpServer>[
              PluginMcpServer(
                name: 'server',
                transport: McpTransport.stdio,
                command: 'run',
                cwd: './work',
              ),
            ],
          ),
          PluginTarget.claude,
        ),
        throwsA(isA<MambaException>()),
      );
    });
  });
}
