@Tags(['host-integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../tool/manual_artifacts.dart' as artifacts;

void main() {
  late Directory temp;
  late File exe;
  late Directory manualRoot;
  late File evidence;

  void populatePages(Directory root) {
    for (final entry in artifacts.expectedSectionCounts.entries) {
      final sectionDir = Directory(p.join(root.path, entry.key))
        ..createSync(recursive: true);
      final suffix = entry.key.substring(3);
      for (var i = 0; i < entry.value; i++) {
        File(p.join(sectionDir.path, 'page-$i.$suffix'))
            .writeAsStringSync('manual page $i');
      }
    }
  }

  void writeEvidence({String? exeDigest, Map<String, String>? pages}) {
    final map = <String, Object?>{
      'os': 'linux',
      'arch': 'amd64',
      'revision': 'abc123',
      'executableSha256': exeDigest ?? artifacts.sha256File(exe),
      'version': '0.1.0',
      'releaseDate': '2026-12-27',
      'format': 'man',
      'pageCount': (pages ?? artifacts.collectPageDigests(manualRoot.path)).length,
      'pages': pages ?? artifacts.collectPageDigests(manualRoot.path),
    };
    evidence.writeAsStringSync(jsonEncode(map));
  }

  setUp(() {
    temp = Directory.systemTemp.createTempSync('agent_resource_manual_art_');
    exe = File(p.join(temp.path, 'agent_resource'))
      ..writeAsStringSync('fake binary bytes');
    manualRoot = Directory(p.join(temp.path, 'man'));
    evidence = File(p.join(temp.path, 'manual-evidence.json'));
    populatePages(manualRoot);
    writeEvidence();
  });

  tearDown(() => temp.deleteSync(recursive: true));

  test('accepts matching executable and manual inventory', () {
    expect(
      artifacts.verifyManualArtifact(
        executablePath: exe.path,
        manualRoot: manualRoot.path,
        evidencePath: evidence.path,
      ),
      isNull,
    );
  });

  test('rejects executable digest mismatch', () {
    exe.writeAsStringSync('tampered binary bytes');
    expect(
      artifacts.verifyManualArtifact(
        executablePath: exe.path,
        manualRoot: manualRoot.path,
        evidencePath: evidence.path,
      ),
      contains('Executable digest mismatch'),
    );
  });

  test('rejects missing page inventory', () {
    evidence.writeAsStringSync(
      jsonEncode({
        'executableSha256': artifacts.sha256File(exe),
      }),
    );
    expect(
      artifacts.verifyManualArtifact(
        executablePath: exe.path,
        manualRoot: manualRoot.path,
        evidencePath: evidence.path,
      ),
      contains('missing page inventory'),
    );
  });

  test('rejects missing or unexpected manual pages', () {
    File(p.join(manualRoot.path, 'man1', 'extra.1')).writeAsStringSync('extra');
    expect(
      artifacts.verifyManualArtifact(
        executablePath: exe.path,
        manualRoot: manualRoot.path,
        evidencePath: evidence.path,
      ),
      contains('Page count mismatch'),
    );
  });

  test('stages share/man for linux/darwin and man for windows', () {
    final linuxStage = p.join(temp.path, 'stage-linux');
    final darwinStage = p.join(temp.path, 'stage-darwin');
    final winStage = p.join(temp.path, 'stage-win');

    expect(
      artifacts.stageManualTree(
        manualRoot: manualRoot.path,
        stageRoot: linuxStage,
        os: 'linux',
      ),
      p.join(linuxStage, 'share', 'man'),
    );
    expect(
      File(p.join(linuxStage, 'share', 'man', 'man1', 'page-0.1')).existsSync(),
      isTrue,
    );
    expect(
      artifacts.stageManualTree(
        manualRoot: manualRoot.path,
        stageRoot: darwinStage,
        os: 'darwin',
      ),
      p.join(darwinStage, 'share', 'man'),
    );
    expect(
      artifacts.stageManualTree(
        manualRoot: manualRoot.path,
        stageRoot: winStage,
        os: 'windows',
      ),
      p.join(winStage, 'man'),
    );
    expect(
      File(p.join(winStage, 'man', 'man7', 'page-0.7')).existsSync(),
      isTrue,
    );
  });
}
