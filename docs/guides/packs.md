# Packs

A pack is a declared consumer collection in a project- or user-level
`agent-resources.toml`, tracking its resource origin and update track
separately from machine-local installation evidence. See
[the configuration guide](configuration.md#pack-configuration) for the TOML
shape. The `<pack>` positional also accepts a local directory that needs no
manifest: it is treated as an ad-hoc local pack and registered into the
scope's `agent-resources.toml` after a successful install.

## Operations

```text
agent-resource pack validate <pack> [--type skill|agent|prompt] [--only <name> ...]
agent-resource pack discover <pack> [--type skill|agent|prompt] [--target claude|codex|pi]
agent-resource pack discover <pack> --type plugin
agent-resource pack install <pack> [--type skill|agent|prompt] [--only <name> ...] [--prompt-target pi ...]
agent-resource pack update <pack> [--type skill|agent] [--only <name> ...]
agent-resource pack migrate <pack> --type skill --only <name> [--dry-run]
agent-resource pack remove <pack> --type skill|agent --only <name> [--only <name> ...]
agent-resource pack source associate <pack> --type skill|agent --only <name> [--only <name> ...]
agent-resource pack source change <pack> --to <configured-pack>
agent-resource pack rollback <pack> --type skill|agent --only <name> --snapshot <recorded-ref>
agent-resource pack cleanup <pack> [--only <name> ...]
```

Canonical operations default to the Skill and Agent types; `--type prompt`
applies to `pack validate`, `pack discover`, and `pack install`. `--only`
requires exactly one `--type` selection and uses native names, not catalog
IDs or installation IDs. Unknown names and ambiguous selections are
rejected before publication.

`pack discover` is read-only: it reports the configured pack's candidates
and per-consumer Prompt views — including each Skill candidate's
installation admission — without writing management state. `pack validate`
separates native validity (`native:`) from installation eligibility
(`eligibility:`) in its diagnostics.

`pack discover --type plugin` inventories Portable Plugin candidates on
their own; `plugin` is never part of a default type selection and cannot
be combined with other types. A declared `[[catalog.plugins]]` catalog is
the whole inventory. Without one, discovery inspects only the Plugin
discovery root — the Pack source root, or the contained
`plugins_directory` chosen in the pack's `[discovery]` table — for its own
`plugin.json`, or else for immediate child directories holding one; it never
recurses or follows links. Each candidate is identified by its Pack-relative
package root and reports its manifest name and Agent Plugins 1.0.0 package
validation, including invalid candidates. Plugin installation is not yet
available.

`--type prompt` installs valid, supported Skill-backed Prompts through the
native Skill installation, keeping the Skill ownership record and the
update, removal, and rollback selectors of the installed resource. Every
selected resource must be a valid Prompt for every requested target; a mixed
selection, a Pi target, or a standalone template refuses the whole selection
before any installation effect. Repeatable `--prompt-target <harness>`
derives native Prompt templates for manual-only Skills — see
[the Skill guide](skills.md#derived-prompt-templates).

## Review rules

Mutations require interactive review or explicit unattended context:
`--scope`, all required choices, and `--yes`. `--dry-run` performs inert
acquisition and review without publishing managed state. `--yes` does not
infer resource selection, local-edit decisions, extra-folder admission, or
changed same-release attachment consent. Use `--keep-local` /
`--replace-local` for whole-resource edit decisions and
`--approve-removal <name>` for reviewed upstream removals.

New upstream resources discovered by an update remain unselected unless
explicitly included; upstream removals require explicit approval.

Skill roots admit `SKILL.md`, `references/`, `scripts/`, `assets/`, and
`agents/`; additional root folders require bounded approval through review
or `--allow-folder <skill-name>:<root-folder>`.

## State and rollback

Machine-local state lives in `.agent-resource/installations.json` or the
selected user state directory: source evidence, installation baselines,
selections, approvals, operation evidence, and recorded snapshot refs.
`pack rollback` restores one resource from a recorded snapshot. Ordinary
noncurrent snapshots are eligible for retention cleanup after the configured
retention window; locally edited backups require explicit reviewed cleanup.
