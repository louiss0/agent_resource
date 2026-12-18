import 'package:agent_resource/src/plugin/plugin_creation_metadata.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:test/test.dart';

void main() {
  group(PluginMetadataPresentationSeed, () {
    test('trims the fixed package name and positional description seed', () {
      final seed = PluginMetadataPresentationSeed(
        packageName: '  demo-plugin  ',
        description: '  A demo  ',
        target: PluginTarget.claude,
      );

      expect(seed.packageName, 'demo-plugin');
      expect(seed.description, 'A demo');
    });
  });
  test('uses human-readable wireframe labels as stable submission keys', () {
    expect(metadataGateLabel, 'Configure shared metadata?');
    expect(metadataVersionLabel, 'Version');
    expect(metadataDescriptionLabel, 'Description');
    expect(metadataAuthorNameLabel, 'Author name');
    expect(metadataAuthorEmailLabel, 'Author email');
    expect(metadataAuthorUrlLabel, 'Author URL');
    expect(metadataHomepageLabel, 'Homepage');
    expect(metadataRepositoryLabel, 'Repository');
    expect(metadataLicenseLabel, 'License');
    expect(metadataKeywordsLabel, 'Keywords, one per line');
    expect(presentationGateLabel, 'Configure target presentation?');
    expect(presentationDisplayNameLabel, 'Display name');
    expect(presentationIconPackagePathLabel, 'Icon package path');
    expect(presentationIconSourceLabel, 'Icon source file');
    expect(presentationDocumentationUrlLabel, 'Documentation URL');
    expect(presentationSupportUrlLabel, 'Support URL');
    expect(presentationPrivacyPolicyUrlLabel, 'Privacy-policy URL');
    expect(presentationTermsOfServiceUrlLabel, 'Terms-of-service URL');
    expect(presentationLogoPackagePathLabel, 'Logo package path');
    expect(presentationLogoSourceLabel, 'Logo source file');
    expect(
      presentationSuggestedPromptsLabel,
      'Suggested prompts, one per line',
    );
  });
}
