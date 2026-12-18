import 'dart:convert';

import 'package:agent_resource/src/diagnostics/app_diagnostics.dart';
import 'package:agent_resource/src/lifecycle/management_documents.dart';
import 'package:agent_resource/src/plugin/plugin_package_emitter.dart';
import 'package:agent_resource/src/plugin/plugin_file_observation.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/services/plugin_publication_service.dart';
import 'package:crypto/crypto.dart';
import 'package:file/memory.dart';
import 'package:logsmith/logsmith.dart';
import 'package:mamba/mamba.dart';
import 'package:test/test.dart';

import '../../support/memory_no_replace_move.dart';

void main() {
  late MemoryFileSystem fs;
  late MemoryNoReplaceMove move;
  late List<Record> records;
  late AppDiagnostics log;

  setUp(() {
    fs = MemoryFileSystem(style: FileSystemStyle.posix);
    fs.directory('/sandbox/project').createSync(recursive: true);
    fs.currentDirectory = '/sandbox/project';
    move = MemoryNoReplaceMove(fs);
    records = <Record>[];
    log = AppDiagnostics.capturing(records.add, verbosity: 3);
  });

  List<String> events() =>
      records.map((record) => record.attrs['event']).cast<String>().toList();

  PluginPublicationService publication() => PluginPublicationService(
    fileSystem: fs,
    io: LifecycleIO(fs: fs),
    move: move,
    log: log,
  );

  group('plugin publication diagnostics', () {
    test(
      'verified publication emits package, validation, and commit events',
      () async {
        const content = {
          'plugin.json': '{}\n',
          'skills/reviewer/SKILL.md': '# Private body\n',
        };
        final package = PluginEmittedPackage(
          target: PluginTarget.portable,
          files: [
            for (final entry in content.entries)
              PluginPackageFile(
                path: entry.key,
                bytes: utf8.encode(entry.value),
              ),
          ],
        );
        final expected = [
          for (final file in package.files)
            PluginScaffoldFileObservation(
              path: file.path,
              byteLength: file.bytes.length,
              sha256: sha256.convert(file.bytes).toString(),
            ),
        ];
        final result = await publication().publish(
          PluginPublicationRequest(
            destination: '/sandbox/project/demo-plugin',
            package: package,
            expected: expected,
          ),
        );
        expect(result.status, PluginPublicationStatus.published);
        expect(
          events(),
          containsAllInOrder([
            'plugin.publication.started',
            'plugin.package.staging_started',
            'plugin.validation.completed',
            'plugin.package.staged',
            'plugin.publication.completed',
          ]),
        );
        expect(
          records.every(
            (record) => record.attrs['publication_unit'] == 'plugin_package',
          ),
          isTrue,
        );
        expect(records.toString(), isNot(contains('Private body')));
        expect(records.toString(), isNot(contains('/sandbox')));
      },
    );

    test('occupied destination is a stable refusal', () async {
      fs.directory('/sandbox/project/demo-plugin').createSync();
      final package = PluginEmittedPackage(
        target: PluginTarget.portable,
        files: [
          PluginPackageFile(path: 'plugin.json', bytes: utf8.encode('{}')),
        ],
      );
      await expectLater(
        publication().publish(
          PluginPublicationRequest(
            destination: '/sandbox/project/demo-plugin',
            package: package,
            expected: [
              PluginScaffoldFileObservation(
                path: 'plugin.json',
                byteLength: 2,
                sha256: sha256.convert(utf8.encode('{}')).toString(),
              ),
            ],
          ),
        ),
        throwsA(isA<MambaException>()),
      );
      expect(events().last, 'plugin.publication.refused');
      expect(records.last.attrs['failure_category'], 'publication_refused');
    });
  });
}
