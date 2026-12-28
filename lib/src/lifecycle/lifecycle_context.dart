import 'dart:io';

import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';

import '../diagnostics/app_diagnostics.dart';
import '../harness/harness_user_roots.dart';
import 'lifecycle_scope.dart';
import 'lifecycle_validation.dart';

// The lifecycle context and input types are engine-facing compatibility
// types: they resolve roots and carry request options but own no
// orchestration policy. They live in this lifecycle-owned module so the
// facade contains engine orchestration only; the facade re-exports every
// type here and no consumer import changes.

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
  // The eight root fields intentionally mirror LifecycleRootOverrides here:
  // existing callers construct const LifecycleOptions values with individual
  // root parameters, and Dart const-initializer rules do not permit those
  // parameters to be repackaged into one stored LifecycleRootOverrides object.
  // Scope-specific root resolution is centralized below so the compatibility
  // fields are a thin input boundary rather than repeated policy.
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
    this.log,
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

  /// Optional diagnostic session; absent means silent.
  final AppDiagnostics? log;

  LifecycleOptions copyWith({
    LifecycleScope? scope,
    String? processWorkingDirectory,
    String? cwd,
    bool clearProjectRoot = false,
    String? geminiDir,
    bool? dryRun,
    bool? approved,
    AppDiagnostics? log,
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
    log: log ?? this.log,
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
          'and absolute user paths, or a valid operation, scan, or project directory and --project-root. ${error.message}',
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
      rejectTerminalControls(raw);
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
  AppDiagnostics get log => options.log ?? AppDiagnostics.sharedSilent;

  String resolvePath(String raw) {
    rejectTerminalControls(raw);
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

  String _scopedNativeResourceRoot(
    String projectHarnessDirectory,
    String Function() userHarnessRoot,
    String resourceDirectory,
  ) => scope == LifecycleScope.project
      ? fs.path.join(projectRoot, projectHarnessDirectory, resourceDirectory)
      : fs.path.join(userHarnessRoot(), resourceDirectory);

  String claudeSkillsRoot() =>
      _scopedNativeResourceRoot('.claude', claudeConfigRoot, 'skills');

  String codexSkillsRoot() =>
      _scopedNativeResourceRoot('.codex', codexRoot, 'skills');

  String sharedSkillsRoot() => _scopedNativeResourceRoot(
    '.agents',
    () => fs.path.join(requireHome(), '.agents'),
    'skills',
  );

  String claudeAgentsRoot([String? boundary]) =>
      fs.path.join(boundary ?? projectRoot, '.claude', 'agents');

  String codexAgentsRoot([String? boundary]) =>
      fs.path.join(boundary ?? projectRoot, '.codex', 'agents');

  String piAgentsRoot() =>
      _scopedNativeResourceRoot('.pi', piAgentRoot, 'agents');

  String piSkillsRoot() =>
      _scopedNativeResourceRoot('.pi', piAgentRoot, 'skills');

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
          'The project root must contain the selected directory.',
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
    rejectTerminalControls(raw);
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
