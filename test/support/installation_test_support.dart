import 'package:agent_resource/src/installation/installation_interaction.dart';
import 'package:agent_resource/src/installation/installation_plan.dart';
import 'package:agent_resource/src/installation/resource_catalog.dart';
import 'package:agent_resource/src/services/lifecycle_state_service.dart';

Future<T> noInstallationProgress<T>(String label, Future<T> Function() work) =>
    work();

final class ScriptedInstallationInteraction implements InstallationInteraction {
  ScriptedInstallationInteraction({this.interactive = true});

  final bool interactive;
  final sources = <String?>[];
  final resourceSelections = <List<String>>[];
  final resourceGroups = <String?>[];
  final targetSelections = <List<InstallationTarget>>[];
  final targetCompatibles = <List<InstallationTarget>>[];
  final targetDetecteds = <Set<InstallationTarget>>[];
  final scopeAnswers = <LifecycleScope?>[];
  final scopePrompts = <int>[];
  final profiles = <NativeAgentProfile?>[];
  final approvals = <bool>[];
  final userScopeFallbacks = <bool>[];
  final preferenceSaves = <bool>[];
  final preferenceOffers = <List<String>>[];
  bool preferencePromptFails = false;
  final derivedPromptOffers = <List<String>>[];
  final derivedPromptAnswers = <List<String>>[];

  @override
  Future<bool> offerUserScope() async => userScopeFallbacks.removeAt(0);

  @override
  Future<InteractionAnswer<LifecycleScope>> selectScope() async {
    scopePrompts.add(scopePrompts.length + 1);
    if (scopeAnswers.isEmpty) {
      return InteractionAnswer.value(LifecycleScope.project);
    }
    final answer = scopeAnswers.removeAt(0);
    return answer == null
        ? InteractionAnswer.cancelled()
        : InteractionAnswer.value(answer);
  }
  final presentedPlans = <String>[];

  @override
  bool get isInteractive => interactive;

  @override
  Future<InteractionAnswer<String>> requestSource() async {
    final answer = sources.removeAt(0);
    return answer == null
        ? InteractionAnswer.cancelled()
        : InteractionAnswer.value(answer);
  }

  @override
  Future<InteractionAnswer<List<CatalogOffering>>> selectResources(
    List<CatalogOffering> offerings, {
    String? group,
  }) async {
    resourceGroups.add(group);
    final ids = resourceSelections.removeAt(0);
    if (ids.isEmpty) return InteractionAnswer.empty();
    return InteractionAnswer.value([
      for (final id in ids)
        offerings.singleWhere((offering) => offering.id == id),
    ]);
  }

  @override
  Future<InteractionAnswer<List<InstallationTarget>>> selectTargets(
    List<InstallationTarget> compatible,
    Set<InstallationTarget> detected,
  ) async {
    targetCompatibles.add(List.of(compatible));
    targetDetecteds.add(Set.of(detected));
    final targets = targetSelections.removeAt(0);
    if (targets.isEmpty) return InteractionAnswer.empty();
    return InteractionAnswer.value(targets);
  }

  @override
  Future<InteractionAnswer<NativeAgentProfile>> requestAgentProfile() async {
    final profile = profiles.removeAt(0);
    return profile == null
        ? InteractionAnswer.cancelled()
        : InteractionAnswer.value(profile);
  }

  @override
  void presentPlan(String completePlanPreview) {
    presentedPlans.add(completePlanPreview);
  }

  @override
  Future<bool> offerPreferenceSave(
    List<String> preferences, {
    required String scope,
  }) async {
    preferenceOffers.add(preferences);
    if (preferencePromptFails) throw Exception('prompt unavailable');
    return preferenceSaves.isNotEmpty && preferenceSaves.removeAt(0);
  }

  @override
  Future<InteractionAnswer<bool>> approve(String completePlanPreview) async =>
      InteractionAnswer.value(approvals.removeAt(0));

  @override
  Future<List<String>> offerDerivedPrompts(
    List<String> eligibleSkills,
    List<String> harnesses,
  ) async {
    derivedPromptOffers.add([...eligibleSkills, ...harnesses]);
    return derivedPromptAnswers.removeAt(0);
  }
}
