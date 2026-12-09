import 'package:agent_resource/src/diagnostics/app_diagnostics.dart';
import 'package:agent_resource/src/lifecycle/management_documents.dart';
import 'package:agent_resource/src/services/plugin_publication_service.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/services/plugin_scaffold_service.dart';
import 'package:file/memory.dart';
import 'package:logsmith/logsmith.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

import '../../support/memory_no_replace_move.dart';

void main() {
  late MemoryFileSystem fs;
  late List<String?> answers;
  late List<String> confirmations;
  late List<bool> confirmAnswers;
  late List<String> reviews;
  late MemoryNoReplaceMove move;
  late PluginScaffoldService service;
  late List<Record> records;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/sandbox/project').createSync(recursive: true);
    fs.currentDirectory = '/sandbox/project';
    answers = <String?>[];
    confirmations = <String>[];
    confirmAnswers = <bool>[];
    reviews = <String>[];
    records = <Record>[];
    final log = AppDiagnostics.capturing(records.add, verbosity: 1);
    move = MemoryNoReplaceMove(fs);
    service = PluginScaffoldService(
      fileSystem: fs,
      terminal: () => true,
      ask: (label) async => answers.isEmpty ? null : answers.removeAt(0),
      confirm: (summary) async {
        confirmations.add(summary);
        return confirmAnswers.isEmpty ? false : confirmAnswers.removeAt(0);
      },
      presentReview: reviews.add,
      publication: PluginPublicationService(
        fileSystem: fs,
        io: LifecycleIO(fs: fs),
        move: move,
        log: log,
      ),
      log: log,
    );
  });

  /// Scripts the minimal fresh session behind a fully pre-answered request.
  PluginScaffoldRequest minimalRequest({
    PluginTarget target = PluginTarget.portable,
    String name = 'demo-plugin',
    String parent = '/sandbox/project',
    bool dryRun = false,
    bool showContent = false,
    bool apply = false,
    String? planId,
    bool yes = false,
    bool publish = false,
  }) {
    answers.add('fresh');
    // Three opt-in gates declined, then the publication offer answered
    // with [publish].
    confirmAnswers.addAll(<bool>[false, false, false, publish]);
    return PluginScaffoldRequest(
      target: target,
      name: name,
      parent: parent,
      dryRun: dryRun,
      showContent: showContent,
      apply: apply,
      planId: planId,
      yes: yes,
    );
  }

  /// An admitted local Skill import fixture and its scripted session.
  ///
  /// `/sandbox/imported/greeter` is a valid portable Skill; the session
  /// selects it through the `imports` component decision.
  void scriptSkillImport() {
    fs.directory('/sandbox/imported/greeter').createSync(recursive: true);
    fs
        .file('/sandbox/imported/greeter/SKILL.md')
        .writeAsStringSync(
          '---\nname: greeter\ndescription: A greeting skill.\n---\n# Greeter\n',
        );
  }

  PluginScaffoldRequest importRequest({
    bool apply = false,
    String? planId,
    bool yes = false,
    bool publish = false,
  }) {
    answers.addAll(<String?>[
      'imports', // component decision
      'skill', // import source kind
      '/sandbox/imported', // source path
      'skill:src1:greeter', // selected Skill identity
    ]);
    confirmAnswers.addAll(<bool>[
      true, // add a local import source
      true, // import the inventoried Skill
      false, // no more import sources
      false, // no optional metadata
      publish, // publication offer
    ]);
    return PluginScaffoldRequest(
      target: PluginTarget.portable,
      name: 'demo-plugin',
      parent: '/sandbox/project',
      apply: apply,
      planId: planId,
      yes: yes,
    );
  }

  /// The publication-offer confirmation, when one was asked.
  String? publicationOffer() {
    for (final confirmation in confirmations) {
      if (confirmation.contains('Publish')) return confirmation;
    }
    return null;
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

    test('review offers publication; declining keeps the plan', () async {
      final outcome = await service.scaffold(minimalRequest());

      expect(outcome.outcome, 'planned');
      expect(outcome.data['reviewed'], isTrue);
      expect(outcome.data['publication'], 'declined');
      final offer = publicationOffer();
      expect(offer, isNotNull);
      expect(offer, contains('Publish'));
      expect(offer, contains('demo-plugin'));
      expect(offer, contains(outcome.plan.planId));
      expect(offer, contains('/sandbox/project/demo-plugin'));
      // Value-free: the review never carries file content.
      expect(offer, isNot(contains('plugin.schema.json')));
    });

    test('confirming publication publishes the verified package', () async {
      final outcome = await service.scaffold(minimalRequest(publish: true));

      expect(outcome.outcome, 'published');
      expect(outcome.data['writes'], isTrue);
      expect(
        fs.file('/sandbox/project/demo-plugin/plugin.json').existsSync(),
        isTrue,
      );
      expect(move.calls, 1);
      final publication = outcome.data['publication']! as Map<String, Object?>;
      expect(publication['status'], 'published');
      expect(publication['receiptId'], isA<String>());
      expect(publication['recordingPending'], isFalse);
      expect(publicationOffer(), isNotNull);
    });

    test('--yes skips only the publication confirmation', () async {
      final outcome = await service.scaffold(minimalRequest(yes: true));

      expect(outcome.outcome, 'published');
      // Every content gate was still asked; only the final confirmation
      // was skipped — the review itself was still disclosed.
      expect(confirmations, hasLength(3));
      expect(publicationOffer(), isNull);
      expect(reviews, hasLength(1));
      expect(
        reviews.single,
        allOf(
          contains('Publish the reviewed plugin package?'),
          contains(outcome.plan.planId),
        ),
      );
    });

    test('--dry-run prints the plan without review', () async {
      final outcome = await service.scaffold(minimalRequest(dryRun: true));

      expect(outcome.outcome, 'planned');
      expect(outcome.data['dryRun'], isTrue);
      expect(outcome.data['reviewed'], isFalse);
      expect(outcome.data.containsKey('publication'), isFalse);
      // Only the three opt-in gates were confirmed; no review offer.
      expect(confirmations, hasLength(3));
      expect(publicationOffer(), isNull);
    });

    test('--apply without --plan-id is refused before any question', () async {
      try {
        await service.scaffold(minimalRequest(apply: true, yes: true));
        fail('expected a pairing refusal');
      } on MambaException catch (error) {
        expect(error.exitCode, 4);
        expect(error.message, contains('--plan-id'));
      }
      // The pairing is checked up front: nothing was asked.
      expect(confirmations, isEmpty);
    });

    test(
      'a stale --plan-id replans and reports the current identity',
      () async {
        final reviewed = await service.scaffold(minimalRequest());
        final planId = reviewed.plan.planId;
        confirmations.clear();

        try {
          await service.scaffold(
            minimalRequest(
              apply: true,
              planId: 'plugin-scaffold-${'0' * 64}',
              yes: true,
            ),
          );
          fail('expected a stale plan refusal');
        } on MambaException catch (error) {
          expect(error.exitCode, 4);
          expect(error.message, contains('stale'));
          expect(error.message, contains(planId));
          // The publication offer is never reached for a stale plan.
          expect(publicationOffer(), isNull);
        }
      },
    );

    test('a current --plan-id publishes the reviewed plan', () async {
      final reviewed = await service.scaffold(minimalRequest());

      final applied = await service.scaffold(
        minimalRequest(apply: true, planId: reviewed.plan.planId, yes: true),
      );

      expect(applied.outcome, 'published');
      expect(
        fs.file('/sandbox/project/demo-plugin/plugin.json').existsSync(),
        isTrue,
      );
    });

    test('declining the apply confirmation cancels with status 7', () async {
      final reviewed = await service.scaffold(minimalRequest());

      try {
        await service.scaffold(
          minimalRequest(
            apply: true,
            planId: reviewed.plan.planId,
            publish: false,
          ),
        );
        fail('expected a cancellation');
      } on MambaException catch (error) {
        expect(error.exitCode, 7);
        expect(error.message, contains('cancelled'));
      }
    });

    test(
      'a changed import file refuses apply as drift and reports the new id',
      () async {
        scriptSkillImport();
        final reviewed = await service.scaffold(importRequest());
        final planId = reviewed.plan.planId;
        confirmations.clear();

        fs
            .file('/sandbox/imported/greeter/SKILL.md')
            .writeAsStringSync(
              '---\nname: greeter\ndescription: A changed skill.\n---\n# Greeter\n',
            );

        try {
          await service.scaffold(
            importRequest(apply: true, planId: planId, yes: true),
          );
          fail('expected a drift refusal');
        } on MambaException catch (error) {
          expect(error.exitCode, 4);
          expect(error.message, contains('stale'));
          final current = RegExp(r'plugin-scaffold-[0-9a-f]{64}')
              .firstMatch(error.message)
              ?.group(0);
          expect(current, isNotNull);
          expect(current, isNot(equals(planId)));
        }
      },
    );

    test('a differing destination refuses apply as drift', () async {
      final reviewed = await service.scaffold(minimalRequest());
      fs.directory('/sandbox/other').createSync(recursive: true);

      try {
        await service.scaffold(
          minimalRequest(
            parent: '/sandbox/other',
            apply: true,
            planId: reviewed.plan.planId,
            yes: true,
          ),
        );
        fail('expected a drift refusal');
      } on MambaException catch (error) {
        expect(error.exitCode, 4);
        expect(error.message, contains('stale'));
      }
    });

    test('unrelated filesystem drift does not invalidate the plan', () async {
      scriptSkillImport();
      final reviewed = await service.scaffold(importRequest());

      // Files outside the reviewed boundary are never observed.
      fs.directory('/sandbox/unrelated').createSync(recursive: true);
      fs.file('/sandbox/unrelated/junk.txt').writeAsStringSync('noise');
      fs.file('/sandbox/project/notes.txt').writeAsStringSync('noise');

      final applied = await service.scaffold(
        importRequest(apply: true, planId: reviewed.plan.planId, yes: true),
      );

      // The replan reproduced the reviewed identity, so the run passed
      // the drift check and published the reviewed package.
      expect(applied.outcome, 'published');
      expect(
        fs.file('/sandbox/project/demo-plugin/plugin.json').existsSync(),
        isTrue,
      );
    });

    test(
      'a staged package failing target validation refuses before publication',
      () async {
        // A Skill whose SKILL.md has no frontmatter fails the portable
        // package validation the staged revalidation runs.
        answers.addAll(<String?>['fresh', 'badskill', 'no frontmatter here']);
        confirmAnswers.addAll(<bool>[
          true, // add a Skill
          false, // no more files in the Skill
          false, // no more Skills
          false, // no MCP server
          false, // no optional metadata
        ]);

        try {
          await service.scaffold(
            const PluginScaffoldRequest(
              target: PluginTarget.portable,
              name: 'demo-plugin',
              parent: '/sandbox/project',
              yes: true,
            ),
          );
          fail('expected a staged revalidation refusal');
        } on MambaException catch (error) {
          expect(error.exitCode, 2);
          expect(error.message, contains('validation'));
        }
        final refusal = records.singleWhere(
          (record) => record.attrs['event'] == 'plugin.validation.refused',
        );
        expect(refusal.attrs['failure_category'], 'specification');
        expect(refusal.attrs['finding_count'], greaterThan(0));
        expect(
          fs.directory('/sandbox/project/demo-plugin').existsSync(),
          isFalse,
        );
      },
    );
  });
}
