# ADR 0006: Manual reference documentation

- Status: accepted
- Date: 2026-12-27

## Context

Mamba 2 generates manual pages from the compiled command registry. The current
Agent Resource tree contains 93 leaf commands and 18 non-root groups before the
manual integration itself, so manual metadata cannot be maintained as an
informal afterthought. Generated syntax, inputs, aliases, defaults, choices,
and conflicts are necessary but not sufficient: they do not explain output
contracts, intentional exit statuses, interaction and cancellation behavior,
review safety, files, environment variables, or recovery semantics.

The release pipeline compiles one native executable per operating system and
then packages the qualified prebuilt artifact. Because manual generation is
itself behavior of that executable, generated pages must be bound to the exact
qualified executable rather than regenerated from a different build.

## Decision

Adopt `agent_resource` as the only canonical command spelling in user-facing
invocations and reference documentation. Package or publication identifiers
using hyphens do not create a second command spelling.

Manual pages follow the applicability-exhaustive reference doctrine recorded in
the glossary. Every leaf command has purposeful extended description, at least
one realistic successful example, documentation for every intentional nonzero
exit status, and relevant cross-references. Read, inspection, validation, and
list commands document `OUTPUT CONTRACT`; mutating commands document `REVIEW
AND SAFETY`; interactive commands document `INTERACTION`; recovery, state, and
evidence commands document `STATE AND RECOVERY`; acquisition commands document
`ACQUISITION`. JSON-capable commands document schema shape, field stability,
ordering, and empty-state semantics in their output contract. Meaningless
filler is not authored.

Every non-root group receives a manual page. Command metadata remains
co-located in command constructors, while reusable documentation builders and
constants live in an application-owned manual-documentation module. A
test-owned explicit applicability matrix classifies every command path and
fails when required metadata is absent or when a new command has not been
classified. Examples use a constrained shell-tokenization subset and are
structurally validated rather than executing dangerous mutations or network
operations.

Manual pages are the authoritative concise contract reference. Guides remain
task-oriented walkthroughs and operational narrative around those contracts.

Six authored non-command pages define stable cross-cutting contracts:

- `agent_resource-configuration(5)`
- `agent_resource-state(5)`
- `agent_resource-plugin(5)`
- `agent_resource-lifecycle(7)`
- `agent_resource-transfer(7)`
- `agent_resource-exit-statuses(7)`

Command pages document operator-actionable files. Transient journal, staging,
quarantine, backup, and recovery internals belong to the state and lifecycle
pages. User-visible environment variables are documented at the narrowest
scope where they apply; variables merely set by the application for hardened
child processes are not public inputs.

Strict Mamba 2.0.0 cannot attach the full documentation metadata surface to
its executor-owned `manual` integration command. That generated command page
is accepted as the single documented exception rather than extending or
patching Mamba for this milestone.

Generated pages use the platform default format: mdoc on macOS and traditional
man elsewhere. Publication metadata uses a deterministic release date derived
from the tagged commit date in UTC, Mamba's default source spelling
`agent_resource <version>`, and the manual title `Agent Resource Manual`.

Release generation is digest-bound. Each operating-system build job compiles
and qualifies its native executable, generates manuals by invoking that exact
file, records the executable digest and generated-page inventory as evidence,
and uploads the executable and manual tree as paired artifacts. Publication
verifies the digest binding before packaging and fails on mismatch or missing
evidence. Linux and macOS archives carry the manual root below `share/man`;
the Windows zip carries an adjacent `man` manual root. Homebrew cask
installation wires the generated pages into `share/man`; Linux and Windows
users receive the manual tree in the archive rather than a system-package
installation.

## Consequences

With the command tree counted during this decision, the expected generated
manual set is 119 pages: 113 section-1 pages including the root, existing leaf
commands, group pages, and the manual integration; three section-5 authored
pages; and three section-7 authored pages. That count is a regression oracle
for the current tree, not a frozen product surface.

The milestone is delivered as ordered logical commits, but no release is made
with partial command documentation or explicit applicability-matrix
exemptions. Homebrew wiring requires a GoReleaser version capable of
maintaining many generated manpage paths. README and guide examples must use
the canonical command spelling even when package identifiers retain hyphens.
