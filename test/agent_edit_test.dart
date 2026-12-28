import 'dart:convert';

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/src/services/agent_authoring_service.dart';
import 'package:agent_resource/src/services/agent_lifecycle_service.dart';
import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:test/test.dart';

void main() {
  group('agent edit', () {
    late FileSystem fs;
    late MambaExecutor<MambaExecutionResult> executor;

    setUp(() {
      fs = MemoryFileSystem(style: FileSystemStyle.posix);
      executor = createExecutor(
        agentAuthoring: AgentAuthoringService(fileSystem: fs),
        agentLifecycle: AgentLifecycleService(fileSystem: fs),
      ).fake();
    });
    test('plans and applies an edit through a retained-backup replacement', () async {
      final sandbox = (fs.directory('/sandbox')..createSync());
      try {
        final project = fs.directory(fs.path.join(sandbox.path, 'project'))
          ..createSync();
        final home = fs.directory(fs.path.join(sandbox.path, 'home'))
          ..createSync();
        final source = fs.file(fs.path.join(sandbox.path, 'source.md'))
          ..writeAsStringSync('''---
name: reviewer
description: Original description.
---
Original instructions.
''');
        final context = <String>[
          '--operation-dir',
          '${project.path}${fs.path.separator}',
          '--project-root',
          '${project.path}${fs.path.separator}',
          '--home',
          '${home.path}${fs.path.separator}',
          // Lifecycle coordination also covers the user state root. Keep this
          // test's lock and evidence isolated from concurrently running tests.
          '--state-dir',
          '${fs.path.join(sandbox.path, 'state')}${fs.path.separator}',
          '--format',
          'json',
        ];
        final location = fs.path.join(
          project.path,
          '.claude',
          'agents',
          'reviewer.md',
        );
        final managed = fs.file(location);
        managed.parent.createSync(recursive: true);
        managed.writeAsStringSync(source.readAsStringSync());
        final adopted = await executor.execute([
          'agent',
          'adopt',
          location,
          '--harness',
          'claude',
          '--scope',
          'project',
          '--yes',
          ...context,
        ]);
        expect(
          adopted,
          isA<MambaSuccessResult>(),
          reason: adopted is MambaFailureResult ? adopted.message : null,
        );
        final installation = jsonDecode(
          (adopted as MambaSuccessResult).output!,
        ) as Map<String, Object?>;
        final installationData = installation['data']! as Map<String, Object?>;
        final installationId = installationData['installationId']! as String;
        final request = fs.file(fs.path.join(sandbox.path, 'edit.json'))
          ..writeAsStringSync(
            jsonEncode(<String, Object?>{
              'schemaVersion': 1,
              'operation': 'edit',
              'source': <String, Object?>{
                'kind': 'managed-agent',
                'installationId': installationId,
              },
              'target': <String, Object?>{
                'harness': 'claude',
                'installationId': installationId,
                'output': location,
              },
              'context': <String, Object?>{'workingDirectory': './'},
              'definition': <String, Object?>{
                'description': 'Edited description.',
              },
              'instructions': <Object?>['Edited instructions.'],
            }),
          );
        final before = fs.file(location).readAsBytesSync();
        final result = await executor.execute([
          'agent',
          'edit',
          request.path,
          ...context,
        ]);

        expect(
          result,
          isA<MambaSuccessResult>(),
          reason: result is MambaFailureResult ? result.message : null,
        );
        final report = jsonDecode(
          (result as MambaSuccessResult).output!,
        ) as Map<String, Object?>;
        final data = report['data']! as Map<String, Object?>;
        expect(data['ready'], isTrue);
        expect(data['writes'], isFalse);
        expect(
          data['target'],
          isA<Map<String, Object?>>().having(
            (value) => value['installationId'],
            'installation ID',
            installationId,
          ),
        );
        expect(result.output, isNot(contains('Edited instructions.')));
        expect(fs.file(location).readAsBytesSync(), before);

        final applied = await executor.execute([
          'agent',
          'edit',
          request.path,
          '--apply',
          '--plan-id',
          data['planId']! as String,
          '--yes',
          ...context,
        ]);
        expect(
          applied,
          isA<MambaSuccessResult>().having(
            (value) => value.exitCode,
            'exit code',
            0,
          ),
          reason: applied is MambaFailureResult ? applied.message : null,
        );
        final appliedReport = jsonDecode(
          (applied as MambaSuccessResult).output!,
        ) as Map<String, Object?>;
        expect(appliedReport['command'], 'agent edit');
        expect(appliedReport['outcome'], 'replaced');
        final appliedData = appliedReport['data']! as Map<String, Object?>;
        final backupId = appliedData['backupId'];
        expect(backupId, isA<String>());
        expect(fs.file(location).readAsStringSync(), '''---
description: "Edited description."
name: "reviewer"
---
Original instructions.

Edited instructions.''');

        final projectContext = <String>[
          for (final value in context)
            value == '--operation-dir' ? '--project-dir' : value,
        ];
        final backups = await executor.execute([
          'agent',
          'backup',
          'list',
          ...projectContext,
        ]);
        expect(
          backups,
          isA<MambaSuccessResult>().having(
            (value) => value.exitCode,
            'exit code',
            0,
          ),
          reason: backups is MambaFailureResult ? backups.message : null,
        );
        final backupReport = jsonDecode(
          (backups as MambaSuccessResult).output!,
        ) as Map<String, Object?>;
        final backupData = backupReport['data']! as Map<String, Object?>;
        expect(
          (backupData['backups']! as List<Object?>).any(
            (entry) => (entry! as Map<String, Object?>)['backupId'] == backupId,
          ),
          isTrue,
        );
      } finally {
        await sandbox.delete(recursive: true);
      }
    });
  });
}
