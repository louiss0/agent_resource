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

void main() {
  group('service layer boundaries', () {
    final servicesDir = Directory('lib/src/services');

    test('services never import UI components', () {
      final offenders = <String>[];
      for (final entity in servicesDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final source = entity.readAsStringSync();
        for (final line in source.split('\n')) {
          final trimmed = line.trim();
          if (!trimmed.startsWith('import ')) continue;
          if (trimmed.contains('/components/') ||
              trimmed.contains('components.dart')) {
            offenders.add('${entity.path}: $trimmed');
          }
        }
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
      final source = File('lib/src/lifecycle/ledger_store.dart')
          .readAsStringSync();
      final offenders = <String>[];
      for (final line in source.split('\n')) {
        final trimmed = line.trim();
        if (!trimmed.startsWith('import ')) continue;
        if (trimmed.contains('lifecycle_state_service.dart') ||
            trimmed.contains('/services/')) {
          offenders.add(trimmed);
        }
      }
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
        final source = File('lib/src/lifecycle/transaction_journal.dart')
            .readAsStringSync();
        final offenders = <String>[];
        for (final line in source.split('\n')) {
          final trimmed = line.trim();
          if (!trimmed.startsWith('import ')) continue;
          if (trimmed.contains('lifecycle_state_service.dart') ||
              trimmed.contains('/services/') ||
              trimmed.contains('/conversion/') ||
              trimmed.contains('backup_store') ||
              trimmed.contains('ledger_store')) {
            offenders.add(trimmed);
          }
        }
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
      final offenders = <String>[];
      for (final module in storeModules) {
        final source = File(module).readAsStringSync();
        for (final line in source.split('\n')) {
          final trimmed = line.trim();
          if (!trimmed.startsWith('import ')) continue;
          if (trimmed.contains('lifecycle_state_service.dart') ||
              trimmed.contains('/services/') ||
              trimmed.contains('/conversion/') ||
              trimmed.contains('/authoring/')) {
            offenders.add('$module: $trimmed');
          }
        }
      }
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

    test('lifecycle store transitive closure never reaches upper layers', () {
      final closure = _dependencyClosure(const <String>[
        'lib/src/lifecycle/management_documents.dart',
        'lib/src/lifecycle/backup_store.dart',
        'lib/src/lifecycle/ledger_store.dart',
        'lib/src/lifecycle/transaction_journal.dart',
      ]);
      final offenders =
          closure
              .where(
                (file) =>
                    file.contains('/services/') ||
                    file.contains('/conversion/') ||
                    file.contains('/authoring/'),
              )
              .toList()
            ..sort();
      expect(
        offenders,
        isEmpty,
        reason:
            'lifecycle stores are the lowest layer even transitively: shared '
            'installation/model types must not acquire service, conversion, '
            'or authoring dependencies through sideways imports',
      );
    });

    test('installation_route does not import the lifecycle record model', () {
      final source = File('lib/src/installation/installation_route.dart')
          .readAsStringSync();
      final offenders = <String>[];
      for (final line in source.split('\n')) {
        final trimmed = line.trim();
        if (!trimmed.startsWith('import ')) continue;
        if (trimmed.contains('lifecycle_models.dart')) {
          offenders.add(trimmed);
        }
      }
      expect(
        offenders,
        isEmpty,
        reason:
            'LifecycleScope lives in the lower-level lifecycle_scope module; '
            'installation_route must not close an import cycle through the '
            'lifecycle record model',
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
  });
}
