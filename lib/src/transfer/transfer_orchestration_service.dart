import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';
import 'package:yaml/yaml.dart';
// ignore: implementation_imports
import 'package:yaml/src/event.dart' as yaml_event;
// ignore: implementation_imports
import 'package:yaml/src/parser.dart' as yaml_parser;

import '../harness/harness_catalog.dart';
import '../prompt_resource_path_scanner.dart';
import '../services/lifecycle_state_service.dart';
import '../services/prompt_inspection_service.dart';
import '../shared/native_links.dart';
import 'transfer_conversion.dart';
import 'transfer_discovery.dart';
import 'transfer_fingerprint.dart';
import 'transfer_occurrence.dart';
import 'transfer_profile.dart';
import 'transfer_request.dart';

/// One reviewed move request: an occurrence identifier and the literal
/// destination namespace it is assigned to.
final class TransferMoveRequest {
  const TransferMoveRequest({
    required this.occurrenceId,
    required this.destinationNamespace,
    this.agent = TransferAgentInputs.empty,
    this.omitFields = const <String>[],
  });

  final String occurrenceId;
  final String destinationNamespace;

  /// Agent conversion inputs collected interactively for this occurrence.
  final TransferAgentInputs agent;

  /// Reviewed MCP field omissions collected interactively for this entry.
  final List<String> omitFields;

  Map<String, Object?> toJson() => <String, Object?>{
    'occurrenceId': occurrenceId,
    'destinationNamespace': destinationNamespace,
    if (!agent.isEmpty)
      'agent': <String, Object?>{
        if (agent.model != null) 'model': agent.model,
        if (agent.tools.isNotEmpty) 'tools': agent.tools,
        if (agent.effort != null) 'effort': agent.effort,
        if (agent.sets.isNotEmpty) 'sets': agent.sets,
        if (agent.decisions.isNotEmpty) 'decisions': agent.decisions,
        if (agent.references.isNotEmpty) 'references': agent.references,
      },
    if (omitFields.isNotEmpty) 'omitFields': omitFields,
  };
}

/// A blocking plan refusal.
final class TransferPlanBlock {
  const TransferPlanBlock({
    required this.code,
    required this.message,
    this.occurrenceId,
    this.namespace,
  });

  final String code;
  final String message;
  final String? occurrenceId;
  final String? namespace;

  Map<String, Object?> toJson() => <String, Object?>{
    'code': code,
    'message': message,
    if (occurrenceId != null) 'occurrenceId': occurrenceId,
    if (namespace != null) 'namespace': namespace,
  };
}

/// The planned publication of one destination namespace entry.
final class TransferDestinationPlan {
  const TransferDestinationPlan({
    required this.namespace,
    required this.targetPath,
    required this.occurrenceIds,
    this.coalescedNamespaces = const <TransferNamespace>[],
    required this.conversions,
    this.inPlaceSourcePath,
  });

  /// The literal destination namespace.
  final TransferNamespace namespace;

  /// The exact native path the destination publishes to.
  final String targetPath;

  /// The occurrence identifiers coalesced into this destination.
  final List<String> occurrenceIds;

  /// Other literal namespaces that resolve to the same physical target.
  final List<TransferNamespace> coalescedNamespaces;

  /// The strict conversion account per source occurrence.
  final List<TransferConversionResult> conversions;

  /// When the destination republishes over its own protected source path
  /// (an in-place kind conversion), the source path being replaced.
  final String? inPlaceSourcePath;

  /// Every blocking conversion refusal.
  List<TransferConversionBlock> get blocks => [
    for (final conversion in conversions) ...conversion.blocks,
  ];

  bool get blocked => blocks.isNotEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'namespace': namespace.id,
    'targetPath': targetPath,
    'occurrenceIds': occurrenceIds,
    if (coalescedNamespaces.isNotEmpty)
      'coalescedNamespaces': [for (final item in coalescedNamespaces) item.id],
    if (inPlaceSourcePath != null) 'inPlaceSourcePath': inPlaceSourcePath,
    'conversions': [for (final c in conversions) c.toJson()],
  };
}

/// One protected source path and every view it carries.
final class TransferSourceGroupPlan {
  const TransferSourceGroupPlan({
    required this.path,
    required this.observation,
    required this.occurrences,
    required this.retainedOccurrenceIds,
  });

  /// The shared native source path.
  final String path;

  /// The protected observation bound at plan time.
  final TransferSourceObservation observation;

  /// The occurrence views this transfer moves away from [path].
  final List<TransferOccurrenceView> occurrences;

  /// Views at the same path that stay behind; when non-empty the source is
  /// copied rather than retired.
  final List<String> retainedOccurrenceIds;

  /// Whether the source path is fully retired after publication.
  bool get retireSource => retainedOccurrenceIds.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'observation': observation.toJson(),
    'occurrenceIds': [for (final view in occurrences) view.occurrenceId],
    'retainedOccurrenceIds': retainedOccurrenceIds,
  };
}

/// A complete, reviewed transfer plan.
final class TransferPlan {
  const TransferPlan({
    required this.planId,
    required this.requests,
    required this.groups,
    required this.destinations,
    required this.blocks,
  });

  /// The stable digest of the plan content.
  final String planId;

  /// The reviewed move requests this plan was built from.
  final List<TransferMoveRequest> requests;

  /// The protected source groups.
  final List<TransferSourceGroupPlan> groups;

  /// The planned destinations.
  final List<TransferDestinationPlan> destinations;

  /// Every blocking refusal; a non-empty list means the plan cannot commit.
  final List<TransferPlanBlock> blocks;

  bool get ready => blocks.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'planId': planId,
    'requests': [for (final request in requests) request.toJson()],
    'groups': [for (final group in groups) group.toJson()],
    'destinations': [for (final d in destinations) d.toJson()],
    'blocks': [for (final block in blocks) block.toJson()],
  };
}

/// The durable evidence of an interrupted or completed transfer.
final class TransferTransaction {
  const TransferTransaction({
    required this.transactionId,
    required this.planId,
    required this.phase,
    required this.groups,
    required this.destinations,
    required this.createdAt,
    required this.stagingRoot,
    this.publishedPaths = const <String>[],
    this.retiredPaths = const <String>[],
    this.stagedDestinations = const <String, TransferSourceObservation>{},
    this.error,
  });

  final String transactionId;
  final String planId;
  final String phase;
  final List<Map<String, Object?>> groups;
  final List<Map<String, Object?>> destinations;
  final String createdAt;
  final String stagingRoot;
  final List<String> publishedPaths;
  final List<String> retiredPaths;
  final Map<String, TransferSourceObservation> stagedDestinations;
  final String? error;

  factory TransferTransaction.fromJson(Object? value) {
    if (value is! Map) {
      throw const FormatException('Transfer transaction must be an object.');
    }
    String requiredString(String key) {
      final item = value[key];
      if (item is! String || item.isEmpty) {
        throw FormatException('Transfer transaction field $key is invalid.');
      }
      return item;
    }

    List<Map<String, Object?>> maps(String key) {
      final item = value[key];
      if (item is! List) {
        throw FormatException('Transfer transaction field $key is invalid.');
      }
      return [
        for (final entry in item)
          if (entry is Map)
            Map<String, Object?>.from(entry)
          else
            throw FormatException(
              'Transfer transaction field $key is invalid.',
            ),
      ];
    }

    List<String> strings(String key) {
      final item = value[key];
      if (item == null) return const <String>[];
      if (item is! List || item.any((entry) => entry is! String)) {
        throw FormatException('Transfer transaction field $key is invalid.');
      }
      return [for (final entry in item) entry as String];
    }

    final schemaVersion = value['schemaVersion'];
    if (schemaVersion != null && schemaVersion != 2) {
      throw const FormatException('Unsupported transfer evidence schema.');
    }
    final staged = <String, TransferSourceObservation>{};
    final stagedValue = value['stagedDestinations'];
    if (stagedValue != null && stagedValue is! Map) {
      throw const FormatException('Staged destinations are invalid.');
    }
    if (stagedValue is Map) {
      for (final entry in stagedValue.entries) {
        if (entry.key is! String) {
          throw const FormatException('Staged destination key is invalid.');
        }
        staged[entry.key as String] = TransferSourceObservation.fromJson(
          entry.value,
        );
      }
    }
    return TransferTransaction(
      transactionId: requiredString('transactionId'),
      planId: requiredString('planId'),
      phase: requiredString('phase'),
      groups: maps('groups'),
      destinations: maps('destinations'),
      createdAt: requiredString('createdAt'),
      stagingRoot: requiredString('stagingRoot'),
      publishedPaths: strings('publishedPaths'),
      retiredPaths: strings('retiredPaths'),
      stagedDestinations: Map<String, TransferSourceObservation>.unmodifiable(
        staged,
      ),
      error: value['error'] == null
          ? null
          : value['error'] is String
          ? value['error'] as String
          : throw const FormatException(
              'Transfer transaction error is invalid.',
            ),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': 2,
    'transactionId': transactionId,
    'planId': planId,
    'phase': phase,
    'groups': groups,
    'destinations': destinations,
    'createdAt': createdAt,
    'stagingRoot': stagingRoot,
    'publishedPaths': publishedPaths,
    'retiredPaths': retiredPaths,
    'stagedDestinations': {
      for (final entry in stagedDestinations.entries)
        entry.key: entry.value.toJson(),
    },
    if (error != null) 'error': error,
  };
}

enum TransferRecoveryAction { rollback, complete }

/// Orchestrates reviewed cross-harness Skill and Prompt transfers.
///
/// The seam is plan → preflight → atomic commit. Planning is read-only and
/// produces the complete field account and every blocking refusal.
/// Committing re-derives the plan, refuses any drift, stages every
/// destination, verifies staged content, publishes, retires sources, and
/// records durable recovery evidence. Managed records are refused until the
/// lifecycle coordinator can reconcile identity, backups, and cross-scope
/// ledger membership transactionally. Unmanaged transactions can be inspected
/// and recovered conservatively.

final class TransferOrchestrationService {
  TransferOrchestrationService({
    required this.state,
    required this.options,
    this.fs = const local.LocalFileSystem(),
    TransferDiscoveryService? discovery,
    TransferFingerprint? fingerprint,
    PromptInspectionService? inspection,
  }) : discovery =
           discovery ??
           TransferDiscoveryService(
             state: state,
             fs: fs,
             fingerprint: fingerprint,
           ),
       fingerprint = fingerprint ?? TransferFingerprint(fs: fs),
       inspection = inspection ?? PromptInspectionService(fs: fs) {
    _contexts = <LifecycleScope, LifecycleContext>{
      for (final scope in const <LifecycleScope>[
        LifecycleScope.project,
        LifecycleScope.user,
      ])
        scope: LifecycleContext.resolve(
          options.copyWith(
            scope: scope,
            clearProjectRoot: scope == LifecycleScope.user,
          ),
          fileSystem: fs,
        ),
    };
  }

  final LifecycleStateService state;
  final LifecycleOptions options;
  final fslib.FileSystem fs;
  final TransferDiscoveryService discovery;
  final TransferFingerprint fingerprint;
  final PromptInspectionService inspection;

  late final Map<LifecycleScope, LifecycleContext> _contexts;

  static const int _maxMarkdownBytes = 1024 * 1024;

  /// Discovers the inventory and builds the reviewed plan for [requests].
  Future<TransferPlan> plan(
    List<TransferMoveRequest> requests, {
    Map<String, String> harnessVersions = const <String, String>{},
  }) async {
    final inventory = await discovery.discover(
      TransferDiscoveryInput(options: options),
    );
    return _buildPlan(inventory, requests, harnessVersions);
  }

  Future<TransferPlan> _buildPlan(
    TransferInventory inventory,
    List<TransferMoveRequest> requests,
    Map<String, String> harnessVersions,
  ) async {
    final blocks = <TransferPlanBlock>[];
    final byId = <String, TransferOccurrenceView>{
      for (final view in inventory.occurrences) view.occurrenceId: view,
    };

    // Validate requests: known occurrences, literal namespaces, and allow
    // deliberate fan-out while refusing the same occurrence/namespace pair
    // twice.
    final assignments = <String, List<TransferNamespace>>{};
    for (final request in requests) {
      final view = byId[request.occurrenceId];
      if (view == null) {
        blocks.add(
          TransferPlanBlock(
            code: 'UNKNOWN_OCCURRENCE',
            message: 'No discovered occurrence has id ${request.occurrenceId}.',
            occurrenceId: request.occurrenceId,
          ),
        );
        continue;
      }
      final namespace = TransferNamespace.parse(request.destinationNamespace);
      if (namespace == null) {
        blocks.add(
          TransferPlanBlock(
            code: 'INVALID_NAMESPACE',
            message:
                'The destination namespace is not a literal '
                'scope/harness/kind identity: ${request.destinationNamespace}',
            occurrenceId: request.occurrenceId,
          ),
        );
        continue;
      }
      final previous = assignments.putIfAbsent(
        request.occurrenceId,
        () => <TransferNamespace>[],
      );
      if (previous.any((item) => item.id == namespace.id)) {
        blocks.add(
          TransferPlanBlock(
            code: 'DUPLICATE_REQUEST',
            message:
                'Occurrence ${request.occurrenceId} is assigned to the '
                'same destination more than once.',
            occurrenceId: request.occurrenceId,
            namespace: namespace.id,
          ),
        );
        continue;
      }
      previous.add(namespace);
      if (namespace.id == view.namespace) {
        blocks.add(
          TransferPlanBlock(
            code: 'NOOP_DESTINATION',
            message:
                'The destination namespace is the occurrence\'s own '
                'namespace; nothing would change.',
            occurrenceId: request.occurrenceId,
            namespace: namespace.id,
          ),
        );
      }
    }

    // Group the moved occurrences by shared native path.
    final movedIds = assignments.keys.toSet();
    final groupsByPath = <String, List<TransferOccurrenceView>>{};
    for (final id in movedIds) {
      final view = byId[id]!;
      groupsByPath
          .putIfAbsent(view.path, () => <TransferOccurrenceView>[])
          .add(view);
    }

    // Every occurrence at a moved path decides whether the source retires.
    final allAtPath = <String, List<TransferOccurrenceView>>{};
    for (final view in inventory.occurrences) {
      allAtPath
          .putIfAbsent(view.path, () => <TransferOccurrenceView>[])
          .add(view);
    }

    final groups = <TransferSourceGroupPlan>[];
    for (final entry in groupsByPath.entries) {
      final path = entry.key;
      late final TransferSourceObservation observation;
      try {
        observation = fingerprint.observe(path);
      } on MambaException catch (error) {
        blocks.add(
          TransferPlanBlock(code: 'SOURCE_UNREADABLE', message: error.message),
        );
        continue;
      }
      final retained = <String>[
        for (final view in allAtPath[path] ?? const <TransferOccurrenceView>[])
          if (!movedIds.contains(view.occurrenceId)) view.occurrenceId,
      ];
      groups.add(
        TransferSourceGroupPlan(
          path: path,
          observation: observation,
          occurrences: List<TransferOccurrenceView>.unmodifiable(entry.value),
          retainedOccurrenceIds: List<String>.unmodifiable(retained),
        ),
      );
    }
    groups.sort((left, right) => left.path.compareTo(right.path));

    // Resolve destinations by physical target, coalescing equivalent
    // namespace requests that land at the same native path.
    final destinationKeys = <String, _DestinationBuilder>{};
    for (final entry in assignments.entries) {
      final view = byId[entry.key]!;
      for (final namespace in entry.value) {
        final availability = TransferProfileCatalog.profileFor(
          namespace.harness,
        ).availabilityOf(namespace.kind);
        if (!availability.available) {
          blocks.add(
            TransferPlanBlock(
              code: 'NAMESPACE_UNAVAILABLE',
              message:
                  availability.reason ??
                  'The ${namespace.id} namespace is unavailable.',
              occurrenceId: view.occurrenceId,
              namespace: namespace.id,
            ),
          );
          continue;
        }
        final targetPath = _targetPath(namespace, view.name);
        if (targetPath == null) {
          blocks.add(
            TransferPlanBlock(
              code: 'NAMESPACE_UNAVAILABLE',
              message:
                  'The ${namespace.harness.wireName} Prompt form has no '
                  'native template root.',
              occurrenceId: view.occurrenceId,
              namespace: namespace.id,
            ),
          );
          continue;
        }
        if (view.managed) {
          blocks.add(
            TransferPlanBlock(
              code: 'MANAGED_TRANSFER_UNSUPPORTED',
              message:
                  'Managed occurrences require the lifecycle coordinator; '
                  'this engine refuses speculative ledger transitions.',
              occurrenceId: view.occurrenceId,
              namespace: namespace.id,
            ),
          );
          continue;
        }
        final targetForm = namespace.kind == TransferResourceKind.prompt
            ? TransferProfileCatalog.profileFor(namespace.harness).promptForm
            : null;
        final sameNativeForm =
            namespace.kind == view.kind &&
            ((view.nativeForm == 'skill' &&
                    namespace.kind == TransferResourceKind.skill) ||
                (view.nativeForm == 'prompt-template' &&
                    targetForm == TransferPromptForm.template) ||
                (view.nativeForm == 'skill-backed-prompt' &&
                    targetForm == TransferPromptForm.skillBacked));
        if (view.isLink && !sameNativeForm) {
          blocks.add(
            TransferPlanBlock(
              code: 'LINK_CONVERSION_UNSUPPORTED',
              message:
                  'Linked sources may only relocate without changing kind or '
                  'native form.',
              occurrenceId: view.occurrenceId,
              namespace: namespace.id,
            ),
          );
          continue;
        }
        final key = targetPath;
        final builder = destinationKeys.putIfAbsent(
          key,
          () =>
              _DestinationBuilder(namespace: namespace, targetPath: targetPath),
        );
        if (builder.namespace.id != namespace.id) {
          final builderForm =
              builder.namespace.kind == TransferResourceKind.prompt
              ? TransferProfileCatalog.profileFor(builder.namespace.harness)
                    .promptForm
              : null;
          if (builder.namespace.kind != namespace.kind ||
              builderForm != targetForm) {
            blocks.add(
              TransferPlanBlock(
                code: 'PHYSICAL_TARGET_COLLISION',
                message:
                    'Multiple literal namespaces resolve to one physical '
                    'target with incompatible native forms.',
                occurrenceId: view.occurrenceId,
                namespace: namespace.id,
              ),
            );
            continue;
          }
          if (!builder.coalescedNamespaces.any(
            (item) => item.id == namespace.id,
          )) {
            builder.coalescedNamespaces.add(namespace);
          }
        }
        builder.views.add(view);
      }
    }

    final destinations = <TransferDestinationPlan>[];
    for (final builder in destinationKeys.values) {
      // Physical target collisions refuse, except an in-place kind
      // conversion that republishes over its own fully-moved source.
      final sourceGroup = groups.where(
        (group) => fs.path.equals(group.path, builder.targetPath),
      );
      final inPlace = sourceGroup.isNotEmpty && sourceGroup.first.retireSource
          ? sourceGroup.first.path
          : null;
      if (inPlace == null) {
        final type = fs.typeSync(builder.targetPath, followLinks: false);
        if (type != fslib.FileSystemEntityType.notFound) {
          blocks.add(
            TransferPlanBlock(
              code: 'TARGET_OCCUPIED',
              message: 'The destination already exists: ${builder.targetPath}',
              namespace: builder.namespace.id,
            ),
          );
        }
        if (sourceGroup.isNotEmpty) {
          blocks.add(
            TransferPlanBlock(
              code: 'TARGET_IS_SOURCE',
              message:
                  'The destination is also a protected source path '
                  'with retained views: ${builder.targetPath}',
              namespace: builder.namespace.id,
            ),
          );
        }
      }
      for (final group in groups) {
        if (fs.path.equals(group.path, builder.targetPath)) continue;
        if (fs.path.isWithin(group.path, builder.targetPath) ||
            fs.path.isWithin(builder.targetPath, group.path)) {
          blocks.add(
            TransferPlanBlock(
              code: 'SOURCE_TARGET_OVERLAP',
              message:
                  'The destination overlaps a protected source tree: '
                  '${builder.targetPath}.',
              namespace: builder.namespace.id,
            ),
          );
        }
      }
      final recordCollision = await _liveRecordAt(builder.targetPath);
      if (recordCollision != null) {
        blocks.add(
          TransferPlanBlock(
            code: 'TARGET_MANAGED',
            message:
                'The destination is already managed by installation '
                '${recordCollision.installationId}.',
            namespace: builder.namespace.id,
          ),
        );
      }

      // Strict conversion accounting per source view.
      final conversions = <TransferConversionResult>[];
      for (final view in builder.views) {
        conversions.add(
          await _assessConversion(view, builder.namespace, harnessVersions),
        );
      }
      if (conversions.map((item) => jsonEncode(item.toJson())).toSet().length >
          1) {
        blocks.add(
          TransferPlanBlock(
            code: 'COALESCED_CONVERSION_CONFLICT',
            message:
                'Coalesced source views require different rendered output; '
                'assign only one compatible view to this target.',
            namespace: builder.namespace.id,
          ),
        );
      }
      // Contradictory coalescing: two different sources demanding one
      // physical target are refused unless they are the same path.
      final sourcePaths = builder.views.map((view) => view.path).toSet();
      if (sourcePaths.length > 1) {
        blocks.add(
          TransferPlanBlock(
            code: 'CONTRADICTORY_DESTINATION',
            message:
                'Multiple source paths demand the same destination '
                '${builder.targetPath}.',
            namespace: builder.namespace.id,
          ),
        );
      }
      destinations.add(
        TransferDestinationPlan(
          namespace: builder.namespace,
          coalescedNamespaces: List<TransferNamespace>.unmodifiable(
            builder.coalescedNamespaces,
          ),
          targetPath: builder.targetPath,
          inPlaceSourcePath: inPlace,
          occurrenceIds: List<String>.unmodifiable([
            for (final view in builder.views) view.occurrenceId,
          ]),
          conversions: List<TransferConversionResult>.unmodifiable(conversions),
        ),
      );
    }
    destinations.sort(
      (left, right) => left.targetPath.compareTo(right.targetPath),
    );
    for (final destination in destinations) {
      for (final block in destination.blocks) {
        blocks.add(
          TransferPlanBlock(
            code: block.code,
            message: block.message,
            namespace: destination.namespace.id,
          ),
        );
      }
    }

    final payload = jsonEncode(<String, Object?>{
      'harnessVersions': harnessVersions,
      'groups': [for (final group in groups) group.toJson()],
      'destinations': [for (final d in destinations) d.toJson()],
      'blocks': [for (final block in blocks) block.toJson()],
    });
    return TransferPlan(
      planId: sha256.convert(utf8.encode(payload)).toString(),
      requests: List<TransferMoveRequest>.unmodifiable(requests),
      groups: List<TransferSourceGroupPlan>.unmodifiable(groups),
      destinations: List<TransferDestinationPlan>.unmodifiable(destinations),
      blocks: List<TransferPlanBlock>.unmodifiable(blocks),
    );
  }

  /// The exact native target path for [namespace] and resource [name].
  String? _targetPath(TransferNamespace namespace, String name) {
    if (name.isEmpty || name.contains('/') || name.contains('\\')) {
      return null;
    }
    final context = _contexts[namespace.scope]!;
    final path = fs.path;
    if (namespace.kind == TransferResourceKind.skill) {
      final spec = _skillSpec(namespace.harness);
      return path.join(
        spec.root(context, userScope: namespace.scope == LifecycleScope.user),
        name,
      );
    }
    final profile = TransferProfileCatalog.profileFor(namespace.harness);
    return switch (profile.promptForm) {
      TransferPromptForm.skillBacked => path.join(
        _skillSpec(namespace.harness)
            .root(context, userScope: namespace.scope == LifecycleScope.user),
        name,
      ),
      TransferPromptForm.template =>
        _promptTemplateRoot(context) == null
            ? null
            : path.join(_promptTemplateRoot(context)!, '$name.md'),
      TransferPromptForm.unsupported => null,
    };
  }

  String? _promptTemplateRoot(LifecycleContext context) {
    final spec = HarnessCatalog.instance.facet(
      HarnessId.pi,
      HarnessFacet.prompt,
    );
    if (spec is! PromptHarnessSpec) return null;
    return spec.templateRoot(context);
  }

  SkillHarnessSpec _skillSpec(HarnessId harness) =>
      HarnessCatalog.instance.requireFacet(harness, HarnessFacet.skill)
          as SkillHarnessSpec;

  Future<InstallationRecord?> _liveRecordAt(String path) async {
    for (final context in _contexts.values) {
      List<InstallationRecord> records;
      try {
        records = state.records(context);
      } on Exception catch (error) {
        throw MambaException(
          'Transfer planning could not read lifecycle state; refusing to '
          'infer an unmanaged destination: $error',
          exitCode: 6,
        );
      }
      for (final record in records) {
        if (record.lifecycle == 'live' &&
            fs.path.equals(record.location, path)) {
          return record;
        }
      }
    }
    return null;
  }

  /// Assesses one source view against its destination namespace.
  Future<TransferConversionResult> _assessConversion(
    TransferOccurrenceView view,
    TransferNamespace namespace,
    Map<String, String> harnessVersions,
  ) async {
    final sourceHarness = view.harness;
    final targetHarness = namespace.harness;
    final targetKind = namespace.kind;

    // Parse the protected source document.
    final document = _readSourceDocument(view);
    if (document == null || document.fields['__malformed__'] == true) {
      return TransferConversionResult(
        entries: const <TransferFieldAccountEntry>[],
        blocks: <TransferConversionBlock>[
          TransferConversionBlock(
            code: document == null ? 'SOURCE_UNREADABLE' : 'SOURCE_MALFORMED',
            message: document == null
                ? 'The source document could not be read: ${view.path}'
                : 'The source document has invalid or missing frontmatter: ${view.path}',
          ),
        ],
        renderedFiles: const <String, String>{},
        removedEntries: const <String>[],
      );
    }

    // Native invocation semantics from the consumer view.
    TransferSourceSemantics semantics = const TransferSourceSemantics();
    List<String> extraEntries = const <String>[];
    final isTemplate = view.nativeForm == 'prompt-template';
    try {
      final report = await inspection.inspect(
        isTemplate ? view.path : view.path,
        form: isTemplate ? PromptForm.template : PromptForm.skill,
        consumer: _promptConsumer(view.harness),
      );
      final promptView = report.views[_promptConsumer(view.harness)];
      if (promptView != null) {
        semantics = TransferSourceSemantics(
          argumentExpressions: promptView.argumentExpressions,
          dynamicShell: promptView.dynamicShell,
          resourceReferences: PromptResourcePathScanner.scan(document.body)
              .isNotEmpty,
        );
      }
      if (!isTemplate && view.kind == TransferResourceKind.skill) {
        extraEntries = await _extraSkillEntries(view.path);
      }
    } on Exception {
      // Inspection failure is not fatal for same-kind copies; conversions
      // treat missing semantics as unverifiable below.
    }
    semantics = TransferSourceSemantics(
      argumentExpressions: semantics.argumentExpressions,
      dynamicShell: semantics.dynamicShell,
      resourceReferences:
          semantics.resourceReferences ||
          PromptResourcePathScanner.scan(document.body).isNotEmpty,
      extraEntries: extraEntries,
    );

    return TransferConversionEngine.assess(
      sourceKind: view.kind,
      targetKind: targetKind,
      sourceHarness: sourceHarness,
      targetHarness: targetHarness,
      sourceForm: view.nativeForm,
      sourceFields: document.fields,
      sourceBody: document.body,
      name: view.name,
      semantics: semantics,
    );
  }

  PromptConsumer _promptConsumer(HarnessId harness) =>
      PromptConsumer.values.byName(harness.wireName);

  /// Reads the frontmatter fields and markdown body of the source's native
  /// document. Returns null when the document is absent or oversized.
  _SourceDocument? _readSourceDocument(TransferOccurrenceView view) {
    final String documentPath;
    if (view.nativeForm == 'prompt-template') {
      documentPath = view.path;
    } else {
      documentPath = fs.path.join(view.path, 'SKILL.md');
    }
    if (fs.typeSync(documentPath) != fslib.FileSystemEntityType.file) {
      return null;
    }
    final file = fs.file(documentPath);
    final String text;
    try {
      if (file.lengthSync() > _maxMarkdownBytes) return null;
      text = file.readAsStringSync();
    } on Exception {
      return null;
    }
    var fields = <String, Object?>{};
    var body = text;
    final lines = text.split('\n');
    final hasFrontmatter = lines.isNotEmpty && lines.first.trimRight() == '---';
    if (!hasFrontmatter && view.nativeForm != 'prompt-template') {
      fields = <String, Object?>{'__malformed__': true};
    } else if (hasFrontmatter) {
      var end = 1;
      while (end < lines.length && lines[end].trimRight() != '---') {
        end++;
      }
      if (end == lines.length) {
        fields = <String, Object?>{'__malformed__': true};
      } else {
        final yamlText = lines.sublist(1, end).join('\n');
        try {
          final loaded = _boundedYamlMap(yamlText);
          fields = <String, Object?>{
            for (final entry in loaded.entries)
              entry.key.toString(): _freeze(entry.value),
          };
        } on Exception {
          fields = <String, Object?>{'__malformed__': true};
        }
        body = lines.sublist(end + 1).join('\n');
      }
    }
    return _SourceDocument(fields: fields, body: body);
  }

  YamlMap _boundedYamlMap(String text) {
    if (utf8.encode(text).length > 65536) {
      throw const FormatException('YAML exceeds the transfer byte budget.');
    }
    final parser = yaml_parser.Parser(text);
    var depth = 0;
    var nodes = 0;
    while (!parser.isDone) {
      final event = parser.parse();
      if (event is yaml_event.AliasEvent) {
        throw const FormatException('YAML aliases are unsupported.');
      }
      if (event is yaml_event.ScalarEvent ||
          event is yaml_event.MappingStartEvent ||
          event is yaml_event.SequenceStartEvent) {
        nodes++;
      }
      if (event is yaml_event.MappingStartEvent ||
          event is yaml_event.SequenceStartEvent) {
        depth++;
      }
      if (event.type == yaml_event.EventType.mappingEnd ||
          event.type == yaml_event.EventType.sequenceEnd) {
        depth--;
      }
      if (nodes > 4096 || depth > 32) {
        throw const FormatException('YAML exceeds the transfer node budget.');
      }
    }
    final loaded = loadYaml(text);
    if (loaded is! YamlMap) {
      throw const FormatException('YAML frontmatter must be a mapping.');
    }
    var count = 0;
    bool bounded(Object? value, int level) {
      if (++count > 4096 || level > 32) return false;
      if (value is Map) {
        for (final entry in value.entries) {
          if (!bounded(entry.key, level + 1) ||
              !bounded(entry.value, level + 1)) {
            return false;
          }
        }
      } else if (value is List) {
        for (final item in value) {
          if (!bounded(item, level + 1)) return false;
        }
      }
      return true;
    }

    if (!bounded(loaded, 0)) {
      throw const FormatException('YAML exceeds the transfer node budget.');
    }
    return loaded;
  }

  Object? _freeze(Object? value) {
    if (value is YamlMap) {
      return <String, Object?>{
        for (final entry in value.entries)
          entry.key.toString(): _freeze(entry.value),
      };
    }
    if (value is YamlList) {
      return [for (final item in value) _freeze(item)];
    }
    return value;
  }

  /// Skill-directory entries beyond `SKILL.md` and `agents/openai.yaml`
  /// that a Prompt form cannot carry. The walk includes nested entries so an
  /// unsupported `agents/*` file cannot disappear silently.
  Future<List<String>> _extraSkillEntries(String path) async {
    final extras = <String>[];
    Future<void> visit(String directory, String relative) async {
      await for (final entity
          in fs.directory(directory).list(followLinks: false)) {
        final name = fs.path.basename(entity.path);
        final child = relative.isEmpty ? name : fs.path.join(relative, name);
        if (child == 'SKILL.md' || child == 'agents/openai.yaml') continue;
        final type = fs.typeSync(entity.path, followLinks: false);
        if (type == fslib.FileSystemEntityType.directory) {
          await visit(entity.path, child);
        } else {
          extras.add(child);
        }
      }
    }

    try {
      final dir = fs.directory(path);
      if (dir.existsSync()) await visit(dir.path, '');
    } on Exception {
      // An unreadable tree is an explicit conversion refusal, not an empty
      // extra-entry set.
      extras.add('__unreadable_skill_tree__');
    }
    extras.sort();
    return extras;
  }

  /// Commits a reviewed plan atomically.
  ///
  /// Re-derives the plan first: any drift between the reviewed plan and
  /// the live filesystem refuses the commit. Staged destinations are
  /// verified before any source is touched; a failure rolls back every
  /// published destination and restores every retired source, then
  /// persists a `recovery-required` transaction as reviewed evidence.
  Future<TransferTransaction> commit(
    TransferPlan plan, {
    Map<String, String> harnessVersions = const <String, String>{},
  }) async {
    if (!plan.ready) {
      throw MambaException(
        'The transfer plan has ${plan.blocks.length} blocking refusal(s); '
        'resolve them before committing.',
        exitCode: 4,
      );
    }
    final rebuilt = await this.plan(
      plan.requests,
      harnessVersions: harnessVersions,
    );
    if (rebuilt.planId != plan.planId) {
      throw MambaException(
        'The transfer plan no longer matches the live filesystem; '
        'review a fresh plan before committing.',
        exitCode: 4,
      );
    }
    return _executeCoordinated(rebuilt, harnessVersions);
  }

  /// Commits directly from reviewed move requests.
  ///
  /// This is the primary commit seam: it plans, preflights, and executes
  /// in one call while persisting the transaction evidence.
  Future<TransferCommitResult> commitRequests(
    List<TransferMoveRequest> requests, {
    Map<String, String> harnessVersions = const <String, String>{},
  }) async {
    final built = await plan(requests, harnessVersions: harnessVersions);
    if (!built.ready) {
      return TransferCommitResult(plan: built, transaction: null);
    }
    final transaction = await _executeCoordinated(built, harnessVersions);
    return TransferCommitResult(plan: built, transaction: transaction);
  }

  /// Lists transfer evidence without mutating the filesystem.
  List<TransferTransaction> listTransactions() {
    final directory = fs.directory(
      fs.path.join(_contexts[LifecycleScope.project]!.stateRoot(), 'transfers'),
    );
    if (!directory.existsSync()) return const <TransferTransaction>[];
    final transactions = <TransferTransaction>[];
    for (final entry in directory.listSync(followLinks: false)) {
      if (fs.path.extension(entry.path) != '.json' ||
          fs.typeSync(entry.path, followLinks: false) !=
              fslib.FileSystemEntityType.file) {
        continue;
      }
      try {
        transactions.add(
          TransferTransaction.fromJson(
            jsonDecode(fs.file(entry.path).readAsStringSync()),
          ),
        );
      } catch (error) {
        throw MambaException(
          'Transfer evidence is corrupt: ${entry.path}: $error',
          exitCode: 6,
        );
      }
    }
    transactions.sort(
      (left, right) => left.createdAt.compareTo(right.createdAt),
    );
    return List<TransferTransaction>.unmodifiable(transactions);
  }

  TransferTransaction transactionById(String transactionId) {
    if (!RegExp(r'^trx_[a-f0-9]{24}$').hasMatch(transactionId)) {
      throw MambaException('Invalid transfer transaction ID.', exitCode: 4);
    }
    for (final transaction in listTransactions()) {
      if (transaction.transactionId == transactionId) return transaction;
    }
    throw MambaException(
      'Transfer transaction $transactionId was not found.',
      exitCode: 4,
    );
  }

  /// Completes or rolls back a persisted unmanaged transfer conservatively.
  ///
  /// Every destructive action is bound to the staged fingerprints captured in
  /// the transaction. Changed, missing, or substituted paths are refused.
  Future<TransferTransaction> recover(
    String transactionId, {
    required TransferRecoveryAction action,
  }) async {
    final context = _contexts[LifecycleScope.project]!;
    return state.runCoordinated(
      context: context,
      location: context.stateRoot(),
      body: () async {
        final transaction = transactionById(transactionId);
        _validateRecoveryEvidence(transaction);
        if (transaction.phase == 'committed' ||
            transaction.phase == 'rolled-back' ||
            (transaction.phase == 'committed-cleanup-pending' &&
                action == TransferRecoveryAction.rollback)) {
          throw MambaException(
            'Transfer transaction $transactionId cannot perform that recovery action.',
            exitCode: 4,
          );
        }
        return switch (action) {
          TransferRecoveryAction.rollback => _rollbackTransaction(transaction),
          TransferRecoveryAction.complete => _completeTransaction(transaction),
        };
      },
    );
  }

  void _validateRecoveryEvidence(TransferTransaction transaction) {
    final staging = fs.path.normalize(transaction.stagingRoot);
    final stateRoots = <String>[
      _contexts[LifecycleScope.project]!.stateRoot(),
      _contexts[LifecycleScope.user]!.stateRoot(),
    ].map(fs.path.normalize);
    if (!stateRoots.any((root) => fs.path.isWithin(root, staging))) {
      throw MambaException(
        'Transfer staging evidence is outside the lifecycle state roots.',
        exitCode: 6,
      );
    }
    final allowedTargets = <String>{};
    for (final destination in transaction.destinations) {
      final namespace = TransferNamespace.parse(
        destination['namespace'] as String? ?? '',
      );
      final target = destination['targetPath'] as String?;
      if (namespace == null || target == null) {
        throw MambaException(
          'Transfer destination evidence is invalid.',
          exitCode: 6,
        );
      }
      final name =
          namespace.kind == TransferResourceKind.prompt &&
              TransferProfileCatalog.profileFor(namespace.harness).promptForm ==
                  TransferPromptForm.template
          ? fs.path.basenameWithoutExtension(target)
          : fs.path.basename(target);
      if (_targetPath(namespace, name) != target) {
        throw MambaException(
          'Transfer destination evidence does not match its namespace.',
          exitCode: 6,
        );
      }
      allowedTargets.add(fs.path.normalize(target));
    }
    for (final target in transaction.publishedPaths) {
      if (!allowedTargets.contains(fs.path.normalize(target)) ||
          !transaction.stagedDestinations.containsKey(target)) {
        throw MambaException(
          'Transfer publication evidence is inconsistent.',
          exitCode: 6,
        );
      }
    }
    for (final group in transaction.groups) {
      final path = group['path'];
      if (path is! String || !fs.path.isAbsolute(path)) {
        throw MambaException(
          'Transfer source evidence is invalid.',
          exitCode: 6,
        );
      }
    }
  }

  Future<TransferTransaction> _rollbackTransaction(
    TransferTransaction transaction,
  ) async {
    // Validate every occupant and every restoration payload before the first
    // destructive action. A later changed target must never leave an earlier
    // target already removed.
    for (final target in transaction.publishedPaths) {
      final expected = transaction.stagedDestinations[target];
      if (expected == null ||
          fs.typeSync(target, followLinks: false) ==
              fslib.FileSystemEntityType.notFound ||
          !_matchesAt(target, expected)) {
        throw MambaException(
          'Published transfer target cannot be safely rolled back: $target',
          exitCode: 6,
        );
      }
    }
    for (final group in transaction.groups) {
      final path = group['path'] as String?;
      final observation = TransferSourceObservation.fromJson(
        group['observation'],
      );
      if (path == null || !transaction.retiredPaths.contains(path)) continue;
      final currentType = fs.typeSync(path, followLinks: false);
      if (currentType != fslib.FileSystemEntityType.notFound) {
        if (!_matchesAt(path, observation)) {
          throw MambaException(
            'Retired source changed during rollback; refusing: $path',
            exitCode: 6,
          );
        }
        continue;
      }
      final staged = _stagedSourcePath(transaction.stagingRoot, path);
      if (fs.typeSync(staged, followLinks: false) ==
              fslib.FileSystemEntityType.notFound ||
          !_matchesAt(staged, observation)) {
        throw MambaException(
          'Retired source payload cannot be verified; recovery is required: '
          '$path',
          exitCode: 6,
        );
      }
    }
    for (final target in transaction.publishedPaths.reversed) {
      _deleteEntity(target);
    }
    for (final group in transaction.groups) {
      final path = group['path'] as String?;
      final observation = TransferSourceObservation.fromJson(
        group['observation'],
      );
      if (path == null || !transaction.retiredPaths.contains(path)) continue;
      if (fs.typeSync(path, followLinks: false) !=
          fslib.FileSystemEntityType.notFound) {
        continue;
      }
      final staged = _stagedSourcePath(transaction.stagingRoot, path);
      if (observation.isLink) {
        _createLink(path, observation.linkTarget!);
      } else {
        _publishStaged(staged, path);
      }
      if (!_matchesAt(path, observation)) {
        throw MambaException(
          'Restored source failed fingerprint verification: $path',
          exitCode: 6,
        );
      }
    }
    final completed = _withPhase(transaction, 'rolled-back');
    _writeTransaction(completed);
    _removeStagingIfSafe(transaction.stagingRoot);
    return completed;
  }

  Future<TransferTransaction> _completeTransaction(
    TransferTransaction transaction,
  ) async {
    if (!const <String>{
      'published',
      'retired',
      'recording',
      'committed-cleanup-pending',
      'recovery-required',
    }.contains(transaction.phase)) {
      throw MambaException(
        'Transfer transaction ${transaction.transactionId} has not reached a '
        'provable completion phase.',
        exitCode: 4,
      );
    }
    if (transaction.phase == 'recovery-required' &&
        (transaction.publishedPaths.length != transaction.destinations.length ||
            transaction.retiredPaths.length != transaction.groups.length)) {
      throw MambaException(
        'Transfer transaction ${transaction.transactionId} lacks complete '
        'publication evidence for forward completion.',
        exitCode: 4,
      );
    }
    for (final target in transaction.publishedPaths) {
      final expected = transaction.stagedDestinations[target];
      if (expected == null || !_matchesAt(target, expected)) {
        throw MambaException(
          'Published transfer target cannot be verified: $target',
          exitCode: 6,
        );
      }
    }
    for (final group in transaction.groups) {
      final path = group['path'] as String?;
      if (path == null || !transaction.retiredPaths.contains(path)) continue;
      if (fs.typeSync(path, followLinks: false) !=
          fslib.FileSystemEntityType.notFound) {
        throw MambaException(
          'Retired transfer source is still present: $path',
          exitCode: 6,
        );
      }
    }
    final completed = _withPhase(transaction, 'committed');
    _writeTransaction(completed);
    _removeStagingIfSafe(transaction.stagingRoot);
    return completed;
  }

  TransferTransaction _withPhase(
    TransferTransaction transaction,
    String phase,
  ) => TransferTransaction(
    transactionId: transaction.transactionId,
    planId: transaction.planId,
    phase: phase,
    groups: transaction.groups,
    destinations: transaction.destinations,
    createdAt: transaction.createdAt,
    stagingRoot: transaction.stagingRoot,
    publishedPaths: transaction.publishedPaths,
    retiredPaths: transaction.retiredPaths,
    stagedDestinations: transaction.stagedDestinations,
    error: transaction.error,
  );

  String _stagedSourcePath(String stagingRoot, String sourcePath) =>
      fs.path.join(stagingRoot, 'src-${_stagingKey(sourcePath)}');

  void _removeStagingIfSafe(String stagingRoot) {
    if (fs.typeSync(stagingRoot, followLinks: false) !=
        fslib.FileSystemEntityType.notFound) {
      fs.directory(stagingRoot).deleteSync(recursive: true);
    }
  }

  Future<TransferTransaction> _executeCoordinated(
    TransferPlan plan,
    Map<String, String> harnessVersions,
  ) {
    final context = _contexts[LifecycleScope.project]!;
    return state.runCoordinated(
      context: context,
      location: context.stateRoot(),
      body: () => _execute(plan, harnessVersions),
    );
  }

  Future<TransferTransaction> _execute(
    TransferPlan plan,
    Map<String, String> harnessVersions,
  ) async {
    final transactionId =
        'trx_${sha256.convert(utf8.encode('${plan.planId}:${DateTime.now().microsecondsSinceEpoch}')).toString().substring(0, 24)}';
    final stagingRoot = _stagingRoot(plan);
    fs.directory(stagingRoot).createSync(recursive: true);

    final createdAt = DateTime.now().toUtc().toIso8601String();
    final published = <String>[];
    final retired = <String>[];
    final expectedDestinations = <String, TransferSourceObservation>{};
    var phase = 'preparing';

    Future<void> persist(String next, {String? error}) async {
      phase = next;
      _writeTransaction(
        TransferTransaction(
          transactionId: transactionId,
          planId: plan.planId,
          phase: phase,
          groups: [for (final g in plan.groups) g.toJson()],
          destinations: [for (final d in plan.destinations) d.toJson()],
          createdAt: createdAt,
          stagingRoot: stagingRoot,
          publishedPaths: List<String>.unmodifiable(published),
          retiredPaths: List<String>.unmodifiable(retired),
          stagedDestinations:
              Map<String, TransferSourceObservation>.unmodifiable(
                expectedDestinations,
              ),
          error: error,
        ),
      );
    }

    try {
      await persist('preparing');
      // Stage every source group and destination.
      for (final group in plan.groups) {
        if (!fingerprint.unchanged(group.observation)) {
          throw MambaException(
            'The transfer source changed after review: ${group.path}',
            exitCode: 4,
          );
        }
        final stagedSource = _stagedSourcePath(stagingRoot, group.path);
        _stageSource(group, stagedSource);
        final stagedObservation = fingerprint.observe(stagedSource);
        if (!_observationsEquivalent(stagedObservation, group.observation)) {
          throw MambaException(
            'Staged source verification failed: ${group.path}',
            exitCode: 6,
          );
        }
      }
      await persist('sources-staged');
      for (final destination in plan.destinations) {
        final index = plan.destinations.indexOf(destination);
        final stagedDest = fs.path.join(stagingRoot, 'dst-$index');
        await _stageDestination(destination, stagedDest, plan);
        expectedDestinations[destination.targetPath] = fingerprint.observe(
          stagedDest,
        );
        await persist('staged');
      }

      // Publish every destination, then verify.
      await persist('publishing');
      for (final destination in plan.destinations) {
        final index = plan.destinations.indexOf(destination);
        final stagedDest = fs.path.join(stagingRoot, 'dst-$index');
        if (destination.inPlaceSourcePath != null) {
          // In-place conversion: the staged destination replaces its own
          // protected source, which is restored from staging on rollback.
          _deleteEntity(destination.inPlaceSourcePath!);
          retired.add(destination.inPlaceSourcePath!);
        } else if (fs.typeSync(destination.targetPath, followLinks: false) !=
            fslib.FileSystemEntityType.notFound) {
          throw MambaException(
            'The destination appeared after review; refusing replacement: '
            '${destination.targetPath}',
            exitCode: 4,
          );
        }
        _publishStaged(stagedDest, destination.targetPath);
        published.add(destination.targetPath);
        final expected = expectedDestinations[destination.targetPath]!;
        final actual = fingerprint.observe(destination.targetPath);
        if (!_observationsEquivalent(actual, expected)) {
          throw MambaException(
            'The published destination changed during verification: '
            '${destination.targetPath}',
            exitCode: 6,
          );
        }
        await persist('publishing');
      }
      await persist('published');

      // Retire sources whose every view moved.
      await persist('retiring');
      final destinationPaths = <String>{
        for (final destination in plan.destinations) destination.targetPath,
      };
      for (final group in plan.groups) {
        if (!group.retireSource || destinationPaths.contains(group.path)) {
          continue;
        }
        _deleteEntity(group.path);
        retired.add(group.path);
        await persist('retiring');
      }
      await persist('retired');

      await persist('committed');

      // Cleanup staging only after terminal evidence is durable.
      try {
        _removeStagingIfSafe(stagingRoot);
      } on Exception {
        await persist('committed-cleanup-pending');
      }
      return TransferTransaction(
        transactionId: transactionId,
        planId: plan.planId,
        phase: phase,
        groups: [for (final g in plan.groups) g.toJson()],
        destinations: [for (final d in plan.destinations) d.toJson()],
        createdAt: createdAt,
        stagingRoot: stagingRoot,
        publishedPaths: List<String>.unmodifiable(published),
        retiredPaths: List<String>.unmodifiable(retired),
        stagedDestinations: Map<String, TransferSourceObservation>.unmodifiable(
          expectedDestinations,
        ),
      );
    } on Exception catch (error) {
      // Roll back only content that still matches the durable staged
      // observation. A changed occupant is retained for recovery rather than
      // deleted by compensation.
      var rollbackSafe = true;
      for (final target in published.reversed) {
        final expected = expectedDestinations[target];
        if (expected == null || !_matchesAt(target, expected)) {
          rollbackSafe = false;
          continue;
        }
        try {
          _deleteEntity(target);
        } on Exception {
          rollbackSafe = false;
        }
      }
      for (final group in plan.groups) {
        if (!retired.contains(group.path)) continue;
        final stagedSource = _stagedSourcePath(stagingRoot, group.path);
        try {
          final current = fs.typeSync(group.path, followLinks: false);
          if (current == fslib.FileSystemEntityType.notFound) {
            _restoreSource(group, stagedSource);
            if (!_matchesAt(group.path, group.observation)) {
              rollbackSafe = false;
            }
          } else if (!_matchesAt(group.path, group.observation)) {
            rollbackSafe = false;
          }
        } on Exception {
          rollbackSafe = false;
        }
      }
      if (rollbackSafe) {
        await persist('rolled-back', error: error.toString());
        try {
          _removeStagingIfSafe(stagingRoot);
        } on Exception {
          // Terminal rollback evidence remains authoritative; residue is
          // inspectable and is never deleted speculatively.
        }
        throw MambaException(
          'The transfer failed and the reviewed filesystem state was restored; '
          'evidence was persisted ($transactionId): $error',
          exitCode: 5,
        );
      }
      await persist('recovery-required', error: error.toString());
      throw MambaException(
        'The transfer failed and recovery is required; evidence was persisted '
        '($transactionId): $error',
        exitCode: 6,
      );
    }
  }

  /// Copies or links [group]'s source into the staging area.
  void _stageSource(TransferSourceGroupPlan group, String stagedSource) {
    final observation = group.observation;
    if (observation.isLink) {
      final resolved = _resolvedLinkTarget(group.path, observation.linkTarget!);
      final rebased = fs.path.relative(
        resolved,
        from: fs.path.dirname(stagedSource),
      );
      _createLink(stagedSource, rebased);
      return;
    }
    final type = fs.typeSync(group.path, followLinks: false);
    if (type == fslib.FileSystemEntityType.directory) {
      _copyTree(group.path, stagedSource);
    } else {
      fs.file(group.path).copySync(stagedSource);
    }
  }

  /// Stages one destination: copies the shared source content, applies the
  /// strict conversion renderings, and recreates link exposures.
  Future<void> _stageDestination(
    TransferDestinationPlan destination,
    String stagedDest,
    TransferPlan plan,
  ) async {
    final view = _viewFor(destination.occurrenceIds.first, plan);
    final group = plan.groups.firstWhere(
      (group) => group.occurrences.any(
        (occurrence) => occurrence.occurrenceId == view.occurrenceId,
      ),
    );
    final stagedSource = fs.path.join(
      _stagingRoot(plan),
      'src-${_stagingKey(group.path)}',
    );
    final observation = group.observation;
    final conversion = destination.conversions.isEmpty
        ? null
        : destination.conversions.first;
    final targetIsFile =
        destination.namespace.kind == TransferResourceKind.prompt &&
        TransferProfileCatalog.profileFor(destination.namespace.harness)
                .promptForm ==
            TransferPromptForm.template;

    if (observation.isLink) {
      // Link rehoming: the staged destination is a link to the same
      // target; the source link is retired only when every view moved.
      _createLink(
        stagedDest,
        _resolvedLinkTarget(group.path, observation.linkTarget!),
      );
      return;
    }

    final sourceIsDir =
        fs.typeSync(group.path, followLinks: false) ==
        fslib.FileSystemEntityType.directory;

    if (targetIsFile) {
      // Directory or file source collapsing to one rendered template.
      final rendered = conversion?.renderedFiles.values.firstOrNull;
      if (rendered != null) {
        fs.file(stagedDest).writeAsStringSync(rendered);
      } else if (!sourceIsDir) {
        fs.file(stagedSource).copySync(stagedDest);
      } else {
        throw MambaException(
          'A directory source cannot publish to a file destination: '
          '${group.path}',
          exitCode: 4,
        );
      }
      return;
    }

    if (sourceIsDir) {
      _copyTree(stagedSource, stagedDest);
      if (conversion != null) {
        for (final entry in conversion.removedEntries) {
          final target = fs.path.join(stagedDest, entry);
          if (fs.typeSync(target) != fslib.FileSystemEntityType.notFound) {
            _deleteEntity(target);
          }
        }
        for (final entry in conversion.renderedFiles.entries) {
          final target = fs.path.join(stagedDest, entry.key);
          fs.directory(fs.path.dirname(target)).createSync(recursive: true);
          fs.file(target).writeAsStringSync(entry.value);
        }
      }
      return;
    }

    // File source growing into a directory destination (for example a Pi
    // template becoming a Skill-backed Prompt).
    fs.directory(stagedDest).createSync(recursive: true);
    if (conversion != null) {
      for (final entry in conversion.renderedFiles.entries) {
        final target = fs.path.join(stagedDest, entry.key);
        fs.directory(fs.path.dirname(target)).createSync(recursive: true);
        fs.file(target).writeAsStringSync(entry.value);
      }
    } else {
      throw MambaException(
        'A file source requires a conversion render for a directory '
        'destination: ${group.path}',
        exitCode: 4,
      );
    }
  }

  TransferOccurrenceView _viewFor(String occurrenceId, TransferPlan plan) {
    for (final group in plan.groups) {
      for (final view in group.occurrences) {
        if (view.occurrenceId == occurrenceId) return view;
      }
    }
    throw MambaException('Planned occurrence is missing: $occurrenceId');
  }

  String _resolvedLinkTarget(String sourcePath, String target) {
    if (fs.path.isAbsolute(target)) return target;
    return fs.path.normalize(fs.path.join(fs.path.dirname(sourcePath), target));
  }

  /// Moves a staged entry into its final native location.
  void _publishStaged(String staged, String target) {
    fs.directory(fs.path.dirname(target)).createSync(recursive: true);
    final stagedType = fs.typeSync(staged, followLinks: false);
    if (stagedType == fslib.FileSystemEntityType.directory) {
      fs.directory(staged).renameSync(target);
    } else if (stagedType == fslib.FileSystemEntityType.link) {
      fs.link(staged).renameSync(target);
    } else {
      fs.file(staged).renameSync(target);
    }
    if (fs.typeSync(target, followLinks: false) ==
        fslib.FileSystemEntityType.notFound) {
      throw MambaException('The published destination is missing: $target');
    }
  }

  /// Recursively copies a directory tree (the file package has no
  /// synchronous directory copy).
  void _copyTree(String source, String target) {
    fs.directory(target).createSync(recursive: true);
    for (final entity in fs.directory(source).listSync(followLinks: false)) {
      final destination = fs.path.join(target, fs.path.basename(entity.path));
      final type = fs.typeSync(entity.path, followLinks: false);
      if (type == fslib.FileSystemEntityType.directory) {
        _copyTree(entity.path, destination);
      } else if (type == fslib.FileSystemEntityType.link) {
        final link = fs.link(entity.path);
        fs.link(destination).createSync(link.targetSync());
      } else {
        fs.file(entity.path).copySync(destination);
      }
    }
  }

  /// Creates a directory link through the native link service on the local
  /// filesystem, or the portable link API on test filesystems.
  void _createLink(String path, String target) {
    if (fs is local.LocalFileSystem) {
      const NativeLinkService().createDirectoryLink(path, target);
    } else {
      fs.link(path).createSync(target);
    }
  }

  void _restoreSource(TransferSourceGroupPlan group, String stagedSource) {
    if (group.observation.isLink) {
      _createLink(group.path, group.observation.linkTarget!);
    } else {
      _publishStaged(stagedSource, group.path);
    }
  }

  bool _matchesAt(String path, TransferSourceObservation expected) {
    try {
      return _observationsEquivalent(fingerprint.observe(path), expected);
    } on MambaException {
      return false;
    }
  }

  bool _observationsEquivalent(
    TransferSourceObservation actual,
    TransferSourceObservation expected,
  ) {
    if (actual.entityType != expected.entityType ||
        actual.linkKind != expected.linkKind) {
      return false;
    }
    if (actual.isLink) {
      if (actual.linkTarget == null || expected.linkTarget == null) {
        return false;
      }
      return _resolvedLinkTarget(actual.path, actual.linkTarget!) ==
          _resolvedLinkTarget(expected.path, expected.linkTarget!);
    }
    return actual.fingerprint == expected.fingerprint;
  }

  void _deleteEntity(String path) {
    final type = fs.typeSync(path, followLinks: false);
    switch (type) {
      case fslib.FileSystemEntityType.directory:
        fs.directory(path).deleteSync(recursive: true);
      case fslib.FileSystemEntityType.file:
        fs.file(path).deleteSync();
      case fslib.FileSystemEntityType.link:
        fs.link(path).deleteSync();
      default:
        if (type != fslib.FileSystemEntityType.notFound) {
          throw MambaException(
            'Cannot retire unsupported entity: $path',
            exitCode: 4,
          );
        }
    }
  }

  String _stagingKey(String path) =>
      sha256.convert(utf8.encode(path)).toString().substring(0, 16);

  String _stagingRoot(TransferPlan plan) {
    final scope = plan.destinations.isNotEmpty
        ? plan.destinations.first.namespace.scope
        : LifecycleScope.project;
    return fs.path.join(
      _contexts[scope]!.stateRoot(),
      'transfer-staging-${plan.planId.substring(0, 12)}',
    );
  }

  void _writeTransaction(TransferTransaction transaction) {
    final directory = fs.directory(
      fs.path.join(_contexts[LifecycleScope.project]!.stateRoot(), 'transfers'),
    );
    directory.createSync(recursive: true);
    fs
        .file(fs.path.join(directory.path, '${transaction.transactionId}.json'))
        .writeAsStringSync(jsonEncode(transaction.toJson()));
  }
}

/// The result of a commit request: the reviewed plan and, when ready, the
/// persisted transaction.
final class TransferCommitResult {
  const TransferCommitResult({required this.plan, this.transaction});

  final TransferPlan plan;
  final TransferTransaction? transaction;

  bool get committed => transaction != null;
}

final class _SourceDocument {
  const _SourceDocument({required this.fields, required this.body});

  final Map<String, Object?> fields;
  final String body;
}

final class _DestinationBuilder {
  _DestinationBuilder({required this.namespace, required this.targetPath});

  final TransferNamespace namespace;
  final String targetPath;
  final List<TransferNamespace> coalescedNamespaces = <TransferNamespace>[];
  final List<TransferOccurrenceView> views = <TransferOccurrenceView>[];
}
