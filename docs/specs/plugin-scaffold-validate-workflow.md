> **Historical design record** — this document may not describe
> current behavior. See [README.md](../README.md) and
> [docs/guides/](guides/) for current guidance.

# Plugin scaffold and validate command workflow

Resolves [#146](https://github.com/louiss0/agent_resource/issues/146) for the
portable Plugin scaffolding chart
([#140](https://github.com/louiss0/agent_resource/issues/140)). This document
specifies the exact CLI surface, interactive flow, per-target package shapes,
preview/apply boundaries, output and failure behavior, and the conformance
and regression tests that make the scaffolding, migration, and validation
implementation-ready. It does not implement any behavior, run any client, or
claim runtime activation.

## 1. Authority and destination

This document integrates the resolved decisions of the chart; it does not
compete with them:

- [#141](https://github.com/louiss0/agent_resource/issues/141): published
  Agent Plugins 1.0.0 governs portable output for Skills and MCP; draft hooks
  are not an output or a CLI commitment.
- [#142](https://github.com/louiss0/agent_resource/issues/142): migration
  inputs are explicitly selected local or remote sources; no scanning, no
  guessing, no automatic inclusion.
- [#143](https://github.com/louiss0/agent_resource/issues/143): Skills are
  preserved; MCP maps only where documented equivalent; omissions,
  credentials, and dependencies follow their refusal and approval rules.
- [#144](https://github.com/louiss0/agent_resource/issues/144): the scaffold
  layout, review binding, verified no-replace publication, and incomplete
  publication outcomes.
- [#148](https://github.com/louiss0/agent_resource/issues/148): the remote
  acquisition and reviewed-snapshot contract.
- [#149](https://github.com/louiss0/agent_resource/issues/149): the native
  MCP source-profile mapping matrix.

Scope revisions recorded for this document:

- The project direction is Plugin **creation and validation** only. The
  `pack --type plugin` consumption lane, the client installation handoff,
  and every per-harness publication/activation route were removed from the
  codebase and their tickets closed as not planned. Plugin cutover is dropped
  entirely: the CLI never retires originals, never consumes runtime evidence,
  and never mutates managed units. The evidence research in
  `docs/research/plugin-cutover-evidence.md` survives only as the recorded
  justification of that withdrawal.
- The command surface is a new top-level `plugin` command group carrying
  `plugin scaffold` and `plugin validate`. There is no separate migrate
  verb: migration is scaffolding with imports.
- **Scaffold output is per-target.** The generic target is the portable
  Agent Plugins 1.0.0 package, consumed by conforming clients — Codex
  documents consuming it directly, and Pi implements the portable manifest
  contract in its plugin discovery. The `claude` and `antigravity` targets
  emit the same authored Skills and MCP servers in each harness's native
  envelope, because neither harness conforms to the portable contract
  (research: `docs/research/claude-portable-plugin-install.md`,
  `docs/research/antigravity-portable-plugin-install.md`). One scaffold
  invocation produces one target's package.
- **Plugin creation is interactive.** There is no structured request file,
  no noninteractive content input, and no unattended mode. Every content
  decision is an answered prompt. Scripted answers drive the acceptance
  tests, but the product surface is the guided flow. Validation is
  noninteractive throughout, matching the existing validation commands.
- The preview/apply boundary follows the authoring-plan contract: scaffold
  output is author-only output, not a managed installation.
- Acceptance tests use two layers: golden-tree fixtures for package-shape
  conformance and a behavioral property matrix for workflow and safety
  behavior.

## 2. Command surface

```text
agent_resource plugin scaffold
  --target portable|claude|antigravity
  --name <manifest-name>
  --parent <directory>
  --dry-run
  --apply --plan-id <id> [--yes]
  --format text|json
  --show-content

agent_resource plugin validate <package-directory>
  --target portable|claude|antigravity
  --format text|json
```

### Shared invocation rules

- `plugin scaffold` is an interactive workflow. It requires a usable
  terminal; without one it is a usage refusal, never a silent partial
  prompt. The `--target`, `--name`, and `--parent` flags are pre-answers
  that skip their respective questions; they never introduce content the
  guided flow could not collect, and invalid pre-answers are validated
  exactly as typed answers are.
- `plugin validate` is noninteractive, matching `skill validate` and the
  other validation commands.
- Planning is the default. Planning creates no stored plans, locks,
  journals, staging visible to the destination, backups, logs, or management
  records; remote migration staging follows section 5 and is private,
  expiring, and never publication evidence by itself. `--dry-run` is also
  read-only and prints the plan without reviewing it.
- After review, the operator may confirm publication in the same session.
  A later invocation applies the reviewed plan with `--apply` and the
  current `--plan-id` together; either one alone is a usage error. `--yes`
  skips only the final publication confirmation — it never substitutes for
  any content decision, which does not exist outside the interactive flow.
  A supplied stale plan token is not repaired; the invocation replans.
  JSON output and interactivity conflict for scaffold, as do apply and
  dry-run. Explicit cancellation returns status 7.
- `--format json` emits the versioned success-only envelope. Proposed and
  imported content is omitted by default in favor of path lists, part/byte
  lengths, and SHA-256 observations. `--show-content` deliberately includes
  exact proposed manifest and component bytes; it never reveals credentials,
  environment values, or temporary signed locators, and is never enabled
  implicitly by apply.
- Neither command writes anything beyond the scaffolded package itself: no
  Pack registration, no harness publication, no client installation handoff,
  no enablement, no lifecycle enrollment of the scaffolded package, no
  retirement of originals. A scaffold receipt is authoring evidence only.
  Validation is read-only and reports observations without changing the
  package.

## 3. Targets and package shapes

Every target shares the authored core: the Skills tree
(`skills/<skill>/SKILL.md` with its approved files), the MCP server entries,
and the metadata core (`name`, `version`, `description`, `author`,
`homepage`, `repository`, `license`, `keywords`). The target determines the
envelope that core is published in:

| Aspect | `portable` | `claude` | `antigravity` |
| --- | --- | --- | --- |
| Manifest location | root `plugin.json` | `.claude-plugin/plugin.json` | root `plugin.json` |
| `$schema` value | `https://agent-plugins.org/schemas/1.0.0/plugin.schema.json` | `https://json.schemastore.org/claude-code-plugin-manifest.json` | `https://antigravity.google/schemas/v1/plugin.json` |
| MCP file | root `mcp.json` | root `.mcp.json` | root `mcp_config.json` |
| Name constraint | portable rules (lowercase alphanumeric, hyphens, periods; 1–64 chars) | kebab-case | strict kebab-case, no periods |

### Target rules

- The `$schema` field is always emitted with exactly the target's canonical
  value from the table. For `portable` it is the load-critical conformance
  identifier the specification requires. For `claude` it is the published
  SchemaStore manifest schema and is editor autocomplete only — Claude Code
  ignores it at load time, and output says so when relevant rather than
  implying conformance significance. For `antigravity` it is the harness's
  own schema identifier.
- The manifest carries only fields meaningful to the target. Portable
  output is limited to the closed portable field set. Claude and
  Antigravity output carries the shared metadata core in each harness's
  documented shape; `author` is always emitted in object form, and when an
  author is present for `claude` it carries `name` because the harness
  requires it.
- Scaffold does not emit harness-exclusive features in either direction:
  no portable `extensions` entries, no Claude `userConfig`/`commands`/
  `agents`/`hooks`/`defaultEnabled`/`engines`/`dependencies`, no Antigravity
  `displayName`/`logo`/`suggestedPrompts`/`disabled`, and no component types
  beyond Skills and MCP servers for any target. These are deferred
  capabilities, not silent omissions — the interactive flow says so plainly
  when relevant, per section 4.
- MCP server entries are authored or imported once and emitted into the
  target's MCP file. Field emission follows the documented-equivalent
  mapping rules of the migration contract in both directions: fields without
  a documented equivalent in the target's file shape are not silently
  dropped — they follow the same refusal and explicit-approval rules as
  import-time omissions.
- The name constraint is enforced per target at answer time. A name valid
  for `portable` but invalid for the selected target — for example one
  containing periods for `antigravity` — is rejected with the target's rule
  stated, never silently rewritten.
- A package is one target's package. Multi-target emission is a deferred
  capability; operators scaffold once per target.

## 4. Interactive flow

Interactive scaffolding asks required inputs and decisions first, then
offers supported optional configuration in opt-in sections:

1. **Required:** the target; the manifest name (validated against the
   target's name constraint); the parent directory (defaulting to the
   working directory); the component decision — fresh authoring, imports,
   or both.
2. **Imports:** each import is inventoried and the operator selects explicit
   Skills and MCP entries. Inventorying selects nothing by itself. For
   remote imports the operator authorizes acquisition explicitly, chooses
   the provider profile and selector, and — for artifacts — supplies or
   confirms the expected digest before download. Default-branch resolution
   is offered as the interactive convenience it is; the resolved commit is
   shown and pinned in the plan regardless.
3. **Mapping decisions:** for every non-equivalent MCP field, extra
   non-safety omission, or additional Skill path, the operator approves or
   refuses individually. Lost behavioral or safety controls, unportable
   credentials, and unresolved required dependencies are not questions —
   they are refusals with their reasons.
4. **Opt-in section:** metadata keys, offered as a group the operator may
   skip entirely.
5. **Unsupported settings** are explained, never offered: harness-exclusive
   manifest fields and component types beyond Skills and MCP say they are
   deferred, and a harness's support does not gate output.

Each answer is validated when given; the flow never re-asks in a loop after
a cancellation, and a blank answer cancels the current question. Selection
identities are source- and kind-qualified (a Skill's relative path; an MCP
document and entry key), never ambiguous display names. Unresolved
ambiguity, conflicting selections, and explicitly selected unsupported
resources are refusals. Recognized unsupported resources are reported
without inclusion.

## 5. Preview/apply boundary

### Plan and review

- The plan is read-only and carries: the exact destination; the target; the
  output tree and content identity; selected sources; relevant local file
  and selection observations; exact remote snapshots; dependencies and
  explicit loss approvals — without leaking secrets, environment values, or
  signed locators. The plan identity is the stable digest of these
  observations and the planned bytes.
- Approval binds the observations. Relevant drift — a changed import file,
  an advanced remote pin, a differing destination — refuses the publication
  and requires a fresh review. Unrelated files outside the reviewed
  boundary do not invalidate it.
- The whole private staged package is revalidated locally before
  publication against the selected target's shape: manifest schema and
  `$schema` value, component trees, package paths, and exact planned
  content. Validation never executes a server, client, script, or helper,
  and makes no compatibility claim.

### Publication

- The destination is rejected when occupied in any form, including empty
  directories, files, and links. There is no merge, overwrite,
  rollback-by-deleting-unknown-content, or implicit in-place initialization.
  Unsafe paths, containment failures, duplicate names, and destination
  filesystem collisions are refused before placement.
- The complete directory publishes only through a verified no-replace
  primitive on the selected filesystem, with source and destination evidence
  checked at apply. No ordinary check-then-rename, visible partial
  population, or cross-filesystem copy substitutes; when the guarantee
  cannot be established the invocation refuses. A racing occupant is left
  untouched.
- Apply is offline. Remote content comes only from the reviewed private
  snapshot, rechecked before any publication. Missing, changed, expired,
  unverifiable, or inaccessible staging requires a fresh review; there is no
  silent re-fetch, ref advancement, Pack registration, installation, or
  lifecycle change.
- An unpublished attempt is reported separately from a verified placement
  with cleanup or recording pending, and both are distinct from an uncertain
  placement requiring reviewed recovery. Verified output is preserved;
  recording and cleanup complete afterward; an unknown or changed
  destination is never deleted. Success is never claimed for an unverified
  placement.
- The receipt is authoring evidence. It is not installation, adoption,
  runtime activation, or permission to retire originals.

## 6. Validation workflow

`plugin validate` is the read-only package-verification surface. It reports
the static conformance of one plugin package directory against one target
shape and nothing else.

- The positional is the package root directory. For `portable` and
  `antigravity` this is the directory carrying the root `plugin.json`
  marker; for `claude` it is the directory carrying `.claude-plugin/`.
  A missing root, a path that is not a directory, a linked root, or a root
  without any target's marker is a usage refusal, not a validation verdict.
- When `--target` is absent the target is detected: a `.claude-plugin/`
  manifest selects `claude`; a root `plugin.json` carrying the canonical
  portable `$schema` selects `portable`; a root `plugin.json` carrying the
  Antigravity schema identifier selects `antigravity`. Ambiguous or
  undetectable targets are a usage refusal naming `--target`; detection
  never guesses.
- Validation checks the target's documented shape: manifest location,
  `$schema` value, the target's manifest field set and types, the target's
  name constraint, the Skills tree layout and frontmatter, the target's MCP
  file location and entry shape when present, path safety, and containment.
  Harness-specific content outside the Skills-plus-MCP contract — Claude
  commands, agents, hooks, `userConfig`; Antigravity rules, hooks,
  presentation metadata; portable `extensions` — is inventoried and reported
  as not assessed. It is never an error and never silently validated.
- The verdict is per-diagnostic, in deterministic order, value-free, and
  uses the stable diagnostic codes of the validation layer.
- Validation never executes or probes anything: no MCP server, script,
  helper, client, or network. It never reads outside the package root. It
  makes no compatibility, loading, invocation, or runtime claim about any
  harness, and no comparison against any client installation. In particular
  a valid `claude` or `antigravity` verdict is a static-shape verdict about
  this project's documented model of that harness, not the harness's own
  validation verdict.
- The exit status reflects package validity, matching the existing
  validation commands: zero for an intact package, invalid input (status 2)
  for a package with diagnostics, usage error for a malformed invocation or
  ineligible root, and failure (status 1) for operational failures such as
  unreadable files. A package with diagnostics is a report, not an
  exception: every diagnostic is enumerated, never truncated at the first.
- Validation writes nothing: no cache, no state, no report file, no
  management record.
- Text output reports the package root, the detected or selected target,
  the manifest name when readable, the component inventory counts, and
  every diagnostic with its code and package-relative path. JSON output
  carries the same in the versioned envelope. No output includes file
  content, credential values, or environment values.

## 7. Output and failure behavior

- Success output reports the operation, the target, the destination or
  package root, the plan identity where one exists, content observations,
  and the receipt or validation verdict. Import reports list preserved,
  translated, and omitted fields, approved omissions, refusals, and
  known/unknown dependency coverage per component.
- Refusals are invalid input (status 2) when the invocation or content
  fails validation, and failure (status 1) for operational failures.
  Scaffold is an authoring workflow: explicit cancellation returns status 7,
  matching the guided authoring commands. An uncertain publication outcome
  is a recovery-required report, never a success.
- Failure output never includes credential values, environment contents,
  signed locators, or unrelated configuration. Remote acquisition obeys the
  budget caps of the remote contract; exhaustion is a refusal, not a partial
  result.
- Every failure before publication leaves the filesystem exactly as found,
  modulo the private expiring snapshot area, whose cleanup is reported when
  it fails.

## 8. Acceptance evidence

The implementation is accepted through two test layers plus the safety
failures. Both layers run against the CLI surface with scripted terminal
answers; neither layer executes a client, server, script, or network.

### Golden-tree layer

Fixture-driven comparisons of the exact published tree per scenario:

1. Minimal scaffold per target: name-only packages produce, for `portable`,
   exactly root `plugin.json` with the canonical portable `$schema` and no
   metadata keys; for `claude`, exactly `.claude-plugin/plugin.json` with
   the SchemaStore `$schema`; for `antigravity`, exactly root `plugin.json`
   with the Antigravity `$schema`. No empty component files or folders in
   any target.
2. Full metadata: every supported key present in answer order with unset
   keys absent, per target, with `author` emitted in each target's
   documented object shape.
3. Fresh Skill with approved files: exact `skills/<skill>/` tree bytes,
   identical across targets.
4. MCP emission per target: the same authored server entries produce exact
   root `mcp.json` (portable), root `.mcp.json` (claude), and root
   `mcp_config.json` (antigravity) bytes.
5. MCP import mapping per source profile: one fixture per documented
   equivalent mapping per profile, emitted per target.
6. Multi-source migration: combined local plus repository-snapshot imports
   produce the exact merged tree with no duplication.
7. Import fidelity: preserved Skill sidecars and approved additional paths
   appear exactly; unapproved additional paths do not.
8. Validation round-trip: every golden fixture tree validates intact under
   its own target with zero diagnostics; each deliberately corrupted fixture
   variant produces exactly its expected diagnostic code list; detection
   selects the correct target for every golden tree without `--target`.

### Property matrix layer

Behavioral properties asserted through invocation outcomes:

1. Planning writes nothing: no destination, no management state, no visible
   staging, no plan store.
2. Occupancy: a file, an empty directory, and a link at the destination each
   refuse before placement with the occupant byte-identical afterward.
3. Drift: a changed local import, an advanced remote ref, or a differing
   destination invalidates the plan identity and refuses apply.
4. Snapshot expiry: an expired, missing, or changed reviewed snapshot
   refuses apply offline.
5. Approval binding: non-safety omissions publish only with their explicit
   approvals; safety-relevant omissions refuse unconditionally.
6. Credential hygiene: no literal credential, environment value, or signed
   locator appears in any output, plan, report, or package byte.
7. Interactivity: scaffold without a usable terminal is a usage refusal
   writing nothing; there is no request-file input, no unattended content
   mode, and `--yes` never answers a content question.
8. Interactive ordering: required questions precede the opt-in section;
   unsupported settings are explained and never offered.
9. Cancellation: explicit cancel at any scaffold prompt returns status 7
   with no writes.
10. Validation read-only: the package tree is byte-identical after any
    validation verdict; no invocation writes anywhere, inside or outside
    the package.
11. Validation verdicts: an intact package exits zero; a package with
    diagnostics exits nonzero with every diagnostic enumerated in
    deterministic order; an ineligible root is a usage refusal distinct
    from a validation verdict; ambiguous target detection is a usage
    refusal, never a guess.
12. Boundary: no invocation writes Pack registration, harness publication,
    client state, enablement, lifecycle enrollment of the package, or
    removal of any original.

### Safety failures

Each safety failure is a named regression test: containment escape in an
import path, archive traversal in a remote snapshot, duplicate component
names, case-variant destination collisions, symlinked destinations,
oversized payloads, budget exhaustion mid-inventory, redaction correctness
under adversarial values, validation reads escaping the package root, and
cross-filesystem publication refusal.

## 9. Package and runtime verification

The two verification kinds are distinct and never merge:

- **Package verification** is local and static: schema validation, tree
  shape, path safety, content identity, and mapping conformance of the
  planned or published bytes. The scaffold and validate workflows perform
  and report exactly this. A conforming package on disk is not evidence
  that any harness loads it.
- **Runtime verification** is client behavior: loading, invocation,
  registration, tool exposure, precedence. The CLI never performs it, never
  infers it from package shape, never consumes it as evidence, and never
  claims it in any output.
- Compatibility reporting — including any per-harness evidence gathered for
  migration — describes the source. It is not an output schema, not a
  runtime guarantee, and not a compatibility claim about the published
  package.

## 10. Out of scope

- Implementing or running the scaffolding, migration, or validation
  feature.
- Multi-target emission in one invocation; harness-exclusive manifest fields
  and component types beyond Skills and MCP servers in any direction.
- Turning an existing source directory into the output root; general-purpose
  plugin install, distribution, or managed lifecycle commands. The
  `pack --type plugin` consumption lane, the client installation handoff,
  per-harness publication/activation routes, and Plugin cutover are
  abandoned directions, not deferred work.
- Hooks output in any form, standalone hook commands, and harness-native
  plugin packaging beyond the documented `claude` and `antigravity`
  envelopes of section 3.
- OpenAI submission ZIP preparation, which is a separate effort.
- Runtime qualification of any client; the evidence research in
  `docs/research/plugin-cutover-evidence.md` records why no released
  client's documented evidence could support cutover, as the justification
  of its withdrawal.
