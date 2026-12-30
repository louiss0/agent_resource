import 'dart:convert';
import 'dart:typed_data';

import 'package:nocterm/nocterm.dart';

import '../services/token_visualization_service.dart';
import '../../tokenizer.dart';

/// Focus contexts for the token viewer (ADR-0008, #262).
enum ViewerFocus {
  file('file'),
  tokenizer('tokenizer');

  const ViewerFocus(this.label);

  final String label;
}

/// One visual token slice belonging to a single rendered line.
final class LineTokenSegment {
  const LineTokenSegment({required this.text, required this.tokenIndex});

  final String text;
  final int tokenIndex;
}

/// Precomputed line model for zebra rendering and per-line token counts.
final class VisualTokenLine {
  const VisualTokenLine({
    required this.lineNumber,
    required this.tokenCount,
    required this.segments,
  });

  final int lineNumber;
  final int tokenCount;
  final List<LineTokenSegment> segments;
}

/// Splits body bytes and exact token spans into lines without altering bytes.
List<VisualTokenLine> buildVisualTokenLines(
  Uint8List bodyBytes,
  List<TokenSpan> tokens,
) {
  if (bodyBytes.isEmpty) return const <VisualTokenLine>[];

  final lines = <VisualTokenLine>[];
  var lineNumber = 1;
  var currentSegments = <LineTokenSegment>[];
  final currentLineTokens = <int>{};

  void flushLine() {
    lines.add(
      VisualTokenLine(
        lineNumber: lineNumber,
        tokenCount: currentLineTokens.length,
        segments: currentSegments,
      ),
    );
    lineNumber++;
    currentSegments = <LineTokenSegment>[];
    currentLineTokens.clear();
  }

  for (var tokenIndex = 0; tokenIndex < tokens.length; tokenIndex++) {
    final span = tokens[tokenIndex];
    final slice = Uint8List.sublistView(
      bodyBytes,
      span.startByte,
      span.endByte,
    );
    final chunk = utf8.decode(slice, allowMalformed: true);
    var cursor = 0;
    while (cursor < chunk.length) {
      final cr = chunk.indexOf('\r', cursor);
      final lf = chunk.indexOf('\n', cursor);
      final int breakIndex;
      final int breakLen;
      if (cr != -1 && (lf == -1 || cr < lf)) {
        breakIndex = cr;
        breakLen = (cr + 1 < chunk.length && chunk.codeUnitAt(cr + 1) == 0x0a)
            ? 2
            : 1;
      } else if (lf != -1) {
        breakIndex = lf;
        breakLen = 1;
      } else {
        final tail = chunk.substring(cursor);
        if (tail.isNotEmpty) {
          currentSegments.add(
            LineTokenSegment(text: tail, tokenIndex: tokenIndex),
          );
          currentLineTokens.add(tokenIndex);
        }
        break;
      }

      if (breakIndex > cursor) {
        currentSegments.add(
          LineTokenSegment(
            text: chunk.substring(cursor, breakIndex),
            tokenIndex: tokenIndex,
          ),
        );
      }
      currentLineTokens.add(tokenIndex);
      flushLine();
      cursor = breakIndex + breakLen;
    }
  }

  if (currentSegments.isNotEmpty || lines.isEmpty) {
    lines.add(
      VisualTokenLine(
        lineNumber: lineNumber,
        tokenCount: currentLineTokens.length,
        segments: currentSegments,
      ),
    );
  }

  return lines;
}

/// Interactive Nocterm viewer for exact local tokenization (#261, #262).
final class TokenViewerApp extends StatefulComponent {
  const TokenViewerApp({
    required this.initialReport,
    required this.service,
    this.onQuit,
    super.key,
  });

  final TokenVisualizationReport initialReport;
  final TokenVisualizationService service;
  final void Function()? onQuit;

  @override
  State<TokenViewerApp> createState() => _TokenViewerAppState();
}

final class _TokenViewerAppState extends State<TokenViewerApp> {
  static const int _pageStep = 10;

  late TokenVisualizationReport _report;
  late List<VisualTokenLine> _lines;
  late List<TokenizerProfile> _profiles;

  ViewerFocus _focus = ViewerFocus.file;
  bool _showGutter = true;
  bool _showMetadata = false;
  bool _pickerOpen = false;
  int _pickerIndex = 0;
  String? _profileBeforePicker;
  int _scrollOffset = 0;

  bool get _hasMetadata => _report.metadata != null;

  @override
  void initState() {
    super.initState();
    _report = component.initialReport;
    _profiles = component.service.registry.profiles;
    _lines = buildVisualTokenLines(_report.bodyBytes, _report.tokens);
    final idx = _profiles.indexWhere((p) => p.id == _report.profile.id);
    _pickerIndex = idx >= 0 ? idx : 0;
    _showMetadata = _hasMetadata;
  }

  void _applyProfile(String profileId) {
    final updated = component.service.retokenize(_report, profileId);
    setState(() {
      _report = updated;
      _lines = buildVisualTokenLines(updated.bodyBytes, updated.tokens);
    });
  }

  void _openPicker() {
    final idx = _profiles.indexWhere((p) => p.id == _report.profile.id);
    setState(() {
      _pickerOpen = true;
      _pickerIndex = idx >= 0 ? idx : 0;
      _profileBeforePicker = _report.profile.id;
    });
  }

  void _cancelPicker() {
    final previous = _profileBeforePicker;
    if (previous != null && previous != _report.profile.id) {
      _report = component.service.retokenize(_report, previous);
      _lines = buildVisualTokenLines(_report.bodyBytes, _report.tokens);
    }
    setState(() {
      _pickerOpen = false;
      _profileBeforePicker = null;
      _focus = ViewerFocus.file;
    });
  }

  void _confirmPicker() {
    setState(() {
      _pickerOpen = false;
      _profileBeforePicker = null;
      _focus = ViewerFocus.file;
    });
  }

  void _scrollBy(int delta) {
    final maxOffset = _lines.isEmpty ? 0 : _lines.length - 1;
    final next = (_scrollOffset + delta).clamp(0, maxOffset);
    if (next != _scrollOffset) {
      setState(() => _scrollOffset = next);
    }
  }

  bool _handleKey(LogicalKey key) {
    if (_pickerOpen) {
      if (key == LogicalKey.escape) {
        _cancelPicker();
        return true;
      }
      if (key == LogicalKey.enter) {
        _confirmPicker();
        return true;
      }
      if (key == LogicalKey.arrowUp && _profiles.isNotEmpty) {
        final next = (_pickerIndex - 1 + _profiles.length) % _profiles.length;
        setState(() => _pickerIndex = next);
        _applyProfile(_profiles[next].id);
        return true;
      }
      if (key == LogicalKey.arrowDown && _profiles.isNotEmpty) {
        final next = (_pickerIndex + 1) % _profiles.length;
        setState(() => _pickerIndex = next);
        _applyProfile(_profiles[next].id);
        return true;
      }
      return true;
    }

    if (key == LogicalKey.keyQ) {
      component.onQuit?.call();
      return true;
    }
    if (key == LogicalKey.keyG) {
      setState(() => _showGutter = !_showGutter);
      return true;
    }
    if (key == LogicalKey.keyM && _hasMetadata) {
      setState(() => _showMetadata = !_showMetadata);
      return true;
    }
    if (key == LogicalKey.tab || key == LogicalKey.keyT) {
      setState(() {
        _focus = _focus == ViewerFocus.file
            ? ViewerFocus.tokenizer
            : ViewerFocus.file;
      });
      return true;
    }
    if (key == LogicalKey.escape && _focus == ViewerFocus.tokenizer) {
      setState(() => _focus = ViewerFocus.file);
      return true;
    }

    if (_focus == ViewerFocus.tokenizer) {
      if (key == LogicalKey.enter ||
          key == LogicalKey.arrowUp ||
          key == LogicalKey.arrowDown) {
        _openPicker();
        return true;
      }
      return false;
    }

    if (key == LogicalKey.arrowUp) {
      _scrollBy(-1);
      return true;
    }
    if (key == LogicalKey.arrowDown) {
      _scrollBy(1);
      return true;
    }
    if (key == LogicalKey.pageUp) {
      _scrollBy(-_pageStep);
      return true;
    }
    if (key == LogicalKey.pageDown) {
      _scrollBy(_pageStep);
      return true;
    }
    if (key == LogicalKey.home) {
      if (_scrollOffset != 0) setState(() => _scrollOffset = 0);
      return true;
    }
    if (key == LogicalKey.end) {
      final maxOffset = _lines.isEmpty ? 0 : _lines.length - 1;
      if (_scrollOffset != maxOffset) setState(() => _scrollOffset = maxOffset);
      return true;
    }
    return false;
  }

  @override
  Component build(BuildContext context) {
    final baseLayout = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Component>[
        _buildTitleBar(),
        if (_showMetadata && _hasMetadata) _buildMetadataPanel(),
        Expanded(child: _buildBodyView()),
        _buildStatsBar(),
      ],
    );

    return Focusable(
      focused: true,
      onKeyEvent: (event) => _handleKey(event.logicalKey),
      child: Stack(
        children: <Component>[
          baseLayout,
          if (_pickerOpen) _buildCenteredPicker(),
        ],
      ),
    );
  }

  Component _buildTitleBar() {
    final focusTag = _focus == ViewerFocus.tokenizer
        ? '[focus: tokenizer]'
        : '[focus: file]';
    return Container(
      decoration: const BoxDecoration(color: Color.fromRGB(28, 34, 48)),
      padding: const EdgeInsets.symmetric(horizontal: 1),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Component>[
          Text(
            '${_report.title}  $focusTag',
            style: const TextStyle(
              color: Color.fromRGB(235, 240, 250),
              fontWeight: FontWeight.bold,
            ),
          ),
          const Text(
            'g:gutter  m:metadata  tab/t:tokenizer  q:quit',
            style: TextStyle(color: Color.fromRGB(160, 174, 192)),
          ),
        ],
      ),
    );
  }

  Component _buildMetadataPanel() {
    final metadata = _report.metadata!;
    final lines = <String>['metadata (not tokenized):'];
    if (metadata.isEmpty) {
      lines.add('  (empty)');
    } else {
      for (final entry in metadata.entries) {
        lines.add('  ${entry.key}: ${jsonEncode(entry.value)}');
      }
    }
    final unknown = _report.unknownMetadata;
    if (unknown != null) {
      lines.add(
        unknown.isEmpty
            ? 'unknownMetadata: (none)'
            : 'unknownMetadata: ${unknown.join(', ')}',
      );
    }
    final tools = _report.tools;
    if (tools != null) {
      lines.add('tools (declared metadata, not runtime availability):');
      for (final key in const ['allowed', 'disallowed', 'excluded']) {
        final value = tools[key];
        lines.add(
          '  $key: '
          '${value is List && value.isNotEmpty ? value.join(', ') : '(none)'}',
        );
      }
    }
    return Container(
      decoration: const BoxDecoration(color: Color.fromRGB(40, 44, 58)),
      padding: const EdgeInsets.symmetric(horizontal: 1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Component>[
          for (final line in lines)
            Text(
              line,
              style: const TextStyle(color: Color.fromRGB(210, 220, 235)),
            ),
        ],
      ),
    );
  }

  Component _buildBodyView() {
    if (_lines.isEmpty) {
      return const Center(
        child: Text(
          '(empty body)',
          style: TextStyle(color: Color.fromRGB(140, 150, 165)),
        ),
      );
    }

    final visible = _lines.skip(_scrollOffset).toList(growable: false);
    final lineNumWidth = _lines.length.toString().length.clamp(2, 6);

    return ListView(
      children: <Component>[
        for (final line in visible) _buildTokenLine(line, lineNumWidth),
      ],
    );
  }

  Component _buildTokenLine(VisualTokenLine line, int lineNumWidth) {
    final children = <Component>[];
    if (_showGutter) {
      final ln = line.lineNumber.toString().padLeft(lineNumWidth);
      final tc = line.tokenCount.toString().padLeft(3);
      children.add(
        Text(
          '$ln │ ${tc}t │ ',
          style: const TextStyle(color: Color.fromRGB(120, 134, 155)),
        ),
      );
    }

    for (final seg in line.segments) {
      final even = seg.tokenIndex.isEven;
      final bg = even
          ? const Color.fromRGB(38, 49, 68)
          : const Color.fromRGB(62, 54, 78);
      children.add(
        Text(
          seg.text,
          style: TextStyle(
            color: const Color.fromRGB(238, 242, 248),
            backgroundColor: bg,
          ),
        ),
      );
    }

    return Row(children: children);
  }

  Component _buildStatsBar() {
    final charsPerToken = _report.tokenCount == 0
        ? '—'
        : (_report.charCount / _report.tokenCount).toStringAsFixed(2);
    final tokFocused = _focus == ViewerFocus.tokenizer;
    final controlBg = tokFocused
        ? const Color.fromRGB(66, 118, 184)
        : const Color.fromRGB(45, 55, 72);

    return Container(
      decoration: const BoxDecoration(
        color: Color.fromRGB(24, 29, 40),
        border: BoxBorder(top: BorderSide(color: Color.fromRGB(74, 85, 104))),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Component>[
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Component>[
              Text(
                'TOKENS ${_report.tokenCount}  '
                'CHARS ${_report.charCount}  '
                'BYTES ${_report.byteCount}',
                style: const TextStyle(color: Color.fromRGB(220, 228, 240)),
              ),
              Container(
                decoration: BoxDecoration(color: controlBg),
                padding: const EdgeInsets.symmetric(horizontal: 1),
                child: Text(
                  '● ${_report.profile.id} [exact]',
                  style: TextStyle(
                    color: tokFocused
                        ? const Color.fromRGB(255, 255, 255)
                        : const Color.fromRGB(134, 239, 172),
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Text(
                'LINES ${_report.lineCount}  '
                'CHARS/TOK $charsPerToken  '
                'BASIS ${_report.profile.basis.wireName}',
                style: const TextStyle(color: Color.fromRGB(220, 228, 240)),
              ),
            ],
          ),
          const Text(
            'scope: body only, harness overhead excluded',
            style: TextStyle(color: Color.fromRGB(160, 174, 192)),
          ),
        ],
      ),
    );
  }

  Component _buildCenteredPicker() {
    return Center(
      child: Container(
        decoration: BoxDecoration(
          color: const Color.fromRGB(28, 34, 48),
          border: BoxBorder.all(color: const Color.fromRGB(120, 170, 235)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Component>[
            const Text(
              'Select exact tokenizer profile (enter: keep, esc: cancel)',
              style: TextStyle(
                color: Color.fromRGB(235, 240, 250),
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 1),
            for (var i = 0; i < _profiles.length; i++) _buildPickerRow(i),
          ],
        ),
      ),
    );
  }

  Component _buildPickerRow(int index) {
    final profile = _profiles[index];
    final selected = index == _pickerIndex;
    final caps = <String>[
      if (profile.capabilities.count) 'count',
      if (profile.capabilities.ids) 'ids',
      if (profile.capabilities.boundaries) 'boundaries',
      if (profile.capabilities.offsets) 'offsets',
    ].join(',');
    final marker = selected ? '▸' : ' ';
    return Container(
      decoration: BoxDecoration(
        color: selected
            ? const Color.fromRGB(56, 98, 156)
            : const Color.fromRGB(28, 34, 48),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 1),
      child: Text(
        '$marker ● ${profile.id}  (${profile.basis.wireName}: $caps)',
        style: TextStyle(
          color: selected
              ? const Color.fromRGB(255, 255, 255)
              : const Color.fromRGB(210, 220, 235),
          fontWeight: selected ? FontWeight.bold : FontWeight.normal,
        ),
      ),
    );
  }
}
