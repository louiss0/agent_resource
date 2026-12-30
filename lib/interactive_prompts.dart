import 'dart:io';

import 'package:trelis/trelis.dart';

import 'components/context_template_selector.dart';
import 'components/guided_value.dart';
import 'components/installation_approval.dart';
import 'components/resource_selector.dart';
import 'components/trelis_prompt_adapter.dart';
import 'components/trelis_prompt_session.dart';
import 'src/diagnostics/app_diagnostics.dart';
import 'src/services/pack_lifecycle_service.dart';
import 'src/visualize/instruction_discovery.dart';

/// The composition-layer prompt adapters.
///
/// The services in `lib/src/services/` expose their questions as injectable
/// callbacks and never import the prompt components. These adapters are the
/// production implementations of those callbacks: the composition root and
/// the command constructors wire them so that an interactive invocation asks
/// the operator through the terminal components. Tests inject scripted
/// answers instead.

/// Asks the operator for one native field value.
Future<String?> interactiveGuidedValue(String label) =>
    GuidedValueComponent(label: label).render();

/// Asks the operator to confirm a reviewed publication.
Future<bool> interactiveGuidedConfirmation(String summary) =>
    InstallationApprovalComponent(label: summary).render();

/// Discloses the value-free plugin scaffold review without asking; used
/// when `--yes` skips only the confirmation question.
void interactivePluginReviewDisclosure(String summary) =>
    stdout.writeln(summary);

/// Discloses the complete redacted MCP mutation plan, then requires a
/// confirmation. When no terminal is attached approval is false (cancelled).
Future<bool> interactiveMcpPlanApproval(String completePlanPreview) async {
  stdout.writeln(completePlanPreview);
  return InstallationApprovalComponent(
    label: 'Approve this reviewed MCP mutation plan? (Ctrl+C to cancel)',
  ).render();
}

/// Discloses the complete redacted MCP conversion plan, then requires a
/// confirmation.
Future<bool> interactiveMcpConversionApproval(
  String completePlanPreview,
) async {
  stdout.writeln(completePlanPreview);
  return InstallationApprovalComponent(
    label: 'Approve this reviewed MCP conversion plan? (Ctrl+C to cancel)',
  ).render();
}

/// Asks the operator to select one stored context template.
Future<String?> interactiveContextTemplateSelect(List<String> options) =>
    ContextTemplateSelectorComponent(options: options).render();

/// Asks the operator to confirm one reviewed context template publication.
Future<bool> interactiveContextTemplateConfirm(String summary) =>
    InstallationApprovalComponent(label: summary).render();

/// Asks the operator a yes/no question about a Pack operation.
Future<bool> interactivePackConfirmation(String label) =>
    InstallationApprovalComponent(label: label).render();

/// Asks the operator to select harnesses from a numbered list.
Future<List<int>?> interactivePackMultiChoice(
  String label,
  List<String> choices, [
  List<int>? defaults,
]) => ResourceSelectorComponent(
  defaults: defaults ?? const <int>[],
  label: '$label (Ctrl+C to cancel)',
  options: choices,
).render();

/// Asks the operator for one word out of a small set of choices.
Future<String?> interactivePackChoice(
  String label,
  List<String> choices,
) async {
  if (choices.isEmpty) return null;
  final session = TrelisPromptSession();
  final result = await session.select<String>(label, [
    for (final choice in choices) Choice<String>(choice, choice),
  ]);
  return session.valueOrNull(result);
}

/// Asks the operator to pick one discovered instruction resource.
Future<InstructionCandidate?> interactiveInstructionCandidate(
  List<InstructionCandidate> candidates,
) async {
  if (candidates.isEmpty) return null;
  final session = TrelisPromptSession();
  final result = await session.select<InstructionCandidate>(
    'Select an instruction resource',
    [
      for (final candidate in candidates)
        Choice<InstructionCandidate>(candidate, candidate.label),
    ],
  );
  return session.valueOrNull(result);
}

/// The production prompt set of a Pack lifecycle run.
const PackPrompts interactivePackPrompts = PackPrompts(
  confirmation: interactivePackConfirmation,
  choice: interactivePackChoice,
  multiChoice: interactivePackMultiChoice,
);

/// Creates the composition-owned Trelis adapter for one invocation.
///
/// The caller should retain the returned adapter for the whole active
/// invocation and inject its callbacks into commands; do not construct one
/// per prompt.
TrelisPromptAdapter createTrelisPromptAdapter({
  TrelisPromptSession? session,
  RailTheme? theme,
  AppDiagnostics? diagnostics,
  bool Function()? suppressProgress,
  bool Function()? hasTerminal,
}) => TrelisPromptAdapter(
  session: session,
  theme: theme,
  diagnostics: diagnostics,
  suppressProgress: suppressProgress,
  hasTerminal: hasTerminal,
);
