import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:agent_resource/src/lifecycle/management_documents.dart';
import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

final class _RenameCountingIO extends LifecycleIO {
  _RenameCountingIO(FileSystem fs) : super(fs: fs);
  var renames = 0;
  var writes = 0;

  @override
  void rename(String source, String destination) {
    renames++;
    super.rename(source, destination);
  }

  @override
  void write(String path, List<int> bytes) {
    writes++;
    super.write(path, bytes);
  }
}

void main() {
  late MemoryFileSystem fs;
  late ManagementDocuments documents;
  var counter = 0;

  String sandbox() {
    counter++;
    return '/tmp/management-documents-$counter';
  }

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    documents = ManagementDocuments(LifecycleIO(fs: fs));
  });

  group('ManagementDocuments.write/read', () {
    test('round-trips one JSON document', () {
      final root = sandbox();
      final path = '$root/ledger/installations.json';
      final document = <String, Object?>{
        'schemaVersion': 1,
        'installations': <Object?>[],
      };
      documents.write(path, document);
      expect(documents.read(path), document);
    });

    test('write is atomic: one rename and no temporary files remain', () {
      final root = sandbox();
      final io = _RenameCountingIO(fs);
      final counted = ManagementDocuments(io);
      final path = '$root/state/installations.json';
      counted.write(path, <String, Object?>{'schemaVersion': 1});
      expect(io.renames, 1);
      final entries = fs
          .directory('$root/state')
          .listSync()
          .map((entry) => entry.path)
          .toList();
      expect(entries, hasLength(1));
      expect(entries.single, endsWith('installations.json'));
      expect(entries.single, isNot(contains('.tmp')));
    });

    test('write replaces an existing document atomically', () {
      final root = sandbox();
      final path = '$root/state/installations.json';
      documents.write(path, <String, Object?>{'version': 1});
      documents.write(path, <String, Object?>{'version': 2});
      expect(documents.read(path), <String, Object?>{'version': 2});
    });

    test('write refuses a document over the 8 MiB cap', () {
      final root = sandbox();
      final path = '$root/state/huge.json';
      final oversized = <String, Object?>{
        'payload': 'a' * (maxManagementDocumentBytes + 1),
      };
      expect(
        () => documents.write(path, oversized),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exitCode',
            3,
          ),
        ),
      );
      expect(fs.file(path).existsSync(), isFalse);
    });

    test('read refuses a document over the 8 MiB cap', () {
      final root = sandbox();
      final path = '$root/state/huge.json';
      fs.file(path)
        ..createSync(recursive: true)
        ..writeAsStringSync(' ' * (maxManagementDocumentBytes + 1));
      expect(
        () => documents.read(path),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exitCode',
            3,
          ),
        ),
      );
    });

    test('read refuses malformed JSON with exit code 4', () {
      final root = sandbox();
      final path = '$root/state/broken.json';
      fs.file(path)
        ..createSync(recursive: true)
        ..writeAsStringSync('{not json');
      expect(
        () => documents.read(path),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exitCode',
            4,
          ),
        ),
      );
    });

    test('write creates the parent directory', () {
      final root = sandbox();
      final path = '$root/deeply/nested/dir/doc.json';
      documents.write(path, <String, Object?>{'a': 1});
      expect(fs.directory(fs.path.dirname(path)).existsSync(), isTrue);
    });
  });

  group('ManagementDocuments.writeProtectedDocument', () {
    test('writes without any rename (deliberately non-atomic)', () {
      final root = sandbox();
      final io = _RenameCountingIO(fs);
      final counted = ManagementDocuments(io);
      final path = '$root/evidence/document.json';
      counted.writeProtectedDocument(path, utf8.encode('{"a":1}'));
      expect(io.renames, 0);
      expect(io.writes, 1);
      expect(fs.file(path).readAsStringSync(), '{"a":1}');
    });

    test('replaces the same document in place', () {
      final root = sandbox();
      final path = '$root/evidence/document.json';
      documents.writeProtectedDocument(path, utf8.encode('first'));
      documents.writeProtectedDocument(path, utf8.encode('second'));
      expect(fs.file(path).readAsStringSync(), 'second');
    });

    test('refuses bytes over the 8 MiB cap', () {
      final root = sandbox();
      final path = '$root/evidence/document.json';
      expect(
        () => documents.writeProtectedDocument(
          path,
          List<int>.filled(maxManagementDocumentBytes + 1, 97),
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exitCode',
            3,
          ),
        ),
      );
    });
  });

  group('management metadata budget zone', () {
    test('charges accumulate against the zone budget', () {
      final budget = MetadataBudget();
      runZoned(
        () {
          chargeManagementBytes(1024, Zone.current);
          chargeManagementBytes(1024, Zone.current);
        },
        zoneValues: <Object, Object?>{metadataBudgetZone: budget},
      );
      expect(budget.bytes, 2048);
    });

    test('charging without a budget zone is a no-op', () {
      expect(() => chargeManagementBytes(1024, Zone.current), returnsNormally);
    });

    test('exceeding the 64 MiB aggregate budget throws exit code 3', () {
      expect(
        () => runZoned(
          () {
            for (var i = 0; i <= 64; i++) {
              chargeManagementBytes(1024 * 1024, Zone.current);
            }
          },
          zoneValues: <Object, Object?>{metadataBudgetZone: MetadataBudget()},
        ),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exitCode',
            3,
          ),
        ),
      );
    });

    test('reads and writes charge the zone budget', () {
      final root = sandbox();
      final budget = MetadataBudget();
      final path = '$root/state/doc.json';
      runZoned(
        () {
          documents.write(path, <String, Object?>{'a': 1});
          documents.read(path);
        },
        zoneValues: <Object, Object?>{metadataBudgetZone: budget},
      );
      expect(budget.bytes, greaterThan(0));
    });
  });

  group('ManagementDocuments.protectDirectory', () {
    test('creates the directory on a non-local file system', () {
      final root = sandbox();
      final path = '$root/private';
      documents.protectDirectory(path);
      expect(fs.directory(path).existsSync(), isTrue);
    });

    test('refuses when the path is occupied by a file', () {
      final root = sandbox();
      final path = '$root/private';
      fs.file(path).createSync(recursive: true);
      expect(
        () => documents.protectDirectory(path),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exitCode',
            4,
          ),
        ),
      );
    });
  });

  group('ManagementDocuments.newId', () {
    test('produces a prefixed 32-digit hex identifier', () {
      final id = ManagementDocuments.newId('tmp');
      expect(id, matches(RegExp('^tmp_[a-f0-9]{32}\$')));
    });

    test('identifiers are unique', () {
      final ids = List.generate(100, (_) => ManagementDocuments.newId('ins'));
      expect(ids.toSet(), hasLength(100));
    });
  });

  group('ManagementDocuments.requireAbsent', () {
    test('passes for a missing path', () {
      expect(() => documents.requireAbsent(sandbox()), returnsNormally);
    });

    test('refuses an occupied path with exit code 4', () {
      final root = sandbox();
      fs.file(root).createSync(recursive: true);
      expect(
        () => documents.requireAbsent(root),
        throwsA(
          isA<MambaException>().having(
            (error) => error.exitCode,
            'exitCode',
            4,
          ),
        ),
      );
    });
  });

  group('management document module boundaries', () {
    test('management_documents never imports the lifecycle engine', () {
      final source = io.File(
        'lib/src/lifecycle/management_documents.dart',
      ).readAsStringSync();
      final offenders = <String>[];
      for (final line in source.split('\n')) {
        final trimmed = line.trim();
        if (!trimmed.startsWith('import ') &&
            !trimmed.startsWith('export ')) {
          continue;
        }
        if (trimmed.contains('lifecycle_state_service') ||
            trimmed.contains('lifecycle_canonical') ||
            trimmed.contains('route_migration_service')) {
          offenders.add(trimmed);
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            'the management-document primitives must stay importable without '
            'the lifecycle facade so the store modules cannot become '
            'circular',
      );
    });
  });
}
