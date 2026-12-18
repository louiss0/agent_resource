/// Parsing for Noctua multiline list answers.
///
/// Newline-delimited lists preserve commas and spaces inside entries. Only
/// whitespace at the edges of each line is insignificant; blank lines are
/// absent answers rather than entries or cancellation signals.
library;

/// The parsed form of a newline-delimited scalar list.
final class NewlineListParseResult {
  const NewlineListParseResult({
    required this.entries,
    required this.duplicates,
    required this.isBlank,
  });

  /// Every nonblank trimmed entry in declaration order, including duplicates.
  final List<String> entries;

  /// Entries repeated after their first occurrence, in first-repeated order.
  ///
  /// The spelling reported is the first repeated spelling. Duplicates are
  /// data for validation; parsing never drops or reorders offending entries.
  final List<String> duplicates;

  /// Whether the source had no nonblank entry at all.
  final bool isBlank;

  /// Whether any duplicate entry was present.
  bool get hasDuplicates => duplicates.isNotEmpty;
}

/// Parses [source] as one entry per line.
///
/// CR LF and LF are both accepted. Entries are trimmed, blank lines are
/// omitted, order is preserved, and commas or spaces inside an entry are
/// ordinary characters. Set [caseSensitive] to false for path-derived names
/// that can collide on case-insensitive filesystems.
NewlineListParseResult parseNewlineList(
  String? source, {
  bool caseSensitive = true,
}) {
  if (source == null) {
    return const NewlineListParseResult(
      entries: <String>[],
      duplicates: <String>[],
      isBlank: true,
    );
  }
  final entries = <String>[
    for (final line in source.split(RegExp(r'\r?\n')))
      if (line.trim().isNotEmpty) line.trim(),
  ];
  final seen = <String>{};
  final duplicateKeys = <String>{};
  final duplicates = <String>[];
  for (final entry in entries) {
    final key = caseSensitive ? entry : entry.toLowerCase();
    if (!seen.add(key) && duplicateKeys.add(key)) {
      duplicates.add(entry);
    }
  }
  return NewlineListParseResult(
    entries: List<String>.unmodifiable(entries),
    duplicates: List<String>.unmodifiable(duplicates),
    isBlank: entries.isEmpty,
  );
}

/// One parsed `KEY=VALUE` line.
final class NewlineKeyValueEntry {
  const NewlineKeyValueEntry({
    required this.key,
    required this.value,
    required this.lineNumber,
  });

  /// The trimmed key before the first `=`.
  final String key;

  /// The value after the first `=`, trimmed only at its edges.
  final String value;

  /// The one-based physical line number that produced this entry.
  final int lineNumber;
}

/// One malformed key/value line.
final class NewlineKeyValueParseError {
  const NewlineKeyValueParseError({
    required this.lineNumber,
    required this.message,
  });

  /// The one-based physical line number containing the error.
  final int lineNumber;

  /// A human-readable validation message.
  final String message;
}

/// The parsed form of a newline-delimited `KEY=VALUE` list.
final class NewlineKeyValueListParseResult {
  const NewlineKeyValueListParseResult({
    required this.entries,
    required this.duplicateKeys,
    required this.errors,
    required this.isBlank,
  });

  /// Every well-formed entry in declaration order, including repeated keys.
  final List<NewlineKeyValueEntry> entries;

  /// Keys repeated after their first occurrence, in first-repeated order.
  final List<String> duplicateKeys;

  /// Malformed lines. Blank lines are absent and never produce errors.
  final List<NewlineKeyValueParseError> errors;

  /// Whether the source had no nonblank line at all.
  final bool isBlank;
}

/// Parses newline-delimited `KEY=VALUE` entries.
///
/// The first `=` separates key from value, so values may contain additional
/// `=` characters. Keys and values are edge-trimmed; everything inside the
/// value, including commas and spaces, is preserved.
NewlineKeyValueListParseResult parseNewlineKeyValueList(String? source) {
  if (source == null) {
    return const NewlineKeyValueListParseResult(
      entries: <NewlineKeyValueEntry>[],
      duplicateKeys: <String>[],
      errors: <NewlineKeyValueParseError>[],
      isBlank: true,
    );
  }
  final entries = <NewlineKeyValueEntry>[];
  final errors = <NewlineKeyValueParseError>[];
  final seen = <String>{};
  final duplicateSeen = <String>{};
  final duplicateKeys = <String>[];
  var hasNonblankLine = false;
  final lines = source.split(RegExp(r'\r?\n'));
  for (var index = 0; index < lines.length; index++) {
    final lineNumber = index + 1;
    final line = lines[index].trim();
    if (line.isEmpty) continue;
    hasNonblankLine = true;
    final separator = line.indexOf('=');
    if (separator < 0) {
      errors.add(
        NewlineKeyValueParseError(
          lineNumber: lineNumber,
          message: 'Expected KEY=VALUE.',
        ),
      );
      continue;
    }
    final key = line.substring(0, separator).trim();
    if (key.isEmpty) {
      errors.add(
        NewlineKeyValueParseError(
          lineNumber: lineNumber,
          message: 'The key must not be blank.',
        ),
      );
      continue;
    }
    final value = line.substring(separator + 1).trim();
    entries.add(
      NewlineKeyValueEntry(key: key, value: value, lineNumber: lineNumber),
    );
    if (!seen.add(key) && duplicateSeen.add(key)) {
      duplicateKeys.add(key);
    }
  }
  return NewlineKeyValueListParseResult(
    entries: List<NewlineKeyValueEntry>.unmodifiable(entries),
    duplicateKeys: List<String>.unmodifiable(duplicateKeys),
    errors: List<NewlineKeyValueParseError>.unmodifiable(errors),
    isBlank: !hasNonblankLine,
  );
}
