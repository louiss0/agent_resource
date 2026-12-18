import 'dart:convert';

import 'package:agent_resource/src/mcp/mcp_types.dart';
import 'package:agent_resource/src/plugin/interaction/noctua_form_session_adapter.dart';
import 'package:agent_resource/src/plugin/interaction/plugin_interactive_scaffold_workflow.dart';
import 'package:agent_resource/src/plugin/plugin_creation_metadata.dart';
import 'package:agent_resource/src/plugin/plugin_creation_setup.dart';
import 'package:agent_resource/src/plugin/plugin_interactive_review.dart';
import 'package:agent_resource/src/plugin/plugin_package_emitter.dart';
import 'package:agent_resource/src/plugin/plugin_package_report.dart';
import 'package:agent_resource/src/plugin/plugin_package_source.dart';
import 'package:agent_resource/src/plugin/plugin_resource_authoring.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/services/plugin_body_collection_service.dart';
import 'package:agent_resource/src/services/plugin_publication_service.dart';
import 'package:agent_resource/src/skill_validation.dart';
import 'package:crypto/crypto.dart';
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

import '../../../support/memory_no_replace_move.dart';

void main() {
  const secretEnvironmentValue = 'env-secret-do-not-review';
  const secretHeaderValue = 'header-secret-do-not-review';
  const skillBody = 'Exact skill body\\nDo not trim this.\\n';
  const agentBody = 'Exact agent body\\r\\nPreserve CRLF.\\r\\n';

  late MemoryFileSystem fs;
  late LifecycleOptions lifecycleOptions;
  late List<String> events;
  late List<String> cleanedDrafts;
  late PluginInteractiveReview? capturedReview;
  late bool publishDecision;
  late _RecordingPublication publication;

  PluginCreationSetup setupFor(
    PluginTarget target, {
    List<String> skills = const <String>['alpha'],
    List<String> agents = const <String>[],
    List<String> mcps = const <String>['backend', 'remote'],
  }) => PluginCreationSetup(
    packageName: 'demo-plugin',
    target: target,
    parent: '/workspace',
    destination: '/workspace/demo-plugin',
    skillNames: skills,
    agentNames: agents,
    mcpServerNames: mcps,
    committedSkillCount: skills.length,
    committedAgentCount: agents.length,
    committedMcpServerCount: mcps.length,
  );

  PluginScaffoldSetupSeed seedFor(PluginTarget target) =>
      PluginScaffoldSetupSeed(
        packageName: 'demo-plugin',
        target: target,
        parent: '/workspace',
        explicitParent: true,
        committedSkillNames: const <String>['alpha'],
        committedAgentNames: target == PluginTarget.portable
            ? const <String>[]
            : const <String>['reviewer'],
        committedMcpServerNames: const <String>['backend', 'remote'],
      );

  PluginBodyCollected collectedBody(String name, PluginBodyResourceKind kind) {
    final text = kind == PluginBodyResourceKind.skill ? skillBody : agentBody;
    final bytes = utf8.encode(text);
    final path = '/state/draft-$name';
    fs.directory(path).createSync(recursive: true);
    fs.file('$path/body.md').writeAsBytesSync(bytes);
    return PluginBodyCollected(
      draftId: 'draft-$name',
      draftPath: path,
      text: text,
      byteLength: bytes.length,
      sha256: sha256.convert(bytes).toString(),
    );
  }

  Object? authoredResource(
    PluginCreationResourceName resource,
    List<PluginInstructionBodyHandoff> handoffs,
  ) {
    switch (resource.type) {
      case PluginCreationResourceType.skill:
        final handoff = handoffs.singleWhere(
          (value) => value.name == resource.name,
        );
        return PluginAuthoredSkill(
          name: resource.name,
          description: 'Alpha skill description',
          bodyBytes: handoff.bodyBytes,
          scriptFiles: const <PluginSkillFile>[
            PluginSkillFile(basename: 'run.sh', bytes: <int>[1, 2, 3]),
          ],
          referenceFiles: const <PluginSkillFile>[
            PluginSkillFile(basename: 'notes.txt', bytes: <int>[4, 5]),
          ],
          assetFiles: const <PluginSkillFile>[
            PluginSkillFile(basename: 'pixel.png', bytes: <int>[6, 7, 8]),
          ],
        );
      case PluginCreationResourceType.agent:
        final handoff = handoffs.singleWhere(
          (value) => value.name == resource.name,
        );
        return PluginAuthoredAgent(
          name: resource.name,
          description: 'Reviewer agent description',
          bodyBytes: handoff.bodyBytes,
          tools: const <String>['Read', 'Grep'],
        );
      case PluginCreationResourceType.mcpServer:
        if (resource.name == 'remote') {
          return PluginMcpServer(
            name: resource.name,
            transport: McpTransport.http,
            url: 'https://example.test/mcp',
            headers: const <String, String>{'X-Test': secretHeaderValue},
          );
        }
        return PluginMcpServer(
          name: resource.name,
          transport: McpTransport.stdio,
          command: 'backend-server',
          args: const <String>['--serve'],
          env: const <String, String>{'CONFIG_VALUE': secretEnvironmentValue},
        );
    }
  }

  PluginInteractiveScaffoldWorkflow buildWorkflow({
    required PluginTarget target,
    PluginInteractiveSetupRunner? setupRunner,
    PluginInteractiveResourceRunner? resourceRunner,
    PluginInteractiveMetadataRunner? metadataRunner,
    PluginInteractiveReviewRunner? reviewRunner,
    PluginInteractiveBodyRunner? bodyRunner,
    PluginInteractiveDraftCleanupRunner? draftCleanupRunner,
    PluginInteractivePackageValidation? validatePackage,
  }) {
    final setup = setupFor(
      target,
      agents: target == PluginTarget.portable
          ? const <String>[]
          : const <String>['reviewer'],
    );
    return PluginInteractiveScaffoldWorkflow(
      fileSystem: fs,
      publication: publication,
      lifecycleOptions: lifecycleOptions,
      setupRunner:
          setupRunner ??
          (seed) async {
            events.add('setup');
            return FormSessionResult.completed(setup);
          },
      bodyRunner:
          bodyRunner ??
          (
            options, {
            required kind,
            required name,
            required profile,
            editorChoice,
            validateBody,
          }) async {
            events.add('body:${kind.name}:$name');
            final outcome = collectedBody(name, kind);
            expect(
              validateBody?.call(
                PluginBodyCandidate(
                  text: outcome.text,
                  byteLength: outcome.byteLength,
                ),
              ),
              isNull,
            );
            return outcome;
          },
      resourceRunner:
          resourceRunner ??
          (setup, resource, handoffs) async {
            events.add('resource:${resource.type.name}:${resource.name}');
            return FormSessionResult.completed(
              authoredResource(resource, handoffs),
            );
          },
      metadataRunner:
          metadataRunner ??
          (seed) async {
            events.add('metadata');
            return FormSessionResult.completed(
              PluginCreationMetadataPresentation(
                metadata: PluginMetadata(
                  name: seed.packageName,
                  description: seed.description,
                ),
              ),
            );
          },
      reviewRunner:
          reviewRunner ??
          (review) async {
            events.add('review');
            capturedReview = review;
            return FormSessionResult.completed(publishDecision);
          },
      draftCleanupRunner:
          draftCleanupRunner ??
          (options, draftIds) async {
            final ids = draftIds.toList();
            events.add('cleanup:${ids.join(',')}');
            cleanedDrafts.addAll(ids);
            for (final id in ids) {
              fs.directory('/state/$id').deleteSync(recursive: true);
            }
            return PluginDraftCleanupReport(
              cleanedDraftIds: ids,
              failures: const <PluginDraftCleanupFailure>[],
            );
          },
      validatePackage:
          validatePackage ??
          (package) {
            events.add('validate');
            return validatePluginPackageInMemory(package);
          },
    );
  }

  Future<String> runWorkflow(
    PluginInteractiveScaffoldWorkflow workflow,
    PluginTarget target,
  ) => workflow.run(
    seed: seedFor(target),
    description: 'A demonstration plugin',
    editor: 'test-editor',
  );

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/workspace').createSync(recursive: true);
    fs.directory('/home/user').createSync(recursive: true);
    fs.currentDirectory = '/workspace';
    lifecycleOptions = LifecycleOptions(
      processWorkingDirectory: '/workspace',
      environment: const <String, String>{'HOME': '/home/user'},
      scope: LifecycleScope.user,
      cwd: '/workspace',
      home: '/home/user',
      stateDir: '/state',
    );
    events = <String>[];
    cleanedDrafts = <String>[];
    capturedReview = null;
    publishDecision = true;
    publication = _RecordingPublication(onPublish: () => events.add('publish'));
  });

  group('end-to-end ordering and success', () {
    test('composes setup, strict resource order, metadata, validation, review, one publication, and cleanup', () async {
      final output = await runWorkflow(
        buildWorkflow(target: PluginTarget.claude),
        PluginTarget.claude,
      );

      expect(events, <String>[
        'setup',
        'body:skill:alpha',
        'resource:skill:alpha',
        'body:agent:reviewer',
        'resource:agent:reviewer',
        'resource:mcpServer:backend',
        'resource:mcpServer:remote',
        'metadata',
        'validate',
        'review',
        'publish',
        'cleanup:draft-alpha,draft-reviewer',
      ]);
      expect(publication.calls, 1);
      expect(publication.requests.single.destination, '/workspace/demo-plugin');
      expect(publication.requests.single.validateStaged, isNotNull);
      expect(cleanedDrafts, <String>['draft-alpha', 'draft-reviewer']);
      expect(output, contains('Published plugin package'));
      expect(output, contains('/workspace/demo-plugin'));
      expect(output, contains('Next steps'));
      expect(output, isNot(contains(secretEnvironmentValue)));
      expect(output, isNot(contains(secretHeaderValue)));
      expect(output, isNot(contains(skillBody)));
    });

    test('the fixed review is value-conscious and contains no content or secret values', () async {
      await runWorkflow(
        buildWorkflow(target: PluginTarget.claude),
        PluginTarget.claude,
      );

      final review = capturedReview!;
      final values = review.fixedValues();
      expect(values[pluginReviewTargetLabel], 'claude');
      expect(values[pluginReviewDestinationLabel], '/workspace/demo-plugin');
      expect(values[pluginReviewPackageNameLabel], 'demo-plugin');
      expect(values[pluginReviewSkillNamesLabel], <String>['alpha']);
      expect(values[pluginReviewAgentNamesLabel], <String>['reviewer']);
      expect(values[pluginReviewMcpServerNamesLabel], <String>[
        'backend',
        'remote',
      ]);
      expect(
        values[pluginReviewAssetPathsLabel],
        contains('skills/alpha/assets/pixel.png'),
      );
      expect(values[pluginReviewValidationLabel], contains('valid'));
      expect(values[pluginReviewSupportingFileCountsLabel], <String, int>{
        'scripts': 1,
        'references': 1,
        'assets': 1,
      });
      expect(
        values[pluginReviewDraftNotesLabel].toString(),
        contains('draft-alpha'),
      );

      final rendered = jsonEncode(values);
      for (final forbidden in <String>[
        secretEnvironmentValue,
        secretHeaderValue,
        skillBody,
        agentBody,
        'run.sh bytes',
        'fingerprint',
      ]) {
        expect(rendered, isNot(contains(forbidden)), reason: forbidden);
      }
    });

    test(
      'golden interactive package trees are emitted for every target',
      () async {
        final packages = <PluginTarget, PluginEmittedPackage>{};
        for (final target in PluginTarget.values) {
          events.clear();
          capturedReview = null;
          publication = _RecordingPublication(
            onPublish: () => events.add('publish'),
          );
          await runWorkflow(buildWorkflow(target: target), target);
          packages[target] = publication.requests.single.package;
        }

        final generic = packages[PluginTarget.portable]!;
        expect(generic.files.map((file) => file.path).toList(), <String>[
          'mcp.json',
          'plugin.json',
          'skills/alpha/SKILL.md',
          'skills/alpha/assets/pixel.png',
          'skills/alpha/references/notes.txt',
          'skills/alpha/scripts/run.sh',
        ]);
        expect(
          utf8.decode(generic.fileBytes('plugin.json')),
          contains('"name": "demo-plugin"'),
        );
        expect(
          utf8.decode(generic.fileBytes('mcp.json')),
          contains('backend-server'),
        );
        expect(generic.fileBytes('skills/alpha/assets/pixel.png'), <int>[
          6,
          7,
          8,
        ]);

        for (final target in const <PluginTarget>[
          PluginTarget.claude,
          PluginTarget.antigravity,
        ]) {
          final package = packages[target]!;
          final agentPath = target == PluginTarget.claude
              ? 'agents/reviewer.md'
              : 'agents/reviewer.md';
          final agent = utf8.decode(package.fileBytes(agentPath));
          expect(agent, contains('description: "Reviewer agent description"'));
          expect(agent, endsWith(agentBody));
          if (target == PluginTarget.claude) {
            expect(agent, contains('tools: "Read, Grep"'));
            expect(
              package.files.map((file) => file.path),
              contains('.claude-plugin/plugin.json'),
            );
          } else {
            expect(agent, contains('tools:\n  - "Read"\n  - "Grep"'));
            expect(
              package.files.map((file) => file.path),
              contains('plugin.json'),
            );
          }
        }
      },
    );

    test('cleanup failure is success plus a warning naming retained published drafts only', () async {
      final output = await runWorkflow(
        buildWorkflow(
          target: PluginTarget.claude,
          draftCleanupRunner: (options, draftIds) async {
            events.add('cleanup:${draftIds.join(',')}');
            return const PluginDraftCleanupReport(
              cleanedDraftIds: <String>['draft-alpha'],
              failures: <PluginDraftCleanupFailure>[
                PluginDraftCleanupFailure(
                  draftId: 'draft-reviewer',
                  reason: 'remove failed',
                ),
              ],
            );
          },
        ),
        PluginTarget.claude,
      );

      expect(output, contains('Published plugin package'));
      expect(output, contains('Warning'));
      expect(output, contains('draft-reviewer'));
      expect(output, contains('remove failed'));
    });

    test('an operational cleanup exception is success plus warnings for retained drafts', () async {
      final output = await runWorkflow(
        buildWorkflow(
          target: PluginTarget.claude,
          draftCleanupRunner: (options, draftIds) async {
            throw StateError('cleanup exploded');
          },
        ),
        PluginTarget.claude,
      );

      expect(output, contains('Published plugin package'));
      expect(output, contains('Warning'));
      expect(output, contains('draft-alpha'));
      expect(output, contains('draft-reviewer'));
      expect(output, contains('cleanup exploded'));
    });
  });

  group('validation before review', () {
    test('invalid static validation prints diagnostics, exits nonzero, and never reviews or publishes', () async {
      Future<String> invoke() => runWorkflow(
        buildWorkflow(
          target: PluginTarget.claude,
          validatePackage: (package) {
            events.add('validate');
            return PluginPackageReport(
              root: '/memory/package',
              target: package.target,
              diagnostics: <ValidationDiagnostic>[
                ValidationDiagnostic(
                  code: 'PLUGIN_TEST_INVALID',
                  category: DiagnosticCategory.product,
                  severity: DiagnosticSeverity.error,
                  field: 'plugin.json',
                  message: 'intentional test failure',
                ),
              ],
              manifestName: 'demo-plugin',
              skills: const <PluginPackageSkill>[],
              mcpState: PluginPackageMcpState.nonEmpty,
              mcpServerNames: const <String>['backend', 'remote'],
              notAssessed: const <PluginNotAssessedEntry>[],
            );
          },
        ),
        PluginTarget.claude,
      );

      await expectLater(
        invoke(),
        throwsA(
          isA<MambaException>()
              .having((error) => error.exitCode, 'exitCode', 2)
              .having(
                (error) => error.message,
                'message',
                contains('PLUGIN_TEST_INVALID'),
              )
              .having(
                (error) => error.message,
                'message',
                contains('intentional test failure'),
              ),
        ),
      );
      expect(
        events.indexOf('validate'),
        greaterThan(events.indexOf('metadata')),
      );
      expect(events, isNot(contains('review')));
      expect(events, isNot(contains('publish')));
      expect(publication.calls, 0);
      expect(
        fs.typeSync('/workspace/demo-plugin', followLinks: false).toString(),
        contains('notFound'),
      );
    });
  });

  group('decline and controlled cancellation', () {
    test('declining publication exits 7, publishes nothing, performs no cleanup, and retains drafts', () async {
      publishDecision = false;

      await expectLater(
        runWorkflow(
          buildWorkflow(target: PluginTarget.claude),
          PluginTarget.claude,
        ),
        throwsA(
          isA<MambaException>()
              .having((error) => error.exitCode, 'exitCode', 7)
              .having(
                (error) => error.message,
                'message',
                contains('Publication declined'),
              )
              .having(
                (error) => error.message,
                'message',
                contains('draft-alpha'),
              ),
        ),
      );
      expect(publication.calls, 0);
      expect(cleanedDrafts, isEmpty);
      expect(
        fs.typeSync('/workspace/demo-plugin', followLinks: false).toString(),
        contains('notFound'),
      );
      expect(
        fs
            .typeSync('/state/draft-alpha/body.md', followLinks: false)
            .toString(),
        contains('file'),
      );
      expect(
        fs
            .typeSync('/state/draft-reviewer/body.md', followLinks: false)
            .toString(),
        contains('file'),
      );
    });

    test('setup cancellation exits 7 before bodies, resources, or destination writes', () async {
      await expectLater(
        runWorkflow(
          buildWorkflow(
            target: PluginTarget.claude,
            setupRunner: (_) async => FormSessionResult.cancelled(),
          ),
          PluginTarget.claude,
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exitCode',
            7,
          ),
        ),
      );
      expect(events, isEmpty);
      expect(publication.calls, 0);
      expect(
        fs.typeSync('/workspace/demo-plugin', followLinks: false).toString(),
        contains('notFound'),
      );
    });

    test('resource-form cancellation exits 7 after retaining the already edited draft', () async {
      await expectLater(
        runWorkflow(
          buildWorkflow(
            target: PluginTarget.claude,
            resourceRunner: (setup, resource, handoffs) async {
              events.add('resource:${resource.type.name}:${resource.name}');
              return FormSessionResult.cancelled();
            },
          ),
          PluginTarget.claude,
        ),
        throwsA(
          isA<MambaException>()
              .having((error) => error.exitCode, 'exitCode', 7)
              .having(
                (error) => error.message,
                'message',
                contains('draft-alpha'),
              ),
        ),
      );
      expect(events, <String>[
        'setup',
        'body:skill:alpha',
        'resource:skill:alpha',
      ]);
      expect(publication.calls, 0);
      expect(
        fs
            .typeSync('/state/draft-alpha/body.md', followLinks: false)
            .toString(),
        contains('file'),
      );
      expect(
        fs.typeSync('/workspace/demo-plugin', followLinks: false).toString(),
        contains('notFound'),
      );
    });

    test(
      'metadata cancellation exits 7 before emission, review, or publication',
      () async {
        await expectLater(
          runWorkflow(
            buildWorkflow(
              target: PluginTarget.claude,
              metadataRunner: (seed) async {
                events.add('metadata');
                return FormSessionResult.cancelled();
              },
            ),
            PluginTarget.claude,
          ),
          throwsA(
            isA<MambaException>()
                .having((error) => error.exitCode, 'exitCode', 7)
                .having(
                  (error) => error.message,
                  'message',
                  contains('draft-alpha'),
                ),
          ),
        );
        expect(events, isNot(contains('validate')));
        expect(events, isNot(contains('review')));
        expect(publication.calls, 0);
        expect(
          fs.typeSync('/workspace/demo-plugin', followLinks: false).toString(),
          contains('notFound'),
        );
      },
    );

    test('review cancellation exits 7 before publication', () async {
      await expectLater(
        runWorkflow(
          buildWorkflow(
            target: PluginTarget.claude,
            reviewRunner: (review) async {
              events.add('review');
              return FormSessionResult.cancelled();
            },
          ),
          PluginTarget.claude,
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exitCode',
            7,
          ),
        ),
      );
      expect(events, contains('validate'));
      expect(events, contains('review'));
      expect(publication.calls, 0);
      expect(
        fs.typeSync('/workspace/demo-plugin', followLinks: false).toString(),
        contains('notFound'),
      );
    });
  });

  group('publication boundary integration', () {
    test('the workflow invokes the publication boundary exactly once and does not retry occupancy', () async {
      publication.behavior = _PublicationBehavior.occupied;

      await expectLater(
        runWorkflow(
          buildWorkflow(target: PluginTarget.claude),
          PluginTarget.claude,
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exitCode',
            4,
          ),
        ),
      );
      expect(publication.calls, 1);
      expect(events.where((event) => event == 'publish'), hasLength(1));
    });

    test('an uncertain placement is recovery-required and published drafts are not cleaned', () async {
      publication.behavior = _PublicationBehavior.uncertain;

      await expectLater(
        runWorkflow(
          buildWorkflow(target: PluginTarget.claude),
          PluginTarget.claude,
        ),
        throwsA(
          isA<MambaException>()
              .having((error) => error.exitCode, 'exitCode', 1)
              .having(
                (error) => error.message,
                'message',
                contains('uncertain'),
              )
              .having(
                (error) => error.message,
                'message',
                contains('recovery'),
              ),
        ),
      );
      expect(publication.calls, 1);
      expect(cleanedDrafts, isEmpty);
      expect(
        fs
            .typeSync('/state/draft-alpha/body.md', followLinks: false)
            .toString(),
        contains('file'),
      );
    });

    test('a real verified no-replace publication writes the golden package at the destination', () async {
      final move = MemoryNoReplaceMove(fs);
      publication = _RecordingPublication(
        onPublish: () => events.add('publish'),
        delegate: PluginPublicationService(
          fileSystem: fs,
          io: LifecycleIO(fs: fs),
          move: move,
        ),
      );

      await runWorkflow(
        buildWorkflow(target: PluginTarget.claude),
        PluginTarget.claude,
      );

      expect(move.calls, 1);
      expect(publication.calls, 1);
      final expected = publication.requests.single.package;
      for (final file in expected.files) {
        final path = '/workspace/demo-plugin/${file.path}';
        expect(fs.file(path).readAsBytesSync(), file.bytes, reason: file.path);
      }
      expect(
        fs
            .typeSync(
              '/workspace/demo-plugin/agents/reviewer.md',
              followLinks: false,
            )
            .toString(),
        contains('file'),
      );
    });
  });
}

enum _PublicationBehavior { publish, occupied, uncertain }

final class _RecordingPublication implements PluginPublicationService {
  _RecordingPublication({this.delegate, this.onPublish});

  final PluginPublicationService? delegate;
  final void Function()? onPublish;
  _PublicationBehavior behavior = _PublicationBehavior.publish;
  int calls = 0;
  final List<PluginPublicationRequest> requests = <PluginPublicationRequest>[];

  @override
  Future<PluginPublicationResult> publish(
    PluginPublicationRequest request,
  ) async {
    calls++;
    onPublish?.call();
    requests.add(request);
    if (behavior == _PublicationBehavior.occupied) {
      throw MambaException(
        'The publication destination is occupied: ${request.destination}',
        exitCode: 4,
      );
    }
    if (behavior == _PublicationBehavior.uncertain) {
      return PluginPublicationResult.uncertain(
        detail: 'the placement could not be verified',
        stagedPath: '/workspace/.demo-plugin.stage',
      );
    }
    return await delegate?.publish(request) ??
        PluginPublicationResult.published();
  }
}

extension on PluginEmittedPackage {
  List<int> fileBytes(String path) =>
      files.singleWhere((file) => file.path == path).bytes;
}
