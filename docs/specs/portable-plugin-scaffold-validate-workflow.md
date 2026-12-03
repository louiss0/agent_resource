> **Historical design record** — this document may not describe
> current behavior. See [README.md](../README.md) and
> [docs/guides/](guides/) for current guidance.

# Portable Plugin scaffold and validate command workflow

Resolves [#146](https://github.com/louiss0/agent_resource/issues/146) for the
portable Plugin scaffolding chart
([#140](https://github.com/louiss0/agent_resource/issues/140)). This document
specifies the exact CLI surface, interactive and noninteractive flows,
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

Scope revision recorded for this document:

- The project direction is portable Plugin **creation and validation** only.
  The `pack --type plugin` consumption lane, the client installation
  handoff, and every per-harness publication/activation route were removed
  from the codebase and their tickets closed as not planned. Plugin cutover
  is dropped entirely: the CLI never retires originals, never consumes
  runtime evidence, and never mutates managed units. The cutover decisions
  of [#145](https://github.com/louiss0/agent_resource/issues/145) are
  inoperative; the evidence research in
  `docs/research/plugin-cutover-evidence.md` survives only as the recorded
  justification of that withdrawal.
- The command surface is a new top-level `plugin` command group carrying
  `plugin scaffold` and `plugin validate`. There is no separate migrate
  verb: migration is scaffolding with imports.
- Interactive prompting is the default when standard output is a terminal,
  matching the existing lifecycle commands. `--yes` never produces prompts.
- The preview/apply boundary follows the authoring-plan contract: scaffold
  output is author-only output, not a managed installation.
- Acceptance tests use two layers: golden-tree fixtures for package-shape
  conformance and a behavioral property matrix for workflow and safety
  behavior.

## 2. Command surface

```text
agent_resource plugin scaffold [request.json]
  --name <manifest-name>
  --parent <directory>
  --dry-run
  --apply --plan-id <id> --yes
  --yes
  --format text|json
  --show-content

agent_resource plugin validate <package-directory>
  --format text|json
```

### Shared invocation rules

- The optional scaffold positional is a bounded UTF-8 JSON operation request
  with `schemaVersion: 1`, an `operation` matching the selected command, and
  `context.workingDirectory`. A request positional and any workflow flag
  other than `--dry-run`/`--format`/`--yes`/`--apply`/`--plan-id` conflict:
  the structured request and the convenience flags are never merged.
- Planning is the default. Planning creates no stored plans, locks,
  journals, staging visible to the destination, backups, logs, or management
  records; remote migration staging follows section 6 and is private,
  expiring, and never publication evidence by itself. `--dry-run` is also
  read-only and prints the plan without reviewing it.
- Noninteractive publication requires `--apply`, the current `--plan-id`,
  and `--yes` together; any subset is a usage error. Explicit interactive
  apply may confirm a fresh plan. A supplied stale plan token is not
  repaired; the invocation replans. JSON output and interactivity conflict,
  as do apply and dry-run. Explicit cancellation returns status 7.
- `--format json` emits the versioned success-only envelope. Proposed and
  imported content is omitted by default in favor of path lists, part/byte
  lengths, and SHA-256 observations. `--show-content` deliberately includes
  exact proposed manifest and component bytes; it never reveals credentials,
  environment values, or temporary signed locators, and is never enabled
  implicitly by apply.
- Neither command writes anything: no Pack registration, no harness
  publication, no client installation handoff, no enablement, no lifecycle
  enrollment of the scaffolded package, no retirement of originals. A
  scaffold receipt is authoring evidence only. Validation is read-only and
  reports observations without changing the package.

## 3. The scaffold request

The structured scaffold request carries the package identity, optional
metadata, components, and imports:

```json
{
  "schemaVersion": 1,
  "operation": "scaffold",
  "context": {"workingDirectory": "./"},
  "package": {
    "name": "acme-reviewer",
    "parent": "./plugins",
    "metadata": {
      "version": "0.1.0",
      "description": "Review helpers.",
      "license": "MIT"
    }
  },
  "components": {
    "skills": [
      {
        "name": "reviewer",
        "bodyFile": "./drafts/reviewer-skill.md",
        "assets": ["./drafts/reviewer-checklist.md"]
      }
    ],
    "mcpServers": []
  },
  "imports": [
    {"kind": "skill-directory", "path": "./existing-skill"},
    {
      "kind": "native-mcp",
      "path": "./.mcp.json",
      "profile": "claude",
      "entries": ["filesystem"]
    },
    {
      "kind": "repository",
      "provider": "github",
      "locator": "owner/repo",
      "ref": "v1.2.0",
      "subpath": "skills",
      "select": ["reviewer"]
    },
    {
      "kind": "artifact",
      "provider": "gitlab",
      "locator": "https://gitlab.com/group/project/-/packages/123",
      "sha256": "ab…",
      "select": []
    }
  ]
}
```

### Package identity and destination

- `package.name` is required and used unchanged as the manifest name. The
  CLI supplies the fixed canonical 1.0.0 manifest schema identifier. The
  output root basename must exactly match the manifest name, including case
  and punctuation. Names that cannot be represented safely on the chosen
  filesystem are rejected, never rewritten.
- `package.parent` defaults to the invocation working directory. The parent
  must be an existing eligible directory; the command never creates missing
  parents, never accepts a user-supplied alternate basename, and never
  silently normalizes the name.
- `package.metadata` is optional as a whole and per key. Supported keys are
  exactly `version`, `description`, `author`, `homepage`, `repository`,
  `license`, and `keywords`; unset metadata is omitted from the manifest.
  The package version is not the spec version. `extensions` and
  harness-native fields are deferred: requesting one is a refusal that names
  the distinction between *unsupported by this CLI* and *invalid under the
  specification*.

### Components and imports

- Fresh-authored Skills are real user-supplied content only: no sample
  server, executable, fake credential, or compulsory starter Skill. A
  fresh Skill publishes to `skills/<skill>/SKILL.md` with its approved
  files; MCP servers publish to root `mcp.json` with its matching 1.0.0
  schema. Empty component folders and files are not emitted; a selected
  component is never silently dropped.
- Import kinds are exactly `skill-directory`, `pack-directory`,
  `native-mcp`, `repository`, and `artifact`. Every import is explicit;
  there is no scanning of project or user configuration and no automatic
  inclusion of any kind, including MCP.
- `native-mcp` imports require an explicit `profile` of `claude`, `codex`,
  `pi`, or `antigravity` and optional `entries` selecting server keys;
  omitting `entries` selects nothing — the interactive flow inventories and
  asks. The field mapping follows the verified matrix: only documented
  equivalent mappings are admitted, non-safety metadata omissions require
  individual approval entries in the review, and unmappable behavior,
  permission, authentication, or exposure controls refuse the entry.
- `repository` imports follow the remote contract: `provider` is one of the
  qualified deployments, `ref` selects an explicit commit, branch, tag, or
  default branch resolved to a full commit, and `subpath`/`select` bound the
  inventory. `artifact` imports require `sha256` before any download.
  Provider microsyntax in locators is not an input: the structured fields
  carry the selection.
- Selection identities are source- and kind-qualified (a Skill's relative
  path; an MCP document and entry key), never ambiguous display names.
  Unresolved ambiguity, conflicting selections, and explicitly selected
  unsupported resources are refusals. Recognized unsupported resources are
  reported without inclusion.

## 4. Interactive flow

Interactive scaffolding asks required inputs and decisions first, then
offers supported optional configuration in opt-in sections:

1. **Required:** manifest name; parent directory (defaulting to the working
   directory); the component decision — fresh authoring, imports, or both.
2. **Imports:** each import is inventoried and the operator selects explicit
   Skills and MCP entries. Inventorying selects nothing by itself. For
   remote imports the operator authorizes acquisition explicitly, chooses
   the provider profile, selector, and — for artifacts — supplies or
   confirms the expected digest before download.
3. **Mapping decisions:** for every non-equivalent MCP field, extra
   non-safety omission, or additional Skill path, the operator approves or
   refuses individually. Lost behavioral or safety controls, unportable
   credentials, and unresolved required dependencies are not questions —
   they are refusals with their reasons.
4. **Opt-in section:** metadata keys, offered as a group the operator may
   skip entirely.
5. **Unsupported settings** are explained, never offered: a harness's
   support does not gate output, and deferred fields say so plainly.

Each answer is validated when given; the flow never re-asks in a loop after
a cancellation, and a blank answer cancels the current question. The
interactive flow assembles exactly the structured request of section 3 —
there is no interactive-only capability and no flag-only capability except
the publication controls of section 2.

## 5. Noninteractive flow

Unattended scaffolding supplies the complete structured request. Every
selection, mapping approval, metadata key, and remote evidence input must be
present in the request; a missing decision is a refusal naming the absent
field, never a prompt and never a default. Specifically:

- Noninteractive remote imports require the full pinned selector: explicit
  `ref` for repository imports, `sha256` for artifact imports. Default-branch
  resolution is an interactive convenience; unattended runs must name their
  pin.
- Non-safety omission approvals are explicit request entries naming the
  imported document, entry, and field.
- `--yes` confirms the reviewed publication plan. It does not substitute
  for any content decision, digest, or approval entry.
- Digest mismatch, changed or missing snapshot evidence, unresolved
  ambiguity, or unmapped safety-relevant content fails the run before any
  publication effect.

## 6. Preview/apply boundary

### Plan and review

- The plan is read-only and carries: the exact destination; the output tree
  and content identity; selected sources; relevant local file and selection
  observations; exact remote snapshots; dependencies and explicit loss
  approvals — without leaking secrets, environment values, or signed
  locators. The plan identity is the stable digest of these observations
  and the planned bytes.
- Approval binds the observations. Relevant drift — a changed import file,
  an advanced remote pin, a differing destination — refuses the publication
  and requires a fresh review. Unrelated files outside the reviewed
  boundary do not invalidate it.
- The whole private staged package is revalidated locally before
  publication: schemas, selected components, package paths, and exact
  planned content. Validation never executes a server, client, script, or
  helper, and makes no compatibility claim.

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

## 7. Validation workflow

`plugin validate` is the read-only package-verification surface. It reports
the static conformance of one portable Plugin package directory against the
Agent Plugins 1.0.0 contract and nothing else.

- The positional is the package root directory: the directory carrying the
  root `plugin.json` marker. A missing root, a path that is not a directory,
  a linked root, or a root without the marker is a usage refusal, not a
  validation verdict.
- Validation is the package contract exactly as the publication pipeline
  enforces it: the manifest schema and canonical schema identifier, the
  supported metadata key set, component tree shape, Skill directory layout
  and frontmatter, the root `mcp.json` schema and entry shape when present,
  path safety, and containment. The verdict is per-diagnostic, in
  deterministic order, value-free, and uses the stable diagnostic codes of
  the validation layer.
- Validation never executes or probes anything: no MCP server, script,
  helper, client, or network. It never reads outside the package root. It
  makes no compatibility, loading, invocation, or runtime claim about any
  harness, and no comparison against any client installation.
- The exit status reflects package validity, matching the existing
  validation commands: zero for an intact package, invalid input (status 2)
  for a package with diagnostics, usage error for a malformed invocation or
  ineligible root, and failure (status 1) for operational failures such as
  unreadable files. A package with diagnostics is a report, not an
  exception: every diagnostic is enumerated, never truncated at the first.
- Validation writes nothing: no cache, no state, no report file, no
  management record.
- Text output reports the package root, the manifest name when readable,
  the component inventory counts, and every diagnostic with its code and
  package-relative path. JSON output carries the same in the versioned
  envelope. No output includes file content, credential values, or
  environment values.

## 8. Output and failure behavior

- Success output reports the operation, the destination or package root, the
  plan identity where one exists, content observations, and the receipt or
  validation verdict. Import reports list preserved, translated, and
  omitted fields, approved omissions, refusals, and known/unknown dependency
  coverage per component.
- Refusals are invalid input (status 2) when the invocation, request, or
  content fails validation, and failure (status 1) for operational failures.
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

## 9. Acceptance evidence

The implementation is accepted through two test layers plus the safety
failures. Both layers run against the CLI surface with scripted answers or
structured requests; neither layer executes a client, server, script, or
network.

### Golden-tree layer

Fixture-driven comparisons of the exact published tree per scenario:

1. Minimal scaffold: name-only package produces exactly root `plugin.json`
   with the canonical schema identifier and no metadata keys, no empty
   component files or folders.
2. Full metadata: every supported key present in request order with unset
   keys absent.
3. Fresh Skill with approved files: exact `skills/<skill>/` tree bytes.
4. MCP mapping per source profile: one fixture per documented equivalent
   mapping per profile; root `mcp.json` bytes match the golden tree.
5. Multi-source migration: combined local plus repository-snapshot imports
   produce the exact merged tree with no duplication.
6. Import fidelity: preserved Skill sidecars and approved additional paths
   appear exactly; unapproved additional paths do not.
7. Validation round-trip: every golden fixture tree validates intact with
   zero diagnostics, and each deliberately corrupted fixture variant
   produces exactly its expected diagnostic code list.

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
   approval entries; safety-relevant omissions refuse unconditionally.
6. Credential hygiene: no literal credential, environment value, or signed
   locator appears in any output, plan, report, or package byte.
7. Noninteractive completeness: a request missing a decision refuses naming
   the absent field; `--yes` never substitutes.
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
    from a validation verdict.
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

## 10. Package and runtime verification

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

## 11. Out of scope

- Implementing or running the scaffolding, migration, or validation
  feature.
- Turning an existing source directory into the output root; general-purpose
  plugin install, distribution, or managed lifecycle commands. The
  `pack --type plugin` consumption lane, the client installation handoff,
  per-harness publication/activation routes, and Plugin cutover are
  abandoned directions, not deferred work.
- Hooks output in any form, standalone hook commands, and harness-native
  plugin packaging as the portable output format.
- OpenAI submission ZIP preparation, which is a separate effort.
- Runtime qualification of any client; the evidence research in
  `docs/research/plugin-cutover-evidence.md` records why no released
  client's documented evidence could support cutover, as the justification
  of its withdrawal.
