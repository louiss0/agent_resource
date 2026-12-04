> **Historical design record** — this document may not describe
> current behavior. See [README.md](../README.md) and
> [docs/guides/](guides/) for current guidance.

# Portable Plugin client command routes

Resolves [#168](https://github.com/louiss0/agent_resource/issues/168) by
recording the exact researched command spellings, working directories, scopes,
output contracts, side effects, and proposed qualification identities for the
first Portable Plugin installation release. This is not release qualification:
no real-client Windows/Linux fixture matrix has been run, and this document
claims no runtime activation.

Retrieval date: 2026-12-03. Sources were the official OpenAI Codex plugin
documentation, Anthropic Claude Code plugin documentation, Google Antigravity
plugin documentation, the locally installed Codex CLI help output, and npm
release metadata. No mutating client command was run while researching these
facts.

Primary references:

- OpenAI plugin packaging/marketplace documentation:
  <https://developers.openai.com/plugins/build/plugins>
- OpenAI/Codex configuration reference:
  <https://learn.chatgpt.com/docs/config-file/config-reference>
- OpenAI/Codex pinned command implementation evidence:
  <https://github.com/openai/codex/blob/31519549/codex-rs/cli/src/plugin_cmd.rs>
- Claude Code plugin CLI reference:
  <https://code.claude.com/docs/en/plugins/cli-reference>
- Claude Code plugin installation documentation:
  <https://code.claude.com/docs/en/plugins/install>
- Claude Code plugin loading reference:
  <https://code.claude.com/docs/en/plugins/loading>
- Google Antigravity plugin documentation:
  <https://antigravity.google/docs/plugins/>
- Google Antigravity CLI reference:
  <https://antigravity.google/docs/cli/reference/>

## Shared rules

A machine-usable route must have an exact executable, arguments, working
directory, scope meaning, parseable success/failure evidence, and explicitly
declared side effects. Human-readable success text is not parsed.

Exact executable-version identity is part of release qualification. A semantic
version floor such as `>= x.y` is not evidence for later versions. Until the
release-qualification matrix runs, implementation treats these versions as
**release-input candidates**, not qualified clients. An absent, unparsable, or
non-candidate executable version refuses client handoff and emits manual-action
evidence.

The command table may launch the client executable directly; it must not use a
shell, shell expansion, or concatenated command string.

## Codex CLI

Release-input candidate: **`0.173.0`**, the npm `@openai/codex` stable release observed
on 2026-12-03. Route syntax was additionally observed locally with Codex
`0.171.0`. Neither observation is multi-platform release qualification.

### Project-scope client installation handoff

```text
codex plugin add
  -c marketplaces.<marketplace>.source_type="local"
  -c marketplaces.<marketplace>.source="<absolute marketplace root>"
  --marketplace <marketplace> --json <plugin>
```

For Codex, `<marketplace root>` is the canonical project root because
`.agents/plugins/marketplace.json` local paths resolve from that root. The
working directory is the canonical project root.

The two `-c` entries are passed as separate process arguments. Because their
values are parsed as TOML, the string values retain their embedded quotes.
Using the marketplace name as a separate `--marketplace` argument avoids
embedding user-controlled text in the plugin selector.

The project must already have trusted-project evidence in the user-level Codex
configuration:

```toml
[projects."<canonical project path>"]
trust_level = "trusted"
```

Agent Resource does not edit trust state in the first release. Missing or
mismatched trust evidence refuses the handoff and reports manual action.

On successful installation evidence, project enablement is written separately
in `<project>/.codex/config.toml`:

```toml
[plugins."<plugin>@<marketplace>"]
enabled = true
```

The enablement write is owned by Agent Resource only as that exact selected
entry. It is not implied by the client command and is not runtime activation.

### Removal route

```text
codex plugin remove
  -c marketplaces.<marketplace>.source_type="local"
  -c marketplaces.<marketplace>.source="<absolute marketplace root>"
  --marketplace <marketplace> --json <plugin>
```

Use the same working directory and trust prerequisites as installation. The
removal handoff is separately reviewed and is distinct from removing Agent
Resource-owned catalog entries or package copies.

### Inspection route

```text
codex plugin list
  -c marketplaces.<marketplace>.source_type="local"
  -c marketplaces.<marketplace>.source="<absolute marketplace root>"
  --marketplace <marketplace> --json
```

The same per-invocation marketplace source is passed so inspection evidence is
interpreted against the intended local marketplace. Output may be used only to
disclose client-owned installation state; it does not become ownership
evidence.


### Codex environment and validation boundary

The process environment is inherited unchanged. Agent Resource does not add or
rewrite `HOME`, `USERPROFILE`, `CODEX_HOME`, trust variables, or client-specific
overrides. Because `CODEX_HOME` can change where trust and client state are
read, its presence is recorded as invocation evidence; its value is not treated
as proof of trust. There is no `codex plugin validate` subcommand in the
observed `0.171.0` command surface, so no Codex validation route is proposed.
Portable package validation remains Agent Resource's own preflight.


### Output contract and side effects

The `--json` output is one pretty-printed JSON object on stdout for `add` and
`remove`. The pinned-source `add` object carries `pluginId`, `name`,
`marketplaceName`, `version`, `installedPath`, and `authPolicy`. A successful
handoff requires exit code zero, exact `pluginId` equal to
`<plugin>@<marketplace>`, exact `name` and `marketplaceName`, and a nonempty
`version` and `installedPath`. The pinned-source `remove` object carries only
`pluginId`, `name`, and `marketplaceName`; those values must match exactly.

`codex plugin list --json` prints one object with `installed` and `available`
arrays. Entries carry `pluginId`, `name`, `marketplaceName`, optional
`version`, `installed`, `enabled`, `source`, optional `marketplaceSource`,
`installPolicy`, and `authPolicy`. Inspection matches exact `pluginId`; no
other plugin's state is evidence. Malformed output, missing output, a nonzero
exit, or evidence for another plugin is a failed handoff. Diagnostics on
stderr are retained as failure evidence but are not parsed as success evidence.

Documented/observed client-owned side effects may include copying or caching
plugin content under the user's Codex state, recording installation state,
consulting trust configuration, reading the marketplace catalog, and updating
plugin state. Agent Resource never edits those client-owned records directly.
The command does not constitute authentication and does not prove runtime
loading.

## Claude Code

Release-input candidate: **`2.1.335`**, the npm `@anthropic-ai/claude-code`
stable release observed on 2026-12-03. Feature-history facts below show why an
unqualified floor is not enough; the candidate still requires real-client
qualification.

### Client installation handoff

Project scope and personal scope intentionally use different exact routes.

For repository scope, Agent Resource first publishes the exact owned
`extraKnownMarketplaces.<marketplace>` project entry specified in the layout
specification. It then runs:

```text
claude plugin install <plugin>@<marketplace> --scope project --json
```

The working directory is the canonical repository root. This route relies on
the project settings entry instead of `--marketplace`, because the documented
shell behavior of `--marketplace` declares a newly added marketplace in user
settings even when `--scope project` is passed.

For personal scope, Agent Resource runs:

```text
claude plugin install <plugin> --marketplace <absolute marketplace root> --scope user --json
```

`<plugin>` is the plugin name alone when `--marketplace` is used. The
`<absolute marketplace root>` is the canonical root containing
`.claude-plugin/marketplace.json`:

```text
<home>/.agent-resource/plugins/claude-marketplace
```

The working directory is controlled and neutral so the invocation is not
accidentally interpreted as repository-local state. When the marketplace is
new, Claude Code adds it without a confirmation step and declares it in user
settings. That client-owned registration is explicitly disclosed; Agent
Resource does not edit user marketplace registration directly. A marketplace
already added from the same source is reused.

Relevant documented feature versions:

- `--json` command results require Claude Code `2.1.268` or later;
- the one-shot `--marketplace` install form used for personal scope requires
  `2.1.292` or later;
- richer install/uninstall reporting has later patch-level additions through
  at least `2.1.282` and list fields through `2.1.335`.

Because these behaviors are versioned independently, `2.1.335` is the
release-input candidate rather than a broad compatibility claim.

### Removal route

```text
claude plugin uninstall <plugin>@<marketplace> --scope <scope> --json
```

Use the same scope and working-directory rules as installation. `--prune` is
not used: removing dependencies is outside this lifecycle slice. `--keep-data`
is not used in the default removal handoff.

### Inspection route

```text
claude plugin list --json
```

For project-scope interpretation the working directory is the canonical
project root. The relevant output object is matched by exact `id` equal to
`<plugin>@<marketplace>` and by the selected scope where present. Fields used
for disclosure are `version`, `scope`, `enabled`, `installPath`, `errors`, and
`notes`; absence of a field means absence of evidence, not success.


### Validation route

```text
claude plugin validate <plugin directory> --json
```

Validate the exact managed package copy before client handoff. The working
directory is controlled and neutral for a personal copy or the canonical
project root for a project copy. Validation is preflight evidence only; it is
not installation or activation.

With `--json`, stdout is one JSON object. Required top-level evidence is
`success`, `strict`, `target`, `manifest`, and `contents`. Exit `0` means
validation passed, with or without warnings; exit `1` means validation failed;
exit `2` means validator failure and no stdout JSON. Agent Resource treats any
nonzero exit or malformed/mismatched `target` evidence as validation failure.
The validator does not follow symlinks in the validated tree and does not, by
itself, establish Agent Plugins conformance or runtime loading.

### Claude environment and configuration boundary

The process environment is inherited unchanged. Agent Resource does not add or
rewrite home, configuration, credentials, or client-specific environment
variables. Project-scope execution uses the canonical repository root as cwd so
project settings resolve intentionally. Personal-scope execution uses a
controlled neutral cwd and `--scope user`. Agent Resource does not write user
marketplace registration directly; any such registration is a disclosed side
effect of the delegated Claude command.


### Output contract and side effects

For install/uninstall, the last stdout line must parse as one JSON object.
Success requires structured success evidence for exactly the requested plugin
and scope. A nonzero exit, malformed output, missing evidence, or evidence for
another plugin/scope is failure. For already-in-goal-state evidence, the exact
`failureCode`/`alreadyInGoalState` evidence may be classified idempotent only
when it unambiguously names the requested plugin and scope.

Documented client-owned side effects may include copying or reading plugin
content, updating installed-plugin records, writing scope settings, extracting
MCP bundle content, deleting or retaining plugin data, and consulting
organizational policy. Agent Resource never edits those records directly. The
command does not constitute authentication and does not prove runtime loading.

Claude marketplace registration in shared project settings remains the exact
`extraKnownMarketplaces.<marketplace>` entry specified in the publication
layout. Agent Resource must not write `enabledPlugins`; activation is delegated
through the install handoff.

## Antigravity

No release-input candidate version is proposed. The official documentation
researched on 2026-12-03 documents commands but no exact CLI version identity,
and the checked npm package-name guesses did not establish the distribution
identity. Therefore every Antigravity CLI route below is **unqualified** for
the first release. Their absence does not block direct filesystem placement,
because manual filesystem placement is separately documented, but runtime
behavior still requires real-client qualification.

### Local-install route (unqualified and not selected)

```text
agy plugin install <absolute local plugin directory>
```

The documented local-install form exists, but the documentation does not
establish a machine-readable success result, a workspace-scope install mode, or
an exact working-directory requirement. Documented CLI installation stages
plugin assets in the global configuration directory
`~/.gemini/config/plugins/<plugin_name>/`. It therefore cannot be the selected
workspace Shared-activation route. Availability-only must not invoke it.

### Validation route (unqualified)

```text
agy plugin validate --json <plugin directory>
```

The working directory is controlled and neutral unless validating a workspace
copy, in which case the canonical project root is used. Validation is advisory
preflight evidence only; it is not activation. `--strict` exists but is not
required by the lifecycle route.

### Inspection route (unqualified)

```text
agy plugin list --json
```

The documented output is a JSON array. Relevant entry fields are `name`,
`enabled`, `version`, `source`, `path`, and component arrays such as `skills`,
`agents`, `rules`, `mcpServers`, and `hooks` when present. The exact
working-directory and scope rules cannot be fixed without versioned client
evidence. Until qualified, Agent Resource does not infer active installation
from this output.

### Enable/disable routes (unqualified)

```text
agy plugin enable <plugin name>
agy plugin disable <plugin name>
```

These operations exist in the official documentation, but no machine-readable
output contract or exact version identity was established. They are not needed
for the direct-placement activation route and are not invoked by the first
release implementation.

### Removal route (unqualified)

```text
agy plugin uninstall <plugin name>
```

The documentation says uninstall removes plugin files and cleans up
configuration registries. No machine-readable output contract or exact version
identity was established. This command may be offered as a separately approved
native uninstall handoff only after exact client qualification. Agent Resource
can independently remove its owned active package copy because direct
filesystem placement created that copy. Client-side caches, registries,
credentials, sessions, and other client-owned state remain outside Agent
Resource ownership.

### Environment boundary

No client-specific environment requirement was established. The process
environment is inherited unchanged, with no home, credential, or client-specific
rewrites. Because even the executable-version identity is unknown, missing or
unparsable `agy` evidence always means the CLI handoff is unavailable; it does
not invalidate an owned direct filesystem publication.

## Personal-scope boundary

Personal scope means the installing user's home scope. There is no fallback
from repository scope to personal scope. For Codex, the marketplace root and
catalog are under the user home. For Claude, the dedicated marketplace root is
under the user home and installation uses `--scope user`. For Antigravity, the
active copy is under `~/.gemini/config/plugins/`.

A command route that implicitly depends on the current repository must be run
with the canonical repository as its working directory. A personal-scope route
must not accidentally inherit repository settings; use a controlled neutral
working directory.

## Qualification-matrix status

| Lane | Executable/version identity | Proposed platforms | Status |
| --- | --- | --- | --- |
| Codex | `codex` `0.173.0` | Windows 11 x64; Ubuntu 24.04 LTS x64 | Release-input candidate only; syntax researched and locally observed on `0.171.0`. |
| Claude Code | `claude` `2.1.335` | Windows 11 x64; Ubuntu 24.04 LTS x64 | Release-input candidate only; syntax and feature versions researched. |
| Antigravity | unknown exact `agy` version | Windows 11 x64; Ubuntu 24.04 LTS x64 | Unqualified; no candidate version established. |

Real-client qualification remains [#185](https://github.com/louiss0/agent_resource/issues/185).
That issue must prove installation, update, removal, and output parsing on
controlled Windows and Linux fixtures with real clients. Fake executables are
sufficient for implementation tests but never for release qualification.
