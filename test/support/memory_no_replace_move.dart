import 'package:agent_resource/src/plugin/no_replace_directory_move.dart';
import 'package:file/file.dart' show FileSystemEntityType;
import 'package:file/memory.dart';

/// How the memory mover behaves on one call.
enum MemoryMoveBehavior {
  /// Honors the no-replace contract over the memory filesystem.
  rename,

  /// Performs the rename and then reports a lost result, simulating an
  /// uncertain placement.
  moveThenThrow,
}

/// A no-replace directory mover over [MemoryFileSystem] for service-level
/// tests. It honors the contract: it refuses an occupied destination and
/// never replaces or copies across filesystems.
final class MemoryNoReplaceMove implements NoReplaceDirectoryMove {
  MemoryNoReplaceMove(this.fs);

  /// The filesystem the move operates on.
  final MemoryFileSystem fs;

  /// The scripted behavior of the next moves.
  MemoryMoveBehavior behavior = MemoryMoveBehavior.rename;

  /// How many times [move] was invoked.
  int calls = 0;

  /// The last source and destination seen.
  String? lastSource;
  String? lastDestination;

  @override
  void move(String source, String destination) {
    calls++;
    lastSource = source;
    lastDestination = destination;
    if (behavior == MemoryMoveBehavior.moveThenThrow) {
      fs.directory(source).renameSync(destination);
      throw StateError('the move result was lost');
    }
    if (fs.typeSync(destination, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw const NoReplaceMoveException(
        NoReplaceMoveRefusal.occupied,
        'The destination is occupied.',
      );
    }
    fs.directory(source).renameSync(destination);
  }
}
