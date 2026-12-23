# ADR 0003: Cross-harness resource transfer

- Status: accepted; partially superseded by ADR-0004
- Date: 2026-12-22

## Context

Skills and Prompts exist in harness-specific roots and forms. A path or logical
name is not enough to identify an occurrence: the same native path can have
several harness-relative views, and moving a resource can also request a kind
conversion. A transfer must therefore distinguish discovery authority from
Agent Resource ownership and must not make a stale interactive decision safe
by accident.

## Decision

Use one `agent_resource transfer` workflow. Discovery always covers user and
current-project scopes and emits literal `scope/harness/kind` namespaces. The
Noctua transfer board edits only a final partition; filesystem mutation starts
only after the submitted partition is converted into a fresh typed plan.

Group occurrence views sharing a native path into one protected source
operation. Fan-out is allowed, duplicate destination namespaces and physical
target collisions are refused, and compatible views assigned to one literal
namespace are coalesced and disclosed. Symlink transfers rehome only the
selected exposure without changing kind or native form. Ordinary files and
directories are staged, verified at every destination, and retired only after
the complete batch reaches its commit point under the lifecycle coordination
domain.

The target namespace selects the resulting resource kind and the target
harness profile selects the native representation. Prompt/Skill conversion is
strict: every field is accounted for and safety-significant or unrepresentable
semantics block the batch. Unknown harness versions never receive a fabricated
Prompt profile.

Discovery can authorize moving an unmanaged source, but it never grants
ownership to an unmanaged destination. Managed occurrences are refused by this
engine until the lifecycle coordinator can reconcile identity, backups, and
cross-scope ledger membership transactionally. Canonical, linked, and shared
routes remain on their dedicated lifecycle workflows. Transfer evidence is
retained for interrupted work; `--recovery list` and `--recovery inspect` are
read-only, while rollback or completion requires an explicit reviewed apply.

## Consequences

The UI remains a composition boundary: services receive typed requests and do
not depend on Noctua. A transfer can be tested deterministically at discovery,
planning, preflight, and publication boundaries without testing terminal paint.
Native harness support remains versioned and evidence-qualified, but a new
harness profile must be added before its Prompt form can be offered.
