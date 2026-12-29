// ignore_for_file: unused_element
@Tags(['host-integration'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/agent_resource.dart';
import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as f;
import 'package:file/local.dart';
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import 'support/trusted_temp.dart';

import 'support/compiled_cli_test_support.dart';
import 'support/process_test_support.dart';

const _definitionSizeLimit = 1048576; // 1 MiB
const _frontmatterSizeLimit = 65536; // 64 KiB
const _requestSizeLimit = 8388608; // 8 MiB

const _claudeProfile = 'claude-agent-native-v1';
const _codexProfile = 'codex-agent-native-v1';
const _piProfile = 'pi-agent-common-v1';

const _piTools = 'read, grep, find, ls';
const _model = 'kimi-coding/k3';

const _sentinel = 'SENTINEL-INSTRUCTION-7f3b9a keep me private.';
const _claudeBody =
    '$_sentinel\nLine two keeps trailing spaces   \nFinal line.\n';
const _codexSentinel = 'SENTINEL-CODEX-1c4d8e keep me private.';
const _piSentinel = 'SENTINEL-PI-5b2f70 keep me private.';
const _boundSentinel = 'SENTINEL-BOUND-9a06c3 keep me private.';
const _decoySentinel = 'SENTINEL-DECOY-4e71b8 never selected.';
const _secretToken = 'SECRET-TOKEN-9z41';
const _secretUnknown = 'SECRET-UNKNOWN-VALUE-6d02';
const _bundledSecret = 'SECRET-BUNDLED-8f24 never reported.';
const _ambientClaudeSentinel = 'SENTINEL-AMBIENT-CLAUDE-61c0 never read.';
const _ambientCodexSentinel = 'SENTINEL-AMBIENT-CODEX-a255 never read.';
const _ambientPiSentinel = 'SENTINEL-AMBIENT-PI-d38e never read.';
const _ambientHomeSentinel = 'SENTINEL-AMBIENT-HOME-e7a1 never read.';

f.FileSystem get _fs =>
    Zone.current[#fs] as f.FileSystem? ?? const LocalFileSystem();
path.Context get p => _fs.path;
String _absoluteLexical(String value) =>
    p.normalize(_fs.directory(value).absolute.path);

// ---------------------------------------------------------------------------
// Fixture builders
// ---------------------------------------------------------------------------

String _claudeDefinition({
  String? name = 'reviewer',
  String? description = 'Reviews code.',
  String extra = '',
  String body = _claudeBody,
}) {
  final buffer = StringBuffer('---\n');
  if (name != null) buffer.write('name: $name\n');
  if (description != null) buffer.write('description: $description\n');
  buffer.write(extra);
  buffer.write('---\n');
  buffer.write(body);
  return buffer.toString();
}

String _piDefinition({
  String? name = 'worker',
  String? description = 'Works on tasks.',
  String? model = _model,
  String? tools = _piTools,
  String extra = '',
  String body = '$_piSentinel\n',
}) {
  final buffer = StringBuffer('---\n');
  if (name != null) buffer.write('name: $name\n');
  if (description != null) buffer.write('description: $description\n');
  if (model != null) buffer.write('model: $model\n');
  if (tools != null) buffer.write('tools: $tools\n');
  buffer.write(extra);
  buffer.write('---\n');
  buffer.write(body);
  return buffer.toString();
}

String _codexDefinition({
  String? name = 'reviewer',
  String? description = 'Reviews code.',
  String? instructions = _codexSentinel,
  String extra = '',
}) {
  final buffer = StringBuffer();
  if (name != null) buffer.write('name = "$name"\n');
  if (description != null) buffer.write('description = "$description"\n');
  if (instructions != null) {
    buffer.write('developer_instructions = "$instructions"\n');
  }
  buffer.write(extra);
  return buffer.toString();
}

const _boundConfig = '''
[agents.reviewer]
description = "Reviews code from the declaration."
config_file = "agents/reviewer.toml"
''';

const _boundRole =
    '''
description = "Reviews code from the file."
developer_instructions = "$_boundSentinel"
''';

f.File _write(f.Directory sandbox, String relativePath, String content) {
  final file = _fs.file(p.join(sandbox.path, relativePath));
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(content);
  return file;
}

f.File _writeBytes(f.Directory sandbox, String relativePath, List<int> bytes) {
  final file = _fs.file(p.join(sandbox.path, relativePath));
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes);
  return file;
}

({f.File config, f.File role}) _writeBound(
  f.Directory sandbox, {
  String configToml = _boundConfig,
  String roleToml = _boundRole,
}) {
  return (
    config: _write(sandbox, p.join('.codex', 'config.toml'), configToml),
    role: _write(
      sandbox,
      p.join('.codex', 'agents', 'reviewer.toml'),
      roleToml,
    ),
  );
}

String _requestEnvelope({
  String operation = 'inspect',
  Object? schemaVersion = 1,
  String kind = 'codex-role',
  String configFile = '.codex/config.toml',
  String roleKey = 'reviewer',
  Object? workingDirectory = './',
  Map<String, Object?> extraEnvelope = const {},
}) {
  final envelope = <String, Object?>{
    'schemaVersion': schemaVersion,
    'operation': operation,
    'source': <String, Object?>{
      'kind': kind,
      'configFile': configFile,
      'roleKey': roleKey,
    },
    'context': <String, Object?>{'workingDirectory': workingDirectory},
    ...extraEnvelope,
  };
  return jsonEncode(envelope);
}

f.File _writeRequest(f.Directory sandbox, {String? raw, String? operation}) =>
    _write(
      sandbox,
      'request.json',
      raw ?? _requestEnvelope(operation: operation ?? 'inspect'),
    );

/// A valid Claude definition whose frontmatter content (the bytes between the
/// standalone delimiter lines) is exactly [bytes] bytes long.
String _claudeWithFrontmatterBytes(int bytes) {
  const header = 'name: sized\ndescription: sized\n#';
  final filler = bytes - utf8.encode(header).length - 1;
  if (filler < 0) throw ArgumentError.value(bytes, 'bytes');
  return '---\n$header${'x' * filler}\n---\nBody.\n';
}

/// A valid Claude definition whose total file size is exactly [bytes].
List<int> _definitionBytes(int bytes, {bool multibyte = false}) {
  final prefix = utf8.encode(_claudeDefinition(body: ''));
  final filler = bytes - prefix.length;
  if (filler < 0) throw ArgumentError.value(bytes, 'bytes');
  final result = <int>[...prefix];
  if (multibyte) {
    for (var i = 0; i < filler ~/ 2; i++) {
      result.addAll(const [0xC3, 0xA9]); // é
    }
    if (filler.isOdd) result.add(0x78);
  } else {
    result.addAll(List<int>.filled(filler, 0x78));
  }
  return result;
}

// ---------------------------------------------------------------------------
// Sandbox and snapshot helpers
// ---------------------------------------------------------------------------

Future<T> _withSandbox<T>(Future<T> Function(f.Directory sandbox) body) async {
  final fs = MemoryFileSystem.test(style: FileSystemStyle.posix);
  final sandbox = fs.directory('/sandbox')..createSync();
  fs.currentDirectory = sandbox;
  return runZoned(() => body(sandbox), zoneValues: {#fs: fs});
}

Future<T> _withLocalSandbox<T>(
  Future<T> Function(f.Directory sandbox) body,
) async {
  const fs = LocalFileSystem();
  final sandbox = fs.directory(
    await createTrustedTempPath('agent-resource-agent-'),
  );
  try {
    return await runZoned(() => body(sandbox), zoneValues: {#fs: fs});
  } finally {
    await sandbox.delete(recursive: true);
  }
}

Map<String, String> _snapshot(f.Directory root) {
  final entries = <String, String>{'.': 'directory'};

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

// ---------------------------------------------------------------------------
// Execution and report helpers
// ---------------------------------------------------------------------------

Future<MambaExecutionResult> _execute(
  List<String> arguments, {
  Executor? executor,
}) => (executor ?? createExecutor(fileSystem: _fs)).fake().execute([
  'agent',
  ...arguments,
]);

Future<MambaExecutionResult> _inspect(
  List<String> arguments, {
  Executor? executor,
}) => _execute(['inspect', ...arguments], executor: executor);

Future<MambaExecutionResult> _validate(
  List<String> arguments, {
  Executor? executor,
}) => _execute(['validate', ...arguments], executor: executor);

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
  required Object exitCode,
  MambaExecutionPhase? phase,
  String? leaf,
}) {
  expect(
    result,
    isA<MambaFailureResult>()
        .having((value) => value.exitCode, 'exit code', exitCode)
        .having((value) => value.message, 'message', isNotEmpty)
        .having((value) => value.output, 'output', isNull),
  );
  final failure = result as MambaFailureResult;
  if (phase != null) {
    expect(failure.error.phase, phase);
  }
  if (leaf != null) {
    expect(failure.error.commandPath, ['agent_resource', 'agent', leaf]);
  }
  return failure;
}

Map<String, Object?> _decodeObject(String text) {
  final decoded = jsonDecode(text);
  expect(decoded, isA<Map<Object?, Object?>>());
  return Map<String, Object?>.from(decoded as Map<Object?, Object?>);
}

Map<String, Object?> _dataOf(Map<String, Object?> report) =>
    Map<String, Object?>.from(report['data']! as Map<Object?, Object?>);

void _expectNotJson(String text) {
  expect(() => jsonDecode(text), throwsFormatException);
}

void _expectEnvelope(
  Map<String, Object?> report, {
  required String command,
  required String outcome,
}) {
  expect(report.keys.toSet(), {
    'schemaVersion',
    'command',
    'outcome',
    'data',
    'diagnostics',
  });
  expect(report['schemaVersion'], 1);
  expect(report['command'], command);
  expect(report['outcome'], outcome);
  expect(report['diagnostics'], isA<List<Object?>>());
  for (final raw in report['diagnostics']! as List<Object?>) {
    expect(raw, isA<Map<Object?, Object?>>());
    final diagnostic = Map<String, Object?>.from(raw! as Map<Object?, Object?>);
    expect(diagnostic.keys.toSet(), {
      'code',
      'category',
      'severity',
      'field',
      'message',
    });
    expect(diagnostic['code'], allOf(isA<String>(), isNotEmpty));
    expect(diagnostic['message'], allOf(isA<String>(), isNotEmpty));
  }

  final data = _dataOf(report);
  expect(data.keys.toSet(), {
    'form',
    'profile',
    'evidence',
    'source',
    'identity',
    'validation',
    'instructions',
    'references',
    'capabilities',
    'parentRequirements',
    if (command == 'agent inspect') 'graph',
    'ready',
  });
  expect(data['form'], allOf(isA<String>(), isNotEmpty));
  expect(data['ready'], isA<bool>());
  final validation = Map<String, Object?>.from(
    data['validation']! as Map<Object?, Object?>,
  );
  expect(validation['status'], anyOf('passed', 'failed', 'incomplete'));
}

void _expectReady(Map<String, Object?> report, {required bool ready}) {
  final data = _dataOf(report);
  final validation = Map<String, Object?>.from(
    data['validation']! as Map<Object?, Object?>,
  );
  expect(data['ready'], ready);
  expect(validation['status'], ready ? 'passed' : 'failed');
}

bool _hasStringValue(Object? node, String needle) {
  if (node is String) return node == needle;
  if (node is Map) {
    return node.values.any((value) => _hasStringValue(value, needle));
  }
  if (node is List) {
    return node.any((value) => _hasStringValue(value, needle));
  }
  return false;
}

List<Map<String, Object?>> _diagnostics(Map<String, Object?> report) =>
    (report['diagnostics']! as List<Object?>)
        .cast<Map<Object?, Object?>>()
        .map((value) => Map<String, Object?>.from(value))
        .toList();

bool _containsToken(String text, String token) =>
    RegExp(r'(?<![A-Za-z0-9_-])' + RegExp.escape(token) + r'(?![A-Za-z0-9_-])')
        .hasMatch(text);

bool _containsCommandEntry(String help, String command) {
  final entry = RegExp('^${RegExp.escape(command)}(?:\\s|\$)');
  return help
      .split(RegExp(r'\r?\n'))
      .any((line) => entry.hasMatch(line.trim()));
}

String _sha256Hex(String text) => sha256.convert(utf8.encode(text)).toString();

// ---------------------------------------------------------------------------
// Production process helpers
// ---------------------------------------------------------------------------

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

// ---------------------------------------------------------------------------
// Suite
// ---------------------------------------------------------------------------

void main() {
  test('a linked selection is refused with status four without reading '
      'its target', () async {
    await _withLocalSandbox((sandbox) async {
      final target = _write(sandbox, 'target.md', _claudeDefinition());
      final link = p.join(sandbox.path, 'linked.md');
      if (!await _tryCreateLink(link, target.path)) {
        markTestSkipped('file symlink creation is unavailable');
        return;
      }
      _expectFailure(
        await _validate([link, '--harness', 'claude']),
        exitCode: 4,
        phase: MambaExecutionPhase.run,
        leaf: 'validate',
      );
    });
  });
  test('an inaccessible definition is an incomplete read when the host '
      'supports chmod', () async {
    if (Platform.isWindows) {
      markTestSkipped(
        'portable unreadable-file setup is unavailable on Windows',
      );
      return;
    }
    await _withLocalSandbox((sandbox) async {
      final file = _write(sandbox, 'agent.md', _claudeDefinition());
      final changed = await Process.run('chmod', ['000', file.path]);
      if (changed.exitCode != 0) {
        markTestSkipped('chmod is unavailable');
        return;
      }
      try {
        _expectFailure(
          await _inspect([file.path, '--harness', 'claude']),
          exitCode: 3,
          phase: MambaExecutionPhase.run,
          leaf: 'inspect',
        );
      } finally {
        await Process.run('chmod', ['600', file.path]);
      }
    });
  });
  test(
    'definitions are closed after success, malformed, and over-cap reads',
    () async {
      await _withLocalSandbox((sandbox) async {
        final file = _write(sandbox, 'agent.md', _claudeDefinition());

        Future<void> expectClosed(String suffix) async {
          final renamed = p.join(sandbox.path, 'agent.md.$suffix');
          await file.rename(renamed);
          await _fs.file(renamed).rename(file.path);
        }

        _expectSuccess(await _validate([file.path, '--harness', 'claude']));
        await expectClosed('after-success');

        file.writeAsBytesSync(<int>[0x2D, 0x2D, 0x2D, 0x0A, 0xFF]);
        _expectFailure(
          await _validate([file.path, '--harness', 'claude']),
          exitCode: 2,
        );
        await expectClosed('after-malformed');

        file.writeAsBytesSync(_definitionBytes(_definitionSizeLimit + 1));
        _expectFailure(
          await _validate([file.path, '--harness', 'claude']),
          exitCode: 3,
        );
        await expectClosed('after-over-cap');
      });
    },
  );
}
