> **Historical design record** — this document may not describe
> current behavior. See [README.md](../README.md) and
> [docs/guides/](guides/) for current guidance.

# Portable Plugin installation and lifecycle

Canonical policy: [Chart Portable Plugin installation from Packs](https://github.com/louiss0/agent_resource/issues/155), especially resolved decisions [#156](https://github.com/louiss0/agent_resource/issues/156) through [#166](https://github.com/louiss0/agent_resource/issues/166). This is an approved design specification, not evidence that the behavior is implemented or that any harness client has been release-qualified.

## Public model

A Portable Plugin is an intact Agent Plugins 1.0.0 package discovered in a Pack. It is managed as one package, not as independent Skill or MCP installations. Agent Resource must not convert it into a harness-native plugin, synthesize a replacement manifest, split out Skills, translate MCP configuration, or drop package members to make it fit a harness.

The first release considers exactly three consuming harness routes: `codex`, `claude`, and `antigravity`. Pi is not a first-release Portable Plugin target. Harness support is route-specific: evidence or behavior for one harness never implies support in another.

The distinct states are:

- **Plugin availability**: an intact package and applicable publication/registration state exist for a harness route.
- **Client installation handoff**: an explicit invocation of a harness's own installer when that harness has one.
- **Direct filesystem activation**: placement into a discovery root that can activate the Plugin without a separate enablement step.
- **Runtime use**: actual loading, authentication, component startup, and managed-policy effectiveness. Agent Resource never claims these from static evidence.

## Pack discovery and selection

Pack catalogs use repeatable `[[catalog.plugins]]` entries whose `path` names the Pack-relative directory containing root `plugin.json`. A declared catalog is authoritative; an invalid declared entry has no discovery fallback.

Without a declared catalog, discovery inspects only the selected Pack source root, or an operator-chosen contained subdirectory, for a root `plugin.json` or immediate child directories containing `plugin.json`. There is no recursive search or symlink traversal.

A recognized Plugin boundary excludes descendants from standalone Skill, Agent, Prompt, or MCP discovery. Plugin installation is explicit opt-in only; no implicit “all Plugins” selection exists.

## Compatibility contract

Every selected Plugin must first satisfy the portable package contract supported by Agent Resource. Invalid portable packages refuse before writes.

Codex is the only candidate full portable-contract route, and even it is not release-qualified until exact client/version/platform evidence exists.

Claude and Antigravity use a **Compatible portable subset** rather than a claim of Agent Plugins conformance:

- root `mcp.json` may be absent;
- root `mcp.json` may be present only when valid and its `mcpServers` object is empty;
- invalid MCP configuration or any non-empty server entry refuses that harness route;
- foreign portable extension namespaces do not affect eligibility because the selected harness cannot implement them;
- an extension implemented by the selected harness may be included only when exact client qualification proves that harness supports it;
- if that target extension support is not qualified, the Plugin refuses that harness route;
- the route must have at least one qualified consumable behavior; a package with no consumable Skill or qualified target extension refuses rather than producing an empty installation.

Compatibility is evaluated per Plugin × harness lane. A compatible result is not a conformance claim and does not promise runtime loading.

## Harness-specific publication

The earlier universal central-copy model is superseded. Each harness route owns the native publication state it creates. Package bytes remain intact and untranslated in every copy.

Owned publication units are fingerprinted. Unexpected drift in Agent Resource-owned state refuses mutation before writes. Agent Resource does not adopt, overwrite, silently repair, or rebaseline drift. Client-owned drift is disclosed when inspectable but does not block an explicit native install or uninstall handoff.

Exact per-harness filesystem layouts, ledger identities, ownership units, collision keys, backup units, and recovery selectors are specified by [portable-plugin-publication-layout.md](portable-plugin-publication-layout.md). Exact researched client command routes and release-input candidate versions are specified by [portable-plugin-client-command-routes.md](portable-plugin-client-command-routes.md). Those documents constrain implementation; they do not qualify real clients or claim runtime activation. The following behavioral constraints remain fixed:

### Codex

- Repository and personal scopes are supported.
- The native marketplace file is `<root>/.agents/plugins/marketplace.json` for the applicable repository or personal root.
- Agent Resource owns only the package copy and marketplace entry it creates; no adoption, overwrite, catalog rename, or legacy migration.
- Availability-only may publish the package and marketplace registration without invoking Codex.
- A bare marketplace file is not sufficient evidence that Codex CLI installation can see the marketplace. The activation handoff supplies marketplace configuration through per-invocation Codex configuration rather than persistently registering it for that purpose.
- The activation handoff is `codex plugin add` for qualified clients. Agent Resource never edits Codex cache, trust, or authentication state directly.
- Repository activation requires positive trusted-project evidence before writes, evaluated using Codex's native repository-root lookup semantics.
- Repository activation writes only the exact `[plugins."<plugin>@<marketplace>"] enabled = true` entry Agent Resource creates in the repository-root `.codex/config.toml`, using parent-configuration-grade mutation. An existing entry for the same ID refuses even when identical.
- Personal activation writes no project enablement and uses a controlled neutral working directory.

### Claude Code

- Claude is not currently established as a conforming Agent Plugins client. The route is limited to the Compatible portable subset and exact client qualification.
- Claude activation uses qualified `claude plugin install`; Agent Resource never edits Claude cache, installed-plugin records, or user marketplace registration directly.
- Agent Resource does not write `enabledPlugins` as a shortcut.
- Agent Resource may write only the exact project `extraKnownMarketplaces` entry it owns when repository sharing requires it. That write uses parent-configuration-grade mutation and is disclosed as shared repository configuration.
- Claude owns the result of its own installer, including cache mutation, enablement writes, reload behavior, credential prompts, and scope precedence.
- A missing or unqualified `claude` CLI refuses activation before writes but does not invalidate availability-only publication.

### Antigravity

- Antigravity is not currently established as a conforming Agent Plugins client. The route is limited to the Compatible portable subset and exact client qualification.
- Direct placement into Antigravity's documented workspace or personal plugin discovery root is the native installation mechanism for this route.
- Direct placement is activation, never availability. Availability-only copies must remain outside workspace `.agents/plugins/` and personal `~/.gemini/config/plugins/` discovery roots.
- Agent Resource owns the exact copy it places in the active discovery root.
- `agy plugin validate` may be used as a preflight when a qualified CLI is present, but `agy plugin install` is not required for the direct-placement route.
- Workspace placement requires explicit shared-activation review because the researched route has no documented workspace trust gate.

## Command surface

The first release extends the existing Pack lifecycle:

```text
agent-resource pack install <pack> --type plugin --target <harness> [--target <harness> ...]
agent-resource pack update <pack> --type plugin
agent-resource pack remove <pack> --type plugin
agent-resource pack rollback <pack> --type plugin
```

`--target` is explicit and repeatable; valid values are `codex`, `claude`, and `antigravity`. There is no target inference and no default “all harnesses.” A separate Plugin lifecycle command family is not added in this release.

A rerun of `pack install` for the same Plugin, harness, and scope is the reactivation path after availability-only installation. It detects the owned publication, reuses it when current, and performs only the missing activation handoff. It must not redundantly republish or take ownership of foreign state.

## Approval contract

Interactive users review the plan and may approve activation in the same invocation. Interactive shared-activation consequences must be shown explicitly and acknowledged.

Unattended or JSON activation requires all of the following:

- the exact current reviewed plan ID;
- `--yes`;
- `--client-install`;
- `--ack-clients-stopped`.

When the reviewed plan writes committed plugin content or committed activation/configuration state, unattended execution additionally requires `--ack-shared-activation`. This acknowledgement is distinct from `--ack-clients-stopped` because shared repository impact and local client mutation are different risks.

If activation is declined or `--client-install` is omitted, installation may succeed as availability-only where the harness route supports that state. Output must not call the Plugin installed and must give the exact rerun or manual activation path.

A missing or unqualified harness client does not block availability-only publication. It refuses an explicit activation handoff before writes. Agent Resource does not install harness clients or third-party plugin loaders for the user.

## Plugin × harness transaction matrix

Repeatable targets form a Plugin × harness matrix.

1. Preflight the whole matrix before writes.
2. Show incompatible lanes before writes.
3. Process harness lanes independently.
4. Within one lane, process one Plugin end-to-end before the next.
5. Stop that lane on its first failure.
6. A failure in one lane does not prevent other lanes from proceeding.
7. Do not claim batch atomicity, cross-harness atomicity, or silent rollback.

Interactive users may confirm a matrix in which incompatible lanes are skipped and compatible lanes proceed. Unattended mode refuses the whole invocation if any requested lane is incompatible unless `--allow-incompatible-targets` is present. That flag permits compatible lanes to proceed but does not hide skipped lanes or make the result fully successful.

The final result is nonzero if any requested lane failed or was incompatible, even when other lanes succeeded. Structured output must report each lane as completed, availability-only, activated, skipped-incompatible, failed, or untouched, with the exact incomplete step where applicable.

## Update, removal, and rollback

Updating an active Plugin plans package update plus harness reactivation as one reviewed operation. If reactivation is declined or unavailable, the update refuses before writes rather than leaving a silent new-available/old-active split.

Removal is layered:

1. Agent Resource removes only publication state it owns.
2. Native uninstall is a separate qualified handoff when available and approved.
3. Agent Resource never edits client-owned cache or installation records directly.
4. If no qualified uninstall handoff exists, removal reports the remaining client-owned state and exact manual action.

Rollback restores the prior owned package/publication state and then treats harness reactivation as a separate reviewed handoff. Rollback never claims client cache, user enablement, credentials, running sessions, authentication, or external service state were rolled back. If reactivation fails, owned-state rollback may still be reported successful with the exact active-state uncertainty disclosed.

## Mutation discipline

Parent configuration writes use the existing parent-configuration-grade discipline: inspect/plan/apply, stable current plan identity, source-preserving JSON or TOML edits, freshness checks, private staging, selected-unit backup or absence evidence, explicit approval, clients-stopped acknowledgement, and narrow recovery. Recovery never restores an old whole-file snapshot over newer unrelated settings.

Publication writes use the existing lifecycle discipline: bounded acquisition, same-filesystem staging where required, protected intent, independent backups, exact current-path guards, per-scope coordination, and validated persisted recovery evidence. No implementation may claim hostile-writer resistance, joint multi-file atomicity, universal metadata fidelity, or power-loss durability beyond the existing lifecycle contract.

## Release evidence

Documentation alone is not qualification. Release requires both:

- deterministic automated fixtures using fake harness executables and controlled filesystems; and
- controlled real-client fixtures for exact harness versions.

The first-release platform matrix is Windows and Linux only. macOS remains unsupported until real evidence exists. Exact harness versions are release inputs, not assumptions.

Required fixtures cover:

- mixed Packs and explicit Plugin selection;
- catalog and catalog-less discovery boundaries;
- repeatable multi-target matrices;
- repository and personal scopes;
- availability-only, activation, and reactivation;
- missing and unqualified harness clients;
- incompatible Plugins and `--allow-incompatible-targets`;
- shared activation acknowledgement;
- collisions and occupied paths;
- owned-state drift and client-owned drift disclosure;
- update plus reactivation refusal paths;
- layered removal;
- rollback plus reactivation uncertainty;
- lane failure and nonzero matrix reporting;
- native CLI invocation spelling, cwd, environment, and output parsing for each qualified client.

## Explicit non-goals

- Harness-native conversion or MCP translation.
- Installing Codex, Claude, Antigravity, Pi, or third-party plugin loaders.
- Writing harness trust or authentication state.
- Directly editing harness caches.
- Adoption of pre-existing harness plugin state.
- Runtime activation, component loading, authentication, cloud policy, or managed-policy effectiveness claims.
- Pi as a first-release Portable Plugin target.
- macOS support without real evidence.

## Remaining implementation prerequisites

These are blockers, not discretionary implementation choices:

1. Exact real-client version/platform qualification matrix for Windows and Linux — tracked in [#185](https://github.com/louiss0/agent_resource/issues/185).
2. Concrete recovery fixtures for every owned publication unit.

The layout and command-route questions are now specified in the linked documents. Claude repository sharing uses the relative `./.agent-resource/plugins/claude-marketplace` spelling from the repository root, while retaining the documented worktree-resolution risk for real-client qualification.
