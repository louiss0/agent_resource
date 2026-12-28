# ADR 0005: Canonical exit statuses

- Status: accepted
- Date: 2026-12-27

## Context

Agent Resource commands already use process statuses 0-7, but their meanings
were scattered through implementation comments and command-specific service
code. Some malformed operation requests use status 4, while Mamba-generated
manual pages automatically describe status 1 only as command-line parsing or
validation failure. Exhaustive manual documentation cannot be written honestly
without first deciding whether those assignments are accidental behavior or a
public contract.

## Decision

Adopt one application-wide exit-status taxonomy and make a hard canonical
cutover in the next release:

- `0`: successful completion.
- `1`: invocation or usage failure, including malformed operation requests and
  parser validation.
- `2`: the selected resource, configuration, package, or native document is
  invalid.
- `3`: processing is incomplete because a documented bound, budget, inventory,
  acquisition, or readability requirement was exhausted or unavailable.
- `4`: the operation is refused or blocked before mutation, including safety
  refusal, stale review or plan identity, collision, unsupported transition,
  or failed domain preflight.
- `5`: mutation failed and the reviewed prior state was restored.
- `6`: mutation or persisted evidence is invalid, interrupted, or requires
  recovery.
- `7`: the user cancelled or declined the operation.

Implementation and tests are aligned to this taxonomy rather than preserving
accidental legacy assignments. Command manual pages document every intentional
nonzero status the command can return. Status `0` remains automatic unless a
command has command-specific success semantics. Status `1` is overridden where
application-level malformed requests can occur, because Mamba's automatic text
covers only parsing and input validation.

## Consequences

This is an observable runtime compatibility break for any caller that depended
on undocumented historical assignments. That break is deliberate: the taxonomy,
not the accidental accumulation, is now the public contract. The migration
requires an audit of all `MambaException` exit-code sites and test expectations
before per-command manual metadata can be considered authoritative.
