import 'package:agent_resource/src/harness/harness_catalog.dart';
import 'package:agent_resource/src/transfer/transfer_conversion.dart';
import 'package:agent_resource/src/transfer/transfer_profile.dart';
import 'package:test/test.dart';

void main() {
  const fields = <String, Object?>{
    'name': 'review',
    'description': 'Reviews changes.',
  };

  test('converts a skill-backed Prompt to a Pi Prompt template', () {
    final result = TransferConversionEngine.assess(
      sourceKind: TransferResourceKind.prompt,
      targetKind: TransferResourceKind.prompt,
      sourceHarness: HarnessId.claude,
      targetHarness: HarnessId.pi,
      sourceForm: 'skill-backed-prompt',
      sourceFields: fields,
      sourceBody: 'Read the diff.\n',
      name: 'review',
      semantics: const TransferSourceSemantics(),
    );

    expect(result.blocked, isFalse, reason: result.toJson().toString());
    expect(result.renderedFiles.keys, contains('review.md'));
  });

  test('converts a Pi Prompt template to a skill-backed Prompt', () {
    final result = TransferConversionEngine.assess(
      sourceKind: TransferResourceKind.prompt,
      targetKind: TransferResourceKind.prompt,
      sourceHarness: HarnessId.pi,
      targetHarness: HarnessId.claude,
      sourceForm: 'prompt-template',
      sourceFields: fields,
      sourceBody: 'Read the diff.\n',
      name: 'review',
      semantics: const TransferSourceSemantics(),
    );

    expect(result.blocked, isFalse, reason: result.toJson().toString());
    expect(result.renderedFiles.keys, contains('SKILL.md'));
  });

  test('preserves Pi template fields on same-kind transfers', () {
    final result = TransferConversionEngine.assess(
      sourceKind: TransferResourceKind.prompt,
      targetKind: TransferResourceKind.prompt,
      sourceHarness: HarnessId.pi,
      targetHarness: HarnessId.pi,
      sourceForm: 'prompt-template',
      sourceFields: const <String, Object?>{
        'description': 'Reviews changes.',
        'argument-hint': '[path]',
      },
      sourceBody: 'Read the diff.\n',
      name: 'review',
      semantics: const TransferSourceSemantics(),
    );

    expect(result.blocked, isFalse, reason: result.toJson().toString());
    expect(result.entries, hasLength(2));
  });

  test('blocks unsupported fields in same-kind cross-harness Skills', () {
    final result = TransferConversionEngine.assess(
      sourceKind: TransferResourceKind.skill,
      targetKind: TransferResourceKind.skill,
      sourceHarness: HarnessId.claude,
      targetHarness: HarnessId.codex,
      sourceForm: 'skill',
      sourceFields: const <String, Object?>{
        'name': 'review',
        'description': 'Reviews changes.',
        'disallowed-tools': <String>['Bash'],
      },
      sourceBody: 'Read the diff.\n',
      name: 'review',
      semantics: const TransferSourceSemantics(),
    );

    expect(result.blocked, isTrue);
    expect(
      result.blocks.map((block) => block.code),
      contains('UNSUPPORTED_FIELD'),
    );
  });

  test('blocks unsupported fields in cross-harness Skill-backed Prompts', () {
    final result = TransferConversionEngine.assess(
      sourceKind: TransferResourceKind.prompt,
      targetKind: TransferResourceKind.prompt,
      sourceHarness: HarnessId.claude,
      targetHarness: HarnessId.codex,
      sourceForm: 'skill-backed-prompt',
      sourceFields: const <String, Object?>{
        'name': 'review',
        'description': 'Reviews changes.',
        'unknown-field': 'not supported',
      },
      sourceBody: 'Read the diff.\n',
      name: 'review',
      semantics: const TransferSourceSemantics(),
    );

    expect(result.blocked, isTrue);
    expect(
      result.blocks.map((block) => block.code),
      contains('UNSUPPORTED_FIELD'),
    );
  });

  test('blocks manual-only control when converting to a Skill', () {
    final result = TransferConversionEngine.assess(
      sourceKind: TransferResourceKind.prompt,
      targetKind: TransferResourceKind.skill,
      sourceHarness: HarnessId.claude,
      targetHarness: HarnessId.codex,
      sourceForm: 'skill-backed-prompt',
      sourceFields: const <String, Object?>{
        'name': 'review',
        'description': 'Reviews changes.',
        'disable-model-invocation': true,
      },
      sourceBody: 'Read the diff.\n',
      name: 'review',
      semantics: const TransferSourceSemantics(),
    );

    expect(result.blocked, isTrue);
    expect(
      result.blocks.map((block) => block.code),
      contains('UNREPRESENTABLE_FIELD'),
    );
  });

  test('does not offer Antigravity Prompt destinations', () {
    final profile = TransferProfileCatalog.profileFor(HarnessId.antigravity);
    final availability = profile.availabilityOf(
      TransferResourceKind.prompt,
      version: '1.0.0',
    );

    expect(profile.promptForm, TransferPromptForm.unsupported);
    expect(availability.available, isFalse);
  });

  test('rejects malformed harness versions', () {
    final profile = TransferProfileCatalog.profileFor(HarnessId.claude);
    final availability = profile.availabilityOf(
      TransferResourceKind.prompt,
      version: 'stable',
    );

    expect(availability.available, isFalse);
    expect(availability.reason, contains('malformed'));
  });
}
