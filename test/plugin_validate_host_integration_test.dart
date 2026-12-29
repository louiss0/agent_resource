@Tags(['host-integration'])
library;

import 'dart:io';

import 'package:agent_resource/agent_resource.dart';
import 'package:file/local.dart';
import 'package:mamba/executor.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/trusted_temp.dart';

void main() {
  late String sandbox;
  late LocalFileSystem localFs;
  late MambaExecutor<MambaExecutionResult> localExecutor;

  setUp(() {
    sandbox = createTrustedTempPathSync('plugin_validate_cli_');
    localFs = const LocalFileSystem();
    localExecutor = createExecutor(fileSystem: localFs).fake();
  });

  tearDown(() {
    Directory(sandbox).deleteSync(recursive: true);
  });

  test('a linked package root is a usage refusal, not a verdict', () async {
    final target = p.join(sandbox, 'real-package');
    Directory(target).createSync();
    File(p.join(target, 'plugin.json'))
        .writeAsStringSync('{"name": "demo-plugin"}');
    final alias = p.join(sandbox, 'linked-package');
    Link(alias).createSync(target);

    final result = await localExecutor.execute(['plugin', 'validate', alias]);

    expect(result, isA<MambaFailureResult>());
    final failure = result as MambaFailureResult;
    expect(failure.exitCode, 1, reason: failure.message);
    expect(failure.message, contains('link'));
  });
}
