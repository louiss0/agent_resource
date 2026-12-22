import 'dart:convert';

import '../authoring/native_field_matrix.dart';
import '../harness/harness_catalog.dart';
import '../services/prompt_inspection_service.dart';
import 'transfer_profile.dart';

/// The disposition of one source field in a transfer conversion account.
enum TransferFieldDisposition {
  /// The field is carried to the target with its value preserved.
  represented,

  /// The field is carried with a recorded semantic change.
  altered,

  /// The field is inherited verbatim because the target form is identical.
  inherited,

  /// The field is deliberately dropped; the drop is disclosed.
  omitted,

  /// The field cannot be represented in the target form.
  unrepresentable,
}

/// One field account entry.
final class TransferFieldAccountEntry {
  const TransferFieldAccountEntry({
    required this.field,
    required this.disposition,
    this.detail = '',
  });

  final String field;
  final TransferFieldDisposition disposition;
  final String detail;

  Map<String, Object?> toJson() => <String, Object?>{
    'field': field,
    'disposition': disposition.name,
    if (detail.isNotEmpty) 'detail': detail,
  };
}

/// One blocking conversion refusal.
final class TransferConversionBlock {
  const TransferConversionBlock({required this.code, required this.message});

  final String code;
  final String message;

  Map<String, Object?> toJson() => <String, Object?>{
    'code': code,
    'message': message,
  };
}

/// The strict conversion assessment of one source-to-destination pair.
///
/// The result carries the field account, every blocking refusal, and the
/// native files the destination must render. A blocked result must never
/// reach the filesystem.
final class TransferConversionResult {
  const TransferConversionResult({
    required this.entries,
    required this.blocks,
    required this.renderedFiles,
    required this.removedEntries,
  });

  /// Per-field accounting, in deterministic field order.
  final List<TransferFieldAccountEntry> entries;

  /// Blocking refusals; any entry blocks the whole batch.
  final List<TransferConversionBlock> blocks;

  /// Native files to write inside the staged destination, keyed by
  /// slash-separated relative path.
  final Map<String, String> renderedFiles;

  /// Entries to remove from a copied source tree before publication.
  final List<String> removedEntries;

  bool get blocked => blocks.isNotEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'entries': [for (final entry in entries) entry.toJson()],
    'blocks': [for (final block in blocks) block.toJson()],
    'renderedFiles': renderedFiles.keys.toList()..sort(),
    'removedEntries': removedEntries,
  };
}

/// Native semantics of the protected source observation that conversion
/// must account for.
final class TransferSourceSemantics {
  const TransferSourceSemantics({
    this.argumentExpressions = const <String>[],
    this.dynamicShell = false,
    this.resourceReferences = false,
    this.extraEntries = const <String>[],
  });

  /// Active template argument expressions observed in the body.
  final List<String> argumentExpressions;

  /// Whether the body contains dynamic shell behavior.
  final bool dynamicShell;

  /// Whether the body references blocked bundled resource paths.
  final bool resourceReferences;

  /// Skill-directory entries a Prompt form cannot carry.
  final List<String> extraEntries;
}

/// Fields whose loss or rewrite is safety-significant: they change when or
/// how the harness invokes the resource.
const Set<String> _safetyFields = <String>{
  'allowed-tools',
  'disallowed-tools',
  'hooks',
  'arguments',
  'argument-hint',
  'model',
  'context',
  'agent',
  'effort',
  'disable-model-invocation',
  'user-invocable',
};

/// Strict Prompt/Skill conversion accounting and native rendering.
final class TransferConversionEngine {
  const TransferConversionEngine._();

  /// Assesses one source-to-destination conversion.
  ///
  /// [sourceForm] is the observed native form of the source view
  /// (`skill`, `skill-backed-prompt`, or `prompt-template`). [targetForm] is
  /// the form the destination namespace selects through its harness profile.
  /// [sourceFields] and [sourceBody] come from the protected source
  /// observation; [semantics] carries the native invocation evidence.
  static TransferConversionResult assess({
    required TransferResourceKind sourceKind,
    required TransferResourceKind targetKind,
    required HarnessId sourceHarness,
    required HarnessId targetHarness,
    required String sourceForm,
    required Map<String, Object?> sourceFields,
    required String sourceBody,
    required String name,
    required TransferSourceSemantics semantics,
  }) {
    final targetProfile = TransferProfileCatalog.profileFor(targetHarness);
    final targetForm = targetKind == TransferResourceKind.prompt
        ? targetProfile.promptForm
        : null;
    // A same-kind transfer is verbatim only when the native form is also
    // unchanged. Prompt is a harness-relative kind: a Claude skill-backed
    // Prompt and a Pi template are not interchangeable files.
    if (sourceKind == targetKind &&
        ((sourceKind == TransferResourceKind.skill && sourceForm == 'skill') ||
            (sourceKind == TransferResourceKind.prompt &&
                sourceForm == 'prompt-template' &&
                targetForm == TransferPromptForm.template))) {
      return _sameKind(
        kind: sourceKind,
        sourceForm: sourceForm,
        targetHarness: targetHarness,
        sourceFields: sourceFields,
      );
    }
    return switch ((sourceForm, targetForm)) {
      ('skill', TransferPromptForm.skillBacked) => _skillToSkillBackedPrompt(
        sourceHarness: sourceHarness,
        targetHarness: targetHarness,
        sourceFields: sourceFields,
        sourceBody: sourceBody,
        name: name,
        semantics: semantics,
      ),
      ('skill', TransferPromptForm.template) => _skillToTemplate(
        targetHarness: targetHarness,
        sourceFields: sourceFields,
        sourceBody: sourceBody,
        name: name,
        semantics: semantics,
      ),
      ('skill-backed-prompt', null) => _skillBackedPromptToSkill(
        targetHarness: targetHarness,
        sourceFields: sourceFields,
        sourceBody: sourceBody,
        name: name,
        semantics: semantics,
      ),
      ('skill-backed-prompt', TransferPromptForm.template) =>
        _skillBackedPromptToTemplate(
          targetHarness: targetHarness,
          sourceFields: sourceFields,
          sourceBody: sourceBody,
          name: name,
          semantics: semantics,
        ),
      ('prompt-template', null) => _templateToSkill(
        targetHarness: targetHarness,
        sourceFields: sourceFields,
        sourceBody: sourceBody,
        name: name,
        semantics: semantics,
      ),
      ('prompt-template', TransferPromptForm.skillBacked) =>
        _templateToSkillBackedPrompt(
          targetHarness: targetHarness,
          sourceFields: sourceFields,
          sourceBody: sourceBody,
          name: name,
          semantics: semantics,
        ),
      ('skill-backed-prompt', TransferPromptForm.skillBacked) =>
        _skillBackedPromptToSkillBackedPrompt(
          sourceHarness: sourceHarness,
          targetHarness: targetHarness,
          sourceFields: sourceFields,
          sourceBody: sourceBody,
          name: name,
          semantics: semantics,
        ),
      _ => TransferConversionResult(
        entries: const <TransferFieldAccountEntry>[],
        blocks: <TransferConversionBlock>[
          TransferConversionBlock(
            code: 'UNSUPPORTED_CONVERSION',
            message:
                'No documented conversion exists from $sourceForm to '
                '${targetForm?.name ?? 'skill'}.',
          ),
        ],
        renderedFiles: const <String, String>{},
        removedEntries: const <String>[],
      ),
    };
  }

  /// Same-kind transfers preserve the source bytes, but cross-harness
  /// transfers still require every declared field to be recognized by the
  /// destination profile. A copied unsupported field could retain behavior
  /// the destination cannot safely interpret.
  static TransferConversionResult _sameKind({
    required TransferResourceKind kind,
    required String sourceForm,
    required HarnessId targetHarness,
    required Map<String, Object?> sourceFields,
  }) {
    final entries = <TransferFieldAccountEntry>[];
    final blocks = <TransferConversionBlock>[];
    for (final key in sourceFields.keys.toList()..sort()) {
      final recognized = _targetRecognizes(
        kind: kind,
        form: sourceForm == 'prompt-template'
            ? PromptForm.template
            : PromptForm.skill,
        harness: targetHarness,
        field: key,
      );
      entries.add(
        TransferFieldAccountEntry(
          field: key,
          disposition: recognized
              ? TransferFieldDisposition.inherited
              : TransferFieldDisposition.unrepresentable,
          detail: recognized
              ? ''
              : 'the target profile does not declare this field',
        ),
      );
      if (!recognized) {
        blocks.add(
          TransferConversionBlock(
            code: 'UNSUPPORTED_FIELD',
            message:
                'The $key field is not declared by the ${targetHarness.wireName} '
                'Skill profile.',
          ),
        );
      }
    }
    return TransferConversionResult(
      entries: entries,
      blocks: blocks,
      renderedFiles: const <String, String>{},
      removedEntries: const <String>[],
    );
  }

  static bool _targetRecognizes({
    required TransferResourceKind kind,
    required PromptForm form,
    required HarnessId harness,
    required String field,
  }) {
    if (kind == TransferResourceKind.skill) {
      return NativeFieldMatrix.forKind(
            AuthoringKind.skill,
            _profileFor(harness),
          ).specFor(field) !=
          null;
    }
    return PromptInspectionService.allowedFields(
      form,
      _consumerFor(harness),
    ).contains(field);
  }

  static AuthoringProfile _profileFor(HarnessId harness) =>
      AuthoringProfile.values.byName(harness.wireName);

  static PromptConsumer _consumerFor(HarnessId harness) =>
      PromptConsumer.values.byName(harness.wireName);

  // ---------------------------------------------------------------------
  // Skill to Skill-backed Prompt
  // ---------------------------------------------------------------------

  static TransferConversionResult _skillToSkillBackedPrompt({
    required HarnessId sourceHarness,
    required HarnessId targetHarness,
    required Map<String, Object?> sourceFields,
    required String sourceBody,
    required String name,
    required TransferSourceSemantics semantics,
  }) {
    final blocks = <TransferConversionBlock>[];
    final entries = <TransferFieldAccountEntry>[];
    _blockSemantics(blocks, semantics, allowArguments: true);
    for (final entry in semantics.extraEntries) {
      blocks.add(
        TransferConversionBlock(
          code: 'EXTRA_ENTRY',
          message: 'A Prompt cannot carry the entry: $entry',
        ),
      );
    }

    final allowed = PromptInspectionService.allowedFields(
      PromptForm.skill,
      _consumerFor(targetHarness),
    );
    final fields = <String, Object?>{...sourceFields};
    fields['disable-model-invocation'] = true;
    for (final key in sourceFields.keys.toList()..sort()) {
      if (key == 'name' || key == 'description') {
        entries.add(
          TransferFieldAccountEntry(
            field: key,
            disposition: TransferFieldDisposition.represented,
          ),
        );
        continue;
      }
      if (allowed.contains(key)) {
        entries.add(
          TransferFieldAccountEntry(
            field: key,
            disposition: TransferFieldDisposition.represented,
          ),
        );
      } else if (_safetyFields.contains(key)) {
        entries.add(
          TransferFieldAccountEntry(
            field: key,
            disposition: TransferFieldDisposition.unrepresentable,
          ),
        );
        blocks.add(
          TransferConversionBlock(
            code: 'UNREPRESENTABLE_FIELD',
            message:
                'The $key field cannot be represented as a '
                '${targetHarness.wireName} Prompt.',
          ),
        );
      } else {
        fields.remove(key);
        entries.add(
          TransferFieldAccountEntry(
            field: key,
            disposition: TransferFieldDisposition.omitted,
            detail: 'dropped; the target Prompt form does not declare it',
          ),
        );
      }
    }
    if (!sourceFields.containsKey('disable-model-invocation')) {
      entries.add(
        const TransferFieldAccountEntry(
          field: 'disable-model-invocation',
          disposition: TransferFieldDisposition.altered,
          detail: 'set to disable automatic model invocation',
        ),
      );
    }
    if (blocks.isNotEmpty) {
      return TransferConversionResult(
        entries: entries,
        blocks: blocks,
        renderedFiles: const <String, String>{},
        removedEntries: const <String>[],
      );
    }
    return TransferConversionResult(
      entries: entries,
      blocks: const <TransferConversionBlock>[],
      renderedFiles: <String, String>{
        'SKILL.md': _renderSkillMarkdown(fields, sourceBody),
        if (targetHarness == HarnessId.codex)
          'agents/openai.yaml': _renderCodexPromptSidecar(),
      },
      removedEntries: const <String>[],
    );
  }

  // ---------------------------------------------------------------------
  // Skill to Pi template
  // ---------------------------------------------------------------------

  static TransferConversionResult _skillToTemplate({
    required HarnessId targetHarness,
    required Map<String, Object?> sourceFields,
    required String sourceBody,
    required String name,
    required TransferSourceSemantics semantics,
  }) {
    final blocks = <TransferConversionBlock>[];
    final entries = <TransferFieldAccountEntry>[];
    _blockSemantics(blocks, semantics, allowArguments: false);
    for (final entry in semantics.extraEntries) {
      blocks.add(
        TransferConversionBlock(
          code: 'EXTRA_ENTRY',
          message: 'A prompt template cannot carry the entry: $entry',
        ),
      );
    }
    final allowed = const <String>{'description', 'argument-hint'};
    final fields = <String, Object?>{};
    for (final key in sourceFields.keys.toList()..sort()) {
      if (key == 'name') {
        entries.add(
          const TransferFieldAccountEntry(
            field: 'name',
            disposition: TransferFieldDisposition.represented,
            detail: 'rendered as the template file name',
          ),
        );
        continue;
      }
      if (allowed.contains(key)) {
        fields[key] = sourceFields[key];
        entries.add(
          TransferFieldAccountEntry(
            field: key,
            disposition: TransferFieldDisposition.represented,
          ),
        );
      } else if (_safetyFields.contains(key)) {
        entries.add(
          TransferFieldAccountEntry(
            field: key,
            disposition: TransferFieldDisposition.unrepresentable,
          ),
        );
        blocks.add(
          TransferConversionBlock(
            code: 'UNREPRESENTABLE_FIELD',
            message:
                'The $key field cannot be represented as a '
                '${targetHarness.wireName} prompt template.',
          ),
        );
      } else {
        entries.add(
          TransferFieldAccountEntry(
            field: key,
            disposition: TransferFieldDisposition.omitted,
            detail:
                'dropped; the template form declares only '
                'description and argument-hint',
          ),
        );
      }
    }
    if (!sourceFields.containsKey('description')) {
      blocks.add(
        const TransferConversionBlock(
          code: 'MISSING_REQUIRED_FIELD',
          message: 'A prompt template requires a description.',
        ),
      );
    }
    if (blocks.isNotEmpty) {
      return TransferConversionResult(
        entries: entries,
        blocks: blocks,
        renderedFiles: const <String, String>{},
        removedEntries: const <String>[],
      );
    }
    return TransferConversionResult(
      entries: entries,
      blocks: const <TransferConversionBlock>[],
      renderedFiles: <String, String>{
        '$name.md': _renderFrontmatter(fields, sourceBody),
      },
      removedEntries: const <String>[],
    );
  }

  // ---------------------------------------------------------------------
  // Skill-backed Prompt to Skill
  // ---------------------------------------------------------------------

  static TransferConversionResult _skillBackedPromptToSkill({
    required HarnessId targetHarness,
    required Map<String, Object?> sourceFields,
    required String sourceBody,
    required String name,
    required TransferSourceSemantics semantics,
  }) {
    final blocks = <TransferConversionBlock>[];
    final entries = <TransferFieldAccountEntry>[];
    _blockSemantics(blocks, semantics, allowArguments: true);
    final allowed = NativeFieldMatrix.forKind(
      AuthoringKind.skill,
      _profileFor(targetHarness),
    ).supportedNames.toSet();
    final fields = <String, Object?>{...sourceFields};
    final removed = <String>[];
    if (sourceFields.containsKey('disable-model-invocation')) {
      fields.remove('disable-model-invocation');
      entries.add(
        const TransferFieldAccountEntry(
          field: 'disable-model-invocation',
          disposition: TransferFieldDisposition.unrepresentable,
          detail: 'the Skill form has no manual-only control',
        ),
      );
      blocks.add(
        const TransferConversionBlock(
          code: 'UNREPRESENTABLE_FIELD',
          message:
              'The disable-model-invocation field cannot be represented as a '
              'Skill.',
        ),
      );
    }
    if (sourceFields.containsKey('user-invocable')) {
      fields.remove('user-invocable');
      entries.add(
        const TransferFieldAccountEntry(
          field: 'user-invocable',
          disposition: TransferFieldDisposition.unrepresentable,
          detail: 'the Skill form has no explicit invocation control',
        ),
      );
      blocks.add(
        const TransferConversionBlock(
          code: 'UNREPRESENTABLE_FIELD',
          message: 'The user-invocable field cannot be represented as a Skill.',
        ),
      );
    }
    for (final key in sourceFields.keys.toList()..sort()) {
      if (key == 'disable-model-invocation' || key == 'user-invocable') {
        continue;
      }
      if (key == 'name' || key == 'description' || allowed.contains(key)) {
        entries.add(
          TransferFieldAccountEntry(
            field: key,
            disposition: TransferFieldDisposition.represented,
          ),
        );
      } else if (_safetyFields.contains(key)) {
        entries.add(
          TransferFieldAccountEntry(
            field: key,
            disposition: TransferFieldDisposition.unrepresentable,
          ),
        );
        blocks.add(
          TransferConversionBlock(
            code: 'UNREPRESENTABLE_FIELD',
            message:
                'The $key field cannot be represented as a '
                '${targetHarness.wireName} Skill.',
          ),
        );
      } else {
        fields.remove(key);
        entries.add(
          TransferFieldAccountEntry(
            field: key,
            disposition: TransferFieldDisposition.omitted,
            detail: 'dropped; the target Skill profile does not declare it',
          ),
        );
      }
    }
    removed.add('agents/openai.yaml');
    if (blocks.isNotEmpty) {
      return TransferConversionResult(
        entries: entries,
        blocks: blocks,
        renderedFiles: const <String, String>{},
        removedEntries: const <String>[],
      );
    }
    return TransferConversionResult(
      entries: entries,
      blocks: const <TransferConversionBlock>[],
      renderedFiles: <String, String>{
        'SKILL.md': _renderSkillMarkdown(fields, sourceBody),
      },
      removedEntries: removed,
    );
  }

  // ---------------------------------------------------------------------
  // Skill-backed Prompt to template / template to Skill-backed Prompt
  // ---------------------------------------------------------------------

  static TransferConversionResult _skillBackedPromptToTemplate({
    required HarnessId targetHarness,
    required Map<String, Object?> sourceFields,
    required String sourceBody,
    required String name,
    required TransferSourceSemantics semantics,
  }) {
    if (sourceFields.containsKey('disable-model-invocation')) {
      return TransferConversionResult(
        entries: const <TransferFieldAccountEntry>[
          TransferFieldAccountEntry(
            field: 'disable-model-invocation',
            disposition: TransferFieldDisposition.unrepresentable,
            detail: 'the template form has no equivalent safety control',
          ),
        ],
        blocks: const <TransferConversionBlock>[
          TransferConversionBlock(
            code: 'UNREPRESENTABLE_FIELD',
            message:
                'The disable-model-invocation field cannot be represented as '
                'a prompt template.',
          ),
        ],
        renderedFiles: const <String, String>{},
        removedEntries: const <String>[],
      );
    }
    final delegated = _skillToTemplate(
      targetHarness: targetHarness,
      sourceFields: <String, Object?>{...sourceFields},
      sourceBody: sourceBody,
      name: name,
      semantics: semantics,
    );
    if (delegated.blocked) return delegated;
    return TransferConversionResult(
      entries: <TransferFieldAccountEntry>[
        const TransferFieldAccountEntry(
          field: 'disable-model-invocation',
          disposition: TransferFieldDisposition.omitted,
          detail: 'dropped; a template has no invocation control',
        ),
        ...delegated.entries,
      ],
      blocks: delegated.blocks,
      renderedFiles: delegated.renderedFiles,
      removedEntries: delegated.removedEntries,
    );
  }

  static TransferConversionResult _templateToSkillBackedPrompt({
    required HarnessId targetHarness,
    required Map<String, Object?> sourceFields,
    required String sourceBody,
    required String name,
    required TransferSourceSemantics semantics,
  }) {
    final blocks = <TransferConversionBlock>[];
    final entries = <TransferFieldAccountEntry>[];
    // Template argument syntax is Pi-native; it is never rewritten into a
    // Skill-shaped Prompt.
    if (semantics.argumentExpressions.isNotEmpty) {
      blocks.add(
        TransferConversionBlock(
          code: 'UNREPRESENTABLE_ARGUMENTS',
          message:
              'Active template arguments cannot be represented as a '
              'Skill-backed Prompt.',
        ),
      );
    }
    if (semantics.dynamicShell) {
      blocks.add(
        const TransferConversionBlock(
          code: 'UNREPRESENTABLE_DYNAMIC_SHELL',
          message:
              'Dynamic shell behavior cannot be represented as a '
              'Skill-backed Prompt.',
        ),
      );
    }
    if (semantics.resourceReferences) {
      blocks.add(
        const TransferConversionBlock(
          code: 'UNREPRESENTABLE_RESOURCE_REFERENCE',
          message:
              'Bundled resource references cannot be represented as a '
              'Skill-backed Prompt.',
        ),
      );
    }
    final allowed = PromptInspectionService.allowedFields(
      PromptForm.skill,
      _consumerFor(targetHarness),
    );
    final fields = <String, Object?>{
      'name': name,
      'disable-model-invocation': true,
    };
    for (final key in sourceFields.keys.toList()..sort()) {
      if (allowed.contains(key)) {
        fields[key] = sourceFields[key];
        entries.add(
          TransferFieldAccountEntry(
            field: key,
            disposition: TransferFieldDisposition.represented,
          ),
        );
      } else {
        entries.add(
          TransferFieldAccountEntry(
            field: key,
            disposition: TransferFieldDisposition.unrepresentable,
          ),
        );
        blocks.add(
          TransferConversionBlock(
            code: 'UNREPRESENTABLE_FIELD',
            message:
                'The $key field cannot be represented as a '
                '${targetHarness.wireName} Prompt.',
          ),
        );
      }
    }
    if (sourceFields['description'] is! String ||
        (sourceFields['description'] as String).trim().isEmpty) {
      blocks.add(
        const TransferConversionBlock(
          code: 'MISSING_REQUIRED_FIELD',
          message: 'A Skill-backed Prompt requires a description.',
        ),
      );
    }
    entries.add(
      const TransferFieldAccountEntry(
        field: 'disable-model-invocation',
        disposition: TransferFieldDisposition.altered,
        detail: 'set to disable automatic model invocation',
      ),
    );
    if (blocks.isNotEmpty) {
      return TransferConversionResult(
        entries: entries,
        blocks: blocks,
        renderedFiles: const <String, String>{},
        removedEntries: const <String>[],
      );
    }
    return TransferConversionResult(
      entries: entries,
      blocks: const <TransferConversionBlock>[],
      renderedFiles: <String, String>{
        'SKILL.md': _renderSkillMarkdown(fields, sourceBody),
        if (targetHarness == HarnessId.codex)
          'agents/openai.yaml': _renderCodexPromptSidecar(),
      },
      removedEntries: const <String>[],
    );
  }

  // ---------------------------------------------------------------------
  // Template to Skill
  // ---------------------------------------------------------------------

  static TransferConversionResult _templateToSkill({
    required HarnessId targetHarness,
    required Map<String, Object?> sourceFields,
    required String sourceBody,
    required String name,
    required TransferSourceSemantics semantics,
  }) {
    final blocks = <TransferConversionBlock>[];
    final entries = <TransferFieldAccountEntry>[];
    if (semantics.argumentExpressions.isNotEmpty) {
      blocks.add(
        TransferConversionBlock(
          code: 'UNREPRESENTABLE_ARGUMENTS',
          message:
              'Active template arguments cannot be represented as a Skill.',
        ),
      );
    }
    if (semantics.dynamicShell) {
      blocks.add(
        const TransferConversionBlock(
          code: 'UNREPRESENTABLE_DYNAMIC_SHELL',
          message: 'Dynamic shell behavior cannot be represented as a Skill.',
        ),
      );
    }
    if (semantics.resourceReferences) {
      blocks.add(
        const TransferConversionBlock(
          code: 'UNREPRESENTABLE_RESOURCE_REFERENCE',
          message:
              'Bundled resource references cannot be represented as a Skill.',
        ),
      );
    }
    final allowed = NativeFieldMatrix.forKind(
      AuthoringKind.skill,
      _profileFor(targetHarness),
    ).supportedNames.toSet();
    final fields = <String, Object?>{'name': name};
    for (final key in sourceFields.keys.toList()..sort()) {
      if (allowed.contains(key)) {
        fields[key] = sourceFields[key];
        entries.add(
          TransferFieldAccountEntry(
            field: key,
            disposition: TransferFieldDisposition.represented,
          ),
        );
      } else {
        entries.add(
          TransferFieldAccountEntry(
            field: key,
            disposition: TransferFieldDisposition.omitted,
            detail: 'dropped; the target Skill profile does not declare it',
          ),
        );
      }
    }
    if (sourceFields['description'] is! String ||
        (sourceFields['description'] as String).trim().isEmpty) {
      blocks.add(
        const TransferConversionBlock(
          code: 'MISSING_REQUIRED_FIELD',
          message: 'A Skill requires a description.',
        ),
      );
    }
    if (blocks.isNotEmpty) {
      return TransferConversionResult(
        entries: entries,
        blocks: blocks,
        renderedFiles: const <String, String>{},
        removedEntries: const <String>[],
      );
    }
    return TransferConversionResult(
      entries: entries,
      blocks: const <TransferConversionBlock>[],
      renderedFiles: <String, String>{
        'SKILL.md': _renderSkillMarkdown(fields, sourceBody),
      },
      removedEntries: const <String>[],
    );
  }

  // ---------------------------------------------------------------------
  // Skill-backed Prompt to Skill-backed Prompt (cross-harness)
  // ---------------------------------------------------------------------

  static TransferConversionResult _skillBackedPromptToSkillBackedPrompt({
    required HarnessId sourceHarness,
    required HarnessId targetHarness,
    required Map<String, Object?> sourceFields,
    required String sourceBody,
    required String name,
    required TransferSourceSemantics semantics,
  }) {
    final allowed = PromptInspectionService.allowedFields(
      PromptForm.skill,
      _consumerFor(targetHarness),
    );
    final blocks = <TransferConversionBlock>[];
    final entries = <TransferFieldAccountEntry>[];
    final fields = <String, Object?>{...sourceFields};
    for (final key in sourceFields.keys.toList()..sort()) {
      if (key == 'name' || key == 'description' || allowed.contains(key)) {
        entries.add(
          TransferFieldAccountEntry(
            field: key,
            disposition: TransferFieldDisposition.represented,
          ),
        );
      } else if (_safetyFields.contains(key)) {
        entries.add(
          TransferFieldAccountEntry(
            field: key,
            disposition: TransferFieldDisposition.unrepresentable,
          ),
        );
        blocks.add(
          TransferConversionBlock(
            code: 'UNREPRESENTABLE_FIELD',
            message:
                'The $key field cannot be represented as a '
                '${targetHarness.wireName} Prompt.',
          ),
        );
      } else {
        entries.add(
          TransferFieldAccountEntry(
            field: key,
            disposition: TransferFieldDisposition.unrepresentable,
            detail: 'the target Prompt profile does not declare it',
          ),
        );
        blocks.add(
          TransferConversionBlock(
            code: 'UNSUPPORTED_FIELD',
            message:
                'The $key field cannot be represented by the '
                '${targetHarness.wireName} Prompt profile.',
          ),
        );
      }
    }
    // The manual-only control is expressed natively per harness: the
    // frontmatter flag everywhere except Codex, which requires the
    // agents/openai.yaml policy sidecar.
    if (targetHarness == HarnessId.codex &&
        fields['disable-model-invocation'] != true) {
      fields['disable-model-invocation'] = true;
      entries.add(
        const TransferFieldAccountEntry(
          field: 'disable-model-invocation',
          disposition: TransferFieldDisposition.altered,
          detail:
              'set; Codex Prompt authority also requires the '
              'agents/openai.yaml policy sidecar',
        ),
      );
    }
    final removed = <String>[];
    if (sourceHarness == HarnessId.codex) {
      removed.add('agents/openai.yaml');
      entries.add(
        const TransferFieldAccountEntry(
          field: 'agents/openai.yaml',
          disposition: TransferFieldDisposition.omitted,
          detail:
              'dropped; the target form does not use the Codex '
              'policy sidecar',
        ),
      );
    }
    if (blocks.isNotEmpty) {
      return TransferConversionResult(
        entries: entries,
        blocks: blocks,
        renderedFiles: const <String, String>{},
        removedEntries: const <String>[],
      );
    }
    return TransferConversionResult(
      entries: entries,
      blocks: const <TransferConversionBlock>[],
      renderedFiles: <String, String>{
        'SKILL.md': _renderSkillMarkdown(fields, sourceBody),
        if (targetHarness == HarnessId.codex)
          'agents/openai.yaml': _renderCodexPromptSidecar(),
      },
      removedEntries: removed,
    );
  }

  // ---------------------------------------------------------------------
  // Shared helpers
  // ---------------------------------------------------------------------

  static void _blockSemantics(
    List<TransferConversionBlock> blocks,
    TransferSourceSemantics semantics, {
    required bool allowArguments,
  }) {
    if (!allowArguments && semantics.argumentExpressions.isNotEmpty) {
      blocks.add(
        TransferConversionBlock(
          code: 'UNREPRESENTABLE_ARGUMENTS',
          message:
              'Active template arguments cannot be represented in the '
              'target form.',
        ),
      );
    }
    if (semantics.dynamicShell) {
      blocks.add(
        const TransferConversionBlock(
          code: 'UNREPRESENTABLE_DYNAMIC_SHELL',
          message:
              'Dynamic shell behavior cannot be represented in the '
              'target form.',
        ),
      );
    }
    if (semantics.resourceReferences) {
      blocks.add(
        const TransferConversionBlock(
          code: 'UNREPRESENTABLE_RESOURCE_REFERENCE',
          message:
              'Bundled resource references cannot be represented in '
              'the target form.',
        ),
      );
    }
  }

  /// Renders `SKILL.md` frontmatter and body. Field values use the same
  /// scalar encoding as the shared native renderer.
  static String _renderSkillMarkdown(
    Map<String, Object?> fields,
    String body,
  ) => _renderFrontmatter(fields, body);

  static String _renderCodexPromptSidecar() =>
      'policy:\n  allow_implicit_invocation: false\n';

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
