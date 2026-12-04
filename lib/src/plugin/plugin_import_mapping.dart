import 'dart:io'
    show FileSystemEntityType, FileSystemException, InternetAddress;

import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fslib;
import 'package:mamba/mamba.dart';

import '../harness/harness_catalog.dart';
import '../mcp/mcp_redaction.dart';
import '../mcp/mcp_types.dart';
import 'plugin_import_model.dart';
import 'plugin_package_source.dart';
import 'plugin_target.dart';

/// The Skill directory names the portable Skill contract preserves
/// automatically: `SKILL.md` plus the conventional content trees.
const Set<String> pluginImportPortableSkillDirectories = <String>{
  'scripts',
  'references',
  'assets',
};

/// One exact local file observation: the admitted source identity, the
/// absolute source path, the byte length and the SHA-256 digest. It never
/// carries file content.
final class PluginImportFileObservation {
  const PluginImportFileObservation({
    required this.sourceId,
    required this.path,
    required this.byteLength,
    required this.sha256,
  });

  /// The admitting source identity.
  final String sourceId;

  /// The absolute source path that was observed.
  final String path;

  /// The exact file length in bytes.
  final int byteLength;

  /// The lowercase hex SHA-256 digest of the exact file bytes.
  final String sha256;

  /// The JSON observation shape.
  Map<String, Object?> toJson() => <String, Object?>{
    'sourceId': sourceId,
    'path': path,
    'byteLength': byteLength,
    'sha256': sha256,
  };
}

/// The mapped result of one selected Skill: the assembled package Skill
/// (null when refused), its import report and the exact source file
/// observations.
final class PluginSkillImportResult {
  const PluginSkillImportResult({
    required this.report,
    this.skill,
    this.fileObservations = const <PluginImportFileObservation>[],
  });

  /// The assembled Skill, or null when the selection was refused.
  final PluginSkill? skill;

  /// The value-free import report of the component.
  final PluginImportComponentReport report;

  /// The exact source file observations.
  final List<PluginImportFileObservation> fileObservations;
}

/// The mapped result of one selected MCP entry.
final class PluginMcpImportResult {
  const PluginMcpImportResult({
    required this.report,
    this.server,
    this.supportingFiles = const <PluginSupportingFile>[],
    this.fileObservations = const <PluginImportFileObservation>[],
  });

  /// The assembled server, or null when the entry was refused.
  final PluginMcpServer? server;

  /// Verified `./`-relative command dependencies the operator approved for
  /// relocation into the package.
  final List<PluginSupportingFile> supportingFiles;

  /// The value-free import report of the component.
  final PluginImportComponentReport report;

  /// The exact source file observations (the document and every relocated
  /// dependency).
  final List<PluginImportFileObservation> fileObservations;
}

/// Maps one explicitly selected Skill inventory entry into package content.
///
/// The portable tree — `SKILL.md` and everything under `scripts/`,
/// `references/` and `assets/` — is preserved automatically. Every other
/// top-level path is an additional path that requires an individual
/// approve/refuse decision at answer time: approving includes the whole
/// subtree, refusing omits it with a recorded decision. Linked or special
/// entries, budget overruns and unsafe paths refuse the Skill.
Future<PluginSkillImportResult> mapPluginSkillImport({
  required PluginSkillInventoryEntry entry,
  required PluginImportSource source,
  required fslib.FileSystem fileSystem,
  required Future<bool> Function(String label) confirm,
}) async {
  if (!entry.eligible) {
    return _refusedSkill(entry, source, entry.ineligibleReason ?? 'ineligible');
  }
  final walked = _walkSkillTree(entry.directory, fileSystem);
  if (walked.error != null) {
    return _refusedSkill(entry, source, walked.error!);
  }
  final files = walked.files;

  // Split the tree into the portable set and the additional top-level
  // entries that each need an individual review.
  final portable = <_SkillFile>[];
  final additional = <String, List<_SkillFile>>{};
  for (final file in files) {
    if (_isPortableSkillPath(file.relativePath)) {
      portable.add(file);
    } else {
      additional
          .putIfAbsent(_topLevelEntry(file.relativePath), () => <_SkillFile>[])
          .add(file);
    }
  }
  final groups = additional.keys.toList()..sort();

  final included = <String, List<int>>{};
  final rows = <PluginImportFieldRecord>[];
  final approvals = <String>[];
  final leftBehind = <String>[];
  for (final file in portable) {
    included[file.relativePath] = file.bytes;
    rows.add(
      PluginImportFieldRecord(
        sourcePath: file.relativePath,
        targetPath: 'skills/${entry.packageName}/${file.relativePath}',
        outcome: PluginImportFieldOutcome.represented,
        decision: 'portable-tree',
        reason: 'portable-skill-tree',
      ),
    );
  }
  for (final group in groups) {
    final approved = await confirm(
      'Include additional path "$group" of skill "${entry.packageName}" '
      '(${source.id}) in the package? The portable tree is already '
      'preserved; this path is not part of it.',
    );
    final members = additional[group]!;
    if (approved) {
      approvals.add(group);
      for (final file in members) {
        included[file.relativePath] = file.bytes;
        rows.add(
          PluginImportFieldRecord(
            sourcePath: file.relativePath,
            targetPath:
                'skills/${entry.packageName}/${file.relativePath}',
            outcome: PluginImportFieldOutcome.represented,
            decision: 'operator:approve:$group',
            reason: 'additional-path-approved',
          ),
        );
      }
    } else {
      leftBehind.add(group);
      for (final file in members) {
        rows.add(
          PluginImportFieldRecord(
            sourcePath: file.relativePath,
            targetPath: null,
            outcome: PluginImportFieldOutcome.omittedAfterReview,
            decision: 'operator:refuse:$group',
            reason: 'additional-path-refused',
          ),
        );
      }
    }
  }
  rows.sort((left, right) => left.sourcePath.compareTo(right.sourcePath));

  final observations = <PluginImportFileObservation>[
    for (final file in files)
      PluginImportFileObservation(
        sourceId: source.id,
        path: file.absolutePath,
        byteLength: file.bytes.length,
        sha256: file.sha256,
      ),
  ];
  return PluginSkillImportResult(
    skill: PluginSkill(name: entry.packageName, files: included),
    fileObservations: observations,
    report: PluginImportComponentReport(
      identity: entry.identity,
      kind: 'skill',
      sourceId: source.id,
      name: entry.packageName,
      outcome: 'imported',
      fields: rows,
      approvals: approvals,
      dependencies: PluginImportDependencyCoverage(
        coverage: 'unknown',
        leftBehind: leftBehind,
      ),
    ),
  );
}

PluginSkillImportResult _refusedSkill(
  PluginSkillInventoryEntry entry,
  PluginImportSource source,
  String reason,
) => PluginSkillImportResult(
  skill: null,
  report: PluginImportComponentReport(
    identity: entry.identity,
    kind: 'skill',
    sourceId: source.id,
    name: entry.packageName,
    outcome: 'refused',
    fields: <PluginImportFieldRecord>[
      PluginImportFieldRecord(
        sourcePath: entry.relativePath,
        outcome: PluginImportFieldOutcome.refused,
        reason: reason,
      ),
    ],
    refusals: <String>[reason],
  ),
);

/// Whether [relativePath] (`/`-separated, skill-relative) belongs to the
/// portable Skill tree: the root `SKILL.md` or a file beneath a top-level
/// `scripts/`, `references/` or `assets/` directory.
bool _isPortableSkillPath(String relativePath) {
  if (relativePath == 'SKILL.md') return true;
  final segments = relativePath.split('/');
  return segments.length > 1 &&
      pluginImportPortableSkillDirectories.contains(segments.first);
}

/// The top-level entry a non-portable path belongs to: the first path
/// segment for a directory tree, or the file itself.
String _topLevelEntry(String relativePath) {
  final segments = relativePath.split('/');
  return segments.length > 1 ? '${segments.first}/' : relativePath;
}

/// One regular file of a Skill tree.
final class _SkillFile {
  const _SkillFile({
    required this.relativePath,
    required this.absolutePath,
    required this.bytes,
    required this.sha256,
  });

  final String relativePath;
  final String absolutePath;
  final List<int> bytes;
  final String sha256;
}

/// The bounded, link-free walk of one Skill directory. Returns the sorted
/// regular files, or [error] when the tree contains a link, a special
/// entry, an oversize file or exceeds a budget.
({List<_SkillFile> files, String? error}) _walkSkillTree(
  String directory,
  fslib.FileSystem fileSystem,
) {
  final files = <_SkillFile>[];
  var bytes = 0;
  var entries = 0;
  var directories = 0;
  String? failure;

  bool fail(String reason) {
    failure = reason;
    return false;
  }

  bool visit(String current, String relative, int depth) {
    if (depth > pluginImportMaxDepth) {
      return fail('exceeds the depth-$pluginImportMaxDepth budget');
    }
    if (++directories > pluginImportMaxDirectories) {
      return fail('exceeds the directory budget');
    }
    final List<fslib.FileSystemEntity> children;
    try {
      children = fileSystem.directory(current).listSync(followLinks: false)
        ..sort((left, right) => left.path.compareTo(right.path));
    } on FileSystemException catch (error) {
      return fail('could not be read completely: ${error.message}');
    }
    for (final child in children) {
      if (++entries > pluginImportMaxEntries) {
        return fail('exceeds the entry budget');
      }
      final name = fileSystem.path.basename(child.path);
      final childRelative = relative == '.' ? name : '$relative/$name';
      final type = fileSystem.typeSync(child.path, followLinks: false);
      switch (type) {
        case FileSystemEntityType.directory:
          if (!visit(child.path, childRelative, depth + 1)) return false;
        case FileSystemEntityType.file:
          final List<int> content;
          try {
            final length = fileSystem.file(child.path).lengthSync();
            if (length > pluginImportMaxFileBytes) {
              return fail('"$childRelative" exceeds the file-size budget');
            }
            bytes += length;
            if (bytes > pluginImportMaxSourceBytes) {
              return fail('exceeds the aggregate byte budget');
            }
            content = fileSystem.file(child.path).readAsBytesSync();
          } on FileSystemException catch (error) {
            return fail('"$childRelative" could not be read: ${error.message}');
          }
          files.add(
            _SkillFile(
              relativePath: childRelative,
              absolutePath: child.path,
              bytes: content,
              sha256: sha256.convert(content).toString(),
            ),
          );
        default:
          // Links and special entries are unsafe import content.
          return fail(
            '"$childRelative" is a link or special entry and cannot be '
            'imported',
          );
      }
    }
    return true;
  }

  if (!visit(directory, '.', 0)) {
    return (files: const <_SkillFile>[], error: failure);
  }
  files.sort((left, right) => left.relativePath.compareTo(right.relativePath));
  return (files: files, error: null);
}

// ---------------------------------------------------------------------------
// MCP import mapping

/// Maps one explicitly selected MCP inventory entry into a package server
/// entry (or a recorded refusal) for [target].
///
/// The mapping applies the E/O/R matrix of `docs/research/portable-mcp-mapping.md`
/// through the source profile's own `importNative` claims: documented
/// equivalents are carried or translated, credential-policy values are never
/// copied, and every lost behavioral, permission, authentication, transport
/// or exposure control refuses the entry — never a question. The only
/// reviewable field class is a non-safety path preference (`cwd`), which the
/// operator may approve omitting or refuse.
Future<PluginMcpImportResult> mapPluginMcpImport({
  required PluginMcpInventoryEntry entry,
  required PluginImportSource source,
  required PluginTarget target,
  required fslib.FileSystem fileSystem,
  required Future<bool> Function(String label) confirm,
}) async {
  final profile = source.profile;
  if (profile == null) {
    throw MambaException(
      'An MCP import source requires a declared profile.',
      exitCode: 2,
    );
  }
  final spec = HarnessCatalog.instance.mcpSpec(profile);
  final transport = spec.transportOf(entry.fields);
  final documentPath = source.path;
  final documentDir = fileSystem.path.dirname(documentPath);
  final documentBytes = _readDocumentBytes(fileSystem, documentPath);

  final builder = _McpImportBuilder(
    entry: entry,
    source: source,
    target: target,
    fileSystem: fileSystem,
    documentDir: documentDir,
    transport: transport,
    documentBytes: documentBytes,
  );

  if (transport == null) {
    builder.refuseField(
      'transport',
      'transport-cannot-be-determined',
      'The entry does not declare exactly one transport.',
    );
  } else {
    final canonical = spec.importNative(
      McpImportRequest(
        fields: entry.fields,
        scope: entry.scope,
        transport: transport,
        omitFields: const <String>{},
      ),
    );
    for (final claim in canonical.claims) {
      builder.mapClaim(claim);
    }
    builder.finishTransportRequirements();
  }

  // Unconditional refusals are never questions: a refused entry is reported
  // without asking anything.
  if (!builder.entryRefused) {
    for (final review in builder.pendingReviews) {
      final approved = await confirm(review.label);
      review.applied = true;
      review.apply(approved);
      if (builder.entryRefused) break;
    }
  }

  return builder.result();
}

/// Reads the admitted document bytes for the value-free digest observation.
/// The file was already admitted and parsed at inventory time; a read
/// failure here is an operational refusal, never a partial import.
List<int> _readDocumentBytes(fslib.FileSystem fileSystem, String path) {
  try {
    return fileSystem.file(path).readAsBytesSync();
  } on FileSystemException catch (error) {
    throw MambaException(
      'Could not observe the MCP configuration "$path": ${error.message}',
      exitCode: 1,
    );
  }
}

/// The per-entry mapping state of one MCP import.
final class _McpImportBuilder {
  _McpImportBuilder({
    required this.entry,
    required this.source,
    required this.target,
    required this.fileSystem,
    required this.documentDir,
    required this.transport,
    required this.documentBytes,
  });

  final PluginMcpInventoryEntry entry;
  final PluginImportSource source;
  final PluginTarget target;
  final fslib.FileSystem fileSystem;
  final String documentDir;
  final McpTransport? transport;

  /// The admitted document bytes, retained for the digest observation.
  final List<int> documentBytes;

  final rows = <PluginImportFieldRecord>[];
  final approvals = <String>[];
  final refusals = <String>[];
  final supportingFiles = <PluginSupportingFile>[];
  final observations = <PluginImportFileObservation>[];
  final external = <String>[];
  final leftBehind = <String>[];
  final pendingReviews = <_PendingReview>[];

  String? command;
  List<String>? args;
  final env = <String, String>{};
  String? url;
  final headers = <String, String>{};
  bool entryRefused = false;
  bool cwdOmitted = false;

  /// A `./`-relative command queues its relocation as a review, so [command]
  /// stays unset until the operator answers. The transport requirement must
  /// not read that pending state as a missing field.
  bool commandReviewPending = false;

  /// The package-side endpoint key of the target's MCP file.
  String get targetEndpointKey =>
      target == PluginTarget.antigravity ? 'serverUrl' : 'url';

  void _row(
    String sourcePath,
    String? targetPath,
    PluginImportFieldOutcome outcome,
    String reason, {
    String? decision,
  }) {
    rows.add(
      PluginImportFieldRecord(
        sourcePath: sourcePath,
        targetPath: targetPath,
        outcome: outcome,
        decision: decision,
        reason: reason,
      ),
    );
  }

  void refuseField(String sourcePath, String reason, String detail) {
    entryRefused = true;
    refusals.add('$sourcePath: $reason');
    _row(
      sourcePath,
      null,
      PluginImportFieldOutcome.refused,
      reason,
      decision: detail,
    );
  }

  void policyOmit(String sourcePath, String policy) {
    _row(
      sourcePath,
      null,
      PluginImportFieldOutcome.policyOmitted,
      'credential-policy',
      decision: 'policy:$policy',
    );
    leftBehind.add(sourcePath);
  }

  /// Maps one canonical claim of the source profile into package content.
  void mapClaim(McpCanonicalClaim claim) {
    final key = claim.sourcePath;
    final value = claim.value;
    switch (claim.kind) {
      case McpCanonicalClaimKind.command:
        _mapCommand(key, value);
      case McpCanonicalClaimKind.endpoint:
        _mapEndpoint(key, value);
      case McpCanonicalClaimKind.type:
        _mapType(key, value);
      case McpCanonicalClaimKind.arguments:
        _mapArguments(key, value);
      case McpCanonicalClaimKind.referenceMap:
        _mapReferenceMap(claim, key, value);
      case McpCanonicalClaimKind.cwd:
        _mapCwd(key, value);
      case McpCanonicalClaimKind.tools:
        refuseField(
          key,
          'tool-controls-have-no-portable-equivalent',
          'behavior:tools',
        );
      case McpCanonicalClaimKind.runtimeControl:
        refuseField(
          key,
          'runtime-control-has-no-portable-equivalent',
          'behavior:runtime-control',
        );
      case McpCanonicalClaimKind.credential:
        refuseField(
          key,
          'credential-field-is-never-imported',
          'credential:policy',
        );
      case McpCanonicalClaimKind.unknown:
        refuseField(
          key,
          'unrecognized-field-has-no-portable-equivalent',
          'unsupported:field',
        );
    }
  }

  /// The transport's required fields are checked after every claim so the
  /// account stays complete even when a required field is absent.
  void finishTransportRequirements() {
    if (entryRefused) return;
    if (transport == McpTransport.stdio &&
        command == null &&
        !commandReviewPending) {
      refuseField(
        'command',
        'missing-required-transport-field',
        'transport:stdio',
      );
    } else if (transport == McpTransport.http && url == null) {
      refuseField(
        'url',
        'missing-required-transport-field',
        'transport:http',
      );
    }
  }

  // -------------------------------------------------------------------------
  // Claim mappings

  void _mapCommand(String key, Object? value) {
    if (value is! String || value.isEmpty) {
      refuseField(key, 'invalid-transport-value', 'transport:command');
      return;
    }
    if (value.contains('\${') || value.startsWith('!')) {
      refuseField(
        key,
        'command-reference-has-no-portable-meaning',
        'reference:command',
      );
      return;
    }
    if (_isBareCommand(value)) {
      command = value;
      external.add(value);
      _row(key, 'command', PluginImportFieldOutcome.represented, 'bare-name');
      return;
    }
    if (!value.startsWith('./')) {
      refuseField(
        key,
        'command-path-has-no-portable-meaning',
        'path:command',
      );
      return;
    }
    _mapCommandPath(key, value.substring(2));
  }

  /// A bare executable name resolves through the client's PATH; anything
  /// path-like needs a verified bundled file.
  static bool _isBareCommand(String value) =>
      !value.contains('/') &&
      !value.contains(r'\') &&
      !value.startsWith('.') &&
      !value.contains('~');

  void _mapCommandPath(String key, String relative) {
    // Normalize the `./`-relative referent: `.` segments collapse and any
    // `..` segment is an escape attempt.
    final segments = <String>[];
    for (final segment in relative.split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') {
        refuseField(
          key,
          'command-path-escapes-the-source',
          'path:escape',
        );
        return;
      }
      segments.add(segment);
    }
    if (segments.isEmpty) {
      refuseField(key, 'command-path-is-empty', 'path:command');
      return;
    }
    final absolute = fileSystem.path.joinAll(<String>[
      documentDir,
      ...segments,
    ]);
    final type = fileSystem.typeSync(absolute, followLinks: false);
    if (type == FileSystemEntityType.link) {
      refuseField(
        key,
        'command-dependency-is-a-link',
        'path:link',
      );
      return;
    }
    if (type != FileSystemEntityType.file) {
      refuseField(
        key,
        'unresolved-required-path-dependency',
        'path:missing',
      );
      return;
    }
    final length = fileSystem.file(absolute).lengthSync();
    if (length > pluginImportMaxFileBytes) {
      refuseField(
        key,
        'command-dependency-exceeds-the-file-size-budget',
        'path:size',
      );
      return;
    }
    final packagePath = 'mcp/${entry.key}/${segments.join('/')}';
    if (!_isSafePackagePath(packagePath)) {
      refuseField(
        key,
        'server-name-cannot-anchor-a-relocated-path',
        'path:name',
      );
      return;
    }
    final bytes = fileSystem.file(absolute).readAsBytesSync();
    observations.add(
      PluginImportFileObservation(
        sourceId: source.id,
        path: absolute,
        byteLength: bytes.length,
        sha256: sha256.convert(bytes).toString(),
      ),
    );
    commandReviewPending = true;
    pendingReviews.add(
      _PendingReview(
        'Relocate "$absolute" into the package as "$packagePath" for '
        'MCP server "${entry.key}" (${source.id})?',
        key,
        (approved) {
          if (!approved) {
            entryRefused = true;
            refusals.add('$key: operator-declined-relocation');
            _row(
              key,
              null,
              PluginImportFieldOutcome.refused,
              'operator-declined-relocation',
            );
            return;
          }
          approvals.add('relocate:$packagePath');
          supportingFiles.add(
            PluginSupportingFile(path: packagePath, bytes: bytes),
          );
          command = './$packagePath';
          _row(
            key,
            'command',
            PluginImportFieldOutcome.translated,
            'bundled-path-relocated',
            decision: 'relocate:$packagePath',
          );
        },
      ),
    );
  }

  void _mapEndpoint(String key, Object? value) {
    if (value is! String || value.isEmpty) {
      refuseField(key, 'invalid-transport-value', 'transport:endpoint');
      return;
    }
    if (McpRedaction.isReference(value)) {
      refuseField(
        key,
        'endpoint-reference-has-no-portable-meaning',
        'reference:endpoint',
      );
      return;
    }
    final uri = Uri.tryParse(value);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        uri.hasQuery) {
      refuseField(
        key,
        'endpoint-carries-query-userinfo-or-fragment-material',
        'credential:endpoint',
      );
      return;
    }
    if (uri.scheme == 'http' && !_isLoopback(uri.host)) {
      refuseField(key, 'endpoint-requires-https', 'transport:endpoint');
      return;
    }
    url = value;
    final targetKey = targetEndpointKey;
    if (key == targetKey) {
      _row(key, targetKey, PluginImportFieldOutcome.represented, 'same-key');
    } else {
      _row(
        key,
        targetKey,
        PluginImportFieldOutcome.translated,
        'endpoint-key',
        decision: 'native:endpoint-key',
      );
    }
  }

  static bool _isLoopback(String host) =>
      host == 'localhost' ||
      (InternetAddress.tryParse(host)?.isLoopback ?? false);

  void _mapType(String key, Object? value) {
    if (value is! String) {
      refuseField(key, 'wrong-shape', 'type:value');
      return;
    }
    final declared = transport;
    if (declared == McpTransport.stdio) {
      if (value == 'stdio') {
        if (target == PluginTarget.antigravity) {
          policyOmit(key, 'target-has-no-type-member');
        } else {
          _row(key, 'type', PluginImportFieldOutcome.represented, 'stdio');
        }
      } else {
        refuseField(
          key,
          'type-conflicts-with-the-declared-transport',
          'transport:type',
        );
      }
      return;
    }
    if (value == 'http' || value == 'streamable-http') {
      switch (target) {
        case PluginTarget.portable:
          _row(
            key,
            'type',
            value == 'streamable-http'
                ? PluginImportFieldOutcome.represented
                : PluginImportFieldOutcome.translated,
            'remote-transport',
            decision: value == 'http' ? 'native:http-type' : null,
          );
        case PluginTarget.claude:
          _row(
            key,
            'type',
            value == 'http'
                ? PluginImportFieldOutcome.represented
                : PluginImportFieldOutcome.translated,
            'remote-transport',
            decision: value == 'streamable-http' ? 'native:http-type' : null,
          );
        case PluginTarget.antigravity:
          policyOmit(key, 'target-has-no-type-member');
      }
      return;
    }
    refuseField(
      key,
      'transport-variant-has-no-portable-equivalent',
      'transport:variant',
    );
  }

  void _mapArguments(String key, Object? value) {
    if (value is! List || value.any((item) => item is! String)) {
      refuseField(key, 'wrong-shape', 'args:shape');
      return;
    }
    final list = value.cast<String>();
    if (list.any((argument) => argument.contains('\${'))) {
      refuseField(
        key,
        'argument-reference-has-no-portable-meaning',
        'reference:args',
      );
      return;
    }
    args = list;
    _row(key, 'args', PluginImportFieldOutcome.represented, 'same-shape');
  }

  void _mapReferenceMap(
    McpCanonicalClaim claim,
    String key,
    Object? value,
  ) {
    // Codex env_vars / env_http_headers forward ambient variable names;
    // forwarding has no portable meaning under the 1.0.0 contract.
    if (claim.detail == 'env_vars' || claim.detail == 'env_http_headers') {
      refuseField(
        key,
        'native-reference-forwarding-has-no-portable-meaning',
        'reference:forwarding',
      );
      return;
    }
    if (value is! Map) {
      refuseField(key, 'wrong-shape', 'map:shape');
      return;
    }
    final targetKey = claim.canonicalPath == 'env' ? 'env' : 'headers';
    final carried = <String, String>{};
    var fieldRefused = false;
    for (final member in value.entries) {
      final name = member.key.toString();
      final raw = member.value;
      final fieldPath = '$key.$name';
      if (raw is String && _isPortablePlaceholder(raw)) {
        carried[name] = raw;
        _row(
          fieldPath,
          '$targetKey.$name',
          PluginImportFieldOutcome.represented,
          'portable-placeholder',
        );
      } else if (raw is String && McpRedaction.isReference(raw)) {
        fieldRefused = true;
        refuseField(
          fieldPath,
          'environment-reference-has-no-portable-meaning',
          'reference:env',
        );
      } else if (raw is String) {
        // Literal env/header values are never copied: they cannot be
        // proven non-secret without disclosing them, and disclosure is
        // exactly what the value-free contract forbids.
        policyOmit(fieldPath, 'literal-value-not-copied');
      } else {
        fieldRefused = true;
        refuseField(fieldPath, 'wrong-shape', 'map:value');
      }
    }
    if (fieldRefused) return;
    if (claim.canonicalPath == 'env') {
      env.addAll(carried);
    } else {
      headers.addAll(carried);
    }
    _row(
      key,
      carried.isEmpty ? null : targetKey,
      carried.isEmpty
          ? PluginImportFieldOutcome.policyOmitted
          : PluginImportFieldOutcome.translated,
      'credential-hygiene',
      decision: 'policy:literal-value-not-copied',
    );
  }

  void _mapCwd(String key, Object? value) {
    if (value is! String) {
      refuseField(key, 'wrong-shape', 'cwd:shape');
      return;
    }
    // The native working directory has no verified portable equivalent;
    // omitting it is a non-safety path preference the operator may approve
    // or refuse — never an unconditional policy decision.
    pendingReviews.add(
      _PendingReview(
        'Import MCP server "${entry.key}" (${source.id}) without its '
        'working directory? The native cwd has no portable equivalent.',
        key,
        (approved) {
          if (!approved) {
            entryRefused = true;
            refusals.add('$key: operator-refused-cwd-omission');
            _row(
              key,
              null,
              PluginImportFieldOutcome.refused,
              'operator-refused-cwd-omission',
            );
            return;
          }
          approvals.add('omit:$key');
          cwdOmitted = true;
          leftBehind.add(key);
          _row(
            key,
            null,
            PluginImportFieldOutcome.omittedAfterReview,
            'no-portable-equivalent',
            decision: 'operator:approve',
          );
        },
      ),
    );
  }

  /// Whether [value] is exactly a portable `${PLUGIN_ROOT}` /
  /// `${PLUGIN_DATA}` placeholder or a path beneath one.
  static bool _isPortablePlaceholder(String value) =>
      value == r'${PLUGIN_ROOT}' ||
      value.startsWith(r'${PLUGIN_ROOT}/') ||
      value == r'${PLUGIN_DATA}' ||
      value.startsWith(r'${PLUGIN_DATA}/');

  /// Whether [path] is a safe package-relative path of `/` segments.
  static bool _isSafePackagePath(String path) {
    if (path.isEmpty || path.startsWith('/')) return false;
    for (final segment in path.split('/')) {
      if (segment.isEmpty ||
          segment == '.' ||
          segment == '..' ||
          _unsafePathCharacters.hasMatch(segment)) {
        return false;
      }
    }
    return true;
  }

  /// Assembles the final result after every claim and review resolved.
  PluginMcpImportResult result() {
    // Reviewable fields of a refused entry were never asked; they are
    // accounted as refused so the field account stays complete.
    for (final review in pendingReviews) {
      if (!review.applied) {
        _row(
          review.sourcePath,
          null,
          PluginImportFieldOutcome.refused,
          'entry-refused',
        );
      }
    }
    rows.sort((left, right) => left.sourcePath.compareTo(right.sourcePath));
    final documentObservation = PluginImportFileObservation(
      sourceId: source.id,
      path: source.path,
      byteLength: documentBytes.length,
      sha256: sha256.convert(documentBytes).toString(),
    );
    if (entryRefused) {
      return PluginMcpImportResult(
        server: null,
        supportingFiles: supportingFiles,
        report: PluginImportComponentReport(
          identity: entry.identity,
          kind: 'mcpServer',
          sourceId: source.id,
          name: entry.key,
          outcome: 'refused',
          fields: rows,
          approvals: approvals,
          refusals: refusals,
          dependencies: PluginImportDependencyCoverage(
            coverage: 'unknown',
            leftBehind: leftBehind,
            external: external,
          ),
        ),
        fileObservations: <PluginImportFileObservation>[
          documentObservation,
          ...observations,
        ],
      );
    }
    final server = switch (transport) {
      McpTransport.stdio => PluginMcpServer(
        name: entry.key,
        transport: McpTransport.stdio,
        command: command,
        args: args ?? const <String>[],
        env: env,
      ),
      McpTransport.http => PluginMcpServer(
        name: entry.key,
        transport: McpTransport.http,
        url: url,
        headers: headers,
      ),
      null => null,
    };
    return PluginMcpImportResult(
      server: server,
      supportingFiles: supportingFiles,
      report: PluginImportComponentReport(
        identity: entry.identity,
        kind: 'mcpServer',
        sourceId: source.id,
        name: entry.key,
        outcome: 'imported',
        fields: rows,
        approvals: approvals,
        dependencies: PluginImportDependencyCoverage(
          coverage: 'unknown',
          leftBehind: leftBehind,
          external: external,
        ),
      ),
      fileObservations: <PluginImportFileObservation>[
        documentObservation,
        ...observations,
      ],
    );
  }
}

/// One deferred approve/refuse review of a mapped MCP entry.
final class _PendingReview {
  _PendingReview(this.label, this.sourcePath, this.apply);

  /// The value-free question label.
  final String label;

  /// The source field path the review decides.
  final String sourcePath;

  /// Whether the operator's decision was applied.
  bool applied = false;

  /// Applies the operator's decision to the builder.
  final void Function(bool approved) apply;
}

// ---------------------------------------------------------------------------
// Merge model

/// The merge input of one import selection round.
final class PluginImportMergeInput {
  const PluginImportMergeInput({
    this.skills = const <PluginSkill>[],
    this.mcpServers = const <PluginMcpServer>[],
    this.supportingFiles = const <PluginSupportingFile>[],
  });

  final List<PluginSkill> skills;
  final List<PluginMcpServer> mcpServers;
  final List<PluginSupportingFile> supportingFiles;
}

/// Merges fresh-authored and imported components into one package core,
/// enforcing the no-duplication contract: a Skill or server name claimed by
/// two different selections is a conflict refusal, never a silent merge.
/// Supporting files must keep safe, unique package paths outside `skills/`.
({
  List<PluginSkill> skills,
  List<PluginMcpServer> mcpServers,
  List<PluginSupportingFile> supportingFiles,
})
mergePluginComponents(
  PluginImportMergeInput fresh,
  List<PluginImportMergeInput> imports,
) {
  final skills = <PluginSkill>[];
  final servers = <PluginMcpServer>[];
  final supporting = <PluginSupportingFile>[];
  final skillNames = <String>{};
  final serverNames = <String>{};
  final supportingPaths = <String>{};

  void addSkill(PluginSkill skill) {
    if (!skillNames.add(skill.name)) {
      throw MambaException(
        'The skill name "${skill.name}" is claimed by more than one '
        'selection; conflicting selections are refused.',
        exitCode: 2,
      );
    }
    skills.add(skill);
  }

  void addServer(PluginMcpServer server) {
    if (!serverNames.add(server.name)) {
      throw MambaException(
        'The MCP server name "${server.name}" is claimed by more than one '
        'selection; conflicting selections are refused.',
        exitCode: 2,
      );
    }
    servers.add(server);
  }

  void addSupporting(PluginSupportingFile file) {
    final path = file.path;
    final unsafe =
        path.isEmpty ||
        path.startsWith('/') ||
        path == 'plugin.json' ||
        path == 'mcp.json' ||
        path == '.mcp.json' ||
        path == 'mcp_config.json' ||
        path.startsWith('.claude-plugin/') ||
        path.startsWith('skills/') ||
        !pluginImportSafePath(path);
    if (unsafe || !supportingPaths.add(path)) {
      throw MambaException(
        'The supporting file path "$path" is unsafe or already claimed.',
        exitCode: 2,
      );
    }
    supporting.add(file);
  }

  for (final skill in fresh.skills) {
    addSkill(skill);
  }
  for (final server in fresh.mcpServers) {
    addServer(server);
  }
  for (final input in imports) {
    for (final skill in input.skills) {
      addSkill(skill);
    }
    for (final server in input.mcpServers) {
      addServer(server);
    }
    for (final file in input.supportingFiles) {
      addSupporting(file);
    }
  }
  return (
    skills: skills,
    mcpServers: servers,
    supportingFiles: supporting,
  );
}

/// Whether every `/`-separated segment of [path] is a safe package path
/// component.
bool pluginImportSafePath(String path) {
  for (final segment in path.split('/')) {
    if (segment.isEmpty ||
        segment == '.' ||
        segment == '..' ||
        _unsafePathCharacters.hasMatch(segment)) {
      return false;
    }
  }
  return true;
}

final _unsafePathCharacters = RegExp(r'[<>:"|?*\\\x00-\x1f\x7f]');
