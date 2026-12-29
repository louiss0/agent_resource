// ignore_for_file: unused_element
@Tags(['host-integration'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/agent_resource.dart';
import 'package:file/file.dart' as f;
import 'package:file/local.dart';
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import 'support/trusted_temp.dart';

import 'support/compiled_cli_test_support.dart';
import 'support/process_test_support.dart';

const _markerLimit = 1048576;

f.FileSystem get _fs =>
    Zone.current[#fs] as f.FileSystem? ?? const LocalFileSystem();
path.Context get p => _fs.path;
Future<T> _withDirectory<T>(Future<T> Function(f.Directory root) body) async {
  final fs = MemoryFileSystem.test(style: FileSystemStyle.posix);
  final root = fs.directory('/sandbox')..createSync();
  fs.currentDirectory = root;
  return runZoned(() => body(root), zoneValues: {#fs: fs});
}

Future<T> _withLocalDirectory<T>(
  Future<T> Function(f.Directory root) body,
) async {
  const fs = LocalFileSystem();
  final root = fs.directory(
    await createTrustedTempPath('agent-resource-inspect-'),
  );
  try {
    return await runZoned(() => body(root), zoneValues: {#fs: fs});
  } finally {
    await root.delete(recursive: true);
  }
}

f.Directory _selected(f.Directory root, [String name = 'skill']) =>
    _fs.directory(p.join(root.path, name))..createSync(recursive: true);

Future<MambaExecutionResult> _execute(
  List<String> arguments, {
  Executor? executor,
}) => (executor ?? createExecutor(fileSystem: _fs)).fake().execute([
  'skill',
  'inspect',
  '--content',
  ...arguments,
]);

MambaSuccessResult _expectSuccess(MambaExecutionResult result) {
  expect(
    result,
    isA<MambaSuccessResult>()
        .having((value) => value.exitCode, 'exit code', 0)
        .having((value) => value.output, 'output', isNotNull),
  );
  return result as MambaSuccessResult;
}

MambaFailureResult _expectFailure(
  MambaExecutionResult result, {
  required MambaExecutionPhase phase,
  required Matcher diagnostic,
}) {
  expect(
    result,
    isA<MambaFailureResult>()
        .having((value) => value.exitCode, 'exit code', isNonZero)
        .having((value) => value.message, 'message', diagnostic)
        .having((value) => value.output, 'output', isNull)
        .having((value) => value.error.phase, 'phase', phase)
        .having((value) => value.error.commandPath, 'command path', [
          'agent_resource',
          'skill',
          'inspect',
        ]),
  );
  return result as MambaFailureResult;
}

Map<String, Object?> _inspection(MambaSuccessResult result) {
  final decoded = jsonDecode(result.output!);
  expect(decoded, isA<Map<Object?, Object?>>());
  final value = Map<String, Object?>.from(decoded as Map<Object?, Object?>);
  expect(value.keys.toSet(), {'path', 'hasSkillFile', 'content'});
  expect(value['path'], isA<String>());
  expect(value['hasSkillFile'], isA<bool>());
  expect(value['content'], anyOf(isNull, isA<String>()));
  return value;
}

String _absoluteLexical(String value) =>
    p.normalize(_fs.directory(value).absolute.path);

Map<String, String> _snapshot(f.Directory root) {
  final entries = <String, String>{};

  void visit(f.Directory directory) {
    for (final entity in directory.listSync(followLinks: false)) {
      final relative = p.relative(entity.path, from: root.path);
      final type = _fs.typeSync(entity.path, followLinks: false);
      entries[relative] = switch (type) {
        FileSystemEntityType.directory => 'directory',
        FileSystemEntityType.file =>
          'file:${base64Encode(_fs.file(entity.path).readAsBytesSync())}',
        FileSystemEntityType.link =>
          'link:${_fs.link(entity.path).targetSync()}',
        FileSystemEntityType.notFound => 'not-found',
        _ => 'other',
      };
      if (type == FileSystemEntityType.directory) {
        visit(_fs.directory(entity.path));
      }
    }
  }

  visit(root);
  final keys = entries.keys.toList()..sort();
  return <String, String>{for (final key in keys) key: entries[key]!};
}

Future<bool> _tryCreateLink(String link, String target) async {
  try {
    await _fs.link(link).create(target);
    return true;
  } on FileSystemException {
    return false;
  } on UnsupportedError {
    return false;
  }
}

Future<CliProcessResult> _runProduction(
  f.Directory workingDirectory,
  List<String> arguments,
) async {
  final cli = await productionCliArtifact();
  return runDartScript(
    script: cli.entrypoint,
    packageConfig: cli.packageConfig,
    arguments: arguments,
    workingDirectory: workingDirectory,
    environment: isolatedEnvironment(workingDirectory),
  );
}

void main() {
  group('skill inspect host integration', () {
    test(
      'permission-denied lookup fails instead of appearing markerless',
      () async {
        if (Platform.isWindows) {
          markTestSkipped(
            'portable permission setup is unavailable on Windows',
          );
          return;
        }
        await _withLocalDirectory((root) async {
          _fs.file(p.join(root.path, 'SKILL.md')).writeAsStringSync('content');
          final changed = await Process.run('chmod', ['000', root.path]);
          if (changed.exitCode != 0) {
            markTestSkipped('chmod is unavailable');
            return;
          }
          try {
            try {
              root.listSync();
              markTestSkipped('the host did not enforce directory permissions');
              return;
            } on FileSystemException {
              // Permission denial is available for this regression check.
            }
            _expectFailure(
              await _execute(['--skill', root.path]),
              phase: MambaExecutionPhase.run,
              diagnostic: isNotEmpty,
            );
          } finally {
            await Process.run('chmod', ['700', root.path]);
          }
        });
      },
    );
    test('accepts a directory link as the explicitly selected root', () async {
      await _withLocalDirectory((parent) async {
        final target = _fs.directory(p.join(parent.path, 'target'))
          ..createSync(recursive: true);
        final alias = p.join(parent.path, 'alias');
        _fs
            .file(p.join(target.path, 'SKILL.md'))
            .writeAsStringSync('linked root');
        if (!await _tryCreateLink(alias, target.path)) {
          markTestSkipped('directory symlink creation is unavailable');
          return;
        }
        final value = _inspection(
          _expectSuccess(await _execute(['--skill', alias])),
        );
        expect(value, {
          'path': _absoluteLexical(alias),
          'hasSkillFile': true,
          'content': 'linked root',
        });
      });
    });
    test('does not traverse a nested link cycle', () async {
      await _withLocalDirectory((root) async {
        final nested = _fs.directory(p.join(root.path, 'nested'))..createSync();
        if (!await _tryCreateLink(p.join(nested.path, 'loop'), root.path)) {
          markTestSkipped('directory symlink creation is unavailable');
          return;
        }
        final value = _inspection(
          _expectSuccess(await _execute(['--skill', root.path])),
        );
        expect(value['hasSkillFile'], isFalse);
        expect(value['content'], isNull);
      });
    });
    test('excludes a linked marker without reading its target', () async {
      await _withLocalDirectory((root) async {
        final selected = _selected(root, 'selected');
        final target = _fs.file(p.join(root.path, 'external-marker.md'))
          ..writeAsBytesSync([0xff, 0xfe, 0x80]);
        final link = p.join(selected.path, 'SKILL.md');
        if (!await _tryCreateLink(link, target.path)) {
          markTestSkipped('file symlink creation is unavailable');
          return;
        }
        final before = target.readAsBytesSync();
        final value = _inspection(
          _expectSuccess(await _execute(['--skill', selected.path])),
        );
        expect(value['hasSkillFile'], isFalse);
        expect(value['content'], isNull);
        expect(target.readAsBytesSync(), before);
      });
    });
  });
}
