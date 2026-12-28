import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

const _hostIntegration = 'host-integration';
const _productionProcess = 'production-process';

/// Enumerates every test declared under `test/` and verifies that the lane
/// tags partition the full suite: each test belongs to exactly one of the
/// fast, host-integration, or production-process lanes.
///
/// The generated runner imports each suite and reads its declarer without
/// executing test bodies.
Future<void> main(List<String> args) async {
  final root = _findProjectRoot();
  final testFiles =
      Directory(p.join(root, 'test'))
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .where((file) => file.path.endsWith('_test.dart'))
          .map(
            (file) => p.relative(file.path, from: root).replaceAll('\\', '/'),
          )
          .toList()
        ..sort();
  if (testFiles.isEmpty) {
    throw StateError('No test files were found under test/.');
  }

  final buildDirectory = Directory(p.join(root, 'build'))
    ..createSync(recursive: true);
  final runner = File(
    p.join(buildDirectory.path, 'test_lane_inventory_runner.dart'),
  );
  final output = File(p.join(buildDirectory.path, 'test_lane_inventory.json'));
  if (output.existsSync()) output.deleteSync();
  runner.writeAsStringSync(_runnerSource(root, testFiles));

  final result = await Process.run(Platform.resolvedExecutable, <String>[
    'run',
    p.relative(runner.path, from: root),
  ], workingDirectory: root);
  if (result.exitCode != 0) {
    stderr
      ..write(result.stdout)
      ..write(result.stderr);
    throw StateError('Test lane inventory failed to enumerate tests.');
  }
  if (!output.existsSync()) {
    throw StateError('Test lane inventory produced no output.');
  }

  final entries = (jsonDecode(output.readAsStringSync()) as List<Object?>)
      .cast<Map<String, Object?>>();
  final fast = <String>[];
  final hostIntegration = <String>[];
  final productionProcess = <String>[];
  final overlaps = <String>[];
  for (final entry in entries) {
    final path = entry['path']! as String;
    final name = entry['name']! as String;
    final tags = (entry['tags']! as List<Object?>).cast<String>().toSet();
    final isHost = tags.contains(_hostIntegration);
    final isProduction = tags.contains(_productionProcess);
    final label = '$path: $name';
    if (isHost && isProduction) {
      overlaps.add(label);
    } else if (isHost) {
      hostIntegration.add(label);
    } else if (isProduction) {
      productionProcess.add(label);
    } else {
      fast.add(label);
    }
  }

  final total = fast.length + hostIntegration.length + productionProcess.length;
  stdout
    ..writeln('Test lane inventory:')
    ..writeln('  full suite: ${entries.length} tests')
    ..writeln('  fast lane: ${fast.length} tests')
    ..writeln('  $_hostIntegration: ${hostIntegration.length} tests')
    ..writeln('  $_productionProcess: ${productionProcess.length} tests');

  if (overlaps.isNotEmpty) {
    throw StateError(
      'Tests carry both $_hostIntegration and $_productionProcess tags:\n'
      '${overlaps.join('\n')}',
    );
  }
  stdout.writeln(
    'Partition exact: every test belongs to exactly one lane '
    '($total tests across ${testFiles.length} suites).',
  );
}

String _runnerSource(String root, List<String> testFiles) {
  final lines = <String>[
    '// ignore_for_file: depend_on_referenced_packages',
    "import 'dart:async';",
    "import 'dart:convert';",
    "import 'dart:io';",
    "import 'package:test_api/backend.dart';",
  ];
  for (var index = 0; index < testFiles.length; index++) {
    final importPath = '../${testFiles[index]}';
    lines.add('import ${jsonEncode(importPath)} as t$index;');
  }
  lines.addAll(<String>[
    '',
    'Future<void> main() async {',
    '  final out = <Map<String, Object?>>[];',
    '  Future<void> collect(',
    '    String path,',
    '    List<String> suiteTags,',
    '    FutureOr<void> Function() body,',
    '  ) async {',
    '    final declarer = Declarer(metadata: Metadata.parse(tags: suiteTags));',
    '    await declarer.declare(body);',
    '    void walk(GroupEntry entry) {',
    '      if (entry is Group) {',
    '        for (final child in entry.entries) {',
    '          walk(child);',
    '        }',
    '      } else if (entry is Test) {',
    '        out.add(<String, Object?>{',
    "          'path': path,",
    "          'name': entry.name,",
    "          'tags': entry.metadata.tags.toList()..sort(),",
    '        });',
    '      }',
    '    }',
    '    walk(declarer.build());',
    '  }',
  ]);
  for (var index = 0; index < testFiles.length; index++) {
    final path = testFiles[index];
    final source = File(p.join(root, path)).readAsStringSync();
    final headerEnd = source.indexOf(
      RegExp(r'^(?:import|library)\b', multiLine: true),
    );
    final header = headerEnd == -1 ? source : source.substring(0, headerEnd);
    final tags = <String>{};
    for (final match in RegExp(
      r'@Tags\(\s*(?:const\s+)?\[([^\]]*)\]',
      dotAll: true,
    ).allMatches(header)) {
      for (final tag in RegExp(
        r"""['"]([^'"]+)['"]""",
      ).allMatches(match.group(1)!)) {
        tags.add(tag.group(1)!);
      }
    }
    final sortedTags = tags.toList()..sort();
    lines.add(
      '  await collect(${jsonEncode(path)}, '
      '${jsonEncode(sortedTags)}, t$index.main);',
    );
  }
  lines.addAll(<String>[
    "  File('build/test_lane_inventory.json').writeAsStringSync(jsonEncode(out));",
    '}',
  ]);
  return '${lines.join('\n')}\n';
}

String _findProjectRoot() {
  var current = Directory.current.absolute;
  while (true) {
    if (File(p.join(current.path, 'pubspec.yaml')).existsSync()) {
      return current.path;
    }
    final parent = current.parent;
    if (parent.path == current.path) {
      throw StateError('Could not locate the package root.');
    }
    current = parent;
  }
}
