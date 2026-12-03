> **Historical design record** — this document may not describe
> current behavior. See [README.md](../README.md) and
> [docs/guides/](guides/) for current guidance.

# Portable Plugin publication layout and ownership

Resolves [#167](https://github.com/louiss0/agent_resource/issues/167) for the
first Portable Plugin installation release. This document specifies filesystem
layout, ledger identity, ownership units, collision keys, backup units, and
recovery selectors. It does not qualify any client for release and does not
claim runtime loading.

## Common identity

The **scope root** is the verified repository root for repository scope or the
verified user home for personal scope. There is no scope fallback. A root must
be an existing directory, lexically normalized and absolute. Implementations
use the same canonical-spelling rules as the surrounding lifecycle context;
when canonical identity cannot be established, mutation refuses.

The **root key** is the lowercase hexadecimal SHA-256 of the UTF-8 canonical
scope-root spelling supplied by the lifecycle context. The root key is a
collision-key component only; it is not a secret and does not replace the
recorded path in recovery evidence. If two spellings cannot be canonicalized
to one lifecycle root, mutation refuses rather than guessing path equivalence.

A Plugin collision key is the tuple:

```text
(lane, scope, root key, manifest name)
```

`lane` is exactly `codex`, `claude`, or `antigravity`; `scope` is exactly
`project` or `user`, where `user` is the ledger token for personal scope; the
manifest name is the validated root `plugin.json` name. Plugin names are
case-sensitive in ledger identity even on Windows.
Filesystem collision checks additionally use the platform's path semantics.

The publication ledger identity is:

```text
plugin-publication/v1/<lane>/<scope>/<root-key>/<manifest-name>
```

The activation ledger identity is:

```text
plugin-activation/v1/<lane>/<scope>/<root-key>/<manifest-name>
```

A ledger row records the canonical scope root, marketplace name when
applicable, every owned unit selector, and the fingerprint of each owned unit.
A row never asserts client installation, enablement, loading, authentication,
or runtime activation.

## Managed publication roots

The original `<root>/.agent-resource/plugins/<name>` Codex layout is amended
for per-harness publication. The harness segment prevents one harness's
inactive copy from becoming another harness's active discovery content.

| Lane | Scope | Inactive managed copy |
| --- | --- | --- |
| Codex | project/user | `<root>/.agent-resource/plugins/codex/<name>/` |
| Claude | project/user | `<root>/.agent-resource/plugins/claude-marketplace/packages/<name>/` |
| Antigravity | project/user | `<root>/.agent-resource/plugins/antigravity/<name>/` |

Every copy is the intact Portable Plugin package. Agent Resource does not
convert, synthesize, split, translate, or delete package members in any copy.

The Claude **marketplace root** is:

```text
<root>/.agent-resource/plugins/claude-marketplace/
```

Its catalog is `<marketplace-root>/.claude-plugin/marketplace.json`. Keeping
the catalog inside `.agent-resource` avoids claiming a pre-existing project or
user Claude marketplace.

## Marketplace names and entry spelling

When Agent Resource creates a marketplace document, its top-level `name` is:

```text
agent-resource-<first 12 hex characters of the marketplace-root key>
```

The marketplace-root key is computed like a scope root key, but over the
canonical marketplace root path. The generated name is deterministic for one
marketplace root and is stored in the committed or persisted marketplace
document. When a marketplace document already exists, its declared top-level
name is preserved. A missing, malformed, duplicate, reserved, or otherwise
invalid marketplace name refuses mutation; Agent Resource does not rename a
marketplace.

### Codex

The Codex marketplace root is the scope root `<root>`. The native catalog is:

```text
<root>/.agents/plugins/marketplace.json
```

The marketplace root for `source.path` resolution is `<root>`, not
`<root>/.agents/plugins/`. Agent Resource's entry uses exactly:

```json
{
  "name": "<manifest-name>",
  "source": {
    "source": "local",
    "path": "./.agent-resource/plugins/codex/<manifest-name>"
  },
  "policy": {
    "installation": "AVAILABLE",
    "authentication": "ON_INSTALL"
  },
  "category": "Productivity"
}
```

The path spelling uses forward slashes on every platform. The entry declares
availability only. It is never `INSTALLED_BY_DEFAULT`.

### Claude Code

The Claude marketplace root is the dedicated catalog root shown above. The
native catalog is:

```text
<root>/.agent-resource/plugins/claude-marketplace/.claude-plugin/marketplace.json
```

The marketplace root for plugin source resolution is
`<root>/.agent-resource/plugins/claude-marketplace/`. Agent Resource's entry
uses exactly:

```json
{
  "name": "<manifest-name>",
  "source": "./packages/<manifest-name>"
}
```

The entry may carry the portable manifest's `description` and `version` as
presentation metadata; no harness-native component, MCP, hook, command,
dependency, or installer field is synthesized.

For repository sharing, the owned project settings entry is in
`<project-root>/.claude/settings.json` at
`extraKnownMarketplaces.<marketplace-name>` and has exactly:

```json
{
  "source": {
    "source": "directory",
    "path": "./.agent-resource/plugins/claude-marketplace"
  }
}
```

The path is relative so a clone can move with its collaborators. Current
Claude documentation says relative local marketplace paths resolve against the
repository's main checkout; worktree behavior remains a client qualification
risk, not something Agent Resource repairs. Personal scope writes no project
`extraKnownMarketplaces` entry. Agent Resource never writes `enabledPlugins`
or user marketplace registration directly.

## Antigravity active copies

Direct placement is activation. The active copy is exactly one of:

```text
<project-root>/.agents/plugins/<manifest-name>/
<home>/.gemini/config/plugins/<manifest-name>/
```

Workspace placement is Shared activation and requires its explicit review,
including the disclosure that the researched route documents no workspace
trust gate. Personal placement is activation on the installing user's machine.

The inactive copy remains outside both active discovery roots. An
availability-only result therefore consists of the inactive managed copy and
ledger state only. No Antigravity marketplace or enablement file is written.

## Owned publication units

A unit selector has the form:

```text
<ledger-identity>#<unit-kind>
```

The unit kinds are:

| Lane | Unit kind | Owned state |
| --- | --- | --- |
| all | `package-copy` | The exact inactive package-copy directory. |
| Codex | `marketplace-document` | The whole `<root>/.agents/plugins/marketplace.json` document only when Agent Resource created it; otherwise absence/presence evidence only. |
| Codex | `marketplace-entry` | Only the `plugins[]` object whose `name` is the manifest name. |
| Codex | `project-enablement-entry` | Only `[plugins."<name>@<marketplace>"] enabled = true` in `<project-root>/.codex/config.toml`, after activation. |
| Claude | `marketplace-document` | The whole generated catalog document only when Agent Resource created it; otherwise absence/presence evidence only. |
| Claude | `marketplace-entry` | Only the `plugins[]` object whose `name` is the manifest name. |
| Claude | `project-marketplace-entry` | Only `extraKnownMarketplaces.<marketplace-name>` in the shared project settings file. |
| Antigravity | `active-package-copy` | The exact active discovery-copy directory, after activation. |

Owning a document created by Agent Resource does not make later foreign edits
owned. The fingerprinted expectation includes the whole document shape needed
to preserve unrelated content. If another writer changes the document, drift
refuses mutation rather than adopting or reverting that writer's work.

## Collision and drift rules

Before writes, every required destination is classified as exactly one of:

- **absent**: creation is allowed;
- **owned-current**: the unit selector exists and its fingerprint matches the
  ledger, so reuse is allowed;
- **owned-drifted**: the selector exists but its fingerprint differs, so
  mutation refuses;
- **foreign/occupied**: no ledger ownership exists for that exact unit, so
  mutation refuses even when the content appears identical;
- **unverifiable**: reading, parsing, containment, or fingerprinting cannot
  complete, so mutation refuses.

A rerun with owned-current publication is a no-op reuse. A rerun after
availability-only publication performs only the missing reviewed activation.
There is no adoption, overwrite, silent repair, rebaseline, catalog rename, or
legacy migration.

Directory fingerprints cover recursive membership, entry type, file bytes,
and the supported portable metadata used by the existing lifecycle baseline.
JSON entry fingerprints cover the exact decoded entry value and the containing
document digest. TOML entry fingerprints cover the exact decoded selected
value and the containing document digest. Fingerprints are recorded before and
after mutation.

## Backup units and recovery selectors

Each mutation plans independent backups or absence evidence for only the
selected units it will change:

| Unit kind | Backup unit | Recovery selector |
| --- | --- | --- |
| `package-copy` | Recursive directory snapshot or cryptographic absence evidence | publication ledger identity + `#package-copy` + pre-mutation fingerprint |
| `active-package-copy` | Recursive directory snapshot or cryptographic absence evidence | activation ledger identity + `#active-package-copy` + pre-mutation fingerprint |
| `marketplace-document` | Whole document bytes only when Agent Resource created that document | publication ledger identity + `#marketplace-document` + document digest |
| `marketplace-entry` | The exact decoded entry object, or absence evidence, plus containing-document digest | publication ledger identity + `#marketplace-entry` + entry fingerprint |
| `project-marketplace-entry` | The exact decoded settings entry, or absence evidence, plus containing-document digest | publication ledger identity + `#project-marketplace-entry` + entry fingerprint |
| `project-enablement-entry` | The exact selected TOML value, or absence evidence, plus containing-document digest | activation ledger identity + `#project-enablement-entry` + entry fingerprint |

Recovery is narrow. A whole document backup never authorizes restoring over
newer unrelated settings. Recovery reviews recompute the current document
digest, compare the selected unit fingerprint, and refuse stale evidence.
Client caches, installed-plugin records, credentials, sessions, trust state,
and authentication state are never recovery units.

## Removal shape

Removal uses the same selectors in reverse layers:

1. remove only owned activation units that Agent Resource can remove directly
   (for Antigravity, the active copy; for Codex, the project enablement entry
   when present);
2. remove owned availability units (package copy and exact catalog entry);
3. offer or perform the separately approved native uninstall handoff when the
   exact client route is qualified.

If the generated marketplace document is owned, empty after entry removal, and
still fingerprint-current, it may be removed as part of its owned unit. A
pre-existing marketplace document is never removed.
