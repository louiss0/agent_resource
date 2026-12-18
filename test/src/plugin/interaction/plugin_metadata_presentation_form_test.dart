import 'package:agent_resource/src/plugin/interaction/plugin_metadata_presentation_form.dart';
import 'package:agent_resource/src/plugin/plugin_creation_metadata.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/services/plugin_metadata_presentation_service.dart';
import 'package:agent_resource/src/services/plugin_presentation_asset_service.dart';
import 'package:file/memory.dart';
import 'package:nocterm/nocterm.dart' hide isEmpty, isNotEmpty;
import 'package:noctua/noctua.dart';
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

  PluginMetadataPresentationForm formFor(PluginMetadataPresentationSeed seed) =>
      PluginMetadataPresentationForm(seed: seed, service: service);

  group('metadata form structure', () {
    test(
      'is a PaginatedForm whose gate defaults false and hides details',
      () async {
        await testNocterm('metadata gate default', (tester) async {
          final controller = FormController();
          await tester.pumpComponent(
            formFor(
              seed(),
            ).buildMetadataForm(onSuccess: (_) => null, controller: controller),
          );

          expect(controller.snapshot()[metadataGateLabel], isFalse);
          expect(controller.hasField(metadataVersionLabel), isFalse);
          expect(controller.hasField(metadataKeywordsLabel), isFalse);
        });
      },
    );

    test('accepting the gate mounts detail fields in declaration order with the positional description seed', () async {
      await testNocterm('metadata detail order', (tester) async {
        final controller = FormController();
        await tester.pumpComponent(
          formFor(
            seed(description: 'Positional description'),
          ).buildMetadataForm(onSuccess: (_) => null, controller: controller),
        );

        await tester.sendEnter(); // toggle the focused metadata gate on
        await tester.pump();

        expect(controller.snapshot()[metadataGateLabel], isTrue);
        final keys = controller.snapshot().keys.toList();
        expect(
          keys,
          containsAllInOrder(<String>[
            metadataGateLabel,
            metadataVersionLabel,
            metadataDescriptionLabel,
            metadataAuthorNameLabel,
            metadataAuthorEmailLabel,
            metadataAuthorUrlLabel,
            metadataHomepageLabel,
            metadataRepositoryLabel,
            metadataLicenseLabel,
            metadataKeywordsLabel,
          ]),
        );
        expect(
          controller.snapshot()[metadataDescriptionLabel],
          'Positional description',
        );
      });
    });
  });

  group('presentation form structure', () {
    test('the presentation step is absent for the generic target', () {
      expect(
        formFor(seed(target: PluginTarget.portable)).hasPresentationForm,
        isFalse,
      );
      expect(
        formFor(seed(target: PluginTarget.claude)).hasPresentationForm,
        isTrue,
      );
      expect(
        formFor(seed(target: PluginTarget.antigravity)).hasPresentationForm,
        isTrue,
      );
      expect(
        formFor(seed(target: PluginTarget.portable)).steps(),
        hasLength(1),
      );
      expect(formFor(seed(target: PluginTarget.claude)).steps(), hasLength(2));
      expect(
        formFor(seed(target: PluginTarget.antigravity)).steps(),
        hasLength(2),
      );
    });

    test('the Claude gate defaults false; accepting it shows conventional icon fields and strict URL fields', () async {
      await testNocterm('claude presentation fields', (tester) async {
        final controller = FormController();
        await tester.pumpComponent(
          formFor(seed()).buildPresentationForm(
            onSuccess: (_) => null,
            controller: controller,
          ),
        );

        expect(controller.snapshot()[presentationGateLabel], isFalse);
        expect(controller.hasField(presentationDisplayNameLabel), isFalse);

        await tester.sendEnter();
        await tester.pump();

        expect(
          controller.snapshot()[presentationIconPackagePathLabel],
          './assets/icon.png',
        );
        final keys = controller.snapshot().keys.toList();
        expect(
          keys,
          containsAllInOrder(<String>[
            presentationGateLabel,
            presentationDisplayNameLabel,
            presentationIconPackagePathLabel,
            presentationIconSourceLabel,
            presentationDocumentationUrlLabel,
            presentationSupportUrlLabel,
            presentationPrivacyPolicyUrlLabel,
            presentationTermsOfServiceUrlLabel,
          ]),
        );
      });
    });

    test('the Antigravity presentation form uses the conventional logo path and newline prompts', () async {
      await testNocterm('antigravity presentation fields', (tester) async {
        final controller = FormController();
        await tester.pumpComponent(
          formFor(seed(target: PluginTarget.antigravity)).buildPresentationForm(
            onSuccess: (_) => null,
            controller: controller,
          ),
        );

        await tester.sendEnter();
        await tester.pump();

        expect(
          controller.snapshot()[presentationLogoPackagePathLabel],
          'assets/logo.png',
        );
        expect(controller.hasField(presentationLogoSourceLabel), isTrue);
        expect(controller.hasField(presentationSuggestedPromptsLabel), isTrue);
        expect(controller.hasField(presentationIconPackagePathLabel), isFalse);
        expect(controller.hasField(presentationDocumentationUrlLabel), isFalse);
      });
    });

    test('blanking the asset package path unmounts the matching file picker', () async {
      await testNocterm('asset picker follows reference', (tester) async {
        final controller = FormController();
        await tester.pumpComponent(
          formFor(seed()).buildPresentationForm(
            onSuccess: (_) => null,
            controller: controller,
          ),
        );
        await tester.sendEnter(); // gate on
        await tester.pump();
        expect(controller.hasField(presentationIconSourceLabel), isTrue);

        // Focus the package-path input directly, clear its conventional value,
        // then verify the picker unmounts.
        expect(
          controller.revealField(presentationIconPackagePathLabel),
          isTrue,
        );
        await tester.pump();
        await tester.sendKey(LogicalKey.end);
        for (
          var index = 0;
          index < conventionalClaudeIconPackagePath.length;
          index++
        ) {
          await tester.sendBackspace();
        }
        await tester.pump();

        expect(controller.hasField(presentationIconSourceLabel), isFalse);
      });
    });
  });

  group('validation and interpretation', () {
    test('maps metadata failures to label-targeted ValidationIssues', () {
      final form = formFor(seed()).buildMetadataForm(onSuccess: (_) => null);

      final result = form.validate!(<String, Object?>{
        metadataGateLabel: true,
        metadataAuthorEmailLabel: 'ada@example.com',
      });

      final failure = result as ValidationFailure;
      expect(failure.issues.single.label, metadataAuthorNameLabel);
    });

    test('extracts file-picker values without exposing file contents', () {
      fileSystem
          .file('/workspace/icon.png')
          .writeAsStringSync('secret image bytes');
      final interaction = formFor(seed());

      final presentation = interaction.interpretPresentationSubmission(
        <String, Object?>{
          presentationGateLabel: true,
          presentationDisplayNameLabel: 'Demo',
          presentationIconPackagePathLabel: './assets/icon.png',
          presentationIconSourceLabel: const FilePathValue(
            '/workspace/icon.png',
            expectedKind: FileSelectionKind.file,
          ),
        },
      );

      expect(presentation?.icon?.bytes, isNotEmpty);
      expect(presentation?.icon?.packagePath, './assets/icon.png');
    });

    test('rejects invalid URLs through the form validation seam', () {
      final form = formFor(seed())
          .buildPresentationForm(onSuccess: (_) => null);

      final result = form.validate!(<String, Object?>{
        presentationGateLabel: true,
        presentationIconPackagePathLabel: '',
        presentationDocumentationUrlLabel: 'https://user@example.com/docs',
      });

      final failure = result as ValidationFailure;
      expect(failure.issues.single.label, presentationDocumentationUrlLabel);
      expect(
        failure.issues.single.message,
        isNot(contains('user@example.com')),
      );
    });
  });
}
