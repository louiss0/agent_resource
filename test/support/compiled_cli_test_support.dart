import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'process_test_support.dart';

/// Builds the current sources once per suite, outside individual test budgets.
/// Each invocation still runs the real entrypoint in its own isolated process.
///
/// The artifact is shared across every suite of a run and across runs: the
/// cache key binds the source tree, the package resolution and the SDK, so a
/// source or dependency edit compiles exactly one fresh kernel instead of one
/// per suite. Concurrent suites coordinate through a lock directory; a lock
/// abandoned by a crashed compiler is stolen once it turns stale.
Future<String> compileTestCli({
  required String script,
  required String packageConfig,
}) => compileTestKernel(script: script, packageConfig: packageConfig);

/// Compiles [script] to a kernel artifact shared by every suite of the run.
///
/// The key covers the SDK, the package resolution, the project sources and
/// the script content, so a cached artifact is never stale. Compilation is
/// coordinated across concurrent suites: exactly one process compiles a key
/// while the others wait for the artifact to appear.
Future<String> compileTestKernel({
  required String script,
  required String packageConfig,
}) async {
  // The compiler resolves the script against its working directory, so a
  // relative spelling would escape the project tree; the content key is
  // unaffected by the spelling.
  script = File(script).absolute.path;
  packageConfig = File(packageConfig).absolute.path;
  final projectRoot = p.dirname(p.dirname(packageConfig));
  final cacheDirectory = Directory(
    p.join(projectRoot, 'build', 'test-kernel-cache'),
  )..createSync(recursive: true);
  final key = await _kernelCacheKey(script, packageConfig, projectRoot);
  final artifactName = 'kernel-${key.sources}-${key.script}';
  final artifact = File(p.join(cacheDirectory.path, '$artifactName.dill'));
  final lock = Directory(p.join(cacheDirectory.path, '$artifactName.lock'));
  final watch = Stopwatch()..start();
  while (true) {
    if (artifact.existsSync()) {
      _cleanStaleEntries(cacheDirectory, key.sources);
      return artifact.path;
    }
    if (_tryAcquireLock(lock)) {
      try {
        await _compile(
          script: script,
          packageConfig: packageConfig,
          artifact: artifact,
          cacheDirectory: cacheDirectory,
        );
      } finally {
        try {
          lock.deleteSync(recursive: true);
        } on FileSystemException {
          // A stolen or already removed lock is not an error.
        }
      }
      continue;
    }
    if (watch.elapsed > _waitTimeout) {
      throw StateError(
        'Timed out waiting for the shared process-test kernel '
        '${artifact.path}.',
      );
    }
    if (_lockIsStale(lock)) {
      try {
        // A crashed compiler never renames its artifact into place, so a
        // stale lock only ever guards garbage; steal it and compile here.
        lock.deleteSync(recursive: true);
      } on FileSystemException {
        // Another waiter may remove the lock first.
      }
      continue;
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
}

Future<void> _compile({
  required String script,
  required String packageConfig,
  required File artifact,
  required Directory cacheDirectory,
}) async {
  final temporary = File(
    p.join(
      cacheDirectory.path,
      '.compiling-$pid-${DateTime.now().microsecondsSinceEpoch}'
      '.dill',
    ),
  );
  try {
    final result = await runProcess(
      Platform.resolvedExecutable,
      [
        'compile',
        'kernel',
        '--packages=$packageConfig',
        '--output=${temporary.path}',
        script,
      ],
      workingDirectory: File(script).parent,
      environment: Platform.environment,
      timeout: _compileTimeout,
    );
    if (result.exitCode != 0 || !temporary.existsSync()) {
      throw StateError(
        'Failed to compile the process-test kernel (${result.exitCode}).\n'
        '${result.stdout}\n${result.stderr}',
      );
    }
    try {
      temporary.renameSync(artifact.path);
    } on FileSystemException {
      // Another compiler won the race to the same artifact; the existing
      // artifact is just as valid for the same key.
      if (!artifact.existsSync()) rethrow;
    }
  } finally {
    try {
      if (temporary.existsSync()) temporary.deleteSync();
    } on FileSystemException {
      // A cleanup failure must not fail the compilation.
    }
  }
}

const _compileTimeout = Duration(minutes: 4);
// Compilation is bounded by _compileTimeout, so a lock younger than this is
// certainly still owned by a live (or just finished) compiler. The wait
// timeout exceeds it so a crashed compiler's lock can be stolen before a
// waiter gives up.
const _lockStaleAfter = Duration(minutes: 5);
const _waitTimeout = Duration(minutes: 6);
const _staleEntryAge = Duration(hours: 1);

bool _tryAcquireLock(Directory lock) {
  try {
    lock.createSync();
    return true;
  } on FileSystemException {
    return false;
  }
}

bool _lockIsStale(Directory lock) {
  try {
    final modified = lock.statSync().modified;
    return DateTime.now().difference(modified) > _lockStaleAfter;
  } on FileSystemException {
    return true;
  }
}

void _cleanStaleEntries(Directory cacheDirectory, String currentSourcesKey) {
  for (final entry in cacheDirectory.listSync(followLinks: false)) {
    final name = p.basename(entry.path);
    final isArtifact = entry is File && name.endsWith('.dill');
    final isLock = entry is Directory && name.endsWith('.lock');
    final isTemporary = entry is File && name.startsWith('.compiling-');
    if (!isArtifact && !isLock && !isTemporary) continue;
    // Every artifact of the current source generation is valid, regardless
    // of which script it carries; only older generations are garbage.
    if (name.startsWith('kernel-$currentSourcesKey-')) continue;
    try {
      final age = DateTime.now().difference(entry.statSync().modified);
      if (age < _staleEntryAge) continue;
      entry.deleteSync(recursive: entry is Directory);
    } on FileSystemException {
      // Entries in use by another runner are left alone.
    }
  }
}

typedef _KernelKey = ({String sources, String script});

Future<_KernelKey> _kernelCacheKey(
  String script,
  String packageConfig,
  String projectRoot,
) async {
  final scriptDigest = sha256
      .convert(await File(script).readAsBytes())
      .toString()
      .substring(0, 16);
  final builder = BytesBuilder(copy: false);
  void add(List<int> bytes) {
    builder.add(bytes);
    builder.addByte(0);
  }

  add(Platform.version.codeUnits);
  add(await File(packageConfig).readAsBytes());
  for (final root in const ['lib', 'bin', 'test/support']) {
    final directory = Directory(p.join(projectRoot, root));
    if (!directory.existsSync()) continue;
    final files =
        directory
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()
            .where((file) => file.path.endsWith('.dart'))
            .map((file) => file.path)
            .toList()
          ..sort();
    for (final file in files) {
      add(p.relative(file, from: projectRoot).codeUnits);
      add(await File(file).readAsBytes());
    }
  }
  final sourcesDigest = sha256
      .convert(builder.takeBytes())
      .toString()
      .substring(0, 16);
  return (sources: sourcesDigest, script: scriptDigest);
}

Future<({String entrypoint, String packageConfig})>? _productionCliArtifact;

/// Compiles the production CLI kernel once per suite on first use.
Future<({String entrypoint, String packageConfig})> productionCliArtifact() =>
    _productionCliArtifact ??= _compileProductionCliArtifact();

Future<({String entrypoint, String packageConfig})>
_compileProductionCliArtifact() async {
  final projectRoot = _findProjectRoot();
  final packageConfig = p.join(
    projectRoot,
    '.dart_tool',
    'package_config.json',
  );
  final entrypoint = await compileTestCli(
    script: p.join(projectRoot, 'bin', 'agent_resource.dart'),
    packageConfig: packageConfig,
  );
  return (entrypoint: entrypoint, packageConfig: packageConfig);
}

String _findProjectRoot() {
  var candidate = Directory.current.absolute;
  while (true) {
    if (File(p.join(candidate.path, 'pubspec.yaml')).existsSync()) {
      return candidate.path;
    }
    final parent = candidate.parent;
    if (parent.path == candidate.path) {
      throw StateError('Could not locate the package root.');
    }
    candidate = parent;
  }
}
