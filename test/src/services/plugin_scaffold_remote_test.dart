import 'dart:convert';

import 'package:agent_resource/src/diagnostics/app_diagnostics.dart';
import 'package:agent_resource/src/lifecycle/lifecycle_context.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/services/remote_import_acquisition_service.dart';
import 'package:agent_resource/src/plugin/remote_provider_http.dart';
import 'package:agent_resource/src/plugin/remote_snapshot_document.dart';
import 'package:agent_resource/src/plugin/remote_snapshot_store.dart';
import 'package:agent_resource/src/services/acquisition_service.dart';
import 'package:agent_resource/src/services/plugin_scaffold_service.dart';
import 'package:file/file.dart' show File;
import 'package:file/memory.dart';
import 'package:logsmith/logsmith.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  const commitA = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const commitB = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
  const digestHex =
      'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd';
  const otherDigestHex =
      'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';

  late MemoryFileSystem fs;
  late List<String?> answers;
  late List<bool> confirmAnswers;
  late List<String> questions;
  late List<String> confirmations;
  late _FakeProviderHttp http;
  late _FakeAcquisition acquisition;
  late RemoteSnapshotStore snapshots;
  late PluginScaffoldService service;
  late List<Record> records;
  late AppDiagnostics log;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/sandbox/project').createSync(recursive: true);
    fs.currentDirectory = '/sandbox/project';
    answers = <String?>[];
    confirmAnswers = <bool>[];
    questions = <String>[];
    confirmations = <String>[];
    records = <Record>[];
    log = AppDiagnostics.capturing(records.add, verbosity: 1);
    http = _FakeProviderHttp();
    acquisition = _FakeAcquisition();
    snapshots = RemoteSnapshotStore(
      fileSystem: fs,
      privacy: (_) {},
      verifier: (_) {},
    );
    service = PluginScaffoldService(
      fileSystem: fs,
      terminal: () => true,
      ask: (label) async {
        questions.add(label);
        return answers.isEmpty ? null : answers.removeAt(0);
      },
      confirm: (label) async {
        confirmations.add(label);
        return confirmAnswers.isEmpty ? false : confirmAnswers.removeAt(0);
      },
      remoteImports: RemoteImportAcquisitionService(
        fileSystem: fs,
        http: http,
        acquisition: acquisition,
        snapshots: snapshots,
        environment: const <String, String>{'GH_TOKEN': 'tok'},
        log: log,
      ),
      remoteSnapshots: snapshots,
      remoteHttp: http,
      environment: const <String, String>{'GH_TOKEN': 'tok'},
      log: log,
    );
  });

  PluginScaffoldRequest request() => const PluginScaffoldRequest(
    target: PluginTarget.portable,
    name: 'demo-plugin',
    parent: '/sandbox/project',
  );

  /// Stages one repository-shaped payload tree for the fake acquisition.
  AcquisitionWorkspace repositoryWorkspace({
    required String root,
    required String resolvedCommit,
    Map<String, String> files = const <String, String>{
      'reviewer/SKILL.md':
          '---\nname: reviewer\ndescription: The reviewer skill.\n---\n',
      'reviewer/references/api.md': '# API\n',
    },
  }) {
    for (final entry in files.entries) {
      final path = '$root/${entry.key}';
      fs.file(path).createSync(recursive: true);
      fs.file(path).writeAsStringSync(entry.value);
    }
    return AcquisitionWorkspace(
      selectedRoot: root,
      selectedFile: null,
      provenance: AcquisitionProvenance(
        kind: AcquisitionLocatorKind.git,
        requestedLocator: 'https://github.com/octo/kit.git',
        resolvedLocator: 'https://github.com/octo/kit.git',
        subpath: null,
        temporary: true,
        directFile: false,
        durableLocalDirectory: false,
        requestedRef: 'refs/heads/main',
        resolvedCommit: resolvedCommit,
        downloadBytes: 42,
      ),
    );
  }

  void githubRepository({String commit = commitA}) {
    http.onPath(
      '/repos/octo/kit',
      (_, _) => _json(<String, Object?>{
        'id': 7,
        'full_name': 'octo/kit',
        'default_branch': 'main',
        'clone_url': 'https://github.com/octo/kit.git',
      }),
    );
    http.onPath(
      '/repos/octo/kit/branches/main',
      (_, _) => _json(<String, Object?>{
        'commit': <String, Object?>{'sha': commit},
      }),
    );
    http.onPath(
      '/repos/octo/kit/commits/$commitA',
      (_, _) => _json(<String, Object?>{'sha': commitA}),
    );
  }

  /// Registers the GitHub release route for tag `v1.0.0` with one asset
  /// named `kit.zip`; [providerDigest] adds documented digest evidence.
  void githubRelease({String? providerDigest}) {
    http.onPath(
      '/repos/octo/kit/releases/tags/v1.0.0',
      (_, _) => _json(<String, Object?>{
        'tag_name': 'v1.0.0',
        'assets': <Object?>[
          <String, Object?>{
            'id': 3,
            'name': 'kit.zip',
            'size': 128,
            'browser_download_url':
                'https://github.com/octo/kit/releases/download/v1.0.0/kit.zip',
            'digest': ?providerDigest,
          },
        ],
      }),
    );
  }

  /// Stages one archive-shaped payload tree for the fake acquisition; the
  /// reported download digest is [downloadDigest] (`sha256:`-prefixed or
  /// bare hex).
  AcquisitionWorkspace artifactWorkspace({
    required String root,
    required String downloadDigest,
    Map<String, String> files = const <String, String>{
      'reviewer/SKILL.md':
          '---\nname: reviewer\ndescription: The reviewer skill.\n---\n',
      'reviewer/references/api.md': '# API\n',
    },
  }) {
    for (final entry in files.entries) {
      final path = '$root/${entry.key}';
      fs.file(path).createSync(recursive: true);
      fs.file(path).writeAsStringSync(entry.value);
    }
    return AcquisitionWorkspace(
      selectedRoot: root,
      selectedFile: null,
      provenance: AcquisitionProvenance(
        kind: AcquisitionLocatorKind.archive,
        requestedLocator:
            'https://github.com/octo/kit/releases/download/v1.0.0/kit.zip',
        resolvedLocator:
            'https://github.com/octo/kit/releases/download/v1.0.0/kit.zip',
        subpath: null,
        temporary: true,
        directFile: false,
        durableLocalDirectory: false,
        downloadDigest: downloadDigest,
        downloadBytes: 128,
      ),
    );
  }

  /// The scripted remote-artifact answers through payload selection.
  void scriptArtifact({required String digestAnswer}) {
    answers.addAll(<String?>[
      'imports',
      'artifact',
      'github-com',
      'octo/kit',
      'v1.0.0',
      'kit.zip',
      digestAnswer,
      'skill:src1:reviewer',
    ]);
    confirmAnswers.addAll(<bool>[
      true, // add an import source
      false, // no credential variable
      true, // authorize acquisition
      true, // confirm the expected digest
      true, // import Skills
      false, // no MCP file inside the remote source
      false, // no more sources
      false, // no metadata
    ]);
  }

  Map<String, Object?> sourcesOf(PluginScaffoldOutcome outcome) =>
      outcome.data['sources']! as Map<String, Object?>;

  Map<String, Object?> importReportOf(PluginScaffoldOutcome outcome) =>
      sourcesOf(outcome)['imports']! as Map<String, Object?>;

  List<Map<String, Object?>> reportSources(PluginScaffoldOutcome outcome) =>
      <Map<String, Object?>>[
        for (final source in importReportOf(outcome)['sources']! as List)
          source! as Map<String, Object?>,
      ];

  group('remote repository imports', () {
    test(
      'imports a selected Skill from an authorized repository snapshot',
      () async {
        githubRepository();
        acquisition.next = repositoryWorkspace(
          root: '/tmp/acq-repo',
          resolvedCommit: commitA,
        );
        answers.addAll(<String?>[
          'imports',
          'repository',
          'github-com',
          'octo/kit',
          'branch',
          'main',
          'skill:src1:reviewer',
        ]);
        confirmAnswers.addAll(<bool>[
          true, // add an import source
          false, // no credential variable
          true, // authorize acquisition
          true, // import Skills from the source
          false, // no MCP file inside the remote source
          false, // no more sources
          false, // no optional metadata
        ]);

        final outcome = await service.scaffold(request());

        expect(outcome.outcome, 'planned');
        final paths = outcome.plan.files.map((file) => file.path).toList();
        expect(
          paths,
          containsAll(<String>[
            'plugin.json',
            'skills/reviewer/SKILL.md',
            'skills/reviewer/references/api.md',
          ]),
        );
        // The acquisition pinned the requested ref and fetched the commit.
        final request0 = acquisition.requests.single;
        expect(request0.ref, 'refs/heads/main');
        expect(request0.locator, 'https://github.com/octo/kit.git');
        // The snapshot was published into the private store.
        final snapshotRoot =
            '/sandbox/project/.agent-resource/plugin-remote-snapshots';
        expect(
          fs.directory(snapshotRoot).listSync(),
          hasLength(1),
          reason: 'exactly one reviewed snapshot is retained',
        );
        // The plan binds the exact remote snapshot evidence.
        final source = reportSources(outcome).single;
        expect(source['form'], 'remoteRepository');
        final remote = source['remote']! as Map<String, Object?>;
        final document = remote['document']! as Map<String, Object?>;
        final evidence = document['source']! as Map<String, Object?>;
        expect(evidence['provider'], 'github');
        expect(evidence['deployment'], 'GitHub.com');
        expect(evidence['resolvedCommit'], commitA);
        expect(
          (evidence['selector']! as Map<String, Object?>)['kind'],
          'branch',
        );
        expect(document['snapshotId'], startsWith('prs_'));
        // The resolved commit is shown in the rendered review lines.
        expect((outcome.data['review']! as List).join('\n'), contains(commitA));
        final events = records.map((record) => record.attrs['event']);
        expect(
          events,
          containsAllInOrder(<String>[
            'plugin.remote.review.started',
            'plugin.remote.review.completed',
            'plugin.snapshot.persisted',
            'plugin.snapshot.reused',
          ]),
        );
        expect(records.toString(), isNot(contains('tok')));
        expect(records.toString(), isNot(contains('The reviewer skill')));
      },
    );

    test('the default-branch selector pins the resolved commit', () async {
      githubRepository();
      acquisition.next = repositoryWorkspace(
        root: '/tmp/acq-default',
        resolvedCommit: commitA,
      );
      answers.addAll(<String?>[
        'imports',
        'repository',
        'github-com',
        'octo/kit',
        'default',
        'skill:src1:reviewer',
      ]);
      confirmAnswers.addAll(<bool>[
        true, // add an import source
        false, // no credential variable
        true, // authorize acquisition
        true, // import Skills
        false, // no MCP file
        false, // no more sources
        false, // no metadata
      ]);

      final outcome = await service.scaffold(request());

      final request0 = acquisition.requests.single;
      expect(request0.ref, 'refs/heads/main');
      final source = reportSources(outcome).single;
      final evidence =
          ((source['remote']! as Map<String, Object?>)['document']
                  as Map<String, Object?>)['source']!
              as Map<String, Object?>;
      expect(
        (evidence['selector']! as Map<String, Object?>)['kind'],
        'default-branch',
      );
      expect(evidence['resolvedCommit'], commitA);
    });

    test(
      'a named credential variable reaches the acquisition request',
      () async {
        githubRepository();
        acquisition.next = repositoryWorkspace(
          root: '/tmp/acq-auth',
          resolvedCommit: commitA,
        );
        answers.addAll(<String?>[
          'imports',
          'repository',
          'github-com',
          'octo/kit',
          'commit',
          commitA,
          'GH_TOKEN',
          'skill:src1:reviewer',
        ]);
        confirmAnswers.addAll(<bool>[
          true, // add an import source
          true, // use a credential variable
          true, // authorize acquisition
          true, // import Skills
          false, // no MCP file
          false, // no more sources
          false, // no metadata
        ]);

        final outcome = await service.scaffold(request());

        expect(acquisition.requests.single.bearerToken, 'tok');
        expect(outcome.outcome, 'planned');
      },
    );
  });

  group('remote artifact imports', () {
    test(
      'imports a tree payload whose digest the operator supplied and confirmed',
      () async {
        githubRelease();
        acquisition.next = artifactWorkspace(
          root: '/tmp/acq-artifact',
          downloadDigest: 'sha256:$digestHex',
        );
        scriptArtifact(digestAnswer: digestHex);

        final outcome = await service.scaffold(request());

        expect(outcome.outcome, 'planned');
        final paths = outcome.plan.files.map((file) => file.path).toList();
        expect(paths, contains('skills/reviewer/SKILL.md'));
        // The payload download went to the resolved release URL as an
        // archive, after authorization and digest confirmation.
        final request0 = acquisition.requests.single;
        expect(
          request0.locator,
          'https://github.com/octo/kit/releases/download/v1.0.0/kit.zip',
        );
        expect(request0.archive, isTrue);
        // The plan binds the artifact evidence including the expected
        // digest that was supplied and confirmed before download.
        final source = reportSources(outcome).single;
        expect(source['form'], 'remoteArtifact');
        final evidence =
            ((source['remote']! as Map<String, Object?>)['document']
                    as Map<String, Object?>)['source']!
                as Map<String, Object?>;
        expect(evidence['resolvedCommit'], isNull);
        final artifact = evidence['artifact']! as Map<String, Object?>;
        expect(artifact['expectedSha256'], digestHex);
        expect(artifact['form'], 'github-release-asset');
        expect(
          (outcome.data['review']! as List).join('\n'),
          contains(digestHex),
        );
      },
    );

    test('accepts provider-documented digest evidence when the operator leaves '
        'the digest blank', () async {
      githubRelease(providerDigest: 'sha256:$digestHex');
      acquisition.next = artifactWorkspace(
        root: '/tmp/acq-artifact-evidence',
        downloadDigest: digestHex,
      );
      scriptArtifact(digestAnswer: '');

      final outcome = await service.scaffold(request());

      expect(outcome.outcome, 'planned');
      final source = reportSources(outcome).single;
      final evidence =
          ((source['remote']! as Map<String, Object?>)['document']
                  as Map<String, Object?>)['source']!
              as Map<String, Object?>;
      final artifact = evidence['artifact']! as Map<String, Object?>;
      expect(artifact['expectedSha256'], digestHex);
      expect(artifact['providerDigest'], 'sha256:$digestHex');
    });

    test('refuses when the downloaded payload does not match the expected '
        'SHA-256', () async {
      githubRelease();
      acquisition.next = artifactWorkspace(
        root: '/tmp/acq-artifact-mismatch',
        downloadDigest: 'sha256:$otherDigestHex',
      );
      scriptArtifact(digestAnswer: digestHex);

      await expectLater(
        service.scaffold(request()),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('expected SHA-256'),
          ),
        ),
      );
      expect(acquisition.requests, hasLength(1));
      expect(
        records
            .singleWhere(
              (record) => record.attrs['event'] == 'remote.digest.refused',
            )
            .attrs['outcome'],
        'digest_mismatch',
      );
      expect(records.toString(), isNot(contains('tampered-bytes')));
    });

    test(
      'refuses an artifact that has no expected digest evidence at all',
      () async {
        githubRelease();
        scriptArtifact(digestAnswer: '');

        await expectLater(
          service.scaffold(request()),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('expected SHA-256'),
            ),
          ),
        );
        // The refusal happens while establishing the digest — before any
        // payload download.
        expect(acquisition.requests, isEmpty);
      },
    );

    test(
      'declining the digest confirmation stops before the payload download',
      () async {
        githubRelease(providerDigest: 'sha256:$digestHex');
        answers.addAll(<String?>[
          'imports',
          'artifact',
          'github-com',
          'octo/kit',
          'v1.0.0',
          'kit.zip',
          '',
        ]);
        confirmAnswers.addAll(<bool>[
          true, // add an import source
          false, // no credential variable
          true, // authorize acquisition
          false, // decline the digest confirmation
        ]);

        await expectLater(
          service.scaffold(request()),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('digest was not confirmed'),
            ),
          ),
        );
        // Provider metadata was consulted to establish the digest, but no
        // payload was downloaded.
        expect(acquisition.requests, isEmpty);
      },
    );

    test(
      'declining acquisition authorization performs no network exchange',
      () async {
        answers.addAll(<String?>[
          'imports',
          'repository',
          'github-com',
          'octo/kit',
          'branch',
          'main',
        ]);
        confirmAnswers.addAll(<bool>[
          true, // add an import source
          false, // no credential variable
          false, // decline acquisition authorization
        ]);

        await expectLater(
          service.scaffold(request()),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('not authorized'),
            ),
          ),
        );
        expect(http.requests, isEmpty);
        expect(acquisition.requests, isEmpty);
      },
    );
  });

  group('remote import refusals and merges', () {
    test('refuses when the ref moved between provider resolution and '
        'acquisition', () async {
      githubRepository();
      acquisition.next = repositoryWorkspace(
        root: '/tmp/acq-moved',
        resolvedCommit: commitB,
      );
      answers.addAll(<String?>[
        'imports',
        'repository',
        'github-com',
        'octo/kit',
        'branch',
        'main',
        'skill:src1:reviewer',
      ]);
      confirmAnswers.addAll(<bool>[
        true,
        false,
        true,
        true,
        false,
        false,
        false,
      ]);

      await expectLater(
        service.scaffold(request()),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('moved between resolution and acquisition'),
          ),
        ),
      );
      // The refusal precedes staging: no snapshot was published.
      expect(
        records
            .singleWhere(
              (record) => record.attrs['event'] == 'remote.ref.changed_refused',
            )
            .attrs['outcome'],
        'changed_ref',
      );
      expect(
        fs
            .directory(
              '/sandbox/project/.agent-resource/plugin-remote-snapshots',
            )
            .existsSync(),
        isFalse,
      );
    });

    test(
      'refuses when staged snapshot bytes changed before inventory',
      () async {
        githubRepository();
        acquisition.next = repositoryWorkspace(
          root: '/tmp/acq-tampered',
          resolvedCommit: commitA,
        );
        answers.addAll(<String?>[
          'imports',
          'repository',
          'github-com',
          'octo/kit',
          'branch',
          'main',
          'skill:src1:reviewer',
        ]);
        confirmAnswers.addAll(<bool>[
          true,
          false,
          true,
          true,
          false,
          false,
          false,
        ]);
        final tampering = _TamperingSnapshotStore(snapshots, fs);
        final tamperedService = PluginScaffoldService(
          fileSystem: fs,
          terminal: () => true,
          ask: (label) async {
            questions.add(label);
            return answers.isEmpty ? null : answers.removeAt(0);
          },
          confirm: (label) async {
            confirmations.add(label);
            return confirmAnswers.isEmpty ? false : confirmAnswers.removeAt(0);
          },
          remoteImports: RemoteImportAcquisitionService(
            fileSystem: fs,
            http: http,
            acquisition: acquisition,
            snapshots: snapshots,
            environment: const <String, String>{'GH_TOKEN': 'tok'},
          ),
          remoteSnapshots: tampering,
          remoteHttp: http,
          environment: const <String, String>{'GH_TOKEN': 'tok'},
        );

        await expectLater(
          tamperedService.scaffold(request()),
          throwsA(isA<MambaException>()),
        );
      },
    );

    test('merges a local and a remote source into one plan without '
        'duplication', () async {
      githubRepository();
      acquisition.next = repositoryWorkspace(
        root: '/tmp/acq-merge',
        resolvedCommit: commitA,
      );
      // A local Skill directory with one Skill named alpha.
      fs
          .directory('/sandbox/project/local-pack/alpha')
          .createSync(recursive: true);
      fs
          .file('/sandbox/project/local-pack/alpha/SKILL.md')
          .writeAsStringSync(
            '---\nname: alpha\ndescription: The alpha skill.\n---\n',
          );
      answers.addAll(<String?>[
        'imports',
        'skill',
        'local-pack',
        'skill:src1:alpha',
        'repository',
        'github-com',
        'octo/kit',
        'branch',
        'main',
        'skill:src2:reviewer',
      ]);
      confirmAnswers.addAll(<bool>[
        true, // add the local source
        true, // import Skills from it
        true, // add the remote source
        false, // no credential variable
        true, // authorize acquisition
        true, // import Skills from the remote source
        false, // no MCP file inside the remote source
        false, // no more sources
        false, // no metadata
      ]);

      final outcome = await service.scaffold(request());

      expect(outcome.outcome, 'planned');
      // The merged tree is exact: one plugin.json plus each selected
      // Skill's preserved files, byte-identical to their sources, with
      // no duplication across the two sources.
      final files = <String, List<int>>{
        for (final file in outcome.plan.package.files) file.path: file.bytes,
      };
      expect(files.keys.toList()..sort(), <String>[
        'plugin.json',
        'skills/alpha/SKILL.md',
        'skills/reviewer/SKILL.md',
        'skills/reviewer/references/api.md',
      ]);
      expect(
        utf8.decode(files['skills/alpha/SKILL.md']!),
        '---\nname: alpha\ndescription: The alpha skill.\n---\n',
      );
      expect(
        utf8.decode(files['skills/reviewer/SKILL.md']!),
        '---\nname: reviewer\ndescription: The reviewer skill.\n---\n',
      );
      expect(
        utf8.decode(files['skills/reviewer/references/api.md']!),
        '# API\n',
      );
      final paths = outcome.plan.files.map((file) => file.path).toList();
      expect(paths, contains('skills/alpha/SKILL.md'));
      expect(paths, contains('skills/reviewer/SKILL.md'));
      final sources = reportSources(outcome);
      expect(sources, hasLength(2));
      expect(sources[0]['form'], 'skillDirectory');
      expect(sources[1]['form'], 'remoteRepository');
      expect(sources[1]['remote'], isNotNull);
    });

    test(
      'refuses duplicate component names across local and remote sources',
      () async {
        githubRepository();
        acquisition.next = repositoryWorkspace(
          root: '/tmp/acq-duplicate',
          resolvedCommit: commitA,
        );
        // A local Skill directory whose package name collides with the
        // remote reviewer's.
        fs
            .directory('/sandbox/project/local-pack/reviewer')
            .createSync(recursive: true);
        fs
            .file('/sandbox/project/local-pack/reviewer/SKILL.md')
            .writeAsStringSync(
              '---\nname: reviewer\ndescription: A local reviewer.\n---\n',
            );
        answers.addAll(<String?>[
          'imports',
          'skill',
          'local-pack',
          'skill:src1:reviewer',
          'repository',
          'github-com',
          'octo/kit',
          'branch',
          'main',
          'skill:src2:reviewer',
        ]);
        confirmAnswers.addAll(<bool>[
          true,
          true,
          true,
          false,
          true,
          true,
          false,
          false,
          false,
        ]);

        await expectLater(
          service.scaffold(request()),
          throwsA(isA<MambaException>()),
        );
      },
    );

    test('refuses an unsafe MCP path inside a remote source', () async {
      githubRepository();
      acquisition.next = repositoryWorkspace(
        root: '/tmp/acq-unsafe-mcp',
        resolvedCommit: commitA,
      );
      answers.addAll(<String?>[
        'imports',
        'repository',
        'github-com',
        'octo/kit',
        'branch',
        'main',
        'skill:src1:reviewer',
        '../escape',
      ]);
      confirmAnswers.addAll(<bool>[
        true, // add an import source
        false, // no credential variable
        true, // authorize acquisition
        true, // import Skills
        true, // yes, import an MCP file from the remote source
      ]);

      await expectLater(
        service.scaffold(request()),
        throwsA(
          isA<MambaException>()
              .having((error) => error.exitCode, 'exit code', 2)
              .having(
                (error) => error.message,
                'message',
                contains('not a safe path inside the remote source'),
              ),
        ),
      );
    });

    test('rejects an unknown provider profile before any network', () async {
      answers.addAll(<String?>['imports', 'repository', 'self-hosted-git']);
      confirmAnswers.addAll(<bool>[true]);

      await expectLater(
        service.scaffold(request()),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('Unknown remote provider profile'),
          ),
        ),
      );
      expect(http.requests, isEmpty);
    });

    test('rejects an unknown repository selector kind', () async {
      answers.addAll(<String?>[
        'imports',
        'repository',
        'github-com',
        'octo/kit',
        'floating',
      ]);
      confirmAnswers.addAll(<bool>[true]);

      await expectLater(
        service.scaffold(request()),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('Unknown repository selector'),
          ),
        ),
      );
      expect(http.requests, isEmpty);
    });
  });
}

RemoteProviderHttpResponse _json(Object? body) => RemoteProviderHttpResponse(
  statusCode: 200,
  headers: const <String, String>{},
  body: utf8.encode(jsonEncode(body)),
);

/// A deterministic provider metadata double.
final class _FakeProviderHttp implements RemoteProviderHttpClient {
  final List<({Uri uri, Map<String, String> headers})> requests =
      <({Uri uri, Map<String, String> headers})>[];
  final List<
    ({
      String path,
      RemoteProviderHttpResponse Function(Uri, Map<String, String>) handler,
    })
  >
  routes =
      <
        ({
          String path,
          RemoteProviderHttpResponse Function(Uri, Map<String, String>) handler,
        })
      >[];

  void onPath(
    String path,
    RemoteProviderHttpResponse Function(Uri, Map<String, String>) handler,
  ) {
    routes.add((path: path, handler: handler));
  }

  @override
  Future<RemoteProviderHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration timeout,
  }) async {
    requests.add((uri: uri, headers: Map<String, String>.of(headers)));
    for (final entry in routes) {
      if (uri.path == entry.path) return entry.handler(uri, headers);
    }
    return RemoteProviderHttpResponse(
      statusCode: 404,
      headers: const <String, String>{},
      body: const <int>[],
    );
  }
}

/// A deterministic acquisition double returning pre-staged workspaces.
final class _FakeAcquisition implements AcquisitionService {
  final List<AcquisitionRequest> requests = <AcquisitionRequest>[];
  AcquisitionWorkspace? next;

  @override
  Future<AcquisitionWorkspace> acquire(AcquisitionRequest request) async {
    requests.add(request);
    final workspace = next;
    if (workspace == null) {
      throw MambaException('The fake acquisition has no staged workspace.');
    }
    return workspace;
  }
}

/// A snapshot store that corrupts one staged payload byte between publish
/// and read, exercising the fail-closed digest verification of the
/// scaffold's snapshot read-back.
final class _TamperingSnapshotStore implements RemoteSnapshotStore {
  _TamperingSnapshotStore(this.inner, this.fs);

  final RemoteSnapshotStore inner;
  final MemoryFileSystem fs;

  @override
  String snapshotsDirectory(LifecycleContext context) =>
      inner.snapshotsDirectory(context);

  @override
  Future<RemoteSnapshotPublication> publish(
    LifecycleContext context, {
    required Map<String, Object?> source,
    required RemoteStagedContent content,
    String? payloadDirectory,
    String? payloadFilePath,
    String? payloadFileName,
    DateTime? now,
  }) => inner.publish(
    context,
    source: source,
    content: content,
    payloadDirectory: payloadDirectory,
    payloadFilePath: payloadFilePath,
    payloadFileName: payloadFileName,
    now: now,
  );

  @override
  Future<RemoteSnapshotRead> read(
    LifecycleContext context,
    String snapshotId, {
    DateTime? now,
    bool verifyDigests = true,
  }) async {
    final payload = fs.path.join(
      inner.snapshotsDirectory(context),
      snapshotId,
      'payload',
    );
    final staged = fs
        .directory(payload)
        .listSync(recursive: true)
        .whereType<File>()
        .first;
    fs.file(staged.path).writeAsBytesSync(<int>[
      ...fs.file(staged.path).readAsBytesSync(),
      0,
    ]);
    return inner.read(
      context,
      snapshotId,
      now: now,
      verifyDigests: verifyDigests,
    );
  }

  @override
  Future<List<String>> list(LifecycleContext context) => inner.list(context);

  @override
  Future<void> remove(LifecycleContext context, String snapshotId) =>
      inner.remove(context, snapshotId);

  @override
  Future<RemoteSnapshotCleanupReport> cleanupExpired(
    LifecycleContext context, {
    DateTime? now,
  }) => inner.cleanupExpired(context, now: now);
}
