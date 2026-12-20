/// Status of one field in a conversion field account.
enum PluginFieldAccountStatus {
  represented,
  altered,
  inherited,
  unresolved,
  unrepresentable,
  omitted,
}

/// Account entry for one source field during import conversion.
final class PluginFieldAccount {
  const PluginFieldAccount({
    required this.field,
    required this.status,
    this.reason,
    this.safetySignificant = false,
  });

  final String field;
  final PluginFieldAccountStatus status;
  final String? reason;
  final bool safetySignificant;

  bool get requiresApproval =>
      status == PluginFieldAccountStatus.unrepresentable ||
      status == PluginFieldAccountStatus.omitted;
}

/// Conversion review account for one imported resource.
final class PluginConversionReview {
  PluginConversionReview({
    required this.resourceName,
    required List<PluginFieldAccount> fields,
  }) : fields = List<PluginFieldAccount>.unmodifiable(fields);

  final String resourceName;
  final List<PluginFieldAccount> fields;

  List<PluginFieldAccount> get safetyRefusals => fields
      .where((f) => f.requiresApproval && f.safetySignificant)
      .toList();

  List<PluginFieldAccount> get approvableOmissions => fields
      .where((f) => f.requiresApproval && !f.safetySignificant)
      .toList();
}

/// Exception thrown when a conversion review refuses or lacks approval.
final class PluginConversionApprovalException implements Exception {
  const PluginConversionApprovalException(this.message, {this.exitCode = 4});

  final String message;
  final int exitCode;

  @override
  String toString() => message;
}

/// Enforces the spec's approval posture:
/// - safety-significant omissions always refuse regardless of approvals;
/// - non-safety omissions require the exact [review.resourceName] to be in
///   [approvedResources] (`--approve-import <name>`).
void enforcePluginConversionApproval(
  PluginConversionReview review, {
  required Set<String> approvedResources,
}) {
  final safety = review.safetyRefusals;
  if (safety.isNotEmpty) {
    final fields = safety.map((f) => f.field).join(', ');
    throw PluginConversionApprovalException(
      'Conversion refused for "${review.resourceName}": safety-significant '
      'omission(s) cannot be approved: $fields.',
    );
  }
  final pending = review.approvableOmissions;
  if (pending.isNotEmpty && !approvedResources.contains(review.resourceName)) {
    final fields = pending.map((f) => f.field).join(', ');
    throw PluginConversionApprovalException(
      'Conversion approval required for "${review.resourceName}": non-safety '
      'omission(s) need explicit approval (--approve-import '
      '${review.resourceName}): $fields.',
    );
  }
}
