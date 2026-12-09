import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:file/file.dart' as fslib;
import 'package:file/local.dart' as local;
import 'package:mamba/mamba.dart';
import 'package:path/path.dart' as p;

import 'package:logsmith/logsmith.dart';

import '../diagnostics/app_diagnostics.dart';
import '../installation/acquisition_model.dart';
import '../installation/resource_catalog.dart';
import '../skill_files.dart';

export '../installation/acquisition_model.dart'
    show
        acquisitionDeadline,
        AcquisitionLocatorKind,
        AcquisitionProvenance,
        AcquisitionRequest,
        AcquisitionSourceKind;

/// A scoped, inert local view of an acquired source. Remote implementations
/// own their temporary directory here; local sources are never deleted.
final class AcquisitionWorkspace {
  AcquisitionWorkspace({
    required this.selectedRoot,
    required this.selectedFile,
    required this.provenance,
    this.omittedLinkPaths = const [],
    this._temporaryDirectory,
    this._fileSystem = const local.LocalFileSystem(),
    // ignore: prefer_initializing_formals
    // ignore: prefer_initializing_formals
    AppDiagnostics? log,
    // ignore: prefer_initializing_formals
  }) : _log = log;

  final AppDiagnostics? _log;

  final String selectedRoot;
  final String? selectedFile;
  final AcquisitionProvenance provenance;

  /// Source-root-relative Git symlinks omitted from the materialized tree.
  final List<String> omittedLinkPaths;
  final String? _temporaryDirectory;
  final fslib.FileSystem _fileSystem;
  var _closed = false;

  String resolveOffering(CatalogOffering offering) {
    if (selectedFile != null) {
      throw MambaException(
        'A direct downloaded configuration cannot authorize crawling its host '
        'for catalog entries; select a repository or archive.',
        exitCode: 1,
      );
    }
    final segments = offering.path == '.'
        ? const <String>[]
        : offering.path.split('/');
    final resolved = _fileSystem.path.normalize(
      _fileSystem.path.joinAll([selectedRoot, ...segments]),
    );
    if (!_fileSystem.path.equals(resolved, selectedRoot) &&
        !_fileSystem.path.isWithin(selectedRoot, resolved)) {
      throw MambaException(
        'A catalog entry escapes its source root.',
        exitCode: 4,
      );
    }
    if (_fileSystem.typeSync(resolved, followLinks: false) ==
        FileSystemEntityType.link) {
      throw MambaException(
        'A catalog entry must not be a linked source alias: ${offering.id}',
        exitCode: 4,
      );
    }
    return resolved;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final temporary = _temporaryDirectory;
    if (temporary == null) return;
    final directory = _fileSystem.directory(temporary);
    final clock = Stopwatch()..start();
    try {
      if (directory.existsSync()) await directory.delete(recursive: true);
      _log?.debug(
        'acquisition staging cleaned up',
        attrs: {
          'event': 'acquisition.cleanup.completed',
          'location_kind': 'temporary',
          'duration_ms': clock.elapsedMilliseconds,
        },
      );
    } on FileSystemException catch (error) {
      _log?.warning(
        'acquisition cleanup pending',
        attrs: {
          'event': 'acquisition.cleanup.failed',
          'location_kind': 'temporary',
          'failure_category': 'cleanup_pending',
          'duration_ms': clock.elapsedMilliseconds,
        },
      );
      throw MambaException(
        'Required acquisition cleanup is pending for $temporary: '
        '${error.message}',
        exitCode: 6,
      );
    }
  }
}

/// Resolves explicit source locators into bounded local workspaces. It never
/// executes source content, installs tools, or scans for resource candidates.
interface class AcquisitionService {
  AcquisitionService({
    this._fileSystem = const local.LocalFileSystem(),
    this._log,
  });

  final fslib.FileSystem _fileSystem;
  final AppDiagnostics? _log;

  AppDiagnostics get _diagnostics => _log ?? AppDiagnostics.sharedSilent;

  Future<AcquisitionWorkspace> acquire(AcquisitionRequest request) async {
    final clock = Stopwatch()..start();
    _diagnostics.info(
      'source acquisition started',
      attrs: {
        'event': 'acquisition.started',
        'operation': request.operation,
        'source_kind': request.sourceKind?.name ?? 'unknown',
      },
    );
    try {
      final workspace = await _acquire(request);
      _diagnostics.success(
        'source acquisition completed',
        attrs: {
          'event': 'acquisition.completed',
          'operation': request.operation,
          'source_kind': workspace.provenance.kind.name,
          'bytes': workspace.provenance.downloadBytes,
          'duration_ms': clock.elapsedMilliseconds,
        },
      );
      return workspace;
    } on MambaException catch (error) {
      _diagnostics.failure(
        'source acquisition failed',
        attrs: {
          'event': 'acquisition.failed',
          'operation': request.operation,
          'source_kind': request.sourceKind?.name ?? 'unknown',
          'failure_category': _failureCategory(error),
          'duration_ms': clock.elapsedMilliseconds,
        },
      );
      rethrow;
    } on Exception {
      _diagnostics.failure(
        'source acquisition failed',
        attrs: {
          'event': 'acquisition.failed',
          'operation': request.operation,
          'source_kind': request.sourceKind?.name ?? 'unknown',
          'failure_category': 'operational',
          'duration_ms': clock.elapsedMilliseconds,
        },
      );
      rethrow;
    }
  }

  String _failureCategory(MambaException error) => switch (error.exitCode) {
    3 || 4 => 'invalid_input',
    6 => 'cleanup_pending',
    _ => 'operational',
  };

  Future<AcquisitionWorkspace> _acquire(AcquisitionRequest request) async {
    final clock = Stopwatch()..start();
    final locator = request.locator;
    if (locator.trim().isEmpty) {
      throw MambaException('The installation source must not be blank.');
    }
    final shorthand = RegExp(
      r'^[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*$',
    ).hasMatch(locator);
    final localExists =
        _fileSystem.typeSync(
          _fileSystem.path.join(request.cwd, locator),
          followLinks: false,
        ) !=
        FileSystemEntityType.notFound;
    if (_isLocal(locator) && (!shorthand || localExists)) {
      if (request.ref != null) {
        _diagnostics.warning(
          'local source acquisition refused',
          attrs: {
            'event': 'acquisition.source.refused',
            'source_kind': 'local',
            'phase': 'validation',
            'failure_category': 'invalid_input',
          },
        );
        throw MambaException('--ref applies only to Git sources.');
      }
      _diagnostics.info(
        'local source classified',
        attrs: {
          'event': 'acquisition.source.classified',
          'source_kind': 'local',
          'phase': 'validation',
          'location_kind': _fileSystem.path.isAbsolute(locator)
              ? 'absolute'
              : 'relative',
        },
      );
      return _local(request, clock);
    }
    final uri = Uri.tryParse(
      shorthand ? 'https://github.com/$locator' : locator,
    );
    if (uri != null &&
        uri.scheme == 'https' &&
        uri.host.toLowerCase() == 'github.com') {
      final segments = uri.pathSegments
          .where((part) => part.isNotEmpty)
          .toList();
      if (segments.length > 2 &&
          (segments[2] == 'tree' || segments[2] == 'blob')) {
        _diagnostics.warning(
          'remote source acquisition refused',
          attrs: {
            'event': 'acquisition.source.refused',
            'source_kind': 'git',
            'phase': 'validation',
            'failure_category': 'invalid_input',
            'url': sanitizeLocator(uri.toString()),
          },
        );
        throw MambaException(
          'Use the GitHub repository root with --ref and --subpath instead of a tree or blob page.',
          exitCode: 3,
        );
      }
      if (segments.length == 2 &&
          !uri.path.contains('//') &&
          !uri.hasQuery &&
          !uri.hasFragment) {
        return _git(request, uri, clock);
      }
    }
    if (uri != null && _isGit(uri)) {
      _diagnostics.info(
        'remote source classified',
        attrs: {
          'event': 'acquisition.source.classified',
          'source_kind': 'git',
          'phase': 'validation',
          'url': sanitizeLocator(uri.toString()),
        },
      );
      return _git(request, uri, clock);
    }
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      _diagnostics.info(
        'remote source classified',
        attrs: {
          'event': 'acquisition.source.classified',
          'source_kind': 'http',
          'phase': 'validation',
          'url': sanitizeLocator(uri.toString()),
        },
      );
      return _http(request, uri, clock);
    }
    _diagnostics.warning(
      'source acquisition refused',
      attrs: {
        'event': 'acquisition.source.refused',
        'phase': 'validation',
        'failure_category': 'unsupported_source',
      },
    );
    throw MambaException(
      'The source scheme is unsupported or its acquisition provider is not '
      'available. Use an explicit local path or supported Git/HTTPS source.',
      exitCode: 3,
    );
  }

  Future<AcquisitionWorkspace> _git(
    AcquisitionRequest request,
    Uri uri,
    Stopwatch clock,
  ) async {
    _diagnostics.debug(
      'Git acquisition staging started',
      attrs: {
        'event': 'acquisition.git.staging_started',
        'phase': 'staging',
        'ref': _sanitizeRef(request.ref ?? 'HEAD'),
        'url': sanitizeLocator(uri.toString()),
      },
    );
    _remaining(clock, request.deadline);
    final temporary = await createStagingDirectory('agent-resource-git-');
    try {
      final repository = p.join(temporary.path, 'repository');
      final checkout = p.join(temporary.path, 'source');
      final archive = p.join(temporary.path, 'source.tar');
      final environment = <String, String>{
        ...Platform.environment,
        'GIT_CONFIG_NOSYSTEM': '1',
        'GIT_CONFIG_GLOBAL': Platform.isWindows ? 'NUL' : '/dev/null',
        'GIT_TERMINAL_PROMPT': '0',
        'GIT_ASKPASS': '',
        'SSH_ASKPASS': '',
      };
      final config = <String>[
        '-c',
        'core.hooksPath=${p.join(temporary.path, 'empty-hooks')}',
        '-c',
        'core.symlinks=false',
        '-c',
        'core.autocrlf=false',
        '-c',
        'protocol.ext.allow=never',
        '-c',
        'protocol.file.allow=never',
        '-c',
        'submodule.recurse=false',
        '-c',
        'http.followRedirects=false',
      ];
      final credential = request.bearerToken;
      if (credential != null) {
        final transport = _gitUri(uri);
        if (transport.scheme == 'https' || transport.scheme == 'http') {
          // The credential is scoped to the fetch origin only: git's URL
          // match never forwards it to another host, and the hardened
          // config still disables every other transport escape. It travels
          // in the process environment through GIT_CONFIG_*, never in argv:
          // command lines are world-readable via /proc on Linux while the
          // environment is owner-only.
          final port = transport.port == 443 || transport.port == 80
              ? ''
              : ':${transport.port}';
          environment['GIT_CONFIG_COUNT'] = '1';
          environment['GIT_CONFIG_KEY_0'] =
              'http.${transport.scheme}://${transport.host}$port/'
              '.extraHeader';
          environment['GIT_CONFIG_VALUE_0'] =
              'AUTHORIZATION: Bearer $credential';
        }
      }
      Future<String> git(List<String> arguments) => _runGit(
        <String>[...config, ...arguments],
        repository,
        environment,
        clock,
        request.deadline,
        log: _diagnostics,
        operation: request.operation,
        ref: _sanitizeRef(request.ref ?? 'HEAD'),
      );
      await Directory(p.join(temporary.path, 'empty-hooks')).create();
      await Directory(repository).create();
      await Directory(checkout).create();
      await git(<String>['init', '--quiet', repository]);
      await git(<String>['remote', 'add', 'origin', _gitUri(uri).toString()]);
      await git(<String>[
        'fetch',
        '--depth=1',
        '--no-tags',
        'origin',
        request.ref ?? 'HEAD',
      ]);
      // FETCH_HEAD^{commit} peels an annotated tag object to the commit it
      // targets, so resolvedCommit is always a full commit id.
      final commit = (await git(<String>['rev-parse', 'FETCH_HEAD^{commit}']))
          .trim();
      _diagnostics.info(
        'Git commit resolved',
        attrs: {
          'event': 'acquisition.git.commit_resolved',
          'operation': request.operation,
          'phase': 'commit_resolution',
          'ref': _sanitizeRef(request.ref ?? 'HEAD'),
          'commit': _sanitizeCommit(commit),
        },
      );
      await _runGitArchive(
        <String>[...config, 'archive', '--format=tar', commit],
        repository,
        environment,
        archive,
        clock,
        request.deadline,
        log: _diagnostics,
        operation: request.operation,
        ref: _sanitizeRef(request.ref ?? 'HEAD'),
      );
      final omittedLinkPaths = <String>[];
      _extractArchive(
        archive,
        checkout,
        clock,
        request.deadline,
        omittedLinkPaths: omittedLinkPaths,
        log: _diagnostics,
        operation: request.operation,
      );
      final archiveBytes = File(archive).lengthSync();
      await File(archive).delete();
      await Directory(repository).delete(recursive: true);
      await _validateMaterializedTree(checkout, clock, request.deadline);
      _diagnostics.info(
        'Git source tree validated',
        attrs: {
          'event': 'acquisition.git.validation_completed',
          'operation': request.operation,
          'phase': 'validation',
          'commit': _sanitizeCommit(commit),
        },
      );
      final selected = _selectRemoteRoot(
        checkout,
        request.subpath,
        log: _diagnostics,
        operation: request.operation,
      );
      return AcquisitionWorkspace(
        selectedRoot: selected,
        selectedFile: null,
        omittedLinkPaths: List.unmodifiable(omittedLinkPaths),
        provenance: AcquisitionProvenance(
          kind: AcquisitionLocatorKind.git,
          requestedLocator: sanitizeLocator(request.locator),
          resolvedLocator: sanitizeLocator(_gitUri(uri).toString()),
          subpath: request.subpath,
          temporary: true,
          directFile: false,
          durableLocalDirectory: false,
          requestedRef: request.ref,
          resolvedCommit: commit,
          downloadBytes: archiveBytes,
        ),
        temporaryDirectory: temporary.path,
        log: _diagnostics,
      );
    } on Exception {
      await _deleteFailedAcquisition(temporary, _diagnostics);
      rethrow;
    }
  }

  Future<AcquisitionWorkspace> _http(
    AcquisitionRequest request,
    Uri uri,
    Stopwatch clock,
  ) async {
    if (request.ref != null) {
      _diagnostics.warning(
        'HTTP source acquisition refused',
        attrs: {
          'event': 'acquisition.source.refused',
          'source_kind': 'http',
          'phase': 'validation',
          'failure_category': 'invalid_input',
        },
      );
      throw MambaException('--ref applies only to Git sources.');
    }
    if (uri.scheme == 'http' && uri.userInfo.isNotEmpty) {
      _diagnostics.warning(
        'HTTP source acquisition refused',
        attrs: {
          'event': 'acquisition.source.refused',
          'source_kind': 'http',
          'phase': 'validation',
          'failure_category': 'credentials_not_allowed',
          'url': sanitizeLocator(uri.toString()),
        },
      );
      throw MambaException(
        'Plaintext HTTP sources must not contain credentials.',
        exitCode: 4,
      );
    }
    final temporary = await createStagingDirectory('agent-resource-download-');
    try {
      final name = uri.pathSegments.isEmpty || uri.pathSegments.last.isEmpty
          ? 'download'
          : uri.pathSegments.last;
      final downloaded = p.join(temporary.path, name);
      final result = await _download(
        uri,
        downloaded,
        clock,
        request.deadline,
        bearerToken: request.bearerToken,
        allowedRedirectHosts: request.allowedRedirectHosts,
        log: _diagnostics,
        operation: request.operation,
      );
      final treatAsArchive =
          request.archive ?? _isArchivePath(result.resolved.path);
      _diagnostics.info(
        'HTTP archive format detected',
        attrs: {
          'event': 'acquisition.archive.detected',
          'operation': request.operation,
          'format': treatAsArchive
              ? _archiveFormat(uri.path, request.archive)
              : 'direct_file',
          'bytes': result.size,
          'sha256': _sanitizeSha256(result.digest),
        },
      );
      if (treatAsArchive) {
        final extracted = p.join(temporary.path, 'extracted');
        await Directory(extracted).create();
        // An explicit archive hint means the operator-visible source name
        // carries the format: a signed delivery URL may lose the archive
        // extension on redirect, so the initial locator decides the
        // decoder. Without the hint the resolved path keeps deciding, which
        // preserves redirect-driven format detection.
        _extractArchive(
          downloaded,
          extracted,
          clock,
          request.deadline,
          formatPath: request.archive == true ? uri.path : result.resolved.path,
          log: _diagnostics,
          operation: request.operation,
        );
        await File(downloaded).delete();
        final selected = _selectRemoteRoot(
          extracted,
          request.subpath,
          log: _diagnostics,
          operation: request.operation,
        );
        return AcquisitionWorkspace(
          selectedRoot: selected,
          selectedFile: null,
          provenance: AcquisitionProvenance(
            kind: AcquisitionLocatorKind.archive,
            requestedLocator: sanitizeLocator(request.locator),
            resolvedLocator: sanitizeLocator(result.resolved.toString()),
            subpath: request.subpath,
            temporary: true,
            directFile: false,
            durableLocalDirectory: false,
            downloadDigest: result.digest,
            downloadBytes: result.size,
          ),
          temporaryDirectory: temporary.path,
          log: _diagnostics,
        );
      }
      if (request.subpath != null) {
        throw MambaException(
          '--subpath requires a directory, repository, or archive source.',
        );
      }
      return AcquisitionWorkspace(
        selectedRoot: temporary.path,
        selectedFile: downloaded,
        provenance: AcquisitionProvenance(
          kind: AcquisitionLocatorKind.http,
          requestedLocator: sanitizeLocator(request.locator),
          resolvedLocator: sanitizeLocator(result.resolved.toString()),
          subpath: null,
          temporary: true,
          directFile: true,
          durableLocalDirectory: false,
          downloadDigest: result.digest,
          downloadBytes: result.size,
        ),
        temporaryDirectory: temporary.path,
        log: _diagnostics,
      );
    } on Exception {
      await _deleteFailedAcquisition(temporary, _diagnostics);
      rethrow;
    }
  }

  AcquisitionWorkspace _local(AcquisitionRequest request, Stopwatch clock) {
    final selected = _fileSystem.path.normalize(
      _fileSystem.path.isAbsolute(request.locator)
          ? request.locator
          : _fileSystem.path.join(request.cwd, request.locator),
    );
    var root = selected;
    if (request.subpath != null) {
      _validateSubpath(request.subpath!);
      root = _fileSystem.path.normalize(
        _fileSystem.path.joinAll([selected, ...request.subpath!.split('/')]),
      );
      if (!_fileSystem.path.equals(root, selected) &&
          !_fileSystem.path.isWithin(selected, root)) {
        throw MambaException(
          '--subpath escapes the selected source.',
          exitCode: 4,
        );
      }
    }
    final type = _fileSystem.typeSync(root, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      _diagnostics.warning(
        'local source validation refused',
        attrs: {
          'event': 'acquisition.local.validation_refused',
          'operation': request.operation,
          'phase': 'validation',
          'failure_category': 'not_found',
        },
      );
      throw MambaException(
        'The selected source does not exist: $root',
        exitCode: 3,
      );
    }
    if (type == FileSystemEntityType.link) {
      throw MambaException(
        'The selected source root must not be a link: $root',
        exitCode: 4,
      );
    }
    if (type != FileSystemEntityType.directory &&
        type != FileSystemEntityType.file) {
      throw MambaException(
        'The selected source is not a regular file or directory: $root',
        exitCode: 2,
      );
    }
    if (type == FileSystemEntityType.file && request.subpath != null) {
      throw MambaException(
        '--subpath requires a directory, repository, or archive source.',
      );
    }
    final directFile = type == FileSystemEntityType.file;
    _diagnostics.info(
      'local source validated',
      attrs: {
        'event': 'acquisition.local.validation_completed',
        'operation': request.operation,
        'phase': 'validation',
        'direct_file': directFile,
        'bytes': directFile ? _fileSystem.file(root).lengthSync() : null,
        'duration_ms': clock.elapsedMilliseconds,
      },
    );
    if (directFile) {
      if (_fileSystem.file(root).lengthSync() > _downloadLimit) {
        throw MambaException(
          'The direct file exceeded the 64 MiB input limit.',
          exitCode: 3,
        );
      }
      final temporary = createStagingDirectorySync(
        'agent-resource-direct-file-',
        fs: _fileSystem,
      );
      try {
        final stagedFile = _fileSystem.path.join(
          temporary.path,
          _fileSystem.path.basename(root),
        );
        _fileSystem.file(root).copySync(stagedFile);
        _diagnostics.debug(
          'local source staged',
          attrs: {
            'event': 'acquisition.local.staging_completed',
            'operation': request.operation,
            'phase': 'staging',
            'bytes': _fileSystem.file(root).lengthSync(),
            'duration_ms': clock.elapsedMilliseconds,
          },
        );
        return AcquisitionWorkspace(
          selectedRoot: temporary.path,
          selectedFile: stagedFile,
          provenance: AcquisitionProvenance(
            kind: AcquisitionLocatorKind.local,
            requestedLocator: sanitizeLocator(request.locator),
            resolvedLocator: _fileSystem.path.normalize(selected),
            subpath: request.subpath,
            temporary: true,
            directFile: true,
            durableLocalDirectory: false,
          ),
          temporaryDirectory: temporary.path,
          fileSystem: _fileSystem,
          log: _diagnostics,
        );
      } on Exception {
        if (temporary.existsSync()) temporary.deleteSync(recursive: true);
        rethrow;
      }
    }
    return AcquisitionWorkspace(
      selectedRoot: root,
      selectedFile: null,
      provenance: AcquisitionProvenance(
        kind: AcquisitionLocatorKind.local,
        requestedLocator: sanitizeLocator(request.locator),
        resolvedLocator: _fileSystem.path.normalize(selected),
        subpath: request.subpath,
        temporary: false,
        directFile: false,
        durableLocalDirectory: true,
      ),
      fileSystem: _fileSystem,
    );
  }
}

const _downloadLimit = 64 * 1024 * 1024;
const _fileLimit = 64 * 1024 * 1024;
const _treeContentLimit = 256 * 1024 * 1024;
const _treeEntryLimit = 20000;
const _treeDepthLimit = 32;

final class _BoundedOutputFileStream extends OutputFileStream {
  _BoundedOutputFileStream(String path, this.maximumLength)
    : super.withFileHandle(FileHandle(path, mode: FileAccess.write));

  final int maximumLength;

  @override
  void writeByte(int value) {
    _reserve(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    _reserve(length ?? bytes.length);
    super.writeBytes(bytes, length: length);
  }

  void _reserve(int count) {
    if (length + count > maximumLength) {
      throw MambaException(
        'The expanded archive exceeded its bounded processing size.',
        exitCode: 3,
      );
    }
  }
}

bool _isArchivePath(String path) {
  final lower = path.toLowerCase();
  return lower.endsWith('.zip') ||
      lower.endsWith('.tar') ||
      lower.endsWith('.tar.gz') ||
      lower.endsWith('.tgz');
}

void _extractArchive(
  String source,
  String destination,
  Stopwatch clock,
  Duration deadline, {
  String? formatPath,
  List<String>? omittedLinkPaths,
  AppDiagnostics? log,
  String? operation,
}) {
  final started = Stopwatch()..start();
  var bytes = 0;
  var entries = 0;
  var omitted = 0;
  var completed = false;
  InputFileStream? input;
  try {
    final lower = (formatPath ?? source).toLowerCase();
    final encodedNames = <String>{};
    var encodedEntries = 0;
    void validateEncodedEntry(ArchiveFile entry) {
      encodedEntries++;
      if (encodedEntries > _treeEntryLimit) {
        throw MambaException(
          'The archive exceeded the 20,000-entry materialization limit.',
          exitCode: 3,
        );
      }
      final name = entry.name.endsWith('/')
          ? entry.name.substring(0, entry.name.length - 1)
          : entry.name;
      final key = Platform.isWindows ? name.toLowerCase() : name;
      if (!encodedNames.add(key)) {
        throw MambaException(
          'The archive contains conflicting entries.',
          exitCode: 4,
        );
      }
    }

    final Archive archive;
    if (lower.endsWith('.zip')) {
      input = InputFileStream(source);
      archive = ZipDecoder().decodeStream(
        input,
        callback: validateEncodedEntry,
      );
    } else {
      var tarSource = source;
      if (lower.endsWith('.tar.gz') || lower.endsWith('.tgz')) {
        tarSource = '$source.tar';
        final compressed = InputFileStream(source);
        final output = _BoundedOutputFileStream(
          tarSource,
          _treeContentLimit + 128 * 1024 * 1024,
        );
        try {
          GZipDecoder().decodeStream(compressed, output, verify: true);
        } finally {
          compressed.close();
          output.closeSync();
        }
      }
      input = InputFileStream(tarSource);
      archive = TarDecoder().decodeStream(
        input,
        callback: validateEncodedEntry,
      );
    }
    var entries = 0;
    var total = 0;
    final materialized = <String, String>{};
    for (final entry in archive) {
      _remaining(clock, deadline);
      entries++;
      if (entries > _treeEntryLimit) {
        throw MambaException(
          'The archive exceeded the 20,000-entry materialization limit.',
          exitCode: 3,
        );
      }
      final name = entry.name;
      final directoryName = entry.isDirectory && name.endsWith('/')
          ? name.substring(0, name.length - 1)
          : name;
      final parts = _validateArchiveName(directoryName);
      if (parts.length > _treeDepthLimit) {
        throw MambaException(
          'The archive exceeded the 32-level materialization depth limit.',
          exitCode: 3,
        );
      }
      final fileType = entry.mode & 0xf000;
      if (entry.isSymbolicLink && omittedLinkPaths != null) {
        omittedLinkPaths.add(directoryName);
        omitted++;
        continue;
      }
      if (entry.isSymbolicLink ||
          (fileType != 0 &&
              fileType != 0x8000 &&
              !(entry.isDirectory && fileType == 0x4000))) {
        throw MambaException(
          'The archive contains an unsupported link or special entry.',
          exitCode: 4,
        );
      }
      final target = p.joinAll(<String>[destination, ...parts]);
      if (!p.isWithin(destination, target)) {
        throw MambaException(
          'The archive entry escapes its root.',
          exitCode: 4,
        );
      }
      String keyFor(List<String> segments) {
        final value = segments.join('/');
        return Platform.isWindows ? value.toLowerCase() : value;
      }

      final key = keyFor(parts);
      final duplicate = materialized.containsKey(key);
      final fileParent = <String>[];
      var blockedByFile = false;
      for (final part in parts.take(parts.length - 1)) {
        fileParent.add(part);
        if (materialized[keyFor(fileParent)] == 'file') {
          blockedByFile = true;
        }
      }
      if (duplicate || blockedByFile) {
        throw MambaException(
          'The archive contains conflicting entries.',
          exitCode: 4,
        );
      }
      materialized[key] = entry.isDirectory ? 'directory' : 'file';
      if (entry.isDirectory) {
        Directory(target).createSync(recursive: true);
        continue;
      }
      if (!entry.isFile) {
        throw MambaException(
          'The archive contains an unsupported special entry.',
          exitCode: 4,
        );
      }
      if (entry.size < 0 || entry.size > _fileLimit) {
        throw MambaException(
          'An archive file exceeded the 64 MiB ordinary-file limit.',
          exitCode: 3,
        );
      }
      total += entry.size;
      bytes += entry.size;
      if (total > _treeContentLimit) {
        throw MambaException(
          'The archive exceeded the 256 MiB materialized-content limit.',
          exitCode: 3,
        );
      }
      File(target).parent.createSync(recursive: true);
      final output = File(target).openSync(mode: FileMode.writeOnly);
      final content = entry.getContent();
      var written = 0;
      try {
        if (content != null) {
          while (!content.isEOS) {
            _remaining(clock, deadline);
            final chunk = content.readBytes(65536).toUint8List();
            written += chunk.length;
            if (written > _fileLimit || written > entry.size) {
              throw MambaException(
                'An archive file exceeded its declared bounded size.',
                exitCode: 3,
              );
            }
            output.writeFromSync(chunk);
          }
        }
        output.flushSync();
      } finally {
        output.closeSync();
      }
      if (written != entry.size) {
        throw MambaException(
          'The archive file content was truncated.',
          exitCode: 3,
        );
      }
    }
    completed = true;
  } on MambaException catch (error) {
    log?.warning(
      'archive extraction refused',
      attrs: {
        'event': 'acquisition.archive.extraction_refused',
        'operation': ?operation,
        'phase': 'extraction',
        'failure_category': _diagnosticFailureCategory(error),
        'bytes': bytes,
        'entries': entries,
        'omitted_entries': omitted,
        'duration_ms': started.elapsedMilliseconds,
      },
    );
    rethrow;
  } on ArchiveException {
    throw MambaException(
      'The archive could not be decoded safely.',
      exitCode: 3,
    );
  } on FileSystemException {
    throw MambaException(
      'The archive contains conflicting or unwritable entries.',
      exitCode: 4,
    );
  } finally {
    input?.close();
    if (completed) {
      log?.debug(
        'archive extraction completed',
        attrs: {
          'event': 'acquisition.archive.extraction_completed',
          'operation': ?operation,
          'phase': 'extraction',
          'bytes': bytes,
          'entries': entries,
          'omitted_entries': omitted,
          'duration_ms': started.elapsedMilliseconds,
        },
      );
    }
  }
}

List<String> _validateArchiveName(String name) {
  final parts = name.split('/');
  if (name.isEmpty ||
      name.startsWith('/') ||
      name.contains(r'\') ||
      name.contains(String.fromCharCode(0)) ||
      RegExp(r'^[A-Za-z]:').hasMatch(name) ||
      parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
    throw MambaException(
      'The archive contains an absolute, escaping, or invalid entry path.',
      exitCode: 4,
    );
  }
  return parts;
}

final class _DownloadResult {
  const _DownloadResult(this.resolved, this.digest, this.size);
  final Uri resolved;
  final String digest;
  final int size;
}

final class _DigestCollector implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

Future<_DownloadResult> _download(
  Uri initial,
  String destination,
  Stopwatch clock,
  Duration deadline, {
  String? bearerToken,
  Set<String>? allowedRedirectHosts,
  AppDiagnostics? log,
  String? operation,
}) async {
  final started = Stopwatch()..start();
  // HTTP content encoding is transport compression; the decoded resource bytes
  // are what must be validated and installed. The decompressed stream is still
  // counted against the bounded download limit below.
  final client = HttpClient()..autoUncompress = true;
  var expired = false;
  final deadlineTimer = Timer(_remaining(clock, deadline), () {
    expired = true;
    client.close(force: true);
  });
  var uri = initial;
  var authorization =
      initial.scheme == 'https' &&
          initial.userInfo.isNotEmpty &&
          bearerToken == null
      ? 'Basic ${base64Encode(utf8.encode(initial.userInfo))}'
      : bearerToken != null && initial.scheme == 'https'
      ? 'Bearer $bearerToken'
      : null;
  try {
    for (var redirects = 0; ; redirects++) {
      final request = await client
          .getUrl(uri.replace(userInfo: ''))
          .timeout(_remaining(clock, deadline));
      request
        ..followRedirects = false
        ..maxRedirects = 0;
      if (authorization != null) {
        request.headers.set(HttpHeaders.authorizationHeader, authorization);
      }
      final response = await request.close().timeout(
        _remaining(clock, deadline),
      );
      log?.debug(
        'HTTP response received',
        attrs: {
          'event': 'acquisition.http.response_completed',
          'operation': ?operation,
          'status': response.statusCode,
          'content_length': response.contentLength,
          'url': sanitizeLocator(uri.toString()),
          'duration_ms': started.elapsedMilliseconds,
        },
      );
      if (_isRedirect(response.statusCode)) {
        if (redirects >= 5) {
          await response.drain<void>();
          throw MambaException(
            'The download exceeded the five-redirect limit.',
            exitCode: 3,
          );
        }
        final location = response.headers.value(HttpHeaders.locationHeader);
        if (location == null) {
          await response.drain<void>();
          throw MambaException(
            'The download redirect was invalid.',
            exitCode: 3,
          );
        }
        final next = uri.resolve(location);
        if ((next.scheme != 'http' && next.scheme != 'https') ||
            (uri.scheme == 'https' && next.scheme != 'https') ||
            (uri.scheme == 'http' && next.scheme != 'http')) {
          await response.drain<void>();
          throw MambaException(
            'The download redirect violated its transport boundary.',
            exitCode: 3,
          );
        }
        if (next.userInfo.isNotEmpty) {
          await response.drain<void>();
          throw MambaException(
            'The download redirect must not introduce credentials.',
            exitCode: 4,
          );
        }
        if (allowedRedirectHosts != null &&
            !_hostAllowed(next.host, allowedRedirectHosts)) {
          await response.drain<void>();
          throw MambaException(
            'The download redirect left the documented delivery hosts.',
            exitCode: 3,
          );
        }
        if (next.host != uri.host || next.port != uri.port) {
          authorization = null;
        }
        uri = next;
        log?.debug(
          'HTTP redirect accepted',
          attrs: {
            'event': 'acquisition.http.redirect_completed',
            'operation': ?operation,
            'status': response.statusCode,
            'redirect_count': redirects + 1,
            'url': sanitizeLocator(next.toString()),
            'duration_ms': started.elapsedMilliseconds,
          },
        );
        await response.drain<void>();
        continue;
      }
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        log?.warning(
          'HTTP download refused',
          attrs: {
            'event': 'acquisition.http.download_refused',
            'operation': ?operation,
            'status': response.statusCode,
            'failure_category': 'http_status',
            'phase': 'download',
            'duration_ms': started.elapsedMilliseconds,
          },
        );
        throw MambaException(
          'The source download returned HTTP ${response.statusCode}.',
          exitCode: 3,
        );
      }
      if (response.contentLength > _downloadLimit) {
        await response.drain<void>();
        log?.warning(
          'HTTP download refused',
          attrs: {
            'event': 'acquisition.http.download_refused',
            'operation': ?operation,
            'status': response.statusCode,
            'failure_category': 'byte_budget',
            'phase': 'download',
            'bytes': response.contentLength,
            'byte_limit': _downloadLimit,
            'duration_ms': started.elapsedMilliseconds,
          },
        );
        throw MambaException(
          'The download exceeded the 64 MiB input limit.',
          exitCode: 3,
        );
      }
      log?.debug(
        'HTTP download started',
        attrs: {
          'event': 'acquisition.http.download_started',
          'operation': ?operation,
          'status': response.statusCode,
          'url': sanitizeLocator(uri.toString()),
          'byte_limit': _downloadLimit,
        },
      );
      final collector = _DigestCollector();
      final hashing = sha256.startChunkedConversion(collector);
      final file = File(destination);
      final output = file.openWrite();
      var size = 0;
      try {
        await for (final chunk in response.timeout(
          _remaining(clock, deadline),
        )) {
          size += chunk.length;
          if (size > _downloadLimit) {
            log?.warning(
              'HTTP download refused',
              attrs: {
                'event': 'acquisition.http.download_refused',
                'operation': ?operation,
                'status': response.statusCode,
                'failure_category': 'byte_budget',
                'phase': 'download',
                'bytes': size,
                'byte_limit': _downloadLimit,
                'duration_ms': started.elapsedMilliseconds,
              },
            );
            throw MambaException(
              'The download exceeded the 64 MiB input limit.',
              exitCode: 3,
            );
          }
          hashing.add(chunk);
          output.add(chunk);
          await output.flush().timeout(_remaining(clock, deadline));
        }
        hashing.close();
        await output.close().timeout(_remaining(clock, deadline));
      } on TimeoutException {
        await output.close();
        throw MambaException('The acquisition deadline elapsed.', exitCode: 3);
      } on Exception {
        await output.close();
        rethrow;
      }
      log?.info(
        'HTTP download completed',
        attrs: {
          'event': 'acquisition.http.download_completed',
          'operation': ?operation,
          'status': response.statusCode,
          'bytes': size,
          'sha256': _sanitizeSha256(collector.value!.toString()),
          'url': sanitizeLocator(uri.toString()),
          'duration_ms': started.elapsedMilliseconds,
        },
      );
      log?.success(
        'download digest verified',
        attrs: {
          'event': 'acquisition.http.digest_verified',
          'operation': ?operation,
          'sha256': _sanitizeSha256(collector.value!.toString()),
          'bytes': size,
        },
      );
      return _DownloadResult(uri, collector.value!.toString(), size);
    }
  } on MambaException {
    if (expired) {
      log?.warning(
        'HTTP download failed',
        attrs: {
          'event': 'acquisition.http.download_failed',
          'operation': ?operation,
          'phase': 'download',
          'failure_category': 'deadline',
          'duration_ms': started.elapsedMilliseconds,
        },
      );
      throw MambaException('The acquisition deadline elapsed.', exitCode: 3);
    }
    rethrow;
  } on TimeoutException {
    throw MambaException('The acquisition deadline elapsed.', exitCode: 3);
  } on HttpException {
    log?.warning(
      'HTTP download failed',
      attrs: {
        'event': 'acquisition.http.download_failed',
        'operation': ?operation,
        'phase': 'download',
        'failure_category': expired ? 'deadline' : 'transport',
        'duration_ms': started.elapsedMilliseconds,
      },
    );
    if (expired) {
      throw MambaException('The acquisition deadline elapsed.', exitCode: 3);
    }
    throw MambaException('The source download failed.', exitCode: 3);
  } on SocketException {
    log?.warning(
      'HTTP download failed',
      attrs: {
        'event': 'acquisition.http.download_failed',
        'operation': ?operation,
        'phase': 'download',
        'failure_category': expired ? 'deadline' : 'transport',
        'duration_ms': started.elapsedMilliseconds,
      },
    );
    if (expired) {
      throw MambaException('The acquisition deadline elapsed.', exitCode: 3);
    }
    throw MambaException('The source download failed.', exitCode: 3);
  } on Exception {
    if (expired) {
      throw MambaException('The acquisition deadline elapsed.', exitCode: 3);
    }
    rethrow;
  } finally {
    deadlineTimer.cancel();
    client.close(force: true);
  }
}

bool _hostAllowed(String host, Set<String> suffixes) {
  final normalized = host.toLowerCase();
  return suffixes.any(
    (suffix) => normalized == suffix || normalized.endsWith('.$suffix'),
  );
}

bool _isRedirect(int status) =>
    status == HttpStatus.movedPermanently ||
    status == HttpStatus.found ||
    status == HttpStatus.seeOther ||
    status == HttpStatus.temporaryRedirect ||
    status == HttpStatus.permanentRedirect;

bool _isGit(Uri uri) =>
    uri.scheme == 'git' ||
    uri.scheme == 'ssh' ||
    uri.scheme == 'git+https' ||
    (uri.scheme == 'https' && uri.path.endsWith('.git'));

Uri _gitUri(Uri uri) =>
    uri.scheme == 'git+https' ? uri.replace(scheme: 'https') : uri;

Future<void> _runGitArchive(
  List<String> arguments,
  String workingDirectory,
  Map<String, String> environment,
  String destination,
  Stopwatch clock,
  Duration deadline, {
  AppDiagnostics? log,
  String? operation,
  String? ref,
}) async {
  final started = Stopwatch()..start();
  Process process;
  try {
    process = await Process.start(
      'git',
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
      runInShell: false,
    ).timeout(_remaining(clock, deadline));
  } on ProcessException {
    throw MambaException(
      'Git is required for this source but could not be started.',
      exitCode: 3,
    );
  }
  final errors = StringBuffer();
  final stderrDone = _collectProcessOutput(process.stderr, errors);
  final output = File(destination).openWrite();
  var length = 0;
  try {
    await for (final chunk in process.stdout.timeout(
      _remaining(clock, deadline),
    )) {
      length += chunk.length;
      if (length > _treeContentLimit + 128 * 1024 * 1024) {
        throw MambaException(
          'The materialized Git archive exceeded its processing budget.',
          exitCode: 3,
        );
      }
      output.add(chunk);
      await output.flush().timeout(_remaining(clock, deadline));
    }
    await output.close().timeout(_remaining(clock, deadline));
    final exitCode = await process.exitCode.timeout(
      _remaining(clock, deadline),
    );
    await stderrDone;
    log?.debug(
      'Git archive process completed',
      attrs: {
        'event': 'acquisition.git.archive_completed',
        'operation': ?operation,
        'phase': 'archive',
        'ref': ?ref,
        'exit_code': exitCode,
        'bytes': length,
        'duration_ms': started.elapsedMilliseconds,
      },
    );
    if (exitCode != 0) {
      log?.warning(
        'Git archive process failed',
        attrs: {
          'event': 'acquisition.git.archive_failed',
          'operation': ?operation,
          'phase': 'archive',
          'exit_code': exitCode,
          'failure_category': 'process_exit',
          'bytes': length,
          'duration_ms': started.elapsedMilliseconds,
        },
      );
      throw MambaException(
        'Git could not materialize the requested source or revision.',
        exitCode: 3,
      );
    }
  } on TimeoutException {
    process.kill();
    await output.close();
    await process.exitCode;
    await stderrDone;
    throw MambaException('The acquisition deadline elapsed.', exitCode: 3);
  } on Exception {
    process.kill();
    await output.close();
    await process.exitCode;
    await stderrDone;
    rethrow;
  }
}

Future<String> _runGit(
  List<String> arguments,
  String workingDirectory,
  Map<String, String> environment,
  Stopwatch clock,
  Duration deadline, {
  AppDiagnostics? log,
  String? operation,
  String? ref,
}) async {
  final started = Stopwatch()..start();
  Process process;
  try {
    process = await Process.start(
      'git',
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
      runInShell: false,
    ).timeout(_remaining(clock, deadline));
  } on ProcessException {
    throw MambaException(
      'Git is required for this source but could not be started.',
      exitCode: 3,
    );
  }
  final output = StringBuffer();
  final errors = StringBuffer();
  final stdoutDone = _collectProcessOutput(process.stdout, output);
  final stderrDone = _collectProcessOutput(process.stderr, errors);
  try {
    final exitCode = await process.exitCode.timeout(
      _remaining(clock, deadline),
    );
    await Future.wait(<Future<void>>[stdoutDone, stderrDone]);
    final phase = arguments.contains('fetch')
        ? 'fetch'
        : arguments.contains('rev-parse')
        ? 'commit_resolution'
        : 'setup';
    log?.debug(
      'Git process completed',
      attrs: {
        'event': 'acquisition.git.${phase}_completed',
        'operation': ?operation,
        'phase': phase,
        'ref': ?ref,
        'exit_code': exitCode,
        'duration_ms': started.elapsedMilliseconds,
      },
    );
    if (exitCode != 0) {
      log?.warning(
        'Git process failed',
        attrs: {
          'event': 'acquisition.git.${phase}_failed',
          'operation': ?operation,
          'phase': phase,
          'ref': ?ref,
          'exit_code': exitCode,
          'failure_category': 'process_exit',
          'duration_ms': started.elapsedMilliseconds,
        },
      );
      throw MambaException(
        'Git could not materialize the requested source or revision.',
        exitCode: 3,
      );
    }
    return output.toString();
  } on TimeoutException {
    process.kill();
    await process.exitCode;
    await Future.wait(<Future<void>>[stdoutDone, stderrDone]);
    throw MambaException('The acquisition deadline elapsed.', exitCode: 3);
  } on MambaException {
    process.kill();
    await process.exitCode;
    await Future.wait(<Future<void>>[stdoutDone, stderrDone]);
    rethrow;
  }
}

Future<void> _collectProcessOutput(
  Stream<List<int>> stream,
  StringBuffer output,
) async {
  var length = 0;
  await for (final chunk in stream.transform(utf8.decoder)) {
    length += chunk.length;
    if (length <= 65536) output.write(chunk);
  }
}

Duration _remaining(Stopwatch clock, Duration deadline) {
  final remaining = deadline - clock.elapsed;
  if (remaining <= Duration.zero) {
    throw MambaException('The acquisition deadline elapsed.', exitCode: 3);
  }
  return remaining;
}

Future<void> _validateMaterializedTree(
  String root,
  Stopwatch clock,
  Duration deadline,
) async {
  var entries = 0;
  var total = 0;
  final pending = <({Directory directory, int depth})>[
    (directory: Directory(root), depth: 0),
  ];
  while (pending.isNotEmpty) {
    final current = pending.removeLast();
    await for (final entity in current.directory.list(followLinks: false)) {
      _remaining(clock, deadline);
      entries++;
      if (entries > _treeEntryLimit) {
        throw MambaException(
          'The source exceeded the 20,000-entry materialization limit.',
          exitCode: 3,
        );
      }
      final depth = current.depth + 1;
      if (depth > _treeDepthLimit) {
        throw MambaException(
          'The source exceeded the 32-level materialization depth limit.',
          exitCode: 3,
        );
      }
      final type = FileSystemEntity.typeSync(entity.path, followLinks: false);
      if (type == FileSystemEntityType.link) {
        throw MambaException(
          'The acquired source contains an unsupported linked entry.',
          exitCode: 4,
        );
      }
      if (type == FileSystemEntityType.file) {
        final size = File(entity.path).lengthSync();
        if (size > _fileLimit) {
          throw MambaException(
            'A source file exceeded the 64 MiB ordinary-file limit.',
            exitCode: 3,
          );
        }
        total += size;
        if (total > _treeContentLimit) {
          throw MambaException(
            'The source exceeded the 256 MiB materialized-content limit.',
            exitCode: 3,
          );
        }
      } else if (type == FileSystemEntityType.directory) {
        pending.add((directory: Directory(entity.path), depth: depth));
      } else {
        throw MambaException(
          'The acquired source contains an unsupported special entry.',
          exitCode: 4,
        );
      }
    }
  }
}

String _selectRemoteRoot(
  String checkout,
  String? subpath, {
  AppDiagnostics? log,
  String? operation,
}) {
  if (subpath == null) {
    log?.debug(
      'remote source root selected',
      attrs: {
        'event': 'acquisition.selection.completed',
        'operation': ?operation,
        'phase': 'selection',
        'selection': 'root',
      },
    );
    return checkout;
  }
  _validateSubpath(subpath);
  final selected = p.normalize(p.joinAll([checkout, ...subpath.split('/')]));
  if (!p.equals(selected, checkout) && !p.isWithin(checkout, selected)) {
    throw MambaException('--subpath escapes the selected source.', exitCode: 4);
  }
  if (FileSystemEntity.typeSync(selected, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw MambaException(
      '--subpath must select a directory in the acquired source.',
      exitCode: 3,
    );
  }
  log?.debug(
    'remote source root selected',
    attrs: {
      'event': 'acquisition.selection.completed',
      'operation': ?operation,
      'phase': 'selection',
      'selection': 'subpath',
    },
  );
  return selected;
}

Future<void> _deleteFailedAcquisition(
  Directory temporary,
  AppDiagnostics? log,
) async {
  final started = Stopwatch()..start();
  try {
    if (temporary.existsSync()) await temporary.delete(recursive: true);
    log?.debug(
      'failed acquisition staging cleaned up',
      attrs: {
        'event': 'acquisition.cleanup.completed',
        'location_kind': 'temporary',
        'duration_ms': started.elapsedMilliseconds,
      },
    );
  } on FileSystemException catch (error) {
    log?.warning(
      'failed acquisition cleanup pending',
      attrs: {
        'event': 'acquisition.cleanup.failed',
        'location_kind': 'temporary',
        'failure_category': 'cleanup_pending',
        'duration_ms': started.elapsedMilliseconds,
      },
    );
    throw MambaException(
      'Required acquisition cleanup is pending for ${temporary.path}: '
      '${error.message}',
      exitCode: 6,
    );
  }
}

bool _isLocal(String locator) {
  if (p.isAbsolute(locator) ||
      locator.startsWith('.') ||
      locator.contains(r'\')) {
    return true;
  }
  final uri = Uri.tryParse(locator);
  return uri == null || !uri.hasScheme;
}

void _validateSubpath(String subpath) {
  if (subpath.isEmpty ||
      subpath == '.' ||
      subpath.endsWith('/') ||
      subpath.contains(r'\') ||
      subpath.startsWith('/') ||
      RegExp(r'^[A-Za-z]:').hasMatch(subpath) ||
      subpath
          .split('/')
          .any((part) => part.isEmpty || part == '.' || part == '..')) {
    throw MambaException(
      '--subpath must be a nonempty forward-slash source-relative path.',
    );
  }
}

String sanitizeLocator(String locator) {
  final uri = Uri.tryParse(locator);
  if (uri == null || !uri.hasScheme || _isLocal(locator)) return locator;
  // A locator without credentials, query or fragment carries nothing
  // sensitive: return it verbatim so the text still resolves to the same
  // source. Uri.replace cannot clear a query or fragment — an empty value
  // serializes as a literal trailing delimiter — so a redacted locator is
  // rebuilt without them.
  if (uri.userInfo.isEmpty && !uri.hasQuery && !uri.hasFragment) {
    return locator;
  }
  return Uri(
    scheme: uri.scheme,
    host: uri.host.isEmpty ? null : uri.host,
    port: uri.hasPort ? uri.port : null,
    path: uri.path,
  ).toString();
}

String _sanitizeRef(String ref) =>
    RegExp(r'^[A-Za-z0-9][A-Za-z0-9._/+@-]{0,255}$').hasMatch(ref)
    ? ref
    : '[redacted]';

String _sanitizeCommit(String commit) =>
    RegExp(r'^[0-9a-fA-F]{40}(?:[0-9a-fA-F]{24})?$').hasMatch(commit)
    ? commit.toLowerCase()
    : '[redacted]';

String _sanitizeSha256(String digest) {
  final bare = digest.startsWith('sha256:')
      ? digest.substring('sha256:'.length)
      : digest;
  return RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(bare)
      ? bare.toLowerCase()
      : '[redacted]';
}

String _archiveFormat(String requestedPath, bool? hint) {
  final lower = requestedPath.toLowerCase();
  if (lower.endsWith('.zip')) return 'zip';
  if (lower.endsWith('.tar.gz') || lower.endsWith('.tgz')) return 'tar.gz';
  if (lower.endsWith('.tar')) return 'tar';
  return hint == true ? 'archive' : 'unknown';
}

String _diagnosticFailureCategory(MambaException error) =>
    switch (error.exitCode) {
      3 => 'invalid_input',
      4 => 'invalid_input',
      6 => 'cleanup_pending',
      _ => 'operational',
    };
