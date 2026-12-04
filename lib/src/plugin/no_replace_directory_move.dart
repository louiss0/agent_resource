import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

/// Why a verified no-replace directory move was refused.
enum NoReplaceMoveRefusal {
  /// The destination is occupied in some form (file, directory, or link).
  occupied,

  /// The move would cross a filesystem boundary; no copy substitute exists.
  crossFilesystem,

  /// The platform or filesystem cannot establish the no-replace guarantee.
  unsupported,

  /// The move failed for another reason.
  failed,
}

/// A refused verified no-replace directory move.
///
/// The primitive either moved the complete directory or refused; it never
/// replaced an existing destination and never fell back to a cross-filesystem
/// copy.
final class NoReplaceMoveException implements Exception {
  const NoReplaceMoveException(this.refusal, this.message);

  /// The classified cause of the refusal.
  final NoReplaceMoveRefusal refusal;

  /// The user-facing diagnostic.
  final String message;

  @override
  String toString() => message;
}

/// Moves one complete directory to an absent destination without replacing
/// anything.
///
/// Implementations must establish the no-replace guarantee atomically at the
/// operating-system level (for example `MoveFileExW` without
/// `MOVEFILE_REPLACE_EXISTING`/`MOVEFILE_COPY_ALLOWED`, or
/// `renameat2(RENAME_NOREPLACE)`/`renamex_np(RENAME_EXCL)`). A pre-flight
/// occupancy check is never the guarantee; the primitive itself must refuse
/// when the guarantee cannot be established.
abstract interface class NoReplaceDirectoryMove {
  /// Moves the complete directory [source] to [destination].
  ///
  /// Throws [NoReplaceMoveException] when the destination is occupied, the
  /// move would cross a filesystem boundary, the platform cannot establish
  /// the guarantee, or the move otherwise fails. On failure [source] is
  /// left in place and [destination] is never created or replaced by this
  /// call.
  void move(String source, String destination);
}

/// The production no-replace move backed by the platform's atomic rename.
final class NativeNoReplaceDirectoryMove implements NoReplaceDirectoryMove {
  const NativeNoReplaceDirectoryMove();

  @override
  void move(String source, String destination) {
    if (Platform.isWindows) {
      _windowsMove(source, destination);
    } else if (Platform.isLinux || Platform.isAndroid) {
      _posixMove(source, destination, _linuxBindings);
    } else if (Platform.isMacOS) {
      _posixMove(source, destination, _macOsBindings);
    } else {
      throw const NoReplaceMoveException(
        NoReplaceMoveRefusal.unsupported,
        'This platform cannot establish a verified no-replace directory '
        'move, so publication is refused.',
      );
    }
  }

  void _windowsMove(String source, String destination) {
    _requireMoveInputs(source, destination);
    final ok = _win32.moveFileEx(source, destination, _moveFileWriteThrough);
    if (ok != 0) return;
    throw _windowsMoveError(_win32.lastError, source, destination);
  }

  void _posixMove(
    String source,
    String destination,
    _PosixMoveBindings bindings,
  ) {
    _requireMoveInputs(source, destination);
    final rename = bindings.renameNoReplace;
    if (rename == null) {
      throw NoReplaceMoveException(
        NoReplaceMoveRefusal.unsupported,
        'This platform cannot establish a verified no-replace directory '
        'move (${bindings.missingSymbol}), so publication is refused.',
      );
    }
    if (rename(source, destination) == 0) return;
    throw _posixMoveError(bindings.lastErrno, source, destination);
  }

  /// Cheap input checks for clearer refusals; the operating-system call
  /// remains the authoritative no-replace guarantee.
  static void _requireMoveInputs(String source, String destination) {
    if (FileSystemEntity.typeSync(source, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw NoReplaceMoveException(
        NoReplaceMoveRefusal.failed,
        'The publication source is not a directory: $source',
      );
    }
    if (FileSystemEntity.typeSync(destination, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw const NoReplaceMoveException(
        NoReplaceMoveRefusal.occupied,
        'The publication destination is occupied.',
      );
    }
  }

  static NoReplaceMoveException _windowsMoveError(
    int error,
    String source,
    String destination,
  ) {
    final detail = switch (error) {
      5 || 80 || 145 || 183 => NoReplaceMoveRefusal.occupied,
      17 => NoReplaceMoveRefusal.crossFilesystem,
      _ => NoReplaceMoveRefusal.failed,
    };
    return NoReplaceMoveException(
      detail,
      'The no-replace directory move from ${p.basename(source)} to '
      '${p.basename(destination)} failed (Win32 error $error).',
    );
  }

  static NoReplaceMoveException _posixMoveError(
    int error,
    String source,
    String destination,
  ) {
    // EEXIST/ENOTEMPTY occupy the destination; EXDEV crosses filesystems;
    // ENOSYS marks a missing renameat2-style guarantee.
    final detail = switch (error) {
      17 || 39 || 66 => NoReplaceMoveRefusal.occupied,
      18 => NoReplaceMoveRefusal.crossFilesystem,
      38 || 78 => NoReplaceMoveRefusal.unsupported,
      _ => NoReplaceMoveRefusal.failed,
    };
    return NoReplaceMoveException(
      detail,
      'The no-replace directory move from ${p.basename(source)} to '
      '${p.basename(destination)} failed (errno $error).',
    );
  }
}

/// Windows bindings for `MoveFileExW` and `GetLastError`.
final _win32 = _Win32MoveBindings();

/// `MOVEFILE_WRITE_THROUGH` flushes the rename metadata; the absence of
/// `MOVEFILE_REPLACE_EXISTING` and `MOVEFILE_COPY_ALLOWED` is the guarantee.
const _moveFileWriteThrough = 0x8;

final class _Win32MoveBindings {
  _Win32MoveBindings() : _library = DynamicLibrary.open('kernel32.dll');

  final DynamicLibrary _library;

  late final int Function(String, String, int) moveFileEx = () {
    final native = _library
        .lookup<
          NativeFunction<Int32 Function(Pointer<Utf16>, Pointer<Utf16>, Uint32)>
        >('MoveFileExW')
        .asFunction<int Function(Pointer<Utf16>, Pointer<Utf16>, int)>();
    return (String source, String destination, int flags) {
      final sourcePtr = source.toNativeUtf16();
      final destinationPtr = destination.toNativeUtf16();
      try {
        return native(sourcePtr, destinationPtr, flags);
      } finally {
        calloc.free(sourcePtr);
        calloc.free(destinationPtr);
      }
    };
  }();

  late final int Function() _getLastError = _library
      .lookup<NativeFunction<Uint32 Function()>>('GetLastError')
      .asFunction<int Function()>();

  int get lastError => _getLastError();
}

/// Shared POSIX-style bindings for `renameat2`/`renamex_np` plus errno.
abstract interface class _PosixMoveBindings {
  int Function(String source, String destination)? get renameNoReplace;
  int get lastErrno;
  String get missingSymbol;
}

final _linuxBindings = _LinuxMoveBindings();
final _macOsBindings = _MacOsMoveBindings();

DynamicLibrary _openPosixLibrary(List<String> names) {
  for (final name in names) {
    try {
      return DynamicLibrary.open(name);
    } on ArgumentError {
      // Try the next well-known name.
    }
  }
  return DynamicLibrary.process();
}

final class _LinuxMoveBindings implements _PosixMoveBindings {
  _LinuxMoveBindings()
    : _library = _openPosixLibrary(const ['libc.so.6', 'libc.so']);

  final DynamicLibrary _library;

  static const int _atFdcwd = -100;
  static const int _renameNoReplace = 0x1;

  @override
  late final int Function(String, String)? renameNoReplace = () {
    final Pointer<
      NativeFunction<
        Int32 Function(Int32, Pointer<Utf8>, Int32, Pointer<Utf8>, Uint32)
      >
    >?
    native;
    try {
      native = _library
          .lookup<
            NativeFunction<
              Int32 Function(Int32, Pointer<Utf8>, Int32, Pointer<Utf8>, Uint32)
            >
          >('renameat2');
    } on ArgumentError {
      return null;
    }
    final call = native
        .asFunction<
          int Function(int, Pointer<Utf8>, int, Pointer<Utf8>, int)
        >();
    return (String source, String destination) {
      final sourcePtr = source.toNativeUtf8();
      final destinationPtr = destination.toNativeUtf8();
      try {
        return call(
          _atFdcwd,
          sourcePtr,
          _atFdcwd,
          destinationPtr,
          _renameNoReplace,
        );
      } finally {
        calloc.free(sourcePtr);
        calloc.free(destinationPtr);
      }
    };
  }();

  late final Pointer<Int32> Function() _errnoLocation = _library
      .lookup<NativeFunction<Pointer<Int32> Function()>>('__errno_location')
      .asFunction<Pointer<Int32> Function()>();

  @override
  int get lastErrno => _errnoLocation().value;

  @override
  String get missingSymbol => 'renameat2';
}

final class _MacOsMoveBindings implements _PosixMoveBindings {
  _MacOsMoveBindings()
    : _library = _openPosixLibrary(const ['libSystem.B.dylib']);

  final DynamicLibrary _library;

  /// `RENAME_EXCL` refuses to overwrite an existing destination.
  static const int _renameExcl = 0x00000004;

  @override
  late final int Function(String, String)? renameNoReplace = () {
    final Pointer<
      NativeFunction<Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Uint32)>
    >?
    native;
    try {
      native = _library
          .lookup<
            NativeFunction<Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Uint32)>
          >('renamex_np');
    } on ArgumentError {
      return null;
    }
    final call = native
        .asFunction<int Function(Pointer<Utf8>, Pointer<Utf8>, int)>();
    return (String source, String destination) {
      final sourcePtr = source.toNativeUtf8();
      final destinationPtr = destination.toNativeUtf8();
      try {
        return call(sourcePtr, destinationPtr, _renameExcl);
      } finally {
        calloc.free(sourcePtr);
        calloc.free(destinationPtr);
      }
    };
  }();

  late final Pointer<Int32> Function() _error = _library
      .lookup<NativeFunction<Pointer<Int32> Function()>>('__error')
      .asFunction<Pointer<Int32> Function()>();

  @override
  int get lastErrno => _error().value;

  @override
  String get missingSymbol => 'renamex_np';
}
