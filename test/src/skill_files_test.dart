import 'dart:io';

import 'package:agent_resource/src/skill_files.dart';
import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('createStagingDirectory', () {
    test('creates a distinct directory on every call', () {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);

      final first = createStagingDirectorySync('staging-', fs: fs);
      final second = createStagingDirectorySync('staging-', fs: fs);

      expect(fs.path.equals(first.path, second.path), isFalse);
      expect(first.existsSync(), isTrue);
      expect(second.existsSync(), isTrue);
    });

    test('an ordinary temporary root keeps its own path', () {
      final fs = MemoryFileSystem(style: FileSystemStyle.posix);

      final staged = createStagingDirectorySync('staging-', fs: fs);

      expect(staged.path, startsWith(fs.systemTempDirectory.path));
      expect(staged.existsSync(), isTrue);
    });
  });

  group('skillEntityType', () {
    test(
      'absence confirmation in a crowded parent stays within the probe budget',
      () async {
        final windows = Platform.isWindows;
        final fs = _FreshContextFileSystem(
          MemoryFileSystem.test(
            style: windows ? FileSystemStyle.windows : FileSystemStyle.posix,
          ),
        );
        final parent = windows ? r'C:\parent' : '/parent';
        fs.directory(parent).createSync(recursive: true);
        for (var index = 0; index < 5000; index++) {
          fs.file(p.join(parent, 'entry-$index')).writeAsStringSync('entry');
        }
        final target = p.join(parent, '.git');

        final asyncWatch = Stopwatch()..start();
        final asyncType = await skillEntityTypeAsync(
          target,
          followLinks: false,
          fs: fs,
        );
        final asyncElapsed = asyncWatch.elapsedMilliseconds;
        final syncWatch = Stopwatch()..start();
        final syncType = skillEntityType(target, followLinks: false, fs: fs);
        final syncElapsed = syncWatch.elapsedMilliseconds;

        expect(asyncType, FileSystemEntityType.notFound);
        expect(syncType, FileSystemEntityType.notFound);
        expect(
          asyncElapsed,
          lessThan(250),
          reason: 'async absence confirmation took ${asyncElapsed}ms',
        );
        expect(
          syncElapsed,
          lessThan(250),
          reason: 'sync absence confirmation took ${syncElapsed}ms',
        );
      },
    );
  });
}

final class _FreshContextFileSystem extends ForwardingFileSystem {
  _FreshContextFileSystem(super.delegate);

  @override
  p.Context get path => p.Context();
}
