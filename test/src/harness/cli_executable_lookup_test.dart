import 'package:agent_resource/src/harness/cli_executable_lookup.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  group('cliExecutableOnPath', () {
    late fslib.FileSystem fs;

    setUp(() {
      fs = MemoryFileSystem(style: FileSystemStyle.posix);
      fs.directory('/sandbox/bin').createSync(recursive: true);
    });

    test('finds an executable file on PATH', () {
      fs.file('/sandbox/bin/pi').writeAsStringSync('#!/bin/sh\n');
      expect(
        cliExecutableOnPath(
          'pi',
          environment: const {'PATH': '/sandbox/bin'},
          fileSystem: fs,
        ),
        isTrue,
      );
    });

    test('ignores directories and missing files', () {
      fs.directory('/sandbox/bin/pi').createSync();
      expect(
        cliExecutableOnPath(
          'pi',
          environment: const {'PATH': '/sandbox/bin:/sandbox/other'},
          fileSystem: fs,
        ),
        isFalse,
      );
      expect(
        cliExecutableOnPath(
          'pi',
          environment: const {'PATH': ''},
          fileSystem: fs,
        ),
        isFalse,
      );
      expect(
        cliExecutableOnPath(
          'pi',
          environment: const <String, String>{},
          fileSystem: fs,
        ),
        isFalse,
      );
    });

    test('searches each PATH entry in order', () {
      fs.directory('/sandbox/other').createSync();
      fs.file('/sandbox/other/codex').writeAsStringSync('x');
      expect(
        cliExecutableOnPath(
          'codex',
          environment: const {'PATH': '/missing:/sandbox/other'},
          fileSystem: fs,
        ),
        isTrue,
      );
    });

    test('completes bare names through PATHEXT on Windows storage', () {
      final windows = MemoryFileSystem(style: FileSystemStyle.windows);
      windows.directory(r'C:\Tools').createSync(recursive: true);
      windows.file(r'C:\Tools\pi.cmd').writeAsStringSync('@echo off');
      windows.file(r'C:\Tools\claude.exe').writeAsStringSync('MZ');
      expect(
        cliExecutableOnPath(
          'pi',
          environment: const {
            'Path': r'C:\Tools',
            'PATHEXT': '.COM;.EXE;.BAT;.CMD',
          },
          fileSystem: windows,
        ),
        isTrue,
      );
      expect(
        cliExecutableOnPath(
          'claude',
          environment: const {
            'PATH': r'C:\Tools',
            'PATHEXT': '.EXE;.BAT;.CMD;.COM',
          },
          fileSystem: windows,
        ),
        isTrue,
      );
      expect(
        cliExecutableOnPath(
          'missing',
          environment: const {'PATH': r'C:\Tools', 'PATHEXT': '.EXE;.CMD'},
          fileSystem: windows,
        ),
        isFalse,
      );
    });

    test('an explicit extension is not completed again', () {
      final windows = MemoryFileSystem(style: FileSystemStyle.windows);
      windows.directory(r'C:\Tools').createSync(recursive: true);
      windows.file(r'C:\Tools\pi.exe.config').writeAsStringSync('x');
      expect(
        cliExecutableOnPath(
          'pi.exe',
          environment: const {'PATH': r'C:\Tools', 'PATHEXT': '.EXE;.CMD'},
          fileSystem: windows,
        ),
        isFalse,
      );
    });
  });
}
