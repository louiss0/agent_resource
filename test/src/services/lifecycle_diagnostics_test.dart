import 'dart:io' show FileSystemException;

import 'package:agent_resource/src/services/configuration_publication_service.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';
import 'package:agent_resource/src/services/skill_lifecycle_service.dart';
import 'package:agent_resource/src/diagnostics/app_diagnostics.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:logsmith/logsmith.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

/// Fails the staged-configuration rename into [target] once, optionally
/// removing the quarantine evidence first so recovery cannot prove the
/// original bytes.
final class _FailStagedRename extends LifecycleIO {
  _FailStagedRename(
    fslib.FileSystem fs, {
    required this.target,
    this.removeQuarantine = false,
  }) : super(fs: fs);

  final String target;
  final bool removeQuarantine;
  var _failed = false;

  @override
  void rename(String source, String destination) {
    if (!_failed &&
        fs.path.equals(destination, target) &&
        source.contains('.stage')) {
      _failed = true;
      if (removeQuarantine) {
        for (final entity
            in fs
                .directory(fs.path.dirname(target))
                .listSync(followLinks: false)) {
          if (entity.path.contains('.quarantine')) entity.deleteSync();
        }
      }
      throw FileSystemException('Injected staged rename failure', source);
    }
    super.rename(source, destination);
  }
}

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

  test('backup restoration emits correlated operational and trace records', () async {
    final fs = MemoryFileSystem(style: FileSystemStyle.posix);
    final sandbox = fs.directory('/tmp/lifecycle-backup-diag')
      ..createSync(recursive: true);
    final project = fs.directory('${sandbox.path}/project')..createSync();
    final home = fs.directory('${sandbox.path}/home')..createSync();
    final source = fs.directory('${sandbox.path}/source')..createSync();
    fs
        .file('${source.path}/SKILL.md')
        .writeAsStringSync(
          '---\nname: review\ndescription: Reviews.\n---\nUniqueBodyMarker.\n',
        );
    LifecycleOptions options({bool approved = false}) => LifecycleOptions(
      processWorkingDirectory: project.path,
      scope: LifecycleScope.project,
      cwd: project.path,
      projectRoot: project.path,
      home: home.path,
      approved: approved,
    );
    final records = <Record>[];
    final state = LifecycleStateService(
      io: LifecycleIO(fs: fs),
      log: AppDiagnostics.capturing(records.add, verbosity: 3),
    );
    final service = SkillLifecycleService(state: state);
    final installed = await service.install(
      SkillInstallInput(
        options: options(),
        source: source.path,
        destination: SkillDestination.claude,
      ),
    );
    final removed = await service.remove(
      LifecycleIdInput(
        options: options(approved: true),
        id: installed.data['installationId']! as String,
      ),
    );
    await service.restore(
      LifecycleIdInput(
        options: options(approved: true),
        id: removed.data['backupId']! as String,
      ),
    );

    final events = records
        .map((record) => record.attrs['event'])
        .cast<String>()
        .toList();
    expect(events, contains('lifecycle.backup.created'));
    expect(events, contains('lifecycle.backup.restore_started'));
    expect(events, contains('lifecycle.backup.restore_completed'));
    expect(events, contains('lifecycle.mutation.completed'));
    final phases = records
        .where(
          (record) =>
              record.attrs['event'] == 'lifecycle.transaction.phase_advanced',
        )
        .map((record) => record.attrs['to_phase'])
        .toList();
    expect(phases, contains('quarantined'));
    expect(phases, contains('committed'));
    expect(records.toString(), isNot(contains('UniqueBodyMarker')));
  });

  test('backup cleanup and refused restoration emit stable categories', () async {
    final fs = MemoryFileSystem(style: FileSystemStyle.posix);
    final sandbox = fs.directory('/tmp/lifecycle-cleanup-diag')
      ..createSync(recursive: true);
    final project = fs.directory('${sandbox.path}/project')..createSync();
    final home = fs.directory('${sandbox.path}/home')..createSync();
    final source = fs.directory('${sandbox.path}/source')..createSync();
    fs
        .file('${source.path}/SKILL.md')
        .writeAsStringSync(
          '---\nname: review\ndescription: Reviews.\n---\nUniqueBodyMarker.\n',
        );
    LifecycleOptions options({bool approved = false}) => LifecycleOptions(
      processWorkingDirectory: project.path,
      scope: LifecycleScope.project,
      cwd: project.path,
      projectRoot: project.path,
      home: home.path,
      approved: approved,
    );
    final records = <Record>[];
    final state = LifecycleStateService(
      io: LifecycleIO(fs: fs),
      log: AppDiagnostics.capturing(records.add, verbosity: 1),
    );
    final service = SkillLifecycleService(state: state);
    final installed = await service.install(
      SkillInstallInput(
        options: options(),
        source: source.path,
        destination: SkillDestination.claude,
      ),
    );
    final removed = await service.remove(
      LifecycleIdInput(
        options: options(approved: true),
        id: installed.data['installationId']! as String,
      ),
    );
    final backupId = removed.data['backupId']! as String;
    await service.cleanup(
      LifecycleIdInput(options: options(approved: true), id: backupId),
    );

    var events = records
        .map((record) => record.attrs['event'])
        .cast<String>()
        .toList();
    expect(events, contains('lifecycle.backup.cleanup_started'));
    expect(events, contains('lifecycle.backup.cleanup_completed'));

    records.clear();
    await expectLater(
      service.restore(
        LifecycleIdInput(options: options(approved: true), id: backupId),
      ),
      throwsA(isA<MambaException>()),
    );
    events = records
        .map((record) => record.attrs['event'])
        .cast<String>()
        .toList();
    expect(events, contains('lifecycle.backup.restore_started'));
    expect(events, contains('lifecycle.backup.restore_refused'));
    final refusal = records.singleWhere(
      (record) => record.attrs['event'] == 'lifecycle.backup.restore_refused',
    );
    expect(refusal.attrs['backup_id'], backupId);
    expect(refusal.attrs['failure_category'], 'refused');
    expect(records.toString(), isNot(contains('UniqueBodyMarker')));
  });

  test('configuration publication refusal emits a stable category', () async {
    final fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/project').createSync();
    fs
        .file('/project/config.toml')
        .writeAsStringSync('original-config-marker\n');
    final records = <Record>[];
    final log = AppDiagnostics.capturing(records.add, verbosity: 1);
    final service = ConfigurationPublicationService(
      fileSystem: fs,
      state: LifecycleStateService(
        io: LifecycleIO(fs: fs),
        log: log,
      ),
    );

    await expectLater(
      service.publish(
        ConfigurationPublicationRequest(
          context: _context(fs, log),
          targetPath: '/project/config.toml',
          expectedSource: 'different-source\n',
          propose: (_) => 'replacement\n',
        ),
      ),
      throwsA(isA<MambaException>()),
    );

    final events = records
        .map((record) => record.attrs['event'])
        .cast<String>()
        .toList();
    expect(events, contains('configuration.publication.started'));
    expect(events, contains('configuration.publication.refused'));
    final refusal = records.singleWhere(
      (record) => record.attrs['event'] == 'configuration.publication.refused',
    );
    expect(refusal.attrs['owned_unit'], 'configuration_file');
    expect(refusal.attrs['failure_category'], 'refused');
    expect(records.toString(), isNot(contains('original-config-marker')));
  });

  test(
    'configuration publication rollback restores bytes and records warnings',
    () async {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/project').createSync();
      fs
          .file('/project/config.toml')
          .writeAsStringSync('original-config-marker\n');
      final records = <Record>[];
      final log = AppDiagnostics.capturing(records.add, verbosity: 1);
      final io = _FailStagedRename(fs, target: '/project/config.toml');
      final service = ConfigurationPublicationService(
        fileSystem: fs,
        io: io,
        state: LifecycleStateService(io: io, log: log),
      );

      await expectLater(
        service.publish(
          ConfigurationPublicationRequest(
            context: _context(fs, log),
            targetPath: '/project/config.toml',
            expectedSource: 'original-config-marker\n',
            propose: (_) => 'replacement\n',
          ),
        ),
        throwsA(isA<MambaException>()),
      );

      expect(
        fs.file('/project/config.toml').readAsStringSync(),
        'original-config-marker\n',
      );
      final events = records
          .map((record) => record.attrs['event'])
          .cast<String>()
          .toList();
      expect(events, contains('configuration.publication.rollback_started'));
      expect(events, contains('configuration.publication.rollback_completed'));
      expect(events, contains('configuration.publication.failed'));
      final failure = records.singleWhere(
        (record) => record.attrs['event'] == 'configuration.publication.failed',
      );
      expect(failure.attrs['failure_category'], 'recovery_required');
      expect(records.toString(), isNot(contains('original-config-marker')));
    },
  );

  test(
    'unprovable configuration rollback records a recovery warning',
    () async {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/project').createSync();
      fs
          .file('/project/config.toml')
          .writeAsStringSync('original-config-marker\n');
      final records = <Record>[];
      final log = AppDiagnostics.capturing(records.add, verbosity: 1);
      final io = _FailStagedRename(
        fs,
        target: '/project/config.toml',
        removeQuarantine: true,
      );
      final service = ConfigurationPublicationService(
        fileSystem: fs,
        io: io,
        state: LifecycleStateService(io: io, log: log),
      );

      await expectLater(
        service.publish(
          ConfigurationPublicationRequest(
            context: _context(fs, log),
            targetPath: '/project/config.toml',
            expectedSource: 'original-config-marker\n',
            propose: (_) => 'replacement\n',
          ),
        ),
        throwsA(isA<MambaException>()),
      );

      final events = records
          .map((record) => record.attrs['event'])
          .cast<String>()
          .toList();
      expect(events, contains('configuration.publication.rollback_started'));
      expect(
        events,
        isNot(contains('configuration.publication.rollback_completed')),
      );
      expect(events, contains('configuration.publication.recovery_required'));
      final recovery = records.singleWhere(
        (record) =>
            record.attrs['event'] ==
            'configuration.publication.recovery_required',
      );
      expect(recovery.attrs['failure_category'], 'recovery_required');
      expect(recovery.attrs['transaction_id'], isA<String>());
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
