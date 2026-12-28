import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

// Architecture guardrails for the service layer. These tests read the
// sources directly so a regression fails even when the code still compiles.

String _normalized(String path) => p.normalize(path).replaceAll('\\', '/');

Iterable<String> _intraLibDependencies(String file) sync* {
  final pattern = RegExp("^\\s*(?:import|export)\\s+['\"]([^'\"]+)['\"]");
  for (final line in File(file).readAsStringSync().split('\n')) {
    final match = pattern.firstMatch(line);
    if (match == null) continue;
    final uri = match.group(1)!;
    if (uri.startsWith('dart:')) continue;
    if (uri.startsWith('package:agent_resource/')) {
      yield _normalized(uri.replaceFirst('package:agent_resource/', 'lib/'));
    } else if (!uri.startsWith('package:')) {
      yield _normalized(p.join(p.dirname(file), uri));
    }
  }
}

/// Returns the dependency edges of [file] that [forbidden] rejects.
List<String> _dependencyOffenders(
  String file,
  bool Function(String dependency) forbidden,
) => [
  for (final dependency in _intraLibDependencies(file))
    if (forbidden(dependency)) '$file: $dependency',
];

bool _upperLayerDependency(String dependency) =>
    dependency.contains('lib/src/services/') ||
    dependency.contains('lib/src/conversion/') ||
    dependency.contains('lib/src/authoring/');

/// Returns the intra-lib transitive dependency closure of [roots].
///
/// The scan follows exports as well as imports because either declaration can
/// reintroduce an upper-layer type dependency into a lower layer.
Set<String> _dependencyClosure(Iterable<String> roots) {
  final seen = <String>{};
  final pending = roots.map(_normalized).toList();
  while (pending.isNotEmpty) {
    final file = pending.removeLast();
    if (!seen.add(file)) continue;
    pending.addAll(_intraLibDependencies(file));
  }
  return seen;
}

List<String> _upperLayerClosureOffenders(Iterable<String> roots) =>
    _dependencyClosure(roots).where(_upperLayerDependency).toList()..sort();

void main() {
  group('interaction architecture', () {
    test('production code has no legacy prompt dependency or helpers', () {
      final offenders = <String>[];
      for (final entity in Directory('lib').listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final source = entity.readAsStringSync();
        for (final token in const [
          'package:interact2/',
          'ClixInput(',
          'ClixSelector(',
          'runPrompt(',
        ]) {
          if (source.contains(token)) offenders.add('${entity.path}: $token');
        }
      }
      expect(
        File('pubspec.yaml').readAsStringSync(),
        isNot(contains('interact2:')),
      );
      expect(
        offenders,
        isEmpty,
        reason:
            'Trelis owns prompt interaction and terminal restoration; legacy '
            'prompt dependencies and adapters must not return',
      );
    });

    test('services do not import terminal UI packages', () {
      final servicesDir = Directory('lib/src/services');
      final offenders = <String>[];
      for (final entity in servicesDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final source = entity.readAsStringSync();
        for (final token in const [
          'package:trelis/',
          'package:interact2/',
          'package:nocterm/',
          'package:noctua/',
        ]) {
          if (source.contains(token)) offenders.add('${entity.path}: $token');
        }
      }
      expect(offenders, isEmpty);
    });
  });

  group('service layer boundaries', () {
    final servicesDir = Directory('lib/src/services');

    test('services never import UI components', () {
      final offenders = <String>[];
      for (final entity in servicesDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        offenders.addAll(
          _dependencyOffenders(
            entity.path,
            (dependency) =>
                dependency.contains('/components/') ||
                dependency.endsWith('/components.dart'),
          ),
        );
      }
      expect(
        offenders,
        isEmpty,
        reason:
            'services must receive interactive behavior through injected '
            'callbacks; lib/components wiring belongs to the composition '
            'layer (lib/interactive_prompts.dart)',
      );
    });

    test('ledger store never imports the facade or service layer', () {
      final offenders = _dependencyOffenders(
        'lib/src/lifecycle/ledger_store.dart',
        (dependency) => dependency.contains('lib/src/services/'),
      );
      expect(
        offenders,
        isEmpty,
        reason:
            'the ledger store is a lower layer; cross-scope context resolution '
            'is injected instead of importing the lifecycle facade',
      );
    });

    test(
      'transaction journal never imports the facade, services, or conversion',
      () {
        final offenders = _dependencyOffenders(
          'lib/src/lifecycle/transaction_journal.dart',
          (dependency) =>
              _upperLayerDependency(dependency) ||
              dependency.endsWith('backup_store.dart') ||
              dependency.endsWith('ledger_store.dart'),
        );
        expect(
          offenders,
          isEmpty,
          reason:
              'the transaction journal is a lower layer; cross-route evidence '
              'decoding is injected instead of importing the conversion layer '
              'or the lifecycle facade',
        );
      },
    );

    test('lifecycle store modules never import the facade or upper layers', () {
      const storeModules = <String>[
        'lib/src/lifecycle/management_documents.dart',
        'lib/src/lifecycle/backup_store.dart',
        'lib/src/lifecycle/ledger_store.dart',
        'lib/src/lifecycle/transaction_journal.dart',
      ];
      final offenders = [
        for (final module in storeModules)
          ..._dependencyOffenders(module, _upperLayerDependency),
      ];
      expect(
        offenders,
        isEmpty,
        reason:
            'lifecycle store modules are the lowest layer; they may import '
            'only shared lifecycle model/validation/management primitives, '
            'never the facade, the service layer, or the conversion and '
            'authoring evidence layers',
      );
    });

    test('transaction completion never imports the facade or upper layers', () {
      final offenders = _dependencyOffenders(
        'lib/src/lifecycle/transaction_completion.dart',
        _upperLayerDependency,
      );
      expect(
        offenders,
        isEmpty,
        reason:
            'transaction completion coordinates lifecycle-owned stores through '
            'injected engine hooks; it must not import the facade, service, '
            'conversion, or authoring layers',
      );
    });

    test('lifecycle store transitive closure never reaches upper layers', () {
      final offenders = _upperLayerClosureOffenders(const <String>[
        'lib/src/lifecycle/management_documents.dart',
        'lib/src/lifecycle/backup_store.dart',
        'lib/src/lifecycle/ledger_store.dart',
        'lib/src/lifecycle/transaction_journal.dart',
      ]);
      expect(
        offenders,
        isEmpty,
        reason:
            'lifecycle stores are the lowest layer even transitively: shared '
            'installation/model types must not acquire service, conversion, '
            'or authoring dependencies through sideways imports',
      );
    });

    test(
      'transaction completion transitive closure never reaches upper layers',
      () {
        final offenders = _upperLayerClosureOffenders(const <String>[
          'lib/src/lifecycle/transaction_completion.dart',
        ]);
        expect(
          offenders,
          isEmpty,
          reason:
              'transaction completion may sit above the stores, but its whole '
              'dependency closure must remain below the lifecycle engine',
        );
      },
    );

    test('installation_route does not import the lifecycle record model', () {
      final offenders = _dependencyOffenders(
        'lib/src/installation/installation_route.dart',
        (dependency) => dependency.endsWith('lifecycle_models.dart'),
      );
      expect(
        offenders,
        isEmpty,
        reason:
            'LifecycleScope lives in the lower-level lifecycle_scope module; '
            'installation_route must not close an import cycle through the '
            'lifecycle record model',
      );
    });

    test('facade does not reconstruct journal layout or merge writes', () {
      final sources = [
        for (final file in const [
          'lib/src/services/lifecycle_state_service.dart',
          'lib/src/services/lifecycle_canonical.dart',
          'lib/src/services/route_migration_service.dart',
          'lib/src/services/route_recovery_service.dart',
        ])
          File(file).readAsStringSync(),
      ];
      expect(
        sources.any(
          (source) =>
              source.contains("'transactions',") ||
              source.contains('..._readTransaction'),
        ),
        isFalse,
        reason:
            'transaction journal path layout and merge-then-write mechanics '
            'belong to TransactionJournal; the facade passes journal-owned '
            'paths or transaction identities instead',
      );
    });

    test('shared bounded JSON parsing has no duplicate implementations', () {
      final offenders = <String>[];
      for (final entity in Directory('lib').listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        if (entity.path
            .replaceAll('\\', '/')
            .endsWith('src/shared/bounded_json.dart')) {
          continue;
        }
        final source = entity.readAsStringSync();
        for (final name in const [
          '_BoundedJsonParser',
          '_StrictJsonParser',
          '_JsonAstParser',
        ]) {
          if (source.contains('class $name')) {
            offenders.add('${entity.path}: class $name');
          }
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            'JSON parsing lives in lib/src/shared/bounded_json.dart and '
            'lib/src/shared/json_document.dart; private copies diverge',
      );
    });

    test('canonical command spelling uses agent_resource', () {
      final offenders = <String>[];
      final files = <File>[
        File('README.md'),
        ...Directory('docs/guides')
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.md')),
        ...Directory('lib')
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart')),
      ];
      for (final file in files) {
        final lines = file.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          if (lines[i].contains('agent-resource ')) {
            offenders.add('${file.path}:${i + 1}: ${lines[i].trim()}');
          }
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            'Use the canonical `agent_resource` command spelling in docs and '
            'user-facing strings (ADR 0006). Hyphenated cask, TOML filename, '
            'and state-directory names are unaffected.',
      );
    });
  });
}
