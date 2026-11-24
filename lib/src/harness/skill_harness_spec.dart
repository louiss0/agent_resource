import '../authoring/native_field_matrix.dart';
import '../services/lifecycle_state_service.dart';
import 'harness_facet.dart';
import 'harness_id.dart';

/// The native user root that holds one harness's Skills.
enum SkillUserRoot { claude, codex, pi, gemini, geminiConfig }

/// Direct Skill installation routing for a consuming harness.
enum SkillInstallationRoot { harness, shared }

/// The Skill capability declared by one harness.
///
/// The facet carries its roots, discovery roots and native field matrix. The
/// Skill services call these members instead of translating harness enums in
/// another switch.
abstract interface class SkillHarnessSpec implements HarnessFacetSpec {
  /// Null means direct Skill installation is not supported.
  SkillInstallationRoot? get installationRoot;
  String? get projectInstallationDestination;
  String? get userInstallationDestination;
  SkillUserRoot get userRoot;
  List<SkillUserRoot> get userDiscoveryRoots;
  bool get unifiesSharedProjectRoot;
  List<NativeFieldSpec> get additionalFields;

  /// CLI executable names probed on `PATH` when no Skill directory exists.
  List<String> get detectionExecutables;

  /// Directory name below each project boundary that holds this harness's
  /// Skills (for example `.claude` or the shared `.agents`).
  String get projectSkillsDirectory;

  /// The harness's user-scope Skills root, independent of the active scope.
  String userSkillsRoot(LifecycleContext context);

  /// Scopes in which canonical installs expose Skills through native links.
  Set<LifecycleScope> get canonicalExposureScopes;

  String root(LifecycleContext context, {required bool userScope});

  List<String> discoveryRoots(LifecycleContext context);

  NativeFieldMatrix nativeSkillFields(AuthoringProfile profile);
}

/// The registered Skill facets, one per harness identity.
final class SkillHarnessFacet implements SkillHarnessSpec {
  const SkillHarnessFacet({
    required this.harness,
    required this.userRoot,
    this.installationRoot,
    this.projectInstallationDestination,
    this.userInstallationDestination,
    this.userDiscoveryRoots = const <SkillUserRoot>[],
    this.unifiesSharedProjectRoot = false,
    this.additionalFields = const <NativeFieldSpec>[],
    this.detectionExecutables = const <String>[],
    required this.projectSkillsDirectory,
    this.canonicalExposureScopes = const <LifecycleScope>{},
  });

  @override
  final HarnessId harness;

  @override
  HarnessFacet get facet => HarnessFacet.skill;

  @override
  final SkillUserRoot userRoot;

  @override
  final SkillInstallationRoot? installationRoot;

  @override
  final String? projectInstallationDestination;

  @override
  final String? userInstallationDestination;

  @override
  final List<SkillUserRoot> userDiscoveryRoots;

  @override
  final bool unifiesSharedProjectRoot;

  @override
  final List<NativeFieldSpec> additionalFields;

  @override
  final List<String> detectionExecutables;

  @override
  final String projectSkillsDirectory;

  @override
  final Set<LifecycleScope> canonicalExposureScopes;

  static const _license = NativeFieldSpec(
    name: 'license',
    valueKind: NativeFieldValueKind.text,
    description: 'Declared license of the skill.',
  );
  static const _compatibility = NativeFieldSpec(
    name: 'compatibility',
    valueKind: NativeFieldValueKind.text,
    description: 'Declared harness compatibility of the skill.',
  );
  static const _metadata = NativeFieldSpec(
    name: 'metadata',
    valueKind: NativeFieldValueKind.map,
    description: 'Additional string metadata entries.',
  );
  static const _allowedTools = NativeFieldSpec(
    name: 'allowed-tools',
    valueKind: NativeFieldValueKind.list,
    clearable: true,
    inheritable: true,
    listForm: NativeListForm.scalar,
    description: 'Complete tool list; a supplied list replaces the field.',
  );
  static const _disallowedTools = NativeFieldSpec(
    name: 'disallowed-tools',
    valueKind: NativeFieldValueKind.list,
    clearable: true,
    inheritable: true,
    listForm: NativeListForm.scalar,
    description: 'Complete denied tool list.',
  );

  /// The user-scope Skills root for [root]; always user-pinned so discovery
  /// and visibility queries work in either active scope.
  String _rootFor(SkillUserRoot root, LifecycleContext context) {
    final path = context.fs.path;
    return switch (root) {
      SkillUserRoot.claude => path.join(context.claudeConfigRoot(), 'skills'),
      SkillUserRoot.codex => path.join(context.codexRoot(), 'skills'),
      SkillUserRoot.pi => path.join(context.piAgentRoot(), 'skills'),
      SkillUserRoot.gemini => path.join(context.geminiRoot(), 'skills'),
      SkillUserRoot.geminiConfig => path.join(
        context.geminiConfigRoot(),
        'skills',
      ),
    };
  }

  @override
  String userSkillsRoot(LifecycleContext context) =>
      _rootFor(userRoot, context);

  @override
  String root(LifecycleContext context, {required bool userScope}) {
    if (userScope) return userSkillsRoot(context);
    if (unifiesSharedProjectRoot) {
      return context.sharedSkillsRoot();
    }
    return context.fs.path.join(
      context.projectRoot,
      projectSkillsDirectory,
      'skills',
    );
  }

  @override
  List<String> discoveryRoots(LifecycleContext context) =>
      switch (userDiscoveryRoots.isEmpty) {
        true => <String>[root(context, userScope: true)],
        false => List<String>.unmodifiable(<String>[
          for (final root in userDiscoveryRoots) _rootFor(root, context),
        ]),
      };

  @override
  NativeFieldMatrix nativeSkillFields(AuthoringProfile profile) =>
      NativeFieldMatrix(
        kind: AuthoringKind.skill,
        profile: profile,
        fields: <NativeFieldSpec>[
          const NativeFieldSpec(
            name: 'name',
            valueKind: NativeFieldValueKind.text,
            required: true,
            description: 'Native skill name; it must match the directory name.',
          ),
          const NativeFieldSpec(
            name: 'description',
            valueKind: NativeFieldValueKind.text,
            required: true,
            description: 'When the harness should offer this skill.',
          ),
          ...additionalFields,
        ],
      );
}

const _commonSkillFields = <NativeFieldSpec>[
  SkillHarnessFacet._license,
  SkillHarnessFacet._compatibility,
  SkillHarnessFacet._metadata,
  SkillHarnessFacet._allowedTools,
];

/// The registered Skill facets, one per harness identity.
const skillHarnessFacets = <HarnessId, SkillHarnessSpec>{
  HarnessId.claude: SkillHarnessFacet(
    harness: HarnessId.claude,
    userRoot: SkillUserRoot.claude,
    installationRoot: SkillInstallationRoot.harness,
    projectInstallationDestination: 'claude',
    userInstallationDestination: 'claude',
    detectionExecutables: <String>['claude'],
    projectSkillsDirectory: '.claude',
    canonicalExposureScopes: <LifecycleScope>{
      LifecycleScope.project,
      LifecycleScope.user,
    },
    additionalFields: <NativeFieldSpec>[
      ..._commonSkillFields,
      SkillHarnessFacet._disallowedTools,
    ],
  ),
  HarnessId.codex: SkillHarnessFacet(
    harness: HarnessId.codex,
    userRoot: SkillUserRoot.codex,
    installationRoot: SkillInstallationRoot.shared,
    projectInstallationDestination: 'shared',
    userInstallationDestination: 'shared',
    detectionExecutables: <String>['codex'],
    projectSkillsDirectory: '.codex',
    additionalFields: _commonSkillFields,
  ),
  HarnessId.pi: SkillHarnessFacet(
    harness: HarnessId.pi,
    userRoot: SkillUserRoot.pi,
    installationRoot: SkillInstallationRoot.harness,
    projectInstallationDestination: 'pi',
    userInstallationDestination: 'pi',
    detectionExecutables: <String>['pi'],
    projectSkillsDirectory: '.pi',
    canonicalExposureScopes: <LifecycleScope>{
      LifecycleScope.project,
      LifecycleScope.user,
    },
    additionalFields: _commonSkillFields,
  ),
  HarnessId.antigravity: SkillHarnessFacet(
    harness: HarnessId.antigravity,
    userRoot: SkillUserRoot.geminiConfig,
    installationRoot: SkillInstallationRoot.harness,
    projectInstallationDestination: 'shared',
    userInstallationDestination: 'antigravity',
    detectionExecutables: <String>['antigravity'],
    projectSkillsDirectory: '.agents',
    canonicalExposureScopes: <LifecycleScope>{LifecycleScope.user},
    userDiscoveryRoots: <SkillUserRoot>[
      SkillUserRoot.geminiConfig,
      SkillUserRoot.gemini,
    ],
    unifiesSharedProjectRoot: true,
  ),
};
