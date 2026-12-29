# Resource transfer

`agent_resource transfer` moves Skills, Prompts, Agent definitions, and MCP
registrations between harnesses and scopes. Transfer means **move**: after
every target is written and verified, the source is retired in the same
coordinated transaction. A destination collision is refused; transfer never
overwrites, merges, aliases, or renames an occupied target.

## Direct commands

```text
agent_resource transfer skill  --name <name>... --from <harness> --from-scope user|project --to <harness> --to-scope user|project [--as skill|prompt|agent] [agent-conversion-inputs] [--dry-run] [--unattended] [--format text|json]
agent_resource transfer prompt --name <name>... --from <harness> --from-scope user|project --to <harness> --to-scope user|project [--as skill|prompt|agent] [agent-conversion-inputs] [--dry-run] [--unattended] [--format text|json]
agent_resource transfer agent  --name <name>... --from <harness> --from-scope user|project --to <harness> --to-scope user|project [--as skill|prompt|agent] [--model <value>] [--tools <value>]... [--effort <value>] [--set <field>=<json-value>]... [--decision <decision>]... [--reference <kind>:<source-name>=<target-name>]... [--dry-run] [--unattended] [--format text|json]
agent_resource transfer mcp    --name <name>... --from <harness> --from-scope user|project|local --to <harness> --to-scope user|project|local [--omit-field <field>...] [--dry-run] [--unattended] [--format text|json]
```

The subcommand names the **source kind**. `--name` is required and
repeatable; positional resource names are not part of the grammar. Harness
and scope selectors are explicit. A missing, duplicate, or ambiguous logical
name refuses with candidate identities instead of guessing. `--as` selects
the resulting kind for Skill/Prompt/Agent transfers; MCP has no `--as` and
transfers MCP to MCP only.

Direct transfer applies immediately when every input is sufficient. There is
no `--yes` flag. `--dry-run` is a read-only rehearsal. `--unattended` only
suppresses prompting; JSON output is noninteractive. Missing conversion
decisions fail closed in unattended, JSON, and non-TTY invocations.

Repeatable names form a same-kind batch. Every shared decision or replacement
value must be applicable and sufficient for every named resource. One failed
name, ambiguity, validation failure, or conversion refusal blocks the whole
batch before any write.

The old modal `--move`, `--harness-version`, inventory-oriented bare
`--unattended`, `--apply`, and `--recovery` interface is removed. Supplying an
old flag fails with migration guidance.

## Conversion and decisions

The permitted conversion matrix is:

- Skill ↔ Prompt
- Agent ↔ Skill/Prompt
- Agent → Agent
- MCP → MCP
- every other cross-kind conversion is refused.

Conversion is strict: the source must parse and pass native inspection, and
the rendered target must pass target-native validation before publication.
Agent-participating conversions accept `--model`, repeatable `--tools`,
`--effort`, `--set <field>=<json-value>`, `--decision <decision>`, and
`--reference <kind>:<source-name>=<target-name>`. Supplying `--model`,
`--tools`, or `--effort` implies the corresponding mapping decision because
the replacement value is explicit. MCP conversion uses repeatable
`--omit-field`; transport is preserved unless a future documented conversion
decision says otherwise.

## Board

Bare `agent_resource transfer` opens the interactive board. It groups Skills,
Prompts, and Agent definitions under the closed transfer family **Transferable
instruction resources** and presents **MCP registrations** separately. The
family label is taxonomy only: scripts still name `skill`, `prompt`, `agent`,
or `mcp`.

The board retains a final review/submit boundary. On submission it partitions
work by exact resource kind. Each kind-specific transaction is independently
all-or-nothing; MCP is always separate from the file/directory-oriented
transactions of Transferable instruction resources, and the review makes those
boundaries visible.

Bare `transfer --scope user|project|all` filters which discovered occurrences
the board displays; the default is `all`, and filtering never changes the
underlying discovery boundary or the available literal namespaces.

## Ownership and move semantics

Managed and unmanaged resources are supported. Ownership-unverified
observations refuse rather than being treated as either managed or unmanaged.

- A managed source moves as the **whole managed installation**: installation
  identity, content baseline, exposures, derived Prompts, retained backups,
  lineage/route, and lifecycle records move together. Moving only one harness
  exposure is exposure management, not transfer.
- Unmanaged file/directory resources move without adoption. Their destinations
  remain unmanaged; transfer never silently adopts unrelated state.
- MCP registrations are entries inside shared native configuration files.
  Mutation is entry-only and preserves unrelated entries and configuration. A
  fresh observation of the containing file is required before publication and
  retirement. MCP transfer may operate on managed or unmanaged registrations
  without first requiring adoption; this is a transfer-specific exception to
  the ordinary inspect-only-until-adopted boundary.

## MCP credential and security policy

MCP transfer never copies literal credential values, OAuth state, provider
credential selection, credential-store choices, or stored authentication
state. Fixed non-secret transport, executable, argument, working-directory,
and endpoint configuration may transfer when representable. Environment or
command references are preserved only when the target harness has a
documented representable form. Reports disclose when target re-authentication
or manual credential configuration may be required; a configuration transfer
is not authentication.

MCP transfer does not require `--ack-mcp-risk`. This is a transfer-specific
security posture change: ordinary `mcp register`, `mcp replace`, and recovery
commands retain their existing risk-acknowledgement rules. Transfer still
validates configuration, performs fresh-state checks, preserves unrelated
shared-file content, refuses collisions, and never launches, connects to, or
authenticates a server.

## Compatibility evidence

Transfer does not execute harness binaries and does not detect or accept
harness versions. There are no `--harness-version`, `--from-version`, or
`--to-version` inputs. Harness profiles are latest-documentation-targeted:
they describe the newest official documentation baseline known to the
repository and do not promise compatibility with older harness releases.
Runtime equivalence remains `notVerified`; installation, activation,
authentication, and behavioral success are separate concerns.

## Support and verification

Prompt recognition, native form support, installation support, transfer
support, and runtime verification are distinct surfaces:

| Harness | Prompt recognition | Prompt native form | Prompt installation | Prompt transfer destination | Runtime verification |
| --- | --- | --- | --- | --- | --- |
| claude | recognized | skill-backed | `pack install --type prompt` | skill-backed | notVerified |
| codex | recognized | skill-backed | `pack install --type prompt` | skill-backed | notVerified |
| pi | recognized | template | derived template via `pack install --prompt-target pi` | template | notVerified |
| antigravity | refused (no Prompt facet) | — | — | skill-backed with `disable-model-invocation: true` | notVerified |

Every harness supports Skill, Agent, and MCP transfer destinations through its
latest-documentation-targeted profile; the destination harness profile selects
the native representation. No transfer profile claims runtime verification,
activation, connectivity, credential success, or behavioral equivalence.

Antigravity Prompt destinations are represented as skill-backed directories
rendered with `disable-model-invocation: true`. The evidence basis is the
official Antigravity plugin documentation for `disable-model-invocation`
together with the documented `/<skill-name>` invocation surface. This support
is documentation-targeted, not runtime-verified; the main Antigravity Skills
page currently omits this field and the project has not independently executed
a harness probe.

## Recovery

```text
agent_resource transfer recovery list
agent_resource transfer recovery inspect --transaction-id <id>
agent_resource transfer recovery rollback --transaction-id <id> [--apply]
agent_resource transfer recovery complete --transaction-id <id> [--apply]
```

`list` and `inspect` are read-only. `rollback` and `complete` build a fresh
reviewed recovery plan and mutate only when `--apply` is present; there is no
`--yes` shortcut. Changed occupants, stale evidence, and terminal transactions
are refused.
