import 'package:crypto/crypto.dart';
import 'package:file/file.dart';
import 'package:file/local.dart' as local;
import 'package:logsmith/logsmith.dart';
import 'package:mamba/mamba.dart';

import '../diagnostics/app_diagnostics.dart';

import '../lifecycle/management_documents.dart';
import '../plugin/no_replace_directory_move.dart';
import '../plugin/plugin_package_emitter.dart';
import '../plugin/plugin_package_paths.dart';
import '../plugin/plugin_file_observation.dart';

/// The outcome of one publication attempt.
enum PluginPublicationStatus {
  /// The reviewed tree was verifiably placed — by the no-replace move or by
  /// a verified merge into an existing plugin directory.
  published,

  /// The placement cannot be confirmed; reviewed recovery is required and
  /// the destination was never deleted or repaired by this service.
  uncertain,
}

/// The result of one publication attempt.
///
/// Refusals and pre-placement failures are reported by throwing
/// [MambaException]; this result only carries the post-attempt states that
/// cannot be expressed as a clean refusal.
final class PluginPublicationResult {
  const PluginPublicationResult._({
    required this.status,
    this.detail,
    this.stagedPath,
  });

  /// A verified placement of the reviewed bytes.
  factory PluginPublicationResult.published() =>
      const PluginPublicationResult._(
        status: PluginPublicationStatus.published,
      );

  /// An uncertain placement requiring reviewed recovery. [stagedPath] names
  /// the surviving private staging directory when one remains as evidence.
  factory PluginPublicationResult.uncertain({
    required String detail,
    String? stagedPath,
  }) => PluginPublicationResult._(
    status: PluginPublicationStatus.uncertain,
    detail: detail,
    stagedPath: stagedPath,
  );

  /// Whether the reviewed tree was verifiably placed.
  final PluginPublicationStatus status;

  /// The human-readable reason an uncertain outcome needs recovery.
  final String? detail;

  /// A surviving private staging directory, when one remains as evidence.
  final String? stagedPath;
}

/// Everything one publication attempt needs: the exact destination, the
/// planned package bytes and the reviewed file observations they must
/// reproduce, plus an optional hook that revalidates the staged tree before
/// placement.
final class PluginPublicationRequest {
  const PluginPublicationRequest({
    required this.destination,
    required this.package,
    required this.expected,
    this.validateStaged,
  });

  /// Builds a request whose observations exactly describe every planned byte.
  ///
  /// Interactive and placeholder publication share this derivation so neither
  /// lane can drift into verifying a different file set or digest encoding.
  factory PluginPublicationRequest.forPackage({
    required String destination,
    required PluginEmittedPackage package,
    Future<void> Function(String stagedRoot)? validateStaged,
  }) {
    return PluginPublicationRequest(
      destination: destination,
      package: package,
      expected: <PluginScaffoldFileObservation>[
        for (final file in package.files)
          PluginScaffoldFileObservation(
            path: file.path,
            byteLength: file.bytes.length,
            sha256: sha256.convert(file.bytes).toString(),
          ),
      ],
      validateStaged: validateStaged,
    );
  }

  /// The absolute, normalized destination directory for the package.
  final String destination;

  /// The planned package bytes.
  final PluginEmittedPackage package;

  /// The reviewed per-file observations the staged and published trees must
  /// reproduce exactly.
  final List<PluginScaffoldFileObservation> expected;

  /// An optional hook run against the populated staging directory after its
  /// bytes are verified and before the destination is re-checked and placed.
  /// It may throw to refuse publication; the staging tree is then removed.
  final Future<void> Function(String stagedRoot)? validateStaged;
}

/// The recovery-required message shared by every publication lane.
///
/// Uncertain placement is never a success. The exact detail and surviving
/// staging evidence are operational diagnostics, not package content.
String pluginPublicationUncertainMessage(PluginPublicationResult result) {
  return 'The publication outcome is uncertain and requires reviewed '
      'recovery: ${result.detail ?? 'the placement could not be verified'}'
      '${result.stagedPath != null ? ' Staging evidence remains at ${result.stagedPath}.' : ''}';
}

/// Publishes one reviewed plugin package through a verified boundary.
///
/// [publish] uses a verified no-replace directory move and never replaces an
/// existing destination; [publishIntoDirectory] merges the package into an
/// existing plugin directory instead. Neither falls back to a
/// cross-filesystem copy, and neither claims success for an unverified
/// placement. Both stage the complete package in a private sibling directory,
/// verify every staged byte against the reviewed observations, re-check the
/// destination, place the tree, and verify the result. Pre-placement
/// failures clean the staging tree and are reported as [MambaException]s;
/// post-attempt uncertainty is reported as
/// [PluginPublicationStatus.uncertain] and always preserves the destination
/// for reviewed recovery.
interface class PluginPublicationService {
  factory PluginPublicationService({
    FileSystem fileSystem = const local.LocalFileSystem(),
    LifecycleIO? io,
    ManagementDocuments? documents,
    NoReplaceDirectoryMove? move,
    AppDiagnostics? log,
  }) {
    final resolvedIo = io ?? LifecycleIO(fs: fileSystem);
    return PluginPublicationService._(
      resolvedIo,
      documents ?? ManagementDocuments(resolvedIo),
      move ?? const NativeNoReplaceDirectoryMove(),
      log ?? AppDiagnostics.sharedSilent,
    );
  }

  PluginPublicationService._(this._io, this._documents, this._move, this._log);

  final LifecycleIO _io;
  final ManagementDocuments _documents;
  final NoReplaceDirectoryMove _move;
  final AppDiagnostics _log;

  /// Publishes [request] or refuses.
  ///
  /// Throws [MambaException] for every pre-placement refusal or failure —
  /// the message states that nothing was published and appends a cleanup
  /// note when the private staging tree could not be removed. Returns a
  /// [PluginPublicationResult] for verified placements and for uncertain
  /// post-attempt states.
  Future<PluginPublicationResult> publish(
    PluginPublicationRequest request,
  ) => _execute(request, 'publish', _publish);

  /// Merges [request]'s package into an existing plugin directory or
  /// refuses.
  ///
  /// Unlike [publish], the destination is an existing directory that is
  /// itself the plugin root: package files are written into it, same-path
  /// files are overwritten, unrelated entries are preserved, and nothing is
  /// deleted. Conflicts that cannot merge — a file or link occupying a
  /// needed directory, or a directory or link occupying a needed file —
  /// refuse before anything is written. A failure during the merge is
  /// reported honestly: files already merged stay in place and the message
  /// names them.
  Future<PluginPublicationResult> publishIntoDirectory(
    PluginPublicationRequest request,
  ) => _execute(request, 'merge', _publishMerge);

  Future<PluginPublicationResult> _execute(
    PluginPublicationRequest request,
    String operation,
    Future<PluginPublicationResult> Function(
      PluginPublicationRequest request,
      Map<String, Object?> attrs,
      Stopwatch started,
    )
    body,
  ) async {
    final started = Stopwatch()..start();
    final plugin = _io.fs.path.basename(request.destination);
    final attrs = <String, Object?>{
      'plugin': plugin,
      'operation': operation,
      'publication_unit': 'plugin_package',
      'file_count': request.package.files.length,
      'bytes': request.package.files.fold<int>(
        0,
        (total, file) => total + file.bytes.length,
      ),
    };
    _log.info(
      'plugin publication started',
      attrs: {'event': 'plugin.publication.started', ...attrs},
    );
    try {
      final result = await body(request, attrs, started);
      if (result.status == PluginPublicationStatus.published) {
        _log.success(
          'plugin publication completed',
          attrs: {
            'event': 'plugin.publication.completed',
            ...attrs,
            'outcome': 'published',
            'duration_ms': started.elapsedMilliseconds,
          },
        );
      } else {
        _log.warning(
          'plugin publication recovery required',
          attrs: {
            'event': 'plugin.publication.recovery_required',
            ...attrs,
            'outcome': 'uncertain',
            'failure_category': 'placement_unverified',
            'duration_ms': started.elapsedMilliseconds,
          },
        );
      }
      return result;
    } on Object catch (error) {
      final refused = error is MambaException;
      final record = refused ? _log.warning : _log.failure;
      record(
        'plugin publication ${refused ? 'refused' : 'failed'}',
        attrs: {
          'event': refused
              ? 'plugin.publication.refused'
              : 'plugin.publication.failed',
          ...attrs,
          'failure_category': refused ? 'publication_refused' : 'operational',
          'duration_ms': started.elapsedMilliseconds,
        },
      );
      rethrow;
    }
  }

  Future<PluginPublicationResult> _publish(
    PluginPublicationRequest request,
    Map<String, Object?> attrs,
    Stopwatch started,
  ) async {
    _requireSafeDestination(request.destination);
    final expected = _expectedMap(request.expected);
    _requireSafePackage(request.package, expected);
    _requireDestinationAbsent(request.destination);
    _requireNoCaseVariant(request.destination);

    final staged = await _stageVerified(request, expected, attrs, started);
    // Narrow the race window; the no-replace primitive remains the
    // authoritative guarantee.
    try {
      _requireDestinationAbsent(request.destination);
    } on Object catch (error) {
      throw _unpublished(error, staged);
    }

    try {
      _move.move(staged, request.destination);
    } on Object catch (moveFailure) {
      return _moveFailure(request.destination, staged, expected, moveFailure);
    }
    return _placement(request.destination, staged, expected);
  }

  /// The merge counterpart of [_publish]: the destination is an existing
  /// plugin directory the package tree is written into.
  Future<PluginPublicationResult> _publishMerge(
    PluginPublicationRequest request,
    Map<String, Object?> attrs,
    Stopwatch started,
  ) async {
    _requireSafeDestination(request.destination);
    _requireExistingDirectory(request.destination);
    final expected = _expectedMap(request.expected);
    _requireSafePackage(request.package, expected);
    _requireMergeConflictsAbsent(request);

    final staged = await _stageVerified(request, expected, attrs, started);
    // Narrow the race window; the merge preflight remains the authoritative
    // conflict check for paths that do not change mid-write.
    try {
      _requireExistingDirectory(request.destination);
    } on Object catch (error) {
      throw _unpublished(error, staged);
    }

    try {
      _mergePackage(request);
      _requireMergedFiles(request.destination, expected);
    } on Object catch (error) {
      throw _unpublished(
        error,
        staged,
        nonMambaPrefix: 'The plugin directory merge failed',
      );
    }

    final note = _cleanupNote(staged);
    if (note.isNotEmpty) {
      _log.warning(
        'plugin staging cleanup failed after merge',
        attrs: {
          'event': 'plugin.publication.merge_cleanup_failed',
          ...attrs,
        },
      );
    }
    return PluginPublicationResult.published();
  }

  /// Populates the private staging sibling, verifies its bytes against the
  /// reviewed observations, runs the staged-validation hook and returns the
  /// staging path. Failures clean the staging tree and refuse publication.
  Future<String> _stageVerified(
    PluginPublicationRequest request,
    Map<String, PluginScaffoldFileObservation> expected,
    Map<String, Object?> attrs,
    Stopwatch started,
  ) async {
    final staged = _stagingPath(request.destination);
    _documents.requireAbsent(staged);
    _log.trace(
      'plugin package staging started',
      attrs: {'event': 'plugin.package.staging_started', ...attrs},
    );

    try {
      _io.createDirectory(staged);
      for (final file in request.package.files) {
        final target = _io.fs.path.joinAll(<String>[
          staged,
          ...file.path.split('/'),
        ]);
        _io.createDirectory(_io.fs.path.dirname(target));
        _io.write(target, file.bytes);
      }
      _requireTreeMatches(staged, expected);
      _log.success(
        'plugin staged package validated',
        attrs: {
          'event': 'plugin.validation.completed',
          ...attrs,
          'outcome': 'valid',
          'phase': 'staged',
          'duration_ms': started.elapsedMilliseconds,
        },
      );
      await request.validateStaged?.call(staged);
      _log.info(
        'plugin package staged',
        attrs: {
          'event': 'plugin.package.staged',
          ...attrs,
          'duration_ms': started.elapsedMilliseconds,
        },
      );
      return staged;
    } on Object catch (error) {
      throw _unpublished(error, staged);
    }
  }

  // -------------------------------------------------------------------------
  // Preflight

  /// Refuses destinations that are not absolute, normalized, nameable, or
  /// reachable through unlinked real parent directories.
  void _requireSafeDestination(String destination) {
    final path = _io.fs.path;
    if (!path.isAbsolute(destination)) {
      throw MambaException(
        'The publication destination must be an absolute path: $destination',
        exitCode: 4,
      );
    }
    if (path.normalize(destination) != destination) {
      throw MambaException(
        'The publication destination is not a normalized path: $destination',
        exitCode: 4,
      );
    }
    final name = path.basename(destination);
    if (!isSafePluginPackagePathSegment(name)) {
      throw MambaException(
        'The publication destination has no safe directory name: $destination',
        exitCode: 4,
      );
    }
    final parent = path.dirname(destination);
    if (_io.type(parent, followLinks: false) == FileSystemEntityType.link) {
      throw MambaException(
        'The publication destination parent is a link: $parent',
        exitCode: 4,
      );
    }
    if (_io.type(parent, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw MambaException(
        'The publication destination parent is not an existing directory: '
        '$parent',
        exitCode: 4,
      );
    }
    // Refuse linked ancestors: publishing through a link would place the
    // package outside the reviewed location.
    var directory = parent;
    while (true) {
      if (_io.type(directory, followLinks: false) ==
          FileSystemEntityType.link) {
        throw MambaException(
          'The publication destination path contains a link: $directory',
          exitCode: 4,
        );
      }
      final up = path.dirname(directory);
      if (up == directory) break;
      directory = up;
    }
  }

  /// Refuses when a sibling entry differs from the destination name only by
  /// case — on a case-insensitive filesystem the two names are one entry.
  void _requireNoCaseVariant(String destination) {
    final path = _io.fs.path;
    final folded = path.basename(destination).toLowerCase();
    for (final entity in _io.list(path.dirname(destination))) {
      if (path.basename(entity.path).toLowerCase() == folded) {
        throw MambaException(
          'A case-variant of the publication destination already exists: '
          '${entity.path}',
          exitCode: 4,
        );
      }
    }
  }

  /// Re-validates every package path and confirms the planned bytes match
  /// the reviewed observations exactly.
  void _requireSafePackage(
    PluginEmittedPackage package,
    Map<String, PluginScaffoldFileObservation> expected,
  ) {
    final seen = <String>{};
    final folded = <String>{};
    for (final file in package.files) {
      _requirePackagePath(file.path);
      if (!seen.add(file.path)) {
        throw MambaException(
          'The package path "${file.path}" is emitted twice.',
          exitCode: 2,
        );
      }
      if (!folded.add(file.path.toLowerCase())) {
        throw MambaException(
          'The package paths collide under case folding.',
          exitCode: 2,
        );
      }
    }
    if (expected.length != package.files.length) {
      throw MambaException(
        'The reviewed observations do not cover the planned package.',
        exitCode: 1,
      );
    }
    for (final file in package.files) {
      final observation = expected[file.path];
      if (observation == null ||
          observation.byteLength != file.bytes.length ||
          observation.sha256 != sha256.convert(file.bytes).toString()) {
        throw MambaException(
          'The planned package bytes do not match the reviewed '
          'observations.',
          exitCode: 1,
        );
      }
    }
  }

  /// Rejects [path] unless every `/`-separated segment is a safe, creatable
  /// package path component that cannot escape the package root. Mirrors
  /// the emitter's rule so a tampered plan cannot smuggle traversal.
  void _requirePackagePath(String path) {
    if (!isSafePluginPackagePath(path)) {
      throw _unsafePackagePath(path);
    }
  }

  MambaException _unsafePackagePath(String path) => MambaException(
    'The package path "$path" is not a safe package path.',
    exitCode: 2,
  );

  void _requireDestinationAbsent(String destination) {
    if (_io.type(destination, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw MambaException(
        'The publication destination is occupied: $destination',
        exitCode: 4,
      );
    }
  }

  /// Requires the merge destination to be a real directory — never a file,
  /// link, or missing path — so package bytes cannot be written through a
  /// link or into a non-directory.
  void _requireExistingDirectory(String destination) {
    if (_io.type(destination, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw MambaException(
        'The plugin directory "$destination" does not exist or is not a '
        'directory.',
        exitCode: 4,
      );
    }
  }

  /// Refuses the merge before staging when any package path is blocked by
  /// an existing non-directory ancestor or by a directory or link at the
  /// file's own path. Files and absent paths merge cleanly.
  void _requireMergeConflictsAbsent(PluginPublicationRequest request) {
    final destination = request.destination;
    final checkedDirectories = <String>{};
    for (final file in request.package.files) {
      final segments = file.path.split('/');
      var current = destination;
      for (var index = 0; index < segments.length - 1; index++) {
        current = _io.fs.path.join(current, segments[index]);
        if (!checkedDirectories.add(current)) continue;
        final type = _io.type(current, followLinks: false);
        if (type == FileSystemEntityType.notFound ||
            type == FileSystemEntityType.directory) {
          continue;
        }
        throw _mergeConflict(current, type);
      }
      final target = _io.fs.path.joinAll(<String>[
        destination,
        ...segments,
      ]);
      final type = _io.type(target, followLinks: false);
      if (type == FileSystemEntityType.notFound ||
          type == FileSystemEntityType.file) {
        continue;
      }
      throw _mergeConflict(target, type);
    }
  }

  MambaException _mergeConflict(String path, FileSystemEntityType type) =>
      MambaException(
        'The plugin directory merge conflicts at "$path": a '
        '${_entityTypeLabel(type)} occupies the package path.',
        exitCode: 4,
      );

  static String _entityTypeLabel(FileSystemEntityType type) =>
      switch (type) {
        FileSystemEntityType.file => 'file',
        FileSystemEntityType.directory => 'directory',
        FileSystemEntityType.link => 'link',
        _ => 'entry',
      };

  /// Writes every planned package file into [request.destination],
  /// creating only the directories the package needs. Same-path files are
  /// overwritten; unrelated entries are never touched. On failure the
  /// directories this merge created are removed while still empty and the
  /// error reports exactly which files were already merged.
  void _mergePackage(PluginPublicationRequest request) {
    final destination = request.destination;
    final createdDirectories = <String>[];
    final createdSet = <String>{};
    final written = <String>[];
    String attempted = '';
    try {
      for (final file in request.package.files) {
        attempted = file.path;
        final segments = file.path.split('/');
        var current = destination;
        for (var index = 0; index < segments.length - 1; index++) {
          current = _io.fs.path.join(current, segments[index]);
          if (createdSet.contains(current)) continue;
          final type = _io.type(current, followLinks: false);
          if (type == FileSystemEntityType.notFound) {
            _io.createDirectory(current);
            createdSet.add(current);
            createdDirectories.add(current);
          } else if (type != FileSystemEntityType.directory) {
            throw _mergeConflict(current, type);
          }
        }
        _io.write(
          _io.fs.path.joinAll(<String>[destination, ...segments]),
          file.bytes,
        );
        written.add(file.path);
      }
    } on Object catch (error) {
      _removeCreatedMergeDirectories(createdDirectories);
      final merged = written.isEmpty
          ? 'none'
          : written.take(5).join(', ') +
                (written.length > 5 ? ', …' : '');
      throw MambaException(
        'The plugin directory merge partially completed: ${written.length} '
        'of ${request.package.files.length} package files were merged into '
        '$destination ($merged) before "$attempted" failed: $error. Files '
        'already merged were left in place for review.',
        exitCode: 1,
      );
    }
  }

  /// Removes merge-created directories deepest-first while they remain
  /// empty. Pre-existing directories and directories holding merged or
  /// unrelated files are never removed.
  void _removeCreatedMergeDirectories(List<String> createdDirectories) {
    for (final directory in createdDirectories.reversed) {
      try {
        _io.deleteEmptyDirectory(directory);
      } on Object {
        // Non-empty or already removed: leave it for review.
      }
    }
  }

  /// Verifies every merged file at [destination] reproduces the reviewed
  /// bytes. Extra entries in the directory are expected and ignored.
  void _requireMergedFiles(
    String destination,
    Map<String, PluginScaffoldFileObservation> expected,
  ) {
    for (final entry in expected.entries) {
      final target = _io.fs.path.joinAll(<String>[
        destination,
        ...entry.key.split('/'),
      ]);
      final bytes = _io.read(target, entry.value.byteLength);
      if (bytes.length != entry.value.byteLength ||
          sha256.convert(bytes).toString() != entry.value.sha256) {
        throw MambaException(
          'The merged plugin files do not match the reviewed bytes; the '
          'destination was left in place for review.',
          exitCode: 1,
        );
      }
    }
  }

  // -------------------------------------------------------------------------
  // Staging

  String _stagingPath(String destination) {
    final path = _io.fs.path;
    return path.join(
      path.dirname(destination),
      '.${path.basename(destination)}.plugin-scaffold-'
      '${ManagementDocuments.newId('pst')}',
    );
  }

  // -------------------------------------------------------------------------
  // Tree verification

  Map<String, PluginScaffoldFileObservation> _expectedMap(
    List<PluginScaffoldFileObservation> expected,
  ) => <String, PluginScaffoldFileObservation>{
    for (final observation in expected) observation.path: observation,
  };

  /// The set of every proper ancestor directory of the expected file paths.
  Set<String> _expectedDirectories(Iterable<String> filePaths) {
    final directories = <String>{};
    for (final filePath in filePaths) {
      final segments = filePath.split('/');
      for (var index = 1; index < segments.length; index++) {
        directories.add(segments.sublist(0, index).join('/'));
      }
    }
    return directories;
  }

  /// Scans [root] into package-relative file paths and directory paths.
  /// Throws when the tree contains links or other non-file entries.
  ({Map<String, String> files, Set<String> directories}) _scanTree(
    String root,
  ) {
    final files = <String, String>{};
    final directories = <String>{};
    void walk(String directory, String relative) {
      for (final entity in _io.list(directory)) {
        final name = _io.fs.path.basename(entity.path);
        final child = relative.isEmpty ? name : '$relative/$name';
        switch (_io.type(entity.path, followLinks: false)) {
          case FileSystemEntityType.file:
            files[child] = entity.path;
          case FileSystemEntityType.directory:
            directories.add(child);
            walk(entity.path, child);
          default:
            throw MambaException(
              'The tree contains a non-regular entry: $child',
              exitCode: 1,
            );
        }
      }
    }

    walk(root, '');
    return (files: files, directories: directories);
  }

  /// Whether the tree at [root] reproduces [expected] exactly: the same
  /// file set with identical bytes, and no extra or missing directories.
  bool _treeMatches(
    String root,
    Map<String, PluginScaffoldFileObservation> expected,
  ) {
    final scan = _scanTree(root);
    if (scan.files.length != expected.length ||
        scan.directories.length != _expectedDirectories(expected.keys).length ||
        !scan.directories.containsAll(_expectedDirectories(expected.keys))) {
      return false;
    }
    for (final entry in expected.entries) {
      final actual = scan.files[entry.key];
      if (actual == null) return false;
      final observation = entry.value;
      final bytes = _io.read(actual, observation.byteLength);
      if (bytes.length != observation.byteLength ||
          sha256.convert(bytes).toString() != observation.sha256) {
        return false;
      }
    }
    return true;
  }

  void _requireTreeMatches(
    String root,
    Map<String, PluginScaffoldFileObservation> expected,
  ) {
    if (!_treeMatches(root, expected)) {
      throw MambaException(
        'The staged package does not match the reviewed plan bytes.',
        exitCode: 1,
      );
    }
  }

  // -------------------------------------------------------------------------
  // Move outcomes

  /// What a post-failure destination probe found.
  _PublicationProbe _probeDestination(
    String destination,
    Map<String, PluginScaffoldFileObservation> expected,
  ) {
    final type = _io.type(destination, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      return _PublicationProbe.absent;
    }
    // Only a real directory can carry the reviewed tree; a file, link or
    // special entry is foreign occupancy.
    if (type != FileSystemEntityType.directory) {
      return _PublicationProbe.other;
    }
    try {
      return _treeMatches(destination, expected)
          ? _PublicationProbe.ours
          : _PublicationProbe.other;
    } on Object {
      return _PublicationProbe.unknown;
    }
  }

  /// Converts a move failure into either an unpublished refusal or an
  /// uncertain result by probing the destination state.
  PluginPublicationResult _moveFailure(
    String destination,
    String staged,
    Map<String, PluginScaffoldFileObservation> expected,
    Object moveFailure,
  ) {
    final stagedExists =
        _io.type(staged, followLinks: false) != FileSystemEntityType.notFound;
    final probe = _probeDestination(destination, expected);
    if (!stagedExists && probe == _PublicationProbe.absent) {
      return PluginPublicationResult.uncertain(
        detail:
            'the staging directory vanished and the destination is absent; '
            'the package may be lost and reviewed recovery is required',
      );
    }
    switch (probe) {
      case _PublicationProbe.absent:
        throw _unpublished(_moveFailureError(destination, moveFailure), staged);
      case _PublicationProbe.other:
        throw _unpublished(
          MambaException(
            'The publication destination is occupied: $destination. The '
            'occupant was left untouched.',
            exitCode: 4,
          ),
          staged,
        );
      case _PublicationProbe.ours:
        return PluginPublicationResult.uncertain(
          detail:
              'the move reported failure yet the destination carries the '
              'reviewed bytes; reviewed recovery is required',
          stagedPath: stagedExists ? staged : null,
        );
      case _PublicationProbe.unknown:
        return PluginPublicationResult.uncertain(
          detail:
              'the destination state could not be determined after the move '
              'failure; reviewed recovery is required',
          stagedPath: stagedExists ? staged : null,
        );
    }
  }

  /// Removes the staging tree after a pre-placement or merge failure and
  /// returns the exception to throw, appending a cleanup note when removal
  /// fails. [nonMambaPrefix] names the failure kind for non-usage errors.
  MambaException _unpublished(
    Object error,
    String staged, {
    String nonMambaPrefix = 'Publication failed before placement',
  }) {
    final note = _cleanupNote(staged);
    if (error is MambaException) {
      return MambaException('${error.message}$note', exitCode: error.exitCode);
    }
    return MambaException('$nonMambaPrefix: $error.$note', exitCode: 1);
  }

  MambaException _moveFailureError(String destination, Object error) {
    if (error is NoReplaceMoveException) {
      final exitCode = switch (error.refusal) {
        NoReplaceMoveRefusal.occupied ||
        NoReplaceMoveRefusal.crossFilesystem ||
        NoReplaceMoveRefusal.unsupported => 4,
        NoReplaceMoveRefusal.failed => 1,
      };
      return MambaException(
        'Publication refused: ${error.message}',
        exitCode: exitCode,
      );
    }
    return MambaException(
      'Publication failed during the directory move to $destination: $error',
      exitCode: 1,
    );
  }

  /// Verifies the tree after a successful move report.
  PluginPublicationResult _placement(
    String destination,
    String staged,
    Map<String, PluginScaffoldFileObservation> expected,
  ) {
    if (_io.type(staged, followLinks: false) != FileSystemEntityType.notFound) {
      return PluginPublicationResult.uncertain(
        detail:
            'the move reported success but the staging directory remains at '
            '$staged; reviewed recovery is required',
        stagedPath: staged,
      );
    }
    switch (_probeDestination(destination, expected)) {
      case _PublicationProbe.ours:
        return PluginPublicationResult.published();
      case _PublicationProbe.other:
        return PluginPublicationResult.uncertain(
          detail:
              'the published tree does not match the reviewed bytes; the '
              'destination was preserved for reviewed recovery',
        );
      case _PublicationProbe.absent:
        return PluginPublicationResult.uncertain(
          detail:
              'the move reported success but the destination is absent; '
              'reviewed recovery is required',
        );
      case _PublicationProbe.unknown:
        return PluginPublicationResult.uncertain(
          detail:
              'the published tree could not be verified; the destination '
              'was preserved for reviewed recovery',
        );
    }
  }

  // -------------------------------------------------------------------------
  // Cleanup and failure reporting

  /// Deletes [staged] when present; returns a diagnostic suffix describing a
  /// cleanup failure, or the empty string.
  String _cleanupNote(String staged) {
    try {
      if (_io.type(staged, followLinks: false) !=
          FileSystemEntityType.notFound) {
        _io.delete(staged);
      }
      return '';
    } on Object catch (cleanupError) {
      return ' The private staging cleanup also failed '
          '($cleanupError); $staged may remain.';
    }
  }
}

/// What a post-failure or post-placement destination probe found.
enum _PublicationProbe { absent, ours, other, unknown }
