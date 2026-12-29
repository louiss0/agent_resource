# ADR 0004: Expanded resource transfer

- Status: accepted; terminology superseded by ADR-0007
- Date: 2026-12-23

## Context

ADR-0003 established a single reviewed transfer workflow for Skills and
Prompts. Its occurrence-id scripting interface is durable only while content is
unchanged, and its engine deliberately refuses managed occurrences. The
transfer surface now needs direct scripting, Agent definitions, MCP
registrations, and interactive selection without collapsing those different
resource models into ordinary file copies. The detailed product contract is in
GitHub issue #255.

## Decision

Expand transfer as a coordinator over kind-specific adapters. The Skill/Prompt
adapter reuses the existing occurrence engine; Agent transfer reuses Agent
inspection, conversion, authoring, parent-configuration, and lifecycle
services; MCP transfer reuses MCP validation, conversion, redaction,
entry-editor, ledger, and recovery services. Direct commands select resources
by logical `--name` plus explicit harness and scope, while the board uses the
closed family label **Instruction resources** for Skills, Prompts, and Agent
definitions and presents MCP registrations separately.

Transfer means move. Managed resources transfer as whole managed installations,
including lifecycle identity, backups, lineage, and exposures. Unmanaged
file/directory resources may move without adoption. MCP registrations may move
as managed or unmanaged shared-file entries without first requiring adoption;
this is a transfer-specific exception to the ordinary MCP boundary. MCP
transfer also does not require `--ack-mcp-risk`, although the ordinary MCP
register, replace, and recovery surfaces retain their existing risk rules.
These are deliberate security posture trade-offs, not claims that executable or
endpoint registration is inherently safe.

Harness transfer profiles are latest-documentation-targeted. Transfer does not
execute harness binaries, detect versions, or accept manual version input.
Runtime equivalence remains unverified. Antigravity Prompts are represented as
skill-backed directories with `disable-model-invocation: true` on the strength
of current official documentation evidence.

## Consequences

This ADR partially supersedes ADR-0003. ADR-0003's core protections for
Skill/Prompt occurrence grouping, strict conversion, collision refusal, batch
atomicity, and reviewed recovery remain authoritative. Its scope limitation to
Skills and Prompts, refusal of managed occurrences, occurrence-id-centered
scripting surface, and rule that unknown harness versions never receive a
fabricated Prompt form do not govern the expanded transfer design.

Implementation must preserve distinct transaction boundaries. Mixed resource
kinds never form one atomic batch, and MCP entry mutation remains separate
from file/directory transfer even when the board presents both in one browsing
surface.
