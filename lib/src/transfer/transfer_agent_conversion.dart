import 'dart:convert';

import '../agent_inspection.dart';
import '../authoring/native_field_matrix.dart';
import '../harness/harness_catalog.dart';
import '../services/agent_authoring_service.dart';
import '../services/lifecycle_state_service.dart';
import '../services/prompt_inspection_service.dart';
import 'transfer_profile.dart';
import 'transfer_request.dart';

/// The conversion inputs that were meaningful for one resource.
final class TransferInputConsumption {
  const TransferInputConsumption({
    this.decisions = const <String>{},
    this.sets = const <String>{},
    this.references = const <String>{},
    this.model = false,
    this.tools = false,
    this.effort = false,
  });

  static const empty = TransferInputConsumption();

  final Set<String> decisions;
  final Set<String> sets;
  final Set<String> references;
  final bool model;
  final bool tools;
  final bool effort;
}

/// The strict conversion account and rendered output of one Agent-related
/// transfer conversion.
final class TransferConversionOutcome {
  const TransferConversionOutcome({
    required this.entries,
    required this.blocks,
    required this.files,
    this.outputPath,
    this.planId,
    this.extra = const <String, Object?>{},
    this.consumption = TransferInputConsumption.empty,
  });

  final List<Map<String, Object?>> entries;
  final List<Map<String, Object?>> blocks;

  /// For Agent targets, `''` maps to the complete file content.
  /// For Skill/Prompt directory targets, keys are relative file paths.
  final Map<String, String> files;
  final String? outputPath;
  final String? planId;
  final Map<String, Object?> extra;
  final TransferInputConsumption consumption;

  bool get blocked => blocks.isNotEmpty;
}

/// Parses the closed decision vocabulary used by Agent transfer conversions.
final class TransferDecisions {
  TransferDecisions(Iterable<String> raw, {TransferAgentInputs? inputs})
    : _raw = raw.toSet(),
      _inputs = inputs ?? TransferAgentInputs.empty;

  final Set<String> _raw;
  final TransferAgentInputs _inputs;
  final Set<String> _consumed = <String>{};

  String? _match(String prefix, String field, {bool consume = true}) {
    final exact = '$prefix:$field';
    if (_raw.contains(exact)) {
      if (consume) _consumed.add(exact);
      return exact;
    }
    final equalsPrefix = '$exact=';
    for (final entry in _raw) {
      if (entry.startsWith(equalsPrefix)) {
        if (consume) _consumed.add(entry);
        return entry;
      }
    }
    final wildcard = '$prefix:*';
    if (_raw.contains(wildcard)) {
      if (consume) _consumed.add(wildcard);
      return wildcard;
    }
    return null;
  }

  bool _has(String prefix, String field) => _match(prefix, field) != null;

  bool omitted(String field) => _has('omit', field);

  bool mapped(String field) =>
      _has('map', field) ||
      _has('inherit', field) ||
      _has('widen', field) ||
      _has('field', field) ||
      (_inputs.model != null && field == 'model') ||
      (_inputs.tools.isNotEmpty && field == 'tools') ||
      (_inputs.effort != null && field == 'effort');

  String? mappedTarget(String field) {
    for (final entry in _raw) {
      final prefix = entry.startsWith('map:$field=')
          ? 'map:$field='
          : entry.startsWith('inherit:$field=')
          ? 'inherit:$field='
          : entry.startsWith('widen:$field=')
          ? 'widen:$field='
          : null;
      if (prefix != null) return entry.substring(prefix.length);
    }
    return null;
  }

  String? decisionToken(String field) {
    for (final prefix in const ['map', 'inherit', 'widen', 'omit', 'field']) {
      final match = _match(prefix, field, consume: false);
      if (match != null) return match;
    }
    return null;
  }

  void consume(String token) {
    if (_raw.contains(token)) _consumed.add(token);
  }

  Set<String> get consumed => Set<String>.unmodifiable(_consumed);

  Set<String> get all => _raw;
}

const Set<String> _safetyAgentFields = <String>{
  'model',
  'tools',
  'allowed-tools',
  'disallowed-tools',
  'effort',
  'model_reasoning_effort',
  'thinking',
  'hooks',
  'skills',
  'mcpServers',
  'mcp_servers',
  'permissions',
  'disable-model-invocation',
  'user-invocable',
  'mainAgent',
  'context',
  'agent',
};

/// Strict conversion engine for Agent ↔ Skill/Prompt and Agent → Agent
/// metadata inputs. It reuses the Agent inspection, field-matrix, and
/// authoring validation services instead of duplicating native semantics.
final class TransferAgentConversionEngine {
  const TransferAgentConversionEngine._();

  /// Converts an inspected Agent definition to a Skill or Prompt.
  static TransferConversionOutcome agentToInstruction({
    required AgentInspectionReport inspection,
    required TransferResourceKind targetKind,
    required HarnessId targetHarness,
    required String name,
    required TransferAgentInputs inputs,
    required List<String> decisions,
  }) {
    final entries = <Map<String, Object?>>[];
    final blocks = <Map<String, Object?>>[];
    final parsed = TransferDecisions(decisions, inputs: inputs);
    final consumedSets = <String>{};
    final consumedReferences = <String>{};
    var consumedModel = false;
    var consumedTools = false;
    var consumedEffort = false;
    TransferInputConsumption consumption() => TransferInputConsumption(
      decisions: Set<String>.unmodifiable(parsed.consumed),
      sets: Set<String>.unmodifiable(consumedSets),
      references: Set<String>.unmodifiable(consumedReferences),
      model: consumedModel,
      tools: consumedTools,
      effort: consumedEffort,
    );
    final targetProfile = TransferProfileCatalog.profileFor(targetHarness);
    final promptTemplate =
        targetKind == TransferResourceKind.prompt &&
        targetProfile.promptForm == TransferPromptForm.template;
    final targetFields = <String, Object?>{};
    final allowed = targetKind == TransferResourceKind.skill
        ? NativeFieldMatrix.forKind(
            AuthoringKind.skill,
            _profileFor(targetHarness),
          ).supportedNames.toSet()
        : promptTemplate
        ? const <String>{'description', 'argument-hint'}
        : PromptInspectionService.allowedFields(
            PromptForm.skill,
            _consumerFor(targetHarness),
          );

    void entry(String field, String outcome, [String detail = '']) =>
        entries.add(<String, Object?>{
          'field': field,
          'outcome': outcome,
          if (detail.isNotEmpty) 'detail': detail,
        });
    void block(String code, String message, [String? field]) =>
        blocks.add(<String, Object?>{
          'code': code,
          'severity': 'error',
          'message': message,
          if (field != null) 'field': field,
        });

    final sourceDescription = inspection.identity['description'];
    final resolvedDescription = sourceDescription is Map
        ? sourceDescription['resolved']
        : null;
    final description = inputs.sets.containsKey('description')
        ? inputs.sets['description']
        : resolvedDescription;
    if (description is! String || description.trim().isEmpty) {
      block(
        'MISSING_REQUIRED_FIELD',
        'A ${targetKind.name} target requires a nonempty description.',
        'description',
      );
    } else {
      targetFields['description'] = description;
      if (inputs.sets.containsKey('description')) {
        consumedSets.add('description');
      }
      entry('description', 'represented');
    }
    if (!promptTemplate) {
      targetFields['name'] = name;
      entry('name', 'represented');
    } else {
      entry('name', 'represented', 'rendered as the template file name');
    }
    entry(
      'instructions',
      'altered',
      'instruction text is preserved, but authority changes to the '
          '${targetKind.name} target; runtime equivalence is not claimed',
    );

    final sourceFields = Map<String, Object?>.from(inspection.nativeFields)
      ..remove('name')
      ..remove('description')
      ..remove('developer_instructions');
    // Typed inputs replace or introduce target fields.
    if (inputs.model != null) {
      if (!allowed.contains('model')) {
        block(
          'UNREPRESENTABLE_FIELD',
          'The ${targetHarness.wireName} ${targetKind.name} target has no '
              'model field for --model.',
          'model',
        );
      } else {
        targetFields['model'] = inputs.model;
        consumedModel = true;
        entry(
          'model',
          'altered',
          'explicit --model replacement; mapping decision implied',
        );
      }
      sourceFields.remove('model');
    }
    if (inputs.tools.isNotEmpty) {
      final targetToolField =
          targetKind == TransferResourceKind.skill ||
              (targetKind == TransferResourceKind.prompt && !promptTemplate)
          ? 'allowed-tools'
          : null;
      if (targetToolField == null || !allowed.contains(targetToolField)) {
        block(
          'UNREPRESENTABLE_FIELD',
          'The ${targetHarness.wireName} ${targetKind.name} target has no '
              'tool field for --tools.',
          'tools',
        );
      } else {
        targetFields[targetToolField] = inputs.tools;
        consumedTools = true;
        entry(
          'tools',
          'altered',
          'explicit --tools replacement; tool enforcement semantics differ',
        );
      }
      sourceFields.remove('tools');
    }
    if (inputs.effort != null) {
      final targetEffortField = targetKind == TransferResourceKind.prompt
          ? 'effort'
          : null;
      if (targetEffortField == null || !allowed.contains(targetEffortField)) {
        block(
          'UNREPRESENTABLE_FIELD',
          'The ${targetHarness.wireName} ${targetKind.name} target has no '
              'effort field for --effort.',
          'effort',
        );
      } else {
        targetFields[targetEffortField] = inputs.effort;
        consumedEffort = true;
        entry(
          'effort',
          'altered',
          'explicit --effort replacement; reasoning semantics differ',
        );
      }
      sourceFields.remove('effort');
      sourceFields.remove('model_reasoning_effort');
      sourceFields.remove('thinking');
    }

    for (final key in sourceFields.keys.toList()..sort()) {
      final value = sourceFields[key];
      if (parsed.omitted(key)) {
        entry(key, 'omitted', 'explicitly omitted by decision');
        continue;
      }
      final targetKey = _instructionTargetField(key);
      final supportsTarget =
          targetKey != null &&
          (allowed.contains(targetKey) ||
              targetKey == 'name' ||
              targetKey == 'description');
      if (parsed.mapped(key) || inputs.sets.containsKey(targetKey ?? key)) {
        if (!supportsTarget) {
          entry(
            key,
            'unrepresentable',
            'no ${targetHarness.wireName} ${targetKind.name} target field',
          );
          block(
            'UNREPRESENTABLE_FIELD',
            'The $key field cannot be represented in the '
                '${targetHarness.wireName} ${targetKind.name} target.',
            key,
          );
          continue;
        }
        if (inputs.sets.containsKey(targetKey)) {
          consumedSets.add(targetKey);
        }
        targetFields[targetKey] = inputs.sets.containsKey(targetKey)
            ? inputs.sets[targetKey]
            : value;
        entry(
          key,
          key == 'tools' || key == 'allowed-tools' ? 'altered' : 'represented',
          'explicit conversion decision',
        );
        continue;
      }
      if (supportsTarget && !_safetyAgentFields.contains(key)) {
        targetFields[targetKey] = value;
        entry(key, 'represented');
        continue;
      }
      if (_safetyAgentFields.contains(key)) {
        entry(key, 'unresolved', 'requires an explicit decision');
        block(
          'CONVERSION_DECISION_REQUIRED',
          'Conversion requires an explicit mapping or omission decision for '
              '$key. Use --decision omit:$key or map:$key.',
          key,
        );
        continue;
      }
      entry(
        key,
        'omitted',
        'dropped; the target form does not declare this field',
      );
    }

    for (final setEntry in inputs.sets.entries) {
      final field = setEntry.key;
      if (field == 'name' || field == 'description') {
        if (field == 'name' && !promptTemplate) {
          targetFields['name'] = setEntry.value;
          consumedSets.add(field);
        }
        continue;
      }
      final supports = allowed.contains(field);
      if (!supports) {
        block(
          'UNSUPPORTED_TARGET_FIELD',
          'The ${targetHarness.wireName} ${targetKind.name} target does not '
              'support --set $field.',
          field,
        );
        continue;
      }
      final shapeError = _validateValueShape(
        targetKind == TransferResourceKind.skill
            ? NativeFieldMatrix.forKind(
                AuthoringKind.skill,
                _profileFor(targetHarness),
              ).specFor(field)
            : null,
        setEntry.value,
      );
      if (shapeError != null) {
        block('INVALID_FIELD_VALUE', shapeError, field);
        continue;
      }
      targetFields[field] = setEntry.value;
      consumedSets.add(field);
      entries.add(<String, Object?>{
        'field': field,
        'outcome': 'altered',
        'detail': 'explicit --set target-native field',
      });
    }

    if (inputs.references.isNotEmpty) {
      block(
        'UNSUPPORTED_CONVERSION_INPUT',
        'The ${targetHarness.wireName} ${targetKind.name} target cannot '
            'consume Agent association reference mappings; remove the '
            '--reference input or explicitly remove each association.',
        'references',
      );
    }

    // Native association references must be mapped or explicitly removed.
    for (final reference in inspection.references) {
      final kind = reference['kind'];
      final refName = reference['name'];
      if (kind is! String || refName is! String) continue;
      if (!const <String>{'skill', 'mcp-server', 'hook'}.contains(kind)) {
        continue;
      }
      final key = '$kind:$refName';
      final removalDecision = 'reference:$key:remove';
      final hasRemovalDecision = decisions.contains(removalDecision);
      final omitted = parsed.omitted(key);
      if (hasRemovalDecision) parsed.consume(removalDecision);
      final removed = hasRemovalDecision || omitted;
      if (removed) {
        entry('reference:$key', 'omitted', 'explicit association removal');
        continue;
      }
      entry(
        'reference:$key',
        'unresolved',
        'requires an explicit mapping or removal decision',
      );
      block(
        'CONVERSION_DECISION_REQUIRED',
        'Conversion requires an explicit mapping or removal decision for '
            'association $key.',
        'reference:$key',
      );
    }

    if (blocks.isNotEmpty) {
      return TransferConversionOutcome(
        entries: entries,
        blocks: blocks,
        files: const <String, String>{},
        consumption: consumption(),
      );
    }

    final body = inspection.instructionText ?? '';
    final String? targetPath;
    final files = <String, String>{};
    if (targetKind == TransferResourceKind.skill) {
      targetPath = null;
      files['SKILL.md'] = _renderFrontmatter(targetFields, body);
    } else if (promptTemplate) {
      targetPath = null;
      files['$name.md'] = _renderFrontmatter(targetFields, body);
    } else {
      targetPath = null;
      targetFields['name'] = name;
      if (targetHarness == HarnessId.codex ||
          targetHarness == HarnessId.claude ||
          targetHarness == HarnessId.antigravity) {
        targetFields['disable-model-invocation'] = true;
      }
      files['SKILL.md'] = _renderFrontmatter(targetFields, body);
      if (targetHarness == HarnessId.codex) {
        files['agents/openai.yaml'] =
            'policy:\n  allow_implicit_invocation: false\n';
      }
    }
    return TransferConversionOutcome(
      entries: entries,
      blocks: const <Map<String, Object?>>[],
      files: files,
      outputPath: targetPath,
      consumption: consumption(),
    );
  }

  /// Converts a Skill/Prompt source document into a native Agent definition.
  static Future<TransferConversionOutcome> instructionToAgent({
    required Map<String, Object?> sourceFields,
    required String sourceBody,
    required TransferResourceKind sourceKind,
    required String name,
    required HarnessId targetHarness,
    required TransferAgentInputs inputs,
    required List<String> decisions,
    required LifecycleOptions options,
    required AgentAuthoringService authoring,
    required String outputPath,
  }) async {
    final entries = <Map<String, Object?>>[];
    final blocks = <Map<String, Object?>>[];
    final parsed = TransferDecisions(decisions, inputs: inputs);
    final consumedSets = <String>{};
    final consumedReferences = <String>{};
    var consumedModel = false;
    var consumedTools = false;
    var consumedEffort = false;
    TransferInputConsumption consumption() => TransferInputConsumption(
      decisions: Set<String>.unmodifiable(parsed.consumed),
      sets: Set<String>.unmodifiable(consumedSets),
      references: Set<String>.unmodifiable(consumedReferences),
      model: consumedModel,
      tools: consumedTools,
      effort: consumedEffort,
    );
    final harness = AgentHarness.values.singleWhere(
      (value) => value.name == targetHarness.wireName,
    );
    final matrix = NativeFieldMatrix.forKind(
      AuthoringKind.agent,
      _profileFor(targetHarness),
    );
    final targetFields = <String, Object?>{};
    final agentSpec = HarnessCatalog.instance.agentSpecById(targetHarness);
    final effortKey = agentSpec.effortKey;

    void entry(String field, String outcome, [String detail = '']) =>
        entries.add(<String, Object?>{
          'field': field,
          'outcome': outcome,
          if (detail.isNotEmpty) 'detail': detail,
        });
    void block(String code, String message, [String? field]) =>
        blocks.add(<String, Object?>{
          'code': code,
          'severity': 'error',
          'message': message,
          if (field != null) 'field': field,
        });

    final description = inputs.sets.containsKey('description')
        ? inputs.sets['description']
        : sourceFields['description'];
    if (description is! String || description.trim().isEmpty) {
      block(
        'MISSING_REQUIRED_FIELD',
        'An Agent target requires a nonempty description.',
        'description',
      );
    } else {
      targetFields['description'] = description;
      if (inputs.sets.containsKey('description')) {
        consumedSets.add('description');
      }
      entry('description', 'represented');
    }
    targetFields['name'] = name;
    entry('name', 'represented');
    entry(
      'instructions',
      'altered',
      'instruction text is preserved, but authority changes to the '
          '${targetHarness.wireName} Agent; runtime equivalence is not claimed',
    );

    final remaining = Map<String, Object?>.from(sourceFields)
      ..remove('name')
      ..remove('description');
    if (inputs.model != null) {
      if (matrix.specFor('model') == null) {
        block(
          'UNREPRESENTABLE_FIELD',
          'The ${targetHarness.wireName} Agent target has no model field.',
          'model',
        );
      } else {
        targetFields['model'] = inputs.model;
        consumedModel = true;
        entry('model', 'altered', 'explicit --model replacement');
      }
      remaining.remove('model');
    }
    if (inputs.tools.isNotEmpty) {
      if (matrix.specFor('tools') == null) {
        block(
          'UNREPRESENTABLE_FIELD',
          'The ${targetHarness.wireName} Agent target has no tools field.',
          'tools',
        );
      } else {
        targetFields['tools'] = inputs.tools;
        consumedTools = true;
        entry('tools', 'altered', 'explicit --tools replacement');
      }
      remaining.remove('tools');
      remaining.remove('allowed-tools');
    }
    if (inputs.effort != null) {
      if (effortKey == null) {
        block(
          'UNREPRESENTABLE_FIELD',
          'The ${targetHarness.wireName} Agent target has no effort field.',
          'effort',
        );
      } else {
        targetFields[effortKey] = inputs.effort;
        consumedEffort = true;
        entry('effort', 'altered', 'explicit --effort replacement');
      }
      remaining.remove('effort');
      remaining.remove('thinking');
      remaining.remove('model_reasoning_effort');
    }

    for (final key in remaining.keys.toList()..sort()) {
      final value = remaining[key];
      if (parsed.omitted(key)) {
        entry(key, 'omitted', 'explicitly omitted by decision');
        continue;
      }
      final targetKey = switch (key) {
        'allowed-tools' => 'tools',
        'effort' || 'thinking' || 'model_reasoning_effort' => effortKey ?? key,
        _ => key,
      };
      final spec = matrix.specFor(targetKey);
      if (parsed.mapped(key) || inputs.sets.containsKey(targetKey)) {
        if (spec == null) {
          entry(
            key,
            'unrepresentable',
            'no ${targetHarness.wireName} Agent target field',
          );
          block(
            'UNREPRESENTABLE_FIELD',
            'The $key field cannot be represented in the '
                '${targetHarness.wireName} Agent target.',
            key,
          );
          continue;
        }
        if (inputs.sets.containsKey(targetKey)) {
          consumedSets.add(targetKey);
        }
        targetFields[targetKey] = inputs.sets.containsKey(targetKey)
            ? inputs.sets[targetKey]
            : value;
        entry(
          key,
          key == 'allowed-tools' || key == 'tools' ? 'altered' : 'represented',
          'explicit conversion decision',
        );
        continue;
      }
      if (spec != null && !_safetyAgentFields.contains(key)) {
        targetFields[targetKey] = value;
        entry(key, 'represented');
        continue;
      }
      if (_safetyAgentFields.contains(key)) {
        entry(key, 'unresolved', 'requires an explicit decision');
        block(
          'CONVERSION_DECISION_REQUIRED',
          'Conversion requires an explicit mapping or omission decision for '
              '$key. Use --decision omit:$key or map:$key.',
          key,
        );
        continue;
      }
      entry(
        key,
        'omitted',
        'dropped; the Agent target does not declare this field',
      );
    }

    for (final setEntry in inputs.sets.entries) {
      final field = setEntry.key;
      if (field == 'name' || field == 'description') continue;
      final spec = matrix.specFor(field);
      if (spec == null) {
        block(
          'UNSUPPORTED_TARGET_FIELD',
          'The ${targetHarness.wireName} Agent target does not support '
              '--set $field.',
          field,
        );
        continue;
      }
      final shapeError = _validateValueShape(spec, setEntry.value);
      if (shapeError != null) {
        block('INVALID_FIELD_VALUE', shapeError, field);
        continue;
      }
      targetFields[field] = setEntry.value;
      consumedSets.add(field);
      entries.add(<String, Object?>{
        'field': field,
        'outcome': 'altered',
        'detail': 'explicit --set target-native field',
      });
    }

    if (blocks.isNotEmpty) {
      return TransferConversionOutcome(
        entries: entries,
        blocks: blocks,
        files: const <String, String>{},
        consumption: consumption(),
      );
    }

    final request = AuthoringRequest(
      operation: AuthoringOperation.compose,
      source: null,
      base: null,
      target: <String, Object?>{
        'harness': harness.name,
        'output': outputPath,
        'destination': 'native',
      },
      definition: targetFields,
      instructions: <String>[sourceBody],
      baseInstructions: 'replace',
      decisions: <String>{...decisions},
      references: inputs.references,
      context: options.cwd ?? options.processWorkingDirectory,
    );
    final planned = await authoring.plan(
      request,
      options,
      showInstructions: false,
    );
    final ready = planned.result.data['ready'] == true;
    if (!ready) {
      for (final diagnostic in planned.result.diagnostics) {
        final severity = diagnostic['severity'];
        if (severity != 'error') continue;
        blocks.add(<String, Object?>{
          'code': diagnostic['code'] ?? 'TARGET_VALIDATION_FAILED',
          'severity': 'error',
          'message': diagnostic['message'] ?? 'Target validation failed.',
          if (diagnostic['field'] != null) 'field': diagnostic['field'],
        });
      }
      if (blocks.isEmpty) {
        blocks.add(<String, Object?>{
          'code': 'TARGET_VALIDATION_FAILED',
          'severity': 'error',
          'message':
              'The rendered ${targetHarness.wireName} Agent target failed '
              'native validation.',
        });
      }
      return TransferConversionOutcome(
        entries: entries,
        blocks: blocks,
        files: const <String, String>{},
        outputPath: outputPath,
        consumption: consumption(),
      );
    }
    consumedReferences.addAll(inputs.references.keys);
    return TransferConversionOutcome(
      entries: entries,
      blocks: const <Map<String, Object?>>[],
      files: <String, String>{'': planned.content},
      outputPath: outputPath,
      planId: planned.result.data['planId'] as String?,
      extra: <String, Object?>{
        'targetProfile': planned.result.data['profile'],
        'runtimeEquivalence': 'notVerified',
      },
      consumption: consumption(),
    );
  }

  static String? _instructionTargetField(String key) => switch (key) {
    'tools' => 'allowed-tools',
    'effort' || 'model_reasoning_effort' || 'thinking' => 'effort',
    _ => key,
  };

  static String? _validateValueShape(NativeFieldSpec? spec, Object? value) {
    if (spec == null) return null;
    switch (spec.valueKind) {
      case NativeFieldValueKind.text:
        return value is String ? null : '${spec.name} requires a string.';
      case NativeFieldValueKind.flag:
        return value is bool ? null : '${spec.name} requires a boolean.';
      case NativeFieldValueKind.list:
        return value is List ? null : '${spec.name} requires a JSON array.';
      case NativeFieldValueKind.map:
        return value is Map ? null : '${spec.name} requires a JSON object.';
    }
  }

  static AuthoringProfile _profileFor(HarnessId harness) =>
      AuthoringProfile.values.byName(harness.wireName);

  static PromptConsumer _consumerFor(HarnessId harness) =>
      PromptConsumer.values.byName(harness.wireName);

  static String _renderFrontmatter(Map<String, Object?> fields, String body) {
    final entries = fields.entries.toList()
      ..sort((left, right) => left.key.compareTo(right.key));
    final frontmatter = entries
        .map((entry) => '${entry.key}: ${_yamlValue(entry.value)}')
        .join('\n');
    return '---\n$frontmatter\n---\n$body';
  }

  static String _yamlValue(Object? value) {
    if (value is List) return jsonEncode(value);
    if (value is Map) {
      return jsonEncode(
        value.map((key, item) => MapEntry(key.toString(), item.toString())),
      );
    }
    return jsonEncode(value);
  }
}

/// Expands wildcard decisions into the concrete source-field vocabulary the
/// shared Agent conversion engine understands. The original wildcard token is
/// retained by callers for batch accounting.
Set<String> expandTransferWildcardDecisions(
  Iterable<String> decisions,
  Iterable<String> sourceFields,
) {
  final expanded = <String>{};
  final fields = sourceFields
      .where(
        (field) =>
            field != 'name' &&
            field != 'description' &&
            field != 'developer_instructions' &&
            field != 'instructions',
      )
      .toSet();
  for (final token in decisions) {
    if (token == 'omit:*' || token == 'inherit:*') {
      final prefix = token.substring(0, token.length - 1);
      expanded.addAll(fields.map((field) => '$prefix$field'));
    } else if (token == 'widen:*' &&
        (fields.contains('tools') || fields.contains('allowed-tools'))) {
      expanded.add('widen:tools');
    }
  }
  return expanded;
}

/// Builds the per-resource input consumption account for the shared
/// Agent-to-Agent conversion service after it produced a ready plan.
TransferInputConsumption transferAgentConversionConsumption({
  required AgentInspectionReport inspection,
  required TransferAgentInputs inputs,
  required Iterable<String> decisions,
  required List<Map<String, Object?>> fields,
}) {
  final consumedDecisions = <String>{};
  const consumedOutcomes = <String>{
    'altered',
    'inherited',
    'omitted',
    'represented',
  };
  for (final field in fields) {
    final outcome = field['outcome'];
    final decision = field['decision'];
    if (outcome is! String ||
        !consumedOutcomes.contains(outcome) ||
        decision is! String) {
      continue;
    }
    consumedDecisions.addAll(_matchingDecisionTokens(decisions, decision));
  }
  final targetTools = inputs.tools.isNotEmpty
      ? inputs.tools
      : inputs.sets['tools'];
  final sourceTools =
      inspection.nativeFields['tools'] ??
      inspection.nativeFields['allowed-tools'];
  if (_broadensTransferTools(sourceTools, targetTools)) {
    consumedDecisions.addAll(_matchingDecisionTokens(decisions, 'widen:tools'));
  }
  return TransferInputConsumption(
    decisions: Set<String>.unmodifiable(consumedDecisions),
    sets: Set<String>.unmodifiable(inputs.sets.keys),
    references: Set<String>.unmodifiable(inputs.references.keys),
    model: inputs.model != null,
    tools: inputs.tools.isNotEmpty,
    effort: inputs.effort != null,
  );
}

Iterable<String> _matchingDecisionTokens(
  Iterable<String> tokens,
  String consumedDecision,
) sync* {
  final separator = consumedDecision.indexOf(':');
  if (separator <= 0) return;
  final kind = consumedDecision.substring(0, separator);
  final subject = consumedDecision.substring(separator + 1);
  for (final token in tokens) {
    if (token == consumedDecision ||
        token == '$kind:*' ||
        token.startsWith('$kind:$subject=')) {
      yield token;
    }
  }
}

bool _broadensTransferTools(Object? source, Object? target) {
  final sourceNames = _transferToolNames(source);
  final targetNames = _transferToolNames(target);
  return sourceNames.isNotEmpty &&
      targetNames.difference(sourceNames).isNotEmpty;
}

Set<String> _transferToolNames(Object? value) {
  final names = <String>[];
  if (value is List) {
    names.addAll(value.whereType<String>());
  } else if (value is String) {
    names.addAll(value.split(','));
  }
  return names
      .map((entry) => entry.trim().toLowerCase())
      .where((entry) => entry.isNotEmpty)
      .toSet();
}
