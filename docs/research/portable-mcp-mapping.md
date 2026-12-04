> **Historical design record** — this document may not describe
> current behavior. See [README.md](../README.md) and
> [docs/guides/](guides/) for current guidance.

# Native MCP mappings to Agent Plugins 1.0.0

Research for [Verify the portable MCP mapping matrix for Claude, Codex, Pi, and Antigravity](https://github.com/louiss0/agent_resource/issues/149). This is a static comparison of configuration contracts. No MCP servers or credential helpers were run, no MCP endpoints were contacted, and no credentials or authentication state were accessed.

**Boundary:** Agent Plugins 1.0.0 governs the generated package and its configuration prompts. This matrix is evidence for migrating a native source, not a restriction on which conforming values may be generated from scratch. Portable-client support is a separate compatibility and cutover question.

## Scope and classifications

The source is one selected native registration from the four existing [Agent Resource MCP profiles][Profiles]: Claude Code project `.mcp.json` or user/local `~/.claude.json`; Codex `[mcp_servers.<name>]` in `config.toml`; built-in Pi `mcp.json`; or Antigravity CLI `mcp_config.json`. The [repository field matrices][Fields] establish what Agent Resource recognizes, not what a vendor executes. Vendor-documented fields outside those matrices are identified separately. This does not cover Claude Desktop, third-party Pi adapters, Gemini CLI, or vendor-native plugin formats. [Claude], [Codex], [Pi], [AG CLI]

| Mark | Decision |
| --- | --- |
| **E — Equivalent** | The documented field meaning has a matching portable representation under the stated conditions. This is not proof that the whole registration behaves identically. |
| **O — Non-safety omission candidate** | A field documented to have no effect on behavior, permission, auth, transport, or exposure. Omission requires explicit approval. **No reviewed entry field qualifies.** |
| **R — Refusal** | The portable format cannot preserve the meaning, policy forbids copying it, or the evidence is insufficient. Unknown means unsupported, not eligible for omission. |

An entry is not made equivalent by exporting its **E** fields and ignoring an applicable **R**. An absent native field does not prove that the portable default preserves its meaning. An explicit value matching a native default does not prove that omitting the field preserves the behavior on another client.

## Portable allowance is not evidence of native equivalence

The published [Agent Plugins 1.0.0 specification][AP], §§4.1, 7.2 and 9, is normative; the [MCP schema][Schema] is a companion. Neither establishes the behavior of a native profile or support in a particular portable consumer.

| Portable surface | What 1.0.0 allows or requires |
| --- | --- |
| Package file and name | Plugin-root `mcp.json` contains only `$schema` and `mcpServers`. The schema identifier is `https://agent-plugins.org/schemas/1.0.0/mcp.schema.json`; its version must match `plugin.json`. The map key identifies a server, not its native scope, trust, approval state, or precedence. |
| Transport | Every entry declares `type: "stdio"`, `"streamable-http"`, or `"sse"`. A client must use the declared transport for the initial attempt; the spec defines no fallback. MCP-supporting clients must support at least one of stdio or Streamable HTTP, should support both, and may support legacy HTTP+SSE. An otherwise valid entry is skipped if its transport is unsupported. |
| Stdio executable and working directory | `command` is one executable token: a bare name using platform search rules, or a bundled path beginning `./`, resolved against the plugin root. No placeholder expansion in `command`; `args` are separate strings. Omitted `cwd` means **plugin root**. Explicit `cwd` must be a contained `./`, `${PLUGIN_ROOT}`, or `${PLUGIN_DATA}` path. A package must not depend on a configured `PATH` affecting bare-command resolution; that behavior is client-defined. |
| Stdio environment | `env` overlays a client-chosen base environment. The client supplies `PLUGIN_ROOT` and `PLUGIN_DATA`; the config cannot set those names. Only the two exact placeholders expand, once, in `args` elements, `env` values and `cwd`. Other placeholder-like text stays literal. Ambient inheritance, generic expansion, forwarding, and secret injection are not guaranteed. |
| Remote endpoint and headers | `url` is absolute HTTP(S), without userinfo or fragment; HTTPS is required except for `localhost` and loopback IP literals. `headers` are fixed, valid HTTP field names and values, without case-insensitive duplicates. Neither field expands variables. Client-generated HTTP, MCP and auth headers take precedence. Configured headers cannot be forwarded to a different origin without explicit user authorization. |
| Auth and runtime controls | There are no portable OAuth settings, credential references, server enablement flags, tool filters, approval settings, execution-environment selectors, or timeout fields. Authorization discovery, interaction and credential storage are client-managed. Independent sign-in is not equivalent to carrying over a native auth declaration. |

All **E** rows below are subject to these conditions:

- **Preserve the executable, argv and path meaning.** Relocate only a statically verified native referent to its exact corresponding package object, within the filesystem-resolved package root, including after symlink or junction resolution. Do not guess from a basename, rewrite arbitrary substrings, replace a workspace or home directory with the plugin root, or use `${PLUGIN_DATA}` as a substitute for an existing native directory. Portable clients treat `args` and `env` as opaque strings apart from specified placeholder expansion. [AP]
- **Preserve effective environment and header behavior where relied on.** A fixed-header mapping establishes the same-origin request field, not otherwise undocumented native collision, redirect, or negotiation behavior. If the entry depends on unverified executable search, environment inheritance, header precedence, or origin exposure, refuse it. [AP]
- **Never copy secrets, credential helpers or auth state.** This includes literals in URLs, command arguments, `env`, and headers. Do not materialize reference values, move auth into a wrapper, or publish an unrestricted subset of an entry whose controls cannot be preserved. [AP]; issue policy.

## Field matrix

### Claude Code

| Native field or behavior | Decision and portable mapping | Evidence |
| --- | --- | --- |
| `type: "stdio"`, or omitted `type` with `command` | **E** → explicit `"stdio"`. Claude reads omitted `type` as stdio; a `url` alone is an error, not a remote default. | [Claude transport] |
| Stdio `command`, `args`, `env` | **E** → same fields for the verified executable token, argv and fixed non-secret env. **R** for reliance on `${VAR}`, `${VAR:-default}`, ambient credentials or the injected `CLAUDE_PROJECT_DIR`; the native project root is not necessarily the plugin root. | [Claude transport], [Claude expansion] |
| Stdio `cwd` or dependence on the native launch directory | **R** where the launch base matters and has not been established. The repository profile has no `cwd` field. The reviewed docs describe `CLAUDE_PROJECT_DIR` as a way to find the project without depending on the working directory; that is not a launch-directory contract. | [Claude transport], [Fields] |
| `type: "http"` or `"streamable-http"` with `url` | **E** → `"streamable-http"` and the same eligible endpoint for the **initial** attempt. **R** if the entry relies on automatic HTTP→legacy SSE fallback, which Anthropic documents from v2.1.265. A URL suffix cannot justify switching transport. | [Claude transport], [AP] |
| `type: "sse"`, `"ws"`, `"sdk"` | **R** for direct SSE in the current profile. Anthropic documents it, and its initial transport would map to portable `"sse"` if admitted by the source profile; support in an intended consumer is a separate claim. **R** for WebSocket: there is no portable variant. `sdk` is not a registration type in the selected native files. | [Claude transport], [Fields], [AP] |
| Remote `headers` and `url` values | **E** for fixed, non-secret custom headers and a fixed eligible endpoint. **R** for interpolation or reliance on native auth-header behavior. Claude expands `command`, `args`, `env`, `url`, and `headers` values in `.mcp.json` and documents special handling for some remote credential variables. A copied string would not preserve that expansion. | [Claude expansion], [Claude auth] |
| `headersHelper`, `oauth` (`clientId`, `callbackPort`, `authServerMetadataUrl`, `scopes`), saved credentials | **R**. The helper executes a command, and OAuth options select authorization behavior. Claude gives a configured `Authorization` header precedence over OAuth; portable client-managed auth is not a substitute for that policy. | [Claude auth], [Claude] |
| `timeout`; applicable host timeouts, tool-search/exposure settings, project approvals and managed policy | **R**. Anthropic documents `.mcp.json` `timeout` as a hard wall-clock tool-call limit in milliseconds; values below 1000 fall through to `MCP_TOOL_TIMEOUT` or its default. The current profile does not admit `timeout`. Host controls such as `MCP_TIMEOUT`, `MCP_TOOL_TIMEOUT`, `disabledMcpjsonServers`, and `allowedMcpServers`/`deniedMcpServers` have no equivalent in the portable entry. Moving a private or approval-gated registration must not bypass those restrictions. | [Claude timing], [Claude], [Claude policy], [Fields] |

### Codex

| Native field or behavior | Decision and portable mapping | Evidence |
| --- | --- | --- |
| `command` or `url`; explicit `type` | **E** → explicit `"stdio"` or `"streamable-http"` from the unambiguous documented table shape. **R** for relying on `type` as a native override, conflicting selectors, or legacy SSE. The vendor guide and pinned transport config establish stdio and Streamable HTTP, not legacy SSE. The repository validator accepting a `type` is not proof of native meaning. | [Codex], [Codex source], [Fields] |
| Stdio `command`, `args`, `env` | **E** → same fields for an eligible executable token, argv and fixed non-secret values. **R** for reliance on Codex-specific executable lookup or base-environment behavior absent from the portable contract. | [Codex], [Codex launch], [AP] |
| Stdio `cwd` | **E** for exact contained package relocation when the native directory and its package counterpart are verified. **R** for an unverified relative base, an external directory, or reliance on an unknown effective omitted `cwd`. The pinned local launcher sets `current_dir` only when supplied; it does not establish a plugin-root default or the behavior of every executor or release. | [Codex], [Codex launch] |
| `env_vars` names or `{name, source}` | **R**. Allowing and forwarding variables, including local or remote source selection, is not equivalent to fixed `env`. Do not resolve and copy a referenced value. | [Codex], [Codex reference] |
| Streamable `url`, `http_headers` | **E** → `url`, `headers` for a fixed eligible endpoint and fixed non-secret custom headers. **R** for credential-bearing values or reliance on native authorization-header behavior. | [Codex], [AP] |
| `bearer_token_env_var`, `env_http_headers`, `http_headers_helper`, `auth`, `oauth`, `oauth_resource`, `scopes`, `mcp_oauth_credentials_store`, saved sign-in | **R**. References, executable helpers, OAuth or ChatGPT-session selection, client/callback/resource/scope settings and credential-store preference have no portable equivalents. Codex documents `oauth` as its default auth selection after configured bearer tokens and authorization headers. The reference documents `mcp_oauth_credentials_store` at host configuration level; the repository shape does not establish a per-entry equivalent. | [Codex], [Codex reference], [Fields] |
| `enabled`, `required`, `startup_readiness`, `startup_timeout_sec`, `startup_timeout_ms`, `tool_timeout_sec`, `environment_id` | **R**. These govern initialization, required readiness, live vs. cached readiness, deadlines and execution/connection location. The guide documents `connection`, 10 s startup, 60 s per tool and `local` as defaults; `startup_timeout_ms` is the milliseconds alias. The pinned config snapshot defaults `enabled` to `true`; the current guide describes servers as optional unless required. None of these defaults is a portable runtime guarantee. | [Codex], [Codex reference], [Codex source] |
| `enabled_tools`, `disabled_tools`, `default_tools_approval_mode`, `tools.<tool>.approval_mode`, `tools.<tool>.output_token_limit`; applicable project trust and managed controls | **R**. Deny-after-allow filtering, approvals, output truncation, trusted-project policy and managed requirements are not portable fields. Output limits change behavior; they are not metadata. | [Codex], [Codex reference] |

### Built-in Pi

| Native field or behavior | Decision and portable mapping | Evidence |
| --- | --- | --- |
| `command` or `url`; optional `type` of `stdio`, `http`, or `streamable-http` | **E** → explicit `"stdio"` or `"streamable-http"` when the selector and supplied `type` agree. **R** for legacy SSE, which the official documentation expressly rejects. | [Pi] |
| Stdio `command`, `args`, `env`, `cwd` | **E** for an eligible token, fixed argv/env and exact contained path relocation. **R** for unpreserved home or session-relative resolution, `${NAME}` expansion, or `!command` substitution. Pi resolves relative `cwd` against the session directory; the pinned runtime resolves omitted `cwd` as `.` against that base. The plugin root is not an equivalent default without separate evidence. | [Pi], [Pi runtime], [Pi baseline] |
| Streamable `url`, `headers` | **E** for the same eligible endpoint and fixed non-secret custom headers. **R** for interpolated or command-derived header values or reliance on native auth handling. | [Pi], [Pi baseline] |
| `oauth` (`clientId`, `clientSecret`, `callbackPort`, `callbackUrl`, `scope`, `clientName`, `clientRegistration`, `authServerMetadataUrl`), `auth.provider`, stored state | **R**. These select OAuth behavior or use Pi provider credentials. The built-in profile prohibits provider `auth` in project configuration; do not bypass the restriction by re-encoding it. Stored OAuth state is separate and stays behind. | [Pi], [Pi baseline] |
| `enabled`, `timeout`, `exposure`, `toolExposure`; top-level `autoEnableCodemode` and trusted-project overrides | **R**. Disabled entries stay configured without connecting; timeout defaults to 60 s per request and progress resets it. Exposure defaults to `codemode`; exact and wildcard overrides affect how individual tools reach the model. The recorded baseline defaults `autoEnableCodemode` to true. A project override containing only `enabled`, `exposure` or `toolExposure` depends on a user entry and is not a standalone registration. | [Pi], [Pi baseline] |
| `description` | **R**, not **O**. It affects the system prompt, tool-search ranking and codemode's `describeNamespace()`. If absent, Pi can use the first line of server instructions after connection. Moving it to the plugin description does not preserve this behavior. | [Pi] |

### Antigravity CLI

| Native field or behavior | Decision and portable mapping | Evidence |
| --- | --- | --- |
| `command`; `serverUrl` or `url` | **E** → `"stdio"` with an eligible command, or `"streamable-http"` with `url` from one unambiguous native endpoint field. Google documents `url` as a `serverUrl` alias and explicitly excludes legacy HTTP+SSE and `httpUrl` for CLI remote servers. **R** for ambiguous selectors, reliance on an explicit native `type`, or legacy SSE. The repository transport type set listing `sse` is not vendor evidence. | [AG CLI], [AG], [Fields] |
| Stdio `args`, `env`, `cwd` | **E** for fixed argv/env and a verified contained `cwd` relocation. Google documents `args: []` and `env: {}`, but lists no `cwd` default or relative base. **R** if equivalence depends on an unknown launch directory, interpolation, or executable lookup behavior. | [AG] |
| Remote `headers` | **E** for fixed non-secret custom headers; native default `{}`. **R** for credentials or reliance on unverified substitution. The documented custom header map is not evidence of a secret-reference mechanism. | [AG], [AP] |
| `authProviderType`, `oauth.clientId`, `oauth.clientSecret`, authorized state | **R**. `google_credentials` attaches Google Application Default Credentials. Manual OAuth selects client identity and may supply a secret. Google also documents client-managed discovery and registration; a portable URL does not require another client to reproduce Antigravity's flow. | [AG CLI], [AG] |
| `disabled`, `enabledTools`, `disabledTools`, `tools.<tool>.eager`, `tools.<tool>.background`, `timeoutSeconds` | **R**. These govern connections, tool exposure, lazy/eager registration, foreground/background execution, and deadlines. Google documents `disabled: false`, `disabledTools: []`, lazy tool loading by default, 300 s to connect and list tools, and 180 s per call. `0` or omission keeps both timeouts; a positive value replaces both and a negative value disables both. Omitting the controls does not express those policies portably. | [AG] |

## Remaining unknowns

- **Exact native releases and launch contexts.** The reviewed Claude and Antigravity docs do not establish an omitted `cwd` or a relative launch base that can be assumed equal to the plugin root. The pinned Codex launcher covers its snapshot, not all executors. Use first-party docs or pinned loader/launcher source for the selected release and surface to establish a base, executable search, or environment overlay when the entry depends on it. For relocation, separately establish the exact in-package referent. Until then, refuse the dependent mapping. [Claude transport], [Codex launch], [AG], [AP]
- **Expansion, header priority and redirects.** The documented fixed-header subsets do not establish identical client-generated-header, redirect, or origin behavior in every release. Antigravity's reviewed CLI reference does not establish generic substitution. To support a dependent value, obtain a native contract or pinned implementation for that exact behavior and prove the portable meaning; absence from an example is not evidence of absence. [Claude auth], [Codex], [Pi], [AG], [AP]
- **Legacy SSE.** Direct SSE is vendor-documented for Claude but excluded by the current source profile; portable 1.0.0 does not encode Claude's HTTP fallback. Codex legacy SSE is unsupported on the evidence reviewed, not proven impossible in every build. Pi and Antigravity CLI explicitly exclude it in the cited docs. SSE events within Streamable HTTP do not establish legacy SSE support. A positive migration mapping needs an admitted native source profile with equivalent semantics. Claiming that an intended consumer can load it additionally needs evidence of that consumer’s support. [Claude transport], [Codex], [Codex source], [Pi], [AG CLI], [Fields], [AP]
- **Version and consumer conformance.** The Claude, Codex and Antigravity vendor guides are live. In particular, Google's current CLI documentation is not a binary-by-binary verification of the repository's `2.12.0` baseline. Pi's versioned docs, pinned runtime snapshot and earlier repository baseline are separate evidence. Claims about a particular release or destination need release-specific documentation or pinned source, including evidence that the destination loads Agent Plugins **1.0.0** MCP entries and supports the selected variant. A valid schema and a documented native registration do not prove this. [Profiles], [Fields], [AP]

[AP]: https://github.com/agentplugins/agent-plugins-spec/blob/f24daf829224fd7fb685ae117c518ea27cbe7b9e/spec/1.0.0.md
[Schema]: https://agent-plugins.org/schemas/1.0.0/mcp.schema.json
[Profiles]: ../../lib/src/harness/mcp_harness_specs.dart
[Fields]: ../../lib/src/mcp/mcp_validation_contract.dart
[Claude]: https://code.claude.com/docs/en/mcp
[Claude transport]: https://code.claude.com/docs/en/mcp#installing-mcp-servers
[Claude expansion]: https://code.claude.com/docs/en/mcp#environment-variable-expansion-in-mcp-json
[Claude auth]: https://code.claude.com/docs/en/mcp#authenticate-with-remote-mcp-servers
[Claude timing]: https://code.claude.com/docs/en/mcp#time-limits-on-mcp-tool-calls
[Claude policy]: https://code.claude.com/docs/en/managed-mcp
[Codex]: https://learn.chatgpt.com/docs/extend/mcp
[Codex reference]: https://learn.chatgpt.com/docs/config-file/config-reference
[Codex source]: https://github.com/openai/codex/blob/a8e0fe8b/codex-rs/core/src/config/types.rs
[Codex launch]: https://github.com/openai/codex/blob/d807d44a/codex-rs/rmcp-client/src/rmcp_client.rs
[Pi]: https://github.com/earendil-works/pi/blob/v1.0.0/packages/coding-agent/docs/mcp.md
[Pi runtime]: https://github.com/earendil-works/pi/blob/71023aec1546d6d677a65669c5665c0927ce0dd0/packages/coding-agent/src/extensions/mcp/runtime.ts
[Pi baseline]: pi-native-mcp.md
[AG CLI]: https://antigravity.google/docs/mcp?app=cli
[AG]: https://antigravity.google/docs/mcp.md
