@Tags(['host-integration'])
library;

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/plugin_scaffold.dart';
import 'package:file/file.dart';
import 'package:file/local.dart';
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:test/test.dart';

void main() {
  test(
    'constructor filesystem is forwarded to both default collaborator services',
    () async {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/sandbox/project').createSync(recursive: true);
      fs.currentDirectory = '/sandbox/project';
      const localFs = LocalFileSystem();
      final recordingFs = _RecordingLocalFileSystem();
      final temp = localFs.systemTempDirectory.createTempSync(
        'plugin-scaffold-forwarding-',
      );
      addTearDown(() {
        if (temp.existsSync()) temp.deleteSync(recursive: true);
      });
      // The destination must be link-free; on macOS system temp lives under
      // the /var -> /private/var link.
      final resolvedTempPath = temp.resolveSymbolicLinksSync();
      final executor = createExecutor(
        fileSystem: fs,
        pluginScaffold: PluginScaffoldCommand(fileSystem: recordingFs),
      ).fake();

      final result = await executor.execute([
        'plugin',
        'scaffold',
        'demo',
        '--target',
        'generic',
        '--no-interactive',
        '--skill',
        'alpha',
        '--parent',
        resolvedTempPath,
      ]);

      expect(
        result,
        isA<MambaSuccessResult>().having(
          (value) => value.exitCode,
          'exit code',
          0,
        ),
        reason: result is MambaFailureResult ? result.message : null,
      );
      // Setup performs the parent and occupancy checks; publication performs
      // further staged/published tree type checks. Both must use the injected
      // filesystem rather than silently falling back to LocalFileSystem.
      expect(recordingFs.typeChecks, greaterThan(2));
    },
  );
}

final class _RecordingLocalFileSystem extends ForwardingFileSystem {
  _RecordingLocalFileSystem() : super(const LocalFileSystem());

  var typeChecks = 0;

  @override
  FileSystemEntityType typeSync(String path, {bool followLinks = true}) {
    typeChecks++;
    return super.typeSync(path, followLinks: followLinks);
  }
}
