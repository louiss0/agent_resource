import 'package:agent_resource/src/plugin/plugin_creation_setup.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/services/plugin_scaffold_setup_service.dart';
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  late MemoryFileSystem fileSystem;
  late PluginScaffoldSetupService service;

  setUp(() {
    fileSystem = MemoryFileSystem(style: FileSystemStyle.posix);
    fileSystem.directory('/workspace').createSync(recursive: true);
    fileSystem.currentDirectory = fileSystem.directory('/workspace');
    service = PluginScaffoldSetupService(fileSystem: fileSystem);
  });

  PluginScaffoldSetupSeed seed({
    PluginTarget? target,
    String? parent,
    bool explicitParent = false,
    bool cwd = false,
    List<String> skills = const <String>['committed-skill'],
    List<String> agents = const <String>[],
    List<String> mcps = const <String>[],
  }) {
    return PluginScaffoldSetupSeed(
      packageName: 'demo-plugin',
      target: target,
      parent: parent,
      explicitParent: explicitParent,
      cwd: cwd,
      committedSkillNames: skills,
      committedAgentNames: agents,
      committedMcpServerNames: mcps,
    );
  }

  PluginScaffoldSetupAnswers answers({
    PluginTarget? target = PluginTarget.claude,
    String parent = '',
    String skills = '',
    String agents = '',
    String mcps = '',
  }) {
    return PluginScaffoldSetupAnswers(
      target: target,
      parent: parent,
      additionalSkillNames: skills,
      additionalAgentNames: agents,
      additionalMcpServerNames: mcps,
    );
  }

  group('resolve', () {
    test('trims answers, defaults a blank parent, and preserves committed-first ordering', () {
      final resolution = service.resolve(
        seed(
          agents: const <String>['committed-agent'],
          mcps: const <String>['committed-mcp'],
        ),
        answers(
          parent: '  ',
          skills: ' extra-skill, with comma \nsecond skill ',
          agents: 'extra-agent',
          mcps: 'extra mcp',
        ),
      );

      final accepted = resolution as PluginScaffoldSetupAccepted;
      expect(accepted.setup.parent, '/workspace');
      expect(accepted.setup.destination, '/workspace/demo-plugin');
      expect(accepted.setup.skillNames, <String>[
        'committed-skill',
        'extra-skill, with comma',
        'second skill',
      ]);
      expect(accepted.setup.agentNames, <String>[
        'committed-agent',
        'extra-agent',
      ]);
      expect(accepted.setup.mcpServerNames, <String>[
        'committed-mcp',
        'extra mcp',
      ]);
      expect(
        accepted.setup.resourcesInAuthoringOrder.map(
          (resource) => resource.name,
        ),
        <String>[
          'committed-skill',
          'extra-skill, with comma',
          'second skill',
          'committed-agent',
          'extra-agent',
          'committed-mcp',
          'extra mcp',
        ],
      );
    });

    test('trims committed resource names once when the seed is created', () {
      final resolution = service.resolve(
        seed(skills: const <String>['  committed-skill  ']),
        answers(),
      );

      expect(
        (resolution as PluginScaffoldSetupAccepted).setup.skillNames,
        <String>['committed-skill'],
      );
    });

    test('trims a nonblank parent before resolution', () {
      fileSystem.directory('/elsewhere').createSync();

      final resolution = service.resolve(
        seed(),
        answers(parent: '  /elsewhere  '),
      );

      expect(
        (resolution as PluginScaffoldSetupAccepted).setup.parent,
        '/elsewhere',
      );
    });

    test('blank parent means the current-directory default even inside a repository', () {
      fileSystem
          .directory('/workspace/repo/authoring/nested')
          .createSync(recursive: true);
      fileSystem.file('/workspace/repo/pubspec.yaml').writeAsStringSync('');
      fileSystem.currentDirectory = fileSystem.directory(
        '/workspace/repo/authoring/nested',
      );
      final nestedService = PluginScaffoldSetupService(fileSystem: fileSystem);

      final resolution = nestedService.resolve(seed(), answers(parent: '  '));

      expect(
        (resolution as PluginScaffoldSetupAccepted).setup.parent,
        '/workspace/repo/authoring/nested',
      );
    });

    test('omitted or blank non-interactive parent means the current-directory default inside a repository', () {
      fileSystem
          .directory('/workspace/repo/authoring/nested')
          .createSync(recursive: true);
      fileSystem.file('/workspace/repo/pubspec.yaml').writeAsStringSync('');
      fileSystem.currentDirectory = fileSystem.directory(
        '/workspace/repo/authoring/nested',
      );
      final nestedService = PluginScaffoldSetupService(fileSystem: fileSystem);

      for (final parent in <String?>[null, '  ']) {
        expect(
          nestedService.resolveNonInteractiveDestination(parent, 'demo-plugin'),
          '/workspace/repo/authoring/nested/demo-plugin',
        );
      }
    });

    test('nonblank relative parent still resolves from the current cwd', () {
      fileSystem
          .directory('/workspace/repo/authoring/nested/incoming')
          .createSync(recursive: true);
      fileSystem.file('/workspace/repo/pubspec.yaml').writeAsStringSync('');
      fileSystem.currentDirectory = fileSystem.directory(
        '/workspace/repo/authoring/nested',
      );
      final nestedService = PluginScaffoldSetupService(fileSystem: fileSystem);

      final resolution = nestedService.resolve(
        seed(),
        answers(parent: ' incoming '),
      );

      expect(
        (resolution as PluginScaffoldSetupAccepted).setup.parent,
        '/workspace/repo/authoring/nested/incoming',
      );
    });

    test(
      'resolves --cwd into plugin-directory mode at the current directory',
      () {
        fileSystem.file('/workspace/keep.txt').writeAsStringSync('keep');

        final resolution = service.resolve(
          seed(cwd: true),
          answers(parent: ' /elsewhere '),
        );

        final accepted = resolution as PluginScaffoldSetupAccepted;
        expect(accepted.setup.pluginDirectory, '/workspace');
        expect(accepted.setup.parent, isNull);
        expect(accepted.setup.destination, '/workspace');
      },
    );

    test('rejects --cwd when the current directory is not a directory', () {
      fileSystem.directory('/workspace').deleteSync(recursive: true);

      final resolution = service.resolve(seed(cwd: true), answers());

      final rejected = resolution as PluginScaffoldSetupRejected;
      final issue = rejected.issues.singleWhere(
        (candidate) => candidate.label == setupPluginDirectoryLabel,
      );
      expect(issue.code, 'invalid-cwd');
    });

    test('does not refuse a non-empty current directory during setup', () {
      fileSystem.file('/workspace/keep.txt').writeAsStringSync('keep');

      final resolution = service.resolve(seed(cwd: true), answers());

      expect(resolution, isA<PluginScaffoldSetupAccepted>());
    });

    test('rejects missing target with a target-labelled issue', () {
      final resolution = service.resolve(seed(), answers(target: null));

      final rejected = resolution as PluginScaffoldSetupRejected;
      expect(rejected.issues.single.label, setupTargetLabel);
      expect(rejected.issues.single.code, 'required-target');
    });

    test('rejects missing and non-directory parents on the parent field', () {
      for (final parent in <String>['/missing', '/file-parent']) {
        if (parent == '/file-parent') {
          fileSystem.file(parent).writeAsStringSync('file');
        }
        final resolution = service.resolve(seed(), answers(parent: parent));

        final rejected = resolution as PluginScaffoldSetupRejected;
        expect(
          rejected.issues.map((issue) => issue.label),
          contains(setupParentLabel),
        );
        expect(
          rejected.issues
              .firstWhere((issue) => issue.label == setupParentLabel)
              .code,
          'invalid-parent',
        );
      }
    });

    test('rejects an occupied interactive destination on the parent field', () {
      fileSystem.directory('/workspace/demo-plugin').createSync();

      final resolution = service.resolve(seed(), answers());

      final rejected = resolution as PluginScaffoldSetupRejected;
      final issue = rejected.issues.singleWhere(
        (candidate) => candidate.label == setupParentLabel,
      );
      expect(issue.code, 'occupied-destination');
    });

    test(
      'rejects duplicate skill names case-insensitively on the editable field',
      () {
        final resolution = service.resolve(
          seed(skills: const <String>['Alpha']),
          answers(skills: 'first\nALPHA'),
        );

        final rejected = resolution as PluginScaffoldSetupRejected;
        final issue = rejected.issues.singleWhere(
          (candidate) => candidate.label == setupAdditionalSkillNamesLabel,
        );
        expect(issue.code, 'duplicate-resource-name');
      },
    );

    test('uses exact duplicate detection for MCP names', () {
      final resolution = service.resolve(
        seed(skills: const <String>[], mcps: const <String>['Server']),
        answers(mcps: 'server\nServer'),
      );

      final rejected = resolution as PluginScaffoldSetupRejected;
      final issue = rejected.issues.singleWhere(
        (candidate) => candidate.label == setupAdditionalMcpNamesLabel,
      );
      expect(issue.code, 'duplicate-resource-name');
      expect(issue.message, contains('Server'));
    });

    test(
      'rejects unsafe path-derived skill and agent names on their own fields',
      () {
        final resolution = service.resolve(
          seed(skills: const <String>[]),
          answers(skills: 'bad/name', agents: 'bad\\name', mcps: 'any mcp'),
        );

        final rejected = resolution as PluginScaffoldSetupRejected;
        expect(
          rejected.issues.map((issue) => issue.label),
          containsAll(<String>[
            setupAdditionalSkillNamesLabel,
            setupAdditionalAgentNamesLabel,
          ]),
        );
      },
    );

    test('rejects additional agents for the generic target', () {
      final resolution = service.resolve(
        seed(),
        answers(target: PluginTarget.portable, agents: 'hidden-agent'),
      );

      final rejected = resolution as PluginScaffoldSetupRejected;
      expect(
        rejected.issues
            .singleWhere(
              (candidate) => candidate.label == setupAdditionalAgentNamesLabel,
            )
            .code,
        'unsupported-agent',
      );
    });

    test('rejects a setup with no total resources', () {
      final resolution = service.resolve(
        seed(skills: const <String>[]),
        answers(),
      );

      final rejected = resolution as PluginScaffoldSetupRejected;
      expect(
        rejected.issues.map((issue) => issue.code),
        contains('at-least-one-resource'),
      );
      expect(
        rejected.issues
            .firstWhere((issue) => issue.code == 'at-least-one-resource')
            .label,
        setupAdditionalSkillNamesLabel,
      );
    });
  });

  group('preflightSeed', () {
    test('accepts a coherent committed seed', () {
      expect(
        () => service.preflightSeed(
          seed(
            target: PluginTarget.claude,
            agents: const <String>['agent'],
            mcps: const <String>['mcp'],
          ),
        ),
        returnsNormally,
      );
    });

    test('rejects duplicate committed path-derived names case-insensitively as usage errors', () {
      expect(
        () => service.preflightSeed(
          seed(skills: const <String>['Alpha', 'alpha']),
        ),
        throwsA(
          isA<PluginScaffoldSetupUsageException>().having(
            (error) => error.code,
            'code',
            'duplicate-resource-name',
          ),
        ),
      );
    });

    test(
      'rejects committed agents for the generic target as a usage error',
      () {
        expect(
          () => service.preflightSeed(
            seed(
              target: PluginTarget.portable,
              agents: const <String>['agent'],
            ),
          ),
          throwsA(
            isA<PluginScaffoldSetupUsageException>().having(
              (error) => error.code,
              'code',
              'unsupported-agent',
            ),
          ),
        );
      },
    );

    test(
      'distinguishes an explicit occupied parent destination as a usage error',
      () {
        fileSystem.directory('/workspace/demo-plugin').createSync();

        expect(
          () => service.preflightSeed(
            seed(parent: '/workspace', explicitParent: true),
          ),
          throwsA(
            isA<PluginScaffoldSetupUsageException>()
                .having((error) => error.code, 'code', 'occupied-destination')
                .having((error) => error.interactive, 'interactive', isFalse),
          ),
        );
      },
    );

    test('does not classify the same occupancy as a usage error without an explicit parent', () {
      fileSystem.directory('/workspace/demo-plugin').createSync();

      expect(() => service.preflightSeed(seed()), returnsNormally);
    });

    test(
      'rejects --cwd combined with an explicit --parent as a usage error',
      () {
        expect(
          () => service.preflightSeed(
            seed(parent: '/workspace', explicitParent: true, cwd: true),
          ),
          throwsA(
            isA<PluginScaffoldSetupUsageException>().having(
              (error) => error.code,
              'code',
              'conflicting-destination-options',
            ),
          ),
        );
      },
    );

    test('rejects --cwd when the current directory is not a directory', () {
      fileSystem.directory('/workspace').deleteSync(recursive: true);

      expect(
        () => service.preflightSeed(seed(cwd: true)),
        throwsA(
          isA<PluginScaffoldSetupUsageException>().having(
            (error) => error.code,
            'code',
            'invalid-cwd',
          ),
        ),
      );
    });

    test('accepts a non-empty current directory under --cwd', () {
      fileSystem.file('/workspace/keep.txt').writeAsStringSync('keep');

      expect(() => service.preflightSeed(seed(cwd: true)), returnsNormally);
    });
  });

  group('resolveNonInteractivePluginDirectory', () {
    test('returns the normalized absolute current directory', () {
      expect(service.resolveNonInteractivePluginDirectory(), '/workspace');
    });

    test('rejects when the current directory is not a directory', () {
      fileSystem.directory('/workspace').deleteSync(recursive: true);

      expect(
        () => service.resolveNonInteractivePluginDirectory(),
        throwsA(
          isA<PluginScaffoldSetupUsageException>().having(
            (error) => error.code,
            'code',
            'invalid-cwd',
          ),
        ),
      );
    });
  });
}
