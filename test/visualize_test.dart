import 'dart:convert';

import 'package:agent_resource/agent_resource.dart';
import 'package:file/memory.dart';
import 'package:mamba/executor.dart';
import 'package:test/test.dart';

void main() {
  late MemoryFileSystem fs;

  setUp(() {
    fs = MemoryFileSystem.test(style: FileSystemStyle.posix);
  });

  Executor executor() => createExecutor(fileSystem: fs);

  group('agent_resource visualize tokens', () {
    test('reports exact token metadata and counts in text format', () async {
      fs.file('/note.txt').writeAsStringSync('Hello, world!');

      final result = await executor().fake().execute(<String>[
        'visualize',
        'tokens',
        '--path',
        '/note.txt',
        '--kind',
        'raw',
        '--format',
        'text',
      ]);

      expect(result, isA<MambaSuccessResult>());
      final output = (result as MambaSuccessResult).output ?? '';
      expect(output, contains('path: /note.txt'));
      expect(output, contains('openai:cl100k_base (exact local)'));
      expect(output, contains('counts: 4 tokens, 13 chars, 13 bytes, 1 lines'));
      expect(output, contains('tokens:'));
    });

    test('emits stable JSON with profile, basis, capabilities, and spans', () async {
      fs.file('/crlf.txt').writeAsBytesSync(utf8.encode('Hi\r\ncafé'));

      final result = await executor().fake().execute(<String>[
        'visualize',
        'tokens',
        '--path',
        '/crlf.txt',
        '--kind',
        'raw',
        '--format',
        'json',
      ]);

      expect(result, isA<MambaSuccessResult>());
      final decoded =
          jsonDecode((result as MambaSuccessResult).output ?? '')
              as Map<String, Object?>;
      expect(decoded['schemaVersion'], 1);
      expect(decoded['command'], 'visualize tokens');
      expect(decoded['path'], '/crlf.txt');

      final tokenizer = decoded['tokenizer'] as Map<String, Object?>;
      expect(tokenizer['id'], 'openai:cl100k_base');
      expect(tokenizer['basis'], 'exact local');
      expect(tokenizer['capabilities'], <String, Object?>{
        'count': true,
        'ids': true,
        'boundaries': true,
        'offsets': true,
      });

      final counts = decoded['counts'] as Map<String, Object?>;
      expect(counts['chars'], 8);
      expect(counts['bytes'], 9);
      expect(counts['lines'], 2);

      final tokens = (decoded['tokens'] as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(tokens.length, counts['tokens']);
      expect(tokens.first['startByte'], 0);
      expect(tokens.last['endByte'], 9);
    });

    test('fails with plain explanation for unsupported tokenizer profile', () async {
      fs.file('/note.txt').writeAsStringSync('Hello');

      final result = await executor().fake().execute(<String>[
        'visualize',
        'tokens',
        '--path',
        '/note.txt',
        '--tokenizer',
        'anthropic:claude',
      ]);

      expect(result, isA<MambaFailureResult>());
      expect(
        (result as MambaFailureResult).message.toLowerCase(),
        contains('unpublished'),
      );
    });

    test('rejects invalid format option', () async {
      fs.file('/note.txt').writeAsStringSync('Hello');

      final result = await executor().fake().execute(<String>[
        'visualize',
        'tokens',
        '--path',
        '/note.txt',
        '--format',
        'yaml',
      ]);

      expect(result, isNot(isA<MambaSuccessResult>()));
    });

    test('fails cleanly when path does not exist', () async {
      final result = await executor().fake().execute(<String>[
        'visualize',
        'tokens',
        '--path',
        '/missing.txt',
      ]);

      expect(result, isNot(isA<MambaSuccessResult>()));
    });
  });
}
