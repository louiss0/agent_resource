import 'dart:io';

import 'package:path/path.dart' as p;

import '../../components/agent_profile.dart';
import '../../components/installation_approval.dart';
import '../../components/installation_scope.dart';
import '../../components/installation_source.dart';
import '../../components/resource_selector.dart';
import '../../components/skill_target_selector.dart';
import '../services/lifecycle_state_service.dart';
import 'installation_plan.dart';
import 'resource_catalog.dart';

enum InteractionAnswerStatus { value, empty, cancelled }

final class InteractionAnswer<T> {
  const InteractionAnswer._(this.status, this.value);

  factory InteractionAnswer.value(T value) =>
      InteractionAnswer._(InteractionAnswerStatus.value, value);
  factory InteractionAnswer.empty() =>
      InteractionAnswer._(InteractionAnswerStatus.empty, null);
  factory InteractionAnswer.cancelled() =>
      InteractionAnswer._(InteractionAnswerStatus.cancelled, null);

  final InteractionAnswerStatus status;
  final T? value;
}

/// Typed interaction seam. Display strings and raw indices never cross it.
abstract interface class InstallationInteraction {
  bool get isInteractive;

  Future<bool> offerUserScope();

  /// Asks the operator to choose between project and user installation scope.
  Future<InteractionAnswer<LifecycleScope>> selectScope();

  Future<InteractionAnswer<String>> requestSource();

  Future<InteractionAnswer<List<CatalogOffering>>> selectResources(
    List<CatalogOffering> offerings, {
    String? group,
  });

  Future<InteractionAnswer<List<InstallationTarget>>> selectTargets(
    List<InstallationTarget> compatible,
    Set<InstallationTarget> detected,
  );

  Future<InteractionAnswer<NativeAgentProfile>> requestAgentProfile();

  void presentPlan(String completePlanPreview);

  Future<InteractionAnswer<bool>> approve(String completePlanPreview);

  Future<bool> offerPreferenceSave(
    List<String> preferences, {
    required String scope,
  });

  /// One offer to also publish derived native Prompt templates; returns the
  /// prompt-capable harnesses selected by the user (empty when declined).
  Future<List<String>> offerDerivedPrompts(
    List<String> eligibleSkills,
    List<String> harnesses,
  );
}

final class InteractInstallationInteraction implements InstallationInteraction {
  InteractInstallationInteraction({bool Function()? terminal})
    : _terminal = terminal ?? (() => stdin.hasTerminal && stdout.hasTerminal);

  final bool Function() _terminal;

  @override
  bool get isInteractive => _terminal();

  @override
  Future<bool> offerUserScope() => const InstallationApprovalComponent(
    label: 'Project context is unavailable. Use user scope instead?',
  ).render();

  @override
  Future<InteractionAnswer<LifecycleScope>> selectScope() => _guard(() async {
    final selected = await InstallationScopeComponent(
      options: <String>[
        LifecycleScope.project.name,
        LifecycleScope.user.name,
      ],
    ).render();
    if (selected == null) return InteractionAnswer.cancelled();
    return InteractionAnswer.value(
      LifecycleScope.values.singleWhere((scope) => scope.name == selected),
    );
  });

  @override
  Future<InteractionAnswer<String>> requestSource() => _guard(() async {
    final source = await const InstallationSourceComponent().render();
    return source == null
        ? InteractionAnswer.cancelled()
        : InteractionAnswer.value(source);
  });

  @override
  Future<InteractionAnswer<List<CatalogOffering>>> selectResources(
    List<CatalogOffering> offerings, {
    String? group,
  }) => _guard(() async {
    final selected = await ResourceSelectorComponent(
      label: group == null
          ? 'Select resources (Ctrl+C to cancel)'
          : 'Select resources: $group (Ctrl+C to cancel)',
      options: [
        for (final offering in offerings) resourceChoiceLabel(offering),
      ],
    ).render();
    if (selected == null) return InteractionAnswer.cancelled();
    if (selected.isEmpty) return InteractionAnswer.empty();
    return InteractionAnswer.value([
      for (final index in selected) offerings[index],
    ]);
  });

  @override
  Future<InteractionAnswer<List<InstallationTarget>>> selectTargets(
    List<InstallationTarget> compatible,
    Set<InstallationTarget> detected,
  ) async {
    final preselected = compatible.where(detected.contains).toList();
    if (preselected.length == 1) {
      return InteractionAnswer.value(preselected);
    }
    return _guard(() async {
      final selected = await SkillTargetSelectorComponent(
        options: [for (final target in compatible) target.name],
        defaults: [
          for (var index = 0; index < compatible.length; index++)
            if (detected.contains(compatible[index])) index,
        ],
      ).render();
      if (selected == null) return InteractionAnswer.cancelled();
      if (selected.isEmpty) return InteractionAnswer.empty();
      return InteractionAnswer.value([
        for (final index in selected) compatible[index],
      ]);
    });
  }

  @override
  Future<InteractionAnswer<NativeAgentProfile>> requestAgentProfile() =>
      _guard(() async {
        final profile = await const AgentProfileComponent().render();
        if (profile == null) return InteractionAnswer.cancelled();
        return InteractionAnswer.value(
          NativeAgentProfile.values.singleWhere(
            (candidate) => candidate.wireName == profile,
          ),
        );
      });

  @override
  void presentPlan(String completePlanPreview) {
    stdout.writeln(completePlanPreview);
  }

  @override
  Future<InteractionAnswer<bool>> approve(String completePlanPreview) =>
      _guard(() async {
        return InteractionAnswer.value(
          await const InstallationApprovalComponent().render(),
        );
      });

  @override
  Future<bool> offerPreferenceSave(
    List<String> preferences, {
    required String scope,
  }) => InstallationApprovalComponent(
    label: 'Save $scope installation preferences (${preferences.join(', ')})?',
  ).render();

  @override
  Future<List<String>> offerDerivedPrompts(
    List<String> eligibleSkills,
    List<String> harnesses,
  ) async {
    if (harnesses.length == 1) {
      final approved = await InstallationApprovalComponent(
        label:
            'Publish ${harnesses.single} Prompt templates for: ${eligibleSkills.join(', ')}?',
      ).render();
      return approved ? harnesses : const <String>[];
    }
    final selected = await ResourceSelectorComponent(
      label:
          'Publish Prompt templates for: ${eligibleSkills.join(', ')} (Ctrl+C to skip)',
      options: harnesses,
    ).render();
    return selected == null
        ? const <String>[]
        : [for (final index in selected) harnesses[index]];
  }

  Future<InteractionAnswer<T>> _guard<T>(
    Future<InteractionAnswer<T>> Function() body,
  ) => body();
}

/// A display caption only; selectors retain the full source-relative path.
String resourceChoiceLabel(CatalogOffering offering) {
  final label = offering.label == null ? '' : ' — ${offering.label}';
  final profile = offering is AgentOffering
      ? ' [${offering.profile.wireName}]'
      : '';
  final text = offering is SkillOffering && offering.id == offering.path
      ? '${offering.label ?? p.posix.basename(offering.path)} (${p.posix.dirname(offering.path)})'
      : '${offering.id}$label ($profile${offering.path})';
  return text.replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '?');
}
