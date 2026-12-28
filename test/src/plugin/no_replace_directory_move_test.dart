@Tags(['host-integration'])
library;

import 'dart:io';

import 'package:agent_resource/src/plugin/no_replace_directory_move.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/trusted_temp.dart';

/// Writes [files] (relative path to content) under [root].
void _writeTree(String root, Map<String, String> files) {
  for (final entry in files.entries) {
    final path = p.joinAll(<String>[root, ...entry.key.split('/')]);
    File(path).createSync(recursive: true);
    File(path).writeAsStringSync(entry.value);
  }
}

Map<String, String> _tree(String root) {
  final result = <String, String>{};
  for (final entity in Directory(root).listSync(recursive: true)) {
    if (entity is File) {
      result[p.relative(entity.path, from: root).replaceAll('\\', '/')] = entity
          .readAsStringSync();
    }
  }
  return result;
}

void main() {
  const move = NativeNoReplaceDirectoryMove();

  group('NativeNoReplaceDirectoryMove', () {
    test('moves a complete directory tree to an absent destination', () async {
      final sandbox = Directory(await createTrustedTempPath('plugin-move-'));
      try {
        final source = p.join(sandbox.path, 'staged');
        final destination = p.join(sandbox.path, 'published');
        _writeTree(source, <String, String>{
          'plugin.json': '{"name":"demo"}\n',
          'skills/reviewer/SKILL.md': '# Reviewer\n',
          'skills/reviewer/references/api.md': '# API\n',
        });

        move.move(source, destination);

        expect(Directory(source).existsSync(), isFalse);
        expect(_tree(destination), <String, String>{
          'plugin.json': '{"name":"demo"}\n',
          'skills/reviewer/SKILL.md': '# Reviewer\n',
          'skills/reviewer/references/api.md': '# API\n',
        });
      } finally {
        await sandbox.delete(recursive: true);
      }
    });

    test(
      'refuses an existing file destination and leaves it byte-identical',
      () async {
        final sandbox = Directory(
          await createTrustedTempPath('plugin-move-occupied-'),
        );
        try {
          final source = p.join(sandbox.path, 'staged');
          final destination = p.join(sandbox.path, 'published');
          _writeTree(source, <String, String>{'plugin.json': '{}\n'});
          File(destination).writeAsStringSync('occupant bytes');

          expect(
            () => move.move(source, destination),
            throwsA(
              isA<NoReplaceMoveException>().having(
                (error) => error.refusal,
                'refusal',
                NoReplaceMoveRefusal.occupied,
              ),
            ),
          );
          expect(File(destination).readAsStringSync(), 'occupant bytes');
          // The source staging is left for the caller to clean up.
          expect(Directory(source).existsSync(), isTrue);
        } finally {
          await sandbox.delete(recursive: true);
        }
      },
    );

    test('refuses an existing empty directory destination', () async {
      final sandbox = Directory(
        await createTrustedTempPath('plugin-move-emptydir-'),
      );
      try {
        final source = p.join(sandbox.path, 'staged');
        final destination = p.join(sandbox.path, 'published');
        _writeTree(source, <String, String>{'plugin.json': '{}\n'});
        Directory(destination).createSync();

        expect(
          () => move.move(source, destination),
          throwsA(
            isA<NoReplaceMoveException>().having(
              (error) => error.refusal,
              'refusal',
              NoReplaceMoveRefusal.occupied,
            ),
          ),
        );
        expect(Directory(destination).existsSync(), isTrue);
        expect(Directory(destination).listSync(), isEmpty);
        expect(Directory(source).existsSync(), isTrue);
      } finally {
        await sandbox.delete(recursive: true);
      }
    });

    test(
      'refuses a linked destination and leaves the occupant untouched',
      () async {
        final sandbox = Directory(
          await createTrustedTempPath('plugin-move-link-'),
        );
        try {
          final source = p.join(sandbox.path, 'staged');
          final target = p.join(sandbox.path, 'target');
          final destination = p.join(sandbox.path, 'published');
          _writeTree(source, <String, String>{'plugin.json': '{}\n'});
          Directory(target).createSync();
          File(p.join(target, 'keep.txt')).writeAsStringSync('keep');
          try {
            Link(destination).createSync(target);
          } on FileSystemException {
            markTestSkipped('the host cannot create directory links');
            return;
          }

          expect(
            () => move.move(source, destination),
            throwsA(isA<NoReplaceMoveException>()),
          );
          expect(File(p.join(target, 'keep.txt')).readAsStringSync(), 'keep');
          expect(Directory(source).existsSync(), isTrue);
        } finally {
          await sandbox.delete(recursive: true);
        }
      },
    );

    test('refuses a source that is not a directory', () async {
      final sandbox = Directory(
        await createTrustedTempPath('plugin-move-source-'),
      );
      try {
        final source = p.join(sandbox.path, 'staged');
        final destination = p.join(sandbox.path, 'published');
        File(source).writeAsStringSync('not a directory');

        expect(
          () => move.move(source, destination),
          throwsA(isA<NoReplaceMoveException>()),
        );
        expect(File(source).readAsStringSync(), 'not a directory');
        expect(File(destination).existsSync(), isFalse);
      } finally {
        await sandbox.delete(recursive: true);
      }
    });

    test('refuses when the destination parent does not exist', () async {
      final sandbox = Directory(
        await createTrustedTempPath('plugin-move-parent-'),
      );
      try {
        final source = p.join(sandbox.path, 'staged');
        final destination = p.join(sandbox.path, 'missing', 'published');
        _writeTree(source, <String, String>{'plugin.json': '{}\n'});

        expect(
          () => move.move(source, destination),
          throwsA(isA<NoReplaceMoveException>()),
        );
        expect(Directory(source).existsSync(), isTrue);
      } finally {
        await sandbox.delete(recursive: true);
      }
    });
  });
}
