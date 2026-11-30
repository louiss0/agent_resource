> **Historical design record** — this document may not describe
> current behavior. See [README.md](../README.md) and
> [docs/guides/](guides/) for current guidance.

# Antigravity portable Plugin installation routes

- **Retrieved:** 2026-11-30 UTC.
- **Question:** Does Antigravity document consuming a whole Agent Plugins 1.0.0 package, and what native installation model would matter if it did?
- **Method:** Read current first-party Antigravity plugin, build-plugin, customization-discovery, marketplace, and settings documentation. No client was run and no configuration was edited.

## Conclusion

Antigravity has a substantial native plugin system with significant structural overlap, but the inspected documentation does **not** establish Antigravity as a conforming Agent Plugins 1.0.0 client.

The overlap is real:

- Antigravity accepts a root `plugin.json` manifest, or `.antigravity-plugin/plugin.json` in multi-provider repositories.
- Its skills layout is `skills/<skill-name>/SKILL.md`.
- Its manifest schema permits the metadata fields that overlap with the portable manifest.
- Its MCP examples use `${PLUGIN_ROOT}` and `${PLUGIN_DATA}` in runtime values.

The decisive differences remain:

1. Antigravity's documented schema identifier is `https://antigravity.google/schemas/v1/plugin.json`; the documentation does not say that the canonical Agent Plugins 1.0.0 schema selects portable validation and interpretation rules.
2. Antigravity's schema treats `$schema` as a string for editor/autocomplete validation and does not document Agent Plugins version selection or unsupported-version rejection.
3. Antigravity discovers MCP servers from root `mcp_config.json`; Agent Plugins 1.0.0 requires root `mcp.json` as the only core MCP configuration path. Antigravity explicitly documents `mcp.json` as a multi-tool file it ignores for native MCP loading.
4. Antigravity's component model is broader and harness-native: custom agents/subagents, rules, lifecycle hooks, presentation metadata, suggested prompts, credential variables, OAuth behavior, and marketplace packaging are outside the portable 1.0.0 skills-plus-MCP contract.

Therefore a valid portable package may be partly recognized incidentally, especially skills-only packages, but Antigravity must not be described as consuming the whole portable contract. In particular, portable MCP servers in `mcp.json` are not loaded through Antigravity's documented native path.

## Native installation model relevant to any future route

- Antigravity manually discovers plugin directories at workspace `.agents/plugins/<plugin>/` and personal `~/.gemini/config/plugins/<plugin>/`.
- Workspace discovery is not limited to the exact startup directory: customization discovery examines the workspace folder and parents up to the repository root.
- The CLI shell route is `agy plugin install <local-path>`, `<plugin>@antigravity-plugins-official`, `<plugin>@antigravity-plugins-partners`, or a GitHub repository URL. Marketplace installation requires an active `agy` sign-in session; the documentation does not state the same sign-in requirement for local-directory installation.
- CLI-installed plugin assets are staged under `~/.gemini/config/plugins/<plugin_name>/`.
- `agy plugin list`, `enable`, `disable`, `uninstall`, and `validate` are documented shell operations. The interactive `/plugin` manager exposes install, enable, disable, uninstall, and list operations.
- Plugins installed in the Antigravity App are documented as synchronized into the CLI's installed view.
- MCP `variables` can leave a newly installed plugin disabled until the user configures credentials. OAuth can require browser sign-in when the MCP server connects.
- The manual workspace route says placing a plugin folder in `.agents/plugins/` activates it in that project. The inspected documentation does not describe a trust or confirmation gate for that direct filesystem route. This is a safety-relevant fact that any future Agent Resource route must treat conservatively rather than assume away.
- The current documentation did not establish exact minimum CLI/App/IDE versions for the plugin model or every operation above. Release qualification requires controlled fixtures per exact version and platform.

## Path interaction with other harnesses

Both Antigravity workspace plugins and OpenAI/Codex repository marketplace state use names beneath `.agents/plugins/`, but with different meanings:

- Antigravity expects child plugin directories there.
- Codex documents `.agents/plugins/marketplace.json` as a marketplace file.

Agent Resource must not treat one `.agents/plugins/` layout as a universal multi-harness plugin installation contract.

## Missing-client consequence

Antigravity is unusual among the selected harnesses because direct filesystem placement is itself a documented installation/discovery route. A missing `agy` CLI prevents the CLI validation/install/list handoff, but does not by itself prove that a manually placed workspace or personal plugin is inactive. Availability, native discovery, enablement, credential configuration, MCP startup, and runtime execution must remain separate states.

## Product implication

Agent Resource must not treat Antigravity as a qualified portable-Plugin installation target on the current evidence. A future Antigravity route needs either:

- positive evidence that a specific Antigravity version implements Agent Plugins 1.0.0 client conformance; or
- an explicitly separate harness-native Antigravity plugin publication decision, including review of direct activation risk, credential prompts, MCP translation, and path ownership.

## Primary sources

- [Antigravity plugins](https://antigravity.google/docs/plugins/)
- [Build Antigravity plugins](https://antigravity.google/docs/build-plugins/)
- [Antigravity customization discovery](https://antigravity.google/docs/customization-discovery/)
- [Antigravity marketplace](https://antigravity.google/docs/marketplace/)
- [Antigravity settings](https://antigravity.google/docs/settings/)
- [Agent Plugins Specification 1.0.0](https://agent-plugins.org/specification)
