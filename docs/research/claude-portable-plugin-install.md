> **Historical design record** — this document may not describe
> current behavior. See [README.md](../README.md) and
> [docs/guides/](guides/) for current guidance.

# Claude Code portable Plugin installation routes

- **Retrieved:** 2026-11-30 UTC.
- **Question:** Does Claude Code document consuming a whole Agent Plugins 1.0.0 package, and what native installation model would matter if it did?
- **Method:** Read current first-party Claude Code plugin, manifest, marketplace, installation, and component documentation. No client was run and no configuration was edited.

## Conclusion

Claude Code has a substantial native plugin system, but the inspected documentation does **not** establish Claude Code as a conforming Agent Plugins 1.0.0 client.

The decisive differences are:

1. Claude's plugin manifest is `.claude-plugin/plugin.json`; the portable manifest is root `plugin.json`.
2. Claude's manifest is optional; the portable manifest is required.
3. Claude documents `$schema` as editor autocomplete metadata that Claude Code ignores at load time. Agent Plugins 1.0.0 requires clients to use the canonical `$schema` to select supported validation and interpretation rules and reject unsupported versions.
4. Claude discovers MCP servers from `.mcp.json` or Claude-specific manifest fields; Agent Plugins 1.0.0 requires root `mcp.json` as the only core MCP configuration path.
5. Claude's component model is broader and harness-native: commands, agents, hooks, output styles, themes, workflows, LSP servers, monitors, executables, and mod hooks are outside the portable 1.0.0 skills-plus-MCP contract.

A skills-only portable package can overlap incidentally because both systems use `skills/<name>/SKILL.md`. That overlap is not evidence of conformance: Claude would not load the portable root manifest as the portable manifest and would not discover portable `mcp.json` MCP servers through the portable contract.

## Native installation model relevant to any future route

- A Claude marketplace is a directory or repository containing `.claude-plugin/marketplace.json`; the directory containing `.claude-plugin/` is the marketplace root.
- Relative plugin sources resolve from that marketplace root and must use `./` form, unless a bare-name `metadata.pluginRoot` indirection is used.
- Claude supports user, project, and local installation scopes. The enablement record is `enabledPlugins` in `~/.claude/settings.json`, committed `.claude/settings.json`, or `.claude/settings.local.json` respectively.
- Shell installation is `claude plugin install <name>@<marketplace>` with optional `--scope project|local`; user scope is the default. A separate `--marketplace` route can add a marketplace and install in one command on sufficiently recent documented versions.
- Project-scope enablement is shared repository configuration, but it does not itself download the plugin to collaborators' machines. The documentation says each collaborator still runs the install command once per clone.
- Plugins load at startup or through plugin reload. Installation, enablement, session loading, MCP setup, and actual component execution are distinct states.
- Claude plugins can execute hooks and MCP servers. The interactive flow presents component evidence before installation; shell flows require their own explicit approval design.
- Marketplace/plugin behavior has many versioned feature gates in the current documentation. This research did not establish a single minimum Claude version suitable as an Agent Resource support floor.

## Missing-client consequence

The documented shell installation handoff requires the `claude` CLI. A missing CLI therefore prevents native client installation. Filesystem publication of a managed copy can still be represented separately, but it must not be called Claude installation merely because files exist.

## Product implication

Agent Resource must not treat Claude Code as a qualified portable-Plugin installation target on the current evidence. A future Claude route needs either:

- positive evidence that a specific Claude version implements Agent Plugins 1.0.0 client conformance; or
- an explicitly separate harness-native Claude plugin packaging/publication decision, which remains outside the Portable Plugin no-conversion boundary.

## Primary sources

- [Claude Code plugins overview](https://code.claude.com/docs/en/plugins)
- [Install and manage plugins](https://code.claude.com/docs/en/plugins/install)
- [Plugin manifest reference](https://code.claude.com/docs/en/plugins/manifest-reference)
- [Marketplace reference](https://code.claude.com/docs/en/plugins/marketplace-reference)
- [Plugin components](https://code.claude.com/docs/en/plugins/components)
- [Agent Plugins Specification 1.0.0](https://agent-plugins.org/specification)
