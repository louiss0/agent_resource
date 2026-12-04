import 'dart:convert';
import 'dart:io' show FileSystemException;

import 'package:agent_resource/src/lifecycle/management_documents.dart';
import 'package:agent_resource/src/plugin/plugin_publication_service.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/plugin/remote_import_acquisition_service.dart';
import 'package:agent_resource/src/plugin/remote_provider_http.dart';
import 'package:agent_resource/src/plugin/remote_snapshot_store.dart';
import 'package:agent_resource/src/services/acquisition_service.dart';
import 'package:agent_resource/src/services/plugin_scaffold_service.dart';
import 'package:file/file.dart' show File, FileSystemEntityType;
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

import '../../support/memory_no_replace_move.dart';

void main() {
  const commitA = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

  late MemoryFileSystem fs;
  late List<String?> answers;
  late List<bool> confirmAnswers;
  late List<String> questions;
  late List<String> confirmations;
  late _FakeProviderHttp http;
  late _FakeAcquisition acquisition;
  late RemoteSnapshotStore snapshots;
  late MemoryNoReplaceMove move;
  late PluginScaffoldService service;
  late DateTime now;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/sandbox/project').createSync(recursive: true);
    fs.currentDirectory = '/sandbox/project';
    answers = <String?>[];
    confirmAnswers = <bool>[];
    questions = <String>[];
    confirmations = <String>[];
    http = _FakeProviderHttp();
    acquisition = _FakeAcquisition();
    now = DateTime.utc(2026, 1, 1);
    snapshots = RemoteSnapshotStore(
      fileSystem: fs,
      privacy: (_) {},
      verifier: (_) {},
      clock: () => now,
    );
    move = MemoryNoReplaceMove(fs);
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
      publication: PluginPublicationService(
        fileSystem: fs,
        io: LifecycleIO(fs: fs),
        move: move,
      ),
      remoteImports: RemoteImportAcquisitionService(
        fileSystem: fs,
        http: http,
        acquisition: acquisition,
        snapshots: snapshots,
        environment: const <String, String>{'GH_TOKEN': 'tok'},
      ),
      remoteSnapshots: snapshots,
      remoteHttp: http,
      environment: const <String, String>{'GH_TOKEN': 'tok'},
    );
  });

  PluginScaffoldRequest request({
    bool apply = false,
    String? planId,
    bool yes = false,
  }) => PluginScaffoldRequest(
    target: PluginTarget.portable,
    name: 'demo-plugin',
    parent: '/sandbox/project',
    apply: apply,
    planId: planId,
    yes: yes,
  );

  /// Scripts the minimal fresh session: the component decision plus the
  /// three declined opt-in gates, then the publication offer.
  void scriptMinimalSession({bool publish = false}) {
    answers.add('fresh');
    confirmAnswers.addAll(<bool>[false, false, false, publish]);
  }

  /// Every entry name directly under [directory].
  List<String> children(String directory) => <String>[
    for (final entity in fs.directory(directory).listSync())
      fs.path.basename(entity.path),
  ]..sort();

  /// The receipt documents under the project state root.
  List<File> receipts() {
    final root = fs.directory(
      '/sandbox/project/.agent-resource/authoring-receipts',
    );
    if (fs.typeSync(root.path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return const <File>[];
    }
    return root.listSync().whereType<File>().toList();
  }

  /// Stages one repository-shaped payload for the fake acquisition.
  AcquisitionWorkspace repositoryWorkspace({required String root}) {
    for (final entry in const <String, String>{
      'reviewer/SKILL.md':
          '---\nname: reviewer\ndescription: The reviewer skill.\n---\n',
      'reviewer/references/api.md': '# API\n',
    }.entries) {
      fs.file('$root/${entry.key}').createSync(recursive: true);
      fs.file('$root/${entry.key}').writeAsStringSync(entry.value);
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
        resolvedCommit: commitA,
        downloadBytes: 42,
      ),
    );
  }

  void githubRepository() {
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
        'commit': <String, Object?>{'sha': commitA},
      }),
    );
    http.onPath(
      '/repos/octo/kit/commits/$commitA',
      (_, _) => _json(<String, Object?>{'sha': commitA}),
    );
  }

  /// Runs one remote repository review that ends with publication declined.
  Future<PluginScaffoldOutcome> reviewRemote() async {
    githubRepository();
    acquisition.next = repositoryWorkspace(root: '/tmp/acq-repo');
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
      true, // import Skills
      false, // no MCP file inside the remote source
      false, // no more sources
      false, // no optional metadata
      false, // decline publication
    ]);
    return service.scaffold(request());
  }

  /// Scripts the apply-time remote admission: the snapshot identity answer
  /// replaces every provider question, and the selection gates repeat.
  void scriptRemoteApply(String snapshotId) {
    answers.addAll(<String?>[
      'imports',
      'repository',
      snapshotId,
      'skill:src1:reviewer',
    ]);
    confirmAnswers.addAll(<bool>[
      true, // add an import source
      true, // import Skills
      false, // no MCP file inside the remote source
      false, // no more sources
      false, // no optional metadata
    ]);
  }

  group('local publication', () {
    test(
      'a confirmed plan publishes the verified package and writes a receipt',
      () async {
        scriptMinimalSession(publish: true);

        final outcome = await service.scaffold(request());

        expect(outcome.outcome, 'published');
        expect(outcome.data['writes'], isTrue);
        expect(
          fs.file('/sandbox/project/demo-plugin/plugin.json').existsSync(),
          isTrue,
        );
        expect(children('/sandbox/project'), <String>[
          '.agent-resource',
          'demo-plugin',
        ]);
        expect(move.calls, 1);
        // The receipt is protected authoring evidence under the state root.
        final written = receipts();
        expect(written, hasLength(1));
        final receipt =
            jsonDecode(written.single.readAsStringSync())!
                as Map<String, Object?>;
        expect(receipt['planId'], outcome.plan.planId);
        expect(receipt['target'], '/sandbox/project/demo-plugin');
        expect(receipt['ownership'], 'authorOnly');
        expect(receipt['operation'], 'pluginScaffold');
        expect(receipt['kind'], 'pluginPackage');
        expect(receipt['profile'], 'portable');
        final publication =
            outcome.data['publication']! as Map<String, Object?>;
        expect(publication['status'], 'published');
        expect(publication['receiptId'], receipt['receiptId']);
        expect(publication['recordingPending'], isFalse);
      },
    );

    test('--apply --plan-id publishes the reviewed plan', () async {
      scriptMinimalSession();
      final planned = await service.scaffold(request());
      expect(planned.outcome, 'planned');
      final planId = planned.plan.planId;

      questions.clear();
      confirmations.clear();
      answers.clear();
      confirmAnswers.clear();
      scriptMinimalSession();
      // --yes skips only the publication confirmation.
      confirmAnswers.removeLast();

      final applied = await service.scaffold(
        request(apply: true, planId: planId, yes: true),
      );

      expect(applied.outcome, 'published');
      expect(
        fs.file('/sandbox/project/demo-plugin/plugin.json').existsSync(),
        isTrue,
      );
      expect(receipts(), hasLength(1));
    });

    test('an occupied destination refuses and leaves the occupant', () async {
      fs.directory('/sandbox/project/demo-plugin').createSync(recursive: true);
      fs
          .file('/sandbox/project/demo-plugin/keep.txt')
          .writeAsStringSync('keep');
      scriptMinimalSession(publish: true);

      await expectLater(
        service.scaffold(request()),
        throwsA(
          isA<MambaException>()
              .having((e) => e.exitCode, 'exit code', 4)
              .having((e) => e.message, 'message', contains('occupied')),
        ),
      );
      expect(
        fs.file('/sandbox/project/demo-plugin/keep.txt').readAsStringSync(),
        'keep',
      );
      // No staging litter and no receipt.
      expect(children('/sandbox/project'), <String>['demo-plugin']);
      expect(receipts(), isEmpty);
      expect(move.calls, 0);
    });

    test('a case-variant sibling refuses publication', () async {
      fs.directory('/sandbox/project/Demo-Plugin').createSync(recursive: true);
      scriptMinimalSession(publish: true);

      await expectLater(
        service.scaffold(request()),
        throwsA(
          isA<MambaException>()
              .having((e) => e.exitCode, 'exit code', 4)
              .having((e) => e.message, 'message', contains('case')),
        ),
      );
      expect(children('/sandbox/project'), <String>['Demo-Plugin']);
    });

    test('an uncertain placement reports recovery-required', () async {
      move.behavior = MemoryMoveBehavior.moveThenThrow;
      scriptMinimalSession(publish: true);

      final outcome = await service.scaffold(request());

      expect(outcome.outcome, 'recovery-required');
      final publication = outcome.data['publication']! as Map<String, Object?>;
      expect(publication['status'], 'uncertain');
      expect(publication['detail'], isNotNull);
      // The placed tree is preserved for reviewed recovery.
      expect(
        fs.file('/sandbox/project/demo-plugin/plugin.json').existsSync(),
        isTrue,
      );
      expect(receipts(), isEmpty);
    });
  });

  group('remote snapshot apply', () {
    test(
      'apply binds the reviewed snapshot offline, publishes and cleans it up',
      () async {
        final reviewed = await reviewRemote();
        final planId = reviewed.plan.planId;
        final snapshotId = reviewed.plan.remote.single.snapshotId;
        final httpCalls = http.requests.length;
        final acquisitionCalls = acquisition.requests.length;

        questions.clear();
        confirmations.clear();
        answers.clear();
        confirmAnswers.clear();
        scriptRemoteApply(snapshotId);

        final applied = await service.scaffold(
          request(apply: true, planId: planId, yes: true),
        );

        expect(applied.outcome, 'published');
        // Offline: no provider traffic and no new acquisition at apply.
        expect(http.requests, hasLength(httpCalls));
        expect(acquisition.requests, hasLength(acquisitionCalls));
        expect(
          fs
              .file('/sandbox/project/demo-plugin/skills/reviewer/SKILL.md')
              .existsSync(),
          isTrue,
        );
        // The consumed snapshot was cleaned up after verified placement.
        final snapshotRoot = fs.directory(
          '/sandbox/project/.agent-resource/plugin-remote-snapshots',
        );
        expect(
          snapshotRoot.existsSync()
              ? snapshotRoot
                    .listSync()
                    .where((e) => fs.path.basename(e.path).startsWith('prs_'))
                    .length
              : 0,
          0,
        );
        final publication =
            applied.data['publication']! as Map<String, Object?>;
        expect(publication['status'], 'published');
        final cleanup = publication['snapshotCleanup']! as List;
        expect(cleanup, hasLength(1));
        expect((cleanup.single! as Map<String, Object?>)['removed'], isTrue);
        // The identity question listed the eligible snapshot.
        expect(
          questions.any(
            (label) =>
                label.contains('snapshot identity') &&
                label.contains(snapshotId),
          ),
          isTrue,
        );
      },
    );

    test('apply refuses a missing snapshot', () async {
      final reviewed = await reviewRemote();
      final planId = reviewed.plan.planId;
      final snapshotId = reviewed.plan.remote.single.snapshotId;
      fs
          .directory(
            '/sandbox/project/.agent-resource/plugin-remote-snapshots/'
            '$snapshotId',
          )
          .deleteSync(recursive: true);

      questions.clear();
      confirmations.clear();
      answers.clear();
      confirmAnswers.clear();
      scriptRemoteApply(snapshotId);

      await expectLater(
        service.scaffold(request(apply: true, planId: planId, yes: true)),
        throwsA(
          isA<MambaException>().having(
            (e) => e.message,
            'message',
            contains('No remote snapshot exists'),
          ),
        ),
      );
      expect(
        fs.directory('/sandbox/project/demo-plugin').existsSync(),
        isFalse,
      );
    });

    test('apply refuses an expired snapshot', () async {
      final reviewed = await reviewRemote();
      final planId = reviewed.plan.planId;
      final snapshotId = reviewed.plan.remote.single.snapshotId;
      now = now.add(const Duration(hours: 25));

      questions.clear();
      confirmations.clear();
      answers.clear();
      confirmAnswers.clear();
      scriptRemoteApply(snapshotId);

      await expectLater(
        service.scaffold(request(apply: true, planId: planId, yes: true)),
        throwsA(
          isA<MambaException>().having(
            (e) => e.message,
            'message',
            contains('expired'),
          ),
        ),
      );
      expect(
        fs.directory('/sandbox/project/demo-plugin').existsSync(),
        isFalse,
      );
    });

    test('apply refuses a changed snapshot', () async {
      final reviewed = await reviewRemote();
      final planId = reviewed.plan.planId;
      final snapshotId = reviewed.plan.remote.single.snapshotId;
      // Corrupt one staged payload byte after the review.
      final payload = fs.directory(
        '/sandbox/project/.agent-resource/plugin-remote-snapshots/'
        '$snapshotId/payload',
      );
      final staged = payload.listSync(recursive: true).whereType<File>().first;
      fs.file(staged.path).writeAsBytesSync(<int>[
        ...fs.file(staged.path).readAsBytesSync(),
        0,
      ]);

      questions.clear();
      confirmations.clear();
      answers.clear();
      confirmAnswers.clear();
      scriptRemoteApply(snapshotId);

      await expectLater(
        service.scaffold(request(apply: true, planId: planId, yes: true)),
        throwsA(isA<MambaException>()),
      );
      expect(
        fs.directory('/sandbox/project/demo-plugin').existsSync(),
        isFalse,
      );
    });

    test('apply refuses a snapshot of the wrong source kind', () async {
      final reviewed = await reviewRemote();
      final planId = reviewed.plan.planId;
      final snapshotId = reviewed.plan.remote.single.snapshotId;

      questions.clear();
      confirmations.clear();
      answers.clear();
      confirmAnswers.clear();
      // The snapshot is a repository snapshot; answering artifact must not
      // silently rebind it.
      answers.addAll(<String?>['imports', 'artifact', snapshotId]);
      confirmAnswers.addAll(<bool>[true]);

      await expectLater(
        service.scaffold(request(apply: true, planId: planId, yes: true)),
        throwsA(
          isA<MambaException>().having((e) => e.exitCode, 'exit code', 2),
        ),
      );
      expect(
        fs.directory('/sandbox/project/demo-plugin').existsSync(),
        isFalse,
      );
    });

    test('apply refuses an unknown snapshot identity', () async {
      final reviewed = await reviewRemote();
      final planId = reviewed.plan.planId;

      questions.clear();
      confirmations.clear();
      answers.clear();
      confirmAnswers.clear();
      answers.addAll(<String?>['imports', 'repository', 'prs_${'0' * 32}']);
      confirmAnswers.addAll(<bool>[true]);

      await expectLater(
        service.scaffold(request(apply: true, planId: planId, yes: true)),
        throwsA(
          isA<MambaException>().having(
            (e) => e.message,
            'message',
            contains('No remote snapshot exists'),
          ),
        ),
      );
    });

    test(
      'a snapshot cleanup failure is reported but placement stands',
      () async {
        final reviewed = await reviewRemote();
        final planId = reviewed.plan.planId;
        final snapshotId = reviewed.plan.remote.single.snapshotId;
        // Swap in a store whose delete of snapshot payloads fails.
        final failingSnapshots = RemoteSnapshotStore(
          fileSystem: fs,
          io: _SnapshotDeleteFailIO(fs),
          privacy: (_) {},
          verifier: (_) {},
          clock: () => now,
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
          publication: PluginPublicationService(
            fileSystem: fs,
            io: LifecycleIO(fs: fs),
            move: move,
          ),
          remoteSnapshots: failingSnapshots,
          environment: const <String, String>{'GH_TOKEN': 'tok'},
        );

        questions.clear();
        confirmations.clear();
        answers.clear();
        confirmAnswers.clear();
        scriptRemoteApply(snapshotId);

        final applied = await service.scaffold(
          request(apply: true, planId: planId, yes: true),
        );

        expect(applied.outcome, 'published');
        final publication =
            applied.data['publication']! as Map<String, Object?>;
        final cleanup = publication['snapshotCleanup']! as List;
        expect((cleanup.single! as Map<String, Object?>)['removed'], isFalse);
        expect(
          applied.diagnostics.any(
            (d) => d['code'] == 'PLUGIN_SCAFFOLD_SNAPSHOT_CLEANUP_FAILED',
          ),
          isTrue,
        );
      },
    );
  });
}

RemoteProviderHttpResponse _json(Object? body) => RemoteProviderHttpResponse(
  statusCode: 200,
  headers: const <String, String>{},
  body: utf8.encode(jsonEncode(body)),
);

/// LifecycleIO whose deletes inside the snapshot store fail, to exercise
/// post-publish cleanup failure reporting.
final class _SnapshotDeleteFailIO extends LifecycleIO {
  _SnapshotDeleteFailIO(MemoryFileSystem fs) : super(fs: fs);

  @override
  void before(String operation, String path) {
    if (operation == 'delete' && path.contains('plugin-remote-snapshots')) {
      throw FileSystemException('injected snapshot delete failure', path);
    }
  }
}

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
