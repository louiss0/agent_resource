import 'dart:convert';

import 'package:agent_resource/src/mcp/mcp_types.dart';
import 'package:agent_resource/src/plugin/plugin_creation_setup.dart';
import 'package:agent_resource/src/plugin/plugin_resource_authoring.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  late MemoryFileSystem fileSystem;

  setUp(() {
    fileSystem = MemoryFileSystem(style: FileSystemStyle.posix);
    fileSystem.directory('/workspace').createSync(recursive: true);
    fileSystem.currentDirectory = fileSystem.directory('/workspace');
  });

  PluginCreationResourceName skillResource([String name = 'review']) {
    return PluginCreationResourceName(
      type: PluginCreationResourceType.skill,
      name: name,
      committed: true,
    );
  }

  PluginResourceAuthoring authoring({
    List<PluginInstructionBodyHandoff> bodies =
        const <PluginInstructionBodyHandoff>[],
    int maxFileBytes = 64 * 1024 * 1024,
    int maxAggregateBytes = 256 * 1024 * 1024,
  }) {
    return PluginResourceAuthoring(
      fileSystem: fileSystem,
      bodyHandoffs: bodies,
      maxFileBytes: maxFileBytes,
      maxAggregateBytes: maxAggregateBytes,
    );
  }

  PluginInstructionBodyHandoff body({
    PluginCreationResourceType type = PluginCreationResourceType.skill,
    String name = 'review',
    String content = 'Review the diff.\n',
  }) {
    return PluginInstructionBodyHandoff(
      type: type,
      name: name,
      bodyBytes: utf8.encode(content),
    );
  }

  group('skill conversion', () {
    test('builds a PluginAuthoredSkill with trimmed description and byte-exact copied files', () {
      fileSystem.file('/workspace/run.sh').writeAsBytesSync(<int>[0, 1, 2]);
      fileSystem.file('/workspace/notes.md').writeAsStringSync('notes');
      fileSystem.file('/workspace/logo.png').writeAsBytesSync(<int>[137, 80]);

      final result = authoring(bodies: <PluginInstructionBodyHandoff>[body()])
          .resolveSkill(
            skillResource(),
            const PluginSkillAuthoringAnswers(
              description: '  Review code, carefully  ',
              scriptFilePaths: <String>['/workspace/run.sh'],
              referenceFilePaths: <String>['/workspace/notes.md'],
              assetFilePaths: <String>['/workspace/logo.png'],
            ),
          );

      final accepted =
          result as PluginResourceAuthoringAccepted<PluginAuthoredSkill>;
      expect(accepted.value.name, 'review');
      expect(accepted.value.description, 'Review code, carefully');
      expect(accepted.value.modelInvocable, isFalse);
      expect(utf8.decode(accepted.value.bodyBytes), 'Review the diff.\n');
      expect(accepted.value.scriptFiles.single.basename, 'run.sh');
      expect(accepted.value.scriptFiles.single.bytes, <int>[0, 1, 2]);
      expect(accepted.value.referenceFiles.single.basename, 'notes.md');
      expect(accepted.value.assetFiles.single.bytes, <int>[137, 80]);
    });

    test(
      'rejects a blank required description with a label-targeted issue',
      () {
        final result = authoring(bodies: <PluginInstructionBodyHandoff>[body()])
            .resolveSkill(
              skillResource(),
              const PluginSkillAuthoringAnswers(description: ' \t '),
            );

        final rejected =
            result as PluginResourceAuthoringRejected<PluginAuthoredSkill>;
        expect(rejected.issues.single.code, 'required-description');
        expect(
          rejected.issues.single.label,
          pluginSkillDescriptionLabel('review'),
        );
      },
    );

    test(
      'rejects a skill description over the documented Unicode boundary',
      () {
        final result =
            authoring(bodies: <PluginInstructionBodyHandoff>[body()])
                    .resolveSkill(
                      skillResource(),
                      PluginSkillAuthoringAnswers(description: 'é' * 1025),
                    )
                as PluginResourceAuthoringRejected<PluginAuthoredSkill>;
        expect(result.issues.single.code, 'description-too-long');
        expect(
          result.issues.single.label,
          pluginSkillDescriptionLabel('review'),
        );

        final atBoundary =
            authoring(bodies: <PluginInstructionBodyHandoff>[body()])
                .resolveSkill(
                  skillResource(),
                  PluginSkillAuthoringAnswers(description: 'é' * 1024),
                );
        expect(
          atBoundary,
          isA<PluginResourceAuthoringAccepted<PluginAuthoredSkill>>(),
        );
      },
    );

    test('rejects a missing or blank editor handoff body without treating bytes as form input', () {
      for (final content in <String?>[null, ' \n\t']) {
        final bodies = content == null
            ? const <PluginInstructionBodyHandoff>[]
            : <PluginInstructionBodyHandoff>[body(content: content)];
        final result = authoring(bodies: bodies).resolveSkill(
          skillResource(),
          const PluginSkillAuthoringAnswers(description: 'Review code'),
        );

        final rejected =
            result as PluginResourceAuthoringRejected<PluginAuthoredSkill>;
        expect(
          rejected.issues.map((issue) => issue.label),
          contains(pluginSkillBodyLabel('review')),
        );
      }
    });
    test(
      'rejects invalid UTF-8 and instruction bodies over the size boundary',
      () {
        final invalidUtf8 =
            authoring(
                  bodies: <PluginInstructionBodyHandoff>[
                    PluginInstructionBodyHandoff(
                      type: PluginCreationResourceType.skill,
                      name: 'review',
                      bodyBytes: const <int>[0xff, 0xfe],
                    ),
                  ],
                ).resolveSkill(
                  skillResource(),
                  const PluginSkillAuthoringAnswers(description: 'Review code'),
                )
                as PluginResourceAuthoringRejected<PluginAuthoredSkill>;
        expect(invalidUtf8.issues.single.code, 'invalid-instruction-body');

        final oversized =
            PluginResourceAuthoring(
                  fileSystem: fileSystem,
                  maxInstructionBodyBytes: 4,
                  bodyHandoffs: <PluginInstructionBodyHandoff>[
                    body(content: '12345'),
                  ],
                ).resolveSkill(
                  skillResource(),
                  const PluginSkillAuthoringAnswers(description: 'Review code'),
                )
                as PluginResourceAuthoringRejected<PluginAuthoredSkill>;
        expect(oversized.issues.single.code, 'instruction-body-over-limit');
        expect(oversized.issues.single.label, pluginSkillBodyLabel('review'));
      },
    );
  });

  group('skill supporting file admission', () {
    test('rejects duplicate destination basenames within one file kind', () {
      fileSystem.directory('/workspace/one').createSync();
      fileSystem.directory('/workspace/two').createSync();
      fileSystem.file('/workspace/one/run.sh').writeAsStringSync('one');
      fileSystem.file('/workspace/two/run.sh').writeAsStringSync('two');

      final result = authoring(bodies: <PluginInstructionBodyHandoff>[body()])
          .resolveSkill(
            skillResource(),
            const PluginSkillAuthoringAnswers(
              description: 'Review code',
              scriptFilePaths: <String>[
                '/workspace/one/run.sh',
                '/workspace/two/run.sh',
              ],
            ),
          );

      final rejected =
          result as PluginResourceAuthoringRejected<PluginAuthoredSkill>;
      expect(rejected.issues.single.code, 'duplicate-file-basename');
      expect(rejected.issues.single.label, pluginSkillScriptsLabel('review'));
    });

    test('rejects destination basenames colliding case-insensitively', () {
      fileSystem.directory('/workspace/one').createSync();
      fileSystem.directory('/workspace/two').createSync();
      fileSystem.file('/workspace/one/run.sh').writeAsStringSync('one');
      fileSystem.file('/workspace/two/RUN.SH').writeAsStringSync('two');

      final result = authoring(bodies: <PluginInstructionBodyHandoff>[body()])
          .resolveSkill(
            skillResource(),
            const PluginSkillAuthoringAnswers(
              description: 'Review code',
              scriptFilePaths: <String>[
                '/workspace/one/run.sh',
                '/workspace/two/RUN.SH',
              ],
            ),
          );

      final rejected =
          result as PluginResourceAuthoringRejected<PluginAuthoredSkill>;
      expect(rejected.issues.single.code, 'duplicate-file-basename');
      expect(rejected.issues.single.label, pluginSkillScriptsLabel('review'));
    });

    test('preserves exact picker paths whose names have leading spaces', () {
      fileSystem.file(' leading.txt').writeAsStringSync('exact');

      final result = authoring(bodies: <PluginInstructionBodyHandoff>[body()])
          .resolveSkill(
            skillResource(),
            const PluginSkillAuthoringAnswers(
              description: 'Review code',
              referenceFilePaths: <String>[' leading.txt'],
            ),
          );

      final accepted =
          result as PluginResourceAuthoringAccepted<PluginAuthoredSkill>;
      expect(accepted.value.referenceFiles.single.basename, ' leading.txt');
      expect(utf8.decode(accepted.value.referenceFiles.single.bytes), 'exact');
    });

    test('rejects Windows-uncreatable destination basenames', () {
      for (final basename in <String>[
        'CON',
        'con.txt',
        'NUL',
        'COM1',
        'LPT9.md',
        'trailing ',
        'trailing.',
      ]) {
        fileSystem.file('/workspace/$basename').writeAsStringSync('x');
        final result =
            authoring(bodies: <PluginInstructionBodyHandoff>[body()])
                    .resolveSkill(
                      skillResource(),
                      PluginSkillAuthoringAnswers(
                        description: 'Review code',
                        scriptFilePaths: <String>['/workspace/$basename'],
                      ),
                    )
                as PluginResourceAuthoringRejected<PluginAuthoredSkill>;
        expect(
          result.issues.map((issue) => issue.code),
          contains('unsafe-file-basename'),
          reason: basename,
        );
      }
    });

    test('rejects missing files, links, directories, unsafe basenames, and budget violations', () {
      fileSystem.directory('/workspace/directory').createSync();
      fileSystem.file('/workspace/target').writeAsStringSync('x');
      fileSystem.file('/workspace/large').writeAsBytesSync(<int>[1, 2, 3, 4]);
      try {
        fileSystem.link('/workspace/linked').createSync('/workspace/target');
      } on UnsupportedError {
        // MemoryFileSystem implements links on current versions; if a platform
        // backing cannot create one the linked-file case is covered by real-fs
        // integration tests elsewhere.
      }

      final result =
          authoring(
            bodies: <PluginInstructionBodyHandoff>[body()],
            maxFileBytes: 3,
          ).resolveSkill(
            skillResource(),
            const PluginSkillAuthoringAnswers(
              description: 'Review code',
              scriptFilePaths: <String>[
                '/workspace/missing',
                '/workspace/linked',
                '/workspace/directory',
                '/workspace/large',
              ],
              referenceFilePaths: <String>['/workspace/..'],
            ),
          );

      final rejected =
          result as PluginResourceAuthoringRejected<PluginAuthoredSkill>;
      expect(
        rejected.issues.map((issue) => issue.code),
        containsAll(<String>[
          'file-not-found',
          'linked-file',
          'not-regular-file',
          'file-over-budget',
          'unsafe-file-basename',
        ]),
      );
      expect(
        rejected.issues.every(
          (issue) =>
              issue.label == pluginSkillScriptsLabel('review') ||
              issue.label == pluginSkillReferencesLabel('review'),
        ),
        isTrue,
      );
    });

    test('rejects the aggregate copy budget across script, reference, and asset files', () {
      fileSystem.file('/workspace/a').writeAsBytesSync(<int>[1, 1]);
      fileSystem.file('/workspace/b').writeAsBytesSync(<int>[2, 2]);
      fileSystem.file('/workspace/c').writeAsBytesSync(<int>[3]);

      final result =
          authoring(
            bodies: <PluginInstructionBodyHandoff>[body()],
            maxAggregateBytes: 4,
          ).resolveSkill(
            skillResource(),
            const PluginSkillAuthoringAnswers(
              description: 'Review code',
              scriptFilePaths: <String>['/workspace/a'],
              referenceFilePaths: <String>['/workspace/b'],
              assetFilePaths: <String>['/workspace/c'],
            ),
          );

      final rejected =
          result as PluginResourceAuthoringRejected<PluginAuthoredSkill>;
      expect(
        rejected.issues.map((issue) => issue.code),
        contains('aggregate-file-over-budget'),
      );
    });
  });

  group('agent conversion', () {
    PluginCreationResourceName agentResource([String name = 'reviewer']) {
      return PluginCreationResourceName(
        type: PluginCreationResourceType.agent,
        name: name,
        committed: true,
      );
    }

    PluginInstructionBodyHandoff agentBody([
      String content = 'Review changes.\n',
    ]) {
      return body(
        type: PluginCreationResourceType.agent,
        name: 'reviewer',
        content: content,
      );
    }

    test('builds a PluginAuthoredAgent and preserves commas and spaces inside newline tools', () {
      final result =
          authoring(bodies: <PluginInstructionBodyHandoff>[agentBody()])
              .resolveAgent(
                agentResource(),
                PluginTarget.claude,
                const PluginAgentAuthoringAnswers(
                  description: '  Reviews changes  ',
                  tools: 'Read\nCustom Tool, With Spaces\n\nBash(git status *)',
                ),
              );

      final accepted =
          result as PluginResourceAuthoringAccepted<PluginAuthoredAgent>;
      expect(accepted.value.description, 'Reviews changes');
      expect(accepted.value.tools, <String>[
        'Read',
        'Custom Tool, With Spaces',
        'Bash(git status *)',
      ]);
      expect(utf8.decode(accepted.value.bodyBytes), 'Review changes.\n');
    });

    test(
      'blank tools mean absent and unknown tool spellings are shape-only data',
      () {
        final result =
            authoring(bodies: <PluginInstructionBodyHandoff>[agentBody()])
                .resolveAgent(
                  agentResource(),
                  PluginTarget.antigravity,
                  const PluginAgentAuthoringAnswers(
                    description: 'Reviews changes',
                    tools: ' \n\t',
                  ),
                );

        final accepted =
            result as PluginResourceAuthoringAccepted<PluginAuthoredAgent>;
        expect(accepted.value.tools, isNull);
      },
    );

    test('rejects duplicates, blank descriptions, missing bodies, and Generic agents with targeted issues', () {
      final result = authoring().resolveAgent(
        agentResource(),
        PluginTarget.portable,
        const PluginAgentAuthoringAnswers(
          description: ' ',
          tools: 'Read\nRead',
        ),
      );

      final rejected =
          result as PluginResourceAuthoringRejected<PluginAuthoredAgent>;
      expect(
        rejected.issues.map((issue) => issue.code),
        containsAll(<String>[
          'unsupported-agent',
          'required-description',
          'duplicate-tool',
          'missing-instruction-body',
        ]),
      );
      expect(
        rejected.issues.map((issue) => issue.label),
        containsAll(<String>[
          pluginAgentDescriptionLabel('reviewer'),
          pluginAgentToolsLabel('reviewer'),
          pluginAgentBodyLabel('reviewer'),
        ]),
      );
    });
  });

  group('MCP conversion and validation', () {
    PluginCreationResourceName mcpResource([String name = 'local server']) {
      return PluginCreationResourceName(
        type: PluginCreationResourceType.mcpServer,
        name: name,
        committed: true,
      );
    }

    test('requires a transport selection targeted at the transport field', () {
      final result = authoring().resolveMcpTransport(mcpResource(), null);

      final rejected = result as PluginResourceAuthoringRejected<McpTransport>;
      expect(rejected.issues.single.code, 'required-transport');
      expect(
        rejected.issues.single.label,
        pluginMcpTransportLabel('local server'),
      );
    });

    test('builds a stdio PluginMcpServer with newline args and env preserving commas, spaces, order, and extra equals', () {
      final result = authoring().resolveMcp(
        mcpResource(),
        PluginTarget.antigravity,
        const PluginMcpAuthoringAnswers(
          transport: McpTransport.stdio,
          command: '  ./server/run.sh  ',
          args: '--alpha, beta\nsecond value\n\n--repeat\n--repeat',
          env: 'FOO=one=two\nEMPTY=\nSPACED = value with spaces ',
          cwd: ' /srv/plugin ',
        ),
      );

      final accepted =
          result as PluginResourceAuthoringAccepted<PluginMcpServer>;
      expect(accepted.value.name, 'local server');
      expect(accepted.value.transport, McpTransport.stdio);
      expect(accepted.value.command, './server/run.sh');
      expect(accepted.value.args, <String>[
        '--alpha, beta',
        'second value',
        '--repeat',
        '--repeat',
      ]);
      expect(accepted.value.env, <String, String>{
        'FOO': 'one=two',
        'EMPTY': '',
        'SPACED': 'value with spaces',
      });
      expect(accepted.value.cwd, '/srv/plugin');
      expect(accepted.value.url, isNull);
      expect(accepted.value.headers, isEmpty);
    });

    test('builds an HTTP PluginMcpServer with newline headers and redacts only values for review and diagnostics', () {
      final result = authoring().resolveMcp(
        mcpResource(),
        PluginTarget.claude,
        const PluginMcpAuthoringAnswers(
          transport: McpTransport.http,
          url: ' https://example.com/mcp ',
          headers: 'X-Team=core tools\nX-Empty=\nX-Multi=a=b',
        ),
      );

      final accepted =
          result as PluginResourceAuthoringAccepted<PluginMcpServer>;
      expect(accepted.value.url, 'https://example.com/mcp');
      expect(accepted.value.headers, <String, String>{
        'X-Team': 'core tools',
        'X-Empty': '',
        'X-Multi': 'a=b',
      });

      final redacted = redactedPluginMcpServerFields(accepted.value);
      expect(redacted['headers'], <String, String>{
        'X-Team': '<redacted>',
        'X-Empty': '<redacted>',
        'X-Multi': '<redacted>',
      });
      expect(redacted.toString(), isNot(contains('core tools')));
      expect(redacted.toString(), isNot(contains('a=b')));
    });

    test('validates strict commands and HTTP endpoint rules', () {
      for (final command in <String>[
        '',
        '/usr/bin/server',
        '../server',
        'server/../evil',
        'bad command',
        'bad	command',
      ]) {
        final result = authoring().resolveMcp(
          mcpResource(),
          PluginTarget.portable,
          PluginMcpAuthoringAnswers(
            transport: McpTransport.stdio,
            command: command,
          ),
        );
        expect(
          result,
          isA<PluginResourceAuthoringRejected<PluginMcpServer>>(),
          reason: command,
        );
      }

      final insecure = authoring().resolveMcp(
        mcpResource(),
        PluginTarget.portable,
        const PluginMcpAuthoringAnswers(
          transport: McpTransport.http,
          url: 'http://example.com/mcp',
        ),
      ) as PluginResourceAuthoringRejected<PluginMcpServer>;
      expect(insecure.issues.single.label, pluginMcpUrlLabel('local server'));

      final localhost = authoring().resolveMcp(
        mcpResource(),
        PluginTarget.portable,
        const PluginMcpAuthoringAnswers(
          transport: McpTransport.http,
          url: 'http://localhost:3000/mcp',
        ),
      );
      expect(
        localhost,
        isA<PluginResourceAuthoringAccepted<PluginMcpServer>>(),
      );

      for (final url in <String>[
        'https://user@example.com/mcp',
        'https://example.com/mcp#fragment',
        'ftp://example.com/mcp',
        'not a url',
      ]) {
        final result = authoring().resolveMcp(
          mcpResource(),
          PluginTarget.portable,
          PluginMcpAuthoringAnswers(transport: McpTransport.http, url: url),
        );
        expect(
          result,
          isA<PluginResourceAuthoringRejected<PluginMcpServer>>(),
          reason: url,
        );
      }
    });

    test('rejects malformed, duplicate, and credential-like env or header keys without inspecting values', () {
      final stdio = authoring().resolveMcp(
        mcpResource(),
        PluginTarget.portable,
        const PluginMcpAuthoringAnswers(
          transport: McpTransport.stdio,
          command: 'server',
          env: 'NO_EQUALS\n=blank\nFOO=one\nFOO=two\nAWS_SECRET_ACCESS_KEY=not-inspected\nAPI_KEY=also-rejected',
        ),
      ) as PluginResourceAuthoringRejected<PluginMcpServer>;
      expect(
        stdio.issues.map((issue) => issue.code),
        containsAll(<String>[
          'invalid-key-value-entry',
          'duplicate-key',
          'credential-like-key',
        ]),
      );
      expect(
        stdio.issues.every(
          (issue) => issue.label == pluginMcpEnvLabel('local server'),
        ),
        isTrue,
      );
      expect(stdio.issues.join('\n'), isNot(contains('not-inspected')));
      expect(stdio.issues.join('\n'), isNot(contains('also-rejected')));

      final http = authoring().resolveMcp(
        mcpResource(),
        PluginTarget.portable,
        const PluginMcpAuthoringAnswers(
          transport: McpTransport.http,
          url: 'https://example.com/mcp',
          headers: 'Bad Header=x\nX-One=1\nx-one=2\nAuthorization=Bearer not-inspected',
        ),
      ) as PluginResourceAuthoringRejected<PluginMcpServer>;
      expect(
        http.issues.map((issue) => issue.code),
        containsAll(<String>[
          'invalid-header-name',
          'duplicate-key',
          'credential-like-key',
        ]),
      );
      expect(http.issues.join('\n'), isNot(contains('Bearer not-inspected')));
    });

    test('uses token-aware credential-key rejection without banning noncredential lookalikes', () {
      for (final key in <String>[
        'CLIENT_ID',
        'OAUTH',
        'X-ACCESS-TOKEN',
        'OPENAI-API-KEY',
      ]) {
        final result = authoring().resolveMcp(
          mcpResource(),
          PluginTarget.portable,
          PluginMcpAuthoringAnswers(
            transport: McpTransport.stdio,
            command: 'server',
            env: '$key=value',
          ),
        ) as PluginResourceAuthoringRejected<PluginMcpServer>;
        expect(
          result.issues.map((issue) => issue.code),
          contains('credential-like-key'),
          reason: key,
        );
      }

      final lookalike = authoring().resolveMcp(
        mcpResource(),
        PluginTarget.portable,
        const PluginMcpAuthoringAnswers(
          transport: McpTransport.stdio,
          command: 'server',
          env: 'TOKENIZER_PARALLELISM=false',
        ),
      );
      expect(
        lookalike,
        isA<PluginResourceAuthoringAccepted<PluginMcpServer>>(),
      );
    });

    test(
      'rejects portable MCP env overrides of reserved plugin placeholders',
      () {
        final portable = authoring().resolveMcp(
          mcpResource(),
          PluginTarget.portable,
          const PluginMcpAuthoringAnswers(
            transport: McpTransport.stdio,
            command: 'server',
            env: 'PLUGIN_ROOT=/elsewhere',
          ),
        ) as PluginResourceAuthoringRejected<PluginMcpServer>;
        expect(portable.issues.single.code, 'reserved-environment-key');
        expect(portable.issues.single.label, pluginMcpEnvLabel('local server'));

        final antigravity = authoring().resolveMcp(
          mcpResource(),
          PluginTarget.antigravity,
          const PluginMcpAuthoringAnswers(
            transport: McpTransport.stdio,
            command: 'server',
            env: 'PLUGIN_ROOT=/elsewhere',
          ),
        );
        expect(
          antigravity,
          isA<PluginResourceAuthoringAccepted<PluginMcpServer>>(),
        );
      },
    );

    test('validates portable cwd rooting and containment while allowing Antigravity literal cwd', () {
      for (final cwd in <String>[
        './tools',
        r'${PLUGIN_ROOT}',
        r'${PLUGIN_ROOT}/tools',
        r'${PLUGIN_DATA}/state',
      ]) {
        final result = authoring().resolveMcp(
          mcpResource(),
          PluginTarget.portable,
          PluginMcpAuthoringAnswers(
            transport: McpTransport.stdio,
            command: 'server',
            cwd: cwd,
          ),
        );
        expect(
          result,
          isA<PluginResourceAuthoringAccepted<PluginMcpServer>>(),
          reason: cwd,
        );
      }

      for (final cwd in <String>[
        'tools',
        '/tmp/work',
        './../outside',
        r'${PLUGIN_ROOT}/../outside',
        r'${PLUGIN_DATA}/cache/../../../etc',
      ]) {
        final result = authoring().resolveMcp(
          mcpResource(),
          PluginTarget.portable,
          PluginMcpAuthoringAnswers(
            transport: McpTransport.stdio,
            command: 'server',
            cwd: cwd,
          ),
        ) as PluginResourceAuthoringRejected<PluginMcpServer>;
        expect(
          result.issues.map((issue) => issue.code),
          contains('invalid-cwd'),
          reason: cwd,
        );
        expect(
          result.issues.map((issue) => issue.label),
          contains(pluginMcpCwdLabel('local server')),
        );
      }

      final literal = authoring().resolveMcp(
        mcpResource(),
        PluginTarget.antigravity,
        const PluginMcpAuthoringAnswers(
          transport: McpTransport.stdio,
          command: 'server',
          cwd: '/srv/plugin',
        ),
      );
      expect(literal, isA<PluginResourceAuthoringAccepted<PluginMcpServer>>());
    });

    test('rejects cross-transport fields and Claude cwd while ignoring irrelevant blank hidden answers', () {
      final stdio = authoring().resolveMcp(
        mcpResource(),
        PluginTarget.claude,
        const PluginMcpAuthoringAnswers(
          transport: McpTransport.stdio,
          command: 'server',
          cwd: '/tmp/work',
          url: 'https://example.com/mcp',
          headers: 'X-One=1',
        ),
      ) as PluginResourceAuthoringRejected<PluginMcpServer>;
      expect(
        stdio.issues.map((issue) => issue.code),
        containsAll(<String>['unsupported-cwd', 'cross-transport-field']),
      );

      final cleanStdio = authoring().resolveMcp(
        mcpResource(),
        PluginTarget.claude,
        const PluginMcpAuthoringAnswers(
          transport: McpTransport.stdio,
          command: 'server',
          cwd: '',
          url: '',
          headers: '',
        ),
      );
      expect(
        cleanStdio,
        isA<PluginResourceAuthoringAccepted<PluginMcpServer>>(),
      );

      final http = authoring().resolveMcp(
        mcpResource(),
        PluginTarget.portable,
        const PluginMcpAuthoringAnswers(
          transport: McpTransport.http,
          url: 'https://example.com/mcp',
          command: 'server',
          args: '--x',
          env: 'A=B',
          cwd: '/tmp/work',
        ),
      ) as PluginResourceAuthoringRejected<PluginMcpServer>;
      expect(
        http.issues
            .where((issue) => issue.code == 'cross-transport-field')
            .map((issue) => issue.label),
        containsAll(<String>[
          pluginMcpCommandLabel('local server'),
          pluginMcpArgsLabel('local server'),
          pluginMcpEnvLabel('local server'),
          pluginMcpCwdLabel('local server'),
        ]),
      );
    });
  });
}
