import 'dart:convert';

import 'package:mamba/mamba.dart';

import '../harness/harness_catalog.dart';
import '../services/lifecycle_state_service.dart';
import 'transfer_profile.dart';

/// The scope selector vocabulary of the direct transfer interface.
///
/// MCP registrations support the native `local` scope in addition to the
/// shared `user` and `project` scopes. Other resource kinds accept only
/// `user` and `project`.
enum TransferScope {
  user,
  project,
  local;

  /// The lifecycle scope when this selector maps to one; `local` is not a
  /// lifecycle scope.
  LifecycleScope? get lifecycleScope => switch (this) {
    TransferScope.user => LifecycleScope.user,
    TransferScope.project => LifecycleScope.project,
    TransferScope.local => null,
  };

  static TransferScope fromWire(String value) => values.firstWhere(
    (scope) => scope.name == value,
    orElse: () => throw FormatException('Unknown transfer scope: $value'),
  );
}

/// Typed common inputs and escape hatches for Agent-participating
/// conversions.
final class TransferAgentInputs {
  const TransferAgentInputs({
    this.model,
    this.tools = const <String>[],
    this.effort,
    this.sets = const <String, Object?>{},
    this.decisions = const <String>[],
    this.references = const <String, String>{},
  });

  static const empty = TransferAgentInputs();

  final String? model;
  final List<String> tools;
  final String? effort;

  /// Escape-hatch target-native fields parsed from JSON values.
  final Map<String, Object?> sets;

  /// Field-specific decisions such as `omit:*`, `inherit:*`, and `widen:*`.
  final List<String> decisions;

  /// Native association mappings keyed as `kind:source-name`.
  final Map<String, String> references;

  bool get isEmpty =>
      model == null &&
      tools.isEmpty &&
      effort == null &&
      sets.isEmpty &&
      decisions.isEmpty &&
      references.isEmpty;

  /// Parses repeatable `--set <field>=<json-value>` inputs.
  static Map<String, Object?> parseSets(List<String> raw) {
    final result = <String, Object?>{};
    for (final entry in raw) {
      final separator = entry.indexOf('=');
      if (separator <= 0 || separator == entry.length - 1) {
        throw MambaException(
          'Each --set must be <field>=<json-value>.',
          exitCode: 4,
        );
      }
      final field = entry.substring(0, separator).trim();
      if (field.isEmpty) {
        throw MambaException(
          'A --set field name must not be blank.',
          exitCode: 4,
        );
      }
      if (result.containsKey(field)) {
        throw MambaException(
          'The --set field $field was supplied more than once.',
          exitCode: 4,
        );
      }
      final rawValue = entry.substring(separator + 1);
      try {
        result[field] = jsonDecode(rawValue);
      } on FormatException catch (error) {
        throw MambaException(
          'The --set value for $field is not valid JSON: ${error.message}',
          exitCode: 4,
        );
      }
    }
    return Map<String, Object?>.unmodifiable(result);
  }

  /// Parses repeatable `--reference <kind>:<source-name>=<target-name>`.
  static Map<String, String> parseReferences(List<String> raw) {
    final result = <String, String>{};
    for (final entry in raw) {
      final separator = entry.indexOf('=');
      if (separator <= 0 || separator == entry.length - 1) {
        throw MambaException(
          'Each --reference must be <kind>:<source-name>=<target-name>.',
          exitCode: 4,
        );
      }
      final key = entry.substring(0, separator).trim();
      final target = entry.substring(separator + 1).trim();
      final colon = key.indexOf(':');
      if (colon <= 0 || colon == key.length - 1 || target.isEmpty) {
        throw MambaException(
          'Each --reference must be <kind>:<source-name>=<target-name>.',
          exitCode: 4,
        );
      }
      if (result.containsKey(key)) {
        throw MambaException(
          'The --reference $key was supplied more than once.',
          exitCode: 4,
        );
      }
      result[key] = target;
    }
    return Map<String, String>.unmodifiable(result);
  }
}

/// One direct transfer invocation normalized from the command line.
final class TransferRequest {
  const TransferRequest({
    required this.sourceKind,
    required this.names,
    required this.from,
    required this.fromScope,
    required this.to,
    required this.toScope,
    this.asKind,
    this.agent = TransferAgentInputs.empty,
    this.omitFields = const <String>[],
    this.dryRun = false,
    this.unattended = false,
    this.json = false,
  });

  final TransferResourceKind sourceKind;
  final List<String> names;
  final HarnessId from;
  final TransferScope fromScope;
  final HarnessId to;
  final TransferScope toScope;
  final TransferResourceKind? asKind;
  final TransferAgentInputs agent;
  final List<String> omitFields;
  final bool dryRun;
  final bool unattended;
  final bool json;

  /// The resulting resource kind; omitting `--as` preserves the source kind.
  TransferResourceKind get targetKind => asKind ?? sourceKind;

  /// Whether a conversion involving an Agent participates.
  bool get involvesAgent =>
      sourceKind == TransferResourceKind.agent ||
      targetKind == TransferResourceKind.agent;

  /// Whether any Agent conversion input was supplied.
  bool get hasAgentInputs => !agent.isEmpty;

  /// The noninteractive mode used to fail closed instead of prompting.
  bool get nonInteractive => unattended || json;

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': sourceKind.name,
    'names': names,
    'from': from.wireName,
    'fromScope': fromScope.name,
    'to': to.wireName,
    'toScope': toScope.name,
    'as': targetKind.name,
    'dryRun': dryRun,
    'unattended': unattended,
  };
}

/// Validates selector and conversion-matrix rules before any discovery or
/// write. Throws [MambaException] with stable machine-readable diagnostics.
void validateTransferRequest(TransferRequest request) {
  if (request.names.isEmpty) {
    throw MambaException('At least one --name is required.', exitCode: 4);
  }
  final seen = <String>{};
  for (final name in request.names) {
    if (name.trim().isEmpty) {
      throw MambaException('A --name value must not be blank.', exitCode: 4);
    }
    if (!seen.add(name)) {
      throw MambaException(
        'The --name $name was supplied more than once.',
        exitCode: 4,
      );
    }
  }
  if (request.sourceKind == TransferResourceKind.mcp &&
      request.asKind != null) {
    throw MambaException(
      'MCP transfer has no --as selector; it transfers MCP to MCP only.',
      exitCode: 4,
    );
  }
  if (request.asKind == TransferResourceKind.mcp) {
    throw MambaException(
      'MCP registrations can only be the target of an MCP transfer.',
      exitCode: 4,
    );
  }
  if (request.sourceKind != TransferResourceKind.mcp &&
      (request.fromScope == TransferScope.local ||
          request.toScope == TransferScope.local)) {
    throw MambaException(
      'The local scope is defined only for MCP registrations.',
      exitCode: 4,
    );
  }
  final target = request.targetKind;
  final allowed =
      (request.sourceKind == TransferResourceKind.mcp) ==
      (target == TransferResourceKind.mcp);
  if (!allowed) {
    throw MambaException(
      'Conversion from ${request.sourceKind.name} to ${target.name} is refused.',
      exitCode: 4,
    );
  }
  if (request.hasAgentInputs && !request.involvesAgent) {
    throw MambaException(
      'Agent conversion inputs are valid only when an Agent participates '
      'as the source or target kind.',
      exitCode: 4,
    );
  }
  if (request.omitFields.isNotEmpty &&
      request.sourceKind != TransferResourceKind.mcp) {
    throw MambaException(
      '--omit-field is valid only for MCP transfer.',
      exitCode: 4,
    );
  }
  if (request.sourceKind == request.targetKind &&
      request.from == request.to &&
      request.fromScope == request.toScope) {
    throw MambaException(
      'The source and destination selectors are identical; nothing would change.',
      exitCode: 4,
    );
  }
  final sourceProfile = TransferProfileCatalog.profileFor(request.from);
  final targetProfile = TransferProfileCatalog.profileFor(request.to);
  for (final entry in <(TransferResourceKind, HarnessId, String)>[
    (request.sourceKind, request.from, 'source'),
    (target, request.to, 'target'),
  ]) {
    final profile = entry.$2 == request.from ? sourceProfile : targetProfile;
    final availability = profile.availabilityOf(entry.$1);
    if (!availability.available) {
      throw MambaException(
        'The ${entry.$3} ${entry.$2.wireName} ${entry.$1.name} selector is '
        'unavailable: ${availability.reason ?? 'not supported'}.',
        exitCode: 4,
      );
    }
  }
}
