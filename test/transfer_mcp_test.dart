import 'dart:convert';
import 'dart:io' show FileMode, FileSystemException;

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/src/harness/harness_id.dart';
import 'package:agent_resource/src/mcp/mcp_native.dart';
import 'package:agent_resource/src/mcp/mcp_ownership_ledger.dart';
import 'package:agent_resource/src/mcp/mcp_types.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/transfer/transfer_mcp_adapter.dart';
import 'package:agent_resource/src/transfer/transfer_profile.dart';
import 'package:agent_resource/src/transfer/transfer_report.dart';
import 'package:agent_resource/src/transfer/transfer_request.dart';
import 'package:file/chroot.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:test/test.dart';
import 'package:toml/toml.dart';

void main() {
  late fslib.FileSystem fs;
  late fslib.Directory project;
  late fslib.Directory home;
  late fslib.Directory stateDir;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    project = fs.directory('/sandbox/project')..createSync(recursive: true);
    home = fs.directory('/sandbox/home')..createSync(recursive: true);
    stateDir = fs.directory('/sandbox/state')..createSync(recursive: true);
    fs.directory('${project.path}/.git').createSync();
  });

  List<String> context() => <String>[
    '--operation-dir',
    '${project.path}/',
    '--project-root',
    '${project.path}/',
    '--home',
    '${home.path}/',
    '--state-dir',
    '${stateDir.path}/',
  ];

  Future<MambaExecutionResult> exec(List<String> args) => createExecutor(
    fileSystem: fs,
    contextHasTerminal: () => false,
  ).fake().execute(args);

  Map<String, Object?> jsonOf(MambaExecutionResult result) {
    expect(
      result,
      isA<MambaSuccessResult>(),
      reason: result is MambaFailureResult ? result.message : null,
    );
    return jsonDecode((result as MambaSuccessResult).output!)
        as Map<String, Object?>;
  }

  void writeFile(String path, String content) {
    fs.file(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  List<String> mcpArgs({
    required String name,
    required String from,
    required String fromScope,
    required String to,
    required String toScope,
    List<String> extra = const <String>[],
  }) => <String>[
    'transfer',
    'mcp',
    '--name',
    name,
    '--from',
    from,
    '--from-scope',
    fromScope,
    '--to',
    to,
    '--to-scope',
    toScope,
    ...extra,
    '--format',
    'json',
    ...context(),
  ];

  test('moves an unmanaged MCP entry entry-only across harnesses', () async {
    writeFile(
      '${project.path}/.mcp.json',
      jsonEncode(<String, Object?>{
        'mcpServers': <String, Object?>{
          'svc': <String, Object?>{
            'type': 'stdio',
            'command': 'node',
            'args': <Object?>['server.js'],
            'env': <String, Object?>{'TOKEN': r'${TOKEN}'},
          },
        },
        'unrelatedTopLevel': 'keep-me',
      }),
    );
    writeFile('${project.path}/.codex/config.toml', 'model = "o3"\n');
    final result = await exec(
      mcpArgs(
        name: 'svc',
        from: 'claude',
        fromScope: 'project',
        to: 'codex',
        toScope: 'project',
      ),
    );
    final report = jsonOf(result);
    expect(report['command'], 'transfer mcp');
    expect(report['outcome'], 'transferred', reason: report.toString());
    final source = jsonDecode(
      fs.file('${project.path}/.mcp.json').readAsStringSync(),
    ) as Map<String, Object?>;
    expect(source['unrelatedTopLevel'], 'keep-me');
    expect((source['mcpServers']! as Map).containsKey('svc'), isFalse);
    final targetText = fs
        .file('${project.path}/.codex/config.toml')
        .readAsStringSync();
    expect(targetText, contains('model = "o3"'));
    final target = TomlDocument.parse(targetText).toMap();
    final servers = target['mcp_servers']! as Map;
    expect(servers.containsKey('svc'), isTrue);
    final entry = servers['svc']! as Map;
    expect(entry['command'], 'node');
    expect(entry['env_vars'], <Object?>['TOKEN']);
  });

  test(
    'never copies literal secrets and discloses re-authentication',
    () async {
      const secret = 'LITERAL-SUPER-SECRET';
      writeFile(
        '${project.path}/.mcp.json',
        jsonEncode(<String, Object?>{
          'mcpServers': <String, Object?>{
            'svc': <String, Object?>{
              'type': 'stdio',
              'command': 'node',
              'env': <String, Object?>{'TOKEN': secret},
            },
          },
        }),
      );
      final result = await exec(
        mcpArgs(
          name: 'svc',
          from: 'claude',
          fromScope: 'project',
          to: 'pi',
          toScope: 'user',
        ),
      );
      final report = jsonOf(result);
      expect(report['outcome'], 'transferred', reason: report.toString());
      expect(jsonEncode(report), isNot(contains(secret)));
      final targetText = fs
          .file('${home.path}/.pi/agent/mcp.json')
          .readAsStringSync();
      expect(targetText, isNot(contains(secret)));
      final diagnostics = report['diagnostics']! as List;
      expect(
        diagnostics.any(
          (item) => (item as Map)['code'] == 'REAUTHENTICATION_MAY_BE_REQUIRED',
        ),
        isTrue,
      );
    },
  );

  test('MCP report redacts credential-shaped data and diagnostics', () {
    const secret = 'central-redaction-secret';
    const endpointSecret = 'endpoint-user-secret';
    final report = McpTransferReport(
      command: 'transfer mcp',
      outcome: 'planned',
      data: <String, Object?>{
        'env': <String, Object?>{
          'API_KEY': secret,
          'SAFE_REFERENCE': r'${SAFE_TOKEN}',
        },
        'endpoint':
            'https://user:$endpointSecret@example.com/mcp?token=query-secret',
      },
      diagnostics: <Map<String, Object?>>[
        <String, Object?>{
          'code': 'REAUTHENTICATION_MAY_BE_REQUIRED',
          'severity': 'warning',
          'message': 'Credential material was not copied.',
          'details': <String, Object?>{
            'headers': <String, Object?>{'Authorization': 'Bearer $secret'},
            'endpoint':
                'https://user:$endpointSecret@example.com/mcp?token=query-secret',
          },
        },
      ],
    );

    final json = jsonEncode(report.envelope());
    final text = report.renderText();
    for (final output in <String>[json, text]) {
      expect(output, isNot(contains(secret)));
      expect(output, isNot(contains(endpointSecret)));
      expect(output, isNot(contains('query-secret')));
      expect(output, contains('<redacted>'));
      expect(output, contains(r'${SAFE_TOKEN}'));
      expect(output, contains('https://example.com/mcp'));
    }
  });

  test('refuses unrepresentable fields unless explicitly omitted', () async {
    writeFile('${project.path}/.codex/config.toml', '''
[mcp_servers.svc]
command = "node"
args = ["server.js"]
enabled = true
''');
    final refused = await exec(
      mcpArgs(
        name: 'svc',
        from: 'codex',
        fromScope: 'project',
        to: 'claude',
        toScope: 'project',
      ),
    );
    expect(refused, isA<MambaFailureResult>());
    expect(
      (refused as MambaFailureResult).message,
      contains('MCP_CONVERSION_UNREPRESENTABLE'),
    );
    expect(fs.file('${project.path}/.mcp.json').existsSync(), isFalse);
    final accepted = await exec(
      mcpArgs(
        name: 'svc',
        from: 'codex',
        fromScope: 'project',
        to: 'claude',
        toScope: 'project',
        extra: const <String>['--omit-field', 'enabled'],
      ),
    );
    final report = jsonOf(accepted);
    expect(report['outcome'], 'transferred', reason: report.toString());
    final target = jsonDecode(
      fs.file('${project.path}/.mcp.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final entry = (target['mcpServers']! as Map)['svc']! as Map;
    expect(entry.containsKey('enabled'), isFalse);
    expect(entry['command'], 'node');
  });

  test('supports the Claude local scope in the shared home file', () async {
    writeFile(
      '${project.path}/.mcp.json',
      jsonEncode(<String, Object?>{
        'mcpServers': <String, Object?>{
          'svc': <String, Object?>{'type': 'stdio', 'command': 'node'},
        },
      }),
    );
    writeFile(
      '${home.path}/.claude.json',
      jsonEncode(<String, Object?>{
        'unrelatedTopLevel': 'keep-me',
        'projects': <String, Object?>{
          project.path: <String, Object?>{'mcpServers': <String, Object?>{}},
        },
      }),
    );
    final result = await exec(
      mcpArgs(
        name: 'svc',
        from: 'claude',
        fromScope: 'project',
        to: 'claude',
        toScope: 'local',
      ),
    );
    final report = jsonOf(result);
    expect(report['outcome'], 'transferred', reason: report.toString());
    final target = jsonDecode(
      fs.file('${home.path}/.claude.json').readAsStringSync(),
    ) as Map<String, Object?>;
    expect(target['unrelatedTopLevel'], 'keep-me');
    final projectEntry = (target['projects']! as Map)[project.path]! as Map;
    final servers = projectEntry['mcpServers']! as Map;
    expect(servers.containsKey('svc'), isTrue);
  });

  test('moves managed ownership evidence to the target identity', () async {
    const entry = <String, Object?>{
      'type': 'stdio',
      'command': 'node',
      'args': <Object?>['server.js'],
    };
    writeFile(
      '${project.path}/.mcp.json',
      jsonEncode(<String, Object?>{
        'mcpServers': <String, Object?>{'svc': entry},
      }),
    );
    final ledger = McpOwnershipLedger(fs: fs, stateRoot: stateDir.path);
    ledger.upsert(
      McpRegistrationRecord(
        identity: McpRegistrationIdentity(
          harness: McpHarness.claude,
          scope: McpScope.project,
          location: '${project.path}/.mcp.json',
          name: 'svc',
        ),
        baselineDigest: mcpCanonicalDigest(entry),
      ),
    );
    final result = await exec(
      mcpArgs(
        name: 'svc',
        from: 'claude',
        fromScope: 'project',
        to: 'codex',
        toScope: 'project',
      ),
    );
    final report = jsonOf(result);
    expect(report['outcome'], 'transferred', reason: report.toString());
    final records = ledger.read();
    final sourceKey = McpRegistrationIdentity(
      harness: McpHarness.claude,
      scope: McpScope.project,
      location: '${project.path}/.mcp.json',
      name: 'svc',
    ).storageKey;
    expect(records.containsKey(sourceKey), isFalse);
    final targetKey = McpRegistrationIdentity(
      harness: McpHarness.codex,
      scope: McpScope.project,
      location: '${project.path}/.codex/config.toml',
      name: 'svc',
    ).storageKey;
    expect(records.containsKey(targetKey), isTrue);
  });

  test(
    'recovery rollback restores the source and removes the target',
    () async {
      writeFile(
        '${project.path}/.mcp.json',
        jsonEncode(<String, Object?>{
          'mcpServers': <String, Object?>{
            'svc': <String, Object?>{'type': 'stdio', 'command': 'node'},
          },
        }),
      );
      final result = await exec(
        mcpArgs(
          name: 'svc',
          from: 'claude',
          fromScope: 'project',
          to: 'codex',
          toScope: 'project',
        ),
      );
      final report = jsonOf(result);
      final transactionId =
          (report['data']! as Map)['transactionId']! as String;
      final planned = jsonOf(
        await exec([
          'transfer',
          'recovery',
          'rollback',
          '--transaction-id',
          transactionId,
          '--format',
          'json',
          ...context(),
        ]),
      );
      expect(planned['outcome'], 'planned');
      final recovered = jsonOf(
        await exec([
          'transfer',
          'recovery',
          'rollback',
          '--transaction-id',
          transactionId,
          '--apply',
          '--format',
          'json',
          ...context(),
        ]),
      );
      expect(recovered['outcome'], 'recovered');
      final source = jsonDecode(
        fs.file('${project.path}/.mcp.json').readAsStringSync(),
      ) as Map<String, Object?>;
      expect((source['mcpServers']! as Map).containsKey('svc'), isTrue);
      final targetText = fs
          .file('${project.path}/.codex/config.toml')
          .readAsStringSync();
      expect(targetText, isNot(contains('svc')));
    },
  );

  test('recovery refuses stale evidence after the target changed', () async {
    writeFile(
      '${project.path}/.mcp.json',
      jsonEncode(<String, Object?>{
        'mcpServers': <String, Object?>{
          'svc': <String, Object?>{'type': 'stdio', 'command': 'node'},
        },
      }),
    );
    final report = jsonOf(
      await exec(
        mcpArgs(
          name: 'svc',
          from: 'claude',
          fromScope: 'project',
          to: 'codex',
          toScope: 'project',
        ),
      ),
    );
    final transactionId = (report['data']! as Map)['transactionId']! as String;
    writeFile(
      '${project.path}/.codex/config.toml',
      '${fs.file('${project.path}/.codex/config.toml').readAsStringSync()}\n# changed\n',
    );
    final result = await exec([
      'transfer',
      'recovery',
      'rollback',
      '--transaction-id',
      transactionId,
      '--apply',
      '--format',
      'json',
      ...context(),
    ]);
    expect(result, isA<MambaFailureResult>());
  });

  group('interrupted transfer recovery', () {
    fslib.File evidenceFile(String transactionId) {
      for (final entity in fs.directory('/sandbox').listSync(recursive: true)) {
        if (entity.path.endsWith('/$transactionId.json')) {
          return fs.file(entity.path);
        }
      }
      throw StateError('no evidence file for $transactionId');
    }

    void strandEvidenceAtPrepared(String transactionId) {
      final file = evidenceFile(transactionId);
      final map = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      map['phase'] = 'prepared';
      file.writeAsStringSync(jsonEncode(map));
    }

    String evidencePhase(String transactionId) {
      final map = jsonDecode(
        evidenceFile(transactionId).readAsStringSync(),
      ) as Map<String, Object?>;
      return map['phase']! as String;
    }

    List<String> recoveryArgs(String action, String transactionId) => <String>[
      'transfer',
      'recovery',
      action,
      '--transaction-id',
      transactionId,
      '--apply',
      '--format',
      'json',
      ...context(),
    ];

    const sourceJson = <String, Object?>{
      'mcpServers': <String, Object?>{
        'svc': <String, Object?>{'type': 'stdio', 'command': 'node'},
      },
      'unrelatedTopLevel': 'keep-me',
    };

    Future<String> transferSvc() async {
      writeFile('${project.path}/.mcp.json', jsonEncode(sourceJson));
      final report = jsonOf(
        await exec(
          mcpArgs(
            name: 'svc',
            from: 'claude',
            fromScope: 'project',
            to: 'codex',
            toScope: 'project',
          ),
        ),
      );
      expect(report['outcome'], 'transferred', reason: report.toString());
      return (report['data']! as Map)['transactionId']! as String;
    }

    test(
      'rollback succeeds when prepared evidence is stranded after writes',
      () async {
        final transactionId = await transferSvc();
        strandEvidenceAtPrepared(transactionId);
        final recovered = jsonOf(
          await exec(recoveryArgs('rollback', transactionId)),
        );
        expect(recovered['outcome'], 'recovered');
        final source = jsonDecode(
          fs.file('${project.path}/.mcp.json').readAsStringSync(),
        ) as Map<String, Object?>;
        expect((source['mcpServers']! as Map).containsKey('svc'), isTrue);
        expect(source['unrelatedTopLevel'], 'keep-me');
        final targetText = fs
            .file('${project.path}/.codex/config.toml')
            .readAsStringSync();
        expect(targetText, isNot(contains('svc')));
      },
    );

    test(
      'complete succeeds when prepared evidence is stranded after writes',
      () async {
        final transactionId = await transferSvc();
        strandEvidenceAtPrepared(transactionId);
        final recovered = jsonOf(
          await exec(recoveryArgs('complete', transactionId)),
        );
        expect(recovered['outcome'], 'recovered');
        expect(evidencePhase(transactionId), 'committed');
        final source = jsonDecode(
          fs.file('${project.path}/.mcp.json').readAsStringSync(),
        ) as Map<String, Object?>;
        expect((source['mcpServers']! as Map).containsKey('svc'), isFalse);
        final targetText = fs
            .file('${project.path}/.codex/config.toml')
            .readAsStringSync();
        expect(targetText, contains('svc'));
      },
    );

    test(
      'rollback tolerates mixed per-file states after interruption',
      () async {
        final transactionId = await transferSvc();
        // Simulate a crash after the target write but before the source
        // write: the source file is byte-identical to the reviewed original
        // while the target file holds the published entry.
        writeFile('${project.path}/.mcp.json', jsonEncode(sourceJson));
        strandEvidenceAtPrepared(transactionId);
        final recovered = jsonOf(
          await exec(recoveryArgs('rollback', transactionId)),
        );
        expect(recovered['outcome'], 'recovered');
        expect(
          fs.file('${project.path}/.mcp.json').readAsStringSync(),
          jsonEncode(sourceJson),
        );
        final targetText = fs
            .file('${project.path}/.codex/config.toml')
            .readAsStringSync();
        expect(targetText, isNot(contains('svc')));
      },
    );

    test(
      'complete finishes the pending source write in a mixed state',
      () async {
        final transactionId = await transferSvc();
        writeFile('${project.path}/.mcp.json', jsonEncode(sourceJson));
        strandEvidenceAtPrepared(transactionId);
        final recovered = jsonOf(
          await exec(recoveryArgs('complete', transactionId)),
        );
        expect(recovered['outcome'], 'recovered');
        expect(evidencePhase(transactionId), 'committed');
        final source = jsonDecode(
          fs.file('${project.path}/.mcp.json').readAsStringSync(),
        ) as Map<String, Object?>;
        expect((source['mcpServers']! as Map).containsKey('svc'), isFalse);
        expect(source['unrelatedTopLevel'], 'keep-me');
        final targetText = fs
            .file('${project.path}/.codex/config.toml')
            .readAsStringSync();
        expect(targetText, contains('svc'));
      },
    );

    test(
      'complete performs every pending write when nothing reached disk',
      () async {
        final transactionId = await transferSvc();
        writeFile('${project.path}/.mcp.json', jsonEncode(sourceJson));
        fs.file('${project.path}/.codex/config.toml').deleteSync();
        strandEvidenceAtPrepared(transactionId);
        final recovered = jsonOf(
          await exec(recoveryArgs('complete', transactionId)),
        );
        expect(recovered['outcome'], 'recovered');
        expect(evidencePhase(transactionId), 'committed');
        final source = jsonDecode(
          fs.file('${project.path}/.mcp.json').readAsStringSync(),
        ) as Map<String, Object?>;
        expect((source['mcpServers']! as Map).containsKey('svc'), isFalse);
        final targetText = fs
            .file('${project.path}/.codex/config.toml')
            .readAsStringSync();
        expect(targetText, contains('svc'));
      },
    );

    test(
      'rollback restores a same-file transfer interrupted after the write',
      () async {
        writeFile(
          '${home.path}/.claude.json',
          jsonEncode(<String, Object?>{
            'mcpServers': <String, Object?>{
              'svc': <String, Object?>{'type': 'stdio', 'command': 'node'},
            },
            'projects': <String, Object?>{
              project.path: <String, Object?>{
                'mcpServers': <String, Object?>{},
              },
            },
          }),
        );
        final report = jsonOf(
          await exec(
            mcpArgs(
              name: 'svc',
              from: 'claude',
              fromScope: 'user',
              to: 'claude',
              toScope: 'local',
            ),
          ),
        );
        expect(report['outcome'], 'transferred', reason: report.toString());
        final transactionId =
            (report['data']! as Map)['transactionId']! as String;
        strandEvidenceAtPrepared(transactionId);
        final recovered = jsonOf(
          await exec(recoveryArgs('rollback', transactionId)),
        );
        expect(recovered['outcome'], 'recovered');
        final target = jsonDecode(
          fs.file('${home.path}/.claude.json').readAsStringSync(),
        ) as Map<String, Object?>;
        expect((target['mcpServers']! as Map).containsKey('svc'), isTrue);
        final projectEntry = (target['projects']! as Map)[project.path]! as Map;
        expect(
          (projectEntry['mcpServers']! as Map).containsKey('svc'),
          isFalse,
        );
      },
    );

    test(
      'rollback still refuses genuine external drift in either file',
      () async {
        final transactionId = await transferSvc();
        strandEvidenceAtPrepared(transactionId);
        writeFile(
          '${project.path}/.mcp.json',
          '${fs.file('${project.path}/.mcp.json').readAsStringSync()}\n',
        );
        final result = await exec(recoveryArgs('rollback', transactionId));
        expect(result, isA<MambaFailureResult>());
      },
    );
  });

  group('atomic batches', () {
    List<String> batchArgs(List<String> names) => <String>[
      'transfer',
      'mcp',
      for (final name in names) ...<String>['--name', name],
      '--from',
      'claude',
      '--from-scope',
      'project',
      '--to',
      'codex',
      '--to-scope',
      'project',
      '--format',
      'json',
      ...context(),
    ];

    void writeTwoServers() {
      writeFile(
        '${project.path}/.mcp.json',
        jsonEncode(<String, Object?>{
          'mcpServers': <String, Object?>{
            'alpha': <String, Object?>{'type': 'stdio', 'command': 'node'},
            'beta': <String, Object?>{'type': 'stdio', 'command': 'deno'},
          },
          'unrelatedTopLevel': 'keep-me',
        }),
      );
    }

    test('transfers every item of a multi-name batch', () async {
      writeTwoServers();
      final report = jsonOf(await exec(batchArgs(<String>['alpha', 'beta'])));
      expect(report['outcome'], 'transferred', reason: report.toString());
      final transactionId = (report['data']! as Map)['transactionId'];
      expect(transactionId, isA<List<Object?>>());
      expect((transactionId! as List<Object?>).length, 2);
      final source = jsonDecode(
        fs.file('${project.path}/.mcp.json').readAsStringSync(),
      ) as Map<String, Object?>;
      expect((source['mcpServers']! as Map).containsKey('alpha'), isFalse);
      expect((source['mcpServers']! as Map).containsKey('beta'), isFalse);
      expect(source['unrelatedTopLevel'], 'keep-me');
      final targetText = fs
          .file('${project.path}/.codex/config.toml')
          .readAsStringSync();
      expect(targetText, contains('alpha'));
      expect(targetText, contains('beta'));
    });

    test('a failure at the second item rolls the first item back', () async {
      const original =
          '{"mcpServers":{"alpha":{"type":"stdio","command":"node"},'
          '"beta":{"type":"stdio","command":"deno"}},'
          '"unrelatedTopLevel":"keep-me"}';
      writeFile('${project.path}/.mcp.json', original);
      // The injected filesystem fails the second write to the shared
      // target file, so the batch dies inside the second item after the
      // first item already wrote both of its edits. The batch must
      // restore the exact reviewed bytes of every file it touched and
      // leave only rolled-back evidence.
      final faultFs = _WriteFaultFileSystem(
        fs,
        '/',
        faultPath: '${project.path}/.codex/config.toml',
        failingWrite: 2,
      );
      final options = LifecycleOptions(
        processWorkingDirectory: project.path,
        scope: LifecycleScope.project,
        cwd: project.path,
        projectRoot: project.path,
        home: home.path,
        stateDir: stateDir.path,
        approved: true,
      );
      final adapter = TransferMcpAdapter(options: options, fs: faultFs);
      await expectLater(
        adapter.execute(
          const TransferRequest(
            sourceKind: TransferResourceKind.mcp,
            names: <String>['alpha', 'beta'],
            from: HarnessId.claude,
            fromScope: TransferScope.project,
            to: HarnessId.codex,
            toScope: TransferScope.project,
          ),
        ),
        throwsA(
          isA<Exception>().having(
            (error) => error.toString(),
            'message',
            contains('reviewed shared-file state was restored'),
          ),
        ),
      );
      expect(fs.file('${project.path}/.mcp.json').readAsStringSync(), original);
      expect(
        fs.file('${project.path}/.codex/config.toml').existsSync(),
        isFalse,
      );
      final phases = <String>[
        for (final entity in fs.directory('/sandbox').listSync(recursive: true))
          if (entity.path.contains('/trx_'))
            (jsonDecode(fs.file(entity.path).readAsStringSync())
                    as Map<String, Object?>)['phase']!
                as String,
      ];
      expect(phases, hasLength(2));
      expect(phases, everyElement('rolled-back'));
    });

    test(
      'a batch validation failure before any write leaves no evidence',
      () async {
        writeTwoServers();
        writeFile(
          '${project.path}/.codex/config.toml',
          '[mcp_servers.beta]\ncommand = "deno"\n',
        );
        final result = await exec(batchArgs(<String>['alpha', 'beta']));
        expect(result, isA<MambaFailureResult>());
        expect(
          (result as MambaFailureResult).message,
          contains('TARGET_OCCUPIED'),
        );
        final source = jsonDecode(
          fs.file('${project.path}/.mcp.json').readAsStringSync(),
        ) as Map<String, Object?>;
        expect((source['mcpServers']! as Map).containsKey('alpha'), isTrue);
        expect((source['mcpServers']! as Map).containsKey('beta'), isTrue);
      },
    );
  });
}

/// A filesystem that fails one numbered write to a single path so a batch
/// dies mid-write after earlier items already wrote their shared-file edits.
final class _WriteFaultFileSystem extends ChrootFileSystem {
  _WriteFaultFileSystem(
    super.delegate,
    super.root, {
    required this.faultPath,
    required this.failingWrite,
  });

  final String faultPath;
  final int failingWrite;
  var writes = 0;

  @override
  fslib.File file(dynamic path) {
    final inner = super.file(path);
    if (path is String && path == faultPath) {
      return _WriteFaultFile(inner, this);
    }
    return inner;
  }
}

/// Delegates every operation except [writeAsStringSync], which throws once
/// the configured write number reaches the shared file.
final class _WriteFaultFile implements fslib.File {
  _WriteFaultFile(this._delegate, this._fault);

  final fslib.File _delegate;
  final _WriteFaultFileSystem _fault;

  @override
  String get path => _delegate.path;

  @override
  void writeAsStringSync(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) {
    if (++_fault.writes == _fault.failingWrite) {
      throw const FileSystemException('injected write failure');
    }
    _delegate.writeAsStringSync(
      contents,
      mode: mode,
      encoding: encoding,
      flush: flush,
    );
  }

  @override
  fslib.RandomAccessFile openSync({FileMode mode = FileMode.read}) =>
      _delegate.openSync(mode: mode);

  @override
  String readAsStringSync({Encoding encoding = utf8}) =>
      _delegate.readAsStringSync(encoding: encoding);

  @override
  bool existsSync() => _delegate.existsSync();

  @override
  void deleteSync({bool recursive = false}) =>
      _delegate.deleteSync(recursive: recursive);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
