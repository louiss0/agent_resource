import 'package:agent_resource/src/services/configuration_publication_service.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/diagnostics/app_diagnostics.dart';
import 'package:file/memory.dart';
import 'package:logsmith/logsmith.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  test(
    'lifecycle mutation envelope emits correlated operational outcomes',
    () async {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/project').createSync();
      final records = <Record>[];
      final context = _context(
        fs,
        AppDiagnostics.capturing(records.add, verbosity: 1),
      );
      final state = LifecycleStateService(io: LifecycleIO(fs: fs));

      final value = await state.runMutation<String>(
        context: context,
        locations: const ['/project/resource'],
        body: () async => 'done',
      );

      expect(value, 'done');
      expect(
        records.map((record) => record.attrs['event']),
        containsAll(<String>[
          'lifecycle.mutation.started',
          'lifecycle.mutation.completed',
        ]),
      );
      expect(
        records.every((record) => !record.message.contains('resource body')),
        isTrue,
      );
    },
  );

  test('lifecycle refusal emits a category without exception text', () async {
    final fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/project').createSync();
    final records = <Record>[];
    final context = _context(
      fs,
      AppDiagnostics.capturing(records.add, verbosity: 1),
    );
    final state = LifecycleStateService(io: LifecycleIO(fs: fs));

    await expectLater(
      state.runMutation<void>(
        context: context,
        locations: const ['/project/resource'],
        body: () async => throw MambaException('private body', exitCode: 4),
      ),
      throwsA(isA<MambaException>()),
    );

    final refusal = records.firstWhere(
      (record) => record.attrs['event'] == 'lifecycle.mutation.refused',
    );
    expect(refusal.attrs['failure_category'], 'refused');
    expect(refusal.message, isNot(contains('private body')));
  });

  test(
    'configuration publication exposes trace phase evidence only at -VVV',
    () async {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/project').createSync();
      fs.file('/project/config.toml').writeAsStringSync('old\n');

      final operational = <Record>[];
      await _publish(
        fs,
        AppDiagnostics.capturing(operational.add, verbosity: 1),
      );
      expect(
        operational.where(
          (record) =>
              record.attrs['event'] ==
              'configuration.publication.phase_advanced',
        ),
        isEmpty,
      );
      expect(
        operational.map((record) => record.attrs['event']),
        contains('configuration.publication.committed'),
      );

      final traceFs = MemoryFileSystem(style: FileSystemStyle.posix);
      traceFs.directory('/project').createSync();
      traceFs.file('/project/config.toml').writeAsStringSync('old\n');
      final trace = <Record>[];
      await _publish(
        traceFs,
        AppDiagnostics.capturing(trace.add, verbosity: 3),
      );
      expect(
        trace.map((record) => record.attrs['event']),
        contains('configuration.publication.phase_advanced'),
      );
      expect(trace.every((record) => !record.message.contains('old')), isTrue);
    },
  );
}

LifecycleContext _context(MemoryFileSystem fs, AppDiagnostics log) =>
    LifecycleContext.resolve(
      LifecycleOptions(
        processWorkingDirectory: '/',
        environment: const <String, String>{'HOME': '/home'},
        scope: LifecycleScope.project,
        cwd: '/project',
        projectRoot: '/project',
        log: log,
      ),
      fileSystem: fs,
    );

Future<void> _publish(MemoryFileSystem fs, AppDiagnostics log) async {
  final context = _context(fs, log);
  final service = ConfigurationPublicationService(
    fileSystem: fs,
    state: LifecycleStateService(io: LifecycleIO(fs: fs)),
  );
  await service.publish(
    ConfigurationPublicationRequest(
      context: context,
      targetPath: '/project/config.toml',
      expectedSource: 'old\n',
      propose: (_) => 'new\n',
    ),
  );
}
