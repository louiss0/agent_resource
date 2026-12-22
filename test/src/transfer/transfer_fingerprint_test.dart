import 'package:agent_resource/src/transfer/transfer_fingerprint.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/memory.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

void main() {
  late fslib.FileSystem fs;
  late TransferFingerprint fingerprint;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fingerprint = TransferFingerprint(fs: fs);
  });

  test('a file observation is stable and content-sensitive', () {
    final file = fs.file('/root/a.txt')..createSync(recursive: true);
    file.writeAsStringSync('one');
    final first = fingerprint.observe('/root/a.txt');
    expect(first.entityType, 'file');
    expect(first.isLink, isFalse);
    expect(fingerprint.observe('/root/a.txt').fingerprint, first.fingerprint);
    file.writeAsStringSync('two');
    expect(
      fingerprint.observe('/root/a.txt').fingerprint,
      isNot(first.fingerprint),
    );
  });

  test('a directory fingerprint covers nested content and entry kinds', () {
    final dir = fs.directory('/root/skill')..createSync(recursive: true);
    fs.file('${dir.path}/SKILL.md').writeAsStringSync('body');
    fs.directory('${dir.path}/scripts').createSync();
    fs.file('${dir.path}/scripts/run.sh').writeAsStringSync('run');
    final first = fingerprint.observe(dir.path);
    expect(first.entityType, 'directory');
    fs.file('${dir.path}/extra.txt').writeAsStringSync('x');
    expect(
      fingerprint.observe(dir.path).fingerprint,
      isNot(first.fingerprint),
    );
  });

  test('unchanged re-observation matches and a changed source does not', () {
    final dir = fs.directory('/root/skill')..createSync(recursive: true);
    fs.file('${dir.path}/SKILL.md').writeAsStringSync('body');
    final observed = fingerprint.observe(dir.path);
    expect(fingerprint.unchanged(observed), isTrue);
    fs.file('${dir.path}/SKILL.md').writeAsStringSync('changed');
    expect(fingerprint.unchanged(observed), isFalse);
    fs.directory(dir.path).deleteSync(recursive: true);
    expect(fingerprint.unchanged(observed), isFalse);
  });

  test('an absent source is refused', () {
    expect(
      () => fingerprint.observe('/root/missing'),
      throwsA(isA<MambaException>()),
    );
  });

  test('a link observation records kind and target without following', () {
    final target = fs.directory('/root/target')..createSync(recursive: true);
    fs.file('${target.path}/SKILL.md').writeAsStringSync('body');
    final link = fs.link('/root/exposure');
    link.createSync(target.path);
    final observed = fingerprint.observe('/root/exposure');
    expect(observed.entityType, 'link');
    expect(observed.isLink, isTrue);
    expect(observed.linkTarget, target.path);
    expect(observed.linkKind, isNotNull);
    // The target's content does not enter the link fingerprint.
    fs.file('${target.path}/SKILL.md').writeAsStringSync('changed');
    expect(fingerprint.observe('/root/exposure').fingerprint,
        observed.fingerprint);
  });
}
