import 'package:mamba/mamba.dart';

/// Shared manual-documentation constants and builders for Agent Resource.
///
/// Command constructors own their local examples and behavior-specific prose;
/// this module centralizes repeated exit-status language, section headings,
/// environment-variable entries, operator-actionable file entries, and
/// canonical cross-references.
abstract final class ManualDocs {
  // Canonical non-command page names (sections 5 and 7).
  static const configurationPage = 'agent_resource-configuration';
  static const statePage = 'agent_resource-state';
  static const pluginPage = 'agent_resource-plugin';
  static const lifecyclePage = 'agent_resource-lifecycle';
  static const transferPage = 'agent_resource-transfer';
  static const exitStatusesPage = 'agent_resource-exit-statuses';

  static const configurationRef = DocumentationReference.manualPage(
    configurationPage,
    ManualSection.fileFormats,
  );
  static const stateRef = DocumentationReference.manualPage(
    statePage,
    ManualSection.fileFormats,
  );
  static const pluginRef = DocumentationReference.manualPage(
    pluginPage,
    ManualSection.fileFormats,
  );
  static const lifecycleRef = DocumentationReference.manualPage(
    lifecyclePage,
    ManualSection.miscellaneous,
  );
  static const transferRef = DocumentationReference.manualPage(
    transferPage,
    ManualSection.miscellaneous,
  );
  static const exitStatusesRef = DocumentationReference.manualPage(
    exitStatusesPage,
    ManualSection.miscellaneous,
  );
  static const rootRef = DocumentationReference.manualPage(
    'agent_resource',
    ManualSection.userCommands,
  );

  /// Builds a cross-reference to another command page by canonical path tokens
  /// without the leading `agent_resource` token.
  static DocumentationReference commandRef(List<String> path) =>
      DocumentationReference.manualPage(
        ['agent_resource', ...path].join('-'),
        ManualSection.userCommands,
      );

  // Standardized section titles enforced by the applicability matrix.
  static const outputContractTitle = 'OUTPUT CONTRACT';
  static const reviewAndSafetyTitle = 'REVIEW AND SAFETY';
  static const interactionTitle = 'INTERACTION';
  static const stateAndRecoveryTitle = 'STATE AND RECOVERY';
  static const acquisitionTitle = 'ACQUISITION';

  static DocumentationSection outputContract(String body) =>
      DocumentationSection(outputContractTitle, body);

  static DocumentationSection reviewAndSafety(String body) =>
      DocumentationSection(reviewAndSafetyTitle, body);

  static DocumentationSection interaction(String body) =>
      DocumentationSection(interactionTitle, body);

  static DocumentationSection stateAndRecovery(String body) =>
      DocumentationSection(stateAndRecoveryTitle, body);

  static DocumentationSection acquisition(String body) =>
      DocumentationSection(acquisitionTitle, body);

  // Canonical exit-status entries (ADR 0005).
  static DocumentationExitStatus status1Usage([String? detail]) =>
      DocumentationExitStatus(
        1,
        detail ??
            'Invocation or usage failure, including malformed operation '
                'requests, missing required inputs, conflicting options, or '
                'parser validation errors.',
      );

  static DocumentationExitStatus status2Invalid([String? detail]) =>
      DocumentationExitStatus(
        2,
        detail ??
            'The selected resource, configuration, package, or native '
                'document is invalid.',
      );

  static DocumentationExitStatus status3Incomplete([
    String? detail,
  ]) => DocumentationExitStatus(
    3,
    detail ??
        'Processing is incomplete because a documented bound, budget, '
            'inventory, acquisition, or readability requirement was exhausted '
            'or unavailable.',
  );

  static DocumentationExitStatus status4Refused([String? detail]) =>
      DocumentationExitStatus(
        4,
        detail ??
            'The operation was refused or blocked before mutation, including '
                'safety refusal, stale review or plan identity, collision, '
                'unsupported transition, or failed domain preflight.',
      );

  static DocumentationExitStatus status5Restored([String? detail]) =>
      DocumentationExitStatus(
        5,
        detail ?? 'Mutation failed and the reviewed prior state was restored.',
      );

  static DocumentationExitStatus status6Recovery([String? detail]) =>
      DocumentationExitStatus(
        6,
        detail ??
            'Mutation or persisted evidence is invalid, interrupted, or '
                'requires recovery.',
      );

  static DocumentationExitStatus status7Cancelled([String? detail]) =>
      DocumentationExitStatus(
        7,
        detail ?? 'The user cancelled or declined the operation.',
      );

  // Shared user-visible environment variable contract entries.
  static const envHome = DocumentationEnvironmentVariable(
    'HOME',
    'Overrides the POSIX user home directory used for root discovery when '
        '`--home` is not supplied.',
  );
  static const envUserProfile = DocumentationEnvironmentVariable(
    'USERPROFILE',
    'Overrides the Windows user profile directory used for root discovery '
        'when `--home` is not supplied.',
  );
  static const envClaudeConfigDir = DocumentationEnvironmentVariable(
    'CLAUDE_CONFIG_DIR',
    'Overrides the Claude user configuration directory.',
  );
  static const envCodexHome = DocumentationEnvironmentVariable(
    'CODEX_HOME',
    'Overrides the Codex user home directory.',
  );
  static const envPiCodingAgentDir = DocumentationEnvironmentVariable(
    'PI_CODING_AGENT_DIR',
    'Overrides the Pi user coding-agent directory.',
  );
  static const envGeminiConfigDir = DocumentationEnvironmentVariable(
    'GEMINI_CONFIG_DIR',
    'Overrides the Antigravity/Gemini configuration directory.',
  );
  static const envGeminiHome = DocumentationEnvironmentVariable(
    'GEMINI_HOME',
    'Overrides the Antigravity/Gemini user home directory.',
  );
  static const envXdgStateHome = DocumentationEnvironmentVariable(
    'XDG_STATE_HOME',
    'Base directory for user-scoped state on Linux and other non-macOS Unix '
        'platforms when `--state-dir` is not supplied.',
  );
  static const envLocalAppData = DocumentationEnvironmentVariable(
    'LOCALAPPDATA',
    'Base directory for user-scoped state on Windows when `--state-dir` is '
        'not supplied.',
  );
  static const envXdgConfigHome = DocumentationEnvironmentVariable(
    'XDG_CONFIG_HOME',
    'Base directory for user configuration on Linux and other non-macOS Unix '
        'platforms.',
  );
  static const envAppData = DocumentationEnvironmentVariable(
    'APPDATA',
    'Base directory for user configuration on Windows.',
  );
  static const envVisual = DocumentationEnvironmentVariable(
    'VISUAL',
    'Preferred interactive editor command when `--editor` is omitted.',
  );
  static const envEditor = DocumentationEnvironmentVariable(
    'EDITOR',
    'Fallback interactive editor command when `--editor` and `VISUAL` are '
        'not set.',
  );
  static const envNoColor = DocumentationEnvironmentVariable(
    'NO_COLOR',
    'Disables ANSI color output when set to a non-empty value.',
  );
  static const envUsername = DocumentationEnvironmentVariable(
    'USERNAME',
    'Account name used when enforcing Windows private-storage ACL ownership.',
  );

  static const harnessRootEnvs = <DocumentationEnvironmentVariable>[
    envClaudeConfigDir,
    envCodexHome,
    envPiCodingAgentDir,
    envGeminiConfigDir,
    envGeminiHome,
  ];

  static const stateDiscoveryEnvs = <DocumentationEnvironmentVariable>[
    envHome,
    envUserProfile,
    envXdgStateHome,
    envLocalAppData,
  ];

  static const configDiscoveryEnvs = <DocumentationEnvironmentVariable>[
    envHome,
    envUserProfile,
    envXdgConfigHome,
    envAppData,
  ];

  static const editorEnvs = <DocumentationEnvironmentVariable>[
    envVisual,
    envEditor,
  ];
}
