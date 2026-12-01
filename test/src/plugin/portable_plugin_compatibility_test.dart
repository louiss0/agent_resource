import 'dart:convert';
import 'dart:io';

import 'package:agent_resource/src/harness/harness_id.dart';
import 'package:agent_resource/src/plugin/portable_plugin_compatibility.dart';
import 'package:agent_resource/src/plugin/portable_plugin_package_report.dart';
import 'package:agent_resource/src/plugin/portable_plugin_package_validator.dart';
import 'package:agent_resource/src/skill_validation.dart';
import 'package:mamba/mamba.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../support/trusted_temp.dart';

const _evaluator = PortablePluginCompatibilityEvaluator();

PortablePluginPackageReport _report({
  List<String> skills = const ['review'],
  PortablePluginMcpState mcpState = PortablePluginMcpState.absent,
  List<String> mcpServerNames = const [],
  List<String> extensions = const [],
  bool valid = true,
}) => PortablePluginPackageReport(
  root: '/packs/demo-plugin',
  diagnostics: [
    if (!valid)
      ValidationDiagnostic(
        code: 'PLUGIN_MANIFEST_NAME',
        category: DiagnosticCategory.specification,
        severity: DiagnosticSeverity.error,
        field: 'name',
        message: 'The manifest name is invalid.',
      ),
  ],
  manifestName: 'demo-plugin',
  skills: [
    for (final skill in skills)
      PortablePluginSkill(name: skill, path: 'skills/$skill'),
  ],
  mcpState: mcpState,
  mcpServerNames: mcpServerNames,
  extensionNamespaces: [
    for (final namespace in extensions)
      PortablePluginExtensionNamespace(
        namespace: namespace,
        sources: {PortablePluginExtensionSource.manifest},
      ),
  ],
);

List<PortablePluginIncompatibility> _codes(PortablePluginLaneResult result) => [
  for (final reason in result.reasons) reason.code,
];

const _linux = PortablePluginClient(version: '9.9.9', platform: 'linux');

void main() {
  group('lanes', () {
    test('only codex, claude and antigravity are Portable Plugin targets', () {
      expect(
        PortablePluginLane.forHarness(HarnessId.codex),
        PortablePluginLane.codex,
      );
      expect(
        PortablePluginLane.forHarness(HarnessId.claude),
        PortablePluginLane.claude,
      );
      expect(
        PortablePluginLane.forHarness(HarnessId.antigravity),
        PortablePluginLane.antigravity,
      );
      expect(PortablePluginLane.forHarness(HarnessId.pi), isNull);
      expect(PortablePluginLane.forWire('codex'), PortablePluginLane.codex);
      expect(PortablePluginLane.forWire('pi'), isNull);
      expect(PortablePluginLane.forWire('cursor'), isNull);
    });

    test('codex uses the full portable contract', () {
      expect(
        PortablePluginLane.codex.contract,
        PortablePluginContract.fullPortable,
      );
    });

    test('claude and antigravity use the Compatible portable subset', () {
      expect(
        PortablePluginLane.claude.contract,
        PortablePluginContract.compatiblePortableSubset,
      );
      expect(
        PortablePluginLane.antigravity.contract,
        PortablePluginContract.compatiblePortableSubset,
      );
    });

    test(
      'evaluating Pi refuses because Pi is not a Portable Plugin target',
      () {
        expect(
          () => _evaluator.evaluateHarness(_report(), 'pi'),
          throwsA(
            isA<MambaException>().having(
              (error) => error.message,
              'message',
              contains('not a Portable Plugin target'),
            ),
          ),
        );
      },
    );

    test('evaluating an unknown harness refuses', () {
      expect(
        () => _evaluator.evaluateHarness(_report(), 'cursor'),
        throwsA(
          isA<MambaException>().having(
            (error) => error.message,
            'message',
            contains('not a Portable Plugin target'),
          ),
        ),
      );
    });

    test('evaluating a target harness by wire name names its lane', () {
      final result = _evaluator.evaluateHarness(_report(), 'antigravity');

      expect(result.lane, PortablePluginLane.antigravity);
    });
  });

  group('codex full portable contract', () {
    test('a valid package is compatible', () {
      final result = _evaluator.evaluate(_report(), PortablePluginLane.codex);

      expect(result.lane, PortablePluginLane.codex);
      expect(result.contract, PortablePluginContract.fullPortable);
      expect(result.compatible, isTrue);
      expect(result.reasons, isEmpty);
    });

    test('non-empty MCP and any extension stay within the full contract', () {
      final result = _evaluator.evaluate(
        _report(
          skills: const [],
          mcpState: PortablePluginMcpState.nonEmpty,
          mcpServerNames: const ['search'],
          extensions: const ['com.openai.codex', 'com.example.client'],
        ),
        PortablePluginLane.codex,
      );

      expect(result.compatible, isTrue);
      expect(result.reasons, isEmpty);
    });

    test('an invalid package is incompatible', () {
      final result = _evaluator.evaluate(
        _report(valid: false),
        PortablePluginLane.codex,
      );

      expect(result.compatible, isFalse);
      expect(_codes(result), [PortablePluginIncompatibility.invalidPackage]);
    });
  });

  group('Compatible portable subset', () {
    for (final lane in [
      PortablePluginLane.claude,
      PortablePluginLane.antigravity,
    ]) {
      group(lane.name, () {
        test('a Skill package without mcp.json is compatible', () {
          final result = _evaluator.evaluate(_report(), lane);

          expect(result.lane, lane);
          expect(
            result.contract,
            PortablePluginContract.compatiblePortableSubset,
          );
          expect(result.compatible, isTrue);
          expect(result.reasons, isEmpty);
        });

        test('a valid empty mcp.json is compatible', () {
          final result = _evaluator.evaluate(
            _report(mcpState: PortablePluginMcpState.empty),
            lane,
          );

          expect(result.compatible, isTrue);
        });

        test('a non-empty mcp.json is incompatible', () {
          final result = _evaluator.evaluate(
            _report(
              mcpState: PortablePluginMcpState.nonEmpty,
              mcpServerNames: const ['search'],
            ),
            lane,
          );

          expect(result.compatible, isFalse);
          expect(_codes(result), [
            PortablePluginIncompatibility.nonEmptyMcpServers,
          ]);
          expect(result.reasons.single.message, contains('search'));
        });

        test('an invalid mcp.json is incompatible', () {
          final result = _evaluator.evaluate(
            _report(mcpState: PortablePluginMcpState.invalid, valid: false),
            lane,
          );

          expect(result.compatible, isFalse);
          expect(_codes(result), [
            PortablePluginIncompatibility.invalidPackage,
            PortablePluginIncompatibility.invalidMcpConfiguration,
          ]);
        });

        test('a package without a consumable Skill is incompatible', () {
          final result = _evaluator.evaluate(
            _report(skills: const [], mcpState: PortablePluginMcpState.empty),
            lane,
          );

          expect(result.compatible, isFalse);
          expect(_codes(result), [
            PortablePluginIncompatibility.noConsumableBehavior,
          ]);
        });

        test('foreign extension namespaces are ignored', () {
          final evaluator = PortablePluginCompatibilityEvaluator(
            qualifications: PortablePluginQualificationTable(
              lanes: {
                lane: PortablePluginLaneQualification(
                  implementedExtensionNamespaces: const {'com.target.client'},
                ),
              },
            ),
          );

          final result = evaluator.evaluate(
            _report(extensions: const ['com.example.client']),
            lane,
          );

          expect(result.compatible, isTrue);
          expect(result.ignoredExtensions, ['com.example.client']);
          expect(result.qualifiedExtensions, isEmpty);
        });

        test('every reason is reported together', () {
          final evaluator = PortablePluginCompatibilityEvaluator(
            qualifications: PortablePluginQualificationTable(
              lanes: {
                lane: PortablePluginLaneQualification(
                  implementedExtensionNamespaces: const {'com.target.client'},
                ),
              },
            ),
          );

          final result = evaluator.evaluate(
            _report(
              skills: const [],
              mcpState: PortablePluginMcpState.nonEmpty,
              mcpServerNames: const ['search'],
              extensions: const ['com.target.client'],
              valid: false,
            ),
            lane,
          );

          expect(_codes(result), [
            PortablePluginIncompatibility.invalidPackage,
            PortablePluginIncompatibility.nonEmptyMcpServers,
            PortablePluginIncompatibility.unqualifiedTargetExtension,
            PortablePluginIncompatibility.noConsumableBehavior,
          ]);
        });
      });
    }
  });

  group('qualification table', () {
    const target = 'com.target.client';

    PortablePluginCompatibilityEvaluator qualifiedFor(
      PortablePluginLane lane, {
      Set<String> extensions = const {target},
    }) => PortablePluginCompatibilityEvaluator(
      qualifications: PortablePluginQualificationTable(
        lanes: {
          lane: PortablePluginLaneQualification(
            implementedExtensionNamespaces: const {target},
            clients: [
              PortablePluginClientQualification(
                version: _linux.version,
                platform: _linux.platform,
                extensionNamespaces: extensions,
              ),
            ],
          ),
        },
      ),
    );

    test('defaults to nothing qualified', () {
      const table = PortablePluginQualificationTable.none;

      for (final lane in PortablePluginLane.values) {
        expect(table.implementsExtension(lane, target), isFalse);
        expect(table.qualifiesClient(lane, _linux), isFalse);
        expect(table.qualifiesExtension(lane, _linux, target), isFalse);
      }
      expect(
        const PortablePluginCompatibilityEvaluator().qualifications,
        same(PortablePluginQualificationTable.none),
      );
    });

    test('a target-implemented extension refuses without a client', () {
      final result = qualifiedFor(PortablePluginLane.claude).evaluate(
        _report(extensions: const [target]),
        PortablePluginLane.claude,
      );

      expect(result.compatible, isFalse);
      expect(_codes(result), [
        PortablePluginIncompatibility.unqualifiedTargetExtension,
      ]);
      expect(result.reasons.single.namespace, target);
      expect(result.clientQualification, PortablePluginClientState.unobserved);
    });

    test(
      'a target-implemented extension refuses for an unqualified client',
      () {
        final result = qualifiedFor(PortablePluginLane.claude).evaluate(
          _report(extensions: const [target]),
          PortablePluginLane.claude,
          client: const PortablePluginClient(
            version: '9.9.10',
            platform: 'linux',
          ),
        );

        expect(_codes(result), [
          PortablePluginIncompatibility.unqualifiedTargetExtension,
        ]);
        expect(
          result.clientQualification,
          PortablePluginClientState.unqualified,
        );
      },
    );

    test('a qualified client must qualify that exact extension', () {
      final result =
          qualifiedFor(
            PortablePluginLane.claude,
            extensions: const {},
          ).evaluate(
            _report(extensions: const [target]),
            PortablePluginLane.claude,
            client: _linux,
          );

      expect(_codes(result), [
        PortablePluginIncompatibility.unqualifiedTargetExtension,
      ]);
      expect(result.clientQualification, PortablePluginClientState.qualified);
    });

    test('a qualified target extension is included', () {
      final result = qualifiedFor(PortablePluginLane.antigravity).evaluate(
        _report(extensions: const [target]),
        PortablePluginLane.antigravity,
        client: _linux,
      );

      expect(result.compatible, isTrue);
      expect(result.qualifiedExtensions, [target]);
    });

    test('a qualified target extension alone is consumable behavior', () {
      final result = qualifiedFor(PortablePluginLane.claude).evaluate(
        _report(skills: const [], extensions: const [target]),
        PortablePluginLane.claude,
        client: _linux,
      );

      expect(result.compatible, isTrue);
      expect(result.reasons, isEmpty);
    });

    test('qualification for one lane never applies to another', () {
      final result = qualifiedFor(PortablePluginLane.claude).evaluate(
        _report(skills: const [], extensions: const [target]),
        PortablePluginLane.antigravity,
        client: _linux,
      );

      expect(result.compatible, isFalse);
      expect(result.qualifiedExtensions, isEmpty);
      expect(_codes(result), [
        PortablePluginIncompatibility.unqualifiedTargetExtension,
        PortablePluginIncompatibility.noConsumableBehavior,
      ]);
    });

    test('without lane evidence an extension is never presumed foreign', () {
      for (final lane in [
        PortablePluginLane.claude,
        PortablePluginLane.antigravity,
      ]) {
        final result = const PortablePluginCompatibilityEvaluator().evaluate(
          _report(extensions: const [target]),
          lane,
          client: _linux,
        );

        expect(result.compatible, isFalse, reason: lane.name);
        expect(result.ignoredExtensions, isEmpty);
        expect(_codes(result), [
          PortablePluginIncompatibility.unqualifiedTargetExtension,
        ]);
        expect(result.reasons.single.namespace, target);
        expect(result.reasons.single.message, contains('foreign'));
      }
    });

    test('lane evidence that implements nothing proves every namespace '
        'foreign', () {
      final result =
          PortablePluginCompatibilityEvaluator(
            qualifications: PortablePluginQualificationTable(
              lanes: {
                PortablePluginLane.antigravity:
                    PortablePluginLaneQualification(),
              },
            ),
          ).evaluate(
            _report(extensions: const [target]),
            PortablePluginLane.antigravity,
          );

      expect(result.compatible, isTrue);
      expect(result.ignoredExtensions, [target]);
    });

    test('a client-qualified extension counts as target-implemented', () {
      final table = PortablePluginQualificationTable(
        lanes: {
          PortablePluginLane.claude: PortablePluginLaneQualification(
            clients: [
              PortablePluginClientQualification(
                version: _linux.version,
                platform: _linux.platform,
                extensionNamespaces: const {target},
              ),
            ],
          ),
        },
      );

      expect(
        table.implementsExtension(PortablePluginLane.claude, target),
        isTrue,
      );
      final result = PortablePluginCompatibilityEvaluator(qualifications: table)
          .evaluate(
            _report(extensions: const [target]),
            PortablePluginLane.claude,
          );
      expect(_codes(result), [
        PortablePluginIncompatibility.unqualifiedTargetExtension,
      ]);
    });

    test('client qualification is exact on version and platform', () {
      final table = PortablePluginQualificationTable(
        lanes: {
          PortablePluginLane.codex: PortablePluginLaneQualification(
            clients: [
              PortablePluginClientQualification(
                version: _linux.version,
                platform: _linux.platform,
              ),
            ],
          ),
        },
      );

      expect(table.qualifiesClient(PortablePluginLane.codex, _linux), isTrue);
      expect(
        table.qualifiesClient(
          PortablePluginLane.codex,
          const PortablePluginClient(version: '9.9.9', platform: 'windows'),
        ),
        isFalse,
      );
      expect(
        table.qualifiesClient(
          PortablePluginLane.codex,
          const PortablePluginClient(version: '9.9', platform: 'linux'),
        ),
        isFalse,
      );
      expect(table.qualifiesClient(PortablePluginLane.claude, _linux), isFalse);
    });

    test('client qualification is reported but does not decide codex', () {
      final result = _evaluator.evaluate(
        _report(),
        PortablePluginLane.codex,
        client: _linux,
      );

      expect(result.compatible, isTrue);
      expect(result.clientQualification, PortablePluginClientState.unqualified);
    });
  });

  group('result', () {
    test('names the lane, compatibility and every reason', () {
      final result = _evaluator.evaluate(
        _report(
          skills: const [],
          mcpState: PortablePluginMcpState.nonEmpty,
          mcpServerNames: const ['search'],
        ),
        PortablePluginLane.claude,
      );

      final json = result.toJson();

      expect(json['plugin'], 'demo-plugin');
      expect(json['lane'], 'claude');
      expect(json['harness'], 'claude');
      expect(json['contract'], 'compatiblePortableSubset');
      expect(json['compatibility'], 'incompatible');
      expect(json['clientQualification'], 'unobserved');
      expect(
        [
          for (final reason in json['reasons']! as List<Object?>)
            (reason! as Map<String, Object?>)['code'],
        ],
        ['nonEmptyMcpServers', 'noConsumableBehavior'],
      );
    });

    test('compatible is never reported as conformance or runtime loading', () {
      final result = _evaluator.evaluate(_report(), PortablePluginLane.codex);

      final json = result.toJson();

      expect(json['compatibility'], 'compatible');
      expect(json['conformanceClaimed'], isFalse);
      expect(json['runtimeLoadingClaimed'], isFalse);
      expect(json.keys, isNot(contains('conformant')));
      expect(json.keys, isNot(contains('loaded')));
      expect(json.keys, isNot(contains('installed')));
      expect(result.describe(), contains('compatible'));
      expect(result.describe(), contains('not a conformance claim'));
      expect(result.describe(), contains('runtime loading is not verified'));
    });

    test('an incompatible description lists every reason', () {
      final result = _evaluator.evaluate(
        _report(skills: const [], valid: false),
        PortablePluginLane.antigravity,
      );

      final description = result.describe();

      expect(description, contains('incompatible'));
      expect(description, contains('antigravity'));
      for (final reason in result.reasons) {
        expect(description, contains(reason.message));
      }
    });
  });

  group('validated packages', () {
    late String sandbox;

    setUp(() {
      sandbox = createTrustedTempPathSync('portable_plugin_compatibility_');
    });

    tearDown(() {
      Directory(sandbox).deleteSync(recursive: true);
    });

    void writeFile(String path, String content) {
      File(path)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(content);
    }

    test('evaluates every lane from a validator report', () {
      final root = p.join(sandbox, 'demo-plugin');
      writeFile(
        p.join(root, 'plugin.json'),
        jsonEncode({
          r'$schema': portablePluginManifestSchema,
          'name': 'demo-plugin',
        }),
      );
      writeFile(
        p.join(root, 'skills', 'review', 'SKILL.md'),
        '---\nname: review\ndescription: A skill.\n---\n',
      );
      writeFile(
        p.join(root, 'mcp.json'),
        jsonEncode({
          r'$schema': portablePluginMcpSchema,
          'mcpServers': {
            'search': {'type': 'stdio', 'command': 'search'},
          },
        }),
      );
      final report = const PortablePluginPackageValidator().validate(root);
      expect(report.valid, isTrue, reason: '${report.toJson()}');

      final results = {
        for (final lane in PortablePluginLane.values)
          lane: _evaluator.evaluate(report, lane).compatible,
      };

      expect(results, {
        PortablePluginLane.codex: isTrue,
        PortablePluginLane.claude: isFalse,
        PortablePluginLane.antigravity: isFalse,
      });
    });
  });
}
