import 'dart:convert';

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/src/resource_lifecycle_boundaries.dart';
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:test/test.dart';

void main() {
  Executor executor() => createExecutor(
    fileSystem: MemoryFileSystem.test(style: FileSystemStyle.posix),
  );

  Future<String> output(List<String> args) async {
    final result = await executor().fake().execute(args);
    expect(result, isA<MambaSuccessResult>(), reason: args.join(' '));
    return (result as MambaSuccessResult).output ?? '';
  }

  group('agent_resource support', () {
    test('prints the full matrix in text', () async {
      final text = await output(<String>['support']);
      for (final resource in BoundaryResource.values) {
        expect(text, contains('${resource.wireName}:'), reason: resource.name);
      }
      expect(text, contains('install: supported (pack install)'));
      expect(text, contains('install: deferred'));
      expect(text, contains('Pack-installed Prompts live under Skill'));
      expect(text, contains('one-shot publication'));
    });

    test('prints the versioned JSON envelope', () async {
      final decoded = jsonDecode(
        await output(<String>['support', '--format', 'json']),
      ) as Map<String, Object?>;
      expect(decoded['schemaVersion'], 1);
      expect(decoded['command'], 'support');
      expect(decoded['outcome'], 'reported');
      final resources = decoded['resources'] as Map<String, Object?>;
      final prompt = resources['prompt'] as Map<String, Object?>;
      final operations = prompt['operations'] as Map<String, Object?>;
      final install = operations['install'] as Map<String, Object?>;
      expect(install['status'], 'supported');
      expect(install['command'], 'pack install');
      expect(
        (prompt['notes'] as List).join(' '),
        contains('direct `prompt install` is deferred'),
      );
      final skill = resources['skill'] as Map<String, Object?>;
      final skillInstall =
          (skill['operations'] as Map<String, Object?>)['install']
              as Map<String, Object?>;
      expect(skillInstall['status'], 'supported');
      expect(skillInstall['command'], 'pack install');
    });

    test('rejects an undeclared option value', () async {
      final result = await executor().fake().execute(<String>[
        'support',
        '--format',
        'yaml',
      ]);
      expect(result, isNot(isA<MambaSuccessResult>()));
    });
  });

  group('resource group help states its general purpose', () {
    for (final resource in BoundaryResource.values) {
      test(
        '${resource.wireName} help is user-focused prose, not machinery',
        () async {
          final text = await output(<String>[resource.wireName, '--help']);
          expect(
            text,
            isNot(contains('Lifecycle boundaries:')),
            reason: resource.name,
          );
          expect(text, isNot(contains('deferred')), reason: resource.name);
        },
      );
    }

    test(
      'skill help explains what skills are and what the group does',
      () async {
        final text = await output(<String>['skill', '--help']);
        expect(text, contains('reusable instruction packages'));
        expect(text, contains('agent_resource support'));
      },
    );

    test('prompt help explains the explicit-invocation purpose', () async {
      final text = await output(<String>['prompt', '--help']);
      expect(text, contains('invoke explicitly'));
    });

    test('mcp help explains what registrations connect', () async {
      final text = await output(<String>['mcp', '--help']);
      expect(text, contains('external tool and data servers'));
    });
  });
}
