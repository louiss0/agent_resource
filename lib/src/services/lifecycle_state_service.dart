import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';
import 'package:path/path.dart' as p;

import '../conversion/conversion_evidence.dart';
import '../conversion/derived_prompt.dart';
import '../conversion/route_journal_evidence.dart';
import '../conversion/conversion_restore_evidence.dart';
import '../conversion/installation_path_diff.dart';
import '../conversion/route_recovery_paths.dart';
import '../harness/harness_user_roots.dart';
import '../authoring/authoring_transaction.dart';
import '../installation/installation_plan.dart';
import '../installation/installation_route.dart';
import '../skill_files.dart';
import 'native_link_service.dart';
import 'configuration_publication_service.dart';
import 'route_recovery_service.dart';
import 'skill_lifecycle_service.dart';

part 'lifecycle_canonical.dart';
part 'route_migration_service.dart';

const managementSchemaVersion = 1;

/// The private directories a state root may hold beside its ledger.
const Set<String> _privateStateDirectories = <String>{
  'coordination',
  'conversions',
  'conversion-participants',
  // The private storage of the completed conversion inverse restore. It is
  // evidence of an inverse restore, not an installation ledger.
  conversionRestoreDirectoryName,
  // The private storage of the ordinary authoring authority. It is evidence
  // of an authoring act, not an installation ledger.
  authoringTransactionDirectoryName,
  authoringRecoveryDirectoryName,
  authoringStagingDirectoryName,
  // The protected storage of the retained instruction drafts. It holds
  // private instruction text, not an installation ledger.
  'instruction-drafts',
  'authoring-receipts',
  // The harness-neutral, user-scope storage of named context templates. It
  // holds instruction text, not an installation ledger.
  'context-templates',
};
const maxManagementDocumentBytes = 8 * 1024 * 1024;
const maxManagementDepth = 32;
const maxManagementNodes = 100000;
const maxSkillEntries = 10000;
const maxSkillDepth = 32;
const maxSkillFileBytes = 64 * 1024 * 1024;
const maxSkillAggregateBytes = 256 * 1024 * 1024;
const maxManagementAggregateBytes = 64 * 1024 * 1024;
final _metadataBudgetZone = Object();
final _coordinationZone = Object();

final class _MetadataBudget {
  var bytes = 0;
}

void _chargeManagementBytes(int count, Zone? zone) {
  final budget = zone?[_metadataBudgetZone];
  if (budget is! _MetadataBudget) return;
  budget.bytes += count;
  if (budget.bytes > maxManagementAggregateBytes) {
    throw MambaException(
      'Management metadata exceeds the 64 MiB per-transaction budget.',
      exitCode: 3,
    );
  }
}

enum LifecycleScope { project, user, all }

enum ArtifactKind {
  skillCopy('skill-copy'),
  skillLink('skill-link'),
  skillCanonical('skill-canonical'),
  agentFile('agent-file'),

  /// A tracked Pi prompt template. It exists only for an approved tracked
  /// conversion; there is no generic Pi prompt installation.
  promptTemplate('prompt-template');

  const ArtifactKind(this.wireName);
  final String wireName;
}

enum ModificationStatus {
  unchanged,
  changed,
  missing,
  unableToVerify,
  notVerified,
}

/// The bundled native-root overrides threaded through bounded requests.
///
/// The CLI still exposes one flag per root; requests carry them as one value
/// so adding a root is one declaration instead of a shotgunned constructor
/// change across commands and services.
final class LifecycleRootOverrides {
  const LifecycleRootOverrides({
    this.cwd,
    this.projectRoot,
    this.home,
    this.claudeConfigDir,
    this.codexHome,
    this.piAgentDir,
    this.geminiDir,
    this.stateDir,
  });

  static const empty = LifecycleRootOverrides();

  final String? cwd;
  final String? projectRoot;
  final String? home;
  final String? claudeConfigDir;
  final String? codexHome;
  final String? piAgentDir;
  final String? geminiDir;
  final String? stateDir;

  LifecycleRootOverrides copyWith({
    String? cwd,
    String? projectRoot,
    String? home,
    String? claudeConfigDir,
    String? codexHome,
    String? piAgentDir,
    String? geminiDir,
    String? stateDir,
  }) => LifecycleRootOverrides(
    cwd: cwd ?? this.cwd,
    projectRoot: projectRoot ?? this.projectRoot,
    home: home ?? this.home,
    claudeConfigDir: claudeConfigDir ?? this.claudeConfigDir,
    codexHome: codexHome ?? this.codexHome,
    piAgentDir: piAgentDir ?? this.piAgentDir,
    geminiDir: geminiDir ?? this.geminiDir,
    stateDir: stateDir ?? this.stateDir,
  );
}

/// Captured process and request context. No environment lookup is deferred
/// until after a command has begun an operation.
final class LifecycleOptions {
  const new({
    required this.processWorkingDirectory,
    this.environment = const <String, String>{},
    this.scope = LifecycleScope.project,
    this.cwd,
    this.projectRoot,
    this.home,
    this.claudeConfigDir,
    this.codexHome,
    this.piAgentDir,
    this.geminiDir,
    this.stateDir,
    this.readRoots = const <String>[],
    this.dryRun = false,
    this.approved = false,
  });

  final String processWorkingDirectory;
  final Map<String, String> environment;
  final LifecycleScope scope;
  final String? cwd;
  final String? projectRoot;
  final String? home;
  final String? claudeConfigDir;
  final String? codexHome;
  final String? piAgentDir;
  final String? geminiDir;
  final String? stateDir;
  final List<String> readRoots;
  final bool dryRun;
  final bool approved;

  LifecycleOptions copyWith({
    LifecycleScope? scope,
    String? processWorkingDirectory,
    String? cwd,
    bool clearProjectRoot = false,
    String? geminiDir,
    bool? dryRun,
    bool? approved,
  }) => LifecycleOptions(
    processWorkingDirectory:
        processWorkingDirectory ?? this.processWorkingDirectory,
    environment: environment,
    scope: scope ?? this.scope,
    cwd: cwd ?? this.cwd,
    projectRoot: clearProjectRoot ? null : projectRoot,
    home: home,
    claudeConfigDir: claudeConfigDir,
    codexHome: codexHome,
    piAgentDir: piAgentDir,
    geminiDir: geminiDir ?? this.geminiDir,
    stateDir: stateDir,
    readRoots: readRoots,
    dryRun: dryRun ?? this.dryRun,
    approved: approved ?? this.approved,
  );
}

/// Offers a user-scope context when an implicit project context is invalid.
Future<LifecycleOptions> resolveInteractiveUserScope({
  required LifecycleOptions options,
  required fslib.FileSystem fileSystem,
  required bool interactive,
  required bool scopeExplicit,
  required Future<bool> Function() offerUserScope,
}) async {
  if (!interactive || scopeExplicit) {
    return options;
  }
  try {
    LifecycleContext.resolve(options, fileSystem: fileSystem);
    return options;
  } on MambaException catch (error) {
    var fallback = options.copyWith(
      scope: LifecycleScope.user,
      clearProjectRoot: true,
    );
    try {
      LifecycleContext.resolve(fallback, fileSystem: fileSystem).requireHome();
    } on MambaException {
      final home =
          options.home ??
          options.environment['HOME'] ??
          options.environment['USERPROFILE'];
      final otherPaths = [
        options.claudeConfigDir,
        options.codexHome,
        options.piAgentDir,
        options.geminiDir,
        options.stateDir,
        ...options.readRoots,
      ].whereType<String>();
      if (home == null ||
          !fileSystem.path.isAbsolute(home) ||
          fileSystem.typeSync(home) != FileSystemEntityType.directory ||
          otherPaths.any((path) => !fileSystem.path.isAbsolute(path))) {
        throw MambaException(
          'Cannot resolve project or user context. Supply an existing absolute --home '
          'and absolute user paths, or a valid --cwd and --project-root. ${error.message}',
          exitCode: 4,
        );
      }
      fallback = options.copyWith(
        scope: LifecycleScope.user,
        clearProjectRoot: true,
        processWorkingDirectory: home,
        cwd: home,
      );
      try {
        LifecycleContext.resolve(
          fallback,
          fileSystem: fileSystem,
        ).requireHome();
      } on MambaException {
        throw MambaException(
          'Cannot resolve project or user context. Supply an existing absolute --home '
          'and valid absolute user paths. ${error.message}',
          exitCode: 4,
        );
      }
    }
    if (!await offerUserScope()) {
      throw MambaException('Scope selection cancelled.', exitCode: 7);
    }
    return fallback;
  }
}

final class LifecycleContext implements HarnessUserRoots {
  LifecycleContext._({
    required this.options,
    required this.cwd,
    required this.projectRoot,
    required this.home,
    required this.fs,
  });

  factory LifecycleContext.resolve(
    LifecycleOptions options, {
    fslib.FileSystem fileSystem = const local.LocalFileSystem(),
  }) {
    String existingDirectory(String raw, String base, String label) {
      _rejectTerminalControls(raw);
      if (raw.trim().isEmpty) {
        throw MambaException('The $label path must not be blank.');
      }
      final path = fileSystem.path.normalize(
        fileSystem.path.isAbsolute(raw) ? raw : fileSystem.path.join(base, raw),
      );
      final type = fileSystem.typeSync(path);
      if (type == FileSystemEntityType.notFound) {
        throw MambaException('The $label does not exist: $path');
      }
      if (type != FileSystemEntityType.directory) {
        throw MambaException('The $label is not a directory: $path');
      }
      return path;
    }

    final processCwd = existingDirectory(
      options.processWorkingDirectory,
      options.processWorkingDirectory,
      'process working directory',
    );
    final cwd = existingDirectory(
      options.cwd ?? processCwd,
      processCwd,
      'working directory',
    );
    final projectRoot = _projectRoot(options, cwd, fileSystem);
    final home = options.home == null
        ? null
        : existingDirectory(options.home!, cwd, 'home directory');
    return LifecycleContext._(
      options: options,
      cwd: cwd,
      projectRoot: projectRoot,
      home: home,
      fs: fileSystem,
    );
  }

  final LifecycleOptions options;
  final fslib.FileSystem fs;
  final String cwd;
  final String projectRoot;
  final String? home;

  LifecycleScope get scope => options.scope;
  bool get dryRun => options.dryRun;
  bool get approved => options.approved;

  String resolvePath(String raw) {
    _rejectTerminalControls(raw);
    if (raw.trim().isEmpty) {
      throw MambaException('A filesystem path must not be blank.');
    }
    return fs.path.normalize(
      fs.path.isAbsolute(raw) ? raw : fs.path.join(cwd, raw),
    );
  }

  String requireHome() {
    final explicit = home;
    if (explicit != null) return explicit;
    final value = _environment('HOME') ?? _environment('USERPROFILE');
    if (value == null) {
      throw MambaException(
        'A home directory is required for user scope; supply --home.',
      );
    }
    return _existingDirectory(value, cwd, 'home directory', fs);
  }

  String? _environment(String name) {
    final value = options.environment[name];
    return value == null || value.trim().isEmpty ? null : value;
  }

  @override
  String claudeConfigRoot() => resolvePath(
    options.claudeConfigDir ??
        _environment('CLAUDE_CONFIG_DIR') ??
        fs.path.join(requireHome(), '.claude'),
  );

  @override
  String codexRoot() => resolvePath(
    options.codexHome ??
        _environment('CODEX_HOME') ??
        fs.path.join(requireHome(), '.codex'),
  );

  @override
  String piAgentRoot() => resolvePath(
    options.piAgentDir ??
        _environment('PI_CODING_AGENT_DIR') ??
        fs.path.join(requireHome(), '.pi', 'agent'),
  );

  /// Antigravity's user root, honoring an explicit option, either supported
  /// environment override, or `<home>/.gemini` in that order.
  @override
  String geminiRoot() => resolvePath(
    options.geminiDir ??
        _environment('GEMINI_CONFIG_DIR') ??
        _environment('GEMINI_HOME') ??
        fs.path.join(requireHome(), '.gemini'),
  );

  /// Antigravity's user customization config root below [geminiRoot].
  @override
  String geminiConfigRoot() =>
      fs.path.normalize(fs.path.join(geminiRoot(), 'config'));

  String stateRoot([LifecycleScope? selectedScope]) {
    final selected = selectedScope ?? scope;
    if (selected == LifecycleScope.all) {
      throw MambaException('A mutation must select exactly one scope.');
    }
    if (selected == LifecycleScope.project) {
      return fs.path.normalize(fs.path.join(projectRoot, '.agent-resource'));
    }
    final explicit = options.stateDir;
    if (explicit != null) return resolvePath(explicit);
    if (Platform.isWindows) {
      final local = _environment('LOCALAPPDATA');
      if (local == null) {
        throw MambaException(
          'LOCALAPPDATA is required for user state; supply --state-dir.',
        );
      }
      return fs.path.normalize(fs.path.join(local, 'AgentResource'));
    }
    if (Platform.isMacOS) {
      return fs.path.normalize(
        fs.path.join(
          requireHome(),
          'Library',
          'Application Support',
          'AgentResource',
        ),
      );
    }
    final xdg = _environment('XDG_STATE_HOME');
    if (xdg != null && fs.path.isAbsolute(xdg)) {
      return fs.path.normalize(fs.path.join(xdg, 'agent-resource'));
    }
    return fs.path.normalize(
      fs.path.join(requireHome(), '.local', 'state', 'agent-resource'),
    );
  }

  String claudeSkillsRoot() => scope == LifecycleScope.project
      ? fs.path.join(projectRoot, '.claude', 'skills')
      : fs.path.join(claudeConfigRoot(), 'skills');

  String codexSkillsRoot() => scope == LifecycleScope.project
      ? fs.path.join(projectRoot, '.codex', 'skills')
      : fs.path.join(codexRoot(), 'skills');

  String sharedSkillsRoot() => scope == LifecycleScope.project
      ? fs.path.join(projectRoot, '.agents', 'skills')
      : fs.path.join(requireHome(), '.agents', 'skills');

  String claudeAgentsRoot([String? boundary]) =>
      fs.path.join(boundary ?? projectRoot, '.claude', 'agents');

  String codexAgentsRoot([String? boundary]) =>
      fs.path.join(boundary ?? projectRoot, '.codex', 'agents');

  String piAgentsRoot() => scope == LifecycleScope.project
      ? fs.path.join(projectRoot, '.pi', 'agents')
      : fs.path.join(piAgentRoot(), 'agents');

  String piSkillsRoot() => scope == LifecycleScope.project
      ? fs.path.join(projectRoot, '.pi', 'skills')
      : fs.path.join(piAgentRoot(), 'skills');

  String piSharedAgentsRoot() {
    if (scope != LifecycleScope.project) {
      throw MambaException(
        'Pi shared Agent installation is unsupported at user scope.',
        exitCode: 4,
      );
    }
    return fs.path.join(projectRoot, '.agents', 'agents');
  }

  static String _projectRoot(
    LifecycleOptions options,
    String cwd,
    fslib.FileSystem fs,
  ) {
    final explicit = options.projectRoot;
    if (explicit != null) {
      final root = _existingDirectory(explicit, cwd, 'project root', fs);
      if (!fs.path.equals(root, cwd) && !fs.path.isWithin(root, cwd)) {
        throw MambaException(
          'The project root must contain the working directory.',
        );
      }
      return root;
    }
    var current = cwd;
    for (var step = 0; step < 64; step++) {
      final marker = fs.path.join(current, '.git');
      final type = fs.typeSync(marker, followLinks: false);
      if (type == FileSystemEntityType.file ||
          type == FileSystemEntityType.directory) {
        return current;
      }
      final parent = fs.path.dirname(current);
      if (fs.path.equals(parent, current)) return cwd;
      current = parent;
    }
    throw MambaException(
      'The project boundary search exceeds the 64-step budget.',
      exitCode: 3,
    );
  }

  static String _existingDirectory(
    String raw,
    String base,
    String label,
    fslib.FileSystem fs,
  ) {
    _rejectTerminalControls(raw);
    if (raw.trim().isEmpty) {
      throw MambaException('The $label path must not be blank.');
    }
    final path = fs.path.normalize(
      fs.path.isAbsolute(raw) ? raw : fs.path.join(base, raw),
    );
    final type = fs.typeSync(path);
    if (type == FileSystemEntityType.notFound) {
      throw MambaException('The $label does not exist: $path');
    }
    if (type != FileSystemEntityType.directory) {
      throw MambaException('The $label is not a directory: $path');
    }
    return path;
  }
}

final class LifecycleReplaceInput {
  const new({
    required this.options,
    required this.installationId,
    required this.source,
  });

  final LifecycleOptions options;
  final String installationId;
  final String source;
}

final class LifecycleIdInput {
  const new({required this.options, required this.id});

  final LifecycleOptions options;
  final String id;
}

final class LifecycleResult {
  const new({
    required this.command,
    required this.outcome,
    required this.data,
    this.diagnostics = const <Map<String, Object?>>[],
  });

  final String command;
  final String outcome;
  final Map<String, Object?> data;
  final List<Map<String, Object?>> diagnostics;

  Map<String, Object?> envelope() => <String, Object?>{
    'schemaVersion': 1,
    'command': command,
    'outcome': outcome,
    'data': data,
    'diagnostics': diagnostics,
  };

  String renderText() {
    final buffer = StringBuffer()..writeln('$command: $outcome');
    void render(Object? value, String indent) {
      if (value is Map) {
        for (final entry in value.entries) {
          if (entry.value is Map || entry.value is List) {
            buffer.writeln('$indent${entry.key}:');
            render(entry.value, '$indent  ');
          } else {
            buffer.writeln(
              '$indent${entry.key}: ${_terminalSafe(entry.value)}',
            );
          }
        }
      } else if (value is List) {
        if (value.isEmpty) buffer.writeln('$indent[]');
        for (final item in value) {
          buffer.writeln('$indent-');
          render(item, '$indent  ');
        }
      } else {
        buffer.writeln('$indent${_terminalSafe(value)}');
      }
    }

    render(data, '');
    render(<String, Object?>{'diagnostics': diagnostics}, '');
    return buffer.toString();
  }
}

final class LifecycleCandidate {
  const new({
    required this.name,
    required this.nativeForm,
    this.validatedProfiles = const <String>[],
    this.knownConsumers = const <String>[],
    this.nativeLinkKind,
    this.linkTarget,
    this.targetResolved,
  });

  final String name;
  final String nativeForm;
  final List<String> validatedProfiles;
  final List<String> knownConsumers;
  final String? nativeLinkKind;
  final String? linkTarget;
  final String? targetResolved;
}

/// Native validation and uniqueness supplied by the Skill and Agent slices.
abstract interface class LifecycleResource {
  ArtifactKind get kind;

  void validateAuthority(InstallationRecord record, LifecycleContext context);

  Future<LifecycleCandidate> inspect(
    String path,
    LifecycleContext context, {
    String? expectedName,
    bool restoringBaseline = false,
  });

  Future<void> checkUnique(
    LifecycleContext context,
    String name, {
    required String nativeDestination,
    String? excludeInstallationId,
    String? excludePath,
    Set<String> allowedPaths = const <String>{},
  });
}

final class BaselineEntry {
  const new({
    required this.path,
    required this.type,
    required this.length,
    required this.sha256,
    required this.executable,
    required this.readOnly,
    this.target,
    this.nativeKind,
    this.originalParent,
  });

  factory BaselineEntry.fromJson(Object? value) {
    final map = _object(value, 'baseline entry');
    final entry = BaselineEntry(
      path: _relativePath(_string(map, 'path')),
      type: _enumValue(_string(map, 'type'), const [
        'file',
        'directory',
        'link',
      ]),
      length: _nonNegativeInteger(map, 'length'),
      sha256: _digest(map['sha256']),
      executable: _bool(map, 'executable'),
      readOnly: _bool(map, 'readOnly'),
      target: _nullableString(map, 'target'),
      nativeKind: _nullableString(map, 'nativeKind'),
      originalParent: map['originalParent'] == null
          ? null
          : _absolutePath(_string(map, 'originalParent')),
    );
    if (entry.type == 'link') {
      if (entry.path != '.' ||
          entry.length != 0 ||
          entry.sha256 != null ||
          entry.target == null ||
          entry.nativeKind == null ||
          entry.originalParent == null) {
        throw const FormatException('Invalid linked-entry baseline.');
      }
    } else if (entry.target != null ||
        entry.nativeKind != null ||
        entry.originalParent != null) {
      throw const FormatException('Unexpected link evidence in file baseline.');
    }
    return entry;
  }

  final String path;
  final String type;
  final int length;
  final String? sha256;
  final bool executable;
  final bool readOnly;
  final String? target;
  final String? nativeKind;
  final String? originalParent;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'type': type,
    'length': length,
    'sha256': sha256,
    'executable': executable,
    'readOnly': readOnly,
    if (target != null) 'target': target,
    if (nativeKind != null) 'nativeKind': nativeKind,
    if (originalParent != null) 'originalParent': originalParent,
  };
}

final class ArtifactBaseline {
  const new(this.entries);

  factory ArtifactBaseline.fromJson(Object? value) {
    final list = _list(value, 'baseline');
    return ArtifactBaseline([
      for (final entry in list) BaselineEntry.fromJson(entry),
    ]);
  }

  final List<BaselineEntry> entries;

  String get digest => sha256
      .convert(utf8.encode(jsonEncode([for (final e in entries) e.toJson()])))
      .toString();

  List<Map<String, Object?>> toJson() => [
    for (final entry in entries) entry.toJson(),
  ];
}

/// One derived Prompt template preserved alongside a managed backup. The
/// artifact bytes live inside the backup directory so a later restore can
/// republish the template at its recorded native path.
final class BackupDerivedPrompt {
  const BackupDerivedPrompt({
    required this.path,
    required this.baseline,
    required this.artifactPath,
  });

  factory BackupDerivedPrompt.fromJson(
    Object? value,
    String backupDirectory,
    p.Context path,
  ) {
    final map = _object(value, 'backup derived prompt');
    final artifact = _absolutePath(_string(map, 'artifactPath'));
    final basename = path.basename(artifact);
    if (!path.equals(path.dirname(artifact), backupDirectory) ||
        !RegExp(r'^prompt-\d+\.md$').hasMatch(basename)) {
      throw const FormatException(
        'Backup derived prompt artifact is not manager-owned.',
      );
    }
    return BackupDerivedPrompt(
      path: _absolutePath(_string(map, 'path')),
      baseline: ArtifactBaseline.fromJson(map['baseline']),
      artifactPath: artifact,
    );
  }

  final String path;
  final ArtifactBaseline baseline;
  final String artifactPath;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'baseline': baseline.toJson(),
    'artifactPath': artifactPath,
  };
}

final class BackupRecord {
  const new({
    required this.backupId,
    required this.installationId,
    required this.transactionId,
    required this.kind,
    required this.scope,
    required this.location,
    required this.nativeRoot,
    required this.baseline,
    required this.artifactPath,
    required this.retention,
    this.canonicalRecord,
    this.derivedPrompts = const <BackupDerivedPrompt>[],
  });

  factory BackupRecord.fromJson(Object? value, String state) {
    final map = _object(value, 'backup');
    final backupId = _id(_string(map, 'backupId'), 'bak');
    final kindName = _enumValue(
      _string(map, 'artifactKind'),
      ArtifactKind.values.map((value) => value.wireName).toList(),
    );
    final kind = ArtifactKind.values.firstWhere(
      (value) => value.wireName == kindName,
    );
    final schemaVersion = _integer(map, 'schemaVersion');
    if ((kind == ArtifactKind.skillCanonical && schemaVersion != 2) ||
        (kind != ArtifactKind.skillCanonical && schemaVersion != 1)) {
      throw const FormatException(
        'Unsupported backup schema for artifact kind.',
      );
    }
    if (kind != ArtifactKind.skillCanonical &&
        map.containsKey('canonicalRecord')) {
      throw const FormatException('Unexpected canonical backup evidence.');
    }
    final artifactPath = _absolutePath(_string(map, 'artifactPath'));
    final path = p.posix.isAbsolute(state) ? p.posix : p.context;
    final expectedDirectory = path.join(state, 'backups', backupId);
    if (!path.equals(path.dirname(artifactPath), expectedDirectory) ||
        path.basename(artifactPath) !=
            switch (kind) {
              ArtifactKind.skillCopy ||
              ArtifactKind.skillCanonical => 'artifact',
              ArtifactKind.skillLink => 'artifact-link.json',
              ArtifactKind.agentFile =>
                'artifact${path.extension(_string(map, 'location'))}',
              ArtifactKind.promptTemplate => 'artifact.md',
            }) {
      throw const FormatException('Backup artifact path is not manager-owned.');
    }
    final scopeName = _enumValue(_string(map, 'scope'), const [
      'project',
      'user',
    ]);
    return BackupRecord(
      backupId: backupId,
      installationId: _id(_string(map, 'installationId'), 'ins'),
      transactionId: _id(_string(map, 'transactionId'), 'trx'),
      kind: kind,
      scope: LifecycleScope.values.firstWhere(
        (value) => value.name == scopeName,
      ),
      location: _absolutePath(_string(map, 'location')),
      nativeRoot: _absolutePath(_string(map, 'nativeRoot')),
      baseline: ArtifactBaseline.fromJson(map['baseline']),
      artifactPath: artifactPath,
      retention: _enumValue(_string(map, 'retention'), const [
        'retained',
        'cleaned',
      ]),
      canonicalRecord: kind == ArtifactKind.skillCanonical
          ? InstallationRecord.fromJson(map['canonicalRecord'])
          : null,
      derivedPrompts: map['derivedPrompts'] == null
          ? const <BackupDerivedPrompt>[]
          : [
              for (final value in _list(
                map['derivedPrompts'],
                'backup derived prompts',
              ))
                BackupDerivedPrompt.fromJson(value, expectedDirectory, path),
            ],
    );
  }

  final String backupId;
  final String installationId;
  final String transactionId;
  final ArtifactKind kind;
  final LifecycleScope scope;
  final String location;
  final String nativeRoot;
  final ArtifactBaseline baseline;
  final String artifactPath;
  final String retention;
  final InstallationRecord? canonicalRecord;
  final List<BackupDerivedPrompt> derivedPrompts;

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': kind == ArtifactKind.skillCanonical ? 2 : 1,
    'backupId': backupId,
    'installationId': installationId,
    'transactionId': transactionId,
    'artifactKind': kind.wireName,
    'scope': scope.name,
    'location': location,
    'nativeRoot': nativeRoot,
    'baseline': baseline.toJson(),
    'artifactDigest': baseline.digest,
    'artifactPath': artifactPath,
    'retention': retention,
    if (canonicalRecord != null) 'canonicalRecord': canonicalRecord!.toJson(),
    if (derivedPrompts.isNotEmpty)
      'derivedPrompts': [for (final prompt in derivedPrompts) prompt.toJson()],
  };

  BackupRecord copyWith({String? retention}) => BackupRecord(
    backupId: backupId,
    installationId: installationId,
    transactionId: transactionId,
    kind: kind,
    scope: scope,
    location: location,
    nativeRoot: nativeRoot,
    baseline: baseline,
    artifactPath: artifactPath,
    retention: retention ?? this.retention,
    canonicalRecord: canonicalRecord,
    derivedPrompts: derivedPrompts,
  );
}

final class ExposureRecord {
  const ExposureRecord({
    required this.path,
    required this.target,
    required this.nativeKind,
    required this.baseline,
  });

  factory ExposureRecord.fromJson(Object? value) {
    final map = _object(value, 'canonical exposure');
    return ExposureRecord(
      path: _absolutePath(_string(map, 'path')),
      target: _enumValue(_string(map, 'target'), const [
        'claude',
        'codex',
        'antigravity',
      ]),
      nativeKind: _string(map, 'nativeKind'),
      baseline: ArtifactBaseline.fromJson(map['baseline']),
    );
  }

  final String path;
  final String target;
  final String nativeKind;
  final ArtifactBaseline baseline;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'target': target,
    'nativeKind': nativeKind,
    'baseline': baseline.toJson(),
  };
}

/// One derived Prompt file rewritten inside a parent replacement.
typedef DerivedPromptWrite = ({String path, String content, String nativeRoot});

/// A derived native Prompt template published alongside a managed Skill.
final class DerivedPromptRecord {
  const DerivedPromptRecord({required this.path, required this.baseline});

  factory DerivedPromptRecord.fromJson(Object? value) {
    final map = _object(value, 'derived prompt');
    return DerivedPromptRecord(
      path: _absolutePath(_string(map, 'path')),
      baseline: ArtifactBaseline.fromJson(map['baseline']),
    );
  }

  final String path;
  final ArtifactBaseline baseline;

  Map<String, Object?> toJson() => <String, Object?>{
    'path': path,
    'baseline': baseline.toJson(),
  };
}

final class InstallationRecord {
  const new({
    required this.installationId,
    required this.kind,
    required this.scope,
    required this.nativeDestination,
    required this.nativeForm,
    required this.location,
    required this.nativeRoot,
    required this.name,
    required this.nativeProfile,
    required this.validatedProfiles,
    required this.knownConsumers,
    required this.baseline,
    required this.lifecycle,
    required this.origin,
    required this.backupIds,
    required this.transactionId,
    this.exposures = const <ExposureRecord>[],
    this.derivedPrompts = const <DerivedPromptRecord>[],
    this.installationRoute,
  });

  factory InstallationRecord.fromJson(Object? value) {
    final map = _object(value, 'installation');
    final scope = _enumValue(_string(map, 'scope'), const ['project', 'user']);
    final kind = _enumValue(
      _string(map, 'artifactKind'),
      ArtifactKind.values.map((value) => value.wireName).toList(),
    );
    final canonical = kind == 'skill-canonical';
    if (canonical) {
      if (_integer(map, 'recordSchemaVersion') != 2 ||
          !map.containsKey('exposures')) {
        throw const FormatException(
          'Unsupported canonical installation schema.',
        );
      }
    } else if (map.containsKey('recordSchemaVersion') ||
        map.containsKey('exposures')) {
      throw const FormatException(
        'Unexpected canonical installation evidence.',
      );
    }
    final location = _absolutePath(_string(map, 'location'));
    final nativeRoot = _absolutePath(_string(map, 'nativeRoot'));
    final path = p.posix.isAbsolute(nativeRoot) ? p.posix : p.context;
    if (!path.isWithin(nativeRoot, location)) {
      throw const FormatException('Installation location escapes native root.');
    }
    final route = map.containsKey('installationRoute')
        ? InstallationRoute.fromJson(map['installationRoute'])
        : null;
    if (route != null &&
        (route.scope.name != scope ||
            switch (route.method) {
              InstallationMethod.canonical => kind != 'skill-canonical',
              InstallationMethod.copy => kind != 'skill-copy',
              InstallationMethod.sourceLink => kind != 'skill-link',
            })) {
      throw const FormatException(
        'Installation route does not match its record.',
      );
    }
    return InstallationRecord(
      installationId: _id(_string(map, 'installationId'), 'ins'),
      kind: ArtifactKind.values.firstWhere((value) => value.wireName == kind),
      scope: LifecycleScope.values.firstWhere((value) => value.name == scope),
      nativeDestination: _string(map, 'nativeDestination'),
      nativeForm: _string(map, 'nativeForm'),
      location: location,
      nativeRoot: nativeRoot,
      name: _string(map, 'name'),
      nativeProfile: _nullableString(map, 'nativeProfile'),
      validatedProfiles: _stringList(map['validatedProfiles']),
      knownConsumers: _stringList(map['knownConsumers']),
      baseline: ArtifactBaseline.fromJson(map['baseline']),
      lifecycle: _enumValue(_string(map, 'lifecycle'), const [
        'live',
        'removed',
      ]),
      origin: _object(map['origin'], 'origin'),
      backupIds: [
        for (final id in _stringList(map['backupIds'])) _id(id, 'bak'),
      ],
      transactionId: _nullableId(map['transactionId'], 'trx'),
      installationRoute: route,
      exposures: map['exposures'] == null
          ? const <ExposureRecord>[]
          : [
              for (final exposure in _list(map['exposures'], 'exposures'))
                ExposureRecord.fromJson(exposure),
            ],
      derivedPrompts: map['derivedPrompts'] == null
          ? const <DerivedPromptRecord>[]
          : [
              for (final prompt in _list(
                map['derivedPrompts'],
                'derivedPrompts',
              ))
                DerivedPromptRecord.fromJson(prompt),
            ],
    );
  }

  final String installationId;
  final ArtifactKind kind;
  final LifecycleScope scope;
  final String nativeDestination;
  final String nativeForm;
  final String location;
  final String nativeRoot;
  final String name;
  final String? nativeProfile;
  final List<String> validatedProfiles;
  final List<String> knownConsumers;
  final ArtifactBaseline baseline;
  final String lifecycle;
  final Map<String, Object?> origin;
  final List<String> backupIds;
  final String? transactionId;
  final List<ExposureRecord> exposures;
  final List<DerivedPromptRecord> derivedPrompts;
  final InstallationRoute? installationRoute;

  InstallationRecord copyWith({
    ArtifactKind? kind,
    String? nativeForm,
    ArtifactBaseline? baseline,
    String? lifecycle,
    List<String>? backupIds,
    String? transactionId,
    List<ExposureRecord>? exposures,
    List<DerivedPromptRecord>? derivedPrompts,
    List<String>? knownConsumers,
    List<String>? validatedProfiles,
    Map<String, Object?>? origin,
    InstallationRoute? installationRoute,
    bool clearTransaction = false,
    bool clearInstallationRoute = false,
  }) => InstallationRecord(
    installationId: installationId,
    kind: kind ?? this.kind,
    scope: scope,
    nativeDestination: nativeDestination,
    nativeForm: nativeForm ?? this.nativeForm,
    location: location,
    nativeRoot: nativeRoot,
    name: name,
    nativeProfile: nativeProfile,
    validatedProfiles: validatedProfiles ?? this.validatedProfiles,
    knownConsumers: knownConsumers ?? this.knownConsumers,
    baseline: baseline ?? this.baseline,
    lifecycle: lifecycle ?? this.lifecycle,
    origin: origin ?? this.origin,
    backupIds: backupIds ?? this.backupIds,
    transactionId: clearTransaction
        ? null
        : transactionId ?? this.transactionId,
    exposures: exposures ?? this.exposures,
    derivedPrompts: derivedPrompts ?? this.derivedPrompts,
    installationRoute: clearInstallationRoute
        ? null
        : installationRoute ?? this.installationRoute,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'installationId': installationId,
    'artifactKind': kind.wireName,
    'scope': scope.name,
    'nativeDestination': nativeDestination,
    'nativeForm': nativeForm,
    'location': location,
    'nativeRoot': nativeRoot,
    'name': name,
    'nativeProfile': nativeProfile,
    'validatedProfiles': validatedProfiles,
    'knownConsumers': knownConsumers,
    'baseline': baseline.toJson(),
    'origin': origin,
    'lifecycle': lifecycle,
    'backupIds': backupIds,
    'transactionId': transactionId,
    if (installationRoute != null)
      'installationRoute': installationRoute!.toJson(),
    if (kind == ArtifactKind.skillCanonical) ...<String, Object?>{
      'recordSchemaVersion': 2,
      'exposures': [for (final exposure in exposures) exposure.toJson()],
    },
    if (derivedPrompts.isNotEmpty)
      'derivedPrompts': [for (final prompt in derivedPrompts) prompt.toJson()],
  };
}

/// Narrow filesystem seam used by deterministic failure tests. The default
/// implementation performs only local filesystem operations.
class LifecycleIO {
  const new({this.fs = const local.LocalFileSystem()});

  final fslib.FileSystem fs;

  void before(String operation, String path) {}

  FileSystemEntityType type(String path, {required bool followLinks}) =>
      fs.typeSync(path, followLinks: followLinks);

  List<FileSystemEntity> list(String path) =>
      fs.directory(path).listSync(followLinks: false);

  List<int> read(String path, int maxBytes) {
    before('read', path);
    final file = fs.file(path).openSync();
    try {
      return file.readSync(maxBytes + 1);
    } finally {
      file.closeSync();
    }
  }

  void createDirectory(String path) {
    before('createDirectory', path);
    fs.directory(path).createSync(recursive: true);
  }

  void copyFile(String source, String destination) {
    before('copy', source);
    fs.file(source).copySync(destination);
  }

  void rename(String source, String destination) {
    before('rename', source);
    final type = this.type(source, followLinks: false);
    switch (type) {
      case FileSystemEntityType.file:
        fs.file(source).renameSync(destination);
      case FileSystemEntityType.directory:
        fs.directory(source).renameSync(destination);
      case FileSystemEntityType.link:
        fs.link(source).renameSync(destination);
      default:
        throw FileSystemException('Cannot rename unsupported entry', source);
    }
  }

  void delete(String path) {
    before('delete', path);
    final type = this.type(path, followLinks: false);
    switch (type) {
      case FileSystemEntityType.file:
        fs.file(path).deleteSync();
      case FileSystemEntityType.directory:
        fs.directory(path).deleteSync(recursive: true);
      case FileSystemEntityType.link:
        fs.link(path).deleteSync();
      default:
        throw FileSystemException('Cannot delete unsupported entry', path);
    }
  }

  void deleteEmptyDirectory(String path) {
    before('deleteEmptyDirectory', path);
    fs.directory(path).deleteSync();
  }

  void write(String path, List<int> bytes) {
    before('write', path);
    fs.file(path).writeAsBytesSync(bytes, flush: true);
  }

  String linkKind(String path) => const NativeLinkService().inspectKind(path);

  String readLink(String path) => const NativeLinkService().readTarget(path);

  void createLink(String path, String target) {
    before('createLink', path);
    const NativeLinkService().createDirectoryLink(path, target);
  }
}

interface class LifecycleStateService {
  LifecycleStateService({this.io = const LifecycleIO()});

  final LifecycleIO io;

  /// A new installation identifier.
  String newInstallationId() => _newId('ins');

  /// Makes one management directory private.
  void protectDirectory(String path) => _makePrivate(path);

  /// Writes one protected management document.
  ///
  /// The directory is private and the bounded document is flushed by the IO
  /// seam. Conversion phase changes replace the same document, so this method
  /// deliberately does not depend on platform-specific rename-overwrite
  /// behavior.
  void writeProtectedDocument(String path, List<int> bytes) {
    if (bytes.length > maxManagementDocumentBytes) {
      throw MambaException('Management update exceeds 8 MiB.', exitCode: 3);
    }
    _chargeManagementBytes(bytes.length, Zone.current);
    final directory = io.fs.path.dirname(path);
    io.createDirectory(directory);
    _makePrivate(directory);
    io.write(path, bytes);
  }

  /// Applies one coordinated ownership transition.
  ///
  /// The target installation and the retirement of the source installation
  /// are written in one ledger write per scope, so a partial transition
  /// cannot be observed inside one scope. The transition is refused when the
  /// ledger does not match the recorded evidence: an unknown source, a
  /// source that is not live, a target that already owns another live
  /// installation and an overlapping live location are all refused.
  Future<void> applyCoordinatedTransition({
    required LifecycleContext context,
    required InstallationRecord? target,
    required InstallationRecord? retiredSource,
    LifecycleScope? retiredSourceScope,
  }) async {
    final sourceScope = retiredSourceScope;
    final crossScopeSource =
        sourceScope != null &&
        sourceScope != context.scope &&
        retiredSource != null;
    _applyTransitionToLedger(
      context.stateRoot(),
      target: target,
      retiredSource: crossScopeSource ? null : retiredSource,
    );
    if (crossScopeSource) {
      _applyTransitionToLedger(
        context.stateRoot(sourceScope),
        target: null,
        retiredSource: retiredSource,
      );
    }
  }

  /// Applies one completed-conversion inverse restore to the ledgers.
  ///
  /// The restore reinstates the original installation identity and history and
  /// retires the converted target. A changed target ownership, a missing
  /// ledger or a changed membership is refused; the restore never overwrites
  /// a later edit.
  ///
  /// The transition is idempotent: a resumed restore accepts the exact state
  /// that its own earlier write produced and refuses every other occupant. A
  /// crash after a durable ledger write therefore resumes instead of wedging.
  /// The ledgers of the participating scopes are written one scope at a time,
  /// so a cross-scope restore can be observed half applied and stays guarded
  /// until it is reconciled.
  Future<void> applyConversionRestore({
    required LifecycleContext context,
    required Map<LifecycleScope, InstallationRecord> restored,
    required Map<LifecycleScope, InstallationRecord> retiredTargets,
    required Map<LifecycleScope, InstallationRecord> previous,
    required String restoreId,
  }) async {
    final scopes = <LifecycleScope>{...restored.keys, ...retiredTargets.keys};
    for (final scope in scopes) {
      final state = context.stateRoot(scope);
      final records = _readRecords(state);
      final updated = <InstallationRecord>[...records];
      // The acceptable forms of every touched identity: the reviewed
      // previous state, the exact state that this restore produced, or the
      // intended new state. Every other occupant is refused.
      final acceptable = <String, Set<String>>{};
      final intended = <String, InstallationRecord>{};
      final refusals = <String, String>{};
      final retired = retiredTargets[scope];
      if (retired != null) {
        final removed = retired.copyWith(
          lifecycle: 'removed',
          origin: <String, Object?>{
            ...retired.origin,
            'conversionRestoredBy': restoreId,
          },
        );
        acceptable
            .putIfAbsent(retired.installationId, () => <String>{})
            .add(jsonEncode(retired.toJson()));
        acceptable[retired.installationId]!.add(jsonEncode(removed.toJson()));
        intended[retired.installationId] = removed;
        refusals[retired.installationId] =
            'The converted target ownership changed; the restore is refused.';
      }
      final reinstate = restored[scope];
      if (reinstate != null) {
        acceptable
            .putIfAbsent(reinstate.installationId, () => <String>{})
            .add(jsonEncode(reinstate.toJson()));
        final before = previous[scope];
        if (before != null &&
            before.installationId == reinstate.installationId) {
          acceptable[reinstate.installationId]!.add(
            jsonEncode(before.toJson()),
          );
        }
        intended[reinstate.installationId] = reinstate;
        refusals[reinstate.installationId] =
            'The original ownership changed; the restore is refused.';
      }
      for (final entry in intended.entries) {
        final index = updated.indexWhere(
          (record) => record.installationId == entry.key,
        );
        if (index < 0 ||
            !acceptable[entry.key]!.contains(
              jsonEncode(updated[index].toJson()),
            )) {
          throw MambaException(refusals[entry.key]!, exitCode: 6);
        }
        updated[index] = entry.value;
      }
      final locations = <String>{};
      for (final record in updated) {
        if (record.lifecycle != 'live') continue;
        if (!locations.add(_pathKey(record.location))) {
          throw MambaException(
            'The restore would overlap a live installation.',
            exitCode: 4,
          );
        }
      }
      final path = io.fs.path.join(state, 'installations.json');
      final existing =
          io.type(path, followLinks: false) == FileSystemEntityType.notFound
          ? const <String, Object?>{}
          : _object(_readManagementJson(path), 'installation ledger');
      _writeManagementJson(path, <String, Object?>{
        ...existing,
        'schemaVersion': managementSchemaVersion,
        'installations': [for (final record in updated) record.toJson()],
      });
    }
  }

  void _applyTransitionToLedger(
    String state, {
    required InstallationRecord? target,
    required InstallationRecord? retiredSource,
  }) {
    final records = _readRecords(state);
    final updated = <InstallationRecord>[...records];
    final sameIdentity =
        target != null &&
        retiredSource != null &&
        target.installationId == retiredSource.installationId;
    if (retiredSource != null && !sameIdentity) {
      final index = updated.indexWhere(
        (record) => record.installationId == retiredSource.installationId,
      );
      if (index < 0) {
        throw MambaException(
          'The source installation is not recorded in the selected scope.',
          exitCode: 4,
        );
      }
      if (updated[index].lifecycle != 'live') {
        if (jsonEncode(updated[index].toJson()) ==
            jsonEncode(retiredSource.toJson())) {
          // Forward completion may replay after this scope already committed.
        } else {
          throw MambaException(
            'The source installation is not live in the selected scope.',
            exitCode: 4,
          );
        }
      } else {
        updated[index] = retiredSource;
      }
    }
    if (target != null) {
      final existing = updated.indexWhere(
        (record) => record.installationId == target.installationId,
      );
      if (existing >= 0) {
        if (!sameIdentity &&
            jsonEncode(updated[existing].toJson()) !=
                jsonEncode(target.toJson())) {
          throw MambaException(
            'The target installation identifier is already in use.',
            exitCode: 4,
          );
        }
        updated[existing] = target;
      } else {
        updated.add(target);
      }
    }
    final locations = <String>{};
    for (final record in updated) {
      if (record.lifecycle != 'live') continue;
      if (!locations.add(_pathKey(record.location))) {
        throw MambaException(
          'The coordinated transition would overlap a live installation.',
          exitCode: 4,
        );
      }
    }
    final path = io.fs.path.join(state, 'installations.json');
    final existing =
        io.type(path, followLinks: false) == FileSystemEntityType.notFound
        ? const <String, Object?>{}
        : _object(_readManagementJson(path), 'installation ledger');
    _writeManagementJson(path, <String, Object?>{
      ...existing,
      'schemaVersion': managementSchemaVersion,
      'installations': [for (final record in updated) record.toJson()],
    });
  }

  /// Runs a coordinated operation under the lifecycle lock domain.
  Future<T> runCoordinated<T>({
    required LifecycleContext context,
    required String location,
    required Future<T> Function() body,
  }) => _serialized(context, location, body, coordinated: true);

  /// Keeps a composite legacy mutation and its metadata writes in the same
  /// coordination domain as its nested installation mutations.
  Future<T> runMutation<T>({
    required LifecycleContext context,
    Iterable<String> locations = const [],
    Set<String> installationIds = const {},
    Set<String> packKeys = const {},
    Set<String> excludedAuthoringEvidencePaths = const {},
    Set<String> excludedConfigurationEvidencePaths = const {},
    required Future<T> Function() body,
  }) => _serialized(context, context.stateRoot(), () {
    checkPendingConversions(
      context,
      locations: locations,
      installationIds: installationIds,
      packKeys: packKeys,
      excludedAuthoringEvidencePaths: excludedAuthoringEvidencePaths,
      excludedConfigurationEvidencePaths: excludedConfigurationEvidencePaths,
    );
    return body();
  }, coordinated: true);

  /// Stages a proposed native source on the destination volume only after
  /// private preparation has been established. The source is temporary input
  /// to the ordinary lifecycle transaction, not retained recovery evidence.
  Future<T> withStagedSource<T>({
    required String nativeRoot,
    required String name,
    required List<int> bytes,
    required Future<T> Function(String path) body,
  }) async {
    if (io.fs.path.basename(name) != name || name == '.' || name == '..') {
      throw MambaException('A staged source requires a plain basename.');
    }
    final root = io.fs.path.join(
      io.fs.path.dirname(nativeRoot),
      '.agent-resource-authoring',
    );
    _makePrivate(root);
    final transactionId = _newId('authoring');
    final directory = io.fs.path.join(root, transactionId);
    final path = io.fs.path.join(directory, name);
    io.createDirectory(directory);
    try {
      io.write(path, bytes);
      return await body(path);
    } finally {
      _removeIfPresent(directory);
      try {
        if (io.list(root).isEmpty) {
          io.deleteEmptyDirectory(root);
        }
      } on FileSystemException {
        // Another candidate may be preparing concurrently; never recursively
        // remove shared authoring storage.
      }
    }
  }

  static final _inProcessLocks = <String, Future<void>>{};
  static final _random = Random.secure();

  /// Ensures the native installation ledger exists alongside other management
  /// artifacts, such as parent-unit records created earlier in the same scope.
  void ensureLedger(LifecycleContext context) =>
      _ensureLedger(context.stateRoot());

  Future<LifecycleResult> install({
    required LifecycleResource resource,
    required LifecycleContext context,
    required String source,
    required String location,
    required String nativeRoot,
    required String nativeDestination,
    InstallationRoute? installationRoute,
  }) async {
    final prepared = await _prepareInstall(
      resource,
      context,
      source,
      location,
      nativeRoot,
      nativeDestination,
    );
    if (context.dryRun) {
      return LifecycleResult(
        command: '${_resourceLabel(resource.kind)} install',
        outcome: 'planned',
        data: _planData('install', context, location, prepared.candidate),
      );
    }
    return _serialized(context, location, () async {
      final current = await _prepareInstall(
        resource,
        context,
        source,
        location,
        nativeRoot,
        nativeDestination,
      );
      _blockPendingAcrossScopes(context, location);
      final transactionId = _newId('trx');
      final installationId = _newId('ins');
      final state = context.stateRoot();
      final stage = _stagePath(
        nativeRoot,
        transactionId,
        resource.kind == ArtifactKind.agentFile
            ? io.fs.path.basename(location)
            : current.candidate.name,
      );
      final transactionPath = io.fs.path.join(
        state,
        'transactions',
        '$transactionId.json',
      );
      var published = false;
      var committed = false;
      try {
        _ensureLedger(state);
        _prepareStaging(nativeRoot);
        final linkTarget = _copySource(
          source,
          stage,
          resource.kind,
          linkDestination: location,
        );
        final stagedCandidate = await resource.inspect(
          resource.kind == ArtifactKind.skillLink ? linkTarget! : stage,
          context,
          expectedName: current.candidate.name,
        );
        _sameCandidate(current.candidate, stagedCandidate);
        final baseline = resource.kind == ArtifactKind.skillLink
            ? _linkBaselineFor(location, io.readLink(stage), io.linkKind(stage))
            : _manifest(stage, resource.kind);
        if (resource.kind != ArtifactKind.skillLink &&
            baseline.digest != current.sourceDigest) {
          throw MambaException(
            'The staged output did not preserve the validated source bytes and attributes.',
            exitCode: 4,
          );
        }
        if (_manifest(source, _contentKind(resource.kind)).digest !=
            current.sourceDigest) {
          throw MambaException(
            'The source changed during installation.',
            exitCode: 4,
          );
        }
        await resource.checkUnique(
          context,
          current.candidate.name,
          nativeDestination: nativeDestination,
        );
        _requireAbsent(location);
        final record = InstallationRecord(
          installationId: installationId,
          kind: resource.kind,
          scope: context.scope,
          nativeDestination: nativeDestination,
          nativeForm: current.candidate.nativeForm,
          location: location,
          nativeRoot: nativeRoot,
          name: current.candidate.name,
          nativeProfile: current.candidate.validatedProfiles.length == 1
              ? current.candidate.validatedProfiles.single
              : null,
          validatedProfiles: current.candidate.validatedProfiles,
          knownConsumers: current.candidate.knownConsumers,
          baseline: baseline,
          lifecycle: 'live',
          origin: const <String, Object?>{'status': 'unknown'},
          installationRoute: installationRoute,
          backupIds: const <String>[],
          transactionId: null,
        );
        _writeTransaction(transactionPath, <String, Object?>{
          'schemaVersion': 1,
          'transactionId': transactionId,
          'installationId': installationId,
          'operation': 'install',
          'artifactKind': resource.kind.wireName,
          'scope': context.scope.name,
          'location': location,
          'nativeRoot': nativeRoot,
          'sourceDigest': current.sourceDigest,
          'newBaseline': baseline.toJson(),
          'newRecord': record.toJson(),
          'phase': 'prepared',
          'stagedPath': stage,
          'quarantinePath': _quarantinePath(
            nativeRoot,
            transactionId,
            location,
          ),
        });
        io.createDirectory(io.fs.path.dirname(location));
        _requireAbsent(location);
        io.rename(stage, location);
        published = true;
        _writeTransaction(transactionPath, <String, Object?>{
          ..._readTransaction(transactionPath),
          'phase': 'published',
        });
        _verifyBaseline(location, baseline, resource.kind);
        _commitRecords(state, [record], const <String, Object?>{});
        committed = true;
        _writeTransaction(transactionPath, <String, Object?>{
          ..._readTransaction(transactionPath),
          'installationId': installationId,
          'phase': 'committed',
        });
        _removeIfPresent(io.fs.path.dirname(stage));
        return LifecycleResult(
          command: '${_resourceLabel(resource.kind)} install',
          outcome: 'installed',
          data: <String, Object?>{
            'installationId': installationId,
            'transactionId': transactionId,
            'location': location,
            'scope': context.scope.name,
            'nativeDestination': nativeDestination,
            'modification': 'unchanged',
            'backupRetained': false,
          },
        );
      } catch (error) {
        if (committed) {
          throw MambaException(
            'Installation committed but required cleanup or terminal journaling '
            'is pending; transaction $transactionId, evidence $transactionPath. $error',
            exitCode: 6,
          );
        }
        if (published) {
          final restored = _restoreFailedInstall(
            location,
            stage,
            transactionPath,
          );
          if (restored) {
            throw MambaException(
              'Installation failed and the original absent state was restored; '
              'transaction $transactionId. $error',
              exitCode: 5,
            );
          }
          throw MambaException(
            'Installation requires recovery; transaction $transactionId, '
            'evidence $transactionPath. $error',
            exitCode: 6,
          );
        }
        if (error is MambaException) rethrow;
        throw MambaException(
          'Installation failed before publication; protected preparation '
          'evidence $transactionPath. $error',
          exitCode: 1,
        );
      }
    });
  }

  /// Publishes one reviewed resource and all of its requested targets as a
  /// single recovery unit. Planning is performed by resource workflows; this
  /// authority revalidates observations, stages entries, journals intent,
  /// commits records, and performs evidence-backed rollback.
  Future<ResourceUnitPublicationResult> installResourceUnit({
    required LifecycleResource resource,
    required LifecycleContext context,
    required InstallationUnitPlan unit,
  }) async {
    final creating = unit.entries
        .where(
          (entry) =>
              entry.kind != InstallationEntryKind.consumer &&
              entry.action != InstallationEntryAction.unchanged,
        )
        .toList();
    final recordsConsumer = unit.entries.any(
      (entry) =>
          entry.kind == InstallationEntryKind.consumer &&
          entry.action != InstallationEntryAction.unchanged,
    );
    final primary = unit.entries.first.path;
    return _serialized(context, primary, () async {
      final state = context.stateRoot();
      final transactionId = _newId('trx');
      final transactionPath = io.fs.path.join(
        state,
        'transactions',
        '$transactionId.json',
      );
      _blockPendingAcrossScopes(context, primary);
      // One unit publishes several native paths. A pending transaction reserves
      // every one of them, not only the primary entry.
      checkPendingConversions(
        context,
        locations: [for (final entry in unit.entries) entry.path],
      );
      final candidate = await resource.inspect(unit.sourcePath, context);
      if (candidate.name != unit.nativeName ||
          _manifest(unit.sourcePath, _contentKind(resource.kind)).digest !=
              unit.sourceDigest) {
        throw MambaException(
          'The reviewed source observations changed before ${unit.resourceId} was written.',
          exitCode: 4,
        );
      }
      final allowedPaths = <String>{
        for (final entry in unit.entries) entry.path,
      };
      await resource.checkUnique(
        context,
        candidate.name,
        nativeDestination:
            (creating.isEmpty ? unit.entries.first : creating.first)
                .nativeDestination ??
            'shared',
        allowedPaths: allowedPaths,
      );
      _ensureLedger(state);
      final existingByPath = <String, InstallationRecord>{};
      void verifyUnchangedEntry(InstallationEntryPlan entry) {
        final existing = existingByPath[entry.path];
        if (existing == null &&
            unit.method == InstallationMethod.canonical &&
            entry.kind == InstallationEntryKind.link) {
          final owners = _readRecords(state).where(
            (record) =>
                record.kind == ArtifactKind.skillCanonical &&
                record.lifecycle == 'live' &&
                record.exposures.any(
                  (exposure) => io.fs.path.equals(exposure.path, entry.path),
                ),
          );
          if (owners.length == 1) {
            final exposure = owners.single.exposures.singleWhere(
              (item) => io.fs.path.equals(item.path, entry.path),
            );
            if ((entry.observedDigest != null &&
                    exposure.baseline.digest != entry.observedDigest) ||
                (entry.target != null && exposure.target != entry.target) ||
                !verifyExposure(exposure)) {
              throw MambaException(
                'The reviewed canonical exposure changed before publication: ${entry.path}',
                exitCode: 4,
              );
            }
            return;
          }
        }
        if (existing == null || existing.lifecycle != 'live') {
          throw MambaException(
            'The reviewed managed installation is no longer live: ${entry.path}',
            exitCode: 4,
          );
        }
        if (entry.observedDigest != null &&
            existing.baseline.digest != entry.observedDigest) {
          throw MambaException(
            'The reviewed managed baseline changed before publication: ${entry.path}',
            exitCode: 4,
          );
        }
        if (existing.kind == ArtifactKind.skillCanonical) {
          _requireCanonicalUnchanged(existing);
        } else {
          _requireUnchanged(existing);
        }
      }

      for (final entry in unit.entries) {
        final existing = _findRecord(
          state,
          location: entry.path,
          liveOnly: true,
        );
        if (existing != null) existingByPath[entry.path] = existing;
        if (entry.action == InstallationEntryAction.unchanged &&
            entry.kind != InstallationEntryKind.consumer) {
          verifyUnchangedEntry(entry);
        }
      }
      if (creating.isEmpty && !recordsConsumer) {
        return ResourceUnitPublicationResult(
          status: InstallationUnitStatus.unchanged,
          installationIds: unit.installationIds,
          transactionId: '',
        );
      }
      final canonicalEntry = unit.method == InstallationMethod.canonical
          ? unit.entries.firstWhere(
              (entry) => entry.kind == InstallationEntryKind.content,
            )
          : null;
      final existingCanonical = canonicalEntry == null
          ? null
          : existingByPath[canonicalEntry.path];
      final staged = <int, String>{};
      final baselines = <int, ArtifactBaseline>{};
      final kinds = <int, ArtifactKind>{};
      final published = <int>[];
      final newRecords = <InstallationRecord>[];
      final installationIds = <String>[];
      var commitAttempted = false;
      var committed = false;
      var intentWritten = false;
      final stagingRoots = <String>{};
      try {
        _ensureLedger(state);
        for (var index = 0; index < unit.entries.length; index++) {
          final entry = unit.entries[index];
          if (entry.kind == InstallationEntryKind.consumer ||
              entry.action == InstallationEntryAction.unchanged) {
            continue;
          }
          final kind = _ownedArtifactKind(entry.artifactKind);
          final nativeRoot = entry.nativeRoot;
          if (nativeRoot == null) {
            throw StateError('A published entry requires a native root.');
          }
          _requireSafePath(
            entry.path,
            nativeRoot,
            allowFinalLink: kind == ArtifactKind.skillLink,
          );
          _requireSourceDistinct(
            unit.sourcePath,
            entry.path,
            nativeRoot,
            state,
          );
          _requireAbsent(entry.path);
          final stage = _stagePath(
            nativeRoot,
            transactionId,
            '$index-${io.fs.path.basename(entry.path)}',
          );
          stagingRoots.add(io.fs.path.dirname(stage));
          _prepareStaging(nativeRoot);
          final linkSource =
              unit.method == InstallationMethod.canonical &&
                  kind == ArtifactKind.skillLink
              ? canonicalEntry!.path
              : unit.sourcePath;
          if (kind == ArtifactKind.promptTemplate) {
            final content = entry.content;
            if (content == null) {
              throw StateError('A template entry requires rendered content.');
            }
            io.createDirectory(io.fs.path.dirname(stage));
            io.fs.file(stage).writeAsStringSync(content);
          } else if (unit.method == InstallationMethod.canonical &&
              kind == ArtifactKind.skillLink) {
            io.createDirectory(io.fs.path.dirname(stage));
            io.createLink(stage, linkSource);
          } else {
            _copySource(linkSource, stage, kind, linkDestination: entry.path);
          }
          final baseline = kind == ArtifactKind.skillLink
              ? _linkBaselineFor(
                  entry.path,
                  io.readLink(stage),
                  io.linkKind(stage),
                )
              : _manifest(stage, kind);
          if (kind != ArtifactKind.skillLink &&
              (kind == ArtifactKind.skillCopy ||
                  kind == ArtifactKind.skillCanonical ||
                  kind == ArtifactKind.agentFile) &&
              _manifest(unit.sourcePath, _contentKind(resource.kind)).digest !=
                  unit.sourceDigest) {
            throw MambaException(
              'The source changed while ${unit.resourceId} was staged.',
              exitCode: 4,
            );
          }
          staged[index] = stage;
          baselines[index] = baseline;
          kinds[index] = kind;
        }

        String? canonicalId;
        ArtifactBaseline? canonicalBaseline;
        if (canonicalEntry != null) {
          final contentIndex = unit.entries.indexOf(canonicalEntry);
          canonicalBaseline =
              canonicalEntry.action == InstallationEntryAction.unchanged
              ? existingCanonical!.baseline
              : baselines[contentIndex];
          canonicalId = existingCanonical?.installationId ?? _newId('ins');
          installationIds.add(canonicalId);
        }
        final derivedPrompts = <DerivedPromptRecord>[];
        for (var index = 0; index < unit.entries.length; index++) {
          final entry = unit.entries[index];
          if (entry.kind == InstallationEntryKind.consumer) continue;
          if (entry.kind == InstallationEntryKind.template) {
            final baseline = entry.action == InstallationEntryAction.unchanged
                ? [
                    for (final existing in existingByPath.values)
                      for (final prompt in existing.derivedPrompts)
                        if (io.fs.path.equals(prompt.path, entry.path))
                          prompt.baseline,
                  ].single
                : baselines[index]!;
            derivedPrompts.add(
              DerivedPromptRecord(path: entry.path, baseline: baseline),
            );
            continue;
          }
          if (unit.method == InstallationMethod.canonical &&
              entry.kind == InstallationEntryKind.content) {
            continue;
          }
          if (unit.method == InstallationMethod.canonical &&
              entry.kind == InstallationEntryKind.link) {
            continue;
          }
          final existing = existingByPath[entry.path];
          final id = existing?.installationId ?? _newId('ins');
          installationIds.add(id);
          final baseline = entry.action == InstallationEntryAction.unchanged
              ? existing!.baseline
              : baselines[index]!;
          final kind = entry.action == InstallationEntryAction.unchanged
              ? existing!.kind
              : kinds[index]!;
          newRecords.add(
            InstallationRecord(
              installationId: id,
              kind: kind,
              scope: context.scope,
              nativeDestination: entry.nativeDestination ?? 'shared',
              nativeForm: kind == ArtifactKind.agentFile
                  ? candidate.nativeForm
                  : kind.wireName,
              location: entry.path,
              nativeRoot: entry.nativeRoot ?? existing!.nativeRoot,
              name: candidate.name,
              nativeProfile: resource.kind == ArtifactKind.agentFile
                  ? candidate.validatedProfiles.single
                  : null,
              validatedProfiles: <String>[?entry.target],
              knownConsumers: <String>[?entry.target],
              baseline: baseline,
              lifecycle: 'live',
              origin: unit.origin,
              installationRoute: unit.installationRoute,
              backupIds: existing?.backupIds ?? const <String>[],
              transactionId: null,
            ),
          );
        }
        if (canonicalEntry != null) {
          final exposures = <ExposureRecord>[...?existingCanonical?.exposures];
          for (var index = 0; index < unit.entries.length; index++) {
            final entry = unit.entries[index];
            if (entry.kind != InstallationEntryKind.link ||
                entry.action == InstallationEntryAction.unchanged) {
              continue;
            }
            final baseline = baselines[index]!;
            final link = baseline.entries.single;
            if (exposures.any(
              (exposure) => io.fs.path.equals(exposure.path, entry.path),
            )) {
              continue;
            }
            exposures.add(
              ExposureRecord(
                path: entry.path,
                target: entry.target!,
                nativeKind: link.nativeKind!,
                baseline: baseline,
              ),
            );
          }
          final targets = <String>{
            ...?existingCanonical?.knownConsumers,
            for (final entry in unit.entries)
              if (entry.kind != InstallationEntryKind.template) ?entry.target,
          }.toList()..sort();
          newRecords.add(
            InstallationRecord(
              installationId: canonicalId!,
              kind: ArtifactKind.skillCanonical,
              scope: context.scope,
              nativeDestination: 'canonical',
              nativeForm: 'skill-canonical',
              location: canonicalEntry.path,
              nativeRoot: canonicalEntry.nativeRoot!,
              name: candidate.name,
              nativeProfile: null,
              validatedProfiles: targets,
              knownConsumers: targets,
              baseline: canonicalBaseline!,
              lifecycle: 'live',
              origin:
                  existingCanonical != null &&
                      canonicalEntry.action == InstallationEntryAction.unchanged
                  ? existingCanonical.origin
                  : unit.origin,
              backupIds: existingCanonical?.backupIds ?? const <String>[],
              installationRoute: unit.installationRoute?.withTargets(
                (<InstallationRouteTarget>{
                  ...?existingCanonical?.installationRoute?.targets,
                  for (final consumer
                      in existingCanonical?.knownConsumers ?? const <String>[])
                    InstallationRouteTarget.values.byName(consumer),
                  ...?unit.installationRoute?.targets,
                }.toList()..sort((a, b) => a.name.compareTo(b.name))),
              ),
              transactionId: null,
              exposures: List<ExposureRecord>.unmodifiable(exposures),
            ),
          );
        }
        if (derivedPrompts.isNotEmpty) {
          if (newRecords.isEmpty) {
            throw StateError('A derived Prompt requires a parent record.');
          }
          newRecords[0] = newRecords.first.copyWith(
            derivedPrompts: derivedPrompts,
          );
        }
        _writeTransaction(transactionPath, <String, Object?>{
          'schemaVersion': 2,
          'transactionId': transactionId,
          'installationId': installationIds.first,
          'operation': 'resource-unit-install',
          'artifactKind': resource.kind.wireName,
          'scope': context.scope.name,
          'location': primary,
          'nativeRoot': (creating.isEmpty ? unit.entries.first : creating.first)
              .nativeRoot,
          'resourceId': unit.resourceId,
          'sourceDigest': unit.sourceDigest,
          'origin': unit.origin,
          'entries': [
            for (var index = 0; index < unit.entries.length; index++)
              if (staged.containsKey(index))
                <String, Object?>{
                  'index': index,
                  'location': unit.entries[index].path,
                  'nativeRoot': unit.entries[index].nativeRoot,
                  'artifactKind': kinds[index]!.wireName,
                  'newBaseline': baselines[index]!.toJson(),
                  'stagedPath': staged[index],
                },
          ],
          'oldRecords': [
            for (final record in existingByPath.values) record.toJson(),
          ],
          'newRecords': [for (final record in newRecords) record.toJson()],
          'publishedIndices': const <int>[],
          'phase': 'prepared',
        });
        intentWritten = true;
        for (final index in staged.keys) {
          final entry = unit.entries[index];
          _requireAbsent(entry.path);
          io.createDirectory(io.fs.path.dirname(entry.path));
          _requireAbsent(entry.path);
          io.rename(staged[index]!, entry.path);
          published.add(index);
          _writeTransaction(transactionPath, <String, Object?>{
            ..._readTransaction(transactionPath),
            'publishedIndices': published,
            'phase': 'published',
          });
          _verifyBaseline(entry.path, baselines[index]!, kinds[index]!);
        }
        for (final entry in unit.entries.where(
          (entry) =>
              entry.action == InstallationEntryAction.unchanged &&
              entry.kind != InstallationEntryKind.consumer,
        )) {
          verifyUnchangedEntry(entry);
        }
        commitAttempted = true;
        _commitRecords(state, newRecords, const <String, Object?>{});
        committed = true;
        _writeTransaction(transactionPath, <String, Object?>{
          ..._readTransaction(transactionPath),
          'phase': 'committedCleanupPending',
        });
        for (final root in stagingRoots) {
          _removeIfPresent(root);
        }
        _writeTransaction(transactionPath, <String, Object?>{
          ..._readTransaction(transactionPath),
          'phase': 'committed',
        });
        return ResourceUnitPublicationResult(
          status: InstallationUnitStatus.installed,
          installationIds: List<String>.unmodifiable(installationIds),
          transactionId: transactionId,
        );
      } on Exception catch (error) {
        if (!intentWritten) {
          if (error is MambaException) rethrow;
          throw MambaException(
            '${unit.resourceId} failed before its transaction intent was written: $error',
          );
        }
        if (commitAttempted && !committed) {
          final oldRecords = existingByPath.values.toList();
          late final bool oldState;
          late final bool newState;
          try {
            oldState = _coordinatedRecordsMatch(
              state,
              oldRecords,
              newRecords,
              committed: false,
            );
            newState = _coordinatedRecordsMatch(
              state,
              oldRecords,
              newRecords,
              committed: true,
            );
          } on Exception catch (readError) {
            throw MambaException(
              '${unit.resourceId} could not verify committed management state; '
              'transaction $transactionId, evidence $transactionPath. $readError',
              exitCode: 6,
            );
          }
          if (newState) {
            committed = true;
          } else if (!oldState) {
            throw MambaException(
              '${unit.resourceId} has uncertain committed management state; '
              'transaction $transactionId, evidence $transactionPath. $error',
              exitCode: 6,
            );
          }
        }
        if (committed) {
          throw MambaException(
            '${unit.resourceId} has uncertain committed management state or '
            'required cleanup pending; transaction $transactionId, evidence '
            '$transactionPath. $error',
            exitCode: 6,
          );
        }
        var restored = true;
        for (final index in published.reversed) {
          final entry = unit.entries[index];
          try {
            _verifyBaseline(entry.path, baselines[index]!, kinds[index]!);
            final quarantine = _quarantinePath(
              entry.nativeRoot!,
              transactionId,
              entry.path,
            );
            _requireAbsent(quarantine);
            io.createDirectory(io.fs.path.dirname(quarantine));
            io.rename(entry.path, quarantine);
          } on Exception {
            restored = false;
          }
        }
        if (restored) {
          try {
            _writeTransaction(transactionPath, <String, Object?>{
              ..._readTransaction(transactionPath),
              'phase': 'failedRestored',
            });
          } on Exception catch (journalError) {
            throw MambaException(
              '${unit.resourceId} was physically restored, but its terminal '
              'recovery evidence could not be written; transaction '
              '$transactionId, evidence $transactionPath. $journalError',
              exitCode: 6,
            );
          }
          throw MambaException(
            '${unit.resourceId} failed and its prior state was restored; '
            'transaction $transactionId. $error',
            exitCode: 5,
          );
        }
        throw MambaException(
          '${unit.resourceId} requires recovery; transaction $transactionId, '
          'evidence $transactionPath. $error',
          exitCode: 6,
        );
      }
    });
  }

  Future<LifecycleResult> adopt({
    required LifecycleResource resource,
    required LifecycleContext context,
    required String location,
    required String nativeRoot,
    required String nativeDestination,
  }) async {
    final candidate = await resource.inspect(location, context);
    final baseline = _manifest(location, resource.kind);
    await resource.checkUnique(
      context,
      candidate.name,
      nativeDestination: nativeDestination,
      excludePath: location,
    );
    final state = context.stateRoot();
    final existing = _findRecord(state, location: location);
    if (existing == null) {
      _refuseCrossScopeOwnership(context, location);
    }
    if (existing != null) {
      if (existing.kind == resource.kind &&
          existing.lifecycle == 'live' &&
          existing.baseline.digest == baseline.digest) {
        return LifecycleResult(
          command: '${_resourceLabel(resource.kind)} adopt',
          outcome: 'alreadyManaged',
          data: <String, Object?>{
            'installationId': existing.installationId,
            'location': location,
            'baselineReused': true,
          },
        );
      }
      throw MambaException(
        'The existing managed record is drifted or ambiguous; adoption cannot reset it.',
        exitCode: 4,
      );
    }
    if (context.dryRun) {
      return LifecycleResult(
        command: '${_resourceLabel(resource.kind)} adopt',
        outcome: 'planned',
        data: _planData('adopt', context, location, candidate),
      );
    }
    return _serialized(context, location, () async {
      _ensureLedger(state);
      final rechecked = await resource.inspect(location, context);
      _sameCandidate(candidate, rechecked);
      final currentBaseline = _manifest(location, resource.kind);
      if (currentBaseline.digest != baseline.digest) {
        throw MambaException(
          'The candidate changed during adoption.',
          exitCode: 4,
        );
      }
      await resource.checkUnique(
        context,
        candidate.name,
        nativeDestination: nativeDestination,
        excludePath: location,
      );
      _blockPendingAcrossScopes(context, location);
      _refuseCrossScopeOwnership(context, location);
      if (_findRecord(state, location: location) != null) {
        throw MambaException(
          'The candidate became managed during adoption.',
          exitCode: 4,
        );
      }
      final installationId = _newId('ins');
      final transactionId = _newId('trx');
      final transactionPath = io.fs.path.join(
        state,
        'transactions',
        '$transactionId.json',
      );
      final record = InstallationRecord(
        installationId: installationId,
        kind: resource.kind,
        scope: context.scope,
        nativeDestination: nativeDestination,
        nativeForm: candidate.nativeForm,
        location: location,
        nativeRoot: nativeRoot,
        name: candidate.name,
        nativeProfile: candidate.validatedProfiles.length == 1
            ? candidate.validatedProfiles.single
            : null,
        validatedProfiles: candidate.validatedProfiles,
        knownConsumers: candidate.knownConsumers,
        baseline: currentBaseline,
        lifecycle: 'live',
        origin: const <String, Object?>{'status': 'unknown'},
        backupIds: const <String>[],
        transactionId: null,
      );
      _writeTransaction(transactionPath, <String, Object?>{
        'schemaVersion': 1,
        'transactionId': transactionId,
        'installationId': installationId,
        'operation': 'adopt',
        'artifactKind': resource.kind.wireName,
        'scope': context.scope.name,
        'location': location,
        'nativeRoot': nativeRoot,
        'newBaseline': currentBaseline.toJson(),
        'newRecord': record.toJson(),
        'phase': 'prepared',
      });
      var committed = false;
      try {
        _commitRecords(state, [record], const <String, Object?>{});
        committed = true;
        _writeTransaction(transactionPath, <String, Object?>{
          ..._readTransaction(transactionPath),
          'phase': 'committed',
        });
      } catch (error) {
        throw MambaException(
          committed
              ? 'Adoption committed but terminal journaling is pending; '
                    'transaction $transactionId, evidence $transactionPath. $error'
              : 'Adoption failed before committing management state; '
                    'evidence $transactionPath. $error',
          exitCode: committed ? 6 : 1,
        );
      }
      return LifecycleResult(
        command: '${_resourceLabel(resource.kind)} adopt',
        outcome: 'adopted',
        data: <String, Object?>{
          'installationId': installationId,
          'transactionId': transactionId,
          'location': location,
          'scope': context.scope.name,
          'nativeDestination': nativeDestination,
          'modification': 'unchanged',
        },
      );
    });
  }

  Future<LifecycleResult> replace({
    required LifecycleResource resource,
    required LifecycleContext context,
    required String installationId,
    required String source,
    Map<String, Object?>? origin,
    InstallationRoute? installationRoute,
    bool allowModified = false,
    Set<String> allowedPaths = const <String>{},
    InstallationRecord? expectedRecord,
    List<DerivedPromptWrite> derivedWrites = const <DerivedPromptWrite>[],
  }) async {
    var initial = recordById(context, installationId);
    if (expectedRecord != null &&
        jsonEncode(initial.toJson()) != jsonEncode(expectedRecord.toJson())) {
      throw MambaException(
        'The reviewed installation record changed before replacement.',
        exitCode: 4,
      );
    }
    _requireReplacementResource(initial, resource, context);
    final recordedBaseline = initial.baseline;
    if (allowModified) {
      initial = initial.copyWith(
        baseline: _manifest(initial.location, initial.kind),
      );
    }
    void requireObserved(InstallationRecord record) {
      if (allowModified) {
        if (_manifest(record.location, record.kind).digest !=
            record.baseline.digest) {
          throw MambaException(
            'The reviewed local edits changed before replacement: ${record.location}',
            exitCode: 4,
          );
        }
      } else {
        _requireUnchanged(record);
      }
    }

    requireObserved(initial);
    final candidate = await resource.inspect(
      source,
      context,
      expectedName: initial.name,
    );
    if (candidate.nativeForm != initial.nativeForm &&
        initial.kind == resource.kind) {
      throw MambaException(
        'Replacement cannot change the native form without an explicit mode change.',
        exitCode: 4,
      );
    }
    if (initial.kind != resource.kind &&
        (initial.kind == ArtifactKind.agentFile ||
            resource.kind == ArtifactKind.agentFile)) {
      throw MambaException(
        'Agent replacement cannot change artifact kind.',
        exitCode: 4,
      );
    }
    await resource.checkUnique(
      context,
      candidate.name,
      nativeDestination: initial.nativeDestination,
      excludeInstallationId: installationId,
      excludePath: initial.location,
      allowedPaths: allowedPaths,
    );
    if (context.dryRun) {
      return LifecycleResult(
        command: '${_resourceLabel(resource.kind)} replace',
        outcome: 'planned',
        data: <String, Object?>{
          ..._planData('replace', context, initial.location, candidate),
          'installationId': installationId,
          'modification': 'unchanged',
          'backupExpected': true,
        },
      );
    }
    _requireApproval(context, 'replacement');
    final state = context.stateRoot();
    return _serialized(context, initial.location, () async {
      var record = recordById(context, installationId);
      if (expectedRecord != null &&
          jsonEncode(record.toJson()) != jsonEncode(expectedRecord.toJson())) {
        throw MambaException(
          'The reviewed installation record changed before replacement.',
          exitCode: 4,
        );
      }
      if (record.baseline.digest != recordedBaseline.digest) {
        throw MambaException(
          'The managed baseline changed before replacement.',
          exitCode: 4,
        );
      }
      if (allowModified) {
        record = record.copyWith(
          baseline: _manifest(record.location, record.kind),
        );
      }
      requireObserved(record);
      final rechecked = await resource.inspect(
        source,
        context,
        expectedName: record.name,
      );
      _sameCandidate(candidate, rechecked);
      final sourceDigest = _manifest(
        source,
        _contentKind(resource.kind),
      ).digest;
      await resource.checkUnique(
        context,
        record.name,
        nativeDestination: record.nativeDestination,
        excludeInstallationId: installationId,
        excludePath: record.location,
        allowedPaths: allowedPaths,
      );
      _blockPendingAcrossScopes(context, record.location);
      final transactionId = _newId('trx');
      final stage = _stagePath(
        record.nativeRoot,
        transactionId,
        resource.kind == ArtifactKind.agentFile
            ? io.fs.path.basename(record.location)
            : record.name,
      );
      final transactionPath = io.fs.path.join(
        state,
        'transactions',
        '$transactionId.json',
      );
      final quarantine = _quarantinePath(
        record.nativeRoot,
        transactionId,
        record.location,
      );
      var unpublished = false;
      var published = false;
      var committed = false;
      String? backupId;
      final promptQuarantines = <({String live, String quarantine})>[];
      try {
        _prepareStaging(record.nativeRoot);
        final linkTarget = _copySource(
          source,
          stage,
          resource.kind,
          linkDestination: record.location,
        );
        final stagedCandidate = await resource.inspect(
          resource.kind == ArtifactKind.skillLink ? linkTarget! : stage,
          context,
          expectedName: record.name,
        );
        _sameCandidate(rechecked, stagedCandidate);
        final newBaseline = resource.kind == ArtifactKind.skillLink
            ? _linkBaselineFor(
                record.location,
                io.readLink(stage),
                io.linkKind(stage),
              )
            : _manifest(stage, resource.kind);
        if (resource.kind != ArtifactKind.skillLink &&
            newBaseline.digest != sourceDigest) {
          throw MambaException(
            'The staged replacement did not preserve source bytes and attributes.',
            exitCode: 4,
          );
        }
        if (_manifest(source, _contentKind(resource.kind)).digest !=
            sourceDigest) {
          throw MambaException(
            'The source changed during replacement.',
            exitCode: 4,
          );
        }
        requireObserved(record);
        final backup = _createBackup(state, record, transactionId);
        backupId = backup.backupId;
        _writeTransaction(transactionPath, <String, Object?>{
          'schemaVersion': 1,
          'transactionId': transactionId,
          'installationId': installationId,
          'backupId': backupId,
          'operation': 'replace',
          'artifactKind': resource.kind.wireName,
          'scope': context.scope.name,
          'location': record.location,
          'nativeRoot': record.nativeRoot,
          'oldRecord': record.toJson(),
          'oldBaseline': record.baseline.toJson(),
          'newBaseline': newBaseline.toJson(),
          'stagedPath': stage,
          'quarantinePath': quarantine,
          'phase': 'prepared',
        });
        io.createDirectory(io.fs.path.dirname(quarantine));
        io.rename(record.location, quarantine);
        unpublished = true;
        _advanceTransaction(transactionPath, 'quarantined');
        io.rename(stage, record.location);
        published = true;
        _advanceTransaction(transactionPath, 'published');
        _verifyBaseline(record.location, newBaseline, resource.kind);
        _verifyBaseline(quarantine, record.baseline, record.kind);
        for (final write in derivedWrites) {
          final recorded = [
            for (final prompt in record.derivedPrompts)
              if (io.fs.path.equals(prompt.path, write.path)) prompt,
          ];
          if (recorded.length != 1) {
            throw StateError(
              'A derived Prompt write requires a recorded path: ${write.path}',
            );
          }
          final live =
              io.fs.typeSync(write.path, followLinks: false) !=
              FileSystemEntityType.notFound;
          if (!allowModified && live) {
            _verifyBaseline(
              write.path,
              recorded.single.baseline,
              ArtifactKind.promptTemplate,
            );
          }
          if (!live && recorded.isNotEmpty) {
            throw MambaException(
              'The derived Prompt is missing: ${write.path}',
              exitCode: 4,
            );
          }
          final promptQuarantine = _quarantinePath(
            write.nativeRoot,
            transactionId,
            write.path,
          );
          final promptStage = _stagePath(
            write.nativeRoot,
            transactionId,
            io.fs.path.basename(write.path),
          );
          _prepareStaging(write.nativeRoot);
          io.createDirectory(io.fs.path.dirname(promptStage));
          io.fs.file(promptStage).writeAsStringSync(write.content);
          io.createDirectory(io.fs.path.dirname(promptQuarantine));
          io.rename(write.path, promptQuarantine);
          promptQuarantines.add((
            live: write.path,
            quarantine: promptQuarantine,
          ));
          io.rename(promptStage, write.path);
        }
        final derivedPrompts = <DerivedPromptRecord>[
          for (final prompt in record.derivedPrompts)
            if (derivedWrites.every(
              (write) => !io.fs.path.equals(write.path, prompt.path),
            ))
              prompt,
          for (final write in derivedWrites)
            DerivedPromptRecord(
              path: write.path,
              baseline: _manifest(write.path, ArtifactKind.promptTemplate),
            ),
        ];
        final updated = record.copyWith(
          derivedPrompts: derivedPrompts,
          kind: resource.kind,
          nativeForm: candidate.nativeForm,
          baseline: newBaseline,
          origin: origin,
          installationRoute: installationRoute,
          clearInstallationRoute: installationRoute == null,
          backupIds: [...record.backupIds, backup.backupId],
          clearTransaction: true,
        );
        _commitRecords(state, [updated], const <String, Object?>{});
        committed = true;
        _advanceTransaction(transactionPath, 'committedCleanupPending');
        _verifyBaseline(quarantine, record.baseline, record.kind);
        _advanceTransaction(transactionPath, 'cleanupVerified');
        io.delete(quarantine);
        for (final entry in promptQuarantines) {
          io.delete(entry.quarantine);
        }
        unpublished = false;
        _advanceTransaction(transactionPath, 'committed');
        _removeIfPresent(io.fs.path.dirname(stage));
        return LifecycleResult(
          command: '${_resourceLabel(resource.kind)} replace',
          outcome: 'replaced',
          data: <String, Object?>{
            'installationId': installationId,
            'transactionId': transactionId,
            'backupId': backupId,
            'location': record.location,
            'modification': 'unchanged',
            'backupRetained': true,
          },
        );
      } catch (error) {
        if (committed) {
          throw MambaException(
            'Replacement committed but quarantine cleanup is pending; '
            'transaction $transactionId, evidence $transactionPath. $error',
            exitCode: 6,
          );
        }
        for (final entry in promptQuarantines) {
          if (io.fs.typeSync(entry.live, followLinks: false) !=
              FileSystemEntityType.notFound) {
            io.delete(entry.live);
          }
          if (io.fs.typeSync(entry.quarantine, followLinks: false) !=
              FileSystemEntityType.notFound) {
            io.rename(entry.quarantine, entry.live);
          }
        }
        if (unpublished || published) {
          if (_rollbackReplacement(
            record.location,
            quarantine,
            published,
            transactionPath,
          )) {
            throw MambaException(
              'Replacement failed and the original installation was restored; '
              'transaction $transactionId, backup $backupId. $error',
              exitCode: 5,
            );
          }
          throw MambaException(
            'Replacement requires recovery; transaction $transactionId, '
            'backup $backupId, evidence $transactionPath. $error',
            exitCode: 6,
          );
        }
        if (error is MambaException) rethrow;
        throw MambaException(
          'Replacement failed before live publication; evidence $transactionPath. $error',
        );
      }
    });
  }

  Future<LifecycleResult> remove({
    required LifecycleResource resource,
    required LifecycleContext context,
    required String installationId,
    bool allowModified = false,
  }) async {
    var initial = recordById(context, installationId);
    _requireResource(initial, resource, context, live: true);
    final recordedBaseline = initial.baseline;
    InstallationRecord observedBaseline(InstallationRecord record) =>
        record.copyWith(
          baseline: _manifest(record.location, record.kind),
          derivedPrompts: [
            for (final prompt in record.derivedPrompts)
              if (io.fs.typeSync(prompt.path, followLinks: false) !=
                  FileSystemEntityType.notFound)
                DerivedPromptRecord(
                  path: prompt.path,
                  baseline: _manifest(prompt.path, ArtifactKind.promptTemplate),
                )
              else
                prompt,
          ],
        );
    if (allowModified) {
      initial = observedBaseline(initial);
    }
    void requireObserved(InstallationRecord record) {
      if (allowModified) {
        final observed = observedBaseline(record);
        if (observed.baseline.digest != record.baseline.digest ||
            jsonEncode([
                  for (final prompt in observed.derivedPrompts)
                    prompt.baseline.toJson(),
                ]) !=
                jsonEncode([
                  for (final prompt in record.derivedPrompts)
                    prompt.baseline.toJson(),
                ])) {
          throw MambaException(
            'The reviewed local edits changed before removal: ${record.location}',
            exitCode: 4,
          );
        }
      } else {
        _requireUnchanged(record);
        for (final prompt in record.derivedPrompts) {
          if (io.fs.typeSync(prompt.path, followLinks: false) !=
              FileSystemEntityType.notFound) {
            _verifyBaseline(
              prompt.path,
              prompt.baseline,
              ArtifactKind.promptTemplate,
            );
          }
        }
      }
    }

    requireObserved(initial);
    if (context.dryRun) {
      return LifecycleResult(
        command: '${_resourceLabel(resource.kind)} remove',
        outcome: 'planned',
        data: <String, Object?>{
          'operation': 'remove',
          'installationId': installationId,
          'location': initial.location,
          'scope': context.scope.name,
          'modification': 'unchanged',
          'backupExpected': true,
          'consumerEffect':
              (initial.kind == ArtifactKind.skillCopy ||
                      initial.kind == ArtifactKind.skillLink) &&
                  initial.nativeDestination == 'shared'
              ? 'all-consumers'
              : 'selected-native-artifact',
        },
      );
    }
    _requireApproval(context, 'removal');
    final state = context.stateRoot();
    return _serialized(context, initial.location, () async {
      var record = recordById(context, installationId);
      if (record.baseline.digest != recordedBaseline.digest) {
        throw MambaException(
          'The managed baseline changed before removal.',
          exitCode: 4,
        );
      }
      if (allowModified) {
        record = observedBaseline(record);
      }
      requireObserved(record);
      _blockPendingAcrossScopes(context, record.location);
      final transactionId = _newId('trx');
      final transactionPath = io.fs.path.join(
        state,
        'transactions',
        '$transactionId.json',
      );
      final quarantine = _quarantinePath(
        record.nativeRoot,
        transactionId,
        record.location,
      );
      var unpublished = false;
      var committed = false;
      String? backupId;
      try {
        final livePrompts = [
          for (final prompt in record.derivedPrompts)
            if (io.fs.typeSync(prompt.path, followLinks: false) !=
                FileSystemEntityType.notFound)
              (
                path: prompt.path,
                baseline: prompt.baseline,
                quarantinePath: _quarantinePath(
                  io.fs.path.dirname(prompt.path),
                  transactionId,
                  prompt.path,
                ),
              ),
        ];
        final backup = _createBackup(state, record, transactionId);
        backupId = backup.backupId;
        _writeTransaction(transactionPath, <String, Object?>{
          'schemaVersion': 1,
          'transactionId': transactionId,
          'installationId': installationId,
          'backupId': backupId,
          'operation': 'remove',
          'artifactKind': resource.kind.wireName,
          'scope': context.scope.name,
          'location': record.location,
          'nativeRoot': record.nativeRoot,
          'oldRecord': record.toJson(),
          'oldBaseline': record.baseline.toJson(),
          'quarantinePath': quarantine,
          'derivedPrompts': [
            for (final prompt in livePrompts)
              <String, Object?>{
                'path': prompt.path,
                'baseline': prompt.baseline.toJson(),
                'quarantinePath': prompt.quarantinePath,
              },
          ],
          'phase': 'prepared',
        });
        io.createDirectory(io.fs.path.dirname(quarantine));
        io.rename(record.location, quarantine);
        for (final prompt in livePrompts) {
          io.createDirectory(io.fs.path.dirname(prompt.quarantinePath));
          io.rename(prompt.path, prompt.quarantinePath);
        }
        unpublished = true;
        _advanceTransaction(transactionPath, 'quarantined');
        _verifyBaseline(quarantine, record.baseline, record.kind);
        for (final prompt in livePrompts) {
          _verifyBaseline(
            prompt.quarantinePath,
            prompt.baseline,
            ArtifactKind.promptTemplate,
          );
        }
        final removed = record.copyWith(
          lifecycle: 'removed',
          backupIds: [...record.backupIds, backup.backupId],
          clearTransaction: true,
        );
        _commitRecords(state, [removed], const <String, Object?>{});
        committed = true;
        _advanceTransaction(transactionPath, 'committedCleanupPending');
        _verifyBaseline(quarantine, record.baseline, record.kind);
        for (final prompt in livePrompts) {
          _verifyBaseline(
            prompt.quarantinePath,
            prompt.baseline,
            ArtifactKind.promptTemplate,
          );
        }
        _advanceTransaction(transactionPath, 'cleanupVerified');
        io.delete(quarantine);
        for (final prompt in livePrompts) {
          io.delete(prompt.quarantinePath);
        }
        unpublished = false;
        _advanceTransaction(transactionPath, 'committed');
        return LifecycleResult(
          command: '${_resourceLabel(resource.kind)} remove',
          outcome: 'removed',
          data: <String, Object?>{
            'installationId': installationId,
            'transactionId': transactionId,
            'backupId': backupId,
            'location': record.location,
            'modification': 'missing',
            'backupRetained': true,
            'consumerEffect':
                (record.kind == ArtifactKind.skillCopy ||
                        record.kind == ArtifactKind.skillLink) &&
                    record.nativeDestination == 'shared'
                ? 'all-consumers'
                : 'selected-native-artifact',
          },
        );
      } catch (error) {
        if (committed) {
          throw MambaException(
            'Removal committed but quarantine cleanup is pending; '
            'transaction $transactionId, evidence $transactionPath. $error',
            exitCode: 6,
          );
        }
        if (unpublished) {
          if (_rollbackRemoval(record.location, quarantine, transactionPath)) {
            throw MambaException(
              'Removal failed and the original installation was restored; '
              'transaction $transactionId, backup $backupId. $error',
              exitCode: 5,
            );
          }
          throw MambaException(
            'Removal requires recovery; transaction $transactionId, '
            'backup $backupId, evidence $transactionPath. $error',
            exitCode: 6,
          );
        }
        if (error is MambaException) rethrow;
        throw MambaException(
          'Removal failed before live mutation; evidence $transactionPath. $error',
        );
      }
    });
  }

  Future<LifecycleResult> recover({
    required LifecycleResource resource,
    required LifecycleContext context,
    String? transactionId,
    String? action,
    Set<ArtifactKind>? kinds,
  }) async {
    if (action != null && action != 'rollback' && action != 'complete') {
      throw MambaException('Unsupported recovery action: $action');
    }
    if (action != null && transactionId == null) {
      throw MambaException('--action requires a transaction ID.');
    }
    final state = context.stateRoot();
    if (transactionId == null) {
      final transactions =
          _readTransactions(state, kinds ?? <ArtifactKind>{resource.kind})
              .where(
                (transaction) => transaction['operation'] == 'cross-route'
                    ? !const {
                        'completed',
                        'rolledBack',
                      }.contains(transaction['phase'])
                    : !_recoveryTerminal(transaction['phase']),
              )
              .toList();
      return LifecycleResult(
        command: '${_resourceLabel(resource.kind)} recover',
        outcome: 'inventoried',
        data: <String, Object?>{
          'scope': context.scope.name,
          'transactions': [
            for (final transaction in transactions)
              _transactionSummary(transaction),
          ],
        },
      );
    }
    final transaction = _transactionById(state, transactionId, resource.kind);
    final actions = _availableRecoveryActions(transaction);
    if (action == null) {
      return LifecycleResult(
        command: '${_resourceLabel(resource.kind)} recover',
        outcome: 'inspected',
        data: <String, Object?>{
          ..._transactionSummary(transaction),
          'availableActions': actions,
        },
      );
    }
    final routeJournal = transaction['operation'] == 'cross-route';
    if (routeJournal
        ? const {'completed', 'rolledBack'}.contains(transaction['phase'])
        : _recoveryTerminal(transaction['phase'])) {
      throw MambaException(
        'Transaction $transactionId is already terminal; destructive recovery cannot be replayed.',
        exitCode: 4,
      );
    }
    if (!actions.contains(action)) {
      throw MambaException(
        'Recovery action $action is not provable from phase ${transaction['phase']}.',
        exitCode: 4,
      );
    }
    _validateRecoveryAuthority(resource, context, transaction);
    if (routeJournal) {
      if (context.dryRun) {
        return LifecycleResult(
          command: '${_resourceLabel(resource.kind)} recover',
          outcome: 'planned',
          data: <String, Object?>{
            ..._transactionSummary(transaction),
            'action': action,
            'approvalRequiredForApply': true,
          },
        );
      }
      _requireApproval(context, 'recovery');
      final recovered = await RouteRecoveryService(state: this).recover(
        context,
        transactionId,
        action: RouteRecoveryAction.parse(action),
      );
      return LifecycleResult(
        command: '${_resourceLabel(resource.kind)} recover',
        outcome: 'recovered',
        data: <String, Object?>{
          ..._transactionSummary(transaction),
          'action': action,
          'stateEstablished': recovered['outcome'],
          'retainedArtifacts': recovered['retained'],
          'originalOperationSucceeded': recovered['outcome'] == 'completed',
        },
      );
    }
    if (context.dryRun) {
      return LifecycleResult(
        command: '${_resourceLabel(resource.kind)} recover',
        outcome: 'planned',
        data: <String, Object?>{
          ..._transactionSummary(transaction),
          'action': action,
          'approvalRequiredForApply': true,
        },
      );
    }
    _requireApproval(context, 'recovery');
    final location = transaction['location']! as String;
    return _serialized(context, location, () async {
      final current = _transactionById(state, transactionId, resource.kind);
      _validateRecoveryAuthority(resource, context, current);
      try {
        final established = current['schemaVersion'] == 2
            ? action == 'rollback'
                  ? _rollbackCoordinatedTransaction(state, current)
                  : _completeCoordinatedTransaction(state, current)
            : action == 'rollback'
            ? _rollbackTransaction(state, current)
            : _completeTransaction(state, current);
        return LifecycleResult(
          command: '${_resourceLabel(resource.kind)} recover',
          outcome: 'recovered',
          data: <String, Object?>{
            ..._transactionSummary(current),
            'action': action,
            'stateEstablished': established,
            'originalOperationSucceeded': false,
          },
        );
      } on Exception catch (error) {
        throw MambaException(
          'Recovery requires further intervention; transaction $transactionId. $error',
          exitCode: 6,
        );
      }
    });
  }

  void _validateRecoveryAuthority(
    LifecycleResource resource,
    LifecycleContext context,
    Map<String, Object?> transaction,
  ) {
    final records = <InstallationRecord>[];
    for (final key in const ['oldRecord', 'newRecord']) {
      final value = transaction[key];
      if (value != null) records.add(InstallationRecord.fromJson(value));
    }
    for (final key in const ['oldRecords', 'newRecords']) {
      final value = transaction[key];
      if (value != null) {
        records.addAll([
          for (final item in _list(value, key))
            InstallationRecord.fromJson(item),
        ]);
      }
    }
    if (records.isEmpty && transaction['operation'] == 'cleanup') {
      final backup = _backupById(
        context.stateRoot(),
        transaction['backupId']! as String,
        resource.kind,
      );
      records.add(recordById(context, backup.installationId));
    }
    if (records.isEmpty) {
      throw MambaException(
        'Transaction has no revalidatable installation authority.',
        exitCode: 4,
      );
    }
    final coordinated =
        transaction['schemaVersion'] == 2 ||
        transaction['operation'] == 'cross-route';
    for (final record in records) {
      if (record.scope != context.scope ||
          (!coordinated &&
              (!io.fs.path.equals(
                    record.location,
                    transaction['location']! as String,
                  ) ||
                  !io.fs.path.equals(
                    record.nativeRoot,
                    transaction['nativeRoot']! as String,
                  )))) {
        throw MambaException(
          'Transaction and installation authority do not match.',
          exitCode: 4,
        );
      }
      resource.validateAuthority(record, context);
    }
    if (transaction['operation'] == 'canonical-replace') {
      final old = InstallationRecord.fromJson(transaction['oldRecord']);
      for (final change in _canonicalJournalChanges(transaction)) {
        if (change.kind == ArtifactKind.promptTemplate) {
          _requireCanonicalPromptAuthority(context, old.name, change);
        }
      }
    }
  }

  Map<String, Object?> _transactionSummary(Map<String, Object?> transaction) =>
      <String, Object?>{
        'transactionId': transaction['transactionId'],
        'operation': transaction['operation'],
        'artifactKind': transaction['artifactKind'],
        'location': transaction['location'],
        'installationId': transaction['installationId'],
        'backupId': transaction['backupId'],
        'phase': transaction['phase'],
      };

  bool _recoveryTerminal(Object? phase) =>
      const ['committed', 'rolledBack', 'failedRestored'].contains(phase);

  List<Map<String, Object?>> _readTransactions(
    String state,
    Set<ArtifactKind> kinds,
  ) {
    return runZoned(() {
      final root = io.fs.path.join(state, 'transactions');
      if (io.type(root, followLinks: false) == FileSystemEntityType.notFound) {
        return <Map<String, Object?>>[];
      }
      final result = <Map<String, Object?>>[];
      for (final file in io.list(root)) {
        if (io.fs.path.extension(file.path) != '.json') continue;
        final transaction = _validateTransaction(
          _readTransaction(file.path),
          state,
          io.fs.path.basenameWithoutExtension(file.path),
        );
        if (kinds.any((kind) => kind.wireName == transaction['artifactKind'])) {
          result.add(transaction);
        }
      }
      result.sort(
        (left, right) =>
            '${left['transactionId']}'.compareTo('${right['transactionId']}'),
      );
      return result;
    }, zoneValues: <Object, Object?>{_metadataBudgetZone: _MetadataBudget()});
  }

  Map<String, Object?> _transactionById(
    String state,
    String id,
    ArtifactKind kind,
  ) {
    if (!RegExp(r'^trx_[a-f0-9]{32}$').hasMatch(id)) {
      throw MambaException('Invalid transaction ID.', exitCode: 4);
    }
    final path = io.fs.path.join(state, 'transactions', '$id.json');
    if (io.type(path, followLinks: false) != FileSystemEntityType.file) {
      throw MambaException(
        'No transaction $id exists in the selected scope.',
        exitCode: 4,
      );
    }
    final transaction = _validateTransaction(_readTransaction(path), state, id);
    if (transaction['artifactKind'] != kind.wireName) {
      throw MambaException(
        'The transaction is not a ${_resourceLabel(kind)} artifact.',
        exitCode: 4,
      );
    }
    return transaction;
  }

  Map<String, Object?> _validateTransaction(
    Map<String, Object?> transaction,
    String state,
    String expectedId,
  ) {
    try {
      final schemaVersion = _integer(transaction, 'schemaVersion');
      if (_id(_string(transaction, 'transactionId'), 'trx') != expectedId ||
          (schemaVersion != 1 && schemaVersion != 2)) {
        throw const FormatException(
          'Transaction identity or schema is invalid.',
        );
      }
      if (transaction['operation'] == 'cross-route') {
        return _validateRouteTransaction(transaction, expectedId);
      }
      if (schemaVersion == 2) {
        return _validateCoordinatedTransaction(transaction, state, expectedId);
      }
      final operation = _enumValue(_string(transaction, 'operation'), const [
        'install',
        'adopt',
        'replace',
        'remove',
        'restore',
        'cleanup',
      ]);
      final artifactKind = _enumValue(
        _string(transaction, 'artifactKind'),
        const ['skill-copy', 'skill-link', 'skill-canonical', 'agent-file'],
      );
      if (artifactKind == 'skill-canonical' && operation != 'cleanup') {
        throw const FormatException(
          'Canonical transitions require schema-version-2 evidence.',
        );
      }
      _enumValue(_string(transaction, 'scope'), const ['project', 'user']);
      final location = _absolutePath(_string(transaction, 'location'));
      final nativeRoot = _absolutePath(_string(transaction, 'nativeRoot'));
      if (operation != 'cleanup' &&
          !io.fs.path.isWithin(nativeRoot, location)) {
        throw const FormatException(
          'Transaction location escapes native authority.',
        );
      }
      _enumValue(_string(transaction, 'phase'), const [
        'prepared',
        'quarantined',
        'absentVerified',
        'published',
        'committedCleanupPending',
        'cleanupVerified',
        'committed',
        'rolledBack',
        'failedRestored',
        'recoveryRequired',
        'recoveringRollback',
        'recoveringComplete',
      ]);
      final oldRecord = transaction['oldRecord'] == null
          ? null
          : InstallationRecord.fromJson(transaction['oldRecord']);
      final newRecord = transaction['newRecord'] == null
          ? null
          : InstallationRecord.fromJson(transaction['newRecord']);
      final kindName = transaction['artifactKind']! as String;
      final staged = transaction['stagedPath'];
      if (staged is String) {
        final expectedName = kindName != 'agent-file'
            ? (newRecord ?? oldRecord)?.name
            : io.fs.path.basename(location);
        final expected = io.fs.path.join(
          io.fs.path.dirname(nativeRoot),
          '.agent-resource',
          'staging',
          expectedId,
          expectedName,
        );
        if (!io.fs.path.equals(_absolutePath(staged), expected)) {
          throw const FormatException(
            'Transaction staging path does not match its identity.',
          );
        }
      }
      final quarantine = transaction['quarantinePath'];
      if (quarantine is String) {
        final expected = operation == 'cleanup'
            ? io.fs.path.join(
                state,
                'backups',
                _id(_string(transaction, 'backupId'), 'bak'),
                'cleanup-quarantine',
              )
            : io.fs.path.join(
                io.fs.path.dirname(nativeRoot),
                '.agent-resource',
                'quarantine',
                expectedId,
                io.fs.path.basename(location),
              );
        if (!io.fs.path.equals(_absolutePath(quarantine), expected)) {
          throw const FormatException(
            'Transaction quarantine path does not match its identity.',
          );
        }
      }
      final derivedEntries = transaction['derivedPrompts'];
      if (derivedEntries != null) {
        if (operation != 'remove' && operation != 'restore') {
          throw const FormatException(
            'Derived prompt evidence is unexpected for this operation.',
          );
        }
        for (final value in _list(derivedEntries, 'derived prompts')) {
          final entry = _object(value, 'derived prompt');
          final promptPath = _absolutePath(_string(entry, 'path'));
          ArtifactBaseline.fromJson(entry['baseline']);
          final basename = io.fs.path.basename(promptPath);
          final promptRoot = io.fs.path.dirname(promptPath);
          if (operation == 'remove') {
            if (entry['stagedPath'] != null ||
                !io.fs.path.equals(
                  _absolutePath(_string(entry, 'quarantinePath')),
                  _quarantinePath(promptRoot, expectedId, promptPath),
                )) {
              throw const FormatException(
                'Derived prompt quarantine path does not match its identity.',
              );
            }
          } else {
            if (entry['wasPresent'] is! bool ||
                !io.fs.path.equals(
                  _absolutePath(_string(entry, 'stagedPath')),
                  _stagePath(promptRoot, expectedId, basename),
                )) {
              throw const FormatException(
                'Derived prompt staging path does not match its identity.',
              );
            }
          }
        }
      }
      for (final record in [oldRecord, newRecord]) {
        if (record == null) continue;
        if (!io.fs.path.equals(record.location, location) ||
            !io.fs.path.equals(record.nativeRoot, nativeRoot) ||
            (record == newRecord && record.kind.wireName != kindName) ||
            (record == oldRecord &&
                kindName == 'agent-file' &&
                record.kind != ArtifactKind.agentFile) ||
            (transaction['installationId'] is String &&
                record.installationId != transaction['installationId'])) {
          throw const FormatException(
            'Transaction record and physical authority do not match.',
          );
        }
      }
      if (oldRecord != null &&
          transaction['oldBaseline'] != null &&
          jsonEncode(oldRecord.baseline.toJson()) !=
              jsonEncode(transaction['oldBaseline'])) {
        throw const FormatException(
          'Original baseline evidence does not match.',
        );
      }
      if (newRecord != null &&
          transaction['newBaseline'] != null &&
          jsonEncode(newRecord.baseline.toJson()) !=
              jsonEncode(transaction['newBaseline'])) {
        throw const FormatException('New baseline evidence does not match.');
      }
      return transaction;
    } on FormatException catch (error) {
      throw MambaException(
        'Unsafe or unsupported transaction $expectedId: ${error.message}',
        exitCode: 4,
      );
    }
  }

  /// Validates strict cross-route journal evidence and derives the display
  /// fields the shared recovery surface summarizes.
  Map<String, Object?> _validateRouteTransaction(
    Map<String, Object?> transaction,
    String expectedId,
  ) {
    try {
      final doc = RouteJournalEvidence.decode(
        jsonEncode(transaction),
        io.fs.path,
      ).toJson();
      final firstNew = InstallationRecord.fromJson(
        (doc['newRecords'] as List).first,
      );
      final firstAction = (doc['actions'] as List).first as Map;
      return <String, Object?>{
        ...doc,
        'artifactKind': firstNew.kind.wireName,
        'location': firstAction['path'],
        'installationId': firstNew.installationId,
      };
    } on FormatException catch (error) {
      throw MambaException(
        'Unsafe or unsupported transaction $expectedId: ${error.message}',
        exitCode: 4,
      );
    }
  }

  Map<String, Object?> _validateCoordinatedTransaction(
    Map<String, Object?> transaction,
    String state,
    String expectedId,
  ) {
    final operation = _enumValue(_string(transaction, 'operation'), const [
      'resource-unit-install',
      'canonical-replace',
      'canonical-remove',
      'canonical-detach',
      'canonical-restore',
    ]);
    _artifactKindFromWire(_string(transaction, 'artifactKind'));
    final scope = _enumValue(_string(transaction, 'scope'), const [
      'project',
      'user',
    ]);
    _enumValue(_string(transaction, 'phase'), const [
      'prepared',
      'quarantined',
      'published',
      'committedCleanupPending',
      'committed',
      'rolledBack',
      'failedRestored',
      'recoveryRequired',
      'recoveringRollback',
      'recoveringComplete',
    ]);
    final location = _absolutePath(_string(transaction, 'location'));
    final nativeRoot = _absolutePath(_string(transaction, 'nativeRoot'));
    if (!io.fs.path.isWithin(nativeRoot, location)) {
      throw const FormatException(
        'Coordinated location escapes its native root.',
      );
    }
    final records = <InstallationRecord>[];
    for (final key in const ['oldRecord', 'newRecord']) {
      if (transaction[key] != null) {
        records.add(InstallationRecord.fromJson(transaction[key]));
      }
    }
    for (final key in const ['oldRecords', 'newRecords']) {
      if (transaction[key] != null) {
        records.addAll([
          for (final value in _list(transaction[key], key))
            InstallationRecord.fromJson(value),
        ]);
      }
    }
    if (records.isEmpty ||
        records.any(
          (record) =>
              record.scope.name != scope ||
              (record.installationId != transaction['installationId'] &&
                  operation != 'resource-unit-install'),
        ) ||
        !records.any(
          (record) =>
              io.fs.path.equals(record.location, location) &&
              io.fs.path.equals(record.nativeRoot, nativeRoot),
        )) {
      throw const FormatException(
        'Coordinated record authority is inconsistent.',
      );
    }
    if (operation == 'resource-unit-install') {
      final entries = _list(transaction['entries'], 'resource-unit entries');
      final indices = <int>{};
      for (final value in entries) {
        final entry = _object(value, 'resource-unit entry');
        final index = _nonNegativeValue(entry['index']);
        if (!indices.add(index)) {
          throw const FormatException('Duplicate resource-unit entry index.');
        }
        final entryLocation = _absolutePath(_string(entry, 'location'));
        final entryRoot = _absolutePath(_string(entry, 'nativeRoot'));
        if (!io.fs.path.isWithin(entryRoot, entryLocation)) {
          throw const FormatException(
            'Resource-unit entry escapes its native root.',
          );
        }
        _artifactKindFromWire(_string(entry, 'artifactKind'));
        ArtifactBaseline.fromJson(entry['newBaseline']);
        final expectedStage = _stagePath(
          entryRoot,
          expectedId,
          '$index-${io.fs.path.basename(entryLocation)}',
        );
        if (!io.fs.path.equals(
          _absolutePath(_string(entry, 'stagedPath')),
          expectedStage,
        )) {
          throw const FormatException(
            'Resource-unit staging evidence is unsafe.',
          );
        }
      }
      final published = <int>{};
      for (final value in _list(
        transaction['publishedIndices'],
        'published indices',
      )) {
        final index = _nonNegativeValue(value);
        if (!indices.contains(index) || !published.add(index)) {
          throw const FormatException('Invalid published resource-unit index.');
        }
      }
    } else {
      if (transaction['oldRecord'] == null ||
          transaction['newRecord'] == null) {
        throw const FormatException(
          'Canonical transition records are missing.',
        );
      }
      final changes = _canonicalJournalChanges(transaction);
      final promptChanges = <_CanonicalChange>[];
      for (final change in changes) {
        if (change.kind == ArtifactKind.promptTemplate) {
          promptChanges.add(change);
        }
        if (!io.fs.path.isWithin(change.nativeRoot, change.location)) {
          throw const FormatException(
            'Canonical change escapes its native root.',
          );
        }
        final expected = change.withTransaction(expectedId);
        if (change.stagedPath != expected.stagedPath ||
            change.quarantinePath != expected.quarantinePath) {
          throw const FormatException('Canonical storage evidence is unsafe.');
        }
      }
      final old = InstallationRecord.fromJson(transaction['oldRecord']);
      final desired = InstallationRecord.fromJson(transaction['newRecord']);
      final expectedRemovals =
          operation == 'canonical-replace' && desired.derivedPrompts.isEmpty
          ? _canonicalPromptRemovals(old)
          : const <_CanonicalChange>[];
      if (jsonEncode([for (final change in promptChanges) change.toJson()]) !=
          jsonEncode([
            for (final change in expectedRemovals)
              change.withTransaction(expectedId).toJson(),
          ])) {
        throw const FormatException(
          'Canonical derived Prompt removals do not match the recorded baselines.',
        );
      }
      for (final action in _stringList(transaction['completedActions'])) {
        final match = RegExp(r'^(\d+)-(remove|publish)$').firstMatch(action);
        if (match == null ||
            int.parse(match.group(1)!) < 0 ||
            int.parse(match.group(1)!) >= changes.length) {
          throw const FormatException('Invalid completed canonical action.');
        }
      }
    }
    return transaction;
  }

  String _rollbackCoordinatedTransaction(
    String state,
    Map<String, Object?> transaction,
  ) {
    return transaction['operation'] == 'resource-unit-install'
        ? _rollbackResourceUnitTransaction(state, transaction)
        : _rollbackCanonicalTransaction(state, transaction);
  }

  String _completeCoordinatedTransaction(
    String state,
    Map<String, Object?> transaction,
  ) {
    return transaction['operation'] == 'resource-unit-install'
        ? _completeResourceUnitTransaction(state, transaction)
        : _completeCanonicalTransaction(state, transaction);
  }

  String _rollbackResourceUnitTransaction(
    String state,
    Map<String, Object?> transaction,
  ) {
    final id = transaction['transactionId']! as String;
    final path = io.fs.path.join(state, 'transactions', '$id.json');
    final entries = _resourceUnitJournalEntries(transaction);
    final published = _intList(transaction['publishedIndices']);
    for (final index in published.reversed) {
      final entry = entries[index]!;
      final location = entry['location']! as String;
      final kind = _artifactKindFromWire(entry['artifactKind']! as String);
      if (io.type(location, followLinks: false) !=
          FileSystemEntityType.notFound) {
        _verifyBaseline(
          location,
          ArtifactBaseline.fromJson(entry['newBaseline']),
          kind,
        );
        final quarantine = _quarantinePath(
          entry['nativeRoot']! as String,
          id,
          location,
        );
        _requireAbsent(quarantine);
        io.createDirectory(io.fs.path.dirname(quarantine));
        io.rename(location, quarantine);
      }
    }
    for (final entry in entries.values) {
      _requireAbsent(entry['location']! as String);
    }
    _restoreCoordinatedRecords(state, transaction);
    _advanceTransaction(path, 'rolledBack');
    return 'rolledBack';
  }

  String _completeResourceUnitTransaction(
    String state,
    Map<String, Object?> transaction,
  ) {
    final id = transaction['transactionId']! as String;
    final path = io.fs.path.join(state, 'transactions', '$id.json');
    final entries = _resourceUnitJournalEntries(transaction);
    final published = _intList(transaction['publishedIndices']);
    for (final index in entries.keys) {
      final entry = entries[index]!;
      final location = entry['location']! as String;
      final baseline = ArtifactBaseline.fromJson(entry['newBaseline']);
      final kind = _artifactKindFromWire(entry['artifactKind']! as String);
      if (!published.contains(index)) {
        final staged = entry['stagedPath']! as String;
        _verifyBaseline(staged, baseline, kind);
        _requireAbsent(location);
        io.createDirectory(io.fs.path.dirname(location));
        _requireAbsent(location);
        io.rename(staged, location);
        published.add(index);
        _writeTransaction(path, <String, Object?>{
          ..._readTransaction(path),
          'publishedIndices': published,
          'phase': 'published',
        });
      }
      _verifyBaseline(location, baseline, kind);
    }
    final newRecords = _coordinatedRecords(transaction, 'newRecords');
    for (final record in newRecords) {
      _verifyCoordinatedRecordState(record);
    }
    _commitCoordinatedRecords(state, transaction, newRecords);
    _writeTransaction(path, <String, Object?>{
      ..._readTransaction(path),
      'phase': 'committedCleanupPending',
    });
    for (final entry in entries.values) {
      final staged = entry['stagedPath']! as String;
      if (io.type(staged, followLinks: false) !=
          FileSystemEntityType.notFound) {
        _verifyBaseline(
          staged,
          ArtifactBaseline.fromJson(entry['newBaseline']),
          _artifactKindFromWire(entry['artifactKind']! as String),
        );
        io.delete(staged);
      }
    }
    final stagingRoots = <String>{
      for (final entry in entries.values)
        io.fs.path.dirname(entry['stagedPath']! as String),
    };
    for (final root in stagingRoots) {
      if (io.type(root, followLinks: false) != FileSystemEntityType.notFound) {
        if (io.list(root).isNotEmpty) {
          throw MambaException(
            'Committed staging cleanup has unexpected remaining evidence: $root',
            exitCode: 6,
          );
        }
        io.delete(root);
      }
    }
    _advanceTransaction(path, 'committed');
    return 'committed';
  }

  String _rollbackCanonicalTransaction(
    String state,
    Map<String, Object?> transaction,
  ) {
    final id = transaction['transactionId']! as String;
    final path = io.fs.path.join(state, 'transactions', '$id.json');
    final changes = _canonicalJournalChanges(transaction);
    final completed = _stringList(transaction['completedActions']);
    if (!_rollbackCanonicalActions(changes, completed, this)) {
      throw MambaException(
        'Canonical rollback evidence is incomplete or changed.',
        exitCode: 6,
      );
    }
    final initial = InstallationRecord.fromJson(transaction['oldRecord']);
    _verifyCoordinatedRecordState(initial);
    for (final change in changes) {
      if (change.kind == ArtifactKind.promptTemplate) {
        _verifyBaseline(change.location, change.oldBaseline!, change.kind);
      }
    }
    final current = _findRecord(state, installationId: initial.installationId);
    final restored = initial.copyWith(
      backupIds: <String>{
        ...initial.backupIds,
        ...?current?.backupIds,
        if (transaction['outgoingBackupId'] is String)
          transaction['outgoingBackupId']! as String,
      }.toList(),
      clearTransaction: true,
    );
    _commitCoordinatedRecords(state, transaction, [restored]);
    _advanceTransaction(path, 'rolledBack');
    return 'rolledBack';
  }

  String _completeCanonicalTransaction(
    String state,
    Map<String, Object?> transaction,
  ) {
    final id = transaction['transactionId']! as String;
    final path = io.fs.path.join(state, 'transactions', '$id.json');
    final changes = _canonicalJournalChanges(transaction);
    final completed = _stringList(transaction['completedActions']);
    final desired = InstallationRecord.fromJson(transaction['newRecord']);
    final cleanupPending = transaction['phase'] == 'committedCleanupPending';
    if (cleanupPending &&
        !_coordinatedRecordsMatch(state, const [], [
          desired,
        ], committed: true)) {
      throw MambaException(
        'The canonical ledger changed before cleanup recovery.',
        exitCode: 6,
      );
    }
    for (var index = 0; index < changes.length; index++) {
      _applyCanonicalChange(changes[index], completed, path, index);
    }
    _verifyCoordinatedRecordState(desired);
    _requireCanonicalPromptRemovalsApplied(
      changes,
      cleanupPending: cleanupPending,
    );
    _commitCoordinatedRecords(state, transaction, [desired]);
    _writeTransaction(path, <String, Object?>{
      ..._readTransaction(path),
      'phase': 'committedCleanupPending',
    });
    for (final change in changes.where((change) => change.removeOld)) {
      final quarantine = change.quarantinePath!;
      if (cleanupPending &&
          io.type(quarantine, followLinks: false) ==
              FileSystemEntityType.notFound) {
        continue;
      }
      _verifyBaseline(quarantine, change.oldBaseline!, change.kind);
      io.delete(quarantine);
    }
    _advanceTransaction(path, 'committed');
    return 'committed';
  }

  Map<int, Map<String, Object?>> _resourceUnitJournalEntries(
    Map<String, Object?> transaction,
  ) => <int, Map<String, Object?>>{
    for (final value in _list(transaction['entries'], 'resource-unit entries'))
      _nonNegativeValue(_object(value, 'resource-unit entry')['index']):
          _object(value, 'resource-unit entry'),
  };

  List<_CanonicalChange> _canonicalJournalChanges(
    Map<String, Object?> transaction,
  ) => [
    for (final value in _list(transaction['changes'], 'canonical changes'))
      _CanonicalChange.fromJson(value),
  ];

  List<int> _intList(Object? value) => [
    for (final item in _list(value, 'integer list')) _nonNegativeValue(item),
  ];

  List<InstallationRecord> _coordinatedRecords(
    Map<String, Object?> transaction,
    String key,
  ) => [
    for (final value in _list(transaction[key], key))
      InstallationRecord.fromJson(value),
  ];

  void _verifyCoordinatedRecordState(InstallationRecord record) {
    if (record.kind == ArtifactKind.skillCanonical) {
      _verifyCanonicalState(record);
    } else if (record.lifecycle == 'removed') {
      _requireAbsent(record.location);
    } else {
      _verifyBaseline(record.location, record.baseline, record.kind);
    }
  }

  void _restoreCoordinatedRecords(
    String state,
    Map<String, Object?> transaction,
  ) {
    final oldRecords = _coordinatedRecords(transaction, 'oldRecords');
    final newRecords = _coordinatedRecords(transaction, 'newRecords');
    final current = _readRecords(state);
    final expected = <String, List<InstallationRecord>>{};
    for (final record in [...oldRecords, ...newRecords]) {
      expected.putIfAbsent(record.installationId, () => []).add(record);
    }
    for (final record in current) {
      final alternatives = expected[record.installationId];
      if (alternatives != null &&
          alternatives.every(
            (candidate) =>
                jsonEncode(candidate.toJson()) != jsonEncode(record.toJson()),
          )) {
        throw MambaException(
          'Management evidence changed after the coordinated transaction.',
          exitCode: 6,
        );
      }
    }
    final ids = expected.keys.toSet();
    final restored =
        [
          for (final record in current)
            if (!ids.contains(record.installationId)) record,
          ...oldRecords,
        ]..sort(
          (left, right) => left.installationId.compareTo(right.installationId),
        );
    _writeManagementJson(
      io.fs.path.join(state, 'installations.json'),
      <String, Object?>{
        'schemaVersion': managementSchemaVersion,
        'installations': [for (final record in restored) record.toJson()],
      },
    );
  }

  void _commitCoordinatedRecords(
    String state,
    Map<String, Object?> transaction,
    List<InstallationRecord> desired,
  ) {
    final oldRecords = transaction['oldRecords'] != null
        ? _coordinatedRecords(transaction, 'oldRecords')
        : [InstallationRecord.fromJson(transaction['oldRecord'])];
    final current = _readRecords(state);
    for (final id in <String>{
      for (final record in [...oldRecords, ...desired]) record.installationId,
    }) {
      final actual = current.where((record) => record.installationId == id);
      if (actual.isEmpty) continue;
      final expected = [
        for (final record in [...oldRecords, ...desired])
          if (record.installationId == id) record,
      ];
      if (expected.every(
        (record) =>
            jsonEncode(record.toJson()) != jsonEncode(actual.single.toJson()),
      )) {
        throw MambaException(
          'Management evidence changed before coordinated recovery.',
          exitCode: 6,
        );
      }
    }
    _commitRecords(state, desired, const <String, Object?>{});
  }

  bool _coordinatedRecordsMatch(
    String state,
    List<InstallationRecord> oldRecords,
    List<InstallationRecord> newRecords, {
    required bool committed,
  }) {
    final ids = <String>{
      for (final record in [...oldRecords, ...newRecords])
        record.installationId,
    };
    for (final id in ids) {
      final actual = _findRecord(state, installationId: id);
      if (committed) {
        final expected = newRecords.where(
          (record) => record.installationId == id,
        );
        if (expected.length != 1 ||
            actual == null ||
            jsonEncode(actual.toJson()) !=
                jsonEncode(expected.single.toJson())) {
          return false;
        }
      } else {
        final expected = oldRecords.where(
          (record) => record.installationId == id,
        );
        if (expected.isEmpty) {
          if (actual != null) return false;
        } else if (actual == null ||
            jsonEncode(actual.toJson()) !=
                jsonEncode(expected.single.toJson())) {
          return false;
        }
      }
    }
    return true;
  }

  List<String> _availableRecoveryActions(Map<String, Object?> transaction) {
    final phase = transaction['phase'];
    final operation = transaction['operation'];
    if (operation == 'cross-route') {
      return switch (phase) {
        'prepared' ||
        'applying' ||
        'published' => const ['rollback', 'complete'],
        'committed' => const ['complete'],
        'rollingBack' => const ['rollback'],
        _ => const <String>[],
      };
    }
    if (phase == 'committedCleanupPending' || phase == 'cleanupVerified') {
      return const ['complete'];
    }
    if (phase == 'prepared') {
      return operation == 'install' ||
              operation == 'adopt' ||
              operation == 'resource-unit-install'
          ? const ['rollback', 'complete']
          : const ['rollback'];
    }
    if (phase == 'quarantined') {
      return operation == 'remove' || operation == 'cleanup'
          ? const ['rollback', 'complete']
          : const ['rollback'];
    }
    if (phase == 'published' || phase == 'absentVerified') {
      return const ['rollback', 'complete'];
    }
    if (phase == 'recoveryRequired') return const <String>[];
    return const <String>[];
  }

  String _rollbackTransaction(String state, Map<String, Object?> transaction) {
    if (transaction['operation'] != 'cleanup') {
      _prepareStaging(transaction['nativeRoot']! as String);
    }
    final path = io.fs.path.join(
      state,
      'transactions',
      '${transaction['transactionId']}.json',
    );
    final operation = transaction['operation']! as String;
    final location = transaction['location']! as String;
    final kind = _artifactKindFromWire(transaction['artifactKind']! as String);
    final oldValue = transaction['oldRecord'];
    final old = oldValue == null ? null : InstallationRecord.fromJson(oldValue);
    final quarantine = transaction['quarantinePath'] as String?;
    if (operation == 'install' &&
        io.type(location, followLinks: false) ==
            FileSystemEntityType.notFound) {
      final id = transaction['installationId'] as String?;
      if (id == null || _findRecord(state, installationId: id) == null) {
        _advanceTransaction(path, 'rolledBack');
        return 'rolledBack';
      }
    }
    if (old != null && operation != 'cleanup') {
      final current = _findRecord(state, installationId: old.installationId);
      final currentAuthority =
          current != null &&
          current.installationId == old.installationId &&
          io.fs.path.equals(current.location, old.location) &&
          io.fs.path.equals(current.nativeRoot, old.nativeRoot);
      final rollbackRecord = old.copyWith(
        backupIds: <String>{
          ...old.backupIds,
          ...?current?.backupIds,
          if (transaction['backupId'] is String)
            transaction['backupId']! as String,
          if (transaction['outgoingBackupId'] is String)
            transaction['outgoingBackupId']! as String,
        }.toList(),
      );
      if (currentAuthority && old.lifecycle == 'removed') {
        if (io.type(location, followLinks: false) ==
            FileSystemEntityType.notFound) {
          _commitRecords(state, [rollbackRecord], const <String, Object?>{});
          _advanceTransaction(path, 'rolledBack');
          return 'rolledBack';
        }
      } else if (currentAuthority &&
          old.lifecycle == 'live' &&
          (quarantine == null ||
              io.type(quarantine, followLinks: false) ==
                  FileSystemEntityType.notFound) &&
          verify(old) == ModificationStatus.unchanged) {
        _commitRecords(state, [rollbackRecord], const <String, Object?>{});
        _advanceTransaction(path, 'rolledBack');
        return 'rolledBack';
      }
    }
    if (operation == 'cleanup') {
      final backup = _backupById(
        state,
        transaction['backupId']! as String,
        kind,
      );
      if (quarantine != null &&
          io.type(quarantine, followLinks: false) !=
              FileSystemEntityType.notFound) {
        _verifyBaseline(quarantine, backup.baseline, kind);
        _requireAbsent(backup.artifactPath);
        io.rename(quarantine, backup.artifactPath);
      } else {
        _verifyBaseline(backup.artifactPath, backup.baseline, kind);
      }
      _verifyBaseline(backup.artifactPath, backup.baseline, kind);
      _writeBackup(backup.copyWith(retention: 'retained'));
      final record = _readRecords(state).firstWhere(
        (record) => record.installationId == backup.installationId,
        orElse: () => throw MambaException(
          'The backup installation record is missing.',
          exitCode: 6,
        ),
      );
      _commitRecords(state, [
        record.copyWith(
          backupIds: <String>{...record.backupIds, backup.backupId}.toList(),
        ),
      ], const <String, Object?>{});
    } else if (operation == 'install') {
      if (io.type(location, followLinks: false) !=
          FileSystemEntityType.notFound) {
        final baseline = ArtifactBaseline.fromJson(transaction['newBaseline']);
        _verifyBaseline(location, baseline, kind);
        final failedNew = _rollbackStoragePath(transaction, 'rolled-back-new');
        _requireAbsent(failedNew);
        io.createDirectory(io.fs.path.dirname(failedNew));
        io.rename(location, failedNew);
      }
      final id = transaction['installationId'] as String?;
      if (id != null) _deleteRecord(state, id);
    } else if (operation == 'adopt') {
      // Adoption changed only management evidence. Its original native bytes
      // remain owned by the user and are never quarantined by rollback.
      final id = transaction['installationId'] as String?;
      if (id != null) _deleteRecord(state, id);
    } else {
      if (old == null) {
        throw const FormatException('Missing original installation record.');
      }
      if (io.type(location, followLinks: false) !=
          FileSystemEntityType.notFound) {
        _verifyBaseline(
          location,
          ArtifactBaseline.fromJson(
            transaction['newBaseline'] ?? transaction['oldBaseline'],
          ),
          kind,
        );
        final failedNew = _rollbackStoragePath(transaction, 'rolled-back-new');
        _requireAbsent(failedNew);
        io.createDirectory(io.fs.path.dirname(failedNew));
        io.rename(location, failedNew);
      }
      if (old.lifecycle == 'live') {
        if (quarantine == null ||
            io.type(quarantine, followLinks: false) ==
                FileSystemEntityType.notFound) {
          throw const FormatException('Original quarantine is unavailable.');
        }
        _verifyBaseline(quarantine, old.baseline, old.kind);
        _requireAbsent(location);
        io.rename(quarantine, location);
      } else {
        _requireAbsent(location);
      }
      for (final prompt in _transactionPrompts(transaction)) {
        final promptQuarantine = prompt.quarantinePath;
        if (promptQuarantine != null) {
          // Removal rollback restores each quarantined template alongside the
          // parent artifact.
          if (io.type(prompt.path, followLinks: false) ==
                  FileSystemEntityType.notFound &&
              io.type(promptQuarantine, followLinks: false) !=
                  FileSystemEntityType.notFound) {
            _verifyBaseline(
              promptQuarantine,
              prompt.baseline,
              ArtifactKind.promptTemplate,
            );
            io.createDirectory(io.fs.path.dirname(prompt.path));
            io.rename(promptQuarantine, prompt.path);
          }
        } else if (!prompt.wasPresent &&
            io.type(prompt.path, followLinks: false) !=
                FileSystemEntityType.notFound) {
          // Restore rollback deletes only the templates the transaction
          // published; a template already present stays owned.
          _verifyBaseline(
            prompt.path,
            prompt.baseline,
            ArtifactKind.promptTemplate,
          );
          io.delete(prompt.path);
        }
      }
      _commitRecords(state, [old], const <String, Object?>{});
    }
    _advanceTransaction(path, 'rolledBack');
    return 'rolledBack';
  }

  /// Decodes the derived Prompt evidence of a schema-1 remove or restore
  /// journal. Entries written by older journals are absent.
  List<
    ({
      String path,
      ArtifactBaseline baseline,
      String? quarantinePath,
      String? stagedPath,
      bool wasPresent,
    })
  >
  _transactionPrompts(Map<String, Object?> transaction) {
    final entries = transaction['derivedPrompts'];
    if (entries is! List) return const [];
    return [
      for (final value in entries)
        if (value is Map)
          (
            path: value['path']! as String,
            baseline: ArtifactBaseline.fromJson(value['baseline']),
            quarantinePath: value['quarantinePath'] as String?,
            stagedPath: value['stagedPath'] as String?,
            wasPresent: value['wasPresent'] == true,
          ),
    ];
  }

  String _rollbackStoragePath(
    Map<String, Object?> transaction,
    String basename,
  ) => io.fs.path.join(
    io.fs.path.dirname(transaction['nativeRoot']! as String),
    '.agent-resource',
    'quarantine',
    transaction['transactionId']! as String,
    basename,
  );

  String _completeTransaction(String state, Map<String, Object?> transaction) {
    if (transaction['operation'] != 'cleanup') {
      _prepareStaging(transaction['nativeRoot']! as String);
    }
    final path = io.fs.path.join(
      state,
      'transactions',
      '${transaction['transactionId']}.json',
    );
    final phase = transaction['phase']! as String;
    final operation = transaction['operation']! as String;
    final kind = _artifactKindFromWire(transaction['artifactKind']! as String);
    final location = transaction['location']! as String;
    final oldValue = transaction['oldRecord'];
    final old = oldValue == null ? null : InstallationRecord.fromJson(oldValue);
    final quarantine = transaction['quarantinePath'] as String?;
    final recordCommitted =
        phase == 'committedCleanupPending' || phase == 'cleanupVerified';

    void requireQuarantine(
      ArtifactBaseline baseline,
      ArtifactKind evidenceKind,
    ) {
      if (quarantine == null ||
          io.type(quarantine, followLinks: false) ==
              FileSystemEntityType.notFound) {
        throw MambaException(
          'Required pre-commit quarantine is missing or ambiguous.',
          exitCode: 6,
        );
      }
      _verifyBaseline(quarantine, baseline, evidenceKind);
    }

    void verifyRecord(InstallationRecord expected) {
      final actual = _findRecord(
        state,
        installationId: expected.installationId,
      );
      if (actual == null ||
          jsonEncode(actual.toJson()) != jsonEncode(expected.toJson())) {
        throw MambaException(
          'The committed installation record does not match transaction evidence.',
          exitCode: 6,
        );
      }
    }

    BackupRecord? cleanupBackup;
    if (operation == 'cleanup') {
      cleanupBackup = _backupById(
        state,
        transaction['backupId']! as String,
        kind,
      );
    }

    // Pre-commit physical evidence is validated before any management write.
    if (phase == 'quarantined' && operation == 'remove') {
      if (old == null) {
        throw const FormatException('Missing original record.');
      }
      _requireAbsent(location);
      requireQuarantine(old.baseline, old.kind);
      for (final prompt in _transactionPrompts(transaction)) {
        final promptQuarantine = prompt.quarantinePath;
        if (promptQuarantine == null ||
            io.type(promptQuarantine, followLinks: false) ==
                FileSystemEntityType.notFound) {
          throw MambaException(
            'Required pre-commit prompt quarantine is missing or ambiguous.',
            exitCode: 6,
          );
        }
        _verifyBaseline(
          promptQuarantine,
          prompt.baseline,
          ArtifactKind.promptTemplate,
        );
        _requireAbsent(prompt.path);
      }
    } else if (phase == 'quarantined' && operation == 'cleanup') {
      requireQuarantine(cleanupBackup!.baseline, cleanupBackup.kind);
      _requireAbsent(cleanupBackup.artifactPath);
    }

    if (phase == 'prepared' && operation == 'adopt') {
      verifyRecord(InstallationRecord.fromJson(transaction['newRecord']));
    } else if (phase == 'published' ||
        (phase == 'prepared' && operation == 'install') ||
        (phase == 'absentVerified' && operation == 'restore') ||
        (recordCommitted &&
            (operation == 'replace' || operation == 'restore'))) {
      final baseline = ArtifactBaseline.fromJson(transaction['newBaseline']);
      if (phase == 'absentVerified' &&
          io.type(location, followLinks: false) ==
              FileSystemEntityType.notFound) {
        final staged = transaction['stagedPath']! as String;
        _verifyBaseline(staged, baseline, kind);
        io.createDirectory(io.fs.path.dirname(location));
        io.rename(staged, location);
      }
      _verifyBaseline(location, baseline, kind);
      if (operation == 'restore') {
        for (final prompt in _transactionPrompts(transaction)) {
          if (io.type(prompt.path, followLinks: false) !=
              FileSystemEntityType.notFound) {
            _verifyBaseline(
              prompt.path,
              prompt.baseline,
              ArtifactKind.promptTemplate,
            );
            continue;
          }
          if (prompt.wasPresent) {
            throw MambaException(
              'A pre-existing derived Prompt disappeared during restore: '
              '${prompt.path}',
              exitCode: 6,
            );
          }
          final staged = prompt.stagedPath;
          if (staged == null ||
              io.type(staged, followLinks: false) ==
                  FileSystemEntityType.notFound) {
            throw MambaException(
              'Staged derived Prompt is missing for restore: ${prompt.path}',
              exitCode: 6,
            );
          }
          _verifyBaseline(staged, prompt.baseline, ArtifactKind.promptTemplate);
          io.createDirectory(io.fs.path.dirname(prompt.path));
          io.rename(staged, prompt.path);
        }
      }
      final expected = operation == 'install'
          ? InstallationRecord.fromJson(transaction['newRecord'])
          : old!.copyWith(
              baseline: baseline,
              lifecycle: 'live',
              backupIds: <String>{
                ...old.backupIds,
                if (transaction['backupId'] is String && operation == 'replace')
                  transaction['backupId']! as String,
                if (transaction['outgoingBackupId'] is String)
                  transaction['outgoingBackupId']! as String,
              }.toList(),
            );
      if (recordCommitted) {
        verifyRecord(expected);
      } else {
        _commitRecords(state, [expected], const <String, Object?>{});
      }
    } else if (operation == 'remove' &&
        (phase == 'quarantined' || recordCommitted)) {
      if (old == null) {
        throw const FormatException('Missing original record.');
      }
      _requireAbsent(location);
      final expected = old.copyWith(
        lifecycle: 'removed',
        backupIds: <String>{
          ...old.backupIds,
          transaction['backupId']! as String,
        }.toList(),
      );
      if (recordCommitted) {
        verifyRecord(expected);
      } else {
        _commitRecords(state, [expected], const <String, Object?>{});
      }
      for (final prompt in _transactionPrompts(transaction)) {
        final promptQuarantine = prompt.quarantinePath;
        if (promptQuarantine != null &&
            io.type(promptQuarantine, followLinks: false) !=
                FileSystemEntityType.notFound) {
          _verifyBaseline(
            promptQuarantine,
            prompt.baseline,
            ArtifactKind.promptTemplate,
          );
          io.delete(promptQuarantine);
        } else if (io.type(prompt.path, followLinks: false) !=
            FileSystemEntityType.notFound) {
          _verifyBaseline(
            prompt.path,
            prompt.baseline,
            ArtifactKind.promptTemplate,
          );
          io.delete(prompt.path);
        }
      }
    } else if (operation == 'cleanup' &&
        (phase == 'quarantined' || recordCommitted)) {
      final backup = cleanupBackup!;
      final record = _readRecords(
        state,
      ).firstWhere((record) => record.installationId == backup.installationId);
      if (recordCommitted) {
        if (backup.retention != 'cleaned' ||
            record.backupIds.contains(backup.backupId)) {
          throw MambaException(
            'Cleanup metadata is not in its committed state.',
            exitCode: 6,
          );
        }
      } else {
        _writeBackup(backup.copyWith(retention: 'cleaned'));
        _commitRecords(state, [
          record.copyWith(
            backupIds: record.backupIds
                .where((id) => id != backup.backupId)
                .toList(),
          ),
        ], const <String, Object?>{});
      }
    } else if (!recordCommitted) {
      throw MambaException(
        'No interrupted publication or record transition is provable from $phase.',
        exitCode: 6,
      );
    }

    if (quarantine != null &&
        io.type(quarantine, followLinks: false) !=
            FileSystemEntityType.notFound) {
      if (old != null) {
        _verifyBaseline(quarantine, old.baseline, old.kind);
      } else if (cleanupBackup != null) {
        _verifyBaseline(quarantine, cleanupBackup.baseline, cleanupBackup.kind);
      }
      io.delete(quarantine);
    } else if (operation != 'install' &&
        operation != 'adopt' &&
        !(operation == 'restore' && old?.lifecycle == 'removed') &&
        phase != 'cleanupVerified') {
      throw MambaException(
        'Required quarantine is missing before cleanup verification.',
        exitCode: 6,
      );
    }
    _advanceTransaction(path, 'committed');
    return 'committed';
  }

  void _deleteRecord(String state, String installationId) {
    final records = _readRecords(state)
        .where((record) => record.installationId != installationId)
        .toList();
    _writeManagementJson(
      io.fs.path.join(state, 'installations.json'),
      <String, Object?>{
        'schemaVersion': 1,
        'installations': [for (final record in records) record.toJson()],
      },
    );
  }

  Future<LifecycleResult> restore({
    required LifecycleResource resource,
    required LifecycleContext context,
    required String backupId,
  }) async {
    final state = context.stateRoot();
    final backup = _backupById(state, backupId, resource.kind);
    _verifyBackup(backup);
    final initial = recordById(context, backup.installationId);
    _requireResource(initial, resource, context, live: false);
    if (!io.fs.path.equals(initial.location, backup.location) ||
        !io.fs.path.equals(initial.nativeRoot, backup.nativeRoot) ||
        initial.baseline.digest == '') {
      throw MambaException(
        'Backup and original installation identity do not match.',
        exitCode: 4,
      );
    }
    if (initial.lifecycle == 'live') {
      _requireUnchanged(initial);
    } else {
      _requireAbsent(initial.location);
    }
    final candidate = await resource.inspect(
      backup.artifactPath,
      context,
      expectedName: initial.name,
      restoringBaseline: resource.kind != ArtifactKind.skillLink,
    );
    if (candidate.nativeForm != initial.nativeForm) {
      throw MambaException(
        'The backup no longer passes its original native form.',
        exitCode: 2,
      );
    }
    await resource.checkUnique(
      context,
      candidate.name,
      nativeDestination: initial.nativeDestination,
      excludeInstallationId: initial.installationId,
      excludePath: initial.location,
    );
    if (context.dryRun) {
      return LifecycleResult(
        command: '${_resourceLabel(resource.kind)} backup restore',
        outcome: 'planned',
        data: <String, Object?>{
          ..._planData('restore', context, initial.location, candidate),
          'installationId': initial.installationId,
          'backupId': backupId,
          'backupExpected': initial.lifecycle == 'live',
          'currentLifecycle': initial.lifecycle,
        },
      );
    }
    _requireApproval(context, 'backup restore');
    return _serialized(context, initial.location, () async {
      final currentBackup = _backupById(state, backupId, resource.kind);
      _verifyBackup(currentBackup);
      final record = recordById(context, backup.installationId);
      if (record.lifecycle == 'live') {
        _requireUnchanged(record);
      } else {
        _requireAbsent(record.location);
      }
      _blockPendingAcrossScopes(context, record.location);
      final transactionId = _newId('trx');
      final transactionPath = io.fs.path.join(
        state,
        'transactions',
        '$transactionId.json',
      );
      final stage = _stagePath(
        record.nativeRoot,
        transactionId,
        resource.kind == ArtifactKind.agentFile
            ? io.fs.path.basename(record.location)
            : record.name,
      );
      final quarantine = _quarantinePath(
        record.nativeRoot,
        transactionId,
        record.location,
      );
      var unpublished = false;
      var published = false;
      var committed = false;
      String? outgoingBackupId;
      try {
        _prepareStaging(record.nativeRoot);
        final linkTarget = _copySource(
          currentBackup.artifactPath,
          stage,
          resource.kind,
          linkDestination: record.location,
        );
        final stagedCandidate = await resource.inspect(
          resource.kind == ArtifactKind.skillLink ? linkTarget! : stage,
          context,
          expectedName: record.name,
          restoringBaseline: resource.kind != ArtifactKind.skillLink,
        );
        _sameCandidate(candidate, stagedCandidate);
        final newBaseline = resource.kind == ArtifactKind.skillLink
            ? _linkBaselineFor(
                record.location,
                io.readLink(stage),
                io.linkKind(stage),
              )
            : _manifest(stage, resource.kind);
        if (newBaseline.digest != currentBackup.baseline.digest ||
            _manifest(currentBackup.artifactPath, resource.kind).digest !=
                currentBackup.baseline.digest) {
          throw MambaException(
            'Backup bytes changed during restore staging.',
            exitCode: 4,
          );
        }
        BackupRecord? outgoing;
        if (record.lifecycle == 'live') {
          outgoing = _createBackup(state, record, transactionId);
          outgoingBackupId = outgoing.backupId;
        }
        final restorePrompts = [
          for (final prompt in currentBackup.derivedPrompts)
            (
              path: prompt.path,
              baseline: prompt.baseline,
              stagedPath: _stagePath(
                io.fs.path.dirname(prompt.path),
                transactionId,
                io.fs.path.basename(prompt.path),
              ),
              wasPresent:
                  io.fs.typeSync(prompt.path, followLinks: false) !=
                  FileSystemEntityType.notFound,
            ),
        ];
        for (final prompt in restorePrompts) {
          if (prompt.wasPresent) {
            _verifyBaseline(
              prompt.path,
              prompt.baseline,
              ArtifactKind.promptTemplate,
            );
            continue;
          }
          io.createDirectory(io.fs.path.dirname(prompt.stagedPath));
          final artifact = [
            for (final entry in currentBackup.derivedPrompts)
              if (io.fs.path.equals(entry.path, prompt.path))
                entry.artifactPath,
          ].single;
          io.copyFile(artifact, prompt.stagedPath);
          _verifyBaseline(
            prompt.stagedPath,
            prompt.baseline,
            ArtifactKind.promptTemplate,
          );
        }
        _writeTransaction(transactionPath, <String, Object?>{
          'schemaVersion': 1,
          'transactionId': transactionId,
          'installationId': record.installationId,
          'backupId': backupId,
          'outgoingBackupId': outgoingBackupId,
          'operation': 'restore',
          'artifactKind': resource.kind.wireName,
          'scope': context.scope.name,
          'location': record.location,
          'nativeRoot': record.nativeRoot,
          'oldRecord': record.toJson(),
          'oldBaseline': record.baseline.toJson(),
          'newBaseline': newBaseline.toJson(),
          'stagedPath': stage,
          'quarantinePath': quarantine,
          'derivedPrompts': [
            for (final prompt in restorePrompts)
              <String, Object?>{
                'path': prompt.path,
                'baseline': prompt.baseline.toJson(),
                'stagedPath': prompt.stagedPath,
                'wasPresent': prompt.wasPresent,
              },
          ],
          'phase': 'prepared',
        });
        if (record.lifecycle == 'live') {
          io.createDirectory(io.fs.path.dirname(quarantine));
          io.rename(record.location, quarantine);
          unpublished = true;
        } else {
          _requireAbsent(record.location);
        }
        _advanceTransaction(
          transactionPath,
          unpublished ? 'quarantined' : 'absentVerified',
        );
        io.createDirectory(record.nativeRoot);
        io.rename(stage, record.location);
        for (final prompt in restorePrompts) {
          if (!prompt.wasPresent) {
            io.createDirectory(io.fs.path.dirname(prompt.path));
            io.rename(prompt.stagedPath, prompt.path);
          }
        }
        published = true;
        _advanceTransaction(transactionPath, 'published');
        _verifyBaseline(record.location, newBaseline, resource.kind);
        for (final prompt in restorePrompts) {
          _verifyBaseline(
            prompt.path,
            prompt.baseline,
            ArtifactKind.promptTemplate,
          );
        }
        if (unpublished) {
          _verifyBaseline(quarantine, record.baseline, record.kind);
        }
        final restored = record.copyWith(
          kind: resource.kind,
          nativeForm: candidate.nativeForm,
          baseline: newBaseline,
          lifecycle: 'live',
          backupIds: [
            ...record.backupIds,
            if (outgoing != null) outgoing.backupId,
          ],
          clearTransaction: true,
        );
        _commitRecords(state, [restored], const <String, Object?>{});
        committed = true;
        _advanceTransaction(transactionPath, 'committedCleanupPending');
        if (unpublished) {
          _verifyBaseline(quarantine, record.baseline, record.kind);
          _advanceTransaction(transactionPath, 'cleanupVerified');
          io.delete(quarantine);
          unpublished = false;
        }
        _advanceTransaction(transactionPath, 'committed');
        _removeIfPresent(io.fs.path.dirname(stage));
        return LifecycleResult(
          command: '${_resourceLabel(resource.kind)} backup restore',
          outcome: 'restored',
          data: <String, Object?>{
            'installationId': record.installationId,
            'transactionId': transactionId,
            'backupId': backupId,
            'outgoingBackupId': outgoingBackupId,
            'location': record.location,
            'modification': 'unchanged',
            'backupRetained': true,
          },
        );
      } catch (error) {
        if (committed) {
          throw MambaException(
            'Restore committed but cleanup is pending; transaction $transactionId, '
            'evidence $transactionPath. $error',
            exitCode: 6,
          );
        }
        if (unpublished || published) {
          final safe = _rollbackRestore(
            record.location,
            quarantine,
            hadOriginal: record.lifecycle == 'live',
            published: published,
            transactionPath: transactionPath,
          );
          if (safe) {
            throw MambaException(
              'Restore failed and the prior lifecycle state was restored; '
              'transaction $transactionId. $error',
              exitCode: 5,
            );
          }
          throw MambaException(
            'Restore requires recovery; transaction $transactionId, '
            'evidence $transactionPath. $error',
            exitCode: 6,
          );
        }
        if (error is MambaException) rethrow;
        throw MambaException(
          'Restore failed before publication; evidence $transactionPath. $error',
        );
      }
    });
  }

  Future<LifecycleResult> backupList(
    LifecycleContext context,
    ArtifactKind kind, {
    ArtifactKind? otherKind,
    Set<ArtifactKind> additionalKinds = const <ArtifactKind>{},
  }) async {
    final backups = _readBackups(context.stateRoot(), <ArtifactKind>{
      kind,
      ?otherKind,
      ...additionalKinds,
    }).where((backup) => backup.retention == 'retained').toList();
    return LifecycleResult(
      command: '${_resourceLabel(kind)} backup list',
      outcome: 'inventoried',
      data: <String, Object?>{
        'scope': context.scope.name,
        'backups': [
          for (final backup in backups)
            <String, Object?>{
              'backupId': backup.backupId,
              'installationId': backup.installationId,
              'transactionId': backup.transactionId,
              'location': backup.location,
              'artifactKind': backup.kind.wireName,
              if (backup.kind == ArtifactKind.skillLink) ...<String, Object?>{
                'nativeLinkKind': backup.baseline.entries.single.nativeKind,
                'linkTarget': backup.baseline.entries.single.target,
                'originalParent': backup.baseline.entries.single.originalParent,
                'targetContentHistory': 'notSnapshot',
              },
              'integrity': _backupIntegrity(backup),
              'retention': backup.retention,
            },
        ],
      },
    );
  }

  Future<LifecycleResult> cleanup({
    required LifecycleResource resource,
    required LifecycleContext context,
    required String backupId,
  }) async {
    final backup = _backupById(context.stateRoot(), backupId, resource.kind);
    final installation = recordById(context, backup.installationId);
    if (backup.retention != 'retained' ||
        !installation.backupIds.contains(backupId) ||
        !io.fs.path.equals(installation.location, backup.location)) {
      throw MambaException(
        'Backup retention or installation evidence does not match.',
        exitCode: 4,
      );
    }
    _verifyBackup(backup);
    if (context.dryRun) {
      return LifecycleResult(
        command: '${_resourceLabel(resource.kind)} backup cleanup',
        outcome: 'planned',
        data: <String, Object?>{
          'operation': 'cleanup',
          'backupId': backupId,
          'installationId': backup.installationId,
          'integrity': 'unchanged',
          'secureErasure': false,
        },
      );
    }
    _requireApproval(context, 'backup cleanup');
    final state = context.stateRoot();
    return _serialized(context, backup.location, () async {
      final current = _backupById(state, backupId, resource.kind);
      _verifyBackup(current);
      _blockPendingAcrossScopes(context, current.location);
      final transactionId = _newId('trx');
      final path = io.fs.path.join(
        state,
        'transactions',
        '$transactionId.json',
      );
      final quarantine = io.fs.path.join(
        state,
        'backups',
        backupId,
        'cleanup-quarantine',
      );
      _writeTransaction(path, <String, Object?>{
        'schemaVersion': 1,
        'transactionId': transactionId,
        'installationId': current.installationId,
        'backupId': backupId,
        'operation': 'cleanup',
        'artifactKind': resource.kind.wireName,
        'scope': context.scope.name,
        'location': current.location,
        'nativeRoot': current.nativeRoot,
        'backupPath': current.artifactPath,
        'quarantinePath': quarantine,
        'phase': 'prepared',
      });
      var quarantined = false;
      var committed = false;
      try {
        io.rename(current.artifactPath, quarantine);
        quarantined = true;
        _advanceTransaction(path, 'quarantined');
        _verifyBaseline(quarantine, current.baseline, resource.kind);
        _writeBackup(current.copyWith(retention: 'cleaned'));
        final record = recordById(context, current.installationId);
        _commitRecords(state, [
          record.copyWith(
            backupIds: record.backupIds.where((id) => id != backupId).toList(),
          ),
        ], const <String, Object?>{});
        committed = true;
        _advanceTransaction(path, 'committedCleanupPending');
        _verifyBaseline(quarantine, current.baseline, resource.kind);
        _advanceTransaction(path, 'cleanupVerified');
        io.delete(quarantine);
        quarantined = false;
        _advanceTransaction(path, 'committed');
      } catch (error) {
        if (committed) {
          throw MambaException(
            'Backup cleanup committed but physical cleanup is pending; '
            'transaction $transactionId, evidence $path. $error',
            exitCode: 6,
          );
        }
        if (quarantined) {
          try {
            _verifyBaseline(quarantine, current.baseline, resource.kind);
            _requireAbsent(current.artifactPath);
            io.rename(quarantine, current.artifactPath);
            _verifyBaseline(
              current.artifactPath,
              current.baseline,
              resource.kind,
            );
            _writeBackup(current.copyWith(retention: 'retained'));
            _advanceTransaction(path, 'failedRestored');
          } on Exception catch (rollbackError) {
            throw MambaException(
              'Backup cleanup requires recovery; transaction $transactionId, '
              'evidence $path. $rollbackError',
              exitCode: 6,
            );
          }
          throw MambaException(
            'Backup cleanup failed and the retained artifact was restored; '
            'transaction $transactionId. $error',
            exitCode: 5,
          );
        }
        if (error is MambaException) rethrow;
        throw MambaException(
          'Backup cleanup failed before mutation; evidence $path. $error',
        );
      }
      return LifecycleResult(
        command: '${_resourceLabel(resource.kind)} backup cleanup',
        outcome: 'cleaned',
        data: <String, Object?>{
          'backupId': backupId,
          'transactionId': transactionId,
          'retention': 'cleaned',
          'secureErasure': false,
        },
      );
    });
  }

  ArtifactBaseline readLinkBaseline(String path) => _linkBaseline(path);

  void validateSkillTree(
    String path, {
    bool restoringBaseline = false,
    Set<String> allowedExtraFolders = const <String>{},
  }) {
    final baseline = _manifest(path, ArtifactKind.skillCopy);
    if (restoringBaseline) return;
    for (final entry in baseline.entries.where(
      (entry) => io.fs.path.dirname(entry.path) == '.',
    )) {
      final name = entry.path;
      if (!const {
            'SKILL.md',
            'references',
            'scripts',
            'assets',
            'agents',
          }.contains(name) &&
          !(allowedExtraFolders.contains(name) && entry.type == 'directory')) {
        throw MambaException(
          'Unsupported Skill root entry: $name. Only SKILL.md, native support '
          'directories, and explicitly approved extra directories are permitted.',
          exitCode: 2,
        );
      }
      final expected = name == 'SKILL.md' ? 'file' : 'directory';
      if (entry.type != expected) {
        throw MambaException(
          'Skill root entry $name must be ${name == 'SKILL.md' ? 'a regular file' : 'a directory'}.',
          exitCode: 2,
        );
      }
    }
  }

  String contentDigest(String path, ArtifactKind kind) =>
      _manifest(path, kind).digest;

  List<InstallationRecord> records(LifecycleContext context) =>
      _readRecords(context.stateRoot());

  Future<void> updateOrigin({
    required LifecycleContext context,
    required String installationId,
    required Map<String, Object?> expectedOrigin,
    required Map<String, Object?> origin,
    InstallationRoute? installationRoute,
  }) async {
    final initial = recordById(context, installationId);
    if (jsonEncode(initial.origin) != jsonEncode(expectedOrigin)) {
      throw MambaException(
        'The reviewed Resource origin changed before association.',
        exitCode: 4,
      );
    }
    if (context.dryRun) return;
    _requireApproval(context, 'Resource origin association');
    await _serialized(context, initial.location, () async {
      final current = recordById(context, installationId);
      if (jsonEncode(current.origin) != jsonEncode(expectedOrigin)) {
        throw MambaException(
          'The reviewed Resource origin changed before association.',
          exitCode: 4,
        );
      }
      _commitRecords(context.stateRoot(), [
        current.copyWith(
          origin: origin,
          installationRoute: installationRoute,
          clearInstallationRoute: installationRoute == null,
        ),
      ], const <String, Object?>{});
    });
  }

  ArtifactKind artifactKindForBackup(
    LifecycleContext context,
    String id,
    Set<ArtifactKind> kinds,
  ) {
    final matches = _readBackups(
      context.stateRoot(),
      kinds,
    ).where((backup) => backup.backupId == id);
    if (matches.length != 1) {
      throw MambaException(
        'No unambiguous retained backup $id exists in the selected scope.',
        exitCode: 4,
      );
    }
    return matches.single.kind;
  }

  ArtifactKind artifactKindForTransaction(
    LifecycleContext context,
    String id,
    Set<ArtifactKind> kinds,
  ) {
    final matches = _readTransactions(
      context.stateRoot(),
      kinds,
    ).where((transaction) => transaction['transactionId'] == id);
    if (matches.length != 1) {
      throw MambaException(
        'No unambiguous transaction $id exists in the selected scope.',
        exitCode: 4,
      );
    }
    return _artifactKindFromWire(matches.single['artifactKind']! as String);
  }

  InstallationRecord installationForBackup(
    LifecycleContext context,
    String id,
    ArtifactKind kind,
  ) {
    final backup = _backupById(context.stateRoot(), id, kind);
    return recordById(context, backup.installationId);
  }

  InstallationRecord recordById(LifecycleContext context, String id) {
    final record = _findRecord(context.stateRoot(), installationId: id);
    if (record == null) {
      throw MambaException(
        'No managed installation $id exists in the selected ${context.scope.name} scope.',
        exitCode: 4,
      );
    }
    return record;
  }

  bool verifyExposure(ExposureRecord exposure) {
    try {
      _verifyBaseline(exposure.path, exposure.baseline, ArtifactKind.skillLink);
      return true;
    } on Exception {
      return false;
    }
  }

  ArtifactBaseline observeBaseline(InstallationRecord record) =>
      _manifest(record.location, record.kind);

  ArtifactBaseline baselineFor(String path, ArtifactKind kind) =>
      _manifest(path, kind);

  ModificationStatus verify(InstallationRecord record) {
    try {
      final type = io.type(record.location, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        return ModificationStatus.missing;
      }
      final actual = _manifest(record.location, record.kind);
      return actual.digest == record.baseline.digest
          ? ModificationStatus.unchanged
          : ModificationStatus.changed;
    } on Exception {
      return ModificationStatus.unableToVerify;
    }
  }

  void _requireReplacementResource(
    InstallationRecord record,
    LifecycleResource resource,
    LifecycleContext context,
  ) {
    final skillConversion =
        (record.kind == ArtifactKind.skillCopy ||
            record.kind == ArtifactKind.skillLink) &&
        (resource.kind == ArtifactKind.skillCopy ||
            resource.kind == ArtifactKind.skillLink);
    if ((record.kind != resource.kind && !skillConversion) ||
        record.lifecycle != 'live') {
      throw MambaException(
        'The stored installation is not eligible for replacement.',
        exitCode: 4,
      );
    }
    _requireSafePath(
      record.location,
      record.nativeRoot,
      allowFinalLink: record.kind == ArtifactKind.skillLink,
    );
    resource.validateAuthority(record, context);
  }

  void _requireResource(
    InstallationRecord record,
    LifecycleResource resource,
    LifecycleContext context, {
    required bool live,
  }) {
    if (record.kind != resource.kind || (live && record.lifecycle != 'live')) {
      throw MambaException(
        'The stored installation is not a live ${_resourceLabel(resource.kind)} artifact.',
        exitCode: 4,
      );
    }
    _requireSafePath(
      record.location,
      record.nativeRoot,
      allowFinalLink: record.kind == ArtifactKind.skillLink,
    );
    resource.validateAuthority(record, context);
  }

  void _requireUnchanged(InstallationRecord record) {
    switch (verify(record)) {
      case ModificationStatus.unchanged:
        return;
      case ModificationStatus.changed:
        throw MambaException(
          'The managed installation changed; implicit rebaseline is forbidden: ${record.location}',
          exitCode: 4,
        );
      case ModificationStatus.missing:
        throw MambaException(
          'The managed installation is missing: ${record.location}',
          exitCode: 4,
        );
      case ModificationStatus.unableToVerify:
      case ModificationStatus.notVerified:
        throw MambaException(
          'The managed installation baseline could not be verified: ${record.location}',
          exitCode: 4,
        );
    }
  }

  BackupRecord _createBackup(
    String state,
    InstallationRecord record,
    String transactionId,
  ) {
    final backupId = _newId('bak');
    final directory = io.fs.path.join(state, 'backups', backupId);
    final artifact = io.fs.path.join(directory, switch (record.kind) {
      ArtifactKind.skillCopy || ArtifactKind.skillCanonical => 'artifact',
      ArtifactKind.skillLink => 'artifact-link.json',
      ArtifactKind.agentFile =>
        'artifact${io.fs.path.extension(record.location)}',
      ArtifactKind.promptTemplate => 'artifact.md',
    });
    _makePrivate(directory);
    if (record.kind == ArtifactKind.skillLink) {
      _writeManagementJson(artifact, record.baseline.toJson());
    } else {
      _copySource(record.location, artifact, record.kind);
    }
    final actual = _manifest(artifact, record.kind);
    if (actual.digest != record.baseline.digest) {
      throw MambaException(
        'The independent backup did not match the owned baseline.',
        exitCode: 4,
      );
    }
    final derived = <BackupDerivedPrompt>[];
    for (var index = 0; index < record.derivedPrompts.length; index++) {
      final prompt = record.derivedPrompts[index];
      if (io.type(prompt.path, followLinks: false) ==
          FileSystemEntityType.notFound) {
        continue;
      }
      final promptArtifact = io.fs.path.join(directory, 'prompt-$index.md');
      io.copyFile(prompt.path, promptArtifact);
      final promptActual = _manifest(
        promptArtifact,
        ArtifactKind.promptTemplate,
      );
      if (promptActual.digest != prompt.baseline.digest) {
        throw MambaException(
          'The independent backup did not match the owned baseline.',
          exitCode: 4,
        );
      }
      derived.add(
        BackupDerivedPrompt(
          path: prompt.path,
          baseline: prompt.baseline,
          artifactPath: promptArtifact,
        ),
      );
    }
    final backup = BackupRecord(
      backupId: backupId,
      installationId: record.installationId,
      transactionId: transactionId,
      kind: record.kind,
      scope: record.scope,
      location: record.location,
      nativeRoot: record.nativeRoot,
      baseline: record.baseline,
      artifactPath: artifact,
      retention: 'retained',
      canonicalRecord: record.kind == ArtifactKind.skillCanonical
          ? record
          : null,
      derivedPrompts: derived,
    );
    _writeBackup(backup);
    return backup;
  }

  void _writeBackup(BackupRecord backup) {
    final state = io.fs.path.dirname(
      io.fs.path.dirname(io.fs.path.dirname(backup.artifactPath)),
    );
    _writeManagementJson(
      io.fs.path.join(state, 'backups', backup.backupId, 'backup.json'),
      backup.toJson(),
    );
  }

  List<BackupRecord> _readBackups(String state, Set<ArtifactKind> kinds) {
    return runZoned(() {
      final root = io.fs.path.join(state, 'backups');
      if (io.type(root, followLinks: false) == FileSystemEntityType.notFound) {
        return <BackupRecord>[];
      }
      if (io.type(root, followLinks: false) != FileSystemEntityType.directory) {
        throw MambaException(
          'Backup storage is not a directory: $root',
          exitCode: 4,
        );
      }
      final result = <BackupRecord>[];
      for (final directory in io.list(root)) {
        if (io.type(directory.path, followLinks: false) !=
            FileSystemEntityType.directory) {
          throw MambaException(
            'Unexpected entry in backup storage: ${directory.path}',
            exitCode: 4,
          );
        }
        final metadata = io.fs.path.join(directory.path, 'backup.json');
        if (io.type(metadata, followLinks: false) ==
            FileSystemEntityType.notFound) {
          throw MambaException(
            'Backup metadata is missing: $metadata',
            exitCode: 4,
          );
        }
        final backup = _decodeBackup(metadata, state);
        if (kinds.contains(backup.kind)) result.add(backup);
      }
      result.sort((left, right) => left.backupId.compareTo(right.backupId));
      return result;
    }, zoneValues: <Object, Object?>{_metadataBudgetZone: _MetadataBudget()});
  }

  BackupRecord _backupById(String state, String id, ArtifactKind kind) {
    final metadata = io.fs.path.join(state, 'backups', id, 'backup.json');
    if (!RegExp(r'^bak_[a-f0-9]{32}$').hasMatch(id) ||
        io.type(metadata, followLinks: false) ==
            FileSystemEntityType.notFound) {
      throw MambaException(
        'No retained backup $id exists in the selected scope.',
        exitCode: 4,
      );
    }
    final backup = _decodeBackup(metadata, state);
    if (backup.backupId != id || backup.kind != kind) {
      throw MambaException(
        'Backup identity or artifact kind does not match.',
        exitCode: 4,
      );
    }
    return backup;
  }

  BackupRecord _decodeBackup(String metadata, String state) {
    try {
      return BackupRecord.fromJson(_readManagementJson(metadata), state);
    } on FormatException catch (error) {
      throw MambaException(
        'Invalid backup record $metadata: ${error.message}',
        exitCode: 4,
      );
    }
  }

  String _backupIntegrity(BackupRecord backup) {
    try {
      _verifyBackup(backup);
      return 'unchanged';
    } on Exception {
      return 'unableToVerify';
    }
  }

  void _verifyBackup(BackupRecord backup) {
    if (backup.retention != 'retained') {
      throw MambaException('The backup is not retained.', exitCode: 4);
    }
    if (_manifest(backup.artifactPath, backup.kind).digest !=
        backup.baseline.digest) {
      throw MambaException(
        'The retained backup is changed or ambiguous.',
        exitCode: 4,
      );
    }
  }

  void _advanceTransaction(String path, String phase) {
    _writeTransaction(path, <String, Object?>{
      ..._readTransaction(path),
      'phase': phase,
    });
  }

  String _quarantinePath(
    String nativeRoot,
    String transactionId,
    String location,
  ) => io.fs.path.join(
    io.fs.path.dirname(nativeRoot),
    '.agent-resource',
    'quarantine',
    transactionId,
    io.fs.path.basename(location),
  );

  bool _rollbackReplacement(
    String location,
    String quarantine,
    bool published,
    String transactionPath,
  ) {
    try {
      final transaction = _readTransaction(transactionPath);
      final kind = _artifactKindFromWire(
        transaction['artifactKind']! as String,
      );
      final oldRecord = transaction['oldRecord'] == null
          ? null
          : InstallationRecord.fromJson(transaction['oldRecord']);
      final oldKind = oldRecord?.kind ?? kind;
      if (io.type(location, followLinks: false) !=
          FileSystemEntityType.notFound) {
        if (!published) return false;
        _verifyBaseline(
          location,
          ArtifactBaseline.fromJson(transaction['newBaseline']),
          kind,
        );
        final failedNew = '$quarantine.failed-new';
        _requireAbsent(failedNew);
        io.rename(location, failedNew);
      }
      if (io.type(location, followLinks: false) ==
              FileSystemEntityType.notFound &&
          io.type(quarantine, followLinks: false) !=
              FileSystemEntityType.notFound) {
        _verifyBaseline(
          quarantine,
          ArtifactBaseline.fromJson(transaction['oldBaseline']),
          oldKind,
        );
        io.rename(quarantine, location);
      }
      if (io.type(location, followLinks: false) ==
          FileSystemEntityType.notFound) {
        return false;
      }
      _verifyBaseline(
        location,
        ArtifactBaseline.fromJson(transaction['oldBaseline']),
        oldKind,
      );
      _advanceTransaction(transactionPath, 'failedRestored');
      return true;
    } on Exception {
      return false;
    }
  }

  bool _rollbackRestore(
    String location,
    String quarantine, {
    required bool hadOriginal,
    required bool published,
    required String transactionPath,
  }) {
    try {
      final transaction = _readTransaction(transactionPath);
      final kind = _artifactKindFromWire(
        transaction['artifactKind']! as String,
      );
      final oldRecord = transaction['oldRecord'] == null
          ? null
          : InstallationRecord.fromJson(transaction['oldRecord']);
      final oldKind = oldRecord?.kind ?? kind;
      if (io.type(location, followLinks: false) !=
          FileSystemEntityType.notFound) {
        if (!published) return false;
        _verifyBaseline(
          location,
          ArtifactBaseline.fromJson(transaction['newBaseline']),
          kind,
        );
        final failedNew = '$quarantine.failed-new';
        _requireAbsent(failedNew);
        io.rename(location, failedNew);
      }
      if (hadOriginal) {
        if (io.type(location, followLinks: false) !=
            FileSystemEntityType.notFound) {
          return false;
        }
        _verifyBaseline(
          quarantine,
          ArtifactBaseline.fromJson(transaction['oldBaseline']),
          oldKind,
        );
        io.rename(quarantine, location);
        _verifyBaseline(
          location,
          ArtifactBaseline.fromJson(transaction['oldBaseline']),
          oldKind,
        );
      } else if (io.type(location, followLinks: false) !=
          FileSystemEntityType.notFound) {
        return false;
      }
      for (final prompt in _transactionPrompts(transaction)) {
        if (!prompt.wasPresent &&
            io.type(prompt.path, followLinks: false) !=
                FileSystemEntityType.notFound) {
          _verifyBaseline(
            prompt.path,
            prompt.baseline,
            ArtifactKind.promptTemplate,
          );
          io.delete(prompt.path);
        }
      }
      _advanceTransaction(transactionPath, 'failedRestored');
      return true;
    } on Exception {
      return false;
    }
  }

  bool _rollbackRemoval(
    String location,
    String quarantine,
    String transactionPath,
  ) {
    try {
      if (io.type(location, followLinks: false) !=
          FileSystemEntityType.notFound) {
        return false;
      }
      final transaction = _readTransaction(transactionPath);
      final kind = _artifactKindFromWire(
        transaction['artifactKind']! as String,
      );
      final baseline = ArtifactBaseline.fromJson(transaction['oldBaseline']);
      _verifyBaseline(quarantine, baseline, kind);
      for (final prompt in _transactionPrompts(transaction)) {
        final promptQuarantine = prompt.quarantinePath;
        if (promptQuarantine != null &&
            io.type(promptQuarantine, followLinks: false) !=
                FileSystemEntityType.notFound &&
            io.type(prompt.path, followLinks: false) ==
                FileSystemEntityType.notFound) {
          _verifyBaseline(
            promptQuarantine,
            prompt.baseline,
            ArtifactKind.promptTemplate,
          );
        }
      }
      io.rename(quarantine, location);
      for (final prompt in _transactionPrompts(transaction)) {
        final promptQuarantine = prompt.quarantinePath;
        if (promptQuarantine != null &&
            io.type(promptQuarantine, followLinks: false) !=
                FileSystemEntityType.notFound) {
          _requireAbsent(prompt.path);
          io.createDirectory(io.fs.path.dirname(prompt.path));
          io.rename(promptQuarantine, prompt.path);
        }
      }
      _verifyBaseline(location, baseline, kind);
      _advanceTransaction(transactionPath, 'failedRestored');
      return true;
    } on Exception {
      return false;
    }
  }

  void _blockPendingAcrossScopes(
    LifecycleContext context,
    String location, {
    Set<String> validatedPaths = const {},
  }) {
    for (final state in _coordinationStates(context)) {
      _blockPending(
        state,
        location,
        validatedPaths: validatedPaths,
        expectedScope:
            io.fs.path.equals(state, context.stateRoot(LifecycleScope.project))
            ? 'project'
            : 'user',
      );
    }
  }

  /// Refuses a mutation that a pending transaction or authoring transaction
  /// reserves at one of the locations.
  ///
  /// The check is the location bound guard of the ordinary mutation paths. It
  /// complements [checkPendingConversions], which binds the identities and
  /// the participant authority.
  void checkPendingMutations(
    LifecycleContext context, {
    Iterable<String> locations = const [],
    Set<String> validatedPaths = const {},
  }) {
    for (final location in locations) {
      _blockPendingAcrossScopes(
        context,
        location,
        validatedPaths: validatedPaths,
      );
    }
  }

  /// Checks persisted participants, not the current occupant. Call while
  /// holding lifecycle coordination whenever the check protects a write.
  void checkPendingConversions(
    LifecycleContext context, {
    Iterable<String> locations = const [],
    Set<String> installationIds = const {},
    Set<String> packKeys = const {},
    Set<String> validatedRecoveryPaths = const {},
    Set<String> excludedAuthoringEvidencePaths = const {},
    Set<String> excludedConfigurationEvidencePaths = const {},
    Set<String> excludedRouteEvidencePaths = const {},
    ({
      ArtifactKind kind,
      String name,
      List<String> roots,
      String? nativeProfile,
    })?
    uniqueness,
  }) {
    try {
      ConfigurationPublicationService(
        fileSystem: io.fs,
        state: this,
      ).checkReservations(
        locations,
        excluded: excludedConfigurationEvidencePaths,
      );
      _blockPendingAuthoring(
        context,
        locations: locations,
        excluded: excludedAuthoringEvidencePaths,
        uniqueness: uniqueness,
      );
      _blockPendingInverseRestores(
        _coordinationStates(context),
        locations: locations,
        installationIds: installationIds,
        packKeys: packKeys,
        validatedPaths: validatedRecoveryPaths,
      );
      final touchedIds = <String>{...installationIds};
      bool overlaps(String path) =>
          locations.any((location) => _pathsOverlap(location, path));
      // Resolve IDs only when evidence exists. Parent-only state need not have
      // an installation ledger; direct paths still reserve those participants.
      for (final state in _coordinationStates(context)) {
        if (io.type(
              io.fs.path.join(state, 'installations.json'),
              followLinks: false,
            ) ==
            FileSystemEntityType.notFound) {
          continue;
        }
        for (final record in _readRecords(state)) {
          if (overlaps(record.location) ||
              record.exposures.any((e) => overlaps(e.path))) {
            touchedIds.add(record.installationId);
          }
        }
      }
      for (final state in _coordinationStates(context)) {
        _blockPendingRoutes(
          state,
          locations: locations,
          installationIds: touchedIds,
          packKeys: packKeys,
          excluded: excludedRouteEvidencePaths,
          expectedScope:
              io.fs.path.equals(
                state,
                context.stateRoot(LifecycleScope.project),
              )
              ? 'project'
              : 'user',
        );
      }
      bool conflicts(ConversionEvidence evidence) {
        final snapshot = evidence.observations['coordinatorSourceRecord'];
        if (snapshot is Map) {
          final origin = snapshot['origin'];
          if (origin is Map && packKeys.contains(origin['packKey'])) {
            return true;
          }
        }
        for (final participant in [evidence.source, evidence.target]) {
          if (overlaps(participant.location) ||
              touchedIds.contains(participant.identity?.installationId) ||
              touchedIds.contains(
                participant.ownershipBefore?.installationId,
              ) ||
              touchedIds.contains(participant.ownershipAfter?.installationId) ||
              packKeys.contains(participant.membershipBefore?.source) ||
              packKeys.contains(participant.membershipAfter?.source)) {
            return true;
          }
          final unique = uniqueness;
          if (unique == null) continue;
          if (unique.nativeProfile != null &&
              participant.nativeProfile != null &&
              participant.nativeProfile != unique.nativeProfile) {
            continue;
          }
          final skill = participant.artifactKind.startsWith('skill-');
          if (skill != unique.kind.wireName.startsWith('skill-') ||
              (!skill && participant.artifactKind != unique.kind.wireName)) {
            continue;
          }
          if (!unique.roots.any(
            (root) => _pathsOverlap(root, participant.location),
          )) {
            continue;
          }
          final reservedName =
              evidence.observations[participant.role ==
                      ConversionParticipantRole.source
                  ? 'coordinatorSourceName'
                  : 'coordinatorTargetName'];
          if (!skill && reservedName is! String) {
            // Legacy or incomplete intent cannot prove a visible name free.
            // Resolve its coordinator first: terminal intent can be released,
            // but a nonterminal transaction still reserves this native root.
            return true;
          }
          final names = {
            if (reservedName is String) reservedName,
            if (skill) io.fs.path.basename(participant.location),
            if (participant.role == ConversionParticipantRole.source &&
                snapshot is Map &&
                snapshot['name'] is String)
              snapshot['name'] as String,
          };
          if (names.any(
            (name) => participant.nativeProfile == 'pi'
                ? name.toLowerCase() == unique.name.toLowerCase()
                : name == unique.name,
          )) {
            return true;
          }
        }
        return false;
      }

      var entries = 0;
      for (final state in _coordinationStates(context)) {
        for (final directory in const [
          'conversions',
          'conversion-participants',
        ]) {
          final root = io.fs.path.join(state, directory);
          _requireUnlinkedCoordinationPath(root);
          final type = io.type(root, followLinks: false);
          if (type == FileSystemEntityType.notFound) continue;
          if (type != FileSystemEntityType.directory) {
            throw const FormatException(
              'Conversion authority is not a directory.',
            );
          }
          final visited = <String>{};
          for (final entry in io.list(root)) {
            if (++entries > maxManagementNodes) {
              throw const FormatException('Too many conversion participants.');
            }
            final path =
                io.type(entry.path, followLinks: false) ==
                    FileSystemEntityType.directory
                ? '${entry.path}.json'
                : entry.path;
            if (!visited.add(path)) continue;
            // The recovery coordinator has already validated its own authority,
            // including a permitted torn-preparation fallback. All other
            // transactions still have to prove they do not conflict.
            if (validatedRecoveryPaths.any(
              (validated) => io.fs.path.equals(path, validated),
            )) {
              continue;
            }
            var evidence = _readConversionParticipant(path);
            if (directory == 'conversion-participants') {
              // Unrelated projects need not be available to mutate an independent
              // resource. The immutable intent is enough to decide relevance.
              if (!conflicts(evidence)) continue;
              final authority = _object(
                evidence.observations['coordinatorContext'],
                'coordinator context',
              );
              // The participant reference is written into the scope that does
              // not coordinate the transaction. The coordinator's own scope is
              // the recorded target scope, and the coordinator's state root is
              // the absolute path of that scope in the coordinator's context.
              final coordinatorState = _absolutePath(
                _string(
                  authority,
                  evidence.createdScope == 'project'
                      ? 'projectState'
                      : 'userState',
                ),
              );
              final marker = evidence;
              evidence = _readConversionParticipant(
                io.fs.path.join(
                  coordinatorState,
                  'conversions',
                  '${evidence.transactionId}.json',
                ),
              );
              if (marker.digest != evidence.initialIntent.digest) {
                throw const FormatException(
                  'The participant does not bind its coordinator intent.',
                );
              }
            }
            if (evidence.phase == ConversionEvidencePhase.completed ||
                evidence.phase == ConversionEvidencePhase.rolledBack) {
              continue;
            }
            if (conflicts(evidence)) {
              throw MambaException(
                'Pending coordinated transaction ${evidence.transactionId} blocks this mutation.',
                exitCode: 6,
              );
            }
          }
        }
      }
    } on MambaException {
      // A pending conflict, a linked coordination path and an unreadable
      // authority are three different refusals. Re-wrapping a precise refusal
      // would report a resolved conflict as missing authority.
      rethrow;
    } on Exception catch (error) {
      throw MambaException(
        'Coordinated mutation authority is unavailable: $error',
        exitCode: 6,
      );
    }
  }

  /// Refuses a mutation that a pending inverse restore reserves.
  ///
  /// The inverse restore of a completed conversion reserves its original
  /// source, its converted target and the identities of both participants
  /// until the inverse transaction is terminal. An old mutator of any scope
  /// therefore cannot change a reserved path or identity while the inverse
  /// restore is pending. A corrupt or unreadable inverse authority is not
  /// evidence of a free state: it refuses the mutation.
  void _blockPendingInverseRestores(
    Iterable<String> states, {
    Iterable<String> locations = const [],
    Set<String> installationIds = const {},
    Set<String> packKeys = const {},
    Set<String> validatedPaths = const {},
    String? location,
  }) {
    for (final state in states) {
      final root = io.fs.path.join(state, conversionRestoreDirectoryName);
      _requireUnlinkedCoordinationPath(root);
      final type = io.type(root, followLinks: false);
      if (type == FileSystemEntityType.notFound) continue;
      if (type != FileSystemEntityType.directory) {
        throw const FormatException(
          'Inverse restore authority is not a directory.',
        );
      }
      for (final entry in io.list(root)) {
        if (io.type(entry.path, followLinks: false) !=
            FileSystemEntityType.file) {
          continue;
        }
        if (io.fs.path.extension(entry.path) != '.json') continue;
        if (validatedPaths.any(
          (validated) => io.fs.path.equals(entry.path, validated),
        )) {
          continue;
        }
        final evidence = _readInverseRestoreEvidence(entry.path);
        if (evidence.phase == ConversionRestorePhase.completed ||
            evidence.phase == ConversionRestorePhase.rolledBack) {
          continue;
        }
        final candidates = <String>[?location, ...locations];
        final reserved = candidates.any(
          (candidate) =>
              _pathsOverlap(candidate, evidence.sourceLocation) ||
              _pathsOverlap(candidate, evidence.targetLocation),
        );
        final reservedIdentity =
            installationIds.contains(evidence.sourceInstallationId) ||
            installationIds.contains(evidence.targetInstallationId);
        final reservedPack = evidence.packKeys.any(packKeys.contains);
        if (reserved || reservedIdentity || reservedPack) {
          throw MambaException(
            'A pending inverse restore ${evidence.restoreId} blocks this '
            'mutation.',
            exitCode: 6,
          );
        }
      }
    }
  }

  /// Reads one inverse restore evidence document.
  ConversionRestoreEvidence _readInverseRestoreEvidence(String path) {
    _requireUnlinkedCoordinationPath(path);
    if (io.type(path, followLinks: false) != FileSystemEntityType.file) {
      throw const FormatException('Missing inverse restore evidence.');
    }
    final bytes = io.read(path, maxConversionRestoreEvidenceBytes);
    _chargeManagementBytes(bytes.length, Zone.current);
    final ConversionRestoreEvidence evidence;
    try {
      evidence = ConversionRestoreEvidence.decode(utf8.decode(bytes));
    } on FormatException catch (error) {
      throw FormatException(
        'Invalid inverse restore evidence: ${error.message}',
      );
    }
    if (io.fs.path.basename(path) != '${evidence.restoreId}.json') {
      throw const FormatException(
        'Inverse restore evidence identity mismatch.',
      );
    }
    return evidence;
  }

  ConversionEvidence _readConversionParticipant(String path) {
    _requireUnlinkedCoordinationPath(path);
    if (io.type(path, followLinks: false) != FileSystemEntityType.file) {
      throw const FormatException('Missing conversion participant evidence.');
    }
    final bytes = io.read(path, maxConversionEvidenceBytes);
    _chargeManagementBytes(bytes.length, Zone.current);
    final evidence = ConversionEvidence.decode(utf8.decode(bytes));
    if (io.fs.path.basename(path) != '${evidence.transactionId}.json') {
      throw const FormatException('Conversion evidence identity mismatch.');
    }
    return evidence;
  }

  void _requireUnlinkedCoordinationPath(String path) {
    for (final component in skillPathComponents(
      path,
      base: io.fs.path.rootPrefix(path),
      fs: io.fs,
    )) {
      if (io.type(component, followLinks: false) == FileSystemEntityType.link) {
        throw MambaException(
          'Linked coordination authority: $component',
          exitCode: 6,
        );
      }
    }
  }

  bool _pathsOverlap(String first, String second) =>
      io.fs.path.equals(first, second) ||
      io.fs.path.isWithin(first, second) ||
      io.fs.path.isWithin(second, first);

  List<String> _coordinationStates(LifecycleContext context) {
    final states = <String>{};
    for (final scope in const [LifecycleScope.project, LifecycleScope.user]) {
      try {
        states.add(context.stateRoot(scope));
      } on MambaException {
        if (scope == context.scope) rethrow;
        // An unrelated scope with no resolvable state context must not block
        // an independent operation. When configured, it shares both locks. A
        // coordinated transaction stays visible through the scope that holds
        // its evidence or its participant reference, so an unresolved scope
        // cannot hide a reservation.
      }
    }
    return states.toList();
  }

  void _blockPendingRoutes(
    String state, {
    Iterable<String> locations = const [],
    Set<String> installationIds = const {},
    Set<String> packKeys = const {},
    Set<String> excluded = const {},
    String? expectedScope,
  }) {
    final root = io.fs.path.join(state, 'transactions');
    _requireUnlinkedCoordinationPath(root);
    final type = io.type(root, followLinks: false);
    if (type == FileSystemEntityType.notFound) return;
    if (type != FileSystemEntityType.directory) {
      throw MambaException(
        'Transaction authority is not a directory.',
        exitCode: 6,
      );
    }
    for (final file in io.list(root)) {
      if (io.fs.path.extension(file.path) != '.json') continue;
      _requireUnlinkedCoordinationPath(file.path);
      final raw = _readTransaction(file.path);
      if (raw['operation'] != 'cross-route') continue;
      try {
        final bytes = io.read(file.path, maxManagementDocumentBytes);
        final evidence = RouteJournalEvidence.decode(
          utf8.decode(bytes),
          io.fs.path,
        ).toJson();
        if (io.fs.path.basenameWithoutExtension(file.path) !=
                evidence['transactionId'] ||
            expectedScope != null && evidence['scope'] != expectedScope) {
          throw const FormatException('Route journal authority mismatch.');
        }
        if (const {
              RouteJournalPhase.completed,
              RouteJournalPhase.rolledBack,
            }.contains(RouteJournalPhase.parse(evidence['phase'])) ||
            excluded.contains(file.path)) {
          continue;
        }
        final records = [
          for (final item in evidence['oldRecords'] as List)
            InstallationRecord.fromJson(item),
          for (final item in evidence['newRecords'] as List)
            InstallationRecord.fromJson(item),
        ];
        if (records.any(
          (record) =>
              installationIds.contains(record.installationId) ||
              packKeys.contains(record.installationRoute!.packKey) ||
              locations.any(
                (location) =>
                    _pathsOverlap(location, record.location) ||
                    record.exposures.any(
                      (exposure) => _pathsOverlap(location, exposure.path),
                    ),
              ),
        )) {
          throw MambaException(
            'Pending route transaction ${evidence['transactionId']} blocks this mutation.',
            exitCode: 6,
          );
        }
      } on MambaException {
        rethrow;
      } on Exception catch (error) {
        throw MambaException(
          'Invalid route transaction evidence ${file.path}: $error',
          exitCode: 6,
        );
      }
    }
  }

  void _blockPending(
    String state,
    String location, {
    Set<String> validatedPaths = const {},
    required String expectedScope,
  }) {
    _blockPendingRoutes(
      state,
      locations: [location],
      expectedScope: expectedScope,
    );
    _blockPendingInverseRestores(
      <String>[state],
      location: location,
      validatedPaths: validatedPaths,
    );
    final root = io.fs.path.join(state, 'transactions');
    if (io.type(root, followLinks: false) != FileSystemEntityType.notFound) {
      for (final file in io.list(root)) {
        if (io.fs.path.extension(file.path) != '.json') continue;
        final transaction = _readTransaction(file.path);
        final phase = transaction['phase'];
        const terminal = ['committed', 'rolledBack', 'failedRestored'];
        if (terminal.contains(phase)) continue;
        final reservesPrompt =
            transaction['operation'] == 'canonical-replace' &&
            transaction['changes'] is List &&
            (transaction['changes']! as List).any(
              (change) =>
                  change is Map &&
                  change['artifactKind'] == 'prompt-template' &&
                  change['location'] is String &&
                  _pathsOverlap(change['location'] as String, location),
            );
        if (reservesPrompt ||
            (transaction['location'] is String &&
                io.fs.path.equals(
                  transaction['location']! as String,
                  location,
                ))) {
          throw MambaException(
            'A pending transaction blocks this installation: ${transaction['transactionId']}',
            exitCode: 6,
          );
        }
      }
    }
    _blockPendingAuthoringIn(state, location: location);
  }

  /// Refuses a mutation that a pending ordinary authoring transaction
  /// reserves.
  ///
  /// The exclusion names the exact evidence document of one validated
  /// transaction: it never exempts another scope that happens to carry the
  /// same identity, and it never disables the guard for the other
  /// transactions of the scope.
  void _blockPendingAuthoring(
    LifecycleContext context, {
    Iterable<String> locations = const [],
    Set<String> excluded = const {},
    ({
      ArtifactKind kind,
      String name,
      List<String> roots,
      String? nativeProfile,
    })?
    uniqueness,
  }) {
    for (final state in _coordinationStates(context)) {
      _blockPendingAuthoringIn(
        state,
        locations: locations,
        excluded: excluded,
        uniqueness: uniqueness,
      );
    }
  }

  /// Refuses a mutation that a pending ordinary authoring transaction of one
  /// state reserves.
  void _blockPendingAuthoringIn(
    String state, {
    String? location,
    Iterable<String> locations = const [],
    Set<String> excluded = const {},
    ({
      ArtifactKind kind,
      String name,
      List<String> roots,
      String? nativeProfile,
    })?
    uniqueness,
  }) {
    final candidates = <String>[?location, ...locations];
    final directory = io.fs.path.join(state, authoringTransactionDirectoryName);
    for (final record in pendingAuthoringTransactions(io.fs, directory)) {
      final reserved = record.reserves(io.fs, candidates);
      if (reserved) {
        if (excluded.contains(record.documentPath)) {
          // The validated authority of the caller reserves this location:
          // its own recovery is not blocked by itself.
          continue;
        }
        throw MambaException(
          'A pending authoring transaction ${record.transactionId} blocks '
          'this mutation.',
          exitCode: 6,
        );
      }
      final unique = uniqueness;
      if (unique == null) continue;
      final name = record.nativeName;
      if (name == null || record.root == null) continue;
      if (!unique.roots.any((root) => _pathsOverlap(root, record.root!))) {
        continue;
      }
      if (unique.nativeProfile != null &&
          record.profile != unique.nativeProfile) {
        continue;
      }
      if (record.profile == 'pi'
          ? name.toLowerCase() == unique.name.toLowerCase()
          : name == unique.name) {
        throw MambaException(
          'A pending authoring transaction ${record.transactionId} reserves '
          'the native name ${unique.name}.',
          exitCode: 6,
        );
      }
    }
  }

  Future<_InstallPreparation> _prepareInstall(
    LifecycleResource resource,
    LifecycleContext context,
    String source,
    String location,
    String nativeRoot,
    String nativeDestination,
  ) async {
    _requireSafePath(
      location,
      nativeRoot,
      allowFinalLink: resource.kind == ArtifactKind.skillLink,
    );
    _requireSourceDistinct(source, location, nativeRoot, context.stateRoot());
    final candidate = await resource.inspect(source, context);
    if ((resource.kind == ArtifactKind.skillCopy ||
            resource.kind == ArtifactKind.skillLink ||
            resource.kind == ArtifactKind.skillCanonical) &&
        io.fs.path.basename(location) != candidate.name) {
      throw MambaException(
        'The Skill destination name must match the declared name.',
        exitCode: 2,
      );
    }
    final sourceDigest = _manifest(source, _contentKind(resource.kind)).digest;
    _requireAbsent(location);
    await resource.checkUnique(
      context,
      candidate.name,
      nativeDestination: nativeDestination,
    );
    return _InstallPreparation(candidate, sourceDigest);
  }

  ArtifactBaseline _linkBaseline(String path) {
    final type = io.type(path, followLinks: false);
    if (type == FileSystemEntityType.file &&
        io.fs.path.basename(path) == 'artifact-link.json') {
      final baseline = ArtifactBaseline.fromJson(_readManagementJson(path));
      if (baseline.entries.length != 1 ||
          baseline.entries.single.type != 'link') {
        throw MambaException(
          'Invalid entry-only link backup evidence.',
          exitCode: 4,
        );
      }
      return baseline;
    }
    if (type != FileSystemEntityType.link) {
      throw MambaException(
        'A linked Skill baseline requires a supported top-level directory link.',
        exitCode: 4,
      );
    }
    final target = io.readLink(path);
    final nativeKind = io.linkKind(path);
    return ArtifactBaseline([
      BaselineEntry(
        path: '.',
        type: 'link',
        length: 0,
        sha256: null,
        executable: false,
        readOnly: false,
        target: target,
        nativeKind: nativeKind,
        originalParent: io.fs.path.normalize(io.fs.path.dirname(path)),
      ),
    ]);
  }

  String? _copySource(
    String source,
    String stage,
    ArtifactKind kind, {
    String? linkDestination,
  }) {
    _requireAbsent(stage);
    if (kind == ArtifactKind.skillLink) {
      io.createDirectory(io.fs.path.dirname(stage));
      final sourceType = io.type(source, followLinks: false);
      final String target;
      final String? originalParent;
      if (sourceType == FileSystemEntityType.link) {
        target = io.readLink(source);
        originalParent = io.fs.path.normalize(io.fs.path.dirname(source));
      } else if (sourceType == FileSystemEntityType.file &&
          io.fs.path.basename(source) == 'artifact-link.json') {
        final entry = _linkBaseline(source).entries.single;
        target = entry.target!;
        originalParent = entry.originalParent;
      } else if (sourceType == FileSystemEntityType.directory) {
        target = source;
        originalParent = null;
      } else {
        throw MambaException(
          'A linked Skill source must be an ordinary directory or verified entry backup.',
          exitCode: 4,
        );
      }
      final absolute = io.fs.path.isAbsolute(target) || originalParent == null
          ? io.fs.path.normalize(target)
          : io.fs.path.normalize(io.fs.path.join(originalParent, target));
      final destination = linkDestination ?? source;
      final stagedTarget = io.fs.path.isAbsolute(target)
          ? absolute
          : io.fs.path.normalize(
              io.fs.path.relative(
                absolute,
                from: io.fs.path.dirname(destination),
              ),
            );
      io.createLink(stage, stagedTarget);
      return absolute;
    }
    if (kind == ArtifactKind.agentFile) {
      io.createDirectory(io.fs.path.dirname(stage));
      io.copyFile(source, stage);
      return null;
    }
    _copyTree(source, stage);
    return null;
  }

  ArtifactBaseline _linkBaselineFor(
    String location,
    String target,
    String nativeKind,
  ) => ArtifactBaseline([
    BaselineEntry(
      path: '.',
      type: 'link',
      length: 0,
      sha256: null,
      executable: false,
      readOnly: false,
      target: target,
      nativeKind: nativeKind,
      originalParent: io.fs.path.normalize(io.fs.path.dirname(location)),
    ),
  ]);

  void _copyTree(String source, String destination) {
    io.createDirectory(destination);
    var entries = 0;
    var bytes = 0;
    void copy(String from, String to, int depth) {
      if (depth > maxSkillDepth) {
        throw MambaException(
          'The Skill tree exceeds the depth-32 budget.',
          exitCode: 3,
        );
      }
      for (final entity in io.list(from)) {
        entries++;
        if (entries > maxSkillEntries) {
          throw MambaException(
            'The Skill tree exceeds the 10,000-entry budget.',
            exitCode: 3,
          );
        }
        final target = io.fs.path.join(to, io.fs.path.basename(entity.path));
        final type = io.type(entity.path, followLinks: false);
        switch (type) {
          case FileSystemEntityType.directory:
            io.createDirectory(target);
            copy(entity.path, target, depth + 1);
          case FileSystemEntityType.file:
            final length = io.fs.file(entity.path).lengthSync();
            if (length > maxSkillFileBytes) {
              throw MambaException(
                'A Skill file exceeds the 64 MiB budget.',
                exitCode: 3,
              );
            }
            bytes += length;
            if (bytes > maxSkillAggregateBytes) {
              throw MambaException(
                'The Skill tree exceeds the 256 MiB aggregate budget.',
                exitCode: 3,
              );
            }
            io.copyFile(entity.path, target);
          default:
            throw MambaException(
              'Linked and unsupported Skill entries cannot be copied: ${entity.path}',
              exitCode: 4,
            );
        }
      }
    }

    copy(source, destination, 0);
  }

  ArtifactBaseline _manifest(String path, ArtifactKind kind) {
    if (kind == ArtifactKind.skillLink) return _linkBaseline(path);
    final entries = <BaselineEntry>[];
    var aggregate = 0;
    var count = 0;
    void visit(String current, String relative, int depth) {
      if (depth > maxSkillDepth) {
        throw MambaException(
          'The resource exceeds the depth-32 budget.',
          exitCode: 3,
        );
      }
      final type = io.type(current, followLinks: false);
      if (type == FileSystemEntityType.link) {
        throw MambaException(
          'Linked resource entries are unsupported: $current',
          exitCode: 4,
        );
      }
      final stat = io.fs.statSync(current);
      final executable = !Platform.isWindows && stat.mode & 0x49 != 0;
      final readOnly = Platform.isWindows && stat.mode & 0x92 == 0;
      if (type == FileSystemEntityType.file) {
        final bytes = io.read(current, maxSkillFileBytes);
        if (bytes.length > maxSkillFileBytes) {
          throw MambaException(
            'A resource file exceeds the 64 MiB budget.',
            exitCode: 3,
          );
        }
        aggregate += bytes.length;
        if (aggregate > maxSkillAggregateBytes) {
          throw MambaException(
            'The resource exceeds the 256 MiB aggregate budget.',
            exitCode: 3,
          );
        }
        entries.add(
          BaselineEntry(
            path: relative,
            type: 'file',
            length: bytes.length,
            sha256: sha256.convert(bytes).toString(),
            executable: executable,
            readOnly: readOnly,
          ),
        );
        return;
      }
      if (type != FileSystemEntityType.directory) {
        throw MambaException(
          'Unsupported resource entry type: $current',
          exitCode: 4,
        );
      }
      if (kind == ArtifactKind.agentFile) {
        throw MambaException(
          'An Agent installation must be a regular file.',
          exitCode: 4,
        );
      }
      if (relative != '.') {
        entries.add(
          BaselineEntry(
            path: relative,
            type: 'directory',
            length: 0,
            sha256: null,
            executable: executable,
            readOnly: readOnly,
          ),
        );
      }
      final children = io.list(current)
        ..sort((left, right) => left.path.compareTo(right.path));
      for (final child in children) {
        count++;
        if (count > maxSkillEntries) {
          throw MambaException(
            'The Skill tree exceeds the 10,000-entry budget.',
            exitCode: 3,
          );
        }
        final childRelative = relative == '.'
            ? io.fs.path.basename(child.path)
            : io.fs.path.join(relative, io.fs.path.basename(child.path));
        visit(child.path, childRelative, depth + 1);
      }
    }

    visit(path, '.', 0);
    if (kind == ArtifactKind.agentFile && entries.length != 1) {
      throw MambaException(
        'An Agent baseline requires exactly one file.',
        exitCode: 4,
      );
    }
    return ArtifactBaseline(List.unmodifiable(entries));
  }

  void _verifyBaseline(
    String path,
    ArtifactBaseline expected,
    ArtifactKind kind,
  ) {
    final actual = _manifest(path, kind);
    if (kind == ArtifactKind.skillLink) {
      final left = actual.entries.single;
      final right = expected.entries.single;
      if (left.type == 'link' &&
          right.type == 'link' &&
          left.target == right.target &&
          left.nativeKind == right.nativeKind) {
        return;
      }
    }
    if (actual.digest != expected.digest) {
      throw MambaException(
        'The published resource did not match its staged baseline.',
        exitCode: 6,
      );
    }
  }

  bool _restoreFailedInstall(
    String location,
    String stage,
    String transactionPath,
  ) {
    try {
      final transaction = _readTransaction(transactionPath);
      final kind = _artifactKindFromWire(
        transaction['artifactKind']! as String,
      );
      if (io.type(location, followLinks: false) !=
          FileSystemEntityType.notFound) {
        _verifyBaseline(
          location,
          ArtifactBaseline.fromJson(transaction['newBaseline']),
          kind,
        );
        final quarantine = transaction['quarantinePath'] as String?;
        if (quarantine == null) return false;
        _requireAbsent(quarantine);
        io.createDirectory(io.fs.path.dirname(quarantine));
        io.rename(location, quarantine);
      }
      _writeTransaction(transactionPath, <String, Object?>{
        ...transaction,
        'phase': 'failedRestored',
      });
      return io.type(location, followLinks: false) ==
          FileSystemEntityType.notFound;
    } on Exception {
      return false;
    }
  }

  void _ensureLedger(String state) {
    final path = io.fs.path.join(state, 'installations.json');
    if (io.type(path, followLinks: false) != FileSystemEntityType.notFound) {
      _readRecords(state);
      return;
    }
    if (io.type(state, followLinks: false) != FileSystemEntityType.notFound) {
      final unexpected = io
          .list(state)
          .where(
            (entry) => !_privateStateDirectories.contains(
              io.fs.path.basename(entry.path),
            ),
          );
      if (unexpected.isNotEmpty) {
        throw MambaException(
          'Installation ownership evidence is missing from non-empty state: $path',
          exitCode: 4,
        );
      }
    }
    _writeManagementJson(path, <String, Object?>{
      'schemaVersion': 1,
      'installations': const <Object?>[],
    });
  }

  List<InstallationRecord> _readRecords(String state) {
    final path = io.fs.path.join(state, 'installations.json');
    if (io.type(path, followLinks: false) == FileSystemEntityType.notFound) {
      if (io.type(state, followLinks: false) == FileSystemEntityType.notFound) {
        return <InstallationRecord>[];
      }
      final unexpected = io
          .list(state)
          .where(
            (entry) => !_privateStateDirectories.contains(
              io.fs.path.basename(entry.path),
            ),
          );
      if (unexpected.isEmpty) return <InstallationRecord>[];
      throw MambaException(
        'Installation ownership evidence is missing: $path',
        exitCode: 4,
      );
    }
    final Object? document;
    final Map<String, Object?> map;
    try {
      document = _readManagementJson(path);
      map = _object(document, 'installation ledger');
    } on FormatException catch (error) {
      throw MambaException(
        'Invalid installation ledger $path: ${error.message}',
        exitCode: 4,
      );
    }
    if (map['schemaVersion'] != managementSchemaVersion) {
      throw MambaException(
        'Unsupported installation ledger schema: $path. Use a compatible '
        'previous Agent Resource CLI to recover or remove this state; it was '
        'not modified.',
        exitCode: 4,
      );
    }
    final List<InstallationRecord> records;
    try {
      records = [
        for (final value in _list(map['installations'], 'installations'))
          InstallationRecord.fromJson(value),
      ];
    } on FormatException catch (error) {
      throw MambaException(
        'Invalid installation record in $path: ${error.message}',
        exitCode: 4,
      );
    }
    final ids = <String>{};
    final locations = <String>{};
    for (final record in records) {
      if (!ids.add(record.installationId)) {
        throw MambaException(
          'Duplicate installation identity in $path.',
          exitCode: 4,
        );
      }
      if (record.lifecycle == 'live' &&
          !locations.add(_pathKey(record.location))) {
        throw MambaException(
          'Overlapping installation authority in $path.',
          exitCode: 4,
        );
      }
    }
    return records;
  }

  void _refuseCrossScopeOwnership(LifecycleContext context, String location) {
    for (final scope in const [LifecycleScope.project, LifecycleScope.user]) {
      if (scope == context.scope) continue;
      final String otherState;
      try {
        otherState = context.stateRoot(scope);
      } on MambaException {
        continue;
      }
      final ledger = io.fs.path.join(otherState, 'installations.json');
      if (io.type(ledger, followLinks: false) ==
          FileSystemEntityType.notFound) {
        final stateType = io.type(otherState, followLinks: false);
        final lockOnly =
            stateType != FileSystemEntityType.notFound &&
            io
                .list(otherState)
                .every(
                  (entry) => io.fs.path.basename(entry.path) == 'coordination',
                );
        if (stateType == FileSystemEntityType.notFound || lockOnly) {
          continue;
        }
      }
      final other = _findRecord(otherState, location: location);
      if (other != null && other.lifecycle == 'live') {
        throw MambaException(
          'Another scope already owns this physical installation; authority is ambiguous.',
          exitCode: 4,
        );
      }
    }
  }

  InstallationRecord? _findRecord(
    String state, {
    String? installationId,
    String? location,
    bool liveOnly = false,
  }) {
    final matches = _readRecords(state).where(
      (record) =>
          (installationId == null || record.installationId == installationId) &&
          (location == null || io.fs.path.equals(record.location, location)) &&
          (!liveOnly || record.lifecycle == 'live'),
    );
    if (matches.length > 1) {
      throw MambaException(
        'Ambiguous managed installation records.',
        exitCode: 4,
      );
    }
    return matches.isEmpty ? null : matches.single;
  }

  void _commitRecords(
    String state,
    List<InstallationRecord> upsert,
    Map<String, Object?> transaction,
  ) {
    final records = _readRecords(state).toList();
    for (final record in upsert) {
      final index = records.indexWhere(
        (current) => current.installationId == record.installationId,
      );
      final conflictingAuthority = records.any(
        (current) =>
            current.installationId != record.installationId &&
            current.lifecycle == 'live' &&
            record.lifecycle == 'live' &&
            io.fs.path.equals(current.location, record.location),
      );
      if (conflictingAuthority) {
        throw MambaException(
          'A different managed installation already owns ${record.location}.',
          exitCode: 4,
        );
      }
      if (index < 0) {
        records.add(record);
      } else {
        records[index] = record;
      }
    }
    records.sort(
      (left, right) => left.installationId.compareTo(right.installationId),
    );
    final path = io.fs.path.join(state, 'installations.json');
    final existing =
        io.type(path, followLinks: false) == FileSystemEntityType.notFound
        ? const <String, Object?>{}
        : _object(_readManagementJson(path), 'installation ledger');
    _writeManagementJson(path, <String, Object?>{
      ...existing,
      'schemaVersion': 1,
      'installations': [for (final record in records) record.toJson()],
    });
  }

  Map<String, Object?> _readTransaction(String path) =>
      _object(_readManagementJson(path), 'transaction');

  void _writeTransaction(String path, Map<String, Object?> value) {
    _writeManagementJson(path, value);
  }

  Object? _readManagementJson(String path) {
    final bytes = io.read(path, maxManagementDocumentBytes);
    _chargeManagementBytes(bytes.length, Zone.current);
    if (bytes.length > maxManagementDocumentBytes) {
      throw MambaException(
        'Management document exceeds 8 MiB: $path',
        exitCode: 3,
      );
    }
    try {
      return _BoundedJsonParser(utf8.decode(bytes, allowMalformed: false))
          .parse();
    } on FormatException catch (error) {
      throw MambaException(
        'Invalid management document $path: ${error.message}',
        exitCode: 4,
      );
    }
  }

  void _writeManagementJson(String path, Object? value) {
    final bytes = utf8.encode(jsonEncode(value));
    _chargeManagementBytes(bytes.length, Zone.current);
    if (bytes.length > maxManagementDocumentBytes) {
      throw MambaException('Management update exceeds 8 MiB.', exitCode: 3);
    }
    io.createDirectory(io.fs.path.dirname(path));
    _makePrivate(io.fs.path.dirname(path));
    final temporary = '$path.${_newId('tmp')}.tmp';
    _requireAbsent(temporary);
    io.write(temporary, bytes);
    io.rename(temporary, path);
  }

  Future<T> _serialized<T>(
    LifecycleContext context,
    String location,
    Future<T> Function() body, {
    bool coordinated = false,
  }) async {
    // Uniqueness spans project and user scopes. All cooperating mutations
    // acquire the same stable pair in lexical order; removal/recovery uses
    // this domain as well so aliases cannot bypass a pending operation.
    final states = _coordinationStates(context)..sort();
    final keys = states.map(_pathKey).toSet();
    final held = Zone.current[_coordinationZone] as Set<String>?;
    Future<T> guarded() async {
      if (!coordinated) {
        checkPendingConversions(context, locations: [location]);
      }
      return body();
    }

    if (held != null && held.isNotEmpty) {
      if (!held.containsAll(keys)) {
        throw MambaException(
          'A nested mutation changed its coordination scope.',
          exitCode: 6,
        );
      }
      return guarded();
    }
    final completions = <String, Completer<void>>{};
    final locks = <fslib.RandomAccessFile>[];
    try {
      for (final state in states) {
        final key = _pathKey(state);
        final previous = _inProcessLocks[key] ?? Future<void>.value();
        final completion = Completer<void>.sync();
        _inProcessLocks[key] = completion.future;
        await previous;
        completions[key] = completion;
        final coordination = io.fs.path.join(state, 'coordination');
        _requireUnlinkedCoordinationPath(coordination);
        io.createDirectory(coordination);
        _makePrivate(coordination);
        if (io.fs is local.LocalFileSystem) {
          final lock = io.fs
              .file(io.fs.path.join(coordination, 'lifecycle.lock'))
              .openSync(mode: FileMode.write);
          locks.add(lock);
          await lock.lock(FileLock.exclusive);
        }
      }
      return await runZoned(
        guarded,
        zoneValues: <Object, Object?>{
          _metadataBudgetZone: _MetadataBudget(),
          _coordinationZone: keys,
        },
      );
    } on FileSystemException catch (error) {
      throw MambaException(
        'Could not acquire lifecycle coordination for $location: '
        '${error.path == null ? '' : '${error.path}: '}${error.message}',
        exitCode: 4,
      );
    } finally {
      keys.clear();
      for (final lock in locks.reversed) {
        try {
          lock.unlockSync();
        } on FileSystemException {
          // Closing also releases the lock; preserve an operation result.
        }
        lock.closeSync();
      }
      for (final entry in completions.entries.toList().reversed) {
        entry.value.complete();
        if (identical(_inProcessLocks[entry.key], entry.value.future)) {
          _inProcessLocks.remove(entry.key);
        }
      }
    }
  }

  void _requireSafePath(
    String location,
    String nativeRoot, {
    bool allowFinalLink = false,
  }) {
    if (!io.fs.path.isAbsolute(location) ||
        !io.fs.path.isWithin(nativeRoot, location)) {
      throw MambaException(
        'The installation location is outside its native root.',
        exitCode: 4,
      );
    }
    for (final component in skillPathComponents(
      location,
      base: io.fs.path.dirname(nativeRoot),
      fs: io.fs,
    )) {
      if (allowFinalLink && io.fs.path.equals(component, location)) continue;
      if (io.type(component, followLinks: false) == FileSystemEntityType.link) {
        throw MambaException(
          'Refusing linked installation authority: $component',
          exitCode: 4,
        );
      }
    }
  }

  void _requireSourceDistinct(
    String source,
    String location,
    String nativeRoot,
    String state,
  ) {
    bool contains(String parent, String child) =>
        io.fs.path.equals(parent, child) || io.fs.path.isWithin(parent, child);
    if (contains(source, location) || contains(location, source)) {
      throw MambaException(
        'Source and destination must be distinct and non-containing.',
        exitCode: 4,
      );
    }
    if (contains(source, state) || contains(state, source)) {
      throw MambaException(
        'Source and management storage must not overlaio.fs.path.',
        exitCode: 4,
      );
    }
    final staging = io.fs.path.join(
      io.fs.path.dirname(nativeRoot),
      '.agent-resource',
    );
    if (contains(source, staging) || contains(staging, source)) {
      throw MambaException(
        'Source and staging storage must not overlaio.fs.path.',
        exitCode: 4,
      );
    }
  }

  void _requireAbsent(String path) {
    if (io.type(path, followLinks: false) != FileSystemEntityType.notFound) {
      throw MambaException('The destination is occupied: $path', exitCode: 4);
    }
  }

  void _requireApproval(LifecycleContext context, String operation) {
    if (!context.approved) {
      throw MambaException(
        'The $operation requires destructive approval with --yes or explicit interactive confirmation.',
        exitCode: 4,
      );
    }
  }

  Map<String, Object?> _planData(
    String operation,
    LifecycleContext context,
    String location,
    LifecycleCandidate candidate,
  ) => <String, Object?>{
    'operation': operation,
    'location': location,
    'scope': context.scope.name,
    'name': candidate.name,
    'nativeForm': candidate.nativeForm,
    'validatedProfiles': candidate.validatedProfiles,
    'consumerEffects': _consumerEffects(context, location, candidate),
    if (candidate.nativeLinkKind != null)
      'nativeLinkKind': candidate.nativeLinkKind,
    if (candidate.linkTarget != null) 'linkTarget': candidate.linkTarget,
    if (candidate.targetResolved != null)
      'targetResolved': candidate.targetResolved,
    'validationCoverage': 'complete',
    'uniquenessCoverage': 'complete',
    'ownership': operation == 'install'
        ? 'verifiedAbsent'
        : 'eligibleUnmanaged',
    'backupExpected': false,
    'mutationApproved': false,
  };

  List<String> _consumerEffects(
    LifecycleContext context,
    String location,
    LifecycleCandidate candidate,
  ) {
    final destinations = [
      (root: context.claudeSkillsRoot(), consumer: 'claude'),
      (root: context.codexSkillsRoot(), consumer: 'codex'),
    ];
    for (final destination in destinations) {
      final root = io.fs.path.normalize(destination.root);
      if (io.fs.path.equals(location, root) ||
          io.fs.path.isWithin(root, location)) {
        return [destination.consumer];
      }
    }
    return candidate.knownConsumers;
  }

  void _prepareStaging(String nativeRoot) {
    _makePrivate(
      io.fs.path.join(io.fs.path.dirname(nativeRoot), '.agent-resource'),
    );
  }

  String _stagePath(String nativeRoot, String transactionId, String name) {
    final path = io.fs.path.join(
      io.fs.path.dirname(nativeRoot),
      '.agent-resource',
      'staging',
      transactionId,
      name,
    );
    return path;
  }

  void _makePrivate(String path) {
    if (io.type(path, followLinks: false) == FileSystemEntityType.notFound) {
      io.createDirectory(path);
    }
    if (io.type(path, followLinks: false) != FileSystemEntityType.directory) {
      throw MambaException(
        'Private storage is not a directory: $path',
        exitCode: 4,
      );
    }
    if (io.fs is! local.LocalFileSystem) return;
    if (Platform.isWindows) {
      final username = Platform.environment['USERNAME'];
      if (username == null || username.trim().isEmpty) {
        throw MambaException(
          'Cannot verify the Windows owner for private management storage.',
          exitCode: 4,
        );
      }
      final restricted = Process.runSync('icacls', [
        path,
        '/inheritance:r',
        '/grant:r',
        '$username:(OI)(CI)F',
        'SYSTEM:(OI)(CI)F',
        'Administrators:(OI)(CI)F',
      ]);
      if (restricted.exitCode != 0) {
        throw MambaException(
          'Could not restrict Windows management storage ACLs: $path',
          exitCode: 4,
        );
      }
      final verification = Process.runSync('icacls', [path]);
      final acl = '${verification.stdout}'.toLowerCase();
      final broadGrants = ['everyone', 'authenticated users', 'builtin\\users'];
      if (verification.exitCode != 0 ||
          !acl.contains(username.toLowerCase()) ||
          broadGrants.any(acl.contains)) {
        throw MambaException(
          'Windows management storage privacy could not be verified: $path',
          exitCode: 4,
        );
      }
      return;
    }
    final result = Process.runSync('chmod', ['700', path]);
    if (result.exitCode != 0) {
      throw MambaException(
        'Could not make management storage private: $path',
        exitCode: 4,
      );
    }
    final mode = FileStat.statSync(path).mode;
    if (mode & 0x3F != 0) {
      throw MambaException(
        'Management storage is not private: $path',
        exitCode: 4,
      );
    }
  }

  void _removeIfPresent(String path) {
    if (io.type(path, followLinks: false) != FileSystemEntityType.notFound) {
      io.delete(path);
    }
  }

  static String _newId(String prefix) {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    return '${prefix}_${bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()}';
  }
}

final class _InstallPreparation {
  const _InstallPreparation(this.candidate, this.sourceDigest);
  final LifecycleCandidate candidate;
  final String sourceDigest;
}

ArtifactKind _ownedArtifactKind(OwnedArtifactKind? kind) => switch (kind) {
  OwnedArtifactKind.skillCopy => ArtifactKind.skillCopy,
  OwnedArtifactKind.skillLink => ArtifactKind.skillLink,
  OwnedArtifactKind.skillCanonical => ArtifactKind.skillCanonical,
  OwnedArtifactKind.agentFile => ArtifactKind.agentFile,
  OwnedArtifactKind.promptTemplate => ArtifactKind.promptTemplate,
  null => throw StateError('A published entry requires an artifact kind.'),
};

ArtifactKind _contentKind(ArtifactKind kind) => switch (kind) {
  ArtifactKind.skillLink => ArtifactKind.skillCopy,
  _ => kind,
};

ArtifactKind _artifactKindFromWire(String value) => switch (value) {
  'skill-copy' => ArtifactKind.skillCopy,
  'skill-link' => ArtifactKind.skillLink,
  'skill-canonical' => ArtifactKind.skillCanonical,
  'agent-file' => ArtifactKind.agentFile,
  'prompt-template' => ArtifactKind.promptTemplate,
  _ => throw FormatException('Unsupported artifact kind: $value'),
};

String _resourceLabel(ArtifactKind kind) =>
    kind == ArtifactKind.agentFile ? 'agent' : 'skill';

String _pathKey(String path) =>
    Platform.isWindows ? p.normalize(path).toLowerCase() : p.normalize(path);

void _sameCandidate(LifecycleCandidate left, LifecycleCandidate right) {
  if (left.name != right.name || left.nativeForm != right.nativeForm) {
    throw MambaException(
      'The validated candidate changed during the operation.',
      exitCode: 4,
    );
  }
}

Map<String, Object?> _object(Object? value, String label) {
  if (value is! Map<String, Object?>) {
    throw FormatException('$label must be an object.');
  }
  return value;
}

List<Object?> _list(Object? value, String label) {
  if (value is! List<Object?>) {
    throw FormatException('$label must be an array.');
  }
  return value;
}

String _string(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value is! String || value.isEmpty) {
    throw FormatException('$key must be a nonempty string.');
  }
  return value;
}

String? _nullableString(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value != null && value is! String) {
    throw FormatException('$key must be a string or null.');
  }
  return value as String?;
}

int _integer(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value is! int) throw FormatException('$key must be an integer.');
  return value;
}

int _nonNegativeValue(Object? value) {
  if (value is! int || value < 0) {
    throw const FormatException('Expected a non-negative integer.');
  }
  return value;
}

int _nonNegativeInteger(Map<String, Object?> map, String key) {
  final value = _integer(map, key);
  if (value < 0) throw FormatException('$key must not be negative.');
  return value;
}

bool _bool(Map<String, Object?> map, String key) {
  final value = map[key];
  if (value is! bool) throw FormatException('$key must be a boolean.');
  return value;
}

String _enumValue(String value, List<String> choices) {
  if (!choices.contains(value)) {
    throw FormatException('Unsupported value: $value.');
  }
  return value;
}

String? _digest(Object? value) {
  if (value == null) return null;
  if (value is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(value)) {
    throw const FormatException('Invalid SHA-256 digest.');
  }
  return value;
}

String _id(String value, String prefix) {
  if (!RegExp('^${prefix}_[a-f0-9]{32}\$').hasMatch(value)) {
    throw FormatException('Invalid $prefix identifier.');
  }
  return value;
}

String? _nullableId(Object? value, String prefix) =>
    value == null ? null : _id(value is String ? value : '', prefix);

List<String> _stringList(Object? value) {
  final list = _list(value, 'string list');
  if (list.any((item) => item is! String)) {
    throw const FormatException('Expected a string array.');
  }
  return List<String>.unmodifiable(list.cast<String>());
}

String _absolutePath(String value) {
  _rejectTerminalControls(value);
  final path = p.posix.isAbsolute(value) ? p.posix : p.context;
  if (!path.isAbsolute(value) || path.normalize(value) != value) {
    throw const FormatException('Expected a normalized absolute path.');
  }
  return value;
}

String _relativePath(String value) {
  _rejectTerminalControls(value);
  final path = value.contains('\\') ? p.context : p.posix;
  if (value.isEmpty ||
      path.isAbsolute(value) ||
      path.normalize(value) != value ||
      path.split(value).any((part) => part == '..')) {
    throw FormatException('Invalid baseline relative path: $value');
  }
  return value;
}

void _rejectTerminalControls(String value) {
  if (value.codeUnits.any((unit) => unit < 0x20 || unit == 0x7F)) {
    throw const FormatException(
      'Filesystem paths must not contain control characters.',
    );
  }
}

Object? _terminalSafe(Object? value) {
  if (value is! String) return value;
  final buffer = StringBuffer();
  for (final unit in value.codeUnits) {
    buffer.writeCharCode(unit < 0x20 || unit == 0x7F ? 0x3F : unit);
  }
  return buffer.toString();
}

/// Duplicate-key, depth and node enforcing JSON parser for management data.
final class _BoundedJsonParser {
  _BoundedJsonParser(this.source);
  final String source;
  var index = 0;
  var nodes = 0;

  Object? parse([int depth = 0]) {
    if (depth > maxManagementDepth) {
      throw const FormatException('JSON depth exceeds 32.');
    }
    if (++nodes > maxManagementNodes) {
      throw const FormatException('JSON node count exceeds 100000.');
    }
    _space();
    if (index >= source.length) {
      throw const FormatException('Unexpected end of JSON.');
    }
    final char = source.codeUnitAt(index);
    final Object? value;
    if (char == 0x7B) {
      value = _map(depth);
    } else if (char == 0x5B) {
      value = _array(depth);
    } else if (char == 0x22) {
      value = _stringValue();
    } else if (source.startsWith('true', index)) {
      index += 4;
      value = true;
    } else if (source.startsWith('false', index)) {
      index += 5;
      value = false;
    } else if (source.startsWith('null', index)) {
      index += 4;
      value = null;
    } else {
      value = _number();
    }
    if (depth == 0) {
      _space();
      if (index != source.length) {
        throw const FormatException('Trailing JSON content.');
      }
    }
    return value;
  }

  Map<String, Object?> _map(int depth) {
    index++;
    final result = <String, Object?>{};
    _space();
    if (_take(0x7D)) return result;
    while (true) {
      _space();
      if (index >= source.length || source.codeUnitAt(index) != 0x22) {
        throw const FormatException('Expected an object key.');
      }
      final key = _stringValue();
      if (result.containsKey(key)) {
        throw FormatException('Duplicate JSON key: $key.');
      }
      _space();
      if (!_take(0x3A)) throw const FormatException('Expected a colon.');
      result[key] = parse(depth + 1);
      _space();
      if (_take(0x7D)) return result;
      if (!_take(0x2C)) {
        throw const FormatException('Expected an object comma.');
      }
    }
  }

  List<Object?> _array(int depth) {
    index++;
    final result = <Object?>[];
    _space();
    if (_take(0x5D)) return result;
    while (true) {
      result.add(parse(depth + 1));
      _space();
      if (_take(0x5D)) return result;
      if (!_take(0x2C)) throw const FormatException('Expected an array comma.');
    }
  }

  String _stringValue() {
    final start = index;
    index++;
    while (index < source.length) {
      final char = source.codeUnitAt(index++);
      if (char == 0x22) {
        final raw = source.substring(start, index);
        return jsonDecode(raw) as String;
      }
      if (char == 0x5C) {
        if (index >= source.length) break;
        index++;
      } else if (char < 0x20) {
        throw const FormatException('Control character in JSON string.');
      }
    }
    throw const FormatException('Unterminated JSON string.');
  }

  num _number() {
    final match = RegExp(
      r'-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?',
    ).matchAsPrefix(source, index);
    if (match == null) throw const FormatException('Invalid JSON value.');
    index = match.end;
    final raw = match.group(0)!;
    final value = num.parse(raw);
    if (value is double && !value.isFinite) {
      throw const FormatException('Non-finite JSON number.');
    }
    return value;
  }

  void _space() {
    while (index < source.length &&
        const [0x20, 0x09, 0x0A, 0x0D].contains(source.codeUnitAt(index))) {
      index++;
    }
  }

  bool _take(int char) {
    if (index < source.length && source.codeUnitAt(index) == char) {
      index++;
      return true;
    }
    return false;
  }
}
