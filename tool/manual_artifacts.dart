import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// Expected manual page counts per section for the current command tree.
const expectedSectionCounts = <String, int>{'man1': 113, 'man5': 3, 'man7': 3};

const expectedTotalPages = 119;

/// Generates and verifies digest-bound manual artifacts paired with the exact
/// qualified native executable (ADR 0006).
Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    _fail('Usage: dart run tool/manual_artifacts.dart <generate|verify> ...');
  }
  switch (args.first) {
    case 'generate':
      await _generate(_parseFlags(args.skip(1)));
    case 'verify':
      _verify(_parseFlags(args.skip(1)));
    default:
      _fail('Unknown subcommand "${args.first}". Expected generate or verify.');
  }
}

Map<String, String> _parseFlags(Iterable<String> args) {
  final values = <String, String>{};
  final list = args.toList();
  for (var i = 0; i < list.length; i++) {
    final token = list[i];
    if (!token.startsWith('--') || i + 1 >= list.length) {
      _fail('Expected --key value pairs; got "$token".');
    }
    values[token.substring(2)] = list[++i];
  }
  return values;
}

String _require(Map<String, String> flags, String key) {
  final value = flags[key];
  if (value == null || value.isEmpty) {
    _fail('Missing required flag --$key.');
  }
  return value;
}

Never _fail(String message) {
  stderr.writeln(message);
  exit(1);
}

Future<void> _generate(Map<String, String> flags) async {
  final executable = _require(flags, 'executable');
  final manualRoot = _require(flags, 'manual-root');
  final evidencePath = _require(flags, 'evidence');
  final os = _require(flags, 'os');
  final arch = _require(flags, 'arch');
  final revision = _require(flags, 'revision');
  final version = _require(flags, 'version');
  final releaseDate = _require(flags, 'release-date');
  final format = flags['format'] ?? (os == 'darwin' ? 'mdoc' : 'man');

  final exeFile = File(executable);
  if (!exeFile.existsSync()) {
    _fail('Qualified executable not found: $executable');
  }

  final outDir = Directory(manualRoot);
  if (outDir.existsSync()) {
    outDir.deleteSync(recursive: true);
  }
  outDir.createSync(recursive: true);

  final run = await Process.run(exeFile.path, [
    'manual',
    '--output-root',
    outDir.path,
    '--format',
    format,
  ]);
  stdout.write(run.stdout);
  stderr.write(run.stderr);
  if (run.exitCode != 0) {
    _fail('Manual generation failed with exit code ${run.exitCode}.');
  }

  final pages = collectPageDigests(outDir.path);
  _validateSectionCounts(pages);

  final evidence = <String, Object?>{
    'os': os,
    'arch': arch,
    'revision': revision,
    'executableSha256': sha256File(exeFile),
    'version': version,
    'releaseDate': releaseDate,
    'format': format,
    'pageCount': pages.length,
    'pages': pages,
  };

  final evidenceFile = File(evidencePath);
  evidenceFile.parent.createSync(recursive: true);
  evidenceFile.writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(evidence)}\n',
  );
}

void _verify(Map<String, String> flags) {
  final executable = _require(flags, 'executable');
  final manualRoot = _require(flags, 'manual-root');
  final evidencePath = _require(flags, 'evidence');
  final stageRoot = flags['stage-root'];
  final os = flags['os'];

  final error = verifyManualArtifact(
    executablePath: executable,
    manualRoot: manualRoot,
    evidencePath: evidencePath,
  );
  if (error != null) {
    _fail(error);
  }

  if (stageRoot != null && stageRoot.isNotEmpty) {
    if (os == null || os.isEmpty) {
      _fail('--stage-root requires --os.');
    }
    stageManualTree(manualRoot: manualRoot, stageRoot: stageRoot, os: os);
  }
}

/// Computes SHA-256 hex digest of [file].
String sha256File(File file) =>
    sha256.convert(file.readAsBytesSync()).toString();

/// Collects sorted relative POSIX page path -> SHA-256 digest under [manualRoot].
Map<String, String> collectPageDigests(String manualRoot) {
  final root = Directory(manualRoot);
  if (!root.existsSync()) {
    throw StateError('Manual root does not exist: $manualRoot');
  }
  final entries = <String, String>{};
  for (final entity in root.listSync(recursive: true)) {
    if (entity is! File) continue;
    final relative = p
        .relative(entity.path, from: root.path)
        .replaceAll('\\', '/');
    entries[relative] = sha256File(entity);
  }
  final sortedKeys = entries.keys.toList()..sort();
  return <String, String>{for (final k in sortedKeys) k: entries[k]!};
}

void _validateSectionCounts(Map<String, String> pages) {
  final counts = <String, int>{};
  for (final path in pages.keys) {
    final section = path.split('/').first;
    counts[section] = (counts[section] ?? 0) + 1;
  }
  for (final entry in expectedSectionCounts.entries) {
    final actual = counts[entry.key] ?? 0;
    if (actual != entry.value) {
      throw StateError(
        'Section ${entry.key}: expected ${entry.value} pages, found $actual.',
      );
    }
  }
  if (pages.length != expectedTotalPages) {
    throw StateError(
      'Expected $expectedTotalPages total pages, found ${pages.length}.',
    );
  }
}

/// Verifies executable digest and page inventory binding. Returns `null` when
/// valid, or a human-readable error message on mismatch.
String? verifyManualArtifact({
  required String executablePath,
  required String manualRoot,
  required String evidencePath,
}) {
  final exeFile = File(executablePath);
  if (!exeFile.existsSync()) {
    return 'Executable not found: $executablePath';
  }
  final evidenceFile = File(evidencePath);
  if (!evidenceFile.existsSync()) {
    return 'Manual evidence not found: $evidencePath';
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(evidenceFile.readAsStringSync());
  } on FormatException catch (e) {
    return 'Invalid manual evidence JSON: ${e.message}';
  }
  if (decoded is! Map<String, Object?>) {
    return 'Manual evidence must be a JSON object.';
  }
  final expectedExeDigest = decoded['executableSha256'];
  if (expectedExeDigest is! String || expectedExeDigest.isEmpty) {
    return 'Manual evidence missing executableSha256.';
  }
  final actualExeDigest = sha256File(exeFile);
  if (actualExeDigest != expectedExeDigest) {
    return 'Executable digest mismatch: expected $expectedExeDigest, '
        'got $actualExeDigest.';
  }
  final recordedPages = decoded['pages'];
  if (recordedPages is! Map<String, Object?> || recordedPages.isEmpty) {
    return 'Manual evidence missing page inventory.';
  }
  final Map<String, String> actualPages;
  try {
    actualPages = collectPageDigests(manualRoot);
  } on StateError catch (e) {
    return e.message;
  }
  if (actualPages.length != recordedPages.length) {
    return 'Page count mismatch: expected ${recordedPages.length}, '
        'got ${actualPages.length}.';
  }
  for (final entry in recordedPages.entries) {
    final actual = actualPages[entry.key];
    if (actual == null) {
      return 'Missing manual page: ${entry.key}';
    }
    if (actual != entry.value) {
      return 'Manual page digest mismatch for ${entry.key}.';
    }
  }
  for (final key in actualPages.keys) {
    if (!recordedPages.containsKey(key)) {
      return 'Unexpected manual page: $key';
    }
  }
  try {
    _validateSectionCounts(actualPages);
  } on StateError catch (e) {
    return e.message;
  }
  return null;
}

/// Copies the manual tree into the platform-native archive staging location:
/// `share/man` on Linux/macOS, `man` on Windows.
String stageManualTree({
  required String manualRoot,
  required String stageRoot,
  required String os,
}) {
  final target = os == 'windows'
      ? p.join(stageRoot, 'man')
      : p.join(stageRoot, 'share', 'man');
  final dest = Directory(target);
  if (dest.existsSync()) {
    dest.deleteSync(recursive: true);
  }
  final src = Directory(manualRoot);
  for (final entity in src.listSync(recursive: true)) {
    if (entity is! File) continue;
    final rel = p.relative(entity.path, from: src.path);
    final outFile = File(p.join(dest.path, rel));
    outFile.parent.createSync(recursive: true);
    entity.copySync(outFile.path);
  }
  return target;
}
