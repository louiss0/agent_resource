import 'dart:convert';

import 'package:agent_resource/src/services/token_visualization_service.dart';
import 'package:agent_resource/src/visualize/instruction_document.dart';
import 'package:agent_resource/tokenizer.dart';
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  late MemoryFileSystem fs;
  late TokenVisualizationService service;

  setUp(() {
    fs = MemoryFileSystem.test(style: FileSystemStyle.posix);
    service = TokenVisualizationService(fileSystem: fs);
    fs.directory('/agents').createSync(recursive: true);
  });

  TokenVisualizationReport visualize(
    String path, {
    InstructionResourceKind kind = InstructionResourceKind.agent,
    String? tokenizerProfile,
  }) => service.visualize(
    TokenVisualizationRequest(
      path: path,
      command: '${kind.wireName} tokens',
      resourceKind: kind,
      tokenizerProfile: tokenizerProfile,
    ),
  );

  group('TokenVisualizationService', () {
    test('preserves CRLF and computes file-relative UTF-8 byte offsets', () {
      const content = 'a\r\ncafé\r\n';
      final bytes = utf8.encode(content);
      fs.file('/agents/sample.md').writeAsBytesSync(bytes);

      final report = visualize('/agents/sample.md');

      expect(report.profile.id, 'openai:cl100k_base');
      expect(report.profile.basis, TokenizerBasis.exactLocal);
      expect(report.byteCount, bytes.length);
      expect(report.charCount, content.runes.length);
      expect(report.lineCount, 2);
      expect(report.tokens.first.startByte, 0);
      expect(report.tokens.last.endByte, bytes.length);
      for (var i = 1; i < report.tokens.length; i++) {
        expect(report.tokens[i].startByte, report.tokens[i - 1].endByte);
      }
    });

    test('reports empty file with zero counts and zero tokens', () {
      fs.file('/agents/empty.md').writeAsStringSync('');

      final report = visualize('/agents/empty.md');

      expect(report.tokenCount, 0);
      expect(report.charCount, 0);
      expect(report.byteCount, 0);
      expect(report.lineCount, 0);
    });

    test('rejects invalid UTF-8 input bytes', () {
      fs.file('/agents/binary.md').writeAsBytesSync(<int>[0xff, 0xfe, 0x80]);

      expect(
        () => visualize('/agents/binary.md'),
        throwsA(isA<TokenVisualizationException>()),
      );
    });

    test('rejects unsupported tokenizer profile without heuristics', () {
      fs.file('/agents/doc.md').writeAsStringSync('hello');

      expect(
        () => visualize('/agents/doc.md', tokenizerProfile: 'anthropic:claude'),
        throwsA(isA<UnsupportedTokenizerException>()),
      );
    });
  });
}
