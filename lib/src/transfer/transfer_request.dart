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
  if (request.hasAgentInputs) {
    _validateTransferAgentInputs(request.agent);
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

final RegExp _decisionSubjectPattern = RegExp(r'^[^\s:=]+(?::[^\s:=]+)*$');

/// One syntactically valid token from the closed `--decision` vocabulary.
final class _TransferDecision {
  const _TransferDecision({
    required this.token,
    required this.kind,
    required this.subject,
    this.target,
  });

  final String token;
  final String kind;
  final String subject;

  /// The explicit target in `map:<field>=<target>` form, or the final
  /// operation/target segment of a `reference:` decision.
  final String? target;

  static _TransferDecision? parse(String token) {
    if (token.isEmpty || token.trim() != token) return null;
    final separator = token.indexOf(':');
    if (separator <= 0 || separator == token.length - 1) return null;
    final kind = token.substring(0, separator);
    final remainder = token.substring(separator + 1);
    if (kind == 'reference') {
      final parts = remainder.split(':');
      if (parts.length != 3 ||
          parts.any(
            (part) => part.isEmpty || part.trim() != part || part.contains('='),
          )) {
        return null;
      }
      return _TransferDecision(
        token: token,
        kind: kind,
        subject: '${parts[0]}:${parts[1]}',
        target: parts[2],
      );
    }
    if (!const <String>{
      'omit',
      'map',
      'inherit',
      'widen',
      'field',
    }.contains(kind)) {
      return null;
    }
    final equals = remainder.indexOf('=');
    final subject = equals < 0 ? remainder : remainder.substring(0, equals);
    final target = equals < 0 ? null : remainder.substring(equals + 1);
    if (subject.isEmpty || !_decisionSubjectPattern.hasMatch(subject)) {
      return null;
    }
    if (subject == '*') {
      if (!const <String>{'omit', 'inherit', 'widen'}.contains(kind) ||
          target != null) {
        return null;
      }
    } else if (subject.contains('*')) {
      return null;
    }
    if ((kind == 'omit' || kind == 'field') && target != null) return null;
    if ((kind == 'map' || kind == 'inherit' || kind == 'widen') &&
        target != null &&
        (target.isEmpty || !_decisionSubjectPattern.hasMatch(target))) {
      return null;
    }
    return _TransferDecision(
      token: token,
      kind: kind,
      subject: subject,
      target: target,
    );
  }
}

void _validateTransferAgentInputs(TransferAgentInputs inputs) {
  final decisions = <_TransferDecision>[];
  final seen = <String>{};
  for (final token in inputs.decisions) {
    final decision = _TransferDecision.parse(token);
    if (decision == null) {
      throw MambaException(
        'Unknown --decision token "$token". Use omit:<field>, map:<field>, '
        'inherit:<field>, widen:<field>, field:<field>, '
        'reference:<kind>:<source>:<target|add|remove>, or the omit:*, '
        'inherit:*, and widen:* wildcard forms.',
        exitCode: 4,
      );
    }
    if (seen.add(token)) decisions.add(decision);
  }
  _validateDecisionContradictions(decisions);
  _validateTypedInputContradictions(inputs, decisions);
}

void _validateDecisionContradictions(List<_TransferDecision> decisions) {
  for (var leftIndex = 0; leftIndex < decisions.length; leftIndex++) {
    final left = decisions[leftIndex];
    for (
      var rightIndex = leftIndex + 1;
      rightIndex < decisions.length;
      rightIndex++
    ) {
      final right = decisions[rightIndex];
      if (left.kind == 'reference' || right.kind == 'reference') {
        _validateReferencePair(left, right);
        continue;
      }
      if (!_decisionSubjectsOverlap(left.subject, right.subject)) continue;
      if (left.kind == right.kind) {
        if (left.target != right.target) {
          _contradiction(left.token, right.token);
        }
        continue;
      }
      final pair = <String>{left.kind, right.kind};
      if (pair.contains('omit') ||
          pair.containsAll(<String>{'map', 'inherit'}) ||
          pair.containsAll(<String>{'inherit', 'widen'})) {
        _contradiction(left.token, right.token);
      }
    }
  }
}

void _validateReferencePair(_TransferDecision left, _TransferDecision right) {
  if (left.kind != 'reference' || right.kind != 'reference') {
    final reference = left.kind == 'reference' ? left : right;
    final decision = left.kind == 'reference' ? right : left;
    if (reference.target != 'remove' &&
        reference.target != 'add' &&
        decision.kind == 'omit' &&
        _decisionSubjectsOverlap(reference.subject, decision.subject)) {
      _contradiction(reference.token, decision.token);
    }
    return;
  }
  if (left.subject != right.subject || left.target == right.target) return;
  final remaps =
      left.target != 'add' &&
      left.target != 'remove' &&
      right.target != 'add' &&
      right.target != 'remove';
  if (left.target == 'remove' ||
      right.target == 'remove' ||
      remaps ||
      left.target == 'add' ||
      right.target == 'add') {
    _contradiction(left.token, right.token);
  }
}

void _validateTypedInputContradictions(
  TransferAgentInputs inputs,
  List<_TransferDecision> decisions,
) {
  String? conflictingDecision(String subject) {
    for (final decision in decisions) {
      if (decision.kind == 'reference') continue;
      if ((decision.kind == 'omit' || decision.kind == 'inherit') &&
          _decisionSubjectsOverlap(subject, decision.subject)) {
        return decision.token;
      }
    }
    return null;
  }

  void requireNoDecisionConflict(String label, String subject) {
    final conflict = conflictingDecision(subject);
    if (conflict != null) _contradiction(label, conflict);
  }

  if (inputs.model != null) {
    requireNoDecisionConflict('--model', 'model');
    if (inputs.sets.containsKey('model')) {
      _contradiction('--model', '--set model');
    }
  }
  if (inputs.tools.isNotEmpty) {
    requireNoDecisionConflict('--tools', 'tools');
    if (inputs.sets.containsKey('tools') ||
        inputs.sets.containsKey('allowed-tools')) {
      _contradiction('--tools', '--set tools/allowed-tools');
    }
  }
  if (inputs.effort != null) {
    requireNoDecisionConflict('--effort', 'effort');
    if (inputs.sets.containsKey('effort') ||
        inputs.sets.containsKey('model_reasoning_effort') ||
        inputs.sets.containsKey('thinking')) {
      _contradiction('--effort', '--set effort');
    }
  }
  for (final field in inputs.sets.keys) {
    final conflict = conflictingDecision(field);
    if (conflict != null) _contradiction('--set $field', conflict);
  }
  for (final entry in inputs.references.entries) {
    for (final decision in decisions) {
      if (decision.kind == 'reference' && decision.subject == entry.key) {
        if (decision.target == 'remove') {
          _contradiction('--reference ${entry.key}', decision.token);
        }
        if (decision.target != 'add' && decision.target != entry.value) {
          _contradiction('--reference ${entry.key}', decision.token);
        }
      }
      if (decision.kind == 'omit' &&
          _decisionSubjectsOverlap(entry.key, decision.subject)) {
        _contradiction('--reference ${entry.key}', decision.token);
      }
    }
  }
}

bool _decisionSubjectsOverlap(String left, String right) {
  if (left == '*' || right == '*') return true;
  return _canonicalDecisionSubject(left) == _canonicalDecisionSubject(right);
}

String _canonicalDecisionSubject(String subject) => switch (subject) {
  'model_reasoning_effort' || 'thinking' => 'effort',
  'allowed-tools' => 'tools',
  _ => subject,
};

Never _contradiction(String left, String right) {
  throw MambaException(
    'Contradictory Agent conversion inputs: $left conflicts with $right.',
    exitCode: 4,
  );
}
