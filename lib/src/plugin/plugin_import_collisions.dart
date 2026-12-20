/// Kind of same-kind imported resource collision.
enum PluginImportCollisionKind {
  /// Two imported resources collide with each other.
  importToImport,

  /// A fresh resource name collides with an imported resource.
  freshToImport,
}

/// One detected same-kind namespace collision.
final class PluginImportCollision {
  const PluginImportCollision({
    required this.kind,
    required this.importedName,
    required this.otherName,
    required this.noun,
    required this.flag,
    this.importedSource,
  });

  final PluginImportCollisionKind kind;
  final String importedName;
  final String otherName;
  final String noun;
  final String flag;
  final String? importedSource;

  String formatDiagnostic() {
    return switch (kind) {
      PluginImportCollisionKind.importToImport =>
        '$noun import collision (import vs import): '
            '"$importedName" collides with "$otherName". '
            'Imported identities are immutable; deselect one of the '
            'conflicting $flag flags.',
      PluginImportCollisionKind.freshToImport =>
        '$noun collision (fresh vs import): '
            'fresh "$otherName" collides with imported "$importedName". '
            'Rename the fresh resource or deselect the conflicting $flag.',
    };
  }
}

/// Checks same-kind collisions among [importedNames] and between
/// [importedNames] and [freshNames].
List<PluginImportCollision> findPluginImportCollisions({
  required List<String> importedNames,
  required List<String> freshNames,
  required String noun,
  required String flag,
  bool caseInsensitive = true,
  List<String?>? importedSources,
}) {
  String keyFor(String name) => caseInsensitive ? name.toLowerCase() : name;
  final collisions = <PluginImportCollision>[];
  final seen = <String, ({String name, String? source})>{};

  for (var i = 0; i < importedNames.length; i++) {
    final name = importedNames[i];
    final source = importedSources != null && i < importedSources.length
        ? importedSources[i]
        : null;
    final key = keyFor(name);
    final prior = seen[key];
    if (prior != null) {
      collisions.add(
        PluginImportCollision(
          kind: PluginImportCollisionKind.importToImport,
          importedName: prior.name,
          otherName: name,
          noun: noun,
          flag: flag,
          importedSource: source,
        ),
      );
    } else {
      seen[key] = (name: name, source: source);
    }
  }

  for (final fresh in freshNames) {
    final prior = seen[keyFor(fresh)];
    if (prior != null) {
      collisions.add(
        PluginImportCollision(
          kind: PluginImportCollisionKind.freshToImport,
          importedName: prior.name,
          otherName: fresh,
          noun: noun,
          flag: flag,
          importedSource: prior.source,
        ),
      );
    }
  }

  return collisions;
}
