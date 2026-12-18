import 'package:agent_resource/src/services/plugin_presentation_asset_service.dart';
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  late MemoryFileSystem fileSystem;
  late PluginPresentationAssetService service;

  setUp(() {
    fileSystem = MemoryFileSystem(style: FileSystemStyle.posix);
    fileSystem.directory('/workspace').createSync(recursive: true);
    fileSystem.currentDirectory = fileSystem.directory('/workspace');
    service = PluginPresentationAssetService(fileSystem: fileSystem);
  });

  PluginPresentationAssetSelection selection({
    PluginPresentationAssetRole role = PluginPresentationAssetRole.icon,
    String packagePath = './assets/icon.png',
    String sourcePath = '/workspace/source.png',
  }) => PluginPresentationAssetSelection(
    role: role,
    packagePath: packagePath,
    sourcePath: sourcePath,
  );

  test('admits a regular file and plans a byte-exact copy under assets', () {
    final bytes = <int>[0, 1, 2, 255, 10];
    fileSystem.file('/workspace/source.png').writeAsBytesSync(bytes);

    final resolution = service.planCopies(<PluginPresentationAssetSelection>[
      selection(),
    ]);

    final accepted = resolution as PluginPresentationAssetCopyAccepted;
    final asset = accepted.plan.assetFor(PluginPresentationAssetRole.icon)!;
    expect(asset.packagePath, './assets/icon.png');
    expect(asset.bytes, bytes);
    expect(accepted.plan.totalBytes, bytes.length);
  });

  test('rejects link and non-regular sources without reading content', () {
    fileSystem.file('/workspace/target.png').writeAsStringSync('secret bytes');
    fileSystem.link('/workspace/link.png').createSync('/workspace/target.png');
    fileSystem.directory('/workspace/directory.png').createSync();

    for (final source in <String>[
      '/workspace/link.png',
      '/workspace/directory.png',
    ]) {
      final resolution = service.planCopies(<PluginPresentationAssetSelection>[
        selection(sourcePath: source),
      ]);

      final rejected = resolution as PluginPresentationAssetCopyRejected;
      expect(
        rejected.issues.map((issue) => issue.code),
        contains('invalid-source-file'),
        reason: source,
      );
      expect(rejected.issues.join(), isNot(contains('secret bytes')));
    }
  });

  test('rejects duplicate selections for the same presentation field', () {
    fileSystem.file('/workspace/one.png').writeAsBytesSync(<int>[1]);
    fileSystem.file('/workspace/two.png').writeAsBytesSync(<int>[2]);

    final resolution = service.planCopies(<PluginPresentationAssetSelection>[
      selection(
        packagePath: './assets/one.png',
        sourcePath: '/workspace/one.png',
      ),
      selection(
        packagePath: './assets/two.png',
        sourcePath: '/workspace/two.png',
      ),
    ]);

    final rejected = resolution as PluginPresentationAssetCopyRejected;
    expect(rejected.issues.single.code, 'duplicate-asset-role');
  });

  test('rejects package paths that escape or leave assets', () {
    fileSystem.file('/workspace/source.png').writeAsBytesSync(<int>[1]);
    for (final path in <String>[
      '../icon.png',
      'icon.png',
      'assets/../icon.png',
      'assets',
      'assets//icon.png',
      r'assets\icon.png',
    ]) {
      final resolution = service.planCopies(<PluginPresentationAssetSelection>[
        selection(packagePath: path),
      ]);

      final rejected = resolution as PluginPresentationAssetCopyRejected;
      expect(rejected.issues.single.code, 'unsafe-asset-path', reason: path);
      expect(rejected.issues.single.targetsPackagePath, isTrue);
    }
  });

  test('rejects a missing Claude prefix and non-image asset extensions', () {
    fileSystem.file('/workspace/source.png').writeAsBytesSync(<int>[1]);
    for (final (role, path, code)
        in <(PluginPresentationAssetRole, String, String)>[
          (
            PluginPresentationAssetRole.icon,
            'assets/icon.png',
            'unsafe-asset-path',
          ),
          (
            PluginPresentationAssetRole.icon,
            './assets/icon.txt',
            'invalid-asset-type',
          ),
          (
            PluginPresentationAssetRole.logo,
            'assets/logo.gif',
            'invalid-asset-type',
          ),
        ]) {
      final resolution = service.planCopies(<PluginPresentationAssetSelection>[
        selection(role: role, packagePath: path),
      ]);

      final rejected = resolution as PluginPresentationAssetCopyRejected;
      expect(
        rejected.issues.map((issue) => issue.code),
        contains(code),
        reason: path,
      );
    }
  });

  test(
    'rejects duplicate asset destinations and basenames case-insensitively',
    () {
      fileSystem.file('/workspace/one.png').writeAsBytesSync(<int>[1]);
      fileSystem.file('/workspace/two.png').writeAsBytesSync(<int>[2]);

      for (final paths in <(String, String)>[
        ('./assets/icon.png', 'assets/icon.png'),
        ('./assets/icons/ICON.png', 'assets/other/icon.png'),
      ]) {
        final resolution = service.planCopies(
          <PluginPresentationAssetSelection>[
            selection(packagePath: paths.$1, sourcePath: '/workspace/one.png'),
            selection(
              role: PluginPresentationAssetRole.logo,
              packagePath: paths.$2,
              sourcePath: '/workspace/two.png',
            ),
          ],
        );

        final rejected = resolution as PluginPresentationAssetCopyRejected;
        expect(
          rejected.issues.map((issue) => issue.code),
          anyOf(
            contains('asset-destination-collision'),
            contains('asset-basename-collision'),
          ),
          reason: '$paths',
        );
      }
    },
  );

  test('rejects per-file and aggregate byte budgets before admission', () {
    final bounded = PluginPresentationAssetService(
      fileSystem: fileSystem,
      maxFileBytes: 3,
      maxAggregateBytes: 5,
    );
    fileSystem.file('/workspace/large.png').writeAsBytesSync(<int>[1, 2, 3, 4]);
    fileSystem.file('/workspace/one.png').writeAsBytesSync(<int>[1, 2, 3]);
    fileSystem.file('/workspace/two.png').writeAsBytesSync(<int>[4, 5, 6]);

    final tooLarge = bounded.planCopies(<PluginPresentationAssetSelection>[
      selection(sourcePath: '/workspace/large.png'),
    ]);
    expect(
      (tooLarge as PluginPresentationAssetCopyRejected).issues.single.code,
      'asset-file-budget-exceeded',
    );

    final overAggregate = bounded.planCopies(<PluginPresentationAssetSelection>[
      selection(
        packagePath: './assets/one.png',
        sourcePath: '/workspace/one.png',
      ),
      selection(
        role: PluginPresentationAssetRole.logo,
        packagePath: 'assets/two.png',
        sourcePath: '/workspace/two.png',
      ),
    ]);
    expect(
      (overAggregate as PluginPresentationAssetCopyRejected).issues.single.code,
      'asset-aggregate-budget-exceeded',
    );
  });

  test(
    'rejects missing and unreadable sources without secret file contents',
    () {
      final resolution = service.planCopies(<PluginPresentationAssetSelection>[
        selection(sourcePath: '/workspace/missing.png'),
      ]);

      final rejected = resolution as PluginPresentationAssetCopyRejected;
      expect(rejected.issues.single.code, 'invalid-source-file');
      expect(rejected.issues.single.message, isNot(contains('missing.png')));
    },
  );
}
