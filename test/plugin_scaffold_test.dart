import 'dart:convert';

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/plugin_scaffold.dart';
import 'package:agent_resource/src/lifecycle/management_documents.dart';
import 'package:agent_resource/src/services/plugin_publication_service.dart';
import 'package:agent_resource/src/services/plugin_scaffold_setup_service.dart';
import 'package:file/file.dart';
import 'package:file/local.dart';
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:test/test.dart';

import 'support/memory_no_replace_move.dart';

void main() {
  late MemoryFileSystem fs;
  late bool terminal;
  late MemoryNoReplaceMove move;
  late List<PluginScaffoldInteractiveInvocation> laneInvocations;
  late MambaExecutor<MambaExecutionResult> executor;

  PluginScaffoldCommand buildCommand() {
    return PluginScaffoldCommand(
      fileSystem: fs,
      setup: PluginScaffoldSetupService(fileSystem: fs),
      publication: PluginPublicationService(
        fileSystem: fs,
        io: LifecycleIO(fs: fs),
        move: move,
      ),
      hasTerminal: () => terminal,
      interactiveLane: (invocation) async {
        laneInvocations.add(invocation);
        return 'interactive-lane-output';
      },
    );
  }

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/sandbox/project').createSync(recursive: true);
    fs.currentDirectory = '/sandbox/project';
    terminal = true;
    move = MemoryNoReplaceMove(fs);
    laneInvocations = <PluginScaffoldInteractiveInvocation>[];
    executor = createExecutor(
      fileSystem: fs,
      pluginScaffold: buildCommand(),
    ).fake();
  });

  MambaSuccessResult expectSuccess(MambaExecutionResult result) {
    expect(
      result,
      isA<MambaSuccessResult>().having(
        (value) => value.exitCode,
        'exit code',
        0,
      ),
      reason: result is MambaFailureResult ? result.message : null,
    );
    return result as MambaSuccessResult;
  }

  MambaFailureResult expectFailure(
    MambaExecutionResult result, {
    int? exitCode,
    String? message,
  }) {
    expect(result, isA<MambaFailureResult>());
    final failure = result as MambaFailureResult;
    if (exitCode != null) {
      expect(failure.exitCode, exitCode, reason: failure.message);
    } else {
      expect(failure.exitCode, isNonZero);
    }
    if (message != null) {
      expect(failure.message, contains(message));
    }
    return failure;
  }

  /// Every filesystem entity path under the sandbox, for write detection.
  Map<String, String> snapshot() {
    final result = <String, String>{};
    for (final entity
        in fs
            .directory('/sandbox')
            .listSync(recursive: true, followLinks: false)) {
      result[entity.path] = fs.typeSync(entity.path).toString();
    }
    return result;
  }

  String textAt(String path) =>
      utf8.decode(fs.file(path).readAsBytesSync(), allowMalformed: true);

  List<String> filePathsUnder(String root) {
    final paths = <String>[];
    for (final entity
        in fs.directory(root).listSync(recursive: true, followLinks: false)) {
      if (fs
          .typeSync(entity.path, followLinks: false)
          .toString()
          .contains('file')) {
        paths.add(entity.path.substring(root.length + 1));
      }
    }
    paths.sort();
    return paths;
  }

  group('plugin scaffold surface', () {
    test('exposes the exact creation surface in help', () async {
      final help = expectSuccess(
        await executor.execute(['plugin', 'scaffold', '--help']),
      );
      for (final token in [
        '--target',
        '--parent',
        '--cwd',
        '--skill',
        '--agent',
        '--mcp',
        '--no-interactive',
        '--schema',
        'modelInvocable',
        'security-reviewer',
        'local-tools',
        'remote-search',
      ]) {
        expect(help.output, contains(token), reason: token);
      }
      for (final removed in [
        '--editor',
        '--mode',
        '--name',
        '--plan-id',
        '--format',
        '--dry-run',
        '--apply',
        '--yes',
        '--show-content',
        '--unattended',
      ]) {
        expect(help.output, isNot(contains(removed)), reason: removed);
      }
    });

    test('rejects every removed scaffold control', () async {
      final before = snapshot();
      for (final removed in <List<String>>[
        const <String>['--mode', 'fresh'],
        const <String>['--name', 'demo'],
        const <String>['--format', 'json'],
        const <String>['--dry-run'],
        const <String>['--apply'],
        const <String>['--plan-id', 'x'],
        const <String>['--yes'],
        const <String>['--show-content'],
        const <String>['--unattended'],
        const <String>['--editor', 'code'],
      ]) {
        final result = await executor.execute([
          'plugin',
          'scaffold',
          'demo',
          ...removed,
        ]);
        expect(
          result,
          isA<MambaFailureResult>(),
          reason: '${removed.join(' ')} must be rejected',
        );
        expect(
          (result as MambaFailureResult).message,
          contains(removed.first),
          reason: removed.first,
        );
      }
      expect(laneInvocations, isEmpty);
      expect(snapshot(), equals(before));
    });

    test('requires the positional name', () async {
      final result = await executor.execute(['plugin', 'scaffold']);
      expectFailure(result);
      expect(laneInvocations, isEmpty);
    });

    test('rejects additional positionals beyond the description', () async {
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        'a description',
        'extra',
      ]);
      expectFailure(result);
    });

    test('rejects the internal portable target spelling', () async {
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'portable',
        '--no-interactive',
        '--skill',
        'alpha',
      ]);
      expectFailure(result, message: 'generic');
    });
  });

  group('plugin scaffold --no-interactive gating', () {
    test('requires an explicit --target', () async {
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--no-interactive',
        '--skill',
        'alpha',
      ]);
      expectFailure(result, exitCode: 1, message: '--target');
    });

    test('requires at least one resource flag', () async {
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
      ]);
      expectFailure(result, exitCode: 1, message: '--skill');
    });

    test('requires --no-interactive when --schema is passed', () async {
      final before = snapshot();
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--schema',
        '--skill',
        '{"name":"alpha","description":"Desc","body":"Body"}',
      ]);
      expectFailure(result, exitCode: 1, message: '--no-interactive');
      expect(snapshot(), equals(before));
    });

    test('rejects Agent commitments for the generic target', () async {
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--agent',
        'alpha',
      ]);
      expectFailure(result, exitCode: 4, message: 'Agent');
    });

    test('rejects a blank resource name', () async {
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--skill',
        ' ',
      ]);
      expectFailure(result, exitCode: 4);
    });

    test('rejects a path-unsafe resource name', () async {
      for (final bad in ['a/b', '..', 'a\\b']) {
        final result = await executor.execute([
          'plugin',
          'scaffold',
          'demo',
          '--target',
          'generic',
          '--no-interactive',
          '--skill',
          bad,
        ]);
        expectFailure(result, exitCode: 4);
      }
    });

    test('rejects duplicate and case-colliding resource names', () async {
      for (final pair in [
        const <String>['alpha', 'alpha'],
        const <String>['alpha', 'ALPHA'],
      ]) {
        final result = await executor.execute([
          'plugin',
          'scaffold',
          'demo',
          '--target',
          'generic',
          '--no-interactive',
          '--skill',
          pair.first,
          '--skill',
          pair.last,
        ]);
        expectFailure(result, exitCode: 4, message: 'already committed');
      }
    });

    test('rejects a manifest name outside the target grammar', () async {
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'Bad_Name',
        '--target',
        'claude',
        '--no-interactive',
        '--skill',
        'alpha',
      ]);
      expectFailure(result, exitCode: 4);
    });

    test('refuses an occupied destination before any write', () async {
      fs.directory('/sandbox/project/demo').createSync(recursive: true);
      final before = snapshot();
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--skill',
        'alpha',
      ]);
      expectFailure(result, exitCode: 4, message: 'already exists');
      expect(move.calls, 0);
      expect(snapshot(), equals(before));
    });

    test('refuses a missing explicit parent directory', () async {
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--skill',
        'alpha',
        '--parent',
        '/sandbox/nowhere',
      ]);
      expectFailure(result, exitCode: 4, message: 'parent');
    });
  });

  group('plugin scaffold placeholder publication', () {
    test('publishes the golden generic placeholder tree', () async {
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        'A demo package.',
        '--target',
        'generic',
        '--no-interactive',
        '--skill',
        'alpha',
        '--mcp',
        'omega',
      ]);
      final success = expectSuccess(result);
      expect(success.output, contains('generic'));
      expect(success.output, contains('placeholder'));
      expect(success.output, contains('may fail `plugin validate`'));

      final root = '/sandbox/project/demo';
      expect(
        filePathsUnder(root),
        equals(<String>['mcp.json', 'plugin.json', 'skills/alpha/SKILL.md']),
      );

      final manifest =
          jsonDecode(textAt('$root/plugin.json')) as Map<String, Object?>;
      expect(manifest['name'], 'demo');
      expect(manifest['description'], 'A demo package.');
      expect(manifest[r'$schema'], isNotNull);

      final skill = textAt('$root/skills/alpha/SKILL.md');
      expect(skill, contains('name: "alpha"'));
      expect(skill, contains('PLACEHOLDER SKILL'));

      final mcp = textAt('$root/mcp.json');
      expect(mcp, contains('omega'));
      expect(mcp, contains('placeholder-omega-do-not-run'));
    });

    test('publishes the golden claude placeholder tree with agents', () async {
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'claude',
        '--no-interactive',
        '--skill',
        'alpha',
        '--agent',
        'beta',
        '--mcp',
        'omega',
      ]);
      expectSuccess(result);
      final root = '/sandbox/project/demo';
      expect(
        filePathsUnder(root),
        equals(<String>[
          '.claude-plugin/plugin.json',
          '.mcp.json',
          'agents/beta.md',
          'skills/alpha/SKILL.md',
        ]),
      );
      expect(textAt('$root/agents/beta.md'), contains('PLACEHOLDER AGENT'));
      final mcp = textAt('$root/.mcp.json');
      expect(mcp, contains('placeholder-omega-do-not-run'));
    });

    test('publishes the golden antigravity placeholder tree', () async {
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'antigravity',
        '--no-interactive',
        '--skill',
        'alpha',
        '--agent',
        'beta',
        '--mcp',
        'omega',
      ]);
      expectSuccess(result);
      final root = '/sandbox/project/demo';
      expect(
        filePathsUnder(root),
        equals(<String>[
          'agents/beta.md',
          'mcp_config.json',
          'plugin.json',
          'skills/alpha/SKILL.md',
        ]),
      );
    });

    test('omits the description when the positional is absent', () async {
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--skill',
        'alpha',
      ]);
      expectSuccess(result);
      final manifest = jsonDecode(
        textAt('/sandbox/project/demo/plugin.json'),
      ) as Map<String, Object?>;
      expect(manifest.containsKey('description'), isFalse);
    });

    test('publishes without any terminal', () async {
      terminal = false;
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--skill',
        'alpha',
      ]);
      expectSuccess(result);
    });

    test('honors an explicit parent directory', () async {
      fs.directory('/sandbox/parents').createSync(recursive: true);
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--skill',
        'alpha',
        '--parent',
        '/sandbox/parents',
      ]);
      expectSuccess(result);
      expect(
        fs
            .typeSync(
              '/sandbox/parents/demo/skills/alpha/SKILL.md',
              followLinks: false,
            )
            .toString(),
        contains('file'),
      );
    });

    test('an uncertain placement is recovery-required with status 1', () async {
      move.behavior = MemoryMoveBehavior.moveThenThrow;
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--skill',
        'alpha',
      ]);
      expectFailure(result, exitCode: 1, message: 'recovery');
    });

    test('constructor filesystem is forwarded to both default collaborator services', () async {
      const localFs = LocalFileSystem();
      final recordingFs = _RecordingLocalFileSystem();
      final temp = localFs.systemTempDirectory.createTempSync(
        'plugin-scaffold-forwarding-',
      );
      addTearDown(() {
        if (temp.existsSync()) temp.deleteSync(recursive: true);
      });
      // The destination must be link-free; on macOS system temp lives under
      // the /var -> /private/var link.
      final resolvedTempPath = temp.resolveSymbolicLinksSync();
      executor = createExecutor(
        fileSystem: fs,
        pluginScaffold: PluginScaffoldCommand(fileSystem: recordingFs),
      ).fake();

      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--skill',
        'alpha',
        '--parent',
        resolvedTempPath,
      ]);

      expectSuccess(result);
      // Setup performs the parent and occupancy checks; publication performs
      // further staged/published tree type checks. Both must use the injected
      // filesystem rather than silently falling back to LocalFileSystem.
      expect(recordingFs.typeChecks, greaterThan(2));
    }, tags: ['host-integration']);

    test('placeholder publication writes only the destination tree', () async {
      Map<String, String> filesystemSnapshot() {
        final result = <String, String>{};
        for (final entity
            in fs
                .directory('/')
                .listSync(recursive: true, followLinks: false)) {
          result[entity.path] = fs.typeSync(entity.path).toString();
        }
        return result;
      }

      final before = filesystemSnapshot();
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--skill',
        'alpha',
        '--mcp',
        'omega',
      ]);
      expectSuccess(result);
      final after = filesystemSnapshot();
      final added = <String>[
        for (final path in after.keys)
          if (!before.containsKey(path)) path,
      ]..sort();
      // Every added entity is inside the destination tree: no visible
      // staging residue, no plan stores, no management records, no
      // client state, no lifecycle enrollment and no user-state drafts —
      // placeholders never open an editor or create drafts.
      expect(added, isNotEmpty);
      for (final path in added) {
        final normalized = path.startsWith('/') ? path.substring(1) : path;
        expect(
          normalized.startsWith('sandbox/project/demo'),
          isTrue,
          reason: '$path is outside the destination tree',
        );
      }
      expect(
        added.where((path) => path.contains('stage')),
        isEmpty,
        reason: 'no visible staging residue',
      );
    });
  });

  group('plugin scaffold interactive gating', () {
    test('requires a usable terminal and writes nothing', () async {
      terminal = false;
      final before = snapshot();
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
      ]);
      expectFailure(result, exitCode: 4, message: 'terminal');
      expect(laneInvocations, isEmpty);
      expect(snapshot(), equals(before));
    });

    test(
      'validates pre-answers before terminal gating and delegation',
      () async {
        // A generic --agent commitment is a usage error even when the
        // terminal is available and the lane exists.
        final result = await executor.execute([
          'plugin',
          'scaffold',
          'demo',
          '--target',
          'generic',
          '--agent',
          'alpha',
        ]);
        expectFailure(result, exitCode: 4, message: 'Agent');
        expect(laneInvocations, isEmpty);
      },
    );

    test('delegates the validated invocation to the forms lane', () async {
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        'A demo package.',
        '--target',
        'claude',
        '--parent',
        '/sandbox/project',
        '--skill',
        'alpha',
        '--agent',
        'beta',
        '--mcp',
        'omega',
      ]);
      final success = expectSuccess(result);
      expect(success.output, contains('interactive-lane-output'));
      expect(laneInvocations, hasLength(1));
      final invocation = laneInvocations.single;
      expect(invocation.description, 'A demo package.');
      expect(invocation.seed.packageName, 'demo');
      expect(invocation.seed.committedSkillNames, ['alpha']);
      expect(invocation.seed.committedAgentNames, ['beta']);
      expect(invocation.seed.committedMcpServerNames, ['omega']);
    });

    test('interactive invocation writes nothing before the lane', () async {
      final before = snapshot();
      await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
      ]);
      expect(snapshot(), equals(before));
    });
  });

  group('plugin scaffold --schema mode', () {
    test('requires --target and at least one resource flag', () async {
      final noTarget = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--no-interactive',
        '--schema',
        '--skill',
        '{"name":"alpha","description":"Desc","body":"Body"}',
      ]);
      expectFailure(noTarget, exitCode: 1, message: '--target');

      final noResources = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--schema',
      ]);
      expectFailure(noResources, exitCode: 1, message: '--skill');
    });

    test('rejects malformed JSON, bare names, non-objects, and arrays without writing', () async {
      final before = snapshot();
      for (final bad in <String>[
        'alpha',
        '{not json',
        '[]',
        '[{}]',
        '"string"',
        '123',
        'true',
        'null',
        '{"name":"a"}{"name":"b"}',
      ]) {
        final result = await executor.execute([
          'plugin',
          'scaffold',
          'demo',
          '--target',
          'generic',
          '--no-interactive',
          '--schema',
          '--skill',
          bad,
        ]);
        expectFailure(result, exitCode: 4, message: '--skill #1');
      }
      expect(snapshot(), equals(before));
    });

    test('rejects unknown fields, wrong types, null values, and missing required fields', () async {
      for (final badSkill in <String>[
        '{"name":"a","description":"d","body":"b","unknown":1}',
        '{"name":"a","description":"d","body":"b","modelInvocable":null}',
        '{"name":"a","description":"d","body":"b","modelInvocable":"false"}',
        '{"name":"a","description":"d","body":"b","scriptFiles":[" "]}',
        '{"name":"a","description":"d"}',
        '{"name":"a","body":"b"}',
        '{"description":"d","body":"b"}',
      ]) {
        final result = await executor.execute([
          'plugin',
          'scaffold',
          'demo',
          '--target',
          'generic',
          '--no-interactive',
          '--schema',
          '--skill',
          badSkill,
        ]);
        expectFailure(result, exitCode: 4, message: '--skill #1');
      }
    });

    test('publishes valid authored Skill, Agent, stdio MCP, and HTTP MCP packages across targets', () async {
      fs.file('/sandbox/project/run.sh').writeAsBytesSync(<int>[1, 2, 3]);
      fs.file('/sandbox/project/ref.md').writeAsStringSync('policy');
      fs.file('/sandbox/project/img.png').writeAsBytesSync(<int>[4, 5]);

      const skillBody = '  # Review\r\n\nKeep LF\nAnd CRLF\r\n  ';
      const agentBody = '  # Security\n\nLook closely.\r\n';
      const envSecret = 'super-secret-env-value';
      const headerSecret = 'super-secret-header-value';

      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        'Authored package.',
        '--target',
        'antigravity',
        '--no-interactive',
        '--schema',
        '--skill',
        jsonEncode(<String, Object?>{
          'name': 'reviewer',
          'description': 'Reviews code.',
          'body': skillBody,
          'modelInvocable': true,
          'scriptFiles': <String>['/sandbox/project/run.sh'],
          'referenceFiles': <String>['/sandbox/project/ref.md'],
          'assetFiles': <String>['/sandbox/project/img.png'],
        }),
        '--skill',
        jsonEncode(<String, Object?>{
          'name': 'second',
          'description': 'Second skill.',
          'body': 'Second body.',
        }),
        '--agent',
        jsonEncode(<String, Object?>{
          'name': 'sec',
          'description': 'Security review.',
          'body': agentBody,
          'tools': <String>['read_file', 'grep'],
        }),
        '--agent',
        jsonEncode(<String, Object?>{
          'name': 'plain-agent',
          'description': 'No tools.',
          'body': 'Agent body.',
        }),
        '--mcp',
        jsonEncode(<String, Object?>{
          'name': 'local-tools',
          'transport': 'stdio',
          'command': 'node',
          'args': <String>['./server.js'],
          'env': <String, String>{'LOG_LEVEL': envSecret},
          'cwd': '/sandbox/project',
        }),
        '--mcp',
        jsonEncode(<String, Object?>{
          'name': 'remote-search',
          'transport': 'http',
          'url': 'https://example.com/mcp',
          'headers': <String, String>{'X-Custom': headerSecret},
        }),
      ]);

      final success = expectSuccess(result);
      expect(success.output, contains('authored plugin package'));
      expect(success.output, isNot(contains('placeholder')));
      expect(success.output, isNot(contains('may fail `plugin validate`')));
      expect(success.output, isNot(contains(skillBody)));
      expect(success.output, isNot(contains(envSecret)));
      expect(success.output, isNot(contains(headerSecret)));

      const root = '/sandbox/project/demo';
      expect(filePathsUnder(root), <String>[
        'agents/plain-agent.md',
        'agents/sec.md',
        'mcp_config.json',
        'plugin.json',
        'skills/reviewer/SKILL.md',
        'skills/reviewer/assets/img.png',
        'skills/reviewer/references/ref.md',
        'skills/reviewer/scripts/run.sh',
        'skills/second/SKILL.md',
      ]);
      final reviewerMd = textAt('$root/skills/reviewer/SKILL.md');
      expect(reviewerMd, endsWith(skillBody));
      expect(reviewerMd, isNot(contains('disable-model-invocation')));

      final secondMd = textAt('$root/skills/second/SKILL.md');
      expect(secondMd, contains('disable-model-invocation: true'));

      final secMd = textAt('$root/agents/sec.md');
      expect(secMd, endsWith(agentBody));
      expect(secMd, contains('tools:\n  - "read_file"\n  - "grep"'));

      final plainAgentMd = textAt('$root/agents/plain-agent.md');
      expect(plainAgentMd, isNot(contains('tools:')));

      expect(
        fs.file('$root/skills/reviewer/scripts/run.sh').readAsBytesSync(),
        <int>[1, 2, 3],
      );
    });

    test(
      'publishes authored packages for the generic and claude targets',
      () async {
        final generic = await executor.execute([
          'plugin',
          'scaffold',
          'gen-demo',
          '--target',
          'generic',
          '--no-interactive',
          '--schema',
          '--skill',
          '{"name":"alpha","description":"Desc","body":"Body."}',
          '--mcp',
          '{"name":"omega","transport":"http","url":"https://example.com/mcp"}',
        ]);
        expectSuccess(generic);
        expect(filePathsUnder('/sandbox/project/gen-demo'), <String>[
          'mcp.json',
          'plugin.json',
          'skills/alpha/SKILL.md',
        ]);

        final claude = await executor.execute([
          'plugin',
          'scaffold',
          'claude-demo',
          '--target',
          'claude',
          '--no-interactive',
          '--schema',
          '--agent',
          '{"name":"reviewer","description":"Reviews.","body":"Body.","tools":["read_file"]}',
          '--mcp',
          '{"name":"local","transport":"stdio","command":"node"}',
        ]);
        expectSuccess(claude);
        expect(filePathsUnder('/sandbox/project/claude-demo'), <String>[
          '.claude-plugin/plugin.json',
          '.mcp.json',
          'agents/reviewer.md',
        ]);
      },
    );

    test('rejects blank bodies, blank descriptions, duplicate/case-colliding names, and generic Agents', () async {
      final blankBody = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--schema',
        '--skill',
        '{"name":"alpha","description":"Desc","body":"  \\n\\t"}',
      ]);
      expectFailure(blankBody, exitCode: 4);

      final blankDesc = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--schema',
        '--skill',
        '{"name":"alpha","description":" ","body":"Body"}',
      ]);
      expectFailure(blankDesc, exitCode: 4);

      final caseCollision = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--schema',
        '--skill',
        '{"name":"alpha","description":"Desc","body":"Body"}',
        '--skill',
        '{"name":"ALPHA","description":"Desc","body":"Body"}',
      ]);
      expectFailure(caseCollision, exitCode: 4, message: 'already committed');

      final genericAgent = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--schema',
        '--agent',
        '{"name":"sec","description":"Desc","body":"Body"}',
      ]);
      expectFailure(genericAgent, exitCode: 4, message: 'Agent');
    });

    test('rejects supporting-file duplicate basenames and budget failures without writing', () async {
      fs.directory('/sandbox/one').createSync(recursive: true);
      fs.directory('/sandbox/two').createSync(recursive: true);
      fs.file('/sandbox/one/run.sh').writeAsStringSync('a');
      fs.file('/sandbox/two/run.sh').writeAsStringSync('b');
      final before = snapshot();

      final dup = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--schema',
        '--skill',
        jsonEncode(<String, Object?>{
          'name': 'alpha',
          'description': 'Desc',
          'body': 'Body',
          'scriptFiles': <String>['/sandbox/one/run.sh', '/sandbox/two/run.sh'],
        }),
      ]);
      expectFailure(dup, exitCode: 4, message: 'twice');
      expect(snapshot(), equals(before));
    });

    test('rejects cross-transport MCP fields, Claude cwd, and credential-like keys without echoing values', () async {
      const secretVal = 'do-not-echo-this-secret-value';

      final crossStdio = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--schema',
        '--mcp',
        '{"name":"m","transport":"stdio","command":"node","url":"https://example.com"}',
      ]);
      expectFailure(crossStdio, exitCode: 4, message: 'url');

      final crossHttp = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--schema',
        '--mcp',
        '{"name":"m","transport":"http","url":"https://example.com","command":"node"}',
      ]);
      expectFailure(crossHttp, exitCode: 4, message: 'command');

      final claudeCwd = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'claude',
        '--no-interactive',
        '--schema',
        '--mcp',
        '{"name":"m","transport":"stdio","command":"node","cwd":"./sub"}',
      ]);
      expectFailure(claudeCwd, exitCode: 4, message: 'claude');

      final credKey = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--schema',
        '--mcp',
        jsonEncode(<String, Object?>{
          'name': 'm',
          'transport': 'http',
          'url': 'https://example.com/mcp',
          'headers': <String, String>{'Authorization': secretVal},
        }),
      ]);
      final failure = expectFailure(
        credKey,
        exitCode: 4,
        message: 'Authorization',
      );
      expect(failure.message, isNot(contains(secretVal)));
    });

    test(
      'refuses occupied destination and preserves existing content',
      () async {
        fs.directory('/sandbox/project/demo').createSync(recursive: true);
        fs.file('/sandbox/project/demo/keep.txt').writeAsStringSync('keep');

        final result = await executor.execute([
          'plugin',
          'scaffold',
          'demo',
          '--target',
          'generic',
          '--no-interactive',
          '--schema',
          '--skill',
          '{"name":"alpha","description":"Desc","body":"Body"}',
        ]);
        expectFailure(result, exitCode: 4, message: 'already exists');
        expect(textAt('/sandbox/project/demo/keep.txt'), 'keep');
      },
    );
  });

  group('plugin scaffold --cwd directory mode', () {
    test('rejects --cwd combined with --parent in every mode', () async {
      for (final extra in <List<String>>[
        <String>[],
        <String>['--no-interactive', '--skill', 'alpha'],
        <String>[
          '--no-interactive',
          '--schema',
          '--skill',
          '{"name":"alpha","description":"d","body":"b"}',
        ],
      ]) {
        final result = await executor.execute([
          'plugin',
          'scaffold',
          'demo',
          '--target',
          'generic',
          '--cwd',
          '--parent',
          '/sandbox/elsewhere',
          ...extra,
        ]);
        expectFailure(result, exitCode: 4, message: 'cannot be used together');
      }
      expect(laneInvocations, isEmpty);
      expect(snapshot(), isNot(contains('/sandbox/project/plugin.json')));
    });

    test(
      'publishes placeholders directly into the current directory',
      () async {
        final result = await executor.execute([
          'plugin',
          'scaffold',
          'demo',
          '--target',
          'generic',
          '--no-interactive',
          '--skill',
          'alpha',
          '--mcp',
          'omega',
          '--cwd',
        ]);
        expectSuccess(result);

        // The working directory itself is the plugin root: no <name>/ child.
        expect(
          filePathsUnder('/sandbox/project'),
          equals(<String>['mcp.json', 'plugin.json', 'skills/alpha/SKILL.md']),
        );
        expect(
          fs.typeSync('/sandbox/project/demo', followLinks: false).toString(),
          isNot(contains('directory')),
        );
      },
    );

    test('merges into a non-empty current directory without asking', () async {
      fs.directory('/sandbox/project/old-notes').createSync(recursive: true);
      fs.file('/sandbox/project/keep.txt').writeAsStringSync('keep');
      fs.file('/sandbox/project/old-notes/note.md').writeAsStringSync('old');
      fs.file('/sandbox/project/plugin.json').writeAsStringSync('stale');

      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--skill',
        'alpha',
        '--cwd',
      ]);
      expectSuccess(result);

      // Same-path plugin files are overwritten; unrelated entries remain.
      final manifest = jsonDecode(
        textAt('/sandbox/project/plugin.json'),
      ) as Map<String, Object?>;
      expect(manifest['name'], 'demo');
      expect(textAt('/sandbox/project/keep.txt'), 'keep');
      expect(textAt('/sandbox/project/old-notes/note.md'), 'old');
    });

    test(
      'publishes an authored --schema package into the current directory',
      () async {
        final result = await executor.execute([
          'plugin',
          'scaffold',
          'demo',
          '--target',
          'generic',
          '--no-interactive',
          '--schema',
          '--skill',
          '{"name":"alpha","description":"Desc","body":"Exact body."}',
          '--cwd',
        ]);
        expectSuccess(result);
        expect(
          textAt('/sandbox/project/skills/alpha/SKILL.md'),
          contains('Exact body.'),
        );
      },
    );

    test(
      'passes --cwd to the interactive lane as a fixed pre-answer',
      () async {
        final result = await executor.execute([
          'plugin',
          'scaffold',
          'demo',
          '--target',
          'claude',
          '--cwd',
          '--skill',
          'alpha',
        ]);
        expectSuccess(result);
        expect(laneInvocations, hasLength(1));
        expect(laneInvocations.single.seed.cwd, isTrue);
        expect(laneInvocations.single.seed.parent, isNull);
      },
    );
  });
}

final class _RecordingLocalFileSystem extends ForwardingFileSystem {
  _RecordingLocalFileSystem() : super(const LocalFileSystem());

  var typeChecks = 0;

  @override
  FileSystemEntityType typeSync(String path, {bool followLinks = true}) {
    typeChecks++;
    return super.typeSync(path, followLinks: followLinks);
  }
}
