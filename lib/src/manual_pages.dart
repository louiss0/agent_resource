import 'package:mamba/mamba.dart';

import 'manual_docs.dart';

/// Authored non-command manual pages defining Agent Resource's cross-cutting
/// contracts (ADR 0006).
final authoredManualPages = <AuthoredManualPage>[
  AuthoredManualPage(
    name: ManualDocs.configurationPage,
    section: ManualSection.fileFormats,
    shortDescription: 'Configuration files, TOML schema, and preference rules',
    longDescription: '''
Agent Resource reads durable preferences from user and project TOML
configuration files and combines them with pack configuration, path detection,
and built-in defaults.

Explicit command-line arguments override project configuration, which
overrides user configuration, which overrides pack configuration, path
detection, and built-in defaults. Use `agent_resource config effective` to
inspect the resolved value and origin for every key.

Approvals, destructive consent, credentials, and credential-like values are
never durable preferences and are never saved to configuration files.
Unattended invocations must supply explicit approvals and choices.''',
    files: [
      DocumentationFile(
        r'$XDG_CONFIG_HOME/agent_resource/agent-resources.toml',
        'User-scoped configuration file on Linux and other non-macOS Unix '
            r'systems (defaults to `$HOME/.config/agent_resource/agent-resources.toml`).',
      ),
      DocumentationFile(
        r'$HOME/Library/Application Support/AgentResource/agent-resources.toml',
        'User-scoped configuration file on macOS.',
      ),
      DocumentationFile(
        r'%APPDATA%\agent_resource\agent-resources.toml',
        'User-scoped configuration file on Windows.',
      ),
      DocumentationFile(
        'agent-resources.toml',
        'Project-scoped configuration file discovered at the project root.',
      ),
    ],
    environmentVariables: ManualDocs.configDiscoveryEnvs,
    seeAlso: [
      ManualDocs.rootRef,
      ManualDocs.commandRef(['config']),
      ManualDocs.commandRef(['config', 'effective']),
      ManualDocs.commandRef(['config', 'prefer']),
      ManualDocs.commandRef(['config', 'validate']),
      ManualDocs.stateRef,
    ],
    additionalSections: [
      DocumentationSection(
        'TOML SCHEMA',
        '''
Supported durable keys are strictly validated against the application schema;
unknown keys and invalid values fail validation with exit status 2. Durable
preferences cover non-sensitive defaults such as output format, default
target/method selections, and snapshot retention policy within bounded ranges.

Use `agent_resource config validate --resolve` to check syntax, key validity,
and effective path resolution without modifying configuration files.''',
      ),
      DocumentationSection(
        'NON-DURABLE BOUNDARY',
        '''
The configuration store rejects approvals, `--yes` consent, `--ack-mcp-risk`,
`--clients-stopped`, API keys, tokens, passwords, and credential-like keys.
Secrets must never be stored in configuration files or echoed in diagnostics.''',
      ),
    ],
  ),
  AuthoredManualPage(
    name: ManualDocs.statePage,
    section: ManualSection.fileFormats,
    shortDescription: 'State-root layout, ledgers, backups, and journals',
    longDescription: '''
Agent Resource persists lifecycle custody under a private state root separate
from native harness directories. State discovery selects `--state-dir` when
supplied, otherwise the platform state base combined with the application
directory name and scope (user or project).

The state root holds installation ledgers, transaction journals, staged
artifacts, quarantine directories, backups, and sanitized recovery evidence.
These internal layouts are implementation custody; operators should inspect
and act on them through the `list`, `inspect`, `backup`, and `recover`
commands rather than editing state files directly.''',
    environmentVariables: [
      ...ManualDocs.stateDiscoveryEnvs,
      ManualDocs.envUsername,
    ],
    seeAlso: [
      ManualDocs.rootRef,
      ManualDocs.lifecycleRef,
      ManualDocs.configurationRef,
      ManualDocs.exitStatusesRef,
    ],
    additionalSections: [
      DocumentationSection(
        'LAYOUT AND PERMISSIONS',
        '''
User-scoped state lives below `XDG_STATE_HOME` (or `\$HOME/.local/state`) on
Linux and other non-macOS Unix systems, below
`~/Library/Application Support/AgentResource` on macOS, and below
`LOCALAPPDATA` on Windows. Project-scoped state is isolated per project root
so older project evidence cannot be confused with another project.

On POSIX systems, private state directories and files restrict access to the
owning user. On Windows, ACL ownership checks use the current account name
from `USERNAME`.''',
      ),
      DocumentationSection(
        'INSPECTION BOUNDARY',
        '''
Evidence documents are sanitized before persistence and exclude raw native
instruction bodies, credential values, and unchecked command streams. Invalid,
interrupted, or unreadable persisted evidence fails with exit status 6 and
requires explicit recovery.''',
      ),
    ],
  ),
  AuthoredManualPage(
    name: ManualDocs.pluginPage,
    section: ManualSection.fileFormats,
    shortDescription: 'Portable Plugin package layout and validation rules',
    longDescription: '''
A Portable Plugin package groups Skills, Agents, and MCP registrations with a
validated manifest and resource envelopes targeting `generic`, `claude`, or
`antigravity` layouts.

Validate packages before distribution or import with
`agent_resource plugin validate`. Author new packages interactively, with
placeholders, or from structured JSON schemas using
`agent_resource plugin scaffold`.''',
    seeAlso: [
      ManualDocs.rootRef,
      ManualDocs.commandRef(['plugin']),
      ManualDocs.commandRef(['plugin', 'scaffold']),
      ManualDocs.commandRef(['plugin', 'validate']),
      ManualDocs.exitStatusesRef,
    ],
    additionalSections: [
      DocumentationSection(
        'MANIFEST AND ENVELOPES',
        '''
Package names must match the selected target grammar. Duplicate or
case-colliding resource names are rejected. Generic targets refuse Agent
commitments because generic packages do not define native Agent semantics.

MCP envelopes enforce transport-specific fields: stdio registrations cannot
mix HTTP fields and vice versa. Credential-like keys and values are rejected
without echoing their contents.''',
      ),
      DocumentationSection(
        'SCAFFOLDING AND IMPORT',
        '''
By default `plugin scaffold` writes to `<parent>/<name>/`. Passing `--cwd`
merges into the current working directory and cannot be combined with
`--parent`. Unattended `--schema` mode requires `--no-interactive`, an
explicit `--target`, and at least one resource flag.

Imported resources preserve path-safety checks, reject duplicate supporting
file basenames, and enforce package budgets before writing any output.''',
      ),
    ],
  ),
  AuthoredManualPage(
    name: ManualDocs.lifecyclePage,
    section: ManualSection.miscellaneous,
    shortDescription: 'Mutation lifecycle, review boundaries, and recovery',
    longDescription: '''
Mutating operations follow a reviewed transactional lifecycle so native
harness files are not silently corrupted or overwritten:

1. Plan and review: inspect proposed changes without writing (`--dry-run` or
   default plan mode).
2. Protected intent: require explicit approval (`--yes` or interactive
   confirmation) and, where applicable, matching `--plan-id` and risk
   acknowledgements.
3. Staging and backup: prepare replacement content in staging and snapshot
   prior managed state before committing.
4. Commit or rollback: swap staged artifacts into place. If commit fails and
   reviewed prior state is restored, the command exits with status 5. If
   evidence or state is interrupted, partial, or uncertain, the command exits
   with status 6 and requires explicit recovery.

User cancellation or decline at any prompt exits with status 7 without
applying mutations.''',
    seeAlso: [
      ManualDocs.rootRef,
      ManualDocs.stateRef,
      ManualDocs.exitStatusesRef,
      ManualDocs.transferRef,
    ],
    additionalSections: [
      DocumentationSection(
        'RECOVERY STATES',
        '''
Exit status 5 means a failed mutation was rolled back cleanly to the reviewed
prior state. Exit status 6 means persisted evidence or filesystem state is
invalid, interrupted, or recovery-requiring — do not retry blindly. Inspect
the recorded transaction with the family's `inspect` or `recover` command and
drive it to a terminal state with explicit approval.''',
      ),
    ],
  ),
  AuthoredManualPage(
    name: ManualDocs.transferPage,
    section: ManualSection.miscellaneous,
    shortDescription: 'Transfer semantics, conversions, and batch recovery',
    longDescription: '''
The `transfer` family moves or converts resources between supported harnesses
and scopes with explicit review, ownership verification, and transactional
recovery evidence.

Instruction resources (Skill, Prompt, and Agent) form a closed family: they
may be transferred directly or converted within supported routes using `--as`.
MCP registrations transfer only to MCP registrations and never accept `--as`.
Local scope applies only to MCP registrations.''',
    seeAlso: [
      ManualDocs.rootRef,
      ManualDocs.commandRef(['transfer']),
      ManualDocs.commandRef(['transfer', 'recovery']),
      ManualDocs.lifecycleRef,
      ManualDocs.stateRef,
      ManualDocs.exitStatusesRef,
    ],
    additionalSections: [
      DocumentationSection(
        'BATCHING AND DECISIONS',
        '''
Direct transfers validate all requested `--name` entries, source/target
harnesses, scopes, and conversion rules before reading or writing. A missing
or ambiguous name blocks the entire batch before mutation.

Interactive board mode collects missing Agent conversion decisions and MCP
omission decisions before execution. Unattended mode requires all decisions
and approvals to be supplied explicitly.''',
      ),
      DocumentationSection(
        'RECOVERY',
        '''
Interrupted transfers record transaction evidence under the state root. Use
`agent_resource transfer recovery list` and `inspect` to review pending
transactions, then drive them to completion or rollback with
`transfer recovery complete --apply` or `transfer recovery rollback --apply`.''',
      ),
    ],
  ),
  AuthoredManualPage(
    name: ManualDocs.exitStatusesPage,
    section: ManualSection.miscellaneous,
    shortDescription: 'Canonical process exit-status taxonomy (0-7)',
    longDescription: '''
Agent Resource uses one canonical process exit-status taxonomy across all
commands (ADR 0005). Automation should branch on these numeric statuses rather
than parsing prose diagnostics.''',
    seeAlso: [
      ManualDocs.rootRef,
      ManualDocs.lifecycleRef,
      ManualDocs.stateRef,
    ],
    additionalSections: [
      DocumentationSection(
        'STATUS CODES',
        '''
- **0**: Successful completion.
- **1**: Invocation or usage failure, including malformed operation requests,
  missing required inputs, conflicting options, and parser validation errors.
- **2**: The selected resource, configuration, package, or native document is
  invalid.
- **3**: Processing is incomplete because a documented bound, budget,
  inventory, acquisition, or readability requirement was exhausted or
  unavailable.
- **4**: The operation was refused or blocked before mutation, including
  safety refusal, stale review or plan identity, collision, unsupported
  transition, or failed domain preflight.
- **5**: Mutation failed and the reviewed prior state was restored.
- **6**: Mutation or persisted evidence is invalid, interrupted, or requires
  recovery.
- **7**: The user cancelled or declined the operation.''',
      ),
      DocumentationSection(
        'INTERPRETATION',
        '''
Statuses 1 through 4 indicate no mutation was committed. Status 5 indicates a
mutation failed and rollback succeeded. Status 6 requires inspection and
explicit recovery rather than blind retry. Status 7 reflects deliberate user
cancellation or decline in an interactive session.''',
      ),
    ],
  ),
];
