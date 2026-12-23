import 'dart:io';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../agent_inventory.dart';
import '../harness/harness_catalog.dart';
import '../mcp/mcp_native.dart';
import '../mcp/mcp_ownership_ledger.dart';
import '../mcp/mcp_types.dart';
import '../services/agent_lifecycle_service.dart';
import '../services/lifecycle_state_service.dart';
import '../services/prompt_inspection_service.dart';
import '../skill_files.dart';
import 'transfer_fingerprint.dart';
import 'transfer_occurrence.dart';
import 'transfer_profile.dart';

/// The bounded discovery budget for one transfer inventory.
const int _maxDiscoveryEntries = 20000;
const int _maxDiscoveryAncestors = 64;

/// Caller-supplied discovery context.
final class TransferDiscoveryInput {
  const TransferDiscoveryInput({required this.options});

  /// The lifecycle options carrying scope roots and the operation directory.
  final LifecycleOptions options;
}

/// One literal destination namespace and its availability.
final class TransferNamespaceAvailability {
  const TransferNamespaceAvailability({
    required this.namespace,
    required this.available,
    this.reason,
    this.documentationBaseline,
    this.compatibility,
  });

  /// The literal `scope/harness/kind` identity.
  final TransferNamespace namespace;

  /// Whether the namespace accepts drops.
  final bool available;

  /// Why the namespace is unavailable; null when [available].
  final String? reason;

  /// The profile documentation baseline behind the decision.
  final String? documentationBaseline;

  /// The compatibility evidence basis of the profile.
  final TransferCompatibility? compatibility;

  Map<String, Object?> toJson() => <String, Object?>{
    'namespace': namespace.wire,
    'available': available,
    if (reason != null) 'reason': reason,
    if (documentationBaseline != null)
      'documentationBaseline': documentationBaseline,
    if (compatibility != null) 'compatibility': compatibility!.name,
  };
}

/// The complete discovered transfer inventory.
final class TransferInventory {
  const TransferInventory({
    required this.occurrences,
    required this.namespaces,
    required this.coverage,
  });

  /// Every discovered occurrence view, in deterministic order.
  final List<TransferOccurrenceView> occurrences;

  /// Every literal destination namespace with its availability.
  final List<TransferNamespaceAvailability> namespaces;

  /// Bounded coverage evidence for the discovery pass.
  final Map<String, Object?> coverage;

  /// The occurrence for [occurrenceId], or null when unknown.
  TransferOccurrenceView? occurrence(String occurrenceId) {
    for (final occurrence in occurrences) {
      if (occurrence.occurrenceId == occurrenceId) return occurrence;
    }
    return null;
  }

  /// The available destination namespaces, user/global before project.
  List<TransferNamespaceAvailability> get availableNamespaces => [
    for (final entry in namespaces)
      if (entry.available) entry,
  ];

  Map<String, Object?> toJson() => <String, Object?>{
    'coverage': coverage,
    'namespaces': [for (final entry in namespaces) entry.toJson()],
    'occurrences': [for (final view in occurrences) view.toJson()],
  };
}

/// Discovers native Skill and Prompt occurrence views across every supported
/// harness and both installation scopes.
///
/// Discovery is read-only: it never writes, adopts, or mutates management
/// records. Ownership is reported, never granted.
final class TransferDiscoveryService {
  TransferDiscoveryService({
    required this.state,
    this.fs = const local.LocalFileSystem(),
    PromptInspectionService? inspection,
    TransferFingerprint? fingerprint,
  }) : inspection = inspection ?? PromptInspectionService(fs: fs),
       fingerprint = fingerprint ?? TransferFingerprint(fs: fs);

  final LifecycleStateService state;
  final fslib.FileSystem fs;
  final PromptInspectionService inspection;
  final TransferFingerprint fingerprint;

  var _entries = 0;
  final _promptErrors = <String>[];

  /// The harnesses that consume the shared `.agents/skills` project root.
  static const Set<HarnessId> _sharedProjectConsumers = <HarnessId>{
    HarnessId.codex,
    HarnessId.antigravity,
  };

  /// The harnesses that consume the shared `~/.agents/skills` user root.
  static const Set<HarnessId> _sharedUserConsumers = <HarnessId>{
    HarnessId.codex,
  };

  /// Discovers the complete inventory for [input].
  Future<TransferInventory> discover(TransferDiscoveryInput input) async {
    _entries = 0;
    _promptErrors.clear();
    final occurrences = <TransferOccurrenceView>[];
    final fingerprints = <String, TransferSourceObservation>{};
    final records = <LifecycleScope, List<InstallationRecord>>{};

    TransferSourceObservation observeCached(String path) =>
        fingerprints.putIfAbsent(path, () => fingerprint.observe(path));

    for (final scope in const [LifecycleScope.user, LifecycleScope.project]) {
      final context = LifecycleContext.resolve(
        input.options.copyWith(scope: scope),
        fileSystem: fs,
      );
      List<InstallationRecord> scopeRecords;
      try {
        scopeRecords = state.records(context);
      } on Exception catch (error) {
        throw MambaException(
          'Transfer discovery could not read ${scope.name} lifecycle state; '
          'refusing to classify resources as unmanaged: $error',
          exitCode: 6,
        );
      }
      records[scope] = scopeRecords;

      for (final harness in HarnessId.values) {
        final spec = _skillSpec(harness);
        for (final root in _skillRoots(context, harness, spec)) {
          await _scanSkillRoot(
            context: context,
            scope: scope,
            harness: harness,
            root: root,
            records: scopeRecords,
            occurrences: occurrences,
            observe: observeCached,
            input: input,
          );
        }
        if (harness == HarnessId.pi) {
          for (final root in _promptTemplateRoots(context)) {
            await _scanPromptTemplateRoot(
              context: context,
              scope: scope,
              root: root,
              records: scopeRecords,
              occurrences: occurrences,
              observe: observeCached,
            );
          }
        }
      }
    }

    await _discoverAgents(input, occurrences);
    _discoverMcp(input, occurrences, records);

    occurrences.sort((left, right) {
      final byNamespace = left.namespace.compareTo(right.namespace);
      if (byNamespace != 0) return byNamespace;
      final byPath = left.path.compareTo(right.path);
      if (byPath != 0) return byPath;
      return left.kind.index.compareTo(right.kind.index);
    });

    return TransferInventory(
      occurrences: List<TransferOccurrenceView>.unmodifiable(occurrences),
      namespaces: _namespaces(input),
      coverage: <String, Object?>{
        'status': 'complete',
        'entries': _entries,
        'scopes': const ['user', 'project'],
        'harnesses': [for (final id in HarnessId.values) id.wireName],
        if (_promptErrors.isNotEmpty)
          'promptErrors': List<String>.unmodifiable(_promptErrors),
      },
    );
  }

  Future<void> _discoverAgents(
    TransferDiscoveryInput input,
    List<TransferOccurrenceView> occurrences,
  ) async {
    final agentInput = AgentInventoryInput(
      processWorkingDirectory: input.options.processWorkingDirectory,
      environment: input.options.environment,
      scope: AgentScope.all,
      cwd: input.options.cwd,
      projectRoot: input.options.projectRoot,
      home: input.options.home,
      claudeConfigDir: input.options.claudeConfigDir,
      codexHome: input.options.codexHome,
      piAgentDir: input.options.piAgentDir,
      geminiDir: input.options.geminiDir,
      readRoots: input.options.readRoots,
      stateDir: input.options.stateDir,
    );
    final AgentInventoryReport report;
    final AgentInventoryReport managed;
    try {
      report = await listNativeAgents(agentInput, fileSystem: fs);
      managed = AgentLifecycleService(
        state: state,
        fileSystem: fs,
      ).managementAware(report, agentInput);
    } on Object {
      return;
    }
    for (final occurrence in managed.occurrences) {
      if (occurrence['eligibility'] != 'native') continue;
      final scopeName = occurrence['scope'];
      final harnessName = occurrence['harness'];
      final path = occurrence['path'];
      if (scopeName is! String ||
          harnessName is! String ||
          path is! String) {
        continue;
      }
      final scope = scopeName == 'user'
          ? LifecycleScope.user
          : scopeName == 'project'
          ? LifecycleScope.project
          : null;
      if (scope == null) continue;
      final HarnessId harness;
      try {
        harness = HarnessId.fromWire(harnessName);
      } on Object {
        continue;
      }
      final identity = occurrence['identity'];
      String? name;
      if (identity is Map) {
        final nameMap = identity['name'];
        if (nameMap is Map && nameMap['resolved'] is String) {
          name = nameMap['resolved']! as String;
        }
      }
      name ??= occurrence['targetName'] as String?;
      if (name == null || name.isEmpty) continue;
      final TransferSourceObservation observation;
      try {
        observation = fingerprint.observe(path);
      } on MambaException {
        continue;
      }
      final form = occurrence['form'] as String? ?? 'agent-file';
      occurrences.add(
        TransferOccurrenceView(
          occurrenceId: TransferOccurrenceView.identifierFor(
            scope: scope,
            harness: harness,
            kind: TransferResourceKind.agent,
            nativeForm: form,
            path: path,
            fingerprint: observation.fingerprint,
          ),
          path: path,
          scope: scope,
          harness: harness,
          kind: TransferResourceKind.agent,
          nativeForm: form,
          placement: scope == LifecycleScope.project
              ? TransferPlacement.project
              : TransferPlacement.user,
          fingerprint: observation.fingerprint,
          name: name,
          installationId: occurrence['installationId'] as String?,
          managed: occurrence['management'] == 'managed',
        ),
      );
    }
  }

  void _discoverMcp(
    TransferDiscoveryInput input,
    List<TransferOccurrenceView> occurrences,
    Map<LifecycleScope, List<InstallationRecord>> records,
  ) {
    final context = McpNativeResolver.resolveLifecycleContext(
      fs,
      environment: input.options.environment,
      cwd: input.options.cwd,
      projectRoot: input.options.projectRoot,
      home: input.options.home,
      claudeConfigDir: input.options.claudeConfigDir,
      codexHome: input.options.codexHome,
      piAgentDir: input.options.piAgentDir,
      geminiDir: input.options.geminiDir,
      stateDir: input.options.stateDir,
    );
    final Map<String, McpRegistrationRecord> ledger;
    try {
      ledger = McpOwnershipLedger(
        fs: fs,
        stateRoot: context.stateRoot(LifecycleScope.user),
      ).read();
    } on Object {
      return;
    }
    const resolver = McpNativeResolver();
    for (final harness in HarnessId.values) {
      final mcpHarness = McpHarness.fromWire(harness.wireName);
      for (final scope in const [LifecycleScope.user, LifecycleScope.project]) {
        final mcpScope = McpScope.fromWire(scope.name);
        if (!McpNativeResolver.supports(mcpHarness, mcpScope)) continue;
        final locations = resolver.resolve(
          context,
          harness: mcpHarness,
          scope: mcpScope,
        );
        for (final location in locations) {
          final Map<String, Map<String, Object?>> entries;
          try {
            entries = McpNativeReader(fs).read(location);
          } on Object {
            continue;
          }
          final TransferSourceObservation observation;
          try {
            observation = fingerprint.observe(location.path);
          } on MambaException {
            continue;
          }
          for (final entry in entries.entries) {
            final name = entry.key;
            final identity = McpRegistrationIdentity(
              harness: mcpHarness,
              scope: mcpScope,
              location: location.path,
              name: name,
            );
            final record = ledger[identity.storageKey];
            final managed =
                record != null &&
                record.baselineDigest == mcpCanonicalDigest(entry.value);
            occurrences.add(
              TransferOccurrenceView(
                occurrenceId: TransferOccurrenceView.identifierFor(
                  scope: scope,
                  harness: harness,
                  kind: TransferResourceKind.mcp,
                  nativeForm: 'mcp-entry:$name',
                  path: location.path,
                  fingerprint: observation.fingerprint,
                ),
                path: location.path,
                scope: scope,
                harness: harness,
                kind: TransferResourceKind.mcp,
                nativeForm: 'mcp-entry:$name',
                placement: scope == LifecycleScope.project
                    ? TransferPlacement.project
                    : TransferPlacement.user,
                fingerprint: observation.fingerprint,
                name: name,
                installationId: record?.identity.storageKey,
                managed: managed,
              ),
            );
          }
        }
      }
    }
  }

  List<TransferNamespaceAvailability> _namespaces(
    TransferDiscoveryInput input,
  ) {
    final result = <TransferNamespaceAvailability>[];
    for (final scope in const [LifecycleScope.user, LifecycleScope.project]) {
      for (final harness in HarnessId.values) {
        final profile = TransferProfileCatalog.profileFor(harness);
        for (final kind in TransferResourceKind.values) {
          final availability = profile.availabilityOf(kind);
          final namespace = TransferNamespace.parse(
            transferNamespaceId(scope, harness, kind),
          )!;
          result.add(
            TransferNamespaceAvailability(
              namespace: namespace,
              available: availability.available,
              reason: availability.reason,
              documentationBaseline: profile.documentationBaseline,
              compatibility: profile.compatibility,
            ),
          );
        }
      }
    }
    return List<TransferNamespaceAvailability>.unmodifiable(result);
  }

  SkillHarnessSpec _skillSpec(HarnessId harness) =>
      HarnessCatalog.instance.requireFacet(harness, HarnessFacet.skill)
          as SkillHarnessSpec;

  /// The native Skill roots [harness] discovers in [scope].
  ///
  /// Project scope walks the bounded ancestor chain from the operation
  /// directory to the project root, matching Skill inventory. The shared
  /// `.agents/skills` root contributes a view for every consuming harness.
  List<String> _skillRoots(
    LifecycleContext context,
    HarnessId harness,
    SkillHarnessSpec spec,
  ) {
    final path = fs.path;
    if (context.scope == LifecycleScope.user) {
      final roots = <String>[
        for (final root in spec.discoveryRoots(context)) path.normalize(root),
      ];
      if (_sharedUserConsumers.contains(harness)) {
        roots.add(path.normalize(context.sharedSkillsRoot()));
      }
      return roots;
    }
    final roots = <String>[];
    final seen = <String>{};
    void add(String root) {
      final normalized = path.normalize(root);
      if (seen.add(normalized)) roots.add(normalized);
    }

    var current = context.cwd;
    for (var step = 0; step < _maxDiscoveryAncestors; step++) {
      add(path.join(current, spec.projectSkillsDirectory, 'skills'));
      if (spec.unifiesSharedProjectRoot ||
          _sharedProjectConsumers.contains(harness)) {
        add(path.join(current, '.agents', 'skills'));
      }
      if (path.equals(current, context.projectRoot)) break;
      final parent = path.dirname(current);
      if (path.equals(parent, current)) break;
      current = parent;
    }
    return roots;
  }

  /// The Pi native prompt-template roots for [context]'s scope.
  List<String> _promptTemplateRoots(LifecycleContext context) {
    final path = fs.path;
    if (context.scope == LifecycleScope.user) {
      return [path.normalize(path.join(context.piAgentRoot(), 'prompts'))];
    }
    final roots = <String>[];
    var current = context.cwd;
    for (var step = 0; step < _maxDiscoveryAncestors; step++) {
      roots.add(path.normalize(path.join(current, '.pi', 'prompts')));
      if (path.equals(current, context.projectRoot)) break;
      final parent = path.dirname(current);
      if (path.equals(parent, current)) break;
      current = parent;
    }
    return roots;
  }

  Future<void> _scanSkillRoot({
    required LifecycleContext context,
    required LifecycleScope scope,
    required HarnessId harness,
    required String root,
    required List<InstallationRecord> records,
    required List<TransferOccurrenceView> occurrences,
    required TransferSourceObservation Function(String) observe,
    required TransferDiscoveryInput input,
  }) async {
    final type = skillEntityType(root, followLinks: false, fs: fs);
    if (type != FileSystemEntityType.directory) return;
    final seen = <String>{};
    await _visitSkillDirectory(
      context: context,
      scope: scope,
      harness: harness,
      directory: root,
      depth: 0,
      seen: seen,
      records: records,
      occurrences: occurrences,
      observe: observe,
      input: input,
    );
  }

  Future<void> _visitSkillDirectory({
    required LifecycleContext context,
    required LifecycleScope scope,
    required HarnessId harness,
    required String directory,
    required int depth,
    required Set<String> seen,
    required List<InstallationRecord> records,
    required List<TransferOccurrenceView> occurrences,
    required TransferSourceObservation Function(String) observe,
    required TransferDiscoveryInput input,
  }) async {
    if (depth > 8) return;
    if (!seen.add(fs.path.normalize(directory))) return;
    List<fslib.FileSystemEntity> children;
    try {
      children = fs.directory(directory).listSync(followLinks: false);
    } on FileSystemException {
      return;
    }
    children.sort((a, b) => a.path.compareTo(b.path));
    for (final child in children) {
      if (++_entries > _maxDiscoveryEntries) {
        throw MambaException(
          'Transfer discovery exceeds the $_maxDiscoveryEntries-entry '
          'budget.',
          exitCode: 3,
        );
      }
      final type = skillEntityType(child.path, followLinks: false, fs: fs);
      if (type == FileSystemEntityType.directory) {
        final hasMarker =
            skillEntityType(
              fs.path.join(child.path, 'SKILL.md'),
              followLinks: false,
              fs: fs,
            ) ==
            FileSystemEntityType.file;
        if (hasMarker) {
          await _addSkillViews(
            context: context,
            scope: scope,
            harness: harness,
            path: fs.path.normalize(child.absolute.path),
            entityType: type,
            records: records,
            occurrences: occurrences,
            observe: observe,
            input: input,
          );
        }
        if (hasMarker) continue;
        await _visitSkillDirectory(
          context: context,
          scope: scope,
          harness: harness,
          directory: child.path,
          depth: depth + 1,
          seen: seen,
          records: records,
          occurrences: occurrences,
          observe: observe,
          input: input,
        );
        continue;
      }
      if (type == FileSystemEntityType.link && depth == 0) {
        await _addSkillViews(
          context: context,
          scope: scope,
          harness: harness,
          path: fs.path.normalize(child.absolute.path),
          entityType: type,
          records: records,
          occurrences: occurrences,
          observe: observe,
          input: input,
        );
      }
    }
  }

  Future<void> _addSkillViews({
    required LifecycleContext context,
    required LifecycleScope scope,
    required HarnessId harness,
    required String path,
    required FileSystemEntityType entityType,
    required List<InstallationRecord> records,
    required List<TransferOccurrenceView> occurrences,
    required TransferSourceObservation Function(String) observe,
    required TransferDiscoveryInput input,
  }) async {
    final observation = observe(path);
    final record = _recordAt(
      records,
      path,
      scope,
      harness,
      TransferResourceKind.skill,
      'skill',
    );
    final isLink = entityType == FileSystemEntityType.link;
    final name = fs.path.basename(path);

    occurrences.add(
      TransferOccurrenceView(
        occurrenceId: TransferOccurrenceView.identifierFor(
          scope: scope,
          harness: harness,
          kind: TransferResourceKind.skill,
          nativeForm: 'skill',
          path: path,
          fingerprint: observation.fingerprint,
        ),
        path: path,
        scope: scope,
        harness: harness,
        kind: TransferResourceKind.skill,
        nativeForm: 'skill',
        placement: scope == LifecycleScope.project
            ? TransferPlacement.project
            : TransferPlacement.user,
        fingerprint: observation.fingerprint,
        name: name,
        linkKind: isLink
            ? TransferLinkKind.directorySymlink
            : TransferLinkKind.none,
        linkTarget: observation.linkTarget,
        installationId: record?.installationId,
        managed: record != null,
      ),
    );

    if (isLink) return;
    await _addPromptView(
      scope: scope,
      harness: harness,
      path: path,
      fingerprint: observation.fingerprint,
      name: name,
      records: records,
      occurrences: occurrences,
      observe: observe,
      input: input,
    );
  }

  /// Adds a Prompt occurrence view when the harness's Native Prompt view
  /// classifies the source as a valid Prompt.
  Future<void> _addPromptView({
    required LifecycleScope scope,
    required HarnessId harness,
    required String path,
    required String fingerprint,
    required String name,
    required List<InstallationRecord> records,
    required List<TransferOccurrenceView> occurrences,
    required TransferSourceObservation Function(String) observe,
    required TransferDiscoveryInput input,
  }) async {
    final profile = TransferProfileCatalog.profileFor(harness);
    // Pi Prompt templates are regular files discovered from the dedicated
    // prompts root. A Skill directory with prompt-like frontmatter is not a
    // template and must not be relabeled as one.
    if (profile.promptForm == TransferPromptForm.template &&
        fs.typeSync(path, followLinks: false) !=
            fslib.FileSystemEntityType.file) {
      return;
    }
    if (!profile.availabilityOf(TransferResourceKind.prompt).available) {
      return;
    }
    final nativeForm = switch (profile.promptForm) {
      TransferPromptForm.skillBacked => 'skill-backed-prompt',
      TransferPromptForm.template => 'prompt-template',
      TransferPromptForm.unsupported => 'prompt',
    };
    final record = _recordAt(
      records,
      path,
      scope,
      harness,
      TransferResourceKind.prompt,
      nativeForm,
    );
    final PromptInspection report;
    try {
      report = await inspection.inspect(
        path,
        form: PromptForm.skill,
        consumer: _promptConsumer(harness),
        placement: scope == LifecycleScope.project
            ? PromptPlacement.project
            : PromptPlacement.user,
      );
    } on Exception catch (error) {
      _promptErrors.add('${harness.wireName}:$path:$error');
      return;
    }
    final view = report.selectedView;
    if (view == null ||
        view.classification != PromptClassification.prompt ||
        !view.valid) {
      return;
    }

    occurrences.add(
      TransferOccurrenceView(
        occurrenceId: TransferOccurrenceView.identifierFor(
          scope: scope,
          harness: harness,
          kind: TransferResourceKind.prompt,
          nativeForm: nativeForm,
          path: path,
          fingerprint: fingerprint,
        ),
        path: path,
        scope: scope,
        harness: harness,
        kind: TransferResourceKind.prompt,
        nativeForm: nativeForm,
        placement: scope == LifecycleScope.project
            ? TransferPlacement.project
            : TransferPlacement.user,
        fingerprint: fingerprint,
        name: name,
        installationId: record?.installationId,
        managed: record != null,
      ),
    );
  }

  PromptConsumer _promptConsumer(HarnessId harness) =>
      PromptConsumer.values.byName(harness.wireName);

  Future<void> _scanPromptTemplateRoot({
    required LifecycleContext context,
    required LifecycleScope scope,
    required String root,
    required List<InstallationRecord> records,
    required List<TransferOccurrenceView> occurrences,
    required TransferSourceObservation Function(String) observe,
  }) async {
    final profile = TransferProfileCatalog.profileFor(HarnessId.pi);
    if (!profile.availabilityOf(TransferResourceKind.prompt).available) {
      return;
    }
    final type = skillEntityType(root, followLinks: false, fs: fs);
    if (type != FileSystemEntityType.directory) return;
    final List<fslib.FileSystemEntity> children;
    try {
      children = fs.directory(root).listSync(followLinks: false);
    } on FileSystemException {
      return;
    }
    children.sort((a, b) => a.path.compareTo(b.path));
    for (final child in children) {
      if (++_entries > _maxDiscoveryEntries) {
        throw MambaException(
          'Transfer discovery exceeds the $_maxDiscoveryEntries-entry '
          'budget.',
          exitCode: 3,
        );
      }
      final type = skillEntityType(child.path, followLinks: false, fs: fs);
      if (type != FileSystemEntityType.file ||
          fs.path.extension(child.path).toLowerCase() != '.md') {
        continue;
      }
      final path = fs.path.normalize(child.absolute.path);
      final observation = observe(path);
      final record = _recordAt(
        records,
        path,
        scope,
        HarnessId.pi,
        TransferResourceKind.prompt,
        'prompt-template',
      );
      final name = fs.path.basenameWithoutExtension(child.path);
      occurrences.add(
        TransferOccurrenceView(
          occurrenceId: TransferOccurrenceView.identifierFor(
            scope: scope,
            harness: HarnessId.pi,
            kind: TransferResourceKind.prompt,
            nativeForm: 'prompt-template',
            path: path,
            fingerprint: observation.fingerprint,
          ),
          path: path,
          scope: scope,
          harness: HarnessId.pi,
          kind: TransferResourceKind.prompt,
          nativeForm: 'prompt-template',
          placement: scope == LifecycleScope.project
              ? TransferPlacement.project
              : TransferPlacement.user,
          fingerprint: observation.fingerprint,
          name: name,
          installationId: record?.installationId,
          managed: record != null,
        ),
      );
    }
  }

  InstallationRecord? _recordAt(
    List<InstallationRecord> records,
    String path,
    LifecycleScope scope,
    HarnessId harness,
    TransferResourceKind kind,
    String nativeForm,
  ) {
    final matches = records.where((record) {
      if (record.lifecycle != 'live' ||
          record.scope != scope ||
          !fs.path.equals(record.location, path)) {
        return false;
      }
      final ownsHarness =
          record.nativeDestination == harness.wireName ||
          (record.nativeDestination == 'shared' &&
              record.knownConsumers.contains(harness.wireName));
      if (!ownsHarness) return false;
      if (kind == TransferResourceKind.prompt &&
          nativeForm == 'prompt-template') {
        return record.kind == ArtifactKind.promptTemplate &&
            record.nativeForm == 'prompt-template';
      }
      return record.kind == ArtifactKind.skillCopy ||
          record.kind == ArtifactKind.skillLink ||
          record.kind == ArtifactKind.skillCanonical;
    });
    return matches.isEmpty ? null : matches.first;
  }
}
