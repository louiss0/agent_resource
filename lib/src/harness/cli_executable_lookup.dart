import 'dart:io' show FileSystemEntityType;

import 'package:file/file.dart' as fslib;
import 'package:path/path.dart' as p;

/// Whether [executable] resolves to a launchable program on the search path.
///
/// The lookup is pure Dart: it reads `PATH` (and `PATHEXT` on Windows-style
/// storage) from [environment] and probes [fileSystem] for the candidate
/// files the operating system would consider. Environment variable names are
/// matched case-insensitively on Windows, where they are case-insensitive.
bool cliExecutableOnPath(
  String executable, {
  required Map<String, String> environment,
  required fslib.FileSystem fileSystem,
}) {
  final windows = fileSystem.path.style == p.Style.windows;
  final searchPath = _environmentValue(environment, 'PATH', windows);
  if (searchPath == null || searchPath.trim().isEmpty) return false;
  final separator = windows ? ';' : ':';
  for (final directory
      in searchPath
          .split(separator)
          .map((entry) => entry.trim())
          .where((entry) => entry.isNotEmpty)) {
    for (final candidate in _candidates(
      fileSystem.path.join(directory, executable),
      environment,
      windows,
    )) {
      if (_isExecutableFile(candidate, windows, fileSystem)) return true;
    }
  }
  return false;
}

List<String> _candidates(
  String base,
  Map<String, String> environment,
  bool windows,
) {
  final name = base.replaceAll('\\', '/');
  final hasExtension = name.lastIndexOf('.') > name.lastIndexOf('/');
  if (hasExtension || !windows) return <String>[base];
  final raw =
      _environmentValue(environment, 'PATHEXT', windows) ??
      '.COM;.EXE;.BAT;.CMD';
  return <String>[
    for (final extension
        in raw
            .split(';')
            .map((entry) => entry.trim())
            .where((entry) => entry.isNotEmpty))
      '$base$extension',
  ];
}

/// POSIX execute bits: owner, group, and other execute (`0111`).
const int _posixExecuteBits = 0x49;

bool _isExecutableFile(
  String candidate,
  bool windows,
  fslib.FileSystem fileSystem,
) {
  var type = fileSystem.typeSync(candidate, followLinks: true);
  if (type == FileSystemEntityType.notFound && windows) {
    type = _caseInsensitiveFileType(candidate, fileSystem);
  }
  if (type != FileSystemEntityType.file) return false;
  if (windows) return true;
  return fileSystem.statSync(candidate).mode & _posixExecuteBits != 0;
}

/// The entity type of [candidate] when storage matches names without regard
/// to case, as Windows storage does.
FileSystemEntityType _caseInsensitiveFileType(
  String candidate,
  fslib.FileSystem fileSystem,
) {
  final directory = fileSystem.path.dirname(candidate);
  if (fileSystem.typeSync(directory, followLinks: false) !=
      FileSystemEntityType.directory) {
    return FileSystemEntityType.notFound;
  }
  final name = fileSystem.path.basename(candidate).toLowerCase();
  for (final entry
      in fileSystem.directory(directory).listSync(followLinks: false)) {
    if (fileSystem.path.basename(entry.path).toLowerCase() == name) {
      return fileSystem.typeSync(entry.path, followLinks: true);
    }
  }
  return FileSystemEntityType.notFound;
}

String? _environmentValue(
  Map<String, String> environment,
  String name,
  bool windows,
) {
  if (!windows) return environment[name];
  for (final entry in environment.entries) {
    if (entry.key.toLowerCase() == name.toLowerCase()) return entry.value;
  }
  return null;
}
