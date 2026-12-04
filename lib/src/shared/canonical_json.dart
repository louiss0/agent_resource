/// Shared canonicalization for JSON-compatible values.
library;

/// Recursively key-sorts JSON-compatible values so a digest or identity is
/// stable across semantically equivalent map insertion orders. Map keys are
/// compared and emitted by their string form.
Object? canonicalJsonValue(Object? value) {
  if (value is Map) {
    final keys = value.keys.toList()
      ..sort((left, right) => left.toString().compareTo(right.toString()));
    return <String, Object?>{
      for (final key in keys)
        key.toString(): canonicalJsonValue(value[key]),
    };
  }
  if (value is List) {
    return <Object?>[for (final entry in value) canonicalJsonValue(entry)];
  }
  return value;
}
