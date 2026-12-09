import 'dart:io';

import 'package:trelis/trelis.dart';

import '../src/diagnostics/app_diagnostics.dart';

import '../src/pack/pack_requests.dart';
import 'acquisition_progress.dart';
import 'agent_profile.dart';
import 'context_template_selector.dart';
import 'guided_value.dart';
import 'installation_approval.dart';
import 'installation_scope.dart';
import 'installation_source.dart';
import 'resource_selector.dart';
import 'skill_target_selector.dart';
import 'trelis_prompt_session.dart';

/// Composition-layer prompt adapters backed by one shared Trelis session.
///
/// Construct this once at the application composition boundary and inject its
/// callbacks into commands. It intentionally owns no service or lifecycle
/// policy; it only translates Trelis's typed outcomes to the application's
/// established nullable and boolean prompt contracts.
final class TrelisPromptAdapter {
  TrelisPromptAdapter({
    TrelisPromptSession? session,
    RailTheme? theme,
    AppDiagnostics? diagnostics,
    bool Function()? suppressProgress,
    this.hasTerminal,
  }) : session =
           session ??
           TrelisPromptSession(
             theme: theme,
             diagnostics: diagnostics,
             suppressProgress: suppressProgress,
             hasTerminal: hasTerminal,
           );

  /// The one shared interaction session used by all adapter methods.
  final TrelisPromptSession session;
  final bool Function()? hasTerminal;

  Future<String?> guidedValue(String label) =>
      GuidedValueComponent(label: label, session: session).render();

  Future<bool> confirmation(String label) => InstallationApprovalComponent(
    label: label,
    session: session,
    hasTerminal: hasTerminal,
  ).render();

  Future<String?> contextTemplateSelect(List<String> options) =>
      ContextTemplateSelectorComponent(
        options: options,
        session: session,
      ).render();

  Future<bool> contextTemplateConfirm(String summary) => confirmation(summary);

  Future<String?> installationSource([String? label]) =>
      InstallationSourceComponent(
        label: label ?? 'Resource source (Ctrl+C to cancel)',
        session: session,
      ).render();

  Future<String?> installationScope(List<String> options, [String? label]) =>
      InstallationScopeComponent(
        options: options,
        label: label ?? 'Installation scope (Ctrl+C to cancel)',
        session: session,
      ).render();

  Future<String?> agentProfile([String? label]) => AgentProfileComponent(
    label: label ?? 'Native agent profile (Ctrl+C to cancel)',
    session: session,
  ).render();

  Future<List<int>?> resourceSelection(
    String label,
    List<String> options, [
    List<int>? defaults,
  ]) => ResourceSelectorComponent(
    label: label,
    options: options,
    defaults: defaults ?? const <int>[],
    session: session,
  ).render();

  Future<List<int>?> skillTargetSelection(
    String label,
    List<String> options, [
    List<int>? defaults,
  ]) => SkillTargetSelectorComponent(
    label: label,
    options: options,
    defaults: defaults ?? const <int>[],
    session: session,
  ).render();

  Future<bool> packConfirmation(String label) => confirmation(label);

  Future<List<int>?> packMultiChoice(
    String label,
    List<String> choices, [
    List<int>? defaults,
  ]) => resourceSelection(label, choices, defaults);

  Future<String?> packChoice(String label, List<String> choices) async {
    if (choices.isEmpty) return null;
    final result = await session.select<String>(label, [
      for (final choice in choices) Choice<String>(choice, choice),
    ]);
    return switch (result) {
      Accepted<String>(:final value) => value,
      Cancelled<String>() ||
      Interrupted<String>() ||
      InputEnded<String>() ||
      Unavailable<String>() => null,
    };
  }

  /// Prints the already-redacted plan as ordinary command output, then asks
  /// for approval through the shared session.
  Future<bool> mcpPlanApproval(String completePlanPreview) async {
    stdout.writeln(completePlanPreview);
    return confirmation(
      'Approve this reviewed MCP mutation plan? (Ctrl+C to cancel)',
    );
  }

  /// Prints the already-redacted conversion plan as ordinary command output,
  /// then asks for approval through the shared session.
  Future<bool> mcpConversionApproval(String completePlanPreview) async {
    stdout.writeln(completePlanPreview);
    return confirmation(
      'Approve this reviewed MCP conversion plan? (Ctrl+C to cancel)',
    );
  }

  /// Runs acquisition work using the session's spinner and verbosity policy.
  Future<T> acquisition<T>(String label, Future<T> Function() work) =>
      AcquisitionProgressComponent(label: label, session: session).render(work);

  /// The callback bundle consumed by Pack lifecycle operations.
  PackPrompts get packPrompts => PackPrompts(
    confirmation: packConfirmation,
    choice: packChoice,
    multiChoice: packMultiChoice,
  );
}
