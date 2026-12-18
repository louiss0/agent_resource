import 'dart:convert';

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/plugin_scaffold.dart';
import 'package:agent_resource/src/lifecycle/management_documents.dart';
import 'package:agent_resource/src/plugin/interaction/plugin_interactive_scaffold_workflow.dart';
import 'package:agent_resource/src/plugin/plugin_creation_setup.dart';
import 'package:agent_resource/src/services/plugin_publication_service.dart';
import 'package:agent_resource/src/services/plugin_scaffold_setup_service.dart';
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

  PluginScaffoldCommand buildCommand({
    bool withLane = true,
    PluginInteractiveScaffoldWorkflow? interactiveWorkflow,
  }) {
    return PluginScaffoldCommand(
      setup: PluginScaffoldSetupService(fileSystem: fs),
      publication: PluginPublicationService(
        fileSystem: fs,
        io: LifecycleIO(fs: fs),
        move: move,
      ),
      hasTerminal: () => terminal,
      interactiveLane: withLane
          ? (invocation) async {
              laneInvocations.add(invocation);
              return 'interactive-lane-output';
            }
          : null,
      interactiveWorkflow: interactiveWorkflow,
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
        in fs
            .directory(root)
            .listSync(recursive: true, followLinks: false)) {
      if (fs.typeSync(entity.path, followLinks: false).toString().contains(
            'file',
          )) {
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
        '--editor',
        '--skill',
        '--agent',
        '--mcp',
        '--no-interactive',
      ]) {
        expect(help.output, contains(token), reason: token);
      }
      for (final removed in [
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
      expectFailure(result, exitCode: 4, message: '--target');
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
      expectFailure(result, exitCode: 4, message: '--skill');
    });

    test('conflicts with --editor', () async {
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--skill',
        'alpha',
        '--editor',
        'code',
      ]);
      expectFailure(result, exitCode: 4, message: '--editor');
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
        equals(<String>[
          'mcp.json',
          'plugin.json',
          'skills/alpha/SKILL.md',
        ]),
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
      final manifest =
          jsonDecode(textAt('/sandbox/project/demo/plugin.json'))
              as Map<String, Object?>;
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
        fs.typeSync(
          '/sandbox/parents/demo/skills/alpha/SKILL.md',
          followLinks: false,
        ).toString(),
        contains('file'),
      );
    });

    test(
      'an uncertain placement is recovery-required with status 1',
      () async {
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
      },
    );

    test(
      'placeholder publication writes only the destination tree',
      () async {
        Map<String, String> filesystemSnapshot() {
          final result = <String, String>{};
          for (final entity in fs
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
      },
    );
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

    test('validates pre-answers before terminal gating and delegation',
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
    });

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
        '--editor',
        'code --wait',
      ]);
      final success = expectSuccess(result);
      expect(success.output, contains('interactive-lane-output'));
      expect(laneInvocations, hasLength(1));
      final invocation = laneInvocations.single;
      expect(invocation.description, 'A demo package.');
      expect(invocation.editor, 'code --wait');
      expect(invocation.seed.packageName, 'demo');
      expect(invocation.seed.committedSkillNames, ['alpha']);
      expect(invocation.seed.committedAgentNames, ['beta']);
      expect(invocation.seed.committedMcpServerNames, ['omega']);
    });

    test(
      'uses the composed interactive workflow when no lane override exists',
      () async {
      final workflow = _RecordingInteractiveWorkflow(fileSystem: fs);
      executor = createExecutor(
        fileSystem: fs,
        pluginScaffold: buildCommand(
          withLane: false,
          interactiveWorkflow: workflow,
        ),
      ).fake();
      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        'A demo package.',
        '--target',
        'generic',
        '--editor',
        'code --wait',
      ]);
      final success = expectSuccess(result);
      expect(success.output, contains('composed-workflow-output'));
      expect(workflow.invocations, hasLength(1));
      expect(workflow.invocations.single.seed.packageName, 'demo');
      expect(workflow.invocations.single.description, 'A demo package.');
      expect(workflow.invocations.single.editor, 'code --wait');
      },
    );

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
}

final class _RecordingInteractiveWorkflow
    extends PluginInteractiveScaffoldWorkflow {
  _RecordingInteractiveWorkflow({required super.fileSystem});

  final List<_WorkflowInvocation> invocations = <_WorkflowInvocation>[];

  @override
  Future<String> run({
    required PluginScaffoldSetupSeed seed,
    String? description,
    String? editor,
  }) async {
    invocations.add(
      _WorkflowInvocation(
        seed: seed,
        description: description,
        editor: editor,
      ),
    );
    return 'composed-workflow-output';
  }
}

final class _WorkflowInvocation {
  const _WorkflowInvocation({
    required this.seed,
    required this.description,
    required this.editor,
  });

  final PluginScaffoldSetupSeed seed;
  final String? description;
  final String? editor;
}
