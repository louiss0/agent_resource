@Tags(['host-integration'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/src/skill_validation.dart';
import 'package:file/file.dart' as f;
import 'package:file/local.dart';
import 'package:mamba/mamba.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../support/trusted_temp.dart';

const _markerSizeLimit = 1048576;

f.FileSystem get _fs =>
    Zone.current[#fs] as f.FileSystem? ?? const LocalFileSystem();
path.Context get p => _fs.path;
String _absoluteLexical(String value) =>
    p.normalize(_fs.directory(value).absolute.path);

String _marker({
  String name = 'valid-skill',
  String description = 'A valid skill.',
  String? license,
  String? compatibility,
  String? metadata,
  String? allowedTools,
  String body = '# Instructions\n',
}) {
  final lines = <String>['name: $name', 'description: $description'];
  if (license != null) lines.add('license: $license');
  if (compatibility != null) lines.add('compatibility: $compatibility');
  if (metadata != null) lines.add('metadata:\n$metadata');
  if (allowedTools != null) lines.add('allowed-tools: $allowedTools');
  return '---\n${lines.join('\n')}\n---\n$body';
}

Future<T> _withLocalParent<T>(
  Future<T> Function(f.Directory parent) body,
) async {
  const fs = LocalFileSystem();
  final parent = fs.directory(
    await createTrustedTempPath('agent-resource-validate-'),
  );
  try {
    return await runZoned(() => body(parent), zoneValues: {#fs: fs});
  } finally {
    await parent.delete(recursive: true);
  }
}

Future<T> _withSkill<T>(
  Future<T> Function(f.Directory skill) body, {
  String directoryName = 'valid-skill',
  List<int>? bytes,
  String? marker,
}) => _withLocalParent((parent) async {
  final skill = _fs.directory(p.join(parent.path, directoryName))
    ..createSync(recursive: true);
  if (bytes != null || marker != null) {
    _fs
        .file(p.join(skill.path, 'SKILL.md'))
        .writeAsBytesSync(bytes ?? utf8.encode(marker!));
  }
  return body(skill);
});

Future<T> _withLocalRoot<T>(Future<T> Function(f.Directory root) body) =>
    _withLocalParent(body);

ValidationReport _expectSuccess(ValidationReport report) {
  expect(report.valid, isTrue, reason: report.toJson().toString());
  return report;
}

ValidationReport _expectFailure(ValidationReport report) {
  expect(report.valid, isFalse, reason: report.toJson().toString());
  return report;
}

Map<String, Object?> _reportFromSuccess(ValidationReport report) =>
    report.toJson();
Map<String, Object?> _reportFromInvalid(ValidationReport report) =>
    report.toJson();

List<Map<String, Object?>> _diagnostics(Map<String, Object?> report) =>
    (report['diagnostics']! as List<Object?>)
        .cast<Map<Object?, Object?>>()
        .map((value) => Map<String, Object?>.from(value))
        .toList();

void _expectDiagnostic(
  Map<String, Object?> report,
  String code, {
  String? field,
  String category = 'specification',
  String severity = 'error',
}) {
  final matches = _diagnostics(report).where((value) => value['code'] == code);
  expect(matches, hasLength(1), reason: 'missing diagnostic $code');
  final diagnostic = matches.single;
  expect(diagnostic['category'], category);
  expect(diagnostic['severity'], severity);
  expect(diagnostic['field'], field);
}

Future<bool> _tryCreateLink(String link, String target) async {
  try {
    await _fs.link(link).create(target);
    return true;
  } on FileSystemException {
    return false;
  } on UnsupportedError {
    return false;
  }
}

void main() {
  group('validateSkill host integration', () {
    test('unreadable root fails when host permissions permit', () async {
      if (Platform.isWindows) {
        markTestSkipped(
          'portable unreadable-directory setup is unavailable on Windows',
        );
        return;
      }
      await _withLocalRoot((root) async {
        final changed = await Process.run('chmod', ['000', root.path]);
        if (changed.exitCode != 0) {
          markTestSkipped('chmod is unavailable');
          return;
        }
        try {
          expect(
            () => validateSkill(root.path, fs: _fs),
            throwsA(isA<MambaException>()),
          );
        } finally {
          await Process.run('chmod', ['700', root.path]);
        }
      });
    });
    test(
      'marker handles close before rename after success and invalid reads',
      () async {
        await _withSkill((skill) async {
          final marker = _fs.file(p.join(skill.path, 'SKILL.md'));
          _expectSuccess(validateSkill(skill.path, fs: _fs));
          final renamed = p.join(skill.path, 'SKILL.md.after-success');
          await marker.rename(renamed);
          await _fs.file(renamed).rename(marker.path);

          marker.writeAsBytesSync(<int>[0x2D, 0x2D, 0x2D, 0x0A, 0xFF]);
          _expectFailure(validateSkill(skill.path, fs: _fs));
          final renamedAfterInvalid = p.join(
            skill.path,
            'SKILL.md.after-invalid',
          );
          await marker.rename(renamedAfterInvalid);
          await _fs.file(renamedAfterInvalid).rename(marker.path);

          marker.writeAsBytesSync(List<int>.filled(_markerSizeLimit + 1, 0x78));
          _expectFailure(validateSkill(skill.path, fs: _fs));
          final renamedAfterOversize = p.join(
            skill.path,
            'SKILL.md.after-oversize',
          );
          await marker.rename(renamedAfterOversize);
          await _fs.file(renamedAfterOversize).rename(marker.path);
        }, marker: _marker());
      },
    );
    test('explicit root links preserve their lexical selected path', () async {
      await _withLocalParent((parent) async {
        final target = _fs.directory(p.join(parent.path, 'valid-skill'))
          ..createSync();
        _fs
            .file(p.join(target.path, 'SKILL.md'))
            .writeAsStringSync(_marker(name: 'selected-link'));
        final linkPath = p.join(parent.path, 'selected-link');
        if (!await _tryCreateLink(linkPath, target.path)) {
          markTestSkipped('directory symlink creation is unavailable');
          return;
        }
        final report = _reportFromSuccess(
          _expectSuccess(validateSkill(linkPath, fs: _fs)),
        );
        expect(report['path'], _absoluteLexical(linkPath));
        expect(report['valid'], isTrue);
      });
    });
    test('linked marker is rejected before its target is read', () async {
      await _withLocalParent((parent) async {
        final skill = _fs.directory(p.join(parent.path, 'valid-skill'))
          ..createSync();
        final target = _fs.file(p.join(parent.path, 'target.md'))
          ..writeAsStringSync(_marker());
        final link = p.join(skill.path, 'SKILL.md');
        if (!await _tryCreateLink(link, target.path)) {
          markTestSkipped('file symlink creation is unavailable');
          return;
        }
        final report = _reportFromInvalid(
          _expectFailure(validateSkill(skill.path, fs: _fs)),
        );
        _expectDiagnostic(report, 'SKILL_FILE_LINK', category: 'product');
      });
    });
  });
}
