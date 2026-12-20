> **Historical design record** — this document may not describe
> current behavior. See [README.md](../README.md) and
> [docs/guides/](guides/) for current guidance.

# Cross-profile Agent definition field matrix

Research for a verified Claude/Codex/Pi/Antigravity Agent-authoring matrix. **Retrieved:** 2026-12-20 UTC. This note compares static definition contracts; it does not certify runtime behavior, model/account availability, effective permissions, or conversion losslessness.

## Scope, provenance, and method

Evidence labels:

- **D — official documentation:** first-party documentation retrieved on the date above. For Pi, the extension repositories and npm package metadata are the primary provider documentation/sources because Pi core leaves subagents to extensions.
- **S — pinned first-party source:** exact source revision read, not executed. Source fills discovery/parser gaps but is not a released-behavior certification.
- **I — inference:** consequence for static resource management or conversion, derived from cited facts.
- **U — unknown:** the reviewed official documentation does not answer the question.

The four profiles are:

1. **Claude:** Claude Code file-based custom subagents. [C1]
2. **Codex:** OpenAI Codex local-client custom agents, principally standalone TOML files, with documented legacy `[agents.<name>]` config bindings noted separately. [O1][O4]
3. **Pi:** the repository's *common Pi* profile across the two extension providers already researched here: `pi-subagents` by nicobailon and `@tintinweb/pi-subagents`. Pi core documents extensions as the extension mechanism; it does not itself define one universal subagent file schema. Other Pi agent packages exist but are outside this established two-provider profile. [P0][N0][T0]
4. **Antigravity:** Google Antigravity Markdown custom agents/subagents across App, CLI, IDE extensions, and Antigravity IDE. [A1]

Pinned package/source baselines:

| Profile | Baseline used here |
| --- | --- |
| Claude | Live documentation response SHA-256 `83365c08279bb13f386308d6272da8fba8529b3490b5b99db6248dc644d5ba32`; the page itself cites feature behavior by Claude Code versions, not one immutable documentation version. [C1] |
| Codex | Live documentation response SHA-256 `baccaf46d742b71e6c5fce89f3eb0d3d9769f4542dd84c5687fa470454561bb2`; supplementary source pin `ad29dc197acc3e38c27f01969b6826214825e188` (`2026-12-20T09:47:47Z`). [O1][S1] |
| Pi — Nico | npm `pi-subagents` **0.90.0**, registry `gitHead` `f8248a7d0851df3dec8313764bd0be89d261003d`. [N0] |
| Pi — Tintinweb | npm `@tintinweb/pi-subagents` **0.27.0**, registry `gitHead` `932d68939b89f6c2a2fa05b1e3d880870aa51fc7`. [T0] |
| Antigravity | Live documentation response SHA-256 `b3648d5e58007d37b29a75e7dd449d85aee19552275bef3723d0044afdaade3c`. The official changelog's latest entries at retrieval were App **v2.42.0** (2026-12-17) and CLI **v1.5.30** (2026-12-12), with gradual rollout. Custom-agent fields were introduced/changed across earlier versions, so this is a current-doc baseline, not a minimum-version matrix. [A1][A7] |

**Internal baseline warning:** `lib/src/harness/agent_harness_spec.dart` currently treats Antigravity's documented fields as only `name`, `description`, `tools`, and `mainAgent`, and gives Antigravity evidence baseline `2.12`. Current official documentation documents substantially more fields. The same file's authoring matrix also exposes Codex `mcp_servers` as a portable authoring field even though current Codex subagent documentation says `mcp_servers` in a custom agent file does **not** override the parent. It likewise normalizes all Pi names as case-insensitive even though the two pinned Pi providers diverge on exact-versus-tolerant lookup. Treat that code as implementation state, not evidence. [A1][A3][O1][N3][T1]

## Executive matrix

| Concern | Claude | Codex | Pi common profile | Antigravity |
| --- | --- | --- | --- | --- |
| Native definition container [C1][O1][N1][T1][A1] | `.md`, YAML frontmatter + Markdown system-prompt body | `.toml`; instructions in `developer_instructions` string | `.md`, frontmatter + prompt body, but provider parsers are not identical YAML | `.md`, YAML frontmatter + Markdown system-prompt body |
| Required identity/metadata [C1][O1][N3][T1][A1] | `name`, `description` | `name`, `description`, `developer_instructions` | Emitted common profile uses `name`, `description`, `model`, `tools`; natively Nico requires name+description while Tintinweb defaults both | `name`, `description` |
| Layout identity authority [C1][O1][N3][T1][T2][A1] | Frontmatter `name`; filename need not match | Frontmatter/TOML `name`; filename convention only | Divergent: Nico requires declared name; Tintinweb falls back to filename. Common profile must declare `name` | Frontmatter `name` is required, but official docs do not fully state declared-name versus layout-name mismatch resolution |
| Main discovery roots [C1][O1][N1][T1][A1][A2] | `.claude/agents/`, `~/.claude/agents/` recursively, plus managed/session/plugin sources | `.codex/agents/`, `~/.codex/agents/`; config layers and legacy bindings also matter | `.pi/agents/`, `.agents/agents/`, `$PI_CODING_AGENT_DIR/agents/` with provider-specific recursion/priority | `.agents/agents/`, `~/.gemini/config/agents/`, plugins, discovery manifests; flat and one-level nested forms |
| Model field [C1][O1][N2][T1][A1] | `model` | `model` | `model` | `model` |
| Reasoning field [C1][O1][N2][T1][A1] | `effort` | `model_reasoning_effort` | `thinking` | no documented equivalent |
| Tool allowlist [C1][O1][N1][T1][A1] | `tools` | no arbitrary per-agent tool allowlist | shared `tools` spelling, but provider-divergent enforcement | `tools` |
| Tool denylist/reduction [C1][O1][N1][T1][A1] | `disallowedTools` | false-only `[features]` and skill disables, not a general tool list | Nico `excludeTools`; Tintinweb `disallowed_tools`/`disallowedTools` | no separate documented denylist |
| Permission/sandbox authority [C1][O1][N1][T1][A1][A5] | Conditional `permissionMode`; parent mode can override it | Parent sandbox/approval/provider/MCP always authoritative | Provider-specific; no common enforcement model | Inherits parent scopes/sandbox; `commandExecutionPolicy` tunes shell auto-execution only |
| MCP per agent [C1][O1][N1][T1][A1][A3] | `mcpServers` references/inline definitions | No per-agent override; inherits parent MCP | Provider/extension-dependent selectors; no common schema | `mcpServers` object list plus inheritance controls |
| Skills [C1][O1][N1][T1][A1] | `skills` preload list | Skills inherited; individual/bundled skills can only be disabled or instruction block omitted | Provider-specific selection/inheritance | `skills` dependency paths plus inheritance controls |
| Lifecycle richness [C1][O1][N1][T1][A1] | Hooks, memory, worktree isolation, max turns, background, initial prompt, display color, cache TTL | Very narrow documented standalone schema | Very broad but provider-divergent | Main/subagent exposure flags, prompt-component exclusion, dependency paths, MCP, shell policy |

## 1. Claude Code profile

### 1.1 File format, layout, and discovery

**D:** A normal file-based Claude subagent is Markdown (`.md`) with YAML frontmatter between opening/closing `---` markers; the Markdown body becomes the subagent system prompt. Ordinary project and user locations are `.claude/agents/` and `~/.claude/agents/`; both are scanned recursively, and local subdirectory structure does not affect identity. Project discovery walks from the current working directory toward the repository root and scans each `.claude/agents/` on that route; `--add-dir` / `/add-dir` locations can add more project trees. [C1]

**D:** Cross-source precedence is managed definitions, then session-only `--agents` JSON, then project, then user, then plugins. Within nested project directories, the definition closest to the working directory wins. Plugin agent trees are recursive but use plugin-scoped identifiers, unlike project/user files. `CLAUDE_CONFIG_DIR` relocates the personal Claude configuration tree and therefore the user agent root. [C1][C2][C3]

**D:** `--agents` JSON is a session-only alternate representation: each top-level key is the agent name and `prompt` replaces the Markdown body. It accepts most frontmatter fields, but `color` and `experimental` are ignored there. It is not a persistent discovery root. [C1]

### 1.2 Complete documented frontmatter inventory

**D:** Only `name` and `description` are required. Unknown/misspelled camelCase fields are ignored without a normal session error, although recent debug logs can identify some unrecognized keys. Missing `name` or misplaced opening frontmatter makes Claude treat the file as documentation; missing `description`, invalid `name`, or unparseable YAML makes it skip the file. [C1]

| Field | Type/form and requiredness | Documented behavior / values |
| --- | --- | --- |
| `name` | string, **required** | Unique identifier, at most 256 characters; no `:`; names starting with `-` are skipped. Filename need not match. [C1] |
| `description` | string, **required** | Delegation guidance used when Claude chooses the subagent. [C1] |
| `tools` | comma-separated string or YAML list, optional | Allowlist resolved against the tool pool available to subagents. Omission inherits that pool. If no entry resolves, launch usually fails. MCP patterns such as `mcp__github__*` are supported. [C1] |
| `disallowedTools` | same form as `tools`, optional | Denylist applied before `tools`; deny wins. A specifier such as `Bash(git push *)` still removes the whole Bash tool rather than only matching commands. [C1] |
| `model` | string, optional | `sonnet`, `opus`, `haiku`, `fable`, full model ID, or `inherit`. Resolution order is invocation parameter, agent field, `CLAUDE_CODE_SUBAGENT_MODEL`, then parent/spawning agent, subject to provider/account/allowlist/policy behavior. [C1] |
| `permissionMode` | string enum, optional | `default`, `acceptEdits`, `auto`, `dontAsk`, `bypassPermissions`, `plan`; `manual` aliases `default`. Conditional rather than absolute: parent `bypassPermissions`/`acceptEdits`/`auto` override it, parent `plan` normally dominates, and a subagent cannot independently enter bypass. [C1] |
| `maxTurns` | number, optional | Maximum agentic turns; at the limit output can be partial and resumed. Exact coercion failures are not fully specified. [C1] |
| `autoCompactWindow` | integer token count, optional | Lowers the auto-compact window; documented minimum `100000`; version-gated. [C1] |
| `skills` | list of skill names, optional | Preloads full skill content at startup, up to the first 32 distinct names. It is **not** a skills access allowlist; unlisted skills remain invocable through the Skill tool unless that tool is removed. [C1] |
| `mcpServers` | list containing configured-server names and/or inline name-to-config maps, optional | Adds servers to inherited MCP tools. Inline definitions support `stdio`, `http`, `sse`, and `ws`, connect for the agent lifetime, and may be trust-gated. [C1] |
| `hooks` | hook configuration map, optional | Subagent-scoped lifecycle hooks, including tool-event hooks. Project-file hooks are trust-gated; settings/managed/plugin hooks can also apply. [C1] |
| `memory` | string enum, optional | `user`, `project`, or `local`; enables persistent agent memory when auto-memory is enabled, injects memory instructions/content, and adds Read/Write/Edit for memory management. [C1] |
| `background` | boolean, optional | `true` keeps the subagent in the background even when Claude asks to wait; current custom spawned agents already default to background in the documented flow. [C1] |
| `omitClaudeMd` | boolean, optional | `true` omits user/project/local CLAUDE.md files from initial context, with managed-policy qualifications; ignored when the agent is the main-session agent. [C1] |
| `effort` | string enum, optional | `low`, `medium`, `high`, `xhigh`, `max`, subject to model support. Invocation and environment overrides exist. [C1] |
| `isolation` | string enum, optional | `worktree` runs in a temporary git worktree with documented command/working-directory checks. It is checkout isolation, not a general sandbox field. [C1] |
| `color` | string enum, optional | Display color: `red`, `blue`, `green`, `yellow`, `purple`, `orange`, `pink`, or `cyan`. [C1] |
| `initialPrompt` | string, optional | First user turn when the agent runs as the main session agent through `--agent` or the `agent` setting; commands/skills are processed and it is prepended to a user prompt. [C1] |
| `experimental` | map, optional | Currently documents `cacheTtl: 5m` or `1h`, with subscription/precedence/version qualifications; other values ignored. [C1] |

### 1.3 Name authority and behavioral semantics

**D:** For normal project/user/managed files, frontmatter `name` is authoritative. The filename need not match. A file with no `name` is not filename-promoted; it is treated as documentation. Plugin files are an exception in fallback behavior and scoped naming. [C1]

**D/I:** Tool declarations are constraints over an already filtered runtime pool, not proof of availability or read-only behavior. Background and foreground pools differ; MCP tools and Bash can still write even when file-editing tools are denied. Hooks and MCP declarations are execution-bearing dependencies when the harness runs, but statically inspecting them need not execute or connect anything. [C1]

**D/I:** Claude has no dedicated per-file nesting or descendant-allowlist field. A subagent can spawn nested subagents by default up to the documented depth; a definition can remove its own ability to spawn by omitting `Agent` from `tools` or adding `Agent` to `disallowedTools`. Session environment/permission settings can further control depth or particular `Agent(name)` uses, but those are outside the standalone file schema. [C1][C3]

## 2. Codex profile

### 2.1 File format, layout, and discovery

**D:** A standalone custom agent is one TOML file under `.codex/agents/` for project scope or `~/.codex/agents/` for personal scope. There is no Markdown body; behavioral instructions are the TOML string `developer_instructions`. `CODEX_HOME` defaults to `~/.codex`. Project config layers are trust-gated, and general config discovery walks project root to working directory with closest configuration winning. [O1][O2][O3]

**D:** Current configuration reference still documents `[agents.<name>].description` and `[agents.<name>].config_file` custom role declarations, with relative role files resolved from the declaring config file. This is a config-bound/legacy coexistence path distinct from the standalone-file contract. [O4]

**S:** At the 2026-12-20 source pin, recursive discovery collects files whose extension is exactly lowercase `toml`, sorts them, and loads declarations/config layers in a deterministic order. Official documentation does not itself specify recursion, extension case sensitivity, same-filesystem tie ordering, or hot reload. [S1][S2]

### 2.2 Complete documented standalone inventory

**D:** Every standalone file requires string `name`, `description`, and `developer_instructions`. The docs identify `name` as the source of truth; matching filename is only a convention. [O1]

| Field/key | Type and requiredness | Documented behavior / values |
| --- | --- | --- |
| `name` | string, **required** | Agent identity used when spawning/referring to it. Custom names can override built-ins such as `default`, `worker`, and `explorer`. [O1] |
| `description` | string, **required** | Human-facing guidance for when Codex should use the agent. [O1] |
| `developer_instructions` | string, **required** | Core behavioral instructions. This is not documented as the entire instruction hierarchy; AGENTS.md and base/session instructions are separate inputs. [O1][O5] |
| `model` | string, optional | Model identifier. Availability depends on client/account/provider; docs do not define a portable closed catalog. A file value wins after spawn/default/parent resolution. [O1] |
| `model_reasoning_effort` | string, optional | Model/client-dependent values such as `low`, `medium`, `high`, `xhigh`, `max`, `ultra`; not a universal enum. [O1][O4] |
| `model_reasoning_summary` | string enum, optional | `auto`, `concise`, `detailed`, `none`. [O4] |
| `model_verbosity` | string enum, optional | `low`, `medium`, `high`. [O4] |
| `features.shell_tool` | boolean reduction, optional | Only setting supported keys to `false` is documented as a custom-agent capability reduction. `shell_tool` controls command execution tools. [O1][O4] |
| `features.apps` | boolean reduction, optional | `false` reduces app/connector integrations for the custom agent. [O1] |
| `features.plugins` | boolean reduction, optional | `false` reduces plugin availability for the custom agent. [O1] |
| `features.memories` | boolean reduction, optional | `false` reduces Memories for the custom agent. [O1] |
| `features.request_permissions_tool` | boolean reduction, optional | `false` reduces the built-in request-permissions tool. [O1] |
| `skills.config` / `[[skills.config]]` | array of objects, optional reduction | Each entry selects one skill by `path` or exact `name` and has an `enabled` boolean. General config can enable or disable, but current custom-agent role projection preserves disabling entries only; it is not general additive skill enablement. [O1][O4][S3] |
| `skills.bundled.enabled` | boolean reduction, optional | `false` disables bundled skills for the custom agent. [O1] |
| `skills.include_instructions` | boolean reduction, optional | `false` omits the automatic skills instruction block; this is not a sandbox or capability proof. [O1] |

**D:** `sandbox_mode`, `approval_policy`, `model_provider`, `mcp_servers`, and service tier do not override the parent when placed in a custom agent file. Custom agents inherit parent permissions, sandbox/approval settings, provider, and MCP servers. Instructions such as “do not edit files” are behavioral prose, not a separate read-only sandbox. [O1]

**S:** The pinned role projection agrees with the narrow override boundary: model/instruction fields, false-only enumerated features, and disabling skill settings survive projection; broad session settings are dropped. It still contains source-level `personality` and `service_tier` handling even though current documentation says service tier follows the root session, so those are not treated as documented portable fields. [S3]

### 2.3 Name authority and behavioral semantics

**D:** TOML `name` wins over filename as identity. The file is a bounded configuration layer for a spawned session, not a standalone security principal. Model/effort resolution is explicit spawn value, then `[agents]` defaults, then parent, after which explicit file values win; a file that changes only `model` preserves the already resolved effort, so incompatible effort may need explicit authoring. [O1]

**I:** Codex has no Claude-like arbitrary `tools` allowlist, no per-agent permission mode, no per-agent MCP server grant, and no documented lifecycle/display fields. Conversion can preserve identity/instructions/model-shaped metadata in narrow cases, but most Claude/Pi/Antigravity capability controls are unrepresentable as effective Codex controls. [O1][S3]

## 3. Pi common-extension profile

### 3.1 Why this profile is an intersection, not one native schema

**D/S:** Both reviewed providers consume Markdown files with frontmatter and a prompt body, but they are independent Pi extensions with different discovery, parsing, defaults, model resolution, and tool exposure. Nico's loader requires truthy `name` and `description`; Tintinweb treats every field as optional and falls back to filename for both type/name and description. Therefore the interoperable authored subset must be explicit rather than relying on either provider's defaults. [N1][N3][T1][T2]

**Product/profile note:** This repository's established common-Pi output uses four inputs — `name`, `description`, qualified `model`, and nonempty CSV `tools` — because that shape is deliberately interoperable. Those four are not all natively required by both providers. [N1][N3][T1]

**D/S/I:** Name case handling also diverges. Nico's pinned resolver matches canonical names, local names, and aliases exactly, and its `allowedAgents` documentation calls those canonical names case-sensitive. Tintinweb advertises case-insensitive agent-type resolution, with case-only ambiguity falling back to `general-purpose` or being refused under `fallbackSubagent: none`. Therefore a single exported spelling — preferably already lowercase and otherwise portable — is safer than relying on either provider's lookup tolerance; treating all Pi names as uniformly case-insensitive would be an overgeneralization. [N1][N3][T1]

### 3.2 File format, layout, and discovery

**D/S:** Nico discovers recursive Markdown agents from builtin/package/user/project tiers. Standard user and project locations are `~/.pi/agent/agents/**/*.md` and `.pi/agents/**/*.md`; project discovery also reads legacy `.agents/**/*.md`, with the project config directory winning same-runtime-name conflicts. Project trust can disable project contributions. Nested directories are significant only for organization/discovery, not for the declared canonical name. [N1][N3]

**D:** Tintinweb discovers immediate `.md` agents with priority `.pi/agents/`, then `.agents/agents/`, then `$PI_CODING_AGENT_DIR/agents/` (default `~/.pi/agent/agents/`), then package-declared paths. Project beats global, and `.pi/agents/` beats `.agents/agents/` for the same name. [T1]

**I:** Direct files in `.pi/agents/` are the safest common project location; direct files in `$PI_CODING_AGENT_DIR/agents/` are the safest common user location. `.agents/agents/` is a shared project read location for these two providers, not evidence that Claude, Codex, or Antigravity natively share the same Pi semantics. [N1][T1]

**S:** Nico uses a custom scalar/block frontmatter parser rather than a complete YAML implementation; comma/newline block-list forms are the reliable simple-list subset. Tintinweb uses Pi's frontmatter parsing and then performs its own coercions. Consequently a generic YAML dump is not a verified portable encoding even when both files look like YAML. [N4][T2]

### 3.3 Provider field inventories

#### Common/interoperable core

| Capability/key | Nico | Tintinweb | Common-profile conclusion |
| --- | --- | --- | --- |
| `name` | Required non-empty in loader; optional `package` can namespace runtime identity | Optional; declared value wins, filename fallback; colon rejected | Declare explicit nonblank portable name. Do not rely on filename fallback. [N3][T1][T2] |
| `description` | Required non-empty in loader | Optional; defaults to name/filename | Always declare it. [N3][T1][T2] |
| `model` | Optional; provider-qualified/bare resolution with strict provider behavior in documented paths | Optional; tolerant/fuzzy resolution with cross-provider fallback | A qualified `provider/model-id` is portable text, but resolution/fallback is not identical. [N2][T1] |
| `tools` | Strict child allowlist when present; omission means normal builtins; empty means none | Built-in selection plus extension/MCP selectors; extension loading is separately controlled | Nonempty CSV of mutually supported built-ins is the conservative common form; it is not a uniform security boundary. [N1][T1] |
| `thinking` | String level or false-like handling; suffix on `model` can win | Level vocabulary `off`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max`, clamped by Pi/model | Overlapping key and ordinary levels exist, but precedence/availability differ. [N1][N2][T1] |
| Prompt body | Trimmed custom-parser body | Trimmed Markdown body | Body text is transferable, surrounding prompt assembly is not. [N4][T2] |

#### Nico documented/source-recognized inventory

Nico's current documentation gives detailed semantics for the central fields, while the pinned serializer/source establishes the semantically recognized-key inventory. Required native file keys are `name` and `description`; all others are optional unless a feature-specific validation says otherwise. Simple-scalar list fields accept comma-separated or newline block-list forms. “Recognized” is important: the loader also preserves unknown frontmatter keys as extra fields in some management paths, but those keys acquire no documented agent semantics and are not part of the portable schema. [N1][N3][N4][N5]

Unless a row cites another source, the type/default evidence is the pinned documentation, loader, serializer, and nested types at [N1][N3][N5][N6][N7]. “List-form” means the documented comma-separated or newline block-list subset accepted by Nico's custom parser.

| Field | Required? | Type/form | Default behavior when omitted |
| --- | --- | --- | --- |
| `name` | **Yes** | nonempty string | No fallback; a file without it is not loaded as an agent. |
| `package` | No | package identifier string | No package namespace; runtime name is just `name`. |
| `description` | **Yes** | nonempty string | No fallback; a file without it is not loaded as an agent. |
| `advertise` | No | boolean scalar (`true`/`false`) | `false`; not included in parent-prompt advertisement. |
| `alias` | No | list-form alias string/list | No aliases. Compatibility spelling for `aliases`. |
| `aliases` | No | list-form string list | No aliases. |
| `tools` | No | list-form tool names/selectors | Child receives Pi's normal built-in tools; explicit empty list means no tools, while a nonempty list is an allowlist. |
| `excludeTools` | No | list-form tool names | No additional denylist. |
| `allowNestedSubagents` | No | boolean scalar (`true`/`false`) | No new nesting grant from this agent; inherited ceilings still apply. |
| `allowedAgents` | No | list-form canonical agent names | No additional descendant restriction when nesting is otherwise granted; explicit empty list denies all descendants. |
| `model` | No | model string, optionally carrying a thinking suffix | No agent pin; model follows normal frontmatter/override/default/parent resolution. |
| `fast` | No | boolean scalar (`true`/`false`) | `false`; no fast OpenAI service-tier request. [N2] |
| `thinking` | No | thinking-level string or literal `false` | No agent pin; override/default/bundled model resolution applies. [N2] |
| `systemPromptMode` | No | `replace` or `append` | `replace` for ordinary custom agents; the special `delegate` default is `append`. |
| `inheritProjectContext` | No | boolean scalar (`true`/`false`) | `false` for ordinary custom agents; bundled definitions can explicitly opt in and `delegate` defaults differently. |
| `inheritGlobalContext` | No | boolean scalar (`true`/`false`) | `false`, unless `subagents.defaultInheritGlobalContext` supplies a broader default. |
| `inheritSkills` | No | boolean scalar (`true`/`false`) | `false`; no inherited skills catalog. |
| `defaultContext` | No | `fresh` or `fork` | No agent-defined launch-context preference. |
| `async` | No | boolean scalar (`true`/`false`) | No agent pin; explicit launch values and top-level async policy decide. |
| `timeoutMs` | No | positive integer milliseconds | No agent-defined run deadline; documented foreground fallback is 30 minutes when neither call nor agent supplies one. |
| `toolTimeoutMs` | No | positive integer milliseconds, maximum 2,147,483,647 | No agent-defined hard per-tool deadline; global/default and known-fast-tool fallback rules apply. |
| `acceptance` | No | scalar level or YAML/JSON object | Automatic lightweight acceptance inference unless overridden. |
| `acceptanceRole` | No | `read-only` or `writer` | No role hint; automatic acceptance uses lightweight attestation. |
| `skill` | No | list-form skill names | Compatibility singular for `skills`; no selected skills. |
| `skills` | No | list-form skill names | No explicitly preloaded/selected skills; `inheritSkills` separately controls inherited catalog visibility. |
| `skillPath` | No | list-form paths/directories | No invocation-private skill search locations. |
| `extensions` | No | list-form extension paths/names; presence and emptiness are significant | Omitted preserves ambient extension behavior for background children; foreground children do not load ambient extensions. Explicit empty means none. |
| `subagentOnlyExtensions` | No | list-form extension paths | No agent-defined child-only extensions; global defaults may still apply. |
| `mutationTools` | No | list-form extension tool names | No additional diagnostic mutation-tool names. |
| `machine` | No | machine/placement string | No machine-placement override; the selected runner type determines the local execution mode. |
| `launcher` | No | launcher-name string | No wrapper command. |
| `output` | No | output-file path string | No agent-defined default output file. |
| `outputMode` | No | `inline` or `file-only` | Not stated as a closed default in the current agent documentation; runtime/output configuration decides. |
| `outputSchema` | No | JSON Schema object encoded as JSON | No structured-output schema. |
| `defaultReads` | No | list-form file paths | No files are pre-read by agent default. |
| `defaultProgress` | No | boolean scalar; source treats exactly `true` as true | `false`; no `progress.md` maintenance default. |
| `interactive` | No | boolean scalar; source treats exactly `true` as true | `false`; parsed for compatibility but not currently enforced either way. |
| `maxSubagentDepth` | No | nonnegative integer | No agent-specific tightening; inherited/runtime depth policy applies. |
| `toolBudget` | No | JSON object | No agent-specific tool budget. Nested shape below. |
| `permission` | No | YAML permission-rule object | No agent-specific permission rules. Mutually exclusive with `permissions`. |
| `permissions` | No | YAML permission-rule object | No agent-specific permission rules. Mutually exclusive with `permission`. |
| `memory` | No | YAML object | No persistent role memory. Nested shape below. |
| `runner` | No | YAML object union | Native Pi runner behavior; no external CLI/job runner. Nested shape below. |

Nested/object values documented or pinned in source:

| Top-level key | Nested shape at the pinned revision |
| --- | --- |
| `memory` | Object with `scope` (`project` or `user`) and string `path`. [N1][N3] |
| `runner` | Closed union: `{type: "pi"}`; `external-cli` with required `command` plus optional `adapter` (`codex-exec`, `codex-exec-writer`, `claude-code`, `claude-code-writer`, `cursor-agent`, or `cursor-agent-writer`), `args`, `promptDelivery: "stdin"`, and false-only `capabilities` entries (`steer`, `resume`, `structuredOutput`, `toolEvents`, `supervisor`, `forkContext`, `extensionBindings`); or `external-job` with required `provider` and optional object `options`. [N3][N6] |
| `permission` / `permissions` | Object mapping tool names to `allow`, `ask`, or `deny`; the two spellings are mutually exclusive, `bash` is unsupported there, and reserved child-coordination tools cannot be gated. [N3][N7] |
| `toolBudget` | JSON object with required numeric `hard`, optional numeric `soft`, and optional `block` as a string array or `"*"`. [N3][N6] |
| `acceptance` | Scalar acceptance level or object form. Object keys include `level`, `report`, `preserveStagedIndex`, `criteria`, `evidence`, `verify`, `review`, `stopRules`, and `reason`; nested gate/command/evidence schemas are feature-specific rather than portable Pi-core fields. [N1][N6] |
| `outputSchema` | Arbitrary JSON Schema object, so there is no fixed nested field inventory beyond JSON Schema itself. [N3] |

Notable documented semantics: `extensions` omission, empty list, and explicit list are distinct; `tools` present is a strict allowlist; `mcp:` entries select direct MCP tools; nested-agent permission still requires a separate nesting grant; `memory` is a map-like scope/path feature using project or user agent-memory namespaces; `interactive` is parsed for compatibility but not currently enforced. [N1][N3]

#### Tintinweb documented inventory

**D:** Tintinweb explicitly says all fields are optional. Its documented frontmatter inventory is: [T1]

| Field | Default / meaning |
| --- | --- |
| `description` | Defaults to filename/type; shown in listings. |
| `name` | Defaults to filename; declared value is the dispatch identity/`subagent_type`; colon-containing values are skipped. |
| `display_name` | Cosmetic UI label, independent of identity. |
| `color` | Badge color; supports Claude color names, quoted hex, and additional aliases. |
| `tools` | Defaults to all seven built-ins; accepts built-ins/Claude spellings, `*`/`all`, `none`, `ext:` selectors, and `mcp__` entries. |
| `extensions` | Default `true`; boolean or explicit list controlling extension loading. |
| `exclude_extensions` | Extension denylist applied after `extensions`. |
| `skills` | `true` inherits parent skills, `false` none, list preloads only listed skills. |
| `memory` | `project`, `local`, or `user` persistent-memory scope. |
| `disallowed_tools` / `disallowedTools` | Tool denylist; Claude spelling accepted. |
| `isolation` | `worktree`, or `off`/`none`/`no`/`false` to refuse worktree isolation; frontmatter generally authoritative. |
| `model` | Parent-inherited by default; tolerant provider/model resolution with documented fallback. |
| `thinking` | Parent-inherited by default; documented levels depend on Pi/model. |
| `max_turns` | `0`/omitted unlimited; otherwise graceful turn cap. |
| `persist_session` | Overrides persistent-session default in either direction. |
| `output_transcript` | Controls `.output` transcript writing independently of session persistence. |
| `cache_retention` | `short`, `long`, or `none` prompt-cache tier. |
| `session_dir` | Optional session directory for persisted sessions. |
| `allowed_subagents` | Nested Agent privilege boundary: omitted/empty/none/false means none, `all`/`*`/true means any enabled agent, or a list. |
| `prompt_mode` | `replace` (default) or `append` parent prompt/context. |
| `inherit_context` | Fork parent conversation when true. |
| `run_in_background` | Pin background/foreground when present. |
| `isolated` | Hermetic built-ins-only mode: forces no extensions/skills and drops `ext:` selectors. |
| `enabled` | `false` disables/hides the agent. |

### 3.4 Pi behavioral semantics relevant to conversion

**D/I:** The same `tools` text is not the same effective capability boundary. Nico documents a strict child allowlist once present, while Tintinweb separates extension loading from tool surfacing and can still expose ambient extension tools unless extension settings/isolation narrow them. Neither common `model` nor `thinking` guarantees identical resolution because Nico and Tintinweb use different strictness/fallback rules. A common conversion should therefore preserve these as declared intent and report provider-dependent authority rather than claim identical enforcement. [N1][N2][T1]

## 4. Antigravity profile

### 4.1 File format, layout, and discovery

**D:** Antigravity custom agents are Markdown `.md` files with YAML frontmatter and a Markdown system-prompt body. Standard forms are flat `agents/<name>.md` and nested `agents/<name>/agent.md`; scanning is one level deep and does not descend farther unless a discovery manifest names the item. [A1][A2]

**D:** Workspace custom agents live under `.agents/agents/`; personal/global agents live under `~/.gemini/config/agents/` (`%USERPROFILE%\.gemini\config\` on Windows); plugins can bundle `agents/`; `.agents/agents.json` and `~/.gemini/config/agents.json` can register agents outside the standard folders or deeper nesting. Antigravity checks the workspace folder and parents up to the repository root, not just one project root, and same-name custom agents resolve by documented customization priority. Repository executable customizations can remain blocked until workspace trust requirements are satisfied. [A1][A2][A4]

### 4.2 Complete documented frontmatter inventory

**D:** Current custom-subagent documentation provides the core table; plugin documentation adds inheritance controls; the changelog documents `hidden` but does not define its type/default/semantics in the current schema table. [A1][A3][A7]

| Field | Type / requiredness / default | Documented behavior and qualifications |
| --- | --- | --- |
| `name` | string, **required** | Unique custom-agent identifier. Plugin docs call it lowercase kebab-case; the core custom-agent table does not state the same constraint. [A1][A3] |
| `description` | string, **required** | Used by the planner to decide delegation and by UI/CLI descriptions. [A1][A3] |
| `tools` | `string[]`, default shown as `[]` | Explicit permitted-tool list; examples include `read_file`, `edit_file`, `write_file`, `run_command`, `search_web`, `send_message`. Plugin docs describe omitted tools as all tools and say `send_message` is always included. Core docs qualify this through default components: with `excludeDefaultComponents: true`, omitted default tools and auto-provisioned `send_message` are excluded. [A1][A3] |
| `excludeDefaultComponents` | boolean, default `false` | `true` omits default system-prompt sections and default tools so only the Markdown body and explicit `tools` apply; include `send_message` explicitly when a subagent must reply to its parent. [A1] |
| `mainAgent` | boolean, default `true` | Allows selection as primary session agent in App/UI, `/agents`, or `agy --agent <name>`. [A1][A3] |
| `subagent` | boolean, default `true` | Allows the primary agent to invoke it through `invoke_subagent`. [A1][A3] |
| `model` | string, default `inherit` | Model tier. Core page lists `inherit`, `flash`, `pro`; plugin page lists `inherit`, `flash_lite`, `flash`, `pro`. Current changelog also refers to subagents pinned to custom models, so the documented tables are not a stable closed enum. [A1][A3][A7] |
| `commandExecutionPolicy` | string, default `sandbox` | Shell-command auto-execution policy with values `off`, `auto`, `eager`, `sandbox`. Official docs do not define each value's exact approval boundary in the agent schema. [A1] |
| `mcpServers` | `object[]`, default `[]` | Custom MCP servers configured for this subagent. The object schema is not specified on the agent page. [A1] |
| `skills` | `string[]`, default `[]` | Paths to skill customizations this agent depends on. Relative paths resolve from the directory containing the agent file; `//` resolves from repository/workspace root; `/` is absolute. [A1][A3] |
| `plugins` | `string[]`, default `[]` | Dependency paths to plugin customizations, using the same path rules. [A1] |
| `rules` | `string[]`, default `[]` | Dependency paths to rule customizations, using the same path rules. [A1] |
| `agents` | `string[]`, default `[]` | Dependency paths to other agent customizations, using the same path rules. [A1] |
| `hooks` | `string[]`, default `[]` | Dependency paths to hook customizations, using the same path rules. This is a dependency reference, not documented as Claude-style inline lifecycle-hook configuration. [A1] |
| `inheritMcp` | boolean, default `true` in plugin docs | Controls inheritance of workspace MCP servers. [A3] |
| `inheritCustomizations` | boolean, default `true` in plugin/docs changelog | Controls whether the agent adopts ambient skills, rules, plugins, subagents, and — per the CLI changelog — MCP servers; plugin docs describe skills/rules/hooks inheritance. Exact current kind coverage is inconsistently worded. [A3][A7] |
| `hidden` | **U** | CLI v1.1.6 changelog says Markdown agents support this field, but current schema docs do not define its type, default, or behavior. Include only as a documentation-uncertain key. [A7] |

**D:** By default Antigravity appends standard system-prompt sections after custom Markdown sections. `excludeDefaultComponents: true` opts out. Subagents inherit parent safety configuration: allowed terminal command prefixes, file read/write directory scopes, and sandbox settings; approval requests bubble to the user UI. Workspace choice (`inherit`, isolated git worktree `branch`, or `share`) is documented as invocation behavior, not as a current custom-agent frontmatter field. [A1][A5]

### 4.3 Name authority and behavioral semantics

**D/U:** `name` is required and described as the unique identifier, and CLI guidance tells users to create a directory matching the agent name. However, the current official schema/discovery docs do not explicitly say which wins when `<name>.md` or `<name>/agent.md` contains a different frontmatter `name`, nor whether both layout target and declared identity participate in collision detection. A changelog fix says plugin details list loaded agents “by name instead of by its `agents/` folder name,” but that is not a complete general mismatch rule. Treat mismatches as unsafe/unsupported for conversion rather than assuming filename fallback. [A1][A2][A4][A7]

**D/I:** `tools` is the closest Antigravity equivalent to Claude's allowlist, but the tool namespace is different and migration is lossy/coarse. Google's own Claude migration documentation maps `Read`/`Glob`/`Grep` to `read_file`, `Edit`/`MultiEdit` to `edit_file`, `Write` to `write_file`, `Bash` to `run_command` plus `manage_task`, and `WebSearch`/`WebFetch` to `search_web`; it drops Claude `model` and `color` and sets `subagent: true`, `mainAgent: false` for imported subagents. The docs also warn that an unmapped or misspelled Antigravity tool name can hang a subagent process. [A1][A6]

## 5. Cross-profile conversion matrix

Cells name the closest native field. **“no equivalent”** means no documented agent-definition field with that semantic capability in the reviewed baseline; it does not mean the harness lacks a session-level setting. “partial” means conversion requires explicit loss/semantic review. Citations after the capability label are the positive inventory evidence for the whole row; “no equivalent” is a bounded absence in those reviewed inventories, not a claim about every session-level setting.

| Semantic capability | Claude | Codex | Pi common profile | Antigravity |
| --- | --- | --- | --- | --- |
| Behavioral instruction payload [C1][O1][N1][T1][A1] | Markdown body | `developer_instructions` | Markdown body | Markdown body |
| Invocation identity [C1][O1][N1][T1][A1] | `name` | `name` | `name` | `name` |
| Delegation/use guidance [C1][O1][N1][T1][A1] | `description` | `description` | `description` | `description` |
| Filename fallback identity [C1][O1][T1][T2][A1] | no equivalent for normal files | no equivalent | partial: Tintinweb `name` fallback only; not common | unclear; no safe equivalent |
| Directory/layout identity authority [C1][O1][N1][T1][A1][A2] | no authority; recursive subdirectories are organizational | no documented directory-name authority | Nico nested directories are organizational; Tintinweb documented common roots use direct files | flat `<name>.md` or nested `<name>/agent.md` layout is prescribed, but declared-name versus directory-name mismatch resolution is undocumented |
| Namespaced/package identity [C1][O1][N1][A3] | plugin-scoped identifier, not a normal-file field | no equivalent | Nico `package`; no common equivalent | plugin naming context, not a documented agent field |
| Model selection [C1][O1][N2][T1][A1] | `model` | `model` | `model` | `model` |
| Reasoning effort [C1][O1][N2][T1][A1] | `effort` | `model_reasoning_effort` | `thinking` | no equivalent |
| Reasoning summary [C1][O1][N1][T1][A1] | no equivalent | `model_reasoning_summary` | no equivalent | no equivalent |
| Output verbosity [C1][O1][N1][T1][A1] | no equivalent | `model_verbosity` | no equivalent | no equivalent |
| Explicit tool allowlist [C1][O1][N1][T1][A1] | `tools` | no equivalent | `tools` | `tools` |
| Explicit tool denylist [C1][O1][N1][T1][A1] | `disallowedTools` | no general equivalent | partial/provider-specific: Nico `excludeTools`, Tintinweb `disallowed_tools` | no equivalent |
| Capability reduction without tool names [C1][O1][N1][T1][A1] | partial through `disallowedTools` | false-only `features.*` keys | partial/provider-specific | partial through `excludeDefaultComponents` and `tools` |
| Shell-command approval/auto-execution policy [C1][O1][N1][T1][A1] | `permissionMode` (broader conditional permission mode) | no equivalent (parent approval authoritative) | no common equivalent | `commandExecutionPolicy` |
| General permission mode [C1][O1][N1][T1][A1] | `permissionMode` | no equivalent | no equivalent | no equivalent |
| Sandbox authority [C1][O1][N1][T1][A1][A5] | no dedicated sandbox field | no equivalent; parent-only | no common equivalent | no dedicated agent sandbox field; inherits parent |
| Git-worktree/file isolation [C1][O1][T1][A1] | `isolation` | no equivalent | partial/provider-specific: Tintinweb `isolation` | invocation workspace option, no documented frontmatter equivalent |
| MCP inheritance/reference/custom servers [C1][O1][N1][T1][A1][A3] | `mcpServers` | no equivalent; parent MCP only | provider/extension-specific selectors, no common key | `mcpServers`, `inheritMcp` |
| Skill preloading/dependency [C1][O1][N1][T1][A1] | `skills` | no additive equivalent | partial/provider-specific `skills` | `skills` |
| Skill exclusion [C1][O1][N1][T1][A1] | partial: remove `Skill` tool | `skills.config`, `skills.bundled.enabled`, `skills.include_instructions` reductions | partial/provider-specific | `inheritCustomizations` / `excludeDefaultComponents` partial |
| Rules/context inheritance control [C1][O1][N1][T1][A1][A3] | `omitClaudeMd` | no per-agent documented control | Nico `inheritProjectContext`/`inheritGlobalContext`/`systemPromptMode`; Tintinweb `prompt_mode`/`inherit_context` | `excludeDefaultComponents`, `inheritCustomizations` |
| Extension loading control [C1][O1][N1][T1][A1] | no equivalent | no equivalent | provider-specific `extensions` keys; not common | `plugins` dependency/`inheritCustomizations` partial |
| Lifecycle hooks [C1][O1][N1][T1][A1] | `hooks` inline configuration | no equivalent in standalone custom agent schema | no common equivalent | `hooks` dependency paths only |
| Persistent memory [C1][O1][N1][T1][A1] | `memory` | `features.memories=false` reduction only | partial/provider-specific `memory` | no equivalent |
| Foreground/background preference [C1][O1][N1][T1][A1] | `background` | no equivalent | partial: Nico `async`, Tintinweb `run_in_background` | implicit by invocation; no general equivalent |
| Main-session selectable agent [C1][O1][N1][T1][A1] | no dedicated boolean field; valid agents can be selected with `--agent` | no equivalent | no equivalent | `mainAgent` |
| Subagent-invokable exposure [C1][O1][N1][T1][A1] | no dedicated boolean field; exposure is implicit in a valid definition | no dedicated boolean field; exposure is implicit in a valid definition | no dedicated boolean field; exposure is implicit in a valid definition | `subagent` |
| Initial user prompt [C1][O1][N1][T1][A1] | `initialPrompt` | no equivalent | no common equivalent | no equivalent |
| Maximum turns [C1][O1][N1][T1][A1] | `maxTurns` | no equivalent | partial/provider-specific: Tintinweb `max_turns`; Nico uses timeout/run controls | no equivalent |
| Runtime timeout [C1][O1][N1][T1][A1] | no exact equivalent | no equivalent | Nico `timeoutMs`, `toolTimeoutMs` | no equivalent |
| Auto-compaction/context window [C1][O1][N1][T1][A1] | `autoCompactWindow` | no equivalent | no equivalent | no equivalent |
| Prompt-cache lifetime/tier [C1][O1][N1][T1][A1] | `experimental.cacheTtl` | no equivalent | Tintinweb `cache_retention` | no equivalent |
| Nested-agent permission/list [C1][O1][N1][T1][A1] | partial: control the spawning agent's `Agent` tool through `tools`/`disallowedTools`; no dedicated descendant allowlist field | no documented equivalent | Nico `allowNestedSubagents`/`allowedAgents`; Tintinweb `allowed_subagents` | no documented permission-list equivalent; `agents` is only a dependency path list |
| Output file/schema/progress [C1][O1][N1][T1][A1] | no equivalent | no equivalent | Nico `output`, `outputMode`, `outputSchema`, `defaultReads`, `defaultProgress` | no equivalent |
| Session/transcript persistence [C1][O1][N1][T1][A1] | no dedicated definition-file field | no equivalent | Tintinweb `persist_session`, `output_transcript`, `session_dir` | no equivalent |
| Display color [C1][O1][N1][T1][A1] | `color` | no equivalent | Tintinweb `color` | no equivalent |
| UI visibility/enabledness [C1][O1][N1][T1][A1][A7] | no equivalent | no equivalent | Tintinweb `enabled`, `display_name`; Nico `advertise` partial | `hidden` uncertain, `mainAgent`/`subagent` partial |
| Acceptance/verification contract [C1][O1][N1][T1][A1] | no equivalent | no equivalent | Nico `acceptance`, `acceptanceRole`, `toolBudget` | no equivalent |
| External runner/machine placement [C1][O1][N1][T1][A1] | no equivalent | no equivalent | Nico `runner`, `machine`, `launcher` | no equivalent |

## 6. Conversion-relevant asymmetries

1. **Instruction authority is not equivalent.** Claude and Antigravity Markdown bodies become system prompts with harness-specific surrounding components; Codex `developer_instructions` is a bounded layer alongside parent/base/project instructions; Pi providers assemble/fork prompts differently. Text can move, authority cannot be assumed. [C1][O1][N1][T1][A1]
2. **Codex is intentionally narrow.** It inherits parent sandbox, approval, provider, and MCP servers and has no arbitrary per-agent tool allowlist. Most capability conversion into Codex must become prose, a false-only feature reduction, or an explicit unsupported diagnostic. [O1][S3]
3. **Pi is not one schema.** The common profile is an intersection of two extension providers. Even apparently shared keys (`model`, `tools`, `thinking`, `skills`, `memory`, `extensions`) differ in defaults, fallback, parser coercion, or enforcement. [N1][N2][T1]
4. **Antigravity is broader than the repository's current implementation model.** Current docs include model, execution policy, MCP, dependencies, exposure flags, and default-component exclusion. Treating Antigravity as only `name/description/tools/mainAgent` loses documented native behavior. [A1][A3]
5. **Claude and Antigravity tool names do not map one-to-one.** Google's own migration uses coarse groups and drops fields. For example Claude `Read`/`Glob`/`Grep` collapse to Antigravity `read_file`, while Claude `Bash` becomes both `run_command` and `manage_task`; reverse conversion cannot recover the original distinctions. [A6]
6. **Skill semantics point in opposite directions.** Claude `skills` preloads/adds content; Codex skill settings are reduction-oriented; Pi providers mix inheritance and preload models; Antigravity `skills` is a dependency path list. Same key spelling does not imply same closure or access semantics. [C1][O1][N1][T1][A1]
7. **Hooks are not portable as one field.** Claude supports inline lifecycle hook configuration; Antigravity documents dependency paths to hook customizations; Codex and common Pi have no equivalent standalone-agent hook field. [C1][A1][O1]
8. **Filesystem isolation is split between definition and invocation.** Claude has `isolation: worktree`; Tintinweb has a provider-specific `isolation`; Antigravity documents workspace isolation as an invocation option rather than current frontmatter; Codex has none. [C1][T1][A1][O1]

## 7. Explicit unknowns

Official documentation reviewed here does **not** answer the following; do not fill these gaps with invented conversion defaults:

1. **Antigravity name mismatch:** complete declared-name versus filename/directory-name precedence and collision behavior for ordinary flat/nested agents. [A1][A2]
2. **Antigravity `hidden`:** type, default, current validity, and behavior; it appears in the CLI changelog but not the current schema table. [A7]
3. **Antigravity exact value semantics:** precise per-value approval behavior of `commandExecutionPolicy` (`off`, `auto`, `eager`, `sandbox`), exact closed `model` catalog/custom-model grammar, complete valid built-in tool catalog, and the object schema of agent-level `mcpServers`. [A1]
4. **Name case outside Pi:** the reviewed Claude, Codex, and Antigravity documentation does not define general agent-name case sensitivity, case folding, or case-only collision behavior. Only the Pi provider split is established here, so conversion should preserve one exact spelling rather than assume universal case-insensitivity. [C1][O1][A1][N3][T1]
5. **Antigravity list-edge behavior:** whether omitted `tools`, explicit empty `tools: []`, and omitted/default components are distinguishable in every surface/version, especially alongside `excludeDefaultComponents`. [A1][A3]
6. **Antigravity version floor:** the live docs and changelog do not constitute a minimum-version compatibility matrix across App, CLI, IDE extensions, and Antigravity IDE. [A7]
7. **Codex discovery lifecycle:** official docs do not specify recursive file discovery, exact extension casing, duplicate ordering, hot reload/deletion behavior, minimum release for the current standalone schema, project standalone-agent behavior in an untrusted tree, or whether an agent-only `.codex/` directory with no config file creates a load layer. Source pin evidence covers some parser/discovery facts only. [O1][S1][S2]
8. **Codex malformed/unknown TOML behavior:** released-client behavior for every unknown nested/flattened key and coercion failure is not fully specified. Recognized session keys can still be ineffective in role application. [O1][S3]
9. **Pi universal schema:** no single official Pi-wide subagent frontmatter contract exists across the extension ecosystem. The two-provider inventory is not evidence for other Pi agent packages. [P0][N1][T1]
10. **Pi complete type/default table for Nico:** current Nico docs explain many fields but do not present one closed type/default matrix for every serializer-recognized key; some inventory completeness comes from pinned source. [N1][N5]
11. **All profiles:** exact effective tools, model availability, account/provider substitution, managed policy, trust state, live MCP availability, and runtime permission outcomes require exact-environment runtime evidence and cannot be inferred from static files. [C1][O1][N1][T1][A1]

## Sources

All live documentation was retrieved 2026-12-20 UTC. Pinned GitHub links use the revisions stated above.

### Claude

- **[C1]** Anthropic, [Create custom subagents](https://code.claude.com/docs/en/sub-agents.md): format, roots, precedence, complete frontmatter table, model/effort/tools/permissions/MCP/skills/memory/hooks/isolation behavior.
- **[C2]** Anthropic, [Explore the .claude directory](https://code.claude.com/docs/en/claude-directory.md): personal tree and file-category context.
- **[C3]** Anthropic, [Environment variables](https://code.claude.com/docs/en/env-vars.md): `CLAUDE_CONFIG_DIR` and environment override context.

### Codex

- **[O1]** OpenAI, [Subagents](https://learn.chatgpt.com/docs/agent-configuration/subagents.md): standalone TOML roots, required fields, model resolution, inheritance, supported reductions, non-overridden session settings.
- **[O2]** OpenAI, [Config basics](https://learn.chatgpt.com/docs/config-file/config-basic.md): configuration precedence and project trust.
- **[O3]** OpenAI, [Advanced config](https://learn.chatgpt.com/docs/config-file/config-advanced.md): `CODEX_HOME`, project config discovery/root markers, legacy role pointer.
- **[O4]** OpenAI, [Configuration Reference](https://learn.chatgpt.com/docs/config-file/config-reference.md): model value documentation, skills settings, `[agents]` global and `<name>` config-bound entries.
- **[O5]** OpenAI, [Custom instructions with AGENTS.md](https://learn.chatgpt.com/docs/agent-configuration/agents-md.md): instruction-file discovery distinct from custom agents.
- **[S1]** OpenAI Codex source, [`agent-roles/src/discovery.rs` at `ad29dc197acc3e38c27f01969b6826214825e188`](https://github.com/openai/codex/blob/ad29dc197acc3e38c27f01969b6826214825e188/codex-rs/agent-roles/src/discovery.rs): recursive exact-`toml` collection and sorting.
- **[S2]** OpenAI Codex source, [`agent-roles/src/loader.rs` at the same pin](https://github.com/openai/codex/blob/ad29dc197acc3e38c27f01969b6826214825e188/codex-rs/agent-roles/src/loader.rs): declaration/discovery loading behavior.
- **[S3]** OpenAI Codex source, [`core/src/agent/role.rs` at the same pin](https://github.com/openai/codex/blob/ad29dc197acc3e38c27f01969b6826214825e188/codex-rs/core/src/agent/role.rs): bounded role projection and false-only capability reductions.

### Pi

- **[P0]** Pi documentation, [Extensions](https://docs.pi.dev/latest/extensions): Pi extension mechanism and trust warning; not a universal subagent schema.
- **[N0]** npm, [`pi-subagents` latest metadata](https://registry.npmjs.org/pi-subagents/latest): version/gitHead baseline.
- **[N1]** nicobailon/pi-subagents, [`docs/agents.md` at `f8248a7d0851df3dec8313764bd0be89d261003d`](https://github.com/nicobailon/pi-subagents/blob/f8248a7d0851df3dec8313764bd0be89d261003d/docs/agents.md): roots, discovery, prompt assembly, frontmatter notes, tools/extensions/skills/memory semantics.
- **[N2]** nicobailon/pi-subagents, [`docs/models.md` at the same pin](https://github.com/nicobailon/pi-subagents/blob/f8248a7d0851df3dec8313764bd0be89d261003d/docs/models.md): model/thinking precedence and resolution.
- **[N3]** nicobailon/pi-subagents, [`src/agents/agents.ts` at the same pin](https://github.com/nicobailon/pi-subagents/blob/f8248a7d0851df3dec8313764bd0be89d261003d/src/agents/agents.ts): loader requirements and field parsing.
- **[N4]** nicobailon/pi-subagents, [`src/agents/frontmatter.ts` at the same pin](https://github.com/nicobailon/pi-subagents/blob/f8248a7d0851df3dec8313764bd0be89d261003d/src/agents/frontmatter.ts): custom frontmatter/list parser.
- **[N5]** nicobailon/pi-subagents, [`src/agents/agent-serializer.ts` at the same pin](https://github.com/nicobailon/pi-subagents/blob/f8248a7d0851df3dec8313764bd0be89d261003d/src/agents/agent-serializer.ts): recognized-key inventory.
- **[N6]** nicobailon/pi-subagents, [`src/shared/types.ts` at the same pin](https://github.com/nicobailon/pi-subagents/blob/f8248a7d0851df3dec8313764bd0be89d261003d/src/shared/types.ts): pinned nested type shapes for runners, acceptance, and tool budgets.
- **[N7]** nicobailon/pi-subagents, [`src/runs/shared/permissions.ts` at the same pin](https://github.com/nicobailon/pi-subagents/blob/f8248a7d0851df3dec8313764bd0be89d261003d/src/runs/shared/permissions.ts): pinned permission-rule map values and exclusions.
- **[T0]** npm, [`@tintinweb/pi-subagents` latest metadata](https://registry.npmjs.org/%40tintinweb%2Fpi-subagents/latest): version/gitHead baseline.
- **[T1]** tintinweb/pi-subagents, [`README.md` at `932d68939b89f6c2a2fa05b1e3d880870aa51fc7`](https://github.com/tintinweb/pi-subagents/blob/932d68939b89f6c2a2fa05b1e3d880870aa51fc7/README.md): discovery, complete documented field table, tools/extensions/model/memory/nesting semantics.
- **[T2]** tintinweb/pi-subagents, [`src/custom-agents.ts` at the same pin](https://github.com/tintinweb/pi-subagents/blob/932d68939b89f6c2a2fa05b1e3d880870aa51fc7/src/custom-agents.ts): filename fallback and parser behavior.

### Antigravity

- **[A1]** Google Antigravity, [Custom subagents](https://antigravity.google/docs/subagents.md): locations, layouts, core frontmatter table, prompt body, inheritance, lifecycle.
- **[A2]** Google Antigravity, [Customization discovery](https://antigravity.google/docs/customization-discovery.md): workspace/parent traversal, one-level scan, manifests, trust and precedence.
- **[A3]** Google Antigravity, [Build plugins](https://antigravity.google/docs/build-plugins.md): plugin agent layout, exposure flags, model enumeration variant, inheritance controls.
- **[A4]** Google Antigravity, [Agents command](https://antigravity.google/docs/cli/commands/agents.md): CLI scanning and creation guidance.
- **[A5]** Google Antigravity, [Terminal sandbox](https://antigravity.google/docs/sandbox.md): sandbox/permission inheritance context.
- **[A6]** Google Antigravity, [Migrate from Claude Code](https://antigravity.google/docs/migration/claude-code.md): official Claude-to-Antigravity field/tool migration behavior.
- **[A7]** Google Antigravity, [Changelog](https://antigravity.google/docs/changelog.md): documentation baseline, rollout caveat, `hidden`, dependency/inheritance and model-related change history.
