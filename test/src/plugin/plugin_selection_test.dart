import 'package:agent_resource/src/pack/pack_models.dart';
import 'package:agent_resource/src/plugin/plugin_candidate_discovery.dart';
import 'package:agent_resource/src/plugin/plugin_selection.dart';
import 'package:agent_resource/src/plugin/portable_plugin_package_report.dart';
import 'package:agent_resource/src/skill_validation.dart';
import 'package:mamba/mamba.dart' show MambaException;
import 'package:test/test.dart';

PluginCandidate _candidate(String root, String? name, {bool valid = true}) =>
    PluginCandidate(
      root: root,
      path: '/source/$root',
      report: PortablePluginPackageReport(
        root: '/source/$root',
        diagnostics: [
          if (!valid)
            ValidationDiagnostic(
              code: 'PLUGIN_MANIFEST_INVALID',
              category: DiagnosticCategory.specification,
              severity: DiagnosticSeverity.error,
              field: null,
              message: 'The manifest is invalid.',
            ),
        ],
        manifestName: name,
        skills: const [],
        mcpState: PortablePluginMcpState.absent,
        mcpServerNames: const [],
        extensionNamespaces: const [],
      ),
    );

Matcher _refusal(String message) => throwsA(
  isA<MambaException>()
      .having(
        (error) => error.exitCode,
        'exitCode',
        PackProcessStatus.invalidInput.code,
      )
      .having((error) => error.message, 'message', contains(message)),
);

List<String> _roots(List<PluginCandidate> selected) => [
  for (final candidate in selected) candidate.root,
];

void main() {
  group('resolvePluginSelection', () {
    final review = _candidate('plugins/review-kit', 'review-kit');
    final ship = _candidate('plugins/ship-kit', 'ship-kit');
    final forkA = _candidate('vendor-a/lint', 'lint-kit');
    final forkB = _candidate('vendor-b/lint', 'lint-kit');
    final broken = _candidate('plugins/broken', null, valid: false);

    test('a unique manifest name selects its candidate', () {
      expect(_roots(resolvePluginSelection([review, ship], ['ship-kit'])), [
        'plugins/ship-kit',
      ]);
    });

    test('an exact Pack-relative root selects its candidate', () {
      expect(
        _roots(resolvePluginSelection([review, ship], ['plugins/review-kit'])),
        ['plugins/review-kit'],
      );
    });

    test('selections keep candidate order and collapse duplicates', () {
      expect(
        _roots(
          resolvePluginSelection(
            [review, ship],
            ['ship-kit', 'review-kit', 'plugins/ship-kit'],
          ),
        ),
        ['plugins/review-kit', 'plugins/ship-kit'],
      );
    });

    test('a colliding manifest name requires the exact root', () {
      expect(
        () => resolvePluginSelection([forkA, forkB], ['lint-kit']),
        _refusal('vendor-a/lint, vendor-b/lint'),
      );
      expect(
        _roots(resolvePluginSelection([forkA, forkB], ['vendor-b/lint'])),
        ['vendor-b/lint'],
      );
    });

    test('a selector naming one root and another name is ambiguous', () {
      final rootNamed = _candidate('ship-kit', 'harbor');

      expect(
        () => resolvePluginSelection([rootNamed, ship], ['ship-kit']),
        _refusal('ambiguous'),
      );
    });

    test('an unknown selector refuses', () {
      expect(
        () => resolvePluginSelection([review], ['missing-kit']),
        _refusal('missing-kit'),
      );
    });

    test('a selected invalid package refuses', () {
      expect(
        () => resolvePluginSelection([review, broken], ['plugins/broken']),
        _refusal('plugins/broken'),
      );
    });

    test('a bad unselected candidate does not invalidate a selection', () {
      expect(_roots(resolvePluginSelection([broken, review], ['review-kit'])), [
        'plugins/review-kit',
      ]);
    });

    test('an invalid candidate sharing a name still forces the root', () {
      final invalidTwin = _candidate(
        'old/review-kit',
        'review-kit',
        valid: false,
      );

      expect(
        () => resolvePluginSelection([review, invalidTwin], ['review-kit']),
        _refusal('old/review-kit, plugins/review-kit'),
      );
      expect(
        _roots(
          resolvePluginSelection([review, invalidTwin], ['plugins/review-kit']),
        ),
        ['plugins/review-kit'],
      );
    });

    test('two selected roots with one manifest name conflict', () {
      expect(
        () => resolvePluginSelection(
          [forkA, forkB],
          ['vendor-a/lint', 'vendor-b/lint'],
        ),
        _refusal('lint-kit'),
      );
    });

    test('there is no implicit selection of every Plugin', () {
      expect(
        () => resolvePluginSelection([review, ship], const []),
        _refusal('explicit'),
      );
    });
  });
}
