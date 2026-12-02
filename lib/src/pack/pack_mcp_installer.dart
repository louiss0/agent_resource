import 'package:file/file.dart' as fslib;
import 'package:mamba/mamba.dart';

import '../mcp/mcp_native.dart'
    show
        McpNativeLocation,
        McpNativeReader,
        McpNativeResolver,
        mcpCanonicalDigest,
        readMcpNativeText;
import '../mcp/mcp_native_editor.dart'
    show McpEntryMutation, McpInsertEntry, McpNativeEditor, McpPatchEntry;
import '../mcp/mcp_ownership_ledger.dart'
    show McpOwnershipLedger, McpRegistrationRecord;
import '../mcp/mcp_types.dart'
    show McpHarness, McpRegistrationIdentity, McpScope;
import '../services/lifecycle_state_service.dart'
    show LifecycleContext, LifecycleScope;
import '../services/mcp_validation_service.dart';
import '../validation/validation_diagnostics.dart';
import 'pack_mcp_declaration.dart'
    show
        PackMcpDeclaration,
        mcpPackCollisionReviewRequired,
        mcpPackTargetUnsupported;
import 'pack_models.dart' show PackChangedPath, PackProcessStatus;

/// One resolved native target of an admitted MCP pack declaration.
final class McpPackTarget {
  const McpPackTarget(
    this.location,
    this.sourceText,
    this.currentFields,
    this.record,
    this.proposedFields,
    this.sourceDigest,
  );

  final McpNativeLocation location;
  final String sourceText;
  final Map<String, Object?>? currentFields;
  final McpRegistrationRecord? record;
  final Map<String, Object?> proposedFields;
  final String sourceDigest;
}

/// One declaration and every native target it will write after review.
final class McpPackDeclarationPlan {
  const McpPackDeclarationPlan(this.name, this.fields, this.targets);

  final String name;
  final Map<String, Object?> fields;
  final List<McpPackTarget> targets;
}

/// Everything needed to review and apply one MCP pack installation. The plan
/// identity is derived from current native bytes, the declarations and the
/// collision decisions; any change to those invalidates a reviewed plan.
final class McpPackPrepared {
  const McpPackPrepared(this.declarations, this.planIdentity, this.stateRoot);

  final List<McpPackDeclarationPlan> declarations;
  final String planIdentity;
  final String stateRoot;
}

enum McpPackCollisionOrigin { native, ledger }

final class McpPackCollision {
  const McpPackCollision(this.name, this.harness, this.origin);

  final String name;
  final McpHarness harness;
  final McpPackCollisionOrigin origin;
}

/// Entry-only native publication for an admitted MCP pack selection.
///
/// The shared pack admission gate owns credential and bounded-discovery
/// decisions. This installer owns the second, destination-side collision
/// check, per-target static validation, the reviewed plan identity, and the
/// final guard before writing only the selected named entries.
final class McpPackInstaller {
  const McpPackInstaller({
    required fslib.FileSystem fileSystem,
    required this._validation,
  }) : _fs = fileSystem;

  static const McpNativeResolver _resolver = McpNativeResolver();
  static const McpNativeEditor _editor = McpNativeEditor();

  final fslib.FileSystem _fs;
  final McpValidationService _validation;

  McpPackPrepared prepare({
    required List<PackMcpDeclaration> declarations,
    required List<McpHarness> harnesses,
    required LifecycleContext context,
    required Set<String> approvedNames,
  }) {
    final scope = _mcpScope(context.scope);
    final locations = <McpNativeLocation>[];
    for (final harness in harnesses) {
      if (harness == McpHarness.claude && scope != McpScope.project) {
        throw MambaException(
          'Claude user/local MCP registrations live in the shared home file '
          'and are inspect-only; a pack cannot write them.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      if (!McpNativeResolver.supports(harness, scope)) {
        throw MambaException(
          'The ${harness.wireName} harness has no ${scope.wireName} MCP scope; '
          'the pack MCP selection is refused before any write.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      final resolved = _resolver.resolve(
        context,
        harness: harness,
        scope: scope,
      );
      if (resolved.length != 1) {
        throw MambaException(
          'Could not resolve exactly one native MCP location for '
          '${harness.wireName}; nothing was written.',
          exitCode: PackProcessStatus.invalidInput.code,
        );
      }
      locations.add(resolved.single);
    }

    final ledger = _ledger(context);
    final records = ledger.read();
    final reader = McpNativeReader(_fs);
    final collisions = <McpPackCollision>[];
    final plans = <McpPackDeclarationPlan>[];

    for (final declaration in declarations) {
      final targets = <McpPackTarget>[];
      for (final location in locations) {
        final sourceText = readMcpNativeText(_fs, location.path) ?? '';
        final currentFields = reader.read(location)[declaration.name];
        final identity = McpRegistrationIdentity(
          harness: location.harness,
          scope: location.scope,
          location: location.path,
          name: declaration.name,
        );
        final record = records[identity.storageKey];
        if (currentFields != null) {
          collisions.add(
            McpPackCollision(
              declaration.name,
              location.harness,
              McpPackCollisionOrigin.native,
            ),
          );
        }
        if (record != null) {
          collisions.add(
            McpPackCollision(
              declaration.name,
              location.harness,
              McpPackCollisionOrigin.ledger,
            ),
          );
        }
        final proposed = currentFields == null
            ? declaration.fields
            : <String, Object?>{...currentFields, ...declaration.fields};
        _requireValid(location, declaration.name, proposed);
        final sourceDigest = mcpCanonicalDigest(<String, Object?>{
          'sourceText': sourceText,
          'location': location.path,
        });
        targets.add(
          McpPackTarget(
            location,
            sourceText,
            currentFields,
            record,
            proposed,
            sourceDigest,
          ),
        );
      }
      plans.add(
        McpPackDeclarationPlan(
          declaration.name,
          declaration.fields,
          List<McpPackTarget>.unmodifiable(targets),
        ),
      );
    }

    final unreviewed =
        collisions
            .where((collision) => !approvedNames.contains(collision.name))
            .toList()
          ..sort(
            (a, b) => a.name.compareTo(b.name) == 0
                ? a.harness.wireName.compareTo(b.harness.wireName)
                : a.name.compareTo(b.name),
          );
    if (unreviewed.isNotEmpty) {
      throw MambaException(
        _collisionAccount(unreviewed),
        exitCode: PackProcessStatus.invalidInput.code,
      );
    }

    final planIdentity = mcpCanonicalDigest(<String, Object?>{
      'operation': 'install',
      'scope': scope.wireName,
      'targets': <String>[for (final h in harnesses) h.wireName],
      'declarations': <Object?>[
        for (final declaration in declarations)
          <String, Object?>{
            'name': declaration.name,
            'fields': declaration.fields,
          },
      ],
      'native': <Object?>[
        for (final entry in plans)
          for (final target in entry.targets)
            <String, Object?>{
              'location': target.location.path,
              'sourceText': target.sourceText,
              'baseline': target.record?.baselineDigest,
            },
      ],
      'decisions': <String, Object?>{
        'approveMcpCollision': (approvedNames.toList()..sort()).toList(),
      },
    });
    return McpPackPrepared(
      List<McpPackDeclarationPlan>.unmodifiable(plans),
      planIdentity,
      context.stateRoot(LifecycleScope.user),
    );
  }

  /// Re-reads every reviewed source and baseline, verifies every declaration,
  /// then composes all edits per native location before writing any of them.
  /// A changed byte or baseline refuses the whole publication.
  List<PackChangedPath> apply(McpPackPrepared prepared) {
    final edits =
        <
          ({
            McpPackTarget target,
            McpPackDeclarationPlan declaration,
            McpEntryMutation mutation,
          })
        >[];
    for (final declaration in prepared.declarations) {
      for (final target in declaration.targets) {
        final nowText = readMcpNativeText(_fs, target.location.path) ?? '';
        if (nowText != target.sourceText) {
          throw MambaException(
            'The native MCP source changed before publication; re-review the '
            'plan. Nothing was written.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        final nowRecords = McpOwnershipLedger(
          fs: _fs,
          stateRoot: prepared.stateRoot,
        ).read();
        final identity = McpRegistrationIdentity(
          harness: target.location.harness,
          scope: target.location.scope,
          location: target.location.path,
          name: declaration.name,
        );
        if (nowRecords[identity.storageKey]?.baselineDigest !=
            target.record?.baselineDigest) {
          throw MambaException(
            'The MCP ownership baseline changed before publication; '
            're-review the plan. Nothing was written.',
            exitCode: PackProcessStatus.invalidInput.code,
          );
        }
        // The same static contract is applied again after approval (story 44).
        _requireValid(target.location, declaration.name, target.proposedFields);
        edits.add((
          target: target,
          declaration: declaration,
          mutation: target.currentFields == null
              ? McpInsertEntry(target.proposedFields)
              : McpPatchEntry(target.currentFields!, target.proposedFields),
        ));
      }
    }

    // Declarations stay in reviewed order. Each mutation sees the text left by
    // the previous declaration at the same native location, and each location
    // is written exactly once.
    final publications =
        <String, ({McpNativeLocation location, String text})>{};
    for (final edit in edits) {
      final path = edit.target.location.path;
      final source = publications[path]?.text ?? edit.target.sourceText;
      publications[path] = (
        location: edit.target.location,
        text: _editor.apply(
          format: edit.target.location.format,
          name: edit.declaration.name,
          text: source,
          mutation: edit.mutation,
        ),
      );
    }

    for (final publication in publications.values) {
      final file = _fs.file(publication.location.path);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(publication.text);
    }
    for (final edit in edits) {
      McpOwnershipLedger(fs: _fs, stateRoot: prepared.stateRoot).upsert(
        McpRegistrationRecord(
          identity: McpRegistrationIdentity(
            harness: edit.target.location.harness,
            scope: edit.target.location.scope,
            location: edit.target.location.path,
            name: edit.declaration.name,
          ),
          baselineDigest: mcpCanonicalDigest(edit.target.proposedFields),
        ),
      );
    }
    return <PackChangedPath>[
      for (final publication in publications.values)
        PackChangedPath(path: publication.location.path, change: 'modified'),
    ];
  }

  void _requireValid(
    McpNativeLocation location,
    String name,
    Map<String, Object?> fields,
  ) {
    final report = _validation.validate(
      harness: location.harness,
      fields: fields,
      scope: location.scope,
    );
    if (report.valid) return;
    final codes =
        ((report.diagnostics.map((d) => d.code).toSet().toList()..sort()).join(
          ', ',
        ));
    throw MambaException(
      '[$mcpPackTargetUnsupported] The MCP declaration '
      '${ValidationDiagnostics.escape(name)} is not supported by the '
      '${location.harness.wireName} target ($codes). The whole MCP selection '
      'is refused before any write.',
      exitCode: PackProcessStatus.invalidInput.code,
    );
  }

  McpOwnershipLedger _ledger(LifecycleContext context) => McpOwnershipLedger(
    fs: _fs,
    stateRoot: context.stateRoot(LifecycleScope.user),
  );

  McpScope _mcpScope(LifecycleScope scope) => switch (scope) {
    LifecycleScope.project => McpScope.project,
    LifecycleScope.user => McpScope.user,
    LifecycleScope.all => throw MambaException(
      'An MCP pack installation requires exactly one scope.',
      exitCode: PackProcessStatus.invalidInput.code,
    ),
  };

  String _collisionAccount(List<McpPackCollision> collisions) {
    final buffer = StringBuffer()
      ..writeln(
        '[$mcpPackCollisionReviewRequired] Pack MCP names collide with '
        'existing registrations; the selection is refused before any '
        'installation effect.',
      )
      ..writeln('redaction: credential-and-value-data-omitted');
    for (final collision in collisions) {
      buffer.writeln(
        '- ${ValidationDiagnostics.escape(collision.name)} '
        '(${collision.harness.wireName}, ${collision.origin.name})',
      );
    }
    buffer.writeln(
      'Explicit reviewed resolution is required for each colliding name; '
      'nothing is silently replaced.',
    );
    return buffer.toString();
  }
}
