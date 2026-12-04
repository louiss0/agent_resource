/// The named budget constants of the local import contract.
///
/// Local imports share the bounded-walk precedent of the source discovery
/// services: no links are followed, Plugin-marked directories are never
/// descended into, and every walk is capped so a hostile tree is a refusal,
/// never a partial result.
library;

import '../mcp/mcp_types.dart';
import 'remote_snapshot_document.dart';

/// The deepest directory an import walk may descend.
const int pluginImportMaxDepth = 16;

/// The most directories one admitted source may contain.
const int pluginImportMaxDirectories = 2000;

/// The most filesystem entries one admitted source may contain.
const int pluginImportMaxEntries = 20000;

/// The most resources (Skills or MCP entries) one admitted source may offer.
const int pluginImportMaxResources = 1000;

/// The largest single file an import may carry into the package.
const int pluginImportMaxFileBytes = 8 * 1024 * 1024;

/// The largest aggregate bytes one admitted source may carry.
const int pluginImportMaxSourceBytes = 64 * 1024 * 1024;

/// The kind of component an inventory entry supplies.
enum PluginImportComponentKind { skill, mcpServer }

/// The admission form of one local import source (contract #142).
enum PluginImportSourceForm {
  /// An explicitly selected local Skill directory.
  skillDirectory,

  /// An explicitly selected local Pack directory; a declared
  /// `agent-resources.toml` catalog is authoritative when present.
  packDirectory,

  /// An explicitly named native MCP configuration file with an explicitly
  /// declared source profile.
  mcpFile,

  /// A staged remote repository or archive payload inventoried as a
  /// directory source. The payload is the verified private snapshot root.
  remoteRepository,

  /// A staged remote uploaded-artifact payload inventoried as a directory
  /// source (an archive that materialized to a tree).
  remoteArtifact,
}

/// The remote snapshot binding of one admitted remote source.
///
/// The binding carries the validated, digest-bound snapshot manifest: the
/// deployment and repository identity, the requested selector, the resolved
/// commit or artifact identity with its expected digest, and the staged
/// path/content digests. It is value-free by construction — the manifest
/// rejects credential values, credential references and locators — and it
/// folds into the plan identity so review and apply stay bound to the exact
/// reviewed snapshot.
final class PluginImportRemoteBinding {
  const PluginImportRemoteBinding({required this.document});

  /// The validated snapshot manifest of the reviewed acquisition.
  final RemoteSnapshotDocument document;

  /// The snapshot identity.
  String get snapshotId => document.snapshotId;

  /// The JSON observation shape.
  Map<String, Object?> toJson() => <String, Object?>{
    'snapshotId': document.snapshotId,
    'document': document.toJson(),
  };
}

/// One admitted local or remote import source.
///
/// [id] is the session-scoped source identity (`src1`, `src2`, …) that
/// qualifies every selection identity of the source. [path] is the absolute
/// admitted path — for a remote source the verified private snapshot payload
/// root or a staged file inside it; for an MCP file [profile] is the
/// explicitly declared native profile — it is never guessed and no
/// configuration is scanned. [remote] binds a remote-derived source to its
/// exact reviewed snapshot.
final class PluginImportSource {
  const PluginImportSource({
    required this.id,
    required this.form,
    required this.path,
    this.profile,
    this.remote,
  });

  /// The session-scoped source identity.
  final String id;

  /// The admission form.
  final PluginImportSourceForm form;

  /// The absolute admitted path of the source.
  final String path;

  /// The declared native MCP profile; null for Skill and Pack sources.
  final McpHarness? profile;

  /// The remote snapshot binding; null for purely local sources.
  final PluginImportRemoteBinding? remote;

  /// A stable, value-free description of the source for reports and the
  /// plan: the form, the path, the profile when one was declared, and the
  /// remote snapshot evidence when the source is remote-derived.
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'form': form.name,
    'path': path,
    if (profile != null) 'profile': profile!.wireName,
    if (remote != null) 'remote': remote!.toJson(),
  };
}

/// One inventoried Skill candidate of an admitted source.
///
/// [identity] is the source- and kind-qualified selection identity
/// (`skill:<sourceId>:<relativePath>`). [packageName] is the `skills/<name>`
/// directory the Skill would publish under — the source directory basename.
final class PluginSkillInventoryEntry {
  const PluginSkillInventoryEntry({
    required this.identity,
    required this.sourceId,
    required this.relativePath,
    required this.packageName,
    required this.directory,
    required this.eligible,
    this.ineligibleReason,
  });

  /// The selection identity.
  final String identity;

  /// The admitting source identity.
  final String sourceId;

  /// The source-relative path of the Skill directory (`.` for a root Skill).
  final String relativePath;

  /// The package directory name under `skills/`.
  final String packageName;

  /// The absolute Skill directory.
  final String directory;

  /// Whether the Skill satisfies the portable Skill contract well enough to
  /// be selectable; an ineligible entry is reported, never included.
  final bool eligible;

  /// Why the entry is ineligible, when it is.
  final String? ineligibleReason;
}

/// One inventoried MCP server entry of an admitted native MCP document.
///
/// [identity] is `mcp:<sourceId>:<documentId>:<key>` where [documentId] is
/// `main` for the top-level server map or `local:<projectKey>` for a Claude
/// `projects` entry, and [key] is the server name inside that map.
final class PluginMcpInventoryEntry {
  const PluginMcpInventoryEntry({
    required this.identity,
    required this.sourceId,
    required this.documentId,
    required this.key,
    required this.scope,
    required this.fields,
  });

  /// The selection identity.
  final String identity;

  /// The admitting source identity.
  final String sourceId;

  /// The qualified document identity inside the source file.
  final String documentId;

  /// The server key inside the document map.
  final String key;

  /// The native scope the document position implies.
  final McpScope scope;

  /// The raw native field map; never rendered, only mapped and accounted.
  final Map<String, Object?> fields;
}

/// The complete, selection-free inventory of one admitted source.
///
/// Inventorying selects nothing: entries are candidates until the operator
/// names their identities. [unsupported] records recognized resources the
/// plugin contract cannot carry (for example Pack catalog agents) so they
/// are reported without inclusion.
final class PluginImportInventory {
  new({
    required this.source,
    required List<PluginSkillInventoryEntry> skills,
    required List<PluginMcpInventoryEntry> mcpEntries,
    List<String> unsupported = const <String>[],
  }) : skills = List<PluginSkillInventoryEntry>.unmodifiable(skills),
       mcpEntries = List<PluginMcpInventoryEntry>.unmodifiable(mcpEntries),
       unsupported = List<String>.unmodifiable(unsupported);

  /// The admitted source this inventory describes.
  final PluginImportSource source;

  /// The inventoried Skill candidates, in deterministic order.
  final List<PluginSkillInventoryEntry> skills;

  /// The inventoried MCP entry candidates, in deterministic order.
  final List<PluginMcpInventoryEntry> mcpEntries;

  /// Value-free notes about recognized resources that are not importable.
  final List<String> unsupported;
}

/// The outcome vocabulary of one mapped component field, mirroring the MCP
/// conversion account so import reports share the reviewed vocabulary.
enum PluginImportFieldOutcome {
  /// The field is carried into the package unchanged or under its
  /// documented-equivalent form.
  represented('represented'),

  /// The field is carried under a documented-equivalent target form (a
  /// renamed key or transport type).
  translated('translated'),

  /// The field is omitted with an explicit operator approval.
  omittedAfterReview('omitted-after-review'),

  /// The field is omitted by unconditional policy (credentials, unsafe or
  /// unportable values) — never a question.
  policyOmitted('policy-omitted'),

  /// The field cannot be represented and blocks the component.
  refused('refused');

  const PluginImportFieldOutcome(this.wireName);

  /// The stable wire spelling.
  final String wireName;

  /// The JSON spelling.
  String toJson() => wireName;
}

/// One value-free row of a component's import field account.
///
/// Rows name fields and paths only — never file content, environment
/// values, or credential material.
final class PluginImportFieldRecord {
  const PluginImportFieldRecord({
    required this.sourcePath,
    this.targetPath,
    required this.outcome,
    this.decision,
    required this.reason,
  });

  /// The source-side field or path identity.
  final String sourcePath;

  /// The package-side field or path identity, when carried.
  final String? targetPath;

  /// The mapping outcome.
  final PluginImportFieldOutcome outcome;

  /// The binding decision (`operator:approve`, `operator:refuse`,
  /// `policy:<name>`, `native:<name>`), when one applies.
  final String? decision;

  /// A fixed, value-free reason string.
  final String reason;

  /// The JSON observation shape.
  Map<String, Object?> toJson() => <String, Object?>{
    'sourcePath': sourcePath,
    'targetPath': targetPath,
    'outcome': outcome.toJson(),
    'decision': decision,
    'reason': reason,
  };
}

/// The known/unknown dependency coverage of one imported component.
///
/// Coverage is honest: prose dependencies are never claimed to be fully
/// analyzed, and paths left behind by refusals or omissions are listed.
final class PluginImportDependencyCoverage {
  const PluginImportDependencyCoverage({
    required this.coverage,
    this.leftBehind = const <String>[],
    this.external = const <String>[],
  });

  /// `unknown` — prose and transitive dependencies are not analyzed.
  final String coverage;

  /// Source paths inside the component that were not carried.
  final List<String> leftBehind;

  /// External prerequisites the component still relies on, for example a
  /// bare executable name resolved by the client's PATH.
  final List<String> external;

  /// The JSON observation shape.
  Map<String, Object?> toJson() => <String, Object?>{
    'coverage': coverage,
    'leftBehind': leftBehind,
    'external': external,
  };
}

/// The import report of one selected component (spec §7).
final class PluginImportComponentReport {
  new({
    required this.identity,
    required this.kind,
    required this.sourceId,
    required this.name,
    required this.outcome,
    List<PluginImportFieldRecord> fields = const <PluginImportFieldRecord>[],
    List<String> approvals = const <String>[],
    List<String> refusals = const <String>[],
    PluginImportDependencyCoverage? dependencies,
  }) : fields = List<PluginImportFieldRecord>.unmodifiable(fields),
       approvals = List<String>.unmodifiable(approvals),
       refusals = List<String>.unmodifiable(refusals),
       dependencies =
           dependencies ??
           const PluginImportDependencyCoverage(coverage: 'unknown');

  /// The selection identity of the component.
  final String identity;

  /// `skill` or `mcpServer`.
  final String kind;

  /// The admitting source identity.
  final String sourceId;

  /// The package name the component publishes under.
  final String name;

  /// `imported` or `refused`.
  final String outcome;

  /// The per-field/per-path account.
  final List<PluginImportFieldRecord> fields;

  /// Operator approvals granted during mapping decisions.
  final List<String> approvals;

  /// Unconditional refusals with their reasons.
  final List<String> refusals;

  /// The dependency coverage of the component.
  final PluginImportDependencyCoverage dependencies;

  /// The JSON observation shape; value-free by construction.
  Map<String, Object?> toJson() => <String, Object?>{
    'identity': identity,
    'kind': kind,
    'sourceId': sourceId,
    'name': name,
    'outcome': outcome,
    'fields': <Object?>[for (final field in fields) field.toJson()],
    'approvals': approvals,
    'refusals': refusals,
    'dependencies': dependencies.toJson(),
  };
}

/// The value-free import report of one scaffold run: admitted sources,
/// per-component accounts, recognized unsupported resources, and every
/// selection decision. It never carries file content, environment values,
/// or credential material.
final class PluginImportReport {
  new({
    required List<PluginImportSource> sources,
    required List<PluginImportComponentReport> components,
    List<String> unsupported = const <String>[],
  }) : sources = List<PluginImportSource>.unmodifiable(sources),
       components = List<PluginImportComponentReport>.unmodifiable(
         components,
       ),
       unsupported = List<String>.unmodifiable(unsupported);

  /// The admitted sources, in admission order.
  final List<PluginImportSource> sources;

  /// The per-component import reports, in selection order.
  final List<PluginImportComponentReport> components;

  /// Recognized resources reported without inclusion.
  final List<String> unsupported;

  /// The JSON observation shape carried by plan data and reports.
  Map<String, Object?> toJson() => <String, Object?>{
    'sources': <Object?>[for (final source in sources) source.toJson()],
    'components': <Object?>[
      for (final component in components) component.toJson(),
    ],
    'unsupported': unsupported,
  };
}
