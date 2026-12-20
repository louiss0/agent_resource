> **Historical design record** — this document may not describe
> current behavior. See [README.md](../README.md) and
> [docs/guides/](guides/) for current guidance.

# Plugin scaffold import surface

> **Approved design direction — not yet implemented.** This document records
> the resolved design for `--import-<kind>` flags on `plugin scaffold`,
> settled through a structured decision review. It is the separate import
> surface anticipated by section 0.13 of
> [plugin-scaffold-validate-workflow.md](plugin-scaffold-validate-workflow.md).
> It does not implement any behavior. Terminology follows
> [GLOSSARY.md](../../GLOSSARY.md) § Plugin import.

## 1. Product direction

`plugin scaffold` remains a creation-focused workflow. Import flags extend
it: imported resources and freshly authored resources land in the **same
canonical resource-component model** — a set of kind-qualified resource
units. There is no source-preserving grouping and no target-native
divergence: one canonical model, emitted per target.

Import is a **pure copy**. Provenance is evidence shown in review and
reporting during the run; nothing about the source survives publication —
no manifest metadata, no sidecar, no update lineage. A published plugin is
indistinguishable from hand-authored content, and any future
refresh-from-upstream surface is a separate feature that would re-acquire
from scratch. This was decided explicitly after establishing that no
target manifest can carry per-resource provenance: the portable metadata
core is a closed key set, harness-owned envelopes are fixed schemas, and
the scaffold contract prohibits vendor extensions.

One invocation still creates exactly one target package.

## 2. Command surface

```text
agent_resource plugin scaffold <name> [description]
  --import-skill <locator>    repeatable
  --import-agent <locator>    repeatable
  --import-mcp <locator>      repeatable
  --approve-import <name>     repeatable
```

Import flags are **mode-orthogonal**: valid in interactive, `--no-interactive`,
and `--schema` runs. No mode prohibits them; see §7.

### Locator grammar

No JSON objects, no composite key-value strings, no parallel ref/subpath
fields. The locator is one string, and for remote sources **the URL is the
canonical truth** — repository, ref, and path within the repository are all
read from it, so nothing can contradict it.

**Local:**

- Skill: a path ending at the skill folder itself.
- Agent: a path ending at the agent file itself, extension included
  (`.md` or whatever the harness profile uses, e.g. Codex TOML).
- MCP: a path to a configuration file. This is inherently a container —
  servers are keyed entries inside a document, not directories — so local
  MCP is always inventory-then-select.

Local skill and agent locators are exact-only in every mode. Local skill or
agent containers are validation errors: the operator's own filesystem is
already browsable, and container-selection UI adds machinery without
solving a real problem.

**Remote:**

Acquisition is host-independent: any git-reachable URL is a valid remote
locator, because the git protocol carries no provider inference. What
varies by host is only how much exactness the URL can express.

- Any repository root or clone URL (`…/owner/repo`, `….git`, ssh forms) —
  a container locator: inventory-then-select. Valid on any host.
- Provider-native tree URL (`…/tree/<ref>/<path>`) — an exact skill
  directory. Recognized by shape on the three documented SaaS hosts
  (`github.com`, `gitlab.com`, `bitbucket.org`), whose grammars are
  verified in
  [../research/provider-repository-urls.md](../research/provider-repository-urls.md).
- Provider-native blob URL (`…/blob/<ref>/<path>`) — an exact agent file
  or MCP document, same host scope.
- Blob URL plus `#server-key` — an exact MCP server entry. The fragment is
  an application-owned addressing convention, not part of what the browser
  or provider resolves. Keys needing it are percent-escaped.
- Any git URL plus a **locator fragment** — exactness where no native
  grammar exists. The fragment is application-owned and host-independent:
  `#<ref>:<path>` addresses exact content at ref and path (git refs cannot
  contain colons, so the separator is unambiguous); `#<ref>:<path>@<key>`
  addresses one MCP server entry within the document at ref and path.
  Characters needing it are percent-escaped; the exact escaping rules are
  implementation-owned but must be total and reversible.

Branch names containing slashes make tree/blob URLs ambiguous
(`…/tree/feature/foo/skills/reviewer`). No provider documents a public
algorithm for splitting ref from path, so the ambiguity is resolved against
the repository's actual refs listed through the git protocol
(`git ls-remote`) — longest matching ref wins; unresolvable ambiguity is a
refusal with the reason stated. Bitbucket's own documentation excludes
slash-containing branch names from `/src/` URLs, so resolution there pins
the branch to its commit SHA before interpretation. This is implementation
machinery, never operator input. Verified per-provider URL grammars and
resolution behavior are recorded in
[../research/provider-repository-urls.md](../research/provider-repository-urls.md).

## 3. Imported resource identity

Imported identities are immutable:

- Skill: the folder name.
- Agent: the native name as its harness profile determines it — declared
  frontmatter/config name, file stem, or layout directory, per the
  profile's comparison rules. Verified per-profile name authority is
  recorded in
  [../research/agent-profile-field-matrix.md](../research/agent-profile-field-matrix.md);
  note that Claude's identity is frontmatter-only even when the filename
  mismatches, and no profile except Pi documents case folding, so
  conversion preserves one exact spelling and never normalizes case.
  Conversion preserves identity across profiles.
- MCP: the server key.

Identities are never renamed, aliased, or rewritten. A name that cannot be
used is a collision (§5), not a rename opportunity. Renaming exists only as
collision repair for **fresh** not-yet-authored resources.

## 4. Pipeline position

Import resolution happens after package setup and **before any fresh
resource authoring**, so imported identities and collisions are known
before the operator invests in fresh content:

1. Setup (target, name, parent, presentation commitments).
2. Import phase: acquire → inventory → explicit selection → conversion
   review → collision check.
3. Fresh resource authoring in strict Skills → Agents → MCP order.
4. Metadata/presentation, private validation, review, single publication.

Inventory never selects. Selection is explicit, with identities that are
source- and kind-qualified — a skill's source-relative path, an agent's
file path, an MCP document and entry key — never ambiguous display names.

Container inventory is a **recursive scan with budgets**: anything shaped
like a resource anywhere in the repository counts as discoverable — a
directory carrying `SKILL.md`, a file carrying agent frontmatter or the
harness's config shape, a JSON document containing server entries —
bounded by depth and count budgets following the existing bounded-discovery
doctrine. Import containers are arbitrary repositories that never opted
into any doctrine, and selection is the precision mechanism: a false
positive costs the operator one deselect, while a resource the operator
knows exists going undiscovered is the worse failure. Examples, fixtures,
and vendored content may appear in the inventory; they are never selected
by default, and exact locators — tree/blob URLs and locator fragments —
bypass discovery entirely for operators who already know the path.

## 5. Collision doctrine

Same-kind namespace collisions are never silently merged, overwritten, or
aliased. Case-variant skill/agent duplicates and exact MCP key duplicates
follow the existing emitter rules. Cross-kind same names remain fine —
Skills, Agents, and MCP occupy different namespaces.

Interactive repair:

- import↔import collision: deselect one, or cancel. No other repair exists.
- fresh↔import collision: rename the fresh resource, deselect the import,
  or cancel. Renaming is available only because the fresh resource's
  content is being authored in this run and carries no external identity;
  once its authoring form begins, the name is fixed.
- Non-interactive collisions are validation failures with both parties
  named.

## 6. Conversion and target fitness

Import conversion is **full native conversion** across all four supported
agent harness profiles (Claude, Codex, Pi, Antigravity), not merely the
small cross-target core. Two researched realities shape the cost: Pi is not
one schema but two divergent extension providers, so Pi conversion follows
their interoperable core; and plugin targets only support Agents for
`claude` and `antigravity`, so conversion is four-plus source profiles into
two target envelopes. The verified cross-profile field correspondence and
its explicit unknowns are recorded in
[../research/agent-profile-field-matrix.md](../research/agent-profile-field-matrix.md).
Field-level review follows the migration contract the historical sections
preserve:

- safety-significant omissions are refusals with reasons, never questions;
- non-safety omissions require explicit approval;
- documented-equivalent MCP field mapping applies in both directions;
- credentials are never imported — credential references are refused or
  re-authored, per the existing credential doctrine.

**Target fitness**: every imported resource must be representable in the
chosen target's envelope after conversion and documented-equivalent
mapping. What the target cannot express is a validation failure, detected
as early as the target is known. An agent import with an explicit
`--target generic` is an immediate usage error — no acquisition work is
performed for a package that can never be valid. In interactive mode where
the target is chosen in the setup form, choosing an agentless target after
agent import flags were given is a validation error at that point.

## 7. Mode orthogonality and validation posture

Import flags are valid input in every mode. What changes is validation
posture:

- **Interactive**: decisions are forms — container selection, conversion
  approval, collision repair.
- **Non-interactive** (`--no-interactive`, with or without `--schema`):
  validation cannot ask, so any import reaching a decision point fails
  with precise diagnostics naming each required decision — which container
  needed selection, which resource needed omission approval. It never
  silently defaults to importing everything, and never silently skips a
  requested import. Exact locators with lossless conversions need no
  decisions and import cleanly.

`--approve-import <name>` is a per-resource blanket approval covering that
one named resource's non-safety conversion omissions. It is repeatable and
bound to a resource name precisely so no approval can cover unknown or
unreviewed resources. It never approves safety-significant omissions —
those remain refusals in every mode.

## 8. Acquisition

Remote acquisition rides the **git protocol and the existing
`AcquisitionService` spine** — inert temporary workspace, pinned refs,
provenance evidence, origin-scoped credentials, bounded deadlines. There
are no provider API clients. Research established that every hard
requirement — ref resolution, default-branch discovery, content fetch at
ref+path — is served by the git protocol uniformly across all three
recognized hosts, while provider APIs would add only single-file-fetch
efficiency at the cost of three divergent client implementations (GitLab
percent-encoding machinery, Bitbucket SHA-pinning workflow, distinct auth
models). That trade-off is rejected deliberately: the deleted
provider-profile subsystem was the same shape, and clone cost is bounded
with partial clone and sparse checkout where large repositories matter.

Credentials come only from the operator's existing git or provider
authentication, never from imported content. Release artifacts and
attachments are out of scope; repository content is the import surface.

## 9. Non-goals

- Provider-inference from any host, host probing, and provider API clients.
  Enterprise or self-managed git hosts are ordinary remote locators under
  the host-independent grammar of §2; what never happens is guessing
  provider behavior from a hostname.
- Release artifacts, attachments, or packages outside repository content.
- Importing credential values.
- Renaming or aliasing imported identities, including destination-only
  aliasing.
- Merge or overwrite collision resolution in any mode.
- Multi-target emission in one invocation.
- Provenance persistence in the published package and
  refresh-from-upstream lineage. Import is a pure copy (§1).

## 10. Open questions

All product decisions are resolved. Implementation-shaping facts not yet
established:

- The exact diagnostic and approval-evidence shape for non-interactive
  import failures.

Resolved since first drafting: provider URL grammars and ref-resolution
behavior (see
[../research/provider-repository-urls.md](../research/provider-repository-urls.md))
and the per-profile agent field matrix (see
[../research/agent-profile-field-matrix.md](../research/agent-profile-field-matrix.md),
whose own unknowns section bounds what conversion can promise).
