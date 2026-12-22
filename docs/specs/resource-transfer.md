> **Historical design record** — this document may not describe
> current behavior. See [README.md](../README.md) and
> [docs/guides/](../guides/) for current guidance.

# Cross-harness Resource Transfer

`agent_resource transfer` is the reviewed movement surface for native Skills and
Prompts. It discovers user and current-project occurrences across Claude,
Codex, Pi, and Antigravity and identifies each row by its exact
`scope/harness/kind`, native form, path, and fingerprint. Logical names are
labels only.

## Command contract

```text
agent_resource transfer
  [--move <occurrence-id>=<scope>/<harness>/<kind> ...]
  [--harness-version <harness>=<version> ...]
  [--apply] [--interactive | --unattended]
  [--format text|json]
  [--operation-dir <directory/>] [--project-root <directory/>]
  [--home <directory/>] [--claude-config-dir <directory/>]
  [--codex-home <directory/>] [--pi-agent-dir <directory/>]
  [--state-dir <directory/>]
```

With text output and no `--move`, the command opens the Noctua 2.0.1 transfer
board. The board is a live partition review: rows can be moved by mouse or
keyboard between literal namespaces, and the paginated review reflects the
current partition. Submitting the review captures the final partition and
runs the orchestration preflight before publication. `--unattended` prints
inventory instead of opening a terminal form.

Automation may supply one or more `--move` assignments. Without `--apply`,
the command prints a read-only plan and changes nothing. With `--apply`, it
rechecks discovery and commits the complete batch. Prompt destinations require
a known harness release supplied through `--harness-version`; an unknown
release never receives a fabricated native Prompt form.

JSON output is body-free and reports occurrences, namespaces, plan blocks,
field accounts, paths already permitted by the lifecycle contract, and
transaction identity. It never prints instruction bodies, credentials, or
runtime activation claims.

## Safety boundary

Planning is read-only. The orchestration service groups views that share one
native path, protects one source observation, rejects duplicate or occupied
physical targets, performs strict Prompt/Skill field accounting, stages every
destination, verifies each staged publication, and retires an ordinary source
only after all destinations are verified. A directory symlink transfers only
the selected exposure; its linked target is retained.

Existing lifecycle records are updated only when discovery found a matching
managed record. An unmanaged destination is not adopted. A changed source,
destination, link, or harness profile invalidates the plan and requires fresh
discovery. Interrupted work leaves transfer evidence under the selected state
root rather than guessing that a partial filesystem is safe.

The support matrix distinguishes documentation-targeted profile support from
runtime verification. Transfer support does not claim that a harness activated
or executed the resulting resource.
