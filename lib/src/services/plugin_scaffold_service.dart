import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../mcp/mcp_types.dart';
import '../plugin/plugin_import_inventory.dart';
import '../plugin/plugin_import_mapping.dart';
import '../plugin/plugin_import_model.dart';
import '../plugin/plugin_package_emitter.dart';
import '../plugin/plugin_package_source.dart';
import '../plugin/plugin_package_validator.dart';
import '../plugin/plugin_scaffold_plan.dart';
import '../plugin/plugin_target.dart';
import '../plugin/remote_snapshot_document.dart';
import '../skill_validation.dart';
import 'guided_authoring_service.dart';

/// The component sources the scaffold component-decision question offers.
enum PluginComponentDecision { fresh, imports, both }

/// The pre-answered inputs of one `plugin scaffold` invocation.
///
/// Every field is optional: a supplied value skips its question, and every
/// supplied value is validated exactly as a typed answer is. There is no
/// noninteractive content input — the component decision and every content
/// question always require the guided flow.
final class PluginScaffoldRequest {
  const PluginScaffoldRequest({
    this.target,
    this.name,
    this.parent,
    this.dryRun = false,
    this.showContent = false,
    this.apply = false,
    this.planId,
    this.yes = false,
  });

  /// The pre-answered package target.
  final PluginTarget? target;

  /// The pre-answered manifest name, validated against the selected target.
  final String? name;

  /// The pre-answered parent directory.
  final String? parent;

  /// Whether the plan is printed without review.
  final bool dryRun;

  /// Whether the proposed file contents are disclosed.
  final bool showContent;

  /// Whether the reviewed plan is applied. Requires [planId]; the command
  /// enforces the pairing before the service runs.
  final bool apply;

  /// The reviewed plan identity the caller expects. A stale identity is
  /// refused after replanning, never repaired.
  final String? planId;

  /// Whether the final publication confirmation is skipped. It never
  /// substitutes for any content decision.
  final bool yes;
}

/// The result of one `plugin scaffold` planning run.
///
/// The outcome is always `planned`: publication is a later workflow. [plan]
/// carries the read-only plan and [displayContent] the proposed bytes when
/// the operator asked for `--show-content`.
final class PluginScaffoldOutcome {
  const PluginScaffoldOutcome({
    required this.command,
    required this.outcome,
    required this.data,
    required this.diagnostics,
    required this.plan,
    this.displayContent,
  });

  /// The canonical command name.
  final String command;

  /// The outcome spelling; `planned` for every scaffold run.
  final String outcome;

  /// The report data of the versioned envelope.
  final Map<String, Object?> data;

  /// Value-free diagnostics of the run.
  final List<Map<String, Object?>> diagnostics;

  /// The read-only plan of the run.
  final PluginScaffoldPlan plan;

  /// The proposed file contents when `--show-content` was supplied, with
  /// credential-bearing values redacted; null otherwise.
  final Map<String, String>? displayContent;
}

/// Runs the interactive `plugin scaffold` flow.
///
/// The service owns the guided flow of spec section 4: the required questions
/// (target, manifest name, parent directory, component decision) in order,
/// then the fresh-authoring collection for Skills, MCP servers and the
/// opt-in metadata group. Every answer is validated when given; a null answer
/// cancels the session with exit code 7 and no re-ask loops follow a
/// cancellation.
///
/// Planning is read-only: the authored core is emitted into private in-memory
/// bytes and observed into a stable plan identity. No destination, staging,
/// management state, plan store, backup or log is ever written.
///
/// Interactive behavior arrives through the injected [ask]/[confirm]/
/// [terminal] callbacks; this service never imports prompt components.
interface class PluginScaffoldService {
  factory PluginScaffoldService({
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
    PluginPackageEmitter emitter = const PluginPackageEmitter(),
    GuidedValueRequest? ask,
    GuidedConfirmationRequest? confirm,
    bool Function()? terminal,
  }) => PluginScaffoldService._(fileSystem, emitter, ask, confirm, terminal);

  PluginScaffoldService._(
    this._fileSystem,
    this._emitter,
    this._ask,
    this._confirm,
    this._terminal,
  );

  final fslib.FileSystem _fileSystem;
  final PluginPackageEmitter _emitter;
  final GuidedValueRequest? _ask;
  final GuidedConfirmationRequest? _confirm;
  final bool Function()? _terminal;

  /// The file system of the scaffold flow.
  fslib.FileSystem get fileSystem => _fileSystem;

  /// Whether the session of the process has a usable terminal.
  bool get hasTerminal => _terminal?.call() ?? _processHasTerminal();

  /// The question that collects a free-text answer.
  GuidedValueRequest? get valueQuestion => _ask;

  /// The question that collects a yes/no decision.
  GuidedConfirmationRequest? get confirmation => _confirm;

  /// Runs the guided scaffold flow and returns the read-only plan.
  ///
  /// A dry run stops at the plan: it never reviews and never confirms.
  /// Every other run reviews the plan — the value-free review summary is
  /// offered for publication confirmation unless [PluginScaffoldRequest.yes]
  /// skips that final question. An `apply` run first replans and compares
  /// the supplied [PluginScaffoldRequest.planId] with the recomputed
  /// identity; a stale token is refused with the current identity, never
  /// repaired. A confirmed run revalidates the whole staged package against
  /// the selected target's shape and then reaches the publication boundary,
  /// which refuses until the verified no-replace primitive lands.
  Future<PluginScaffoldOutcome> scaffold(PluginScaffoldRequest request) async {
    if (!hasTerminal) {
      throw MambaException(
        'plugin scaffold requires a usable terminal; there is no '
        'noninteractive content mode.',
        exitCode: 4,
      );
    }
    if (request.apply && request.planId == null) {
      throw MambaException(
        '--apply requires the reviewed --plan-id.',
        exitCode: 4,
      );
    }
    final target = await _resolveTarget(request.target);
    final descriptor = PluginTargetDescriptor.of(target);
    final name = await _resolveName(request.name, descriptor);
    final parent = await _resolveParent(request.parent);
    final decision = await _resolveComponentDecision();
    final collected = await _collectSource(decision, name, descriptor);
    final package = _emitter.emit(collected.source, target);
    final plan = PluginScaffoldPlan.build(
      destination: _fileSystem.path.join(parent, name),
      target: target,
      package: package,
      imports: collected.importObservation,
      remoteSnapshots: collected.remoteSnapshots,
    );
    if (request.dryRun) {
      return _outcome(request, plan, collected, descriptor);
    }

    // Review binding (spec section 5): approval binds the observations.
    // The plan identity is recomputed from the replanned observations and
    // the planned bytes, so a supplied token that no longer matches is
    // stale — the current identity is reported, never repaired.
    if (request.apply && request.planId != plan.planId) {
      throw MambaException(
        'The supplied plan ID is stale; the current plan is ${plan.planId}. '
        'Review the current plan and apply it with '
        '--plan-id ${plan.planId}.',
        exitCode: 4,
      );
    }

    final confirmed =
        request.yes || await _confirmPublication(plan, collected, descriptor);
    if (!confirmed) {
      if (request.apply) {
        throw MambaException(
          'The publication was cancelled; no output was written. The '
          'reviewed plan ${plan.planId} remains valid for a later '
          '--apply --plan-id.',
          exitCode: 7,
        );
      }
      return _outcome(
        request,
        plan,
        collected,
        descriptor,
        publication: 'declined',
      );
    }

    await _revalidateStagedPackage(plan);
    throw MambaException(
      'plugin scaffold publication is not yet available: the verified '
      'no-replace publication primitive arrives with a later update. The '
      'reviewed plan ${plan.planId} was revalidated but nothing was '
      'written.',
      exitCode: 4,
    );
  }

  // -------------------------------------------------------------------------
  // Review and staged revalidation (spec section 5)

  /// Asks the final publication confirmation.
  ///
  /// The review summary is value-free: destination, target, plan identity,
  /// file observations, component names, import accounts and remote
  /// snapshot pins — never file content, credentials, environment values
  /// or signed locators.
  Future<bool> _confirmPublication(
    PluginScaffoldPlan plan,
    _CollectedComponents collected,
    PluginTargetDescriptor descriptor,
  ) async {
    final confirm = _confirm;
    if (confirm == null) {
      throw MambaException(
        'plugin scaffold needs a usable terminal to confirm publication.',
        exitCode: 4,
      );
    }
    return confirm(_reviewSummary(plan, collected, descriptor));
  }

  /// The value-free review summary shown before the publication
  /// confirmation.
  String _reviewSummary(
    PluginScaffoldPlan plan,
    _CollectedComponents collected,
    PluginTargetDescriptor descriptor,
  ) {
    final source = collected.source;
    final report = collected.importReport;
    final lines = <String>[
      'Publish the reviewed plugin package?',
      '  target: ${plan.target.name}',
      '  destination: ${plan.destination}',
      '  plan: ${plan.planId}',
      '  manifest: ${descriptor.manifestPath}',
      '  files: ${plan.files.length}',
      for (final file in plan.files)
        '    ${file.path} (${file.byteLength} bytes, sha256 ${file.sha256})',
      '  skills: '
          '${source.skills.isEmpty ? 'none' : source.skills.map((PluginSkill skill) => skill.name).join(', ')}',
      '  mcpServers: '
          '${source.mcpServers.isEmpty ? 'none' : source.mcpServers.map((PluginMcpServer server) => server.name).join(', ')}',
      '  sources: ${collected.decision.name}',
    ];
    if (report != null) {
      final approvals = report.components.fold<int>(
        0,
        (count, component) => count + component.approvals.length,
      );
      final refusals = report.components.fold<int>(
        0,
        (count, component) => count + component.refusals.length,
      );
      lines.add(
        '  imports: ${report.components.length} components, '
        '$approvals approvals, $refusals refusals, '
        '${report.unsupported.length} unsupported',
      );
    }
    for (final snapshot in plan.remote) {
      lines.add(
        '  remote snapshot: ${snapshot.snapshotId} '
        '(manifest ${snapshot.digest})',
      );
    }
    return lines.join('\n');
  }

  /// Revalidates the whole planned package against the selected target's
  /// shape before publication.
  ///
  /// The planned bytes are staged into a private temporary directory —
  /// never near the destination — and the staged tree is checked by the
  /// same [PluginPackageValidator] `plugin validate` uses, plus an exact
  /// content check against the plan's file observations. Validation never
  /// executes package content and makes no compatibility claim. The
  /// staging directory is always removed; a cleanup failure is reported.
  Future<void> _revalidateStagedPackage(PluginScaffoldPlan plan) async {
    final staging = await _fileSystem.systemTempDirectory.createTemp(
      'plugin-scaffold-',
    );
    var cleanupFailure = false;
    try {
      for (final file in plan.package.files) {
        final target = _fileSystem.file(
          _fileSystem.path.joinAll(<String>[
            staging.path,
            ...file.path.split('/'),
          ]),
        );
        await target.parent.create(recursive: true);
        await target.writeAsBytes(file.bytes, flush: true);
      }
      // The staged bytes must be exactly the reviewed bytes.
      for (final observation in plan.files) {
        final staged = _fileSystem.file(
          _fileSystem.path.joinAll(<String>[
            staging.path,
            ...observation.path.split('/'),
          ]),
        );
        final List<int> bytes;
        try {
          bytes = await staged.readAsBytes();
        } on FileSystemException {
          throw MambaException(
            'The staged package is missing the reviewed file '
            '${observation.path}.',
            exitCode: 1,
          );
        }
        if (bytes.length != observation.byteLength ||
            sha256.convert(bytes).toString() != observation.sha256) {
          throw MambaException(
            'The staged package does not match the reviewed plan '
            '${plan.planId}.',
            exitCode: 1,
          );
        }
      }
      final report = PluginPackageValidator(fileSystem: _fileSystem)
          .validate(staging.path, plan.target);
      final errors = <ValidationDiagnostic>[
        for (final diagnostic in report.diagnostics)
          if (diagnostic.severity == DiagnosticSeverity.error) diagnostic,
      ];
      if (errors.isNotEmpty) {
        throw MambaException(
          'The staged package fails ${plan.target.name} package '
          'validation: ${errors.map((diagnostic) => diagnostic.code).join(', ')}.',
          exitCode: 2,
        );
      }
    } finally {
      try {
        await staging.delete(recursive: true);
      } on Object {
        cleanupFailure = true;
      }
    }
    if (cleanupFailure) {
      throw MambaException(
        'The private staging cleanup failed; the staging directory may '
        'remain under the temporary directory.',
        exitCode: 1,
      );
    }
  }

  // -------------------------------------------------------------------------
  // Required questions (spec section 4.1)

  Future<PluginTarget> _resolveTarget(PluginTarget? supplied) async {
    if (supplied != null) return supplied;
    final answer = (await _question(
      'Plugin target (portable, claude, antigravity):',
    )).trim().toLowerCase();
    for (final target in PluginTarget.values) {
      if (target.name == answer) return target;
    }
    throw MambaException(
      'Unknown plugin target "$answer". Expected portable, claude or '
      'antigravity.',
      exitCode: 2,
    );
  }

  Future<String> _resolveName(
    String? supplied,
    PluginTargetDescriptor descriptor,
  ) async {
    final candidate =
        supplied ??
        await _question('Plugin manifest name (${descriptor.nameRule}):');
    final name = candidate.trim();
    final error = descriptor.nameError(name);
    if (error != null) throw MambaException(error, exitCode: 2);
    return name;
  }

  Future<String> _resolveParent(String? supplied) async {
    if (supplied != null) return _resolveParentPath(supplied);
    final cwd = _fileSystem.currentDirectory.path;
    if (await _gate('Use $cwd as the parent directory?')) {
      return _resolveParentPath(cwd);
    }
    return _resolveParentPath(
      await _question('Parent directory for the package:'),
    );
  }

  /// Resolves [raw] to an absolute, normalized directory that exists.
  ///
  /// The same validation applies to a `--parent` pre-answer and a typed
  /// answer: relative paths resolve against the working directory and the
  /// result must be an existing directory.
  String _resolveParentPath(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw MambaException(
        'The parent directory must not be blank.',
        exitCode: 2,
      );
    }
    final absolute = _fileSystem.path.normalize(
      _fileSystem.path.absolute(trimmed),
    );
    if (_fileSystem.typeSync(absolute, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw MambaException(
        'The parent directory "$absolute" does not exist or is not a '
        'directory.',
        exitCode: 2,
      );
    }
    return absolute;
  }

  Future<PluginComponentDecision> _resolveComponentDecision() async {
    final answer = (await _question(
      'Component source — fresh authoring, imports, or both:',
    )).trim().toLowerCase();
    return switch (answer) {
      'fresh' => PluginComponentDecision.fresh,
      'imports' => PluginComponentDecision.imports,
      'both' => PluginComponentDecision.both,
      _ => throw MambaException(
        'Unknown component source "$answer". Expected fresh, imports or '
        'both.',
        exitCode: 2,
      ),
    };
  }

  // -------------------------------------------------------------------------
  // Component collection (spec section 4.2 onward)

  /// Collects the authored core for the selected component decision.
  ///
  /// `imports` and `both` admit explicit local sources (Skill directories,
  /// Pack directories and named native MCP files), inventory them without
  /// selecting, and map each explicitly selected component through its
  /// per-field decisions. `both` then layers fresh authoring on top; the
  /// merge refuses any name claimed by two selections.
  Future<_CollectedComponents> _collectSource(
    PluginComponentDecision decision,
    String name,
    PluginTargetDescriptor descriptor,
  ) async {
    switch (decision) {
      case PluginComponentDecision.fresh:
        return _CollectedComponents(
          source: await _collectFresh(name, descriptor),
          decision: decision,
        );
      case PluginComponentDecision.imports:
        final imports = await _collectImports(descriptor);
        final merged = mergePluginComponents(
          const PluginImportMergeInput(),
          <PluginImportMergeInput>[imports.merge],
        );
        return _CollectedComponents(
          source: PluginPackageSource(
            metadata: await _collectMetadata(name),
            skills: merged.skills,
            mcpServers: merged.mcpServers,
            supportingFiles: merged.supportingFiles,
          ),
          decision: decision,
          importReport: imports.report,
          importObservations: imports.observations,
          remoteSnapshots: imports.remoteSnapshots,
        );
      case PluginComponentDecision.both:
        final imports = await _collectImports(descriptor);
        final freshSkills = await _collectSkills();
        final freshServers = await _collectMcpServers(descriptor);
        final merged = mergePluginComponents(
          PluginImportMergeInput(skills: freshSkills, mcpServers: freshServers),
          <PluginImportMergeInput>[imports.merge],
        );
        return _CollectedComponents(
          source: PluginPackageSource(
            metadata: await _collectMetadata(name),
            skills: merged.skills,
            mcpServers: merged.mcpServers,
            supportingFiles: merged.supportingFiles,
          ),
          decision: decision,
          importReport: imports.report,
          importObservations: imports.observations,
          remoteSnapshots: imports.remoteSnapshots,
        );
    }
  }

  /// Runs the local import flow: admit explicit sources, inventory them
  /// without selecting, then map each explicitly selected Skill and MCP
  /// entry through its mapping decisions.
  ///
  /// Every source is admitted by name — a Skill directory, a Pack
  /// directory, or a native MCP file with its declared profile. Nothing is
  /// scanned implicitly and no profile is guessed.
  Future<_ImportCollection> _collectImports(
    PluginTargetDescriptor descriptor,
  ) async {
    final engine = PluginImportInventoryEngine(fileSystem: _fileSystem);
    final sources = <PluginImportSource>[];
    final skills = <PluginSkill>[];
    final servers = <PluginMcpServer>[];
    final supporting = <PluginSupportingFile>[];
    final components = <PluginImportComponentReport>[];
    final observations = <PluginImportFileObservation>[];
    final unsupported = <String>[];
    var index = 0;
    while (await _gate('Add a local import source?')) {
      index++;
      final form = await _importSourceForm();
      final formLabel = switch (form) {
        PluginImportSourceForm.skillDirectory => 'skill directory',
        PluginImportSourceForm.packDirectory => 'pack directory',
        PluginImportSourceForm.mcpFile => 'MCP file',
      };
      final rawPath = (await _question('Path to the $formLabel import source:'))
          .trim();
      if (rawPath.isEmpty) {
        throw MambaException(
          'The import source path must not be blank.',
          exitCode: 2,
        );
      }
      McpHarness? profile;
      if (form == PluginImportSourceForm.mcpFile) {
        profile = await _importSourceProfile();
      }
      final source = PluginImportSource(
        id: 'src$index',
        form: form,
        path: _fileSystem.path.normalize(_fileSystem.path.absolute(rawPath)),
        profile: profile,
      );
      final inventory = await engine.inventory(source);
      sources.add(source);
      unsupported.addAll(inventory.unsupported);
      await _selectInventorySkills(
        inventory,
        source,
        skills,
        components,
        observations,
      );
      await _selectInventoryMcp(
        inventory,
        source,
        descriptor,
        servers,
        supporting,
        components,
        observations,
      );
    }
    return _ImportCollection(
      merge: PluginImportMergeInput(
        skills: skills,
        mcpServers: servers,
        supportingFiles: supporting,
      ),
      report: PluginImportReport(
        sources: sources,
        components: components,
        unsupported: unsupported,
      ),
      observations: observations,
      // Remote sources contribute their reviewed snapshot manifests here
      // once the remote import flow is wired.
      remoteSnapshots: const <RemoteSnapshotDocument>[],
    );
  }

  /// Asks the admission form of one local import source.
  Future<PluginImportSourceForm> _importSourceForm() async {
    final answer = (await _question(
      'Import source kind — skill directory, pack directory, or MCP file:',
    )).trim().toLowerCase();
    return switch (answer) {
      'skill' => PluginImportSourceForm.skillDirectory,
      'pack' => PluginImportSourceForm.packDirectory,
      'mcp' => PluginImportSourceForm.mcpFile,
      _ => throw MambaException(
        'Unknown import source kind "$answer". Expected skill, pack or '
        'mcp.',
        exitCode: 2,
      ),
    };
  }

  /// Asks the explicitly declared native profile of an MCP import source.
  /// The profile is never guessed from the file's shape or location.
  Future<McpHarness> _importSourceProfile() async {
    final answer = (await _question(
      'Native MCP source profile (claude, codex, pi or antigravity):',
    )).trim().toLowerCase();
    for (final profile in McpHarness.values) {
      if (profile.wireName == answer) return profile;
    }
    throw MambaException(
      'Unknown MCP source profile "$answer". Expected claude, codex, pi '
      'or antigravity.',
      exitCode: 2,
    );
  }

  /// Selects Skills from one admitted source's inventory and maps each
  /// selection through its path-specific review.
  Future<void> _selectInventorySkills(
    PluginImportInventory inventory,
    PluginImportSource source,
    List<PluginSkill> skills,
    List<PluginImportComponentReport> components,
    List<PluginImportFileObservation> observations,
  ) async {
    if (inventory.skills.isEmpty) return;
    final candidates = inventory.skills
        .map((entry) => entry.identity)
        .join(', ');
    if (!await _gate(
      'Import Skills from ${source.path}? Candidates: $candidates',
    )) {
      return;
    }
    final identities = _csv(
      await _question('Skill identities to import, comma-separated:'),
    );
    if (identities.isEmpty) {
      throw MambaException(
        'At least one Skill identity is required.',
        exitCode: 2,
      );
    }
    final seen = <String>{};
    for (final identity in identities) {
      if (!seen.add(identity)) continue;
      PluginSkillInventoryEntry? entry;
      for (final candidate in inventory.skills) {
        if (candidate.identity == identity) {
          entry = candidate;
          break;
        }
      }
      if (entry == null) {
        throw MambaException(
          'Unknown Skill identity "$identity" for source ${source.id}; '
          'the inventory offers: $candidates',
          exitCode: 2,
        );
      }
      if (!entry.eligible) {
        throw MambaException(
          'The Skill "${entry.identity}" is not importable: '
          '${entry.ineligibleReason ?? 'ineligible'}.',
          exitCode: 2,
        );
      }
      final result = await mapPluginSkillImport(
        entry: entry,
        source: source,
        fileSystem: _fileSystem,
        confirm: _gate,
      );
      components.add(result.report);
      observations.addAll(result.fileObservations);
      final skill = result.skill;
      if (skill != null) skills.add(skill);
    }
  }

  /// Selects MCP entries from one admitted source's inventory and maps
  /// each selection through its per-field decisions.
  Future<void> _selectInventoryMcp(
    PluginImportInventory inventory,
    PluginImportSource source,
    PluginTargetDescriptor descriptor,
    List<PluginMcpServer> servers,
    List<PluginSupportingFile> supporting,
    List<PluginImportComponentReport> components,
    List<PluginImportFileObservation> observations,
  ) async {
    if (inventory.mcpEntries.isEmpty) return;
    final candidates = inventory.mcpEntries
        .map((entry) => entry.identity)
        .join(', ');
    if (!await _gate(
      'Import MCP entries from ${source.path}? Candidates: $candidates',
    )) {
      return;
    }
    final identities = _csv(
      await _question('MCP entry identities to import, comma-separated:'),
    );
    if (identities.isEmpty) {
      throw MambaException(
        'At least one MCP entry identity is required.',
        exitCode: 2,
      );
    }
    final seen = <String>{};
    for (final identity in identities) {
      if (!seen.add(identity)) continue;
      PluginMcpInventoryEntry? entry;
      for (final candidate in inventory.mcpEntries) {
        if (candidate.identity == identity) {
          entry = candidate;
          break;
        }
      }
      if (entry == null) {
        throw MambaException(
          'Unknown MCP entry identity "$identity" for source ${source.id}; '
          'the inventory offers: $candidates',
          exitCode: 2,
        );
      }
      final result = await mapPluginMcpImport(
        entry: entry,
        source: source,
        target: descriptor.target,
        fileSystem: _fileSystem,
        confirm: _gate,
      );
      components.add(result.report);
      observations.addAll(result.fileObservations);
      final server = result.server;
      if (server != null) servers.add(server);
      supporting.addAll(result.supportingFiles);
    }
  }

  Future<PluginPackageSource> _collectFresh(
    String name,
    PluginTargetDescriptor descriptor,
  ) async {
    final skills = await _collectSkills();
    final servers = await _collectMcpServers(descriptor);
    final metadata = await _collectMetadata(name);
    return PluginPackageSource(
      metadata: metadata,
      skills: skills,
      mcpServers: servers,
    );
  }

  Future<List<PluginSkill>> _collectSkills() async {
    final skills = <PluginSkill>[];
    if (!await _gate('Add a Skill to the package?')) return skills;
    while (true) {
      final name = (await _question(
        'Skill name (published under skills/<name>/):',
      )).trim();
      final nameError = _skillNameError(skills, name);
      if (nameError != null) throw MambaException(nameError, exitCode: 2);
      final skillMarkdown = await _question(
        'Exact SKILL.md content for "$name" (the whole file on one line):',
      );
      final files = <String, List<int>>{'SKILL.md': utf8.encode(skillMarkdown)};
      while (await _gate('Add another file to skill "$name"?')) {
        final path = (await _question(
          'File path relative to skills/$name/ '
          '(for example references/guide.md):',
        )).trim();
        final pathError = _packageFileError(files, path);
        if (pathError != null) throw MambaException(pathError, exitCode: 2);
        final content = await _question(
          'Exact content for "$path" (the whole file on one line):',
        );
        files[path] = utf8.encode(content);
      }
      skills.add(PluginSkill(name: name, files: files));
      if (!await _gate('Add another Skill?')) return skills;
    }
  }

  Future<List<PluginMcpServer>> _collectMcpServers(
    PluginTargetDescriptor descriptor,
  ) async {
    final servers = <PluginMcpServer>[];
    if (!await _gate('Add an MCP server?')) return servers;
    while (true) {
      final name = (await _question('MCP server name:')).trim();
      final nameError = _mcpNameError(servers, name);
      if (nameError != null) throw MambaException(nameError, exitCode: 2);
      final server = switch (await _mcpTransport()) {
        McpTransport.stdio => await _stdioServer(name, descriptor),
        McpTransport.http => await _httpServer(name),
      };
      servers.add(server);
      if (!await _gate('Add another MCP server?')) return servers;
    }
  }

  Future<McpTransport> _mcpTransport() async {
    final answer = (await _question('Transport (stdio or http):'))
        .trim()
        .toLowerCase();
    return switch (answer) {
      'stdio' => McpTransport.stdio,
      'http' => McpTransport.http,
      _ => throw MambaException(
        'Unknown MCP transport "$answer". Expected stdio or http.',
        exitCode: 2,
      ),
    };
  }

  Future<PluginMcpServer> _stdioServer(
    String name,
    PluginTargetDescriptor descriptor,
  ) async {
    final command = (await _question('Command:')).trim();
    if (command.isEmpty) {
      throw MambaException('The command must not be blank.', exitCode: 2);
    }
    var args = const <String>[];
    if (await _gate('Add command arguments?')) {
      args = _csv(await _question('Arguments as a comma-separated list:'));
    }
    var env = const <String, String>{};
    if (await _gate('Set environment variables?')) {
      env = await _collectPairs('environment variable');
    }
    String? cwd;
    if (await _gate('Set a working directory?')) {
      if (descriptor.target == PluginTarget.claude) {
        throw MambaException(
          'The claude target has no documented .mcp.json equivalent for '
          'cwd.',
          exitCode: 2,
        );
      }
      cwd = (await _question('Working directory:')).trim();
      if (cwd.isEmpty) {
        throw MambaException(
          'The working directory must not be blank.',
          exitCode: 2,
        );
      }
    }
    return PluginMcpServer(
      name: name,
      transport: McpTransport.stdio,
      command: command,
      args: args,
      env: env,
      cwd: cwd,
    );
  }

  Future<PluginMcpServer> _httpServer(String name) async {
    final url = (await _question('URL:')).trim();
    if (url.isEmpty) {
      throw MambaException('The URL must not be blank.', exitCode: 2);
    }
    var headers = const <String, String>{};
    if (await _gate('Set headers?')) {
      headers = await _collectPairs('header');
    }
    return PluginMcpServer(
      name: name,
      transport: McpTransport.http,
      url: url,
      headers: headers,
    );
  }

  /// Collects name/value pairs — environment variables or headers — behind
  /// one opt-in gate per pair.
  Future<Map<String, String>> _collectPairs(String what) async {
    final pairs = <String, String>{};
    while (true) {
      final key = (await _question('$what name:')).trim();
      if (key.isEmpty) {
        throw MambaException('A $what name must not be blank.', exitCode: 2);
      }
      if (pairs.containsKey(key)) {
        throw MambaException('The $what "$key" is already set.', exitCode: 2);
      }
      final value = (await _question('$what value for "$key":')).trim();
      pairs[key] = value;
      if (!await _gate('Add another $what?')) return pairs;
    }
  }

  /// The opt-in metadata group (spec section 4.4), offered in the metadata
  /// declaration order and skippable as a whole.
  Future<PluginMetadata> _collectMetadata(String name) async {
    String? version;
    String? description;
    PluginAuthor? author;
    String? homepage;
    String? repository;
    String? license;
    List<String>? keywords;
    if (await _gate('Add optional metadata?')) {
      if (await _gate('Set version?')) {
        version = await _metadataValue('Version');
      }
      if (await _gate('Set description?')) {
        description = await _metadataValue('Description');
      }
      if (await _gate('Set author?')) {
        final authorName = await _metadataValue('Author name');
        String? email;
        String? url;
        if (await _gate('Set author email?')) {
          email = await _metadataValue('Author email');
        }
        if (await _gate('Set author URL?')) {
          url = await _metadataValue('Author URL');
        }
        author = PluginAuthor(name: authorName, email: email, url: url);
      }
      if (await _gate('Set homepage?')) {
        homepage = await _metadataValue('Homepage');
      }
      if (await _gate('Set repository?')) {
        repository = await _metadataValue('Repository');
      }
      if (await _gate('Set license?')) {
        license = await _metadataValue('License');
      }
      if (await _gate('Set keywords?')) {
        keywords = _csv(await _question('Keywords as a comma-separated list:'));
        if (keywords.isEmpty) {
          throw MambaException(
            'At least one keyword is required.',
            exitCode: 2,
          );
        }
      }
    }
    return PluginMetadata(
      name: name,
      version: version,
      description: description,
      author: author,
      homepage: homepage,
      repository: repository,
      license: license,
      keywords: keywords,
    );
  }

  Future<String> _metadataValue(String label) async {
    final value = (await _question('$label:')).trim();
    if (value.isEmpty) {
      throw MambaException('$label must not be blank.', exitCode: 2);
    }
    return value;
  }

  // -------------------------------------------------------------------------
  // Answer primitives

  /// Asks one free-text question. A null answer cancels the session.
  Future<String> _question(String label) async {
    final ask = _ask;
    if (ask == null) {
      throw MambaException(
        'plugin scaffold needs a usable terminal to ask "$label".',
        exitCode: 4,
      );
    }
    final answer = await ask(label);
    if (answer == null) {
      throw MambaException('The scaffold session was cancelled.', exitCode: 7);
    }
    return answer;
  }

  /// Asks one yes/no gate. Declining skips the optional section; it is not
  /// a cancellation.
  Future<bool> _gate(String label) async {
    final confirm = _confirm;
    if (confirm == null) {
      throw MambaException(
        'plugin scaffold needs a usable terminal to confirm "$label".',
        exitCode: 4,
      );
    }
    return confirm(label);
  }

  // -------------------------------------------------------------------------
  // Validation helpers

  String? _skillNameError(List<PluginSkill> skills, String name) {
    if (name.isEmpty || name == '.' || name == '..' || name.contains('/')) {
      return 'A skill name must be a single safe directory name.';
    }
    if (_unsafePathCharacters.hasMatch(name)) {
      return 'A skill name is not a safe package path segment.';
    }
    if (skills.any((skill) => skill.name == name)) {
      return 'The skill "$name" is already declared.';
    }
    return null;
  }

  String? _packageFileError(Map<String, List<int>> files, String path) {
    if (path.isEmpty ||
        path.startsWith('/') ||
        _unsafePathCharacters.hasMatch(path)) {
      return '"$path" is not a safe package-relative path.';
    }
    for (final segment in path.split('/')) {
      if (segment.isEmpty || segment == '.' || segment == '..') {
        return '"$path" is not a safe package-relative path.';
      }
    }
    if (files.containsKey(path)) {
      return 'The file "$path" is already declared.';
    }
    return null;
  }

  String? _mcpNameError(List<PluginMcpServer> servers, String name) {
    if (name.isEmpty) {
      return 'An MCP server name must not be blank.';
    }
    if (servers.any((server) => server.name == name)) {
      return 'The MCP server "$name" is already declared.';
    }
    return null;
  }

  static List<String> _csv(String answer) => answer
      .split(',')
      .map((entry) => entry.trim())
      .where((entry) => entry.isNotEmpty)
      .toList(growable: false);

  // -------------------------------------------------------------------------
  // Outcome

  PluginScaffoldOutcome _outcome(
    PluginScaffoldRequest request,
    PluginScaffoldPlan plan,
    _CollectedComponents collected,
    PluginTargetDescriptor descriptor, {
    String? publication,
  }) {
    final source = collected.source;
    final report = collected.importReport;
    final deferred = _deferredNotes(descriptor);
    return PluginScaffoldOutcome(
      command: 'plugin scaffold',
      outcome: 'planned',
      plan: plan,
      displayContent: request.showContent ? plan.displayContent : null,
      data: <String, Object?>{
        'operation': 'plugin scaffold',
        'target': plan.target.name,
        'destination': plan.destination,
        'planId': plan.planId,
        'dryRun': request.dryRun,
        'reviewed': !request.dryRun,
        'writes': false,
        'manifest': descriptor.manifestPath,
        if (source.mcpServers.isNotEmpty) 'mcpFile': descriptor.mcpFileName,
        'components': <String, Object?>{
          'skills': <String>[for (final skill in source.skills) skill.name],
          'mcpServers': <String>[
            for (final server in source.mcpServers) server.name,
          ],
        },
        'sources': <String, Object?>{
          'decision': collected.decision.name,
          'imports': report == null ? const <Object?>[] : report.toJson(),
        },
        'files': <Object?>[for (final file in plan.files) file.toJson()],
        'remoteSnapshots': <Object?>[
          for (final snapshot in plan.remote) snapshot.toJson(),
        ],
        'publication': ?publication,
        'review': <String>[
          'target: ${plan.target.name}',
          'destination: ${plan.destination}',
          'plan: ${plan.planId}',
          'files: ${plan.files.length}',
          'skills: ${source.skills.isEmpty ? 'none' : source.skills.map((PluginSkill skill) => skill.name).join(', ')}',
          'mcpServers: ${source.mcpServers.isEmpty ? 'none' : source.mcpServers.map((PluginMcpServer server) => server.name).join(', ')}',
        ],
        'deferred': deferred,
      },
      diagnostics: <Map<String, Object?>>[
        <String, Object?>{
          'code': 'PLUGIN_SCAFFOLD_DEFERRED',
          'category': 'advisory',
          'severity': 'info',
          'field': 'capabilities',
          'message': deferred.join(' '),
        },
      ],
    );
  }

  /// The deferred-capability notes reported with every plan (spec sections
  /// 3 and 4.5): harness-exclusive manifest fields, component types beyond
  /// Skills and MCP, and imports are explained, never offered.
  List<String> _deferredNotes(PluginTargetDescriptor descriptor) => <String>[
    if (descriptor.manifestFields.contains('extensions'))
      'Manifest extensions entries are deferred.',
    if (descriptor.harnessExclusiveFields.isNotEmpty)
      'Harness-exclusive manifest fields are deferred: '
          '${descriptor.harnessExclusiveFields.join(', ')}.',
    'Component types beyond Skills and MCP servers — commands, agents, '
        'hooks, rules and other harness-native components — are deferred.',
    'Plugin imports from remote sources are deferred to a later update; '
        'local sources are admitted explicitly.',
    'Hooks output is deferred in every form.',
  ];
}

/// Path characters that are unsafe or uncreatable on a supported platform,
/// mirroring the emitter's package-path rule.
final _unsafePathCharacters = RegExp(r'[<>:"|?*\\\x00-\x1f\x7f]');

/// The collected package core plus the import observation of the run.
final class _CollectedComponents {
  const _CollectedComponents({
    required this.source,
    required this.decision,
    this.importReport,
    this.importObservations = const <PluginImportFileObservation>[],
    this.remoteSnapshots = const <RemoteSnapshotDocument>[],
  });

  /// The authored core handed to the emitter.
  final PluginPackageSource source;

  /// The component decision the operator selected.
  final PluginComponentDecision decision;

  /// The value-free import report, or null for a pure fresh run.
  final PluginImportReport? importReport;

  /// The exact local file observations of every admitted source.
  final List<PluginImportFileObservation> importObservations;

  /// The reviewed remote snapshot manifests the run consumed. The remote
  /// import flow populates this; a local-only run carries none.
  final List<RemoteSnapshotDocument> remoteSnapshots;

  /// The value-free observation folded into the plan identity.
  Map<String, Object?>? get importObservation {
    final report = importReport;
    if (report == null) return null;
    return <String, Object?>{
      'report': report.toJson(),
      'files': <Object?>[
        for (final observation in importObservations) observation.toJson(),
      ],
    };
  }
}

/// The accumulated result of the local import flow.
final class _ImportCollection {
  const _ImportCollection({
    required this.merge,
    required this.report,
    required this.observations,
    required this.remoteSnapshots,
  });

  /// The merged import components for [mergePluginComponents].
  final PluginImportMergeInput merge;

  /// The value-free import report of the run.
  final PluginImportReport report;

  /// The exact local file observations of every admitted source.
  final List<PluginImportFileObservation> observations;

  /// The reviewed remote snapshot manifests admitted by the run. The
  /// remote import flow (#202) populates this; local sources contribute
  /// none.
  final List<RemoteSnapshotDocument> remoteSnapshots;
}

/// Whether the session of the process has a usable terminal.
bool _processHasTerminal() {
  try {
    return stdin.hasTerminal && stdout.hasTerminal;
  } on Object {
    return false;
  }
}
