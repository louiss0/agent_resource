import 'package:agent_resource/src/plugin/plugin_package_report.dart';
import 'package:agent_resource/src/plugin/plugin_target.dart';
import 'package:agent_resource/src/skill_validation.dart';
import 'package:test/test.dart';

ValidationDiagnostic _diagnostic({
  String code = 'PLUGIN_ROOT_MISSING',
  DiagnosticSeverity severity = DiagnosticSeverity.error,
}) => ValidationDiagnostic(
  code: code,
  category: DiagnosticCategory.specification,
  severity: severity,
  field: null,
  message: 'A diagnostic.',
);

PluginPackageReport _report({
  List<ValidationDiagnostic> diagnostics = const [],
  List<PluginPackageSkill> skills = const [],
  List<String> mcpServerNames = const [],
  List<PluginNotAssessedEntry> notAssessed = const [],
}) => PluginPackageReport(
  root: '/pkg',
  target: PluginTarget.claude,
  diagnostics: diagnostics,
  manifestName: 'demo-plugin',
  skills: skills,
  mcpState: PluginPackageMcpState.nonEmpty,
  mcpServerNames: mcpServerNames,
  notAssessed: notAssessed,
);

void main() {
  group('PluginPackageReport', () {
    test('is valid with no diagnostics', () {
      expect(_report().valid, isTrue);
    });

    test('stays valid with warnings only', () {
      final report = _report(
        diagnostics: [
          _diagnostic(
            code: 'PLUGIN_SKILL_MARKER_MISSING',
            severity: DiagnosticSeverity.warning,
          ),
        ],
      );

      expect(report.valid, isTrue);
    });

    test('is invalid with an error diagnostic', () {
      expect(_report(diagnostics: [_diagnostic()]).valid, isFalse);
    });

    test('copies its collections as unmodifiable', () {
      final diagnostics = <ValidationDiagnostic>[_diagnostic()];
      final skills = <PluginPackageSkill>[
        const PluginPackageSkill(name: 'demo', path: 'skills/demo'),
      ];
      final servers = <String>['alpha'];
      final notAssessed = <PluginNotAssessedEntry>[
        const PluginNotAssessedEntry(path: 'hooks', detail: 'Not assessed.'),
      ];
      final report = _report(
        diagnostics: diagnostics,
        skills: skills,
        mcpServerNames: servers,
        notAssessed: notAssessed,
      );

      expect(() => diagnostics.add(_diagnostic()), returnsNormally);
      expect(
        () => report.diagnostics.add(_diagnostic()),
        throwsUnsupportedError,
      );
      expect(() => report.skills.add(skills.single), throwsUnsupportedError);
      expect(() => report.mcpServerNames.add('beta'), throwsUnsupportedError);
      expect(
        () => report.notAssessed.add(notAssessed.single),
        throwsUnsupportedError,
      );
      expect(report.diagnostics, hasLength(1));
    });

    test('serializes the common report shape', () {
      final report = _report(
        diagnostics: [_diagnostic()],
        skills: const [PluginPackageSkill(name: 'demo', path: 'skills/demo')],
        mcpServerNames: const ['alpha'],
        notAssessed: const [
          PluginNotAssessedEntry(path: 'hooks', detail: 'Not assessed.'),
        ],
      );

      final json = report.toJson();

      expect(json['root'], '/pkg');
      expect(json['target'], 'claude');
      expect(json['valid'], isFalse);
      expect(json['manifestName'], 'demo-plugin');
      expect(json['skills'], [
        {'name': 'demo', 'path': 'skills/demo'},
      ]);
      expect(json['agents'], isEmpty);
      expect(json['mcp'], {
        'state': 'nonEmpty',
        'servers': ['alpha'],
      });
      expect(json['notAssessed'], [
        {'path': 'hooks', 'detail': 'Not assessed.'},
      ]);
      expect(json['diagnostics'], hasLength(1));
    });

    test('serializes agents and the generic user-facing target spelling', () {
      final report = PluginPackageReport(
        root: '/pkg',
        target: PluginTarget.claude,
        diagnostics: const [],
        manifestName: 'demo-plugin',
        skills: const [],
        agents: const [
          PluginPackageAgent(
            name: 'reviewer',
            path: 'agents/reviewer.md',
            layout: 'flat',
          ),
        ],
        mcpState: PluginPackageMcpState.absent,
        mcpServerNames: const [],
        notAssessed: const [],
      );

      final json = report.toJson();

      expect(json['agents'], [
        {'name': 'reviewer', 'path': 'agents/reviewer.md', 'layout': 'flat'},
      ]);

      final generic = PluginPackageReport(
        root: '/pkg',
        target: PluginTarget.portable,
        diagnostics: const [],
        manifestName: 'demo-plugin',
        skills: const [],
        mcpState: PluginPackageMcpState.absent,
        mcpServerNames: const [],
        notAssessed: const [],
      ).toJson();
      expect(generic['target'], 'generic');
      expect(generic['agents'], isEmpty);
    });
  });
}
