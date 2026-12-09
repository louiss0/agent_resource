import 'dart:convert';

import 'package:agent_resource/src/diagnostics/app_diagnostics.dart';
import 'package:agent_resource/src/mcp/mcp_native.dart';
import 'package:agent_resource/src/mcp/mcp_ownership_ledger.dart';
import 'package:agent_resource/src/mcp/mcp_types.dart';
import 'package:agent_resource/src/services/mcp_conversion_service.dart';
import 'package:agent_resource/src/services/mcp_mutation_service.dart';
import 'package:agent_resource/src/services/mcp_validation_service.dart';
import 'package:file/memory.dart';
import 'package:logsmith/logsmith.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  late MemoryFileSystem fs;
  late List<Record> records;
  late AppDiagnostics log;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    for (final path in const [
      '/sandbox/project',
      '/sandbox/home',
      '/sandbox/pi',
      '/sandbox/codex',
      '/sandbox/state',
    ]) {
      fs.directory(path).createSync(recursive: true);
    }
    records = <Record>[];
    log = AppDiagnostics.capturing(records.add, verbosity: 1);
  });

  List<String> events() =>
      records.map((record) => record.attrs['event']).cast<String>().toList();

  group('MCP validation diagnostics', () {
    test('valid and invalid reports carry categories but no field values', () {
      final service = McpValidationService(log: log);
      expect(
        service
            .validate(
              harness: McpHarness.claude,
              scope: McpScope.project,
              fields: const {
                'command': 'secret-command',
                'env': {'TOKEN': 'secret-value'},
              },
            )
            .valid,
        isTrue,
      );
      expect(
        service
            .validate(
              harness: McpHarness.claude,
              fields: const {
                'url': 'https://secret.example/?token=secret-value',
              },
            )
            .valid,
        isFalse,
      );
      expect(
        events(),
        containsAllInOrder([
          'mcp.validation.started',
          'mcp.validation.completed',
          'mcp.validation.started',
          'mcp.validation.refused',
        ]),
      );
      expect(records.last.attrs['categories'], contains('specification'));
      expect(records.last.attrs['finding_count'], greaterThan(0));
      expect(records.first.attrs['credential_references'], isTrue);
      expect(records.toString(), isNot(contains('secret-value')));
      expect(records.toString(), isNot(contains('secret-command')));
    });

    test('silent defaults discard operational records', () {
      McpValidationService().validate(
        harness: McpHarness.claude,
        fields: const {'command': 'node'},
      );
      expect(records, isEmpty);
    });

    test('missing selected registration is an ownership refusal', () {
      expect(
        () => McpValidationService(fileSystem: fs, log: log).validateSelection(
          McpValidationSelectionRequest(
            environment: const {},
            harness: McpHarness.claude,
            scope: McpScope.project,
            name: 'missing',
            cwd: '/sandbox/project',
            projectRoot: '/sandbox/project',
            home: '/sandbox/home',
            codexHome: '/sandbox/codex',
            piAgentDir: '/sandbox/pi',
            stateDir: '/sandbox/state',
          ),
        ),
        throwsA(isA<MambaException>()),
      );
      expect(events(), contains('mcp.validation.refused'));
      expect(records.last.attrs['category'], 'ownership');
    });
  });

  group('MCP mutation diagnostics', () {
    McpMutationRequest request({bool dryRun = false, bool yes = false}) =>
        McpMutationRequest(
          operation: McpMutationOperation.register,
          environment: const {},
          harness: McpHarness.claude,
          scope: McpScope.project,
          name: 'demo',
          command: 'node',
          envValues: const ['TOKEN=\${TOKEN}'],
          dryRun: dryRun,
          yes: yes,
          ackMcpRisk: yes,
          cwd: '/sandbox/project',
          projectRoot: '/sandbox/project',
          home: '/sandbox/home',
          codexHome: '/sandbox/codex',
          piAgentDir: '/sandbox/pi',
          stateDir: '/sandbox/state',
        );

    test(
      'dry run discloses counts and redaction without a plan body',
      () async {
        await McpMutationService(
          fileSystem: fs,
          log: log,
        ).execute(request(dryRun: true));
        final disclosure = records.singleWhere(
          (record) => record.attrs['event'] == 'mcp.plan.disclosed',
        );
        expect(disclosure.attrs['entry_count'], 1);
        expect(disclosure.attrs['redacted'], isTrue);
        expect(records.toString(), isNot(contains('proposedEntry')));
      },
    );

    test(
      'declined approval and approved commit have distinct outcomes',
      () async {
        final declined = McpMutationService(
          fileSystem: fs,
          log: log,
          approve: (_) async => false,
        );
        await expectLater(
          declined.execute(request()),
          throwsA(isA<MambaException>()),
        );
        expect(records.last.attrs['event'], 'mcp.mutation.refused');
        expect(records.last.attrs['failure_category'], 'cancelled');
        expect(
          records.map((record) => record.attrs['event']),
          contains('mcp.mutation.approval_decided'),
        );
        expect(
          records
              .singleWhere(
                (record) =>
                    record.attrs['event'] == 'mcp.mutation.approval_decided',
              )
              .attrs['approved'],
          isFalse,
        );

        records.clear();
        final approved = McpMutationService(fileSystem: fs, log: log);
        final result = await approved.execute(request(yes: true));
        expect(result.outcome, 'registered');
        expect(events().last, 'mcp.mutation.committed');
        expect(records.toString(), isNot(contains('command')));
      },
    );
  });

  group('MCP conversion diagnostics', () {
    test(
      'successful conversion records field counts, not registration values',
      () async {
        const sourcePath = '/sandbox/project/.mcp.json';
        const fields = <String, Object?>{
          'type': 'stdio',
          'command': 'secret-command',
        };
        fs
            .file(sourcePath)
            .writeAsStringSync(
              jsonEncode({
                'mcpServers': {'svc': fields},
              }),
            );
        final entry = McpNativeReader(fs).read(
          const McpNativeLocation(
            harness: McpHarness.claude,
            scope: McpScope.project,
            path: sourcePath,
            format: McpNativeFormat.json,
            section: McpNativeSection.mcpServers,
          ),
        )['svc']!;
        McpOwnershipLedger(fs: fs, stateRoot: '/sandbox/state').upsert(
          McpRegistrationRecord(
            identity: const McpRegistrationIdentity(
              harness: McpHarness.claude,
              scope: McpScope.project,
              location: sourcePath,
              name: 'svc',
            ),
            baselineDigest: mcpCanonicalDigest(entry),
          ),
        );
        final planService = McpConversionService(fileSystem: fs, log: log);
        final plan = planService.plan(
          McpConversionRequest(
            environment: const {},
            harness: McpHarness.claude,
            scope: McpScope.project,
            name: 'svc',
            targetHarness: McpHarness.pi,
            cwd: '/sandbox/project',
            projectRoot: '/sandbox/project',
            home: '/sandbox/home',
            piAgentDir: '/sandbox/pi',
            codexHome: '/sandbox/codex',
            stateDir: '/sandbox/state',
          ),
        );
        expect(plan.outcome, 'planned');
        expect(events(), contains('mcp.conversion.compatibility_checked'));
        expect(records.toString(), isNot(contains('secret-command')));
        expect(records.toString(), isNot(contains('proposedEntry')));
      },
    );
  });
}
