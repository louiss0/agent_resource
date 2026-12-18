import 'package:agent_resource/src/plugin/plugin_creation_metadata.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/services/plugin_metadata_presentation_service.dart';
import 'package:agent_resource/src/services/plugin_presentation_asset_service.dart';
import 'package:file/memory.dart';
import 'package:test/test.dart';

void main() {
  late MemoryFileSystem fileSystem;
  late PluginMetadataPresentationService service;

  setUp(() {
    fileSystem = MemoryFileSystem(style: FileSystemStyle.posix);
    fileSystem.directory('/workspace').createSync(recursive: true);
    fileSystem.currentDirectory = fileSystem.directory('/workspace');
    service = PluginMetadataPresentationService(
      assetService: PluginPresentationAssetService(fileSystem: fileSystem),
    );
  });

  PluginMetadataPresentationSeed seed({
    PluginTarget target = PluginTarget.claude,
    String description = '',
  }) => PluginMetadataPresentationSeed(
    packageName: 'demo-plugin',
    description: description,
    target: target,
  );

  group('metadata conversion', () {
    test('a declined gate emits only the package name and positional description seed', () {
      final resolution = service.resolveMetadata(
        seed(description: 'Positional description'),
        const PluginMetadataAnswers(
          configure: false,
          version: '9.9.9',
          keywords: 'ignored',
        ),
      );

      final accepted = resolution as PluginMetadataAccepted;
      expect(accepted.metadata.name, 'demo-plugin');
      expect(accepted.metadata.description, 'Positional description');
      expect(accepted.metadata.version, isNull);
      expect(accepted.metadata.keywords, isNull);
    });

    test(
      'trims scalar answers and omits blank optional scalar and list answers',
      () {
        final resolution = service.resolveMetadata(
          seed(),
          const PluginMetadataAnswers(
            configure: true,
            version: ' 1.2.0 ',
            description: '  A demo plugin  ',
            authorName: ' Ada Lovelace ',
            authorEmail: ' ada@example.com ',
            authorUrl: ' https://example.com/ada ',
            homepage: ' https://example.com ',
            repository: ' https://example.com/repo ',
            license: ' MIT ',
            keywords: ' \n \t ',
          ),
        );

        final metadata = (resolution as PluginMetadataAccepted).metadata;
        expect(metadata.version, '1.2.0');
        expect(metadata.description, 'A demo plugin');
        expect(metadata.author?.name, 'Ada Lovelace');
        expect(metadata.author?.email, 'ada@example.com');
        expect(metadata.author?.url, 'https://example.com/ada');
        expect(metadata.homepage, 'https://example.com');
        expect(metadata.repository, 'https://example.com/repo');
        expect(metadata.license, 'MIT');
        expect(metadata.keywords, isNull);
      },
    );

    test('parses newline keywords preserving commas, spaces, order and rejecting exact duplicates', () {
      final valid = service.resolveMetadata(
        seed(),
        const PluginMetadataAnswers(
          configure: true,
          keywords: 'first, with comma\nsecond keyword\nthird',
        ),
      );
      expect((valid as PluginMetadataAccepted).metadata.keywords, <String>[
        'first, with comma',
        'second keyword',
        'third',
      ]);

      final duplicate = service.resolveMetadata(
        seed(),
        const PluginMetadataAnswers(
          configure: true,
          keywords: 'same\nother\nsame',
        ),
      );
      final rejected = duplicate as PluginMetadataRejected;
      expect(rejected.issues.single.label, metadataKeywordsLabel);
      expect(rejected.issues.single.code, 'duplicate-keyword');
    });

    test('requires an author name when author email or URL is present', () {
      for (final answers in <PluginMetadataAnswers>[
        const PluginMetadataAnswers(
          configure: true,
          authorEmail: 'ada@example.com',
        ),
        const PluginMetadataAnswers(
          configure: true,
          authorUrl: 'https://example.com',
        ),
      ]) {
        final resolution = service.resolveMetadata(seed(), answers);
        final rejected = resolution as PluginMetadataRejected;
        expect(rejected.issues.single.label, metadataAuthorNameLabel);
        expect(rejected.issues.single.code, 'author-name-required');
      }
    });
  });

  group('presentation conversion', () {
    test(
      'a declined or unsupported gate ignores every presentation answer',
      () {
        for (final (target, configure) in <(PluginTarget, bool)>[
          (PluginTarget.claude, false),
          (PluginTarget.portable, false),
          (PluginTarget.portable, true),
        ]) {
          final resolution = service.resolvePresentation(
            seed(target: target),
            PluginPresentationAnswers(
              configure: configure,
              displayName: 'Ignored',
              documentationUrl: 'not-a-url',
            ),
          );

          expect(
            (resolution as PluginPresentationAccepted).presentation,
            isNull,
            reason: '${target.name} configure=$configure',
          );
        }
      },
    );

    test('converts Claude presentation, strict URLs, and the conventional icon asset', () {
      final bytes = <int>[1, 2, 3, 4];
      fileSystem.file('/workspace/icon-source.png').writeAsBytesSync(bytes);

      final resolution = service.resolvePresentation(
        seed(),
        const PluginPresentationAnswers(
          configure: true,
          displayName: ' Demo Plugin ',
          iconPackagePath: './assets/icon.png',
          iconSourcePath: '/workspace/icon-source.png',
          documentationUrl: 'https://example.com/docs',
          supportUrl: 'https://example.com/support',
          privacyPolicyUrl: 'https://example.com/privacy',
          termsOfServiceUrl: 'https://example.com/terms',
        ),
      );

      final presentation =
          (resolution as PluginPresentationAccepted).presentation!;
      expect(presentation.displayName, 'Demo Plugin');
      expect(presentation.icon?.packagePath, './assets/icon.png');
      expect(presentation.icon?.bytes, bytes);
      expect(presentation.documentationUrl, 'https://example.com/docs');
      expect(presentation.supportUrl, 'https://example.com/support');
      expect(presentation.privacyPolicyUrl, 'https://example.com/privacy');
      expect(presentation.termsOfServiceUrl, 'https://example.com/terms');
      expect(presentation.logo, isNull);
      expect(presentation.suggestedPrompts, isNull);
    });

    test('accepts strict absolute HTTP presentation URLs while rejecting userinfo and fragments', () {
      final resolution = service.resolvePresentation(
        seed(),
        const PluginPresentationAnswers(
          configure: true,
          documentationUrl: 'http://example.com/docs',
        ),
      );

      final presentation =
          (resolution as PluginPresentationAccepted).presentation!;
      expect(presentation.documentationUrl, 'http://example.com/docs');
    });

    test('blank Claude presentation fields are absent and a blank icon path omits the asset', () {
      final resolution = service.resolvePresentation(
        seed(),
        const PluginPresentationAnswers(
          configure: true,
          iconPackagePath: '  ',
          iconSourcePath: '/workspace/missing.png',
          documentationUrl: ' ',
        ),
      );

      final presentation =
          (resolution as PluginPresentationAccepted).presentation;
      expect(presentation, isNull);
    });

    test('rejects non-strict Claude URLs on their own labels without echoing values', () {
      final resolution = service.resolvePresentation(
        seed(),
        const PluginPresentationAnswers(
          configure: true,
          documentationUrl: 'ftp://example.com/docs',
          supportUrl: 'ftp://example.com/support',
          privacyPolicyUrl: 'https://user@example.com/privacy',
          termsOfServiceUrl: 'https://example.com/terms#fragment',
        ),
      );

      final rejected = resolution as PluginPresentationRejected;
      expect(
        rejected.issues.map((issue) => issue.label),
        containsAll(<String>[
          presentationDocumentationUrlLabel,
          presentationSupportUrlLabel,
          presentationPrivacyPolicyUrlLabel,
          presentationTermsOfServiceUrlLabel,
        ]),
      );
      expect(
        rejected.issues.every((issue) => issue.code == 'invalid-url'),
        isTrue,
      );
      final messages = rejected.issues.map((issue) => issue.message).join('\n');
      expect(messages, isNot(contains('user@example.com')));
      expect(messages, isNot(contains('#fragment')));
    });

    test(
      'requires a source file when an icon or logo reference is nonblank',
      () {
        final resolution = service.resolvePresentation(
          seed(),
          const PluginPresentationAnswers(
            configure: true,
            iconPackagePath: './assets/icon.png',
          ),
        );

        final rejected = resolution as PluginPresentationRejected;
        expect(rejected.issues.single.label, presentationIconSourceLabel);
        expect(rejected.issues.single.code, 'asset-source-required');
      },
    );

    test('converts Antigravity presentation and newline suggested prompts', () {
      fileSystem.file('/workspace/logo.png').writeAsBytesSync(<int>[9, 8]);

      final resolution = service.resolvePresentation(
        seed(target: PluginTarget.antigravity),
        const PluginPresentationAnswers(
          configure: true,
          displayName: 'Demo Plugin',
          logoPackagePath: 'assets/logo.png',
          logoSourcePath: '/workspace/logo.png',
          suggestedPrompts: 'Try this, with comma\nThen this',
        ),
      );

      final presentation =
          (resolution as PluginPresentationAccepted).presentation!;
      expect(presentation.logo?.packagePath, 'assets/logo.png');
      expect(presentation.logo?.bytes, <int>[9, 8]);
      expect(presentation.suggestedPrompts, <String>[
        'Try this, with comma',
        'Then this',
      ]);
      expect(presentation.icon, isNull);
    });

    test('rejects duplicate and more than three suggested prompts', () {
      for (final (prompts, code) in <(String, String)>[
        ('same\nsame', 'duplicate-suggested-prompt'),
        ('one\ntwo\nthree\nfour', 'too-many-suggested-prompts'),
      ]) {
        final resolution = service.resolvePresentation(
          seed(target: PluginTarget.antigravity),
          PluginPresentationAnswers(configure: true, suggestedPrompts: prompts),
        );

        final rejected = resolution as PluginPresentationRejected;
        expect(rejected.issues.single.label, presentationSuggestedPromptsLabel);
        expect(rejected.issues.single.code, code);
      }
    });

    test(
      'maps asset admission failures to the package path or source field',
      () {
        fileSystem.directory('/workspace/not-a-file').createSync();
        final resolution = service.resolvePresentation(
          seed(target: PluginTarget.antigravity),
          const PluginPresentationAnswers(
            configure: true,
            logoPackagePath: '../logo.png',
            logoSourcePath: '/workspace/not-a-file',
          ),
        );

        final rejected = resolution as PluginPresentationRejected;
        expect(
          rejected.issues.map((issue) => issue.label),
          containsAll(<String>[
            presentationLogoPackagePathLabel,
            presentationLogoSourceLabel,
          ]),
        );
      },
    );
  });
}
