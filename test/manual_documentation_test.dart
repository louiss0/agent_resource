import 'dart:io';

import 'package:agent_resource/agent_resource.dart';
import 'package:agent_resource/src/manual_docs.dart';
import 'package:mamba/mamba.dart';
import 'package:mamba/registry.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

enum _ScopeKind { root, group, leaf, manualIntegration }

final class _Applicability {
  const _Applicability({
    this.kind = _ScopeKind.leaf,
    this.readsOrValidates = false,
    this.jsonCapable = false,
    this.mutating = false,
    this.interactive = false,
    this.stateOrRecovery = false,
    this.acquisition = false,
  });

  final _ScopeKind kind;
  final bool readsOrValidates;
  final bool jsonCapable;
  final bool mutating;
  final bool interactive;
  final bool stateOrRecovery;
  final bool acquisition;
}

const _leafReadJson = _Applicability(readsOrValidates: true, jsonCapable: true);
const _leafStateReadJson = _Applicability(
  readsOrValidates: true,
  jsonCapable: true,
  stateOrRecovery: true,
);
const _leafStateMutate = _Applicability(mutating: true, stateOrRecovery: true);
const _leafStateMutateInteractive = _Applicability(
  mutating: true,
  interactive: true,
  stateOrRecovery: true,
);
const _leafMutateInteractive = _Applicability(
  mutating: true,
  interactive: true,
);
const _leafMutate = _Applicability(mutating: true);
const _leafPackMutateAcq = _Applicability(
  mutating: true,
  interactive: true,
  acquisition: true,
);
const _leafPackReadAcq = _Applicability(
  readsOrValidates: true,
  jsonCapable: true,
  acquisition: true,
);
const _group = _Applicability(kind: _ScopeKind.group);

/// Explicit applicability matrix keyed by canonical command path (ADR 0006).
///
/// Adding or removing a command must update this table deliberately.
const _matrix = <String, _Applicability>{
  'agent_resource': _Applicability(kind: _ScopeKind.root),
  'agent_resource manual': _Applicability(kind: _ScopeKind.manualIntegration),

  // prompt family
  'agent_resource prompt': _group,
  'agent_resource prompt create': _leafMutateInteractive,
  'agent_resource prompt inspect': _leafReadJson,
  'agent_resource prompt validate': _leafReadJson,
  'agent_resource prompt list': _leafReadJson,
  'agent_resource prompt conversion': _group,
  'agent_resource prompt conversion list': _leafStateReadJson,
  'agent_resource prompt conversion inspect': _leafStateReadJson,
  'agent_resource prompt conversion recover': _leafStateMutate,
  'agent_resource prompt conversion restore': _leafStateMutate,
  'agent_resource prompt conversion cleanup': _leafStateMutate,
  'agent_resource prompt tokens': _leafReadJson,
  'agent_resource prompt view': _Applicability(
    readsOrValidates: true,
    interactive: true,
  ),

  // authoring family
  'agent_resource authoring': _group,
  'agent_resource authoring list': _leafStateReadJson,
  'agent_resource authoring inspect': _leafStateReadJson,
  'agent_resource authoring recover': _leafStateMutate,
  'agent_resource authoring cleanup': _leafStateMutate,
  'agent_resource authoring draft': _group,
  'agent_resource authoring draft list': _leafStateReadJson,
  'agent_resource authoring draft inspect': _leafStateReadJson,
  'agent_resource authoring draft resume': _leafStateMutateInteractive,
  'agent_resource authoring draft discard': _leafStateMutate,

  // skill family
  'agent_resource skill': _group,
  'agent_resource skill create': _leafMutateInteractive,
  'agent_resource skill edit': _leafMutateInteractive,
  'agent_resource skill clone': _leafMutateInteractive,
  'agent_resource skill list': _leafReadJson,
  'agent_resource skill inspect': _leafReadJson,
  'agent_resource skill validate': _leafReadJson,
  'agent_resource skill adopt': _leafStateMutateInteractive,
  'agent_resource skill replace': _leafStateMutateInteractive,
  'agent_resource skill update': _leafPackMutateAcq,
  'agent_resource skill migrate': _leafStateMutate,
  'agent_resource skill remove': _leafStateMutateInteractive,
  'agent_resource skill backup': _group,
  'agent_resource skill backup list': _leafStateReadJson,
  'agent_resource skill backup restore': _leafStateMutateInteractive,
  'agent_resource skill backup cleanup': _leafStateMutateInteractive,
  'agent_resource skill recover': _leafStateMutateInteractive,
  'agent_resource skill tokens': _leafReadJson,
  'agent_resource skill view': _Applicability(
    readsOrValidates: true,
    interactive: true,
  ),

  // agent family
  'agent_resource agent': _group,
  'agent_resource agent list': _leafReadJson,
  'agent_resource agent config': _group,
  'agent_resource agent config inspect': _leafStateReadJson,
  'agent_resource agent config plan': _leafStateReadJson,
  'agent_resource agent config apply': _leafStateMutate,
  'agent_resource agent config drain-mcp': _leafStateMutate,
  'agent_resource agent create': _leafMutateInteractive,
  'agent_resource agent compose': _leafMutateInteractive,
  'agent_resource agent clone': _leafMutateInteractive,
  'agent_resource agent edit': _leafMutateInteractive,
  'agent_resource agent convert': _leafMutateInteractive,
  'agent_resource agent inspect': _leafReadJson,
  'agent_resource agent validate': _leafReadJson,
  'agent_resource agent adopt': _leafStateMutateInteractive,
  'agent_resource agent replace': _leafStateMutateInteractive,
  'agent_resource agent remove': _leafStateMutateInteractive,
  'agent_resource agent backup': _group,
  'agent_resource agent backup list': _leafStateReadJson,
  'agent_resource agent backup restore': _leafStateMutateInteractive,
  'agent_resource agent backup cleanup': _leafStateMutateInteractive,
  'agent_resource agent recover': _leafStateMutateInteractive,
  'agent_resource agent tokens': _leafReadJson,
  'agent_resource agent view': _Applicability(
    readsOrValidates: true,
    interactive: true,
  ),

  // support
  'agent_resource support': _leafReadJson,

  // transfer family
  'agent_resource transfer': _group,
  'agent_resource transfer skill': _leafStateMutateInteractive,
  'agent_resource transfer prompt': _leafStateMutateInteractive,
  'agent_resource transfer agent': _leafStateMutateInteractive,
  'agent_resource transfer mcp': _leafStateMutateInteractive,
  'agent_resource transfer recovery': _group,
  'agent_resource transfer recovery list': _leafStateReadJson,
  'agent_resource transfer recovery inspect': _leafStateReadJson,
  'agent_resource transfer recovery rollback': _leafStateMutate,
  'agent_resource transfer recovery complete': _leafStateMutate,

  // pack family
  'agent_resource pack': _group,
  'agent_resource pack install': _leafPackMutateAcq,
  'agent_resource pack update': _leafPackMutateAcq,
  'agent_resource pack migrate': _leafStateMutate,
  'agent_resource pack remove': _leafStateMutate,
  'agent_resource pack rollback': _leafStateMutate,
  'agent_resource pack cleanup': _leafStateMutate,
  'agent_resource pack validate': _leafPackReadAcq,
  'agent_resource pack source': _group,
  'agent_resource pack source associate': _leafPackMutateAcq,
  'agent_resource pack source change': _leafPackMutateAcq,
  'agent_resource pack discover': _leafPackReadAcq,

  // config family
  'agent_resource config': _group,
  'agent_resource config validate': _leafReadJson,
  'agent_resource config effective': _leafReadJson,
  'agent_resource config prefer': _leafMutate,

  // mcp family
  'agent_resource mcp': _group,
  'agent_resource mcp list': _leafReadJson,
  'agent_resource mcp inspect': _leafReadJson,
  'agent_resource mcp validate': _leafReadJson,
  'agent_resource mcp register': _leafStateMutateInteractive,
  'agent_resource mcp replace': _leafStateMutateInteractive,
  'agent_resource mcp adopt': _leafStateMutateInteractive,
  'agent_resource mcp unregister': _leafStateMutateInteractive,
  'agent_resource mcp backup': _group,
  'agent_resource mcp backup list': _leafStateReadJson,
  'agent_resource mcp backup restore': _leafStateMutateInteractive,
  'agent_resource mcp backup cleanup': _leafStateMutateInteractive,
  'agent_resource mcp recover': _leafStateMutateInteractive,
  'agent_resource mcp convert': _leafStateMutateInteractive,

  // context family
  'agent_resource context': _group,
  'agent_resource context list': _leafReadJson,
  'agent_resource context inspect': _Applicability(
    readsOrValidates: true,
    jsonCapable: true,
    interactive: true,
  ),
  'agent_resource context create': _leafMutateInteractive,
  'agent_resource context edit': _leafMutateInteractive,
  'agent_resource context delete': _leafMutateInteractive,
  'agent_resource context inject': _leafMutateInteractive,
  'agent_resource context tokens': _leafReadJson,
  'agent_resource context view': _Applicability(
    readsOrValidates: true,
    interactive: true,
  ),

  // plugin family
  'agent_resource plugin': _group,
  'agent_resource plugin scaffold': _leafMutateInteractive,
  'agent_resource plugin validate': _leafReadJson,
};

final class _ScopeEntry {
  _ScopeEntry({
    required this.path,
    required this.pageName,
    required this.isGroup,
    required this.longDescription,
    required this.examples,
    required this.exitStatuses,
    required this.environmentVariables,
    required this.seeAlso,
    required this.additionalSections,
    required this.knownFlagNames,
    required this.knownOptionNames,
  });

  final String path;
  final String pageName;
  final bool isGroup;
  final String? longDescription;
  final List<DocumentationExample> examples;
  final List<DocumentationExitStatus> exitStatuses;
  final List<DocumentationEnvironmentVariable> environmentVariables;
  final List<DocumentationReference> seeAlso;
  final List<DocumentationSection> additionalSections;
  final Set<String> knownFlagNames;
  final Set<String> knownOptionNames;

  bool hasSection(String title) =>
      additionalSections.any((s) => s.title == title);

  DocumentationSection? section(String title) {
    for (final s in additionalSections) {
      if (s.title == title) return s;
    }
    return null;
  }
}

_ScopeEntry _entryFor({
  required String path,
  required bool isGroup,
  required String? longDescription,
  required List<DocumentationExample>? examples,
  required List<DocumentationExitStatus>? exitStatuses,
  required List<DocumentationEnvironmentVariable>? environmentVariables,
  required List<DocumentationReference>? seeAlso,
  required List<DocumentationSection>? additionalSections,
  required List<RegistryFlag>? flags,
  required List<RegistryOption>? options,
}) => _ScopeEntry(
  path: path,
  pageName: path.split(' ').join('-'),
  isGroup: isGroup,
  longDescription: longDescription,
  examples: examples ?? const <DocumentationExample>[],
  exitStatuses: exitStatuses ?? const <DocumentationExitStatus>[],
  environmentVariables:
      environmentVariables ?? const <DocumentationEnvironmentVariable>[],
  seeAlso: seeAlso ?? const <DocumentationReference>[],
  additionalSections: additionalSections ?? const <DocumentationSection>[],
  knownFlagNames: {for (final f in flags ?? const <RegistryFlag>[]) f.name},
  knownOptionNames: {
    for (final o in options ?? const <RegistryOption>[]) o.name,
  },
);

void _collectScopes(
  RegistryCommand cmd,
  String prefix,
  Map<String, _ScopeEntry> out,
) {
  final path = '$prefix ${cmd.name}'.trim();
  final children = cmd.commands ?? const <RegistryCommand>[];
  out[path] = _entryFor(
    path: path,
    isGroup: children.isNotEmpty,
    longDescription: cmd.longDescription,
    examples: cmd.examples,
    exitStatuses: cmd.exitStatuses,
    environmentVariables: cmd.environmentVariables,
    seeAlso: cmd.seeAlso,
    additionalSections: cmd.additionalSections,
    flags: cmd.flags,
    options: cmd.options,
  );
  for (final child in children) {
    _collectScopes(child, path, out);
  }
}

/// Constrained shell tokenizer for example validation (single/double quotes
/// and whitespace separation; no shell expansion).
List<String> _tokenizeExample(String literal) {
  final tokens = <String>[];
  final buffer = StringBuffer();
  String? quote;
  for (var i = 0; i < literal.length; i++) {
    final ch = literal[i];
    if (quote != null) {
      if (ch == quote) {
        quote = null;
      } else {
        buffer.write(ch);
      }
      continue;
    }
    if (ch == "'" || ch == '"') {
      quote = ch;
    } else if (ch.trim().isEmpty) {
      if (buffer.isNotEmpty) {
        tokens.add(buffer.toString());
        buffer.clear();
      }
    } else {
      buffer.write(ch);
    }
  }
  if (buffer.isNotEmpty) tokens.add(buffer.toString());
  return tokens;
}

void main() {
  late Executor executor;
  late RegistryRecord root;
  late Map<String, _ScopeEntry> scopes;
  late Set<String> validPageRefs;

  setUp(() {
    executor = createExecutor();
    final manual = executor.manualCommand!;
    executor.create();
    root = manual.registryRecord;
    scopes = <String, _ScopeEntry>{
      root.name: _entryFor(
        path: root.name,
        isGroup: true,
        longDescription: root.longDescription,
        examples: root.examples,
        exitStatuses: root.exitStatuses,
        environmentVariables: root.environmentVariables,
        seeAlso: root.seeAlso,
        additionalSections: root.additionalSections,
        flags: root.flags,
        options: root.options,
      ),
    };
    for (final cmd in root.commands ?? const <RegistryCommand>[]) {
      _collectScopes(cmd, root.name, scopes);
    }
    validPageRefs = {
      for (final entry in scopes.values) '${entry.pageName}(1)',
      for (final authored in root.authoredPages ?? const <AuthoredManualPage>[])
        '${authored.name}(${authored.section.number})',
    };
  });

  test('manual command generates 127 pages and guards overwrites', () async {
    final temp = Directory.systemTemp.createTempSync('agent_resource_manual_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final outRoot = p.join(temp.path, 'man');

    final first = await createExecutor().fake().execute([
      'manual',
      '--output-root',
      outRoot,
      '--format',
      'man',
    ]);
    expect(first.exitCode, 0);

    final man1 = Directory(p.join(outRoot, 'man1'))
        .listSync()
        .whereType<File>();
    final man5 = Directory(p.join(outRoot, 'man5'))
        .listSync()
        .whereType<File>();
    final man7 = Directory(p.join(outRoot, 'man7'))
        .listSync()
        .whereType<File>();
    expect(man1, hasLength(121));
    expect(man5, hasLength(3));
    expect(man7, hasLength(3));

    final rootPage = File(p.join(outRoot, 'man1', 'agent_resource.1'))
        .readAsStringSync();
    expect(rootPage, contains('Agent Resource Manual'));
    expect(rootPage, contains('agent_resource $applicationVersion'));
    expect(rootPage, isNot(contains('agent-resource ')));

    final overwrite = await createExecutor().fake().execute([
      'manual',
      '--output-root',
      outRoot,
      '--format',
      'man',
    ]);
    expect(overwrite.exitCode, isNonZero);

    final forced = await createExecutor().fake().execute([
      'manual',
      '--output-root',
      outRoot,
      '--format',
      'man',
      '--force',
    ]);
    expect(forced.exitCode, 0);
  });

  test('applicability matrix matches registered command tree exactly', () {
    final missing = scopes.keys.where((k) => !_matrix.containsKey(k)).toList()
      ..sort();
    final unknown = _matrix.keys.where((k) => !scopes.containsKey(k)).toList()
      ..sort();
    expect(missing, isEmpty, reason: 'Commands missing from matrix: $missing');
    expect(unknown, isEmpty, reason: 'Unknown paths in matrix: $unknown');
  });

  test('all scopes satisfy applicability-exhaustive metadata contract', () {
    final problems = <String>[];

    for (final entry in _matrix.entries) {
      final path = entry.key;
      final rule = entry.value;
      final scope = scopes[path];
      if (scope == null) continue;

      if (rule.kind == _ScopeKind.manualIntegration) continue;

      if (scope.longDescription == null ||
          scope.longDescription!.trim().isEmpty) {
        problems.add('$path: missing longDescription');
      }

      if (rule.kind == _ScopeKind.group) continue;

      if (scope.examples.isEmpty) {
        problems.add('$path: missing examples');
      }
      if (scope.exitStatuses.isEmpty) {
        problems.add('$path: missing exitStatuses');
      }
      if (scope.seeAlso.isEmpty) {
        problems.add('$path: missing seeAlso');
      }

      if (rule.readsOrValidates &&
          !scope.hasSection(ManualDocs.outputContractTitle)) {
        problems.add('$path: missing OUTPUT CONTRACT');
      }
      if (rule.jsonCapable) {
        final sec = scope.section(ManualDocs.outputContractTitle);
        if (sec is LightweightDocumentationSection) {
          final body = sec.body.toLowerCase();
          if (!body.contains('json')) {
            problems.add(
              '$path: JSON-capable OUTPUT CONTRACT must mention json',
            );
          }
          if (!body.contains('order')) {
            problems.add(
              '$path: JSON-capable OUTPUT CONTRACT must document ordering',
            );
          }
          if (!body.contains('empty')) {
            problems.add(
              '$path: JSON-capable OUTPUT CONTRACT must document empty state',
            );
          }
          if (!body.contains('envelope') &&
              !RegExp(r'`[a-z][A-Za-z0-9_]*`').hasMatch(sec.body)) {
            problems.add(
              '$path: JSON-capable OUTPUT CONTRACT must document envelope or '
              'field keys',
            );
          }
        }
      }
      if (rule.mutating && !scope.hasSection(ManualDocs.reviewAndSafetyTitle)) {
        problems.add('$path: missing REVIEW AND SAFETY');
      }
      if (rule.interactive && !scope.hasSection(ManualDocs.interactionTitle)) {
        problems.add('$path: missing INTERACTION');
      }
      if (rule.stateOrRecovery &&
          !scope.hasSection(ManualDocs.stateAndRecoveryTitle)) {
        problems.add('$path: missing STATE AND RECOVERY');
      }
      if (rule.acquisition && !scope.hasSection(ManualDocs.acquisitionTitle)) {
        problems.add('$path: missing ACQUISITION');
      }

      // No internal child-process Git env vars in public contract.
      for (final env in scope.environmentVariables) {
        if (const {
          'GIT_CONFIG_COUNT',
          'GIT_CONFIG_KEY_0',
          'GIT_CONFIG_VALUE_0',
        }.contains(env.name)) {
          problems.add('$path: internal env var leaked: ${env.name}');
        }
      }
    }

    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('examples are structurally valid and use canonical spelling', () {
    final problems = <String>[];
    for (final scope in scopes.values) {
      for (final ex in scope.examples) {
        if (ex.literal.contains('agent-resource ')) {
          problems.add('${scope.path}: stale spelling in "${ex.literal}"');
        }
        final tokens = _tokenizeExample(ex.literal);
        if (tokens.isEmpty || tokens.first != 'agent_resource') {
          problems.add(
            '${scope.path}: example must start with agent_resource: '
            '"${ex.literal}"',
          );
          continue;
        }
        // Resolve longest matching command prefix.
        var matched = 'agent_resource';
        var cmdEnd = 1;
        for (var i = 1; i < tokens.length; i++) {
          final token = tokens[i];
          if (token.startsWith('-')) break;
          final candidate = '$matched $token';
          if (scopes.containsKey(candidate)) {
            matched = candidate;
            cmdEnd = i + 1;
          } else {
            break;
          }
        }
        final target = scopes[matched]!;
        final allFlags = {...target.knownFlagNames, 'help', 'version'};
        final allOptions = target.knownOptionNames;
        for (var i = cmdEnd; i < tokens.length; i++) {
          final token = tokens[i];
          if (!token.startsWith('--')) continue;
          final name = token.substring(2).split('=').first;
          if (name == 'cwd' && matched != 'agent_resource plugin scaffold') {
            problems.add('${scope.path}: legacy --cwd flag in "${ex.literal}"');
          } else if (!allFlags.contains(name) && !allOptions.contains(name)) {
            problems.add(
              '${scope.path}: unknown flag/option --$name in "${ex.literal}" '
              '(resolved $matched)',
            );
          }
        }
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('cross-references resolve to existing command or authored pages', () {
    final problems = <String>[];
    void checkRefs(String owner, Iterable<DocumentationReference> refs) {
      for (final ref in refs) {
        if (ref is ManualPageDocumentationReference) {
          final key = '${ref.name}(${ref.section.number})';
          if (!validPageRefs.contains(key)) {
            problems.add('$owner: unresolved reference $key');
          }
        }
      }
    }

    for (final scope in scopes.values) {
      checkRefs(scope.path, scope.seeAlso);
    }
    for (final authored in root.authoredPages ?? const <AuthoredManualPage>[]) {
      checkRefs(
        '${authored.name}(${authored.section.number})',
        authored.seeAlso ?? const <DocumentationReference>[],
      );
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });
}
