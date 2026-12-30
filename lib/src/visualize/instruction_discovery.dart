/// Read-only name-based discovery of Instruction resources for token
/// visualization (ADR-0009).
///
/// Discovery searches the same native inventories the lifecycle commands
/// use; it never executes resources, probes harness runtimes, mutates state,
/// or claims runtime activation. Candidates are deduplicated by normalized
/// path with project scope ordered before user scope.
library;

import 'dart:convert';
import 'dart:io';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../agent_inspection.dart';
import '../agent_inventory.dart';
import '../harness/context_harness_spec.dart';
import '../harness/harness_id.dart';
import '../lifecycle/lifecycle_context.dart';
import '../lifecycle/lifecycle_scope.dart';
import '../prompt/prompt_contracts.dart';
import '../services/prompt_read_service.dart';
import '../services/skill_lifecycle_service.dart';
import 'instruction_document.dart';

/// Runs the bounded native Agent inventory with injectable execution.
typedef AgentInventoryRunner = Future<AgentInventoryReport> Function(
  AgentInventoryInput input, {
  fslib.FileSystem fileSystem,
});

/// One deduplicated visualization candidate.
///
/// [path] is the resource path accepted by
/// `resolveInstructionDocument`: a Skill or skill-backed Prompt package
/// directory, a Prompt template or Agent definition file, or a Context
/// file. [names] carries every applicable identity: the declared native
/// name when present plus the deterministic filesystem fallback.
final class InstructionCandidate {
  const InstructionCandidate({
    required this.path,
    required this.kind,
    required this.scope,
    required this.names,
    required this.harnesses,
    this.destination,
  });

  /// The resource path handed to the visualization resolver.
  final String path;
  final InstructionResourceKind kind;

  /// `project` or `user`; project candidates sort first.
  final String scope;

  /// Exact, case-sensitive identity names (declared and fallback).
  final Set<String> names;

  /// Consuming harness or destination wire names merged into one entry.
  final Set<String> harnesses;

  /// The native destination label when the inventory supplies one.
  final String? destination;

  /// A deterministic one-line label for interactive selection.
  String get label {
    final identity = names.isEmpty
        ? p.basename(path)
        : (names.toList()..sort()).first;
    final harnesses = (this.harnesses.toList()..sort()).join('/');
    return [
      identity,
      path,
      scope,
      ?destination,
      if (harnesses.isNotEmpty) harnesses,
    ].join(' · ');
  }
}

/// Directory names pruned from the bounded project Context scan.
const _contextPrunedDirectories = <String>{
  '.git',
  '.dart_tool',
  'node_modules',
  'vendor',
  'dist',
  'build',
  'out',
  'target',
};

const _contextMaxDepth = 32;
const _contextMaxEntries = 10000;
const _contextMaxDirectories = 2000;
const _maxNameReadBytes = 1024 * 1024;

/// Discovers valid Instruction resource candidates per resource lens.
final class InstructionDiscoveryService {
  InstructionDiscoveryService({
    this.fileSystem = const local.LocalFileSystem(),
    this.skills,
    this.prompts,
    this.agents,
  });

  final fslib.FileSystem fileSystem;

  /// Optional Skill inventory seam; defaults to [SkillLifecycleService].
  final SkillLifecycleService? skills;

  /// Optional Prompt inventory seam; defaults to [PromptReadService].
  final PromptReadService? prompts;

  /// Optional Agent inventory seam; defaults to [listNativeAgents].
  final AgentInventoryRunner? agents;

  /// Returns deduplicated, deterministically ordered candidates.
  ///
  /// [options] carries the process context and the explicit inventory root
  /// overrides. [harness] is the optional consuming-harness lens; `null`
  /// means every supported consumer.
  Future<List<InstructionCandidate>> discover({
    required InstructionResourceKind kind,
    required LifecycleOptions options,
    HarnessId? harness,
  }) async {
    if (kind == InstructionResourceKind.prompt &&
        harness == HarnessId.antigravity) {
      throw MambaException(
        'Antigravity has no Prompt facet; --harness antigravity cannot '
        'select Prompt candidates.',
        exitCode: 4,
      );
    }
    final candidates = switch (kind) {
      InstructionResourceKind.skill => await _discoverSkills(options, harness),
      InstructionResourceKind.prompt => await _discoverPrompts(
        options,
        harness,
      ),
      InstructionResourceKind.agent => await _discoverAgents(options, harness),
      InstructionResourceKind.context => await _discoverContext(
        options,
        harness,
      ),
    };
    return _deduplicate(candidates);
  }

  // -- Skill ---------------------------------------------------------------

  Future<List<InstructionCandidate>> _discoverSkills(
    LifecycleOptions options,
    HarnessId? harness,
  ) async {
    final service = skills ?? SkillLifecycleService(fileSystem: fileSystem);
    final result = await service.list(options);
    final occurrences = result.data['occurrences'];
    if (occurrences is! List) return const <InstructionCandidate>[];
    final candidates = <InstructionCandidate>[];
    for (final raw in occurrences) {
      if (raw is! Map) continue;
      final occurrence = Map<String, Object?>.from(raw);
      if (occurrence['hasSkillFile'] != true ||
          occurrence['promptInspection'] != 'inspected') {
        continue;
      }
      final path = occurrence['path'];
      if (path is! String || path.isEmpty) continue;
      final consumers = await _validSkillConsumers(
        occurrence,
        path,
        harness,
        service,
      );
      if (consumers.isEmpty) continue;
      final directory = fileSystem.path.normalize(path);
      candidates.add(
        InstructionCandidate(
          path: directory,
          kind: InstructionResourceKind.skill,
          scope: _scopeName(occurrence['installationScope']),
          names: _skillNames(directory),
          harnesses: consumers,
          destination: occurrence['destination'] as String?,
        ),
      );
    }
    return candidates;
  }

  /// The selected consumers for which the Skill occurrence is valid.
  ///
  /// Claude, Codex, and Pi validity comes from the inventory's Prompt
  /// views. Antigravity consumes Skills through its own field matrix and
  /// has no Prompt view, so it is consulted separately whenever it is part
  /// of the selected lens.
  Future<Set<String>> _validSkillConsumers(
    Map<String, Object?> occurrence,
    String path,
    HarnessId? harness,
    SkillLifecycleService service,
  ) async {
    final views = occurrence['promptViews'];
    bool promptViewValid(String consumer) {
      if (views is! List) return false;
      for (final raw in views) {
        if (raw is! Map) continue;
        if (raw['consumer'] != consumer) continue;
        final classification = raw['classification'];
        return raw['valid'] == true &&
            (classification == 'prompt' || classification == 'nonPrompt');
      }
      return false;
    }

    final selected = harness == null
        ? const ['claude', 'codex', 'pi']
        : <String>[harness.name];
    final valid = <String>{
      for (final consumer in selected)
        if (promptViewValid(consumer)) consumer,
    };
    final antigravitySelected =
        harness == null || harness == HarnessId.antigravity;
    if (antigravitySelected) {
      try {
        final view = await service.antigravityView(path);
        final nativeViews = view['views'];
        if (nativeViews is List &&
            nativeViews.isNotEmpty &&
            nativeViews.first is Map &&
            (nativeViews.first! as Map)['valid'] == true) {
          valid.add('antigravity');
        }
      } on MambaException {
        // An unreadable Antigravity view simply does not validate the
        // candidate for that consumer.
      }
    }
    return valid;
  }

  /// The declared SKILL.md `name` when present, otherwise the
  /// deterministic directory-name fallback.
  Set<String> _skillNames(String directory) {
    final declared = _frontmatterName(
      fileSystem.path.join(directory, 'SKILL.md'),
    );
    if (declared != null) return <String>{declared};
    return <String>{fileSystem.path.basename(directory)};
  }

  // -- Prompt ---------------------------------------------------------------

  Future<List<InstructionCandidate>> _discoverPrompts(
    LifecycleOptions options,
    HarnessId? harness,
  ) async {
    final service = prompts ?? PromptReadService(fileSystem: fileSystem);
    final consumer = harness == null
        ? null
        : PromptConsumer.values.byName(harness.name);
    final inventory = await service.list(options, consumer: consumer);
    final selected = harness == null
        ? PromptConsumer.inspectable
        : <PromptConsumer>[consumer!];
    final candidates = <InstructionCandidate>[];
    for (final entry in inventory.entries) {
      final validConsumers = <String>{};
      for (final item in selected) {
        final view = entry.native.views[item];
        if (view != null &&
            view.classification == PromptClassification.prompt &&
            view.valid) {
          validConsumers.add(item.name);
        }
      }
      if (validConsumers.isEmpty) continue;
      candidates.add(
        InstructionCandidate(
          path: fileSystem.path.normalize(entry.path),
          kind: InstructionResourceKind.prompt,
          scope: entry.installationScope.name,
          names: _promptNames(entry.path, entry.native.form),
          harnesses: validConsumers,
          destination: entry.destination.name,
        ),
      );
    }
    return candidates;
  }

  Set<String> _promptNames(String path, PromptForm form) {
    if (form == PromptForm.skill) {
      return _skillNames(fileSystem.path.normalize(path));
    }
    return <String>{fileSystem.path.basenameWithoutExtension(path)};
  }

  // -- Agent -----------------------------------------------------------------

  Future<List<InstructionCandidate>> _discoverAgents(
    LifecycleOptions options,
    HarnessId? harness,
  ) async {
    final runner = agents ?? listNativeAgents;
    final report = await runner(
      AgentInventoryInput(
        processWorkingDirectory: options.processWorkingDirectory,
        environment: options.environment,
        scope: AgentScope.values.byName(options.scope.name),
        harness: harness == null
            ? null
            : AgentHarness.values.byName(harness.name),
        cwd: options.cwd,
        projectRoot: options.projectRoot,
        home: options.home,
        claudeConfigDir: options.claudeConfigDir,
        codexHome: options.codexHome,
        piAgentDir: options.piAgentDir,
        geminiDir: options.geminiDir,
        readRoots: options.readRoots,
        stateDir: options.stateDir,
      ),
      fileSystem: fileSystem,
    );
    final candidates = <InstructionCandidate>[];
    for (final raw in report.occurrences) {
      final validation = raw['validation'];
      if (validation is! Map || validation['status'] != 'passed') continue;
      // Config-bound occurrences without a definition file point at the
      // harness config document, not at an Agent definition; they cannot
      // be tokenized as one.
      final binding = raw['binding'];
      if (binding is Map && binding['definitionFile'] == null) continue;
      final path = raw['path'];
      if (path is! String || path.isEmpty) continue;
      final identity = raw['identity'];
      final name = identity is Map ? identity['name'] : null;
      final resolved = name is Map ? name['resolved'] : null;
      candidates.add(
        InstructionCandidate(
          path: fileSystem.path.normalize(path),
          kind: InstructionResourceKind.agent,
          scope: _scopeName(raw['scope']),
          names: <String>{
            if (resolved is String && resolved.trim().isNotEmpty)
              resolved.trim()
            else
              fileSystem.path.basenameWithoutExtension(path),
          },
          harnesses: <String>{
            if (raw['harness'] is String) raw['harness']! as String,
          },
        ),
      );
    }
    return candidates;
  }

  // -- Context ---------------------------------------------------------------

  Future<List<InstructionCandidate>> _discoverContext(
    LifecycleOptions options,
    HarnessId? harness,
  ) async {
    final candidates = <InstructionCandidate>[];
    final scopes = switch (options.scope) {
      LifecycleScope.project => const [LifecycleScope.project],
      LifecycleScope.user => const [LifecycleScope.user],
      LifecycleScope.all => const [LifecycleScope.project, LifecycleScope.user],
    };
    for (final scope in scopes) {
      final context = LifecycleContext.resolve(
        options.copyWith(scope: scope),
        fileSystem: fileSystem,
      );
      if (scope == LifecycleScope.project) {
        candidates.addAll(await _scanProjectContext(context, harness));
      } else {
        candidates.addAll(_userContextCandidates(context, harness));
      }
    }
    return candidates;
  }

  /// The catalog basenames recognized under the harness lens, the harness
  /// labels that recognize each name, and the legacy names only when no
  /// harness filter applies.
  ({Set<String> names, Map<String, Set<String>> labels}) _contextCatalog(
    HarnessId? harness,
  ) {
    final names = <String>{};
    final labels = <String, Set<String>>{};
    for (final entry in contextHarnessFacets.entries) {
      if (harness != null && entry.key != harness) continue;
      for (final target in entry.value.targets.values) {
        final name = fileSystem.path
            .basename(target.segments.last)
            .toLowerCase();
        names.add(name);
        labels.putIfAbsent(name, () => <String>{}).add(entry.key.name);
      }
    }
    if (harness == null) names.addAll(legacyContextFileNames);
    return (names: names, labels: labels);
  }

  Future<List<InstructionCandidate>> _scanProjectContext(
    LifecycleContext context,
    HarnessId? harness,
  ) async {
    final catalog = _contextCatalog(harness);
    final recognized = catalog.names;
    final labels = catalog.labels;
    final candidates = <InstructionCandidate>[];
    var entries = 0;
    var directories = 0;

    Future<void> visit(fslib.Directory directory, int depth) async {
      if (depth > _contextMaxDepth) {
        throw MambaException(
          'Context discovery exceeds the $_contextMaxDepth-depth budget.',
          exitCode: 3,
        );
      }
      final children = <fslib.FileSystemEntity>[];
      try {
        await for (final child in directory.list(followLinks: false)) {
          entries++;
          if (entries > _contextMaxEntries) {
            throw MambaException(
              'Context discovery exceeds the $_contextMaxEntries-entry budget.',
              exitCode: 3,
            );
          }
          children.add(child);
        }
      } on FileSystemException catch (error) {
        throw MambaException(
          'Could not list Context discovery directory ${directory.path}: '
          '${error.message}',
          exitCode: 3,
        );
      }
      children.sort((left, right) => left.path.compareTo(right.path));
      for (final child in children) {
        if (child is fslib.Directory) {
          if (_contextPrunedDirectories.contains(
            fileSystem.path.basename(child.path).toLowerCase(),
          )) {
            continue;
          }
          directories++;
          if (directories > _contextMaxDirectories) {
            throw MambaException(
              'Context discovery exceeds the '
              '$_contextMaxDirectories-directory budget.',
              exitCode: 3,
            );
          }
          await visit(child, depth + 1);
          continue;
        }
        if (child is! fslib.File) continue;
        final base = fileSystem.path.basename(child.path).toLowerCase();
        if (!recognized.contains(base)) continue;
        if (!_resolvableContext(child.path)) continue;
        candidates.add(
          InstructionCandidate(
            path: fileSystem.path.normalize(child.path),
            kind: InstructionResourceKind.context,
            scope: 'project',
            names: const <String>{},
            harnesses: labels[base] ?? const <String>{'legacy'},
          ),
        );
      }
    }

    await visit(fileSystem.directory(context.projectRoot), 0);
    return candidates;
  }

  List<InstructionCandidate> _userContextCandidates(
    LifecycleContext context,
    HarnessId? harness,
  ) {
    final candidates = <InstructionCandidate>[];
    final seen = <String>{};
    for (final entry in contextHarnessFacets.entries) {
      if (harness != null && entry.key != harness) continue;
      for (final target in entry.value.targets.values) {
        if (target.userRoot == null) continue;
        final path = fileSystem.path.normalize(
          target.resolve(context, context.projectRoot),
        );
        if (!seen.add(_key(path))) continue;
        if (fileSystem.typeSync(path, followLinks: false) !=
            FileSystemEntityType.file) {
          continue;
        }
        if (!_resolvableContext(path)) continue;
        candidates.add(
          InstructionCandidate(
            path: path,
            kind: InstructionResourceKind.context,
            scope: 'user',
            names: const <String>{},
            harnesses: <String>{entry.key.name},
          ),
        );
      }
    }
    return candidates;
  }

  /// A Context candidate must decode as UTF-8 and resolve to an
  /// instruction body under the strict Context lens.
  bool _resolvableContext(String path) {
    try {
      resolveInstructionDocument(
        fileSystem: fileSystem,
        inputPath: path,
        kind: InstructionResourceKind.context,
      );
      return true;
    } on InstructionResolutionException {
      return false;
    }
  }

  // -- Shared -----------------------------------------------------------------

  /// Reads only the declared `name` of a SKILL.md frontmatter block.
  /// Unreadable, oversized, malformed, or nameless markers yield `null` so
  /// callers fall back to the deterministic filesystem identity.
  String? _frontmatterName(String markerPath) {
    final type = fileSystem.typeSync(markerPath, followLinks: false);
    if (type != FileSystemEntityType.file) return null;
    if (fileSystem.file(markerPath).lengthSync() > _maxNameReadBytes) {
      return null;
    }
    final String text;
    try {
      text = utf8.decode(
        fileSystem.file(markerPath).readAsBytesSync(),
        allowMalformed: false,
      );
    } on FormatException {
      return null;
    }
    final match = RegExp(
      r'\A---[ \t]*\r?\n([\s\S]*?)\r?\n---[ \t]*(?:\r?\n|\z)',
    ).firstMatch(text);
    if (match == null) return null;
    try {
      final parsed = loadYaml(match.group(1)!);
      final name = parsed is Map ? parsed['name'] : null;
      return name is String && name.trim().isNotEmpty ? name.trim() : null;
    } on Object {
      return null;
    }
  }

  String _scopeName(Object? scope) => scope is String ? scope : 'project';

  String _key(String path) {
    final normalized = fileSystem.path.normalize(path);
    return fileSystem.path.style == p.Style.windows
        ? normalized.toLowerCase()
        : normalized;
  }

  /// Deduplicates by normalized path, merges identities and labels, and
  /// orders project scope before user scope then by path.
  List<InstructionCandidate> _deduplicate(
    List<InstructionCandidate> candidates,
  ) {
    final byPath = <String, InstructionCandidate>{};
    final names = <String, Set<String>>{};
    final harnesses = <String, Set<String>>{};
    final scopes = <String, String>{};
    final destinations = <String, String?>{};
    for (final candidate in candidates) {
      final key = _key(candidate.path);
      names.putIfAbsent(key, () => <String>{}).addAll(candidate.names);
      harnesses.putIfAbsent(key, () => <String>{}).addAll(candidate.harnesses);
      final existing = scopes[key];
      if (existing == null ||
          (_scopeRank(candidate.scope) < _scopeRank(existing))) {
        scopes[key] = candidate.scope;
      }
      destinations.putIfAbsent(key, () => candidate.destination);
      byPath.putIfAbsent(key, () => candidate);
    }
    final result = <InstructionCandidate>[
      for (final entry in byPath.entries)
        InstructionCandidate(
          path: entry.value.path,
          kind: entry.value.kind,
          scope: scopes[entry.key]!,
          names: names[entry.key]!,
          harnesses: harnesses[entry.key]!,
          destination: destinations[entry.key],
        ),
    ];
    result.sort((left, right) {
      final scopeOrder = _scopeRank(left.scope)
          .compareTo(_scopeRank(right.scope));
      if (scopeOrder != 0) return scopeOrder;
      final byPathOrder = left.path.compareTo(right.path);
      if (byPathOrder != 0) return byPathOrder;
      final leftName = left.names.isEmpty
          ? ''
          : (left.names.toList()..sort()).first;
      final rightName = right.names.isEmpty
          ? ''
          : (right.names.toList()..sort()).first;
      return leftName.compareTo(rightName);
    });
    return List<InstructionCandidate>.unmodifiable(result);
  }

  int _scopeRank(String scope) => scope == 'project' ? 0 : 1;
}
