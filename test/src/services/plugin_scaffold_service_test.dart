import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/services/plugin_scaffold_service.dart';
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  late MemoryFileSystem fs;
  late List<String?> answers;
  late List<bool> confirmAnswers;
  late PluginScaffoldService service;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/sandbox/project').createSync(recursive: true);
    fs.currentDirectory = '/sandbox/project';
    answers = <String?>[];
    confirmAnswers = <bool>[];
    service = PluginScaffoldService(
      fileSystem: fs,
      terminal: () => true,
      ask: (label) async => answers.isEmpty ? null : answers.removeAt(0),
      confirm: (summary) async =>
          confirmAnswers.isEmpty ? false : confirmAnswers.removeAt(0),
    );
  });

  /// Scripts the minimal fresh session behind a fully pre-answered request.
  PluginScaffoldRequest minimalRequest({
    PluginTarget target = PluginTarget.portable,
    String name = 'demo-plugin',
    String parent = '/sandbox/project',
    bool dryRun = false,
    bool showContent = false,
  }) {
    answers.add('fresh');
    confirmAnswers.addAll(<bool>[false, false, false]);
    return PluginScaffoldRequest(
      target: target,
      name: name,
      parent: parent,
      dryRun: dryRun,
      showContent: showContent,
    );
  }

  group('PluginScaffoldService', () {
    test('plans a minimal package without touching the filesystem', () async {
      final outcome = await service.scaffold(minimalRequest());

      expect(outcome.command, 'plugin scaffold');
      expect(outcome.outcome, 'planned');
      expect(outcome.data['target'], 'portable');
      expect(outcome.data['destination'], '/sandbox/project/demo-plugin');
      expect(outcome.data['writes'], isFalse);
      expect(outcome.data['dryRun'], isFalse);
      expect(
        outcome.plan.planId,
        matches(RegExp(r'^plugin-scaffold-[0-9a-f]{64}$')),
      );
      expect(outcome.plan.destination, '/sandbox/project/demo-plugin');
      expect(outcome.plan.target, PluginTarget.portable);
      expect(
        [for (final file in outcome.plan.files) file.path],
        <String>['plugin.json'],
      );
      expect(
        fs.directory('/sandbox/project/demo-plugin').existsSync(),
        isFalse,
      );
    });

    test('recomputes the same plan identity for identical input', () async {
      final first = await service.scaffold(minimalRequest());
      final second = await service.scaffold(minimalRequest());

      expect(second.plan.planId, equals(first.plan.planId));
      expect(second.plan.files, hasLength(1));
      expect(
        second.plan.files.single.sha256,
        equals(first.plan.files.single.sha256),
      );
    });

    test(
      'a different destination or content changes the plan identity',
      () async {
        fs.directory('/sandbox/other').createSync(recursive: true);
        final base = await service.scaffold(minimalRequest());
        final elsewhere = await service.scaffold(
          minimalRequest(parent: '/sandbox/other'),
        );

        expect(elsewhere.plan.planId, isNot(equals(base.plan.planId)));

        final renamed = await service.scaffold(minimalRequest(name: 'other'));
        expect(renamed.plan.planId, isNot(equals(base.plan.planId)));
      },
    );

    test('emits the selected target envelope', () async {
      final outcome = await service.scaffold(
        minimalRequest(target: PluginTarget.claude),
      );

      expect(outcome.plan.target, PluginTarget.claude);
      expect(
        [for (final file in outcome.plan.files) file.path],
        <String>['.claude-plugin/plugin.json'],
      );
    });

    test('displayContent carries exact bytes with secrets redacted', () async {
      answers.addAll(<String?>[
        'fresh',
        // A stdio server carrying an environment value.
        'local-tools',
        'stdio',
        'node',
        'API_TOKEN',
        's3cr3t-value',
        // An http server carrying a credential header.
        'remote-api',
        'http',
        'https://mcp.example.com/v1',
        'Authorization',
        'Bearer abc123',
      ]);
      confirmAnswers.addAll(<bool>[
        false, // no Skills
        true, // add an MCP server
        false, // no arguments
        true, // set environment variables
        false, // no more env vars
        false, // no working directory
        true, // add another MCP server
        true, // set headers
        false, // no more headers
        false, // no more MCP servers
        false, // no metadata
      ]);

      final outcome = await service.scaffold(minimalRequest(showContent: true));

      final content = outcome.displayContent;
      expect(content, isNotNull);
      expect(content!.keys, containsAll(<String>['plugin.json', 'mcp.json']));
      // The manifest is shown byte-exact.
      expect(content['plugin.json'], contains('"name": "demo-plugin"'));
      // Environment values and header credentials never appear.
      expect(content['mcp.json'], isNot(contains('s3cr3t-value')));
      expect(content['mcp.json'], isNot(contains('Bearer abc123')));
      expect(content['mcp.json'], contains('API_TOKEN'));
      expect(content['mcp.json'], contains('Authorization'));
      expect(content['mcp.json'], contains('redacted'));
    });

    test('imports and both run the local import flow', () async {
      for (final decision in ['imports', 'both']) {
        answers
          ..clear()
          ..addAll(<String?>['portable', 'demo-plugin', decision]);
        confirmAnswers
          ..clear()
          ..addAll(
            decision == 'imports'
                ? <bool>[
                    true, // accept the cwd parent default
                    false, // no local import source
                    false, // no optional metadata
                  ]
                : <bool>[
                    true, // accept the cwd parent default
                    false, // no local import source
                    false, // no fresh Skill
                    false, // no fresh MCP server
                    false, // no optional metadata
                  ],
          );

        final outcome = await service.scaffold(const PluginScaffoldRequest());

        expect(outcome.outcome, 'planned');
        final sources = outcome.data['sources']! as Map<String, Object?>;
        expect(sources['decision'], decision);
      }
    });

    test('refuses to ask when no question callback is wired', () async {
      final unavailable = PluginScaffoldService(fileSystem: fs);

      try {
        await unavailable.scaffold(const PluginScaffoldRequest());
        fail('expected a refusal without an ask callback');
      } on MambaException catch (error) {
        expect(error.exitCode, 4);
        expect(error.message, contains('terminal'));
      }
    });

    test('rejects a parent that is not an existing directory', () async {
      try {
        await service.scaffold(minimalRequest(parent: '/sandbox/missing'));
        fail('expected a refusal for a missing parent');
      } on MambaException catch (error) {
        expect(error.exitCode, 2);
        expect(error.message, contains('/sandbox/missing'));
      }
    });
  });
}
