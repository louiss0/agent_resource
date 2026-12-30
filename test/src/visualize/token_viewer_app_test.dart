import 'package:agent_resource/src/services/token_visualization_service.dart';
import 'package:agent_resource/src/visualize/instruction_document.dart';
import 'package:agent_resource/src/visualize/token_viewer_app.dart';
import 'package:agent_resource/tokenizer.dart';
import 'package:file/memory.dart';
import 'package:nocterm/nocterm.dart';
import 'package:test/test.dart';

final class _FakeTokenizerAdapter implements TokenizerAdapter {
  _FakeTokenizerAdapter(this.profile, this._chunkSize);

  @override
  final TokenizerProfile profile;
  final int _chunkSize;

  @override
  List<TokenSpan> encode(String text) {
    final spans = <TokenSpan>[];
    var byteOffset = 0;
    var id = 1;
    var i = 0;
    while (i < text.length) {
      final end = (i + _chunkSize <= text.length)
          ? i + _chunkSize
          : text.length;
      final piece = text.substring(i, end);
      final pieceBytes = piece.codeUnits.length; // ASCII fixture
      spans.add(
        TokenSpan(
          id: id++,
          startByte: byteOffset,
          endByte: byteOffset + pieceBytes,
        ),
      );
      byteOffset += pieceBytes;
      i = end;
    }
    return spans;
  }
}

void main() {
  late MemoryFileSystem fs;
  late TokenizerRegistry registry;
  late TokenVisualizationService service;

  const alphaProfile = TokenizerProfile(
    id: 'test:alpha',
    displayName: 'Test Alpha',
    basis: TokenizerBasis.exactLocal,
    capabilities: TokenizerCapabilities.fullExact(),
  );
  const betaProfile = TokenizerProfile(
    id: 'test:beta',
    displayName: 'Test Beta',
    basis: TokenizerBasis.exactLocal,
    capabilities: TokenizerCapabilities.fullExact(),
  );

  setUp(() {
    fs = MemoryFileSystem.test(style: FileSystemStyle.posix);
    registry = TokenizerRegistry(<TokenizerAdapter>[
      _FakeTokenizerAdapter(alphaProfile, 4),
      _FakeTokenizerAdapter(betaProfile, 2),
    ]);
    service = TokenVisualizationService(fileSystem: fs, registry: registry);
    fs.directory('/skills/demo').createSync(recursive: true);
    fs
        .file('/skills/demo/SKILL.md')
        .writeAsStringSync(
          '---\n'
          'name: demo-skill\n'
          'description: Concise demo description\n'
          '---\n'
          'Line 1 body\n'
          'Line 2 body\n'
          'Line 3 body\n',
        );
  });

  TokenVisualizationReport buildReport({bool showMetadata = false}) =>
      service.visualize(
        TokenVisualizationRequest(
          path: '/skills/demo',
          command: 'skill tokens',
          resourceKind: InstructionResourceKind.skill,
          tokenizerProfile: 'test:alpha',
          showMetadata: showMetadata,
        ),
      );

  group('TokenViewerApp (#261, #262, #266)', () {
    test(
      'renders title, stats grid, scope line, gutter, and toggles g/m',
      () async {
        final report = buildReport(showMetadata: true);

        await testNocterm(
          'viewer stats and toggles',
          size: const Size(110, 24),
          (tester) async {
            await tester.pumpComponent(
              TokenViewerApp(initialReport: report, service: service),
            );
            await tester.pump();

            expect(tester.terminalState, containsText('demo-skill'));
            expect(tester.terminalState, containsText('[focus: file]'));
            expect(
              tester.terminalState,
              containsText('body only, harness overhead excluded'),
            );
            expect(tester.terminalState, containsText('test:alpha [exact]'));
            expect(
              tester.terminalState,
              containsText('TOKENS ${report.tokenCount}'),
            );
            expect(tester.terminalState, containsText('│'));

            // Metadata panel starts visible with --show-metadata.
            expect(
              tester.terminalState,
              containsText('metadata (not tokenized):'),
            );
            expect(tester.terminalState, containsText('demo-skill'));

            // Toggle gutter off with g.
            await tester.sendKey(LogicalKey.keyG);
            await tester.pump();
            expect(tester.terminalState, isNot(containsText('│')));

            // Toggle metadata panel off with m.
            await tester.sendKey(LogicalKey.keyM);
            await tester.pump();
            expect(
              tester.terminalState,
              isNot(containsText('metadata (not tokenized):')),
            );

            // Toggle it back on.
            await tester.sendKey(LogicalKey.keyM);
            await tester.pump();
            expect(
              tester.terminalState,
              containsText('metadata (not tokenized):'),
            );
          },
        );
      },
    );

    test('m does nothing without --show-metadata', () async {
      final report = buildReport();

      await testNocterm('viewer without metadata', size: const Size(110, 24), (
        tester,
      ) async {
        await tester.pumpComponent(
          TokenViewerApp(initialReport: report, service: service),
        );
        await tester.pump();

        expect(
          tester.terminalState,
          isNot(containsText('metadata (not tokenized):')),
        );
        await tester.sendKey(LogicalKey.keyM);
        await tester.pump();
        expect(
          tester.terminalState,
          isNot(containsText('metadata (not tokenized):')),
        );
        expect(tester.terminalState, containsText('demo-skill'));
      });
    });

    test('focuses tokenizer control, live-switches in picker, and cancels with esc', () async {
      final report = buildReport();
      final betaReport = service.retokenize(report, 'test:beta');

      await testNocterm('viewer focus and picker', size: const Size(110, 24), (
        tester,
      ) async {
        await tester.pumpComponent(
          TokenViewerApp(initialReport: report, service: service),
        );
        await tester.pump();

        // Move focus to tokenizer control via tab.
        await tester.sendKey(LogicalKey.tab);
        await tester.pump();
        expect(tester.terminalState, containsText('[focus: tokenizer]'));

        // Open centered picker with enter.
        await tester.sendKey(LogicalKey.enter);
        await tester.pump();
        expect(
          tester.terminalState,
          containsText('Select exact tokenizer profile'),
        );

        // Arrow down re-tokenizes live to test:beta.
        await tester.sendKey(LogicalKey.arrowDown);
        await tester.pump();
        expect(
          tester.terminalState,
          containsText('TOKENS ${betaReport.tokenCount}'),
        );

        // Esc cancels and restores test:alpha + refocuses file.
        await tester.sendKey(LogicalKey.escape);
        await tester.pump();
        expect(tester.terminalState, containsText('[focus: file]'));
        expect(
          tester.terminalState,
          containsText('TOKENS ${report.tokenCount}'),
        );

        // Open again with t -> enter, select beta, enter keeps it.
        await tester.sendKey(LogicalKey.keyT);
        await tester.pump();
        await tester.sendKey(LogicalKey.enter);
        await tester.pump();
        await tester.sendKey(LogicalKey.arrowDown);
        await tester.pump();
        await tester.sendKey(LogicalKey.enter);
        await tester.pump();
        expect(tester.terminalState, containsText('[focus: file]'));
        expect(tester.terminalState, containsText('test:beta [exact]'));
        expect(
          tester.terminalState,
          containsText('TOKENS ${betaReport.tokenCount}'),
        );
      });
    });
  });
}
