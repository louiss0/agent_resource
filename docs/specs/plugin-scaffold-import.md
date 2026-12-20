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
units. Provenance is evidence shown in review and reporting; it never
appears in the package layout. There is no source-preserving grouping and
no target-native divergence: one canonical model, emitted per target.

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

- Recognized hosts are exactly `github.com`, `gitlab.com`, and
  `bitbucket.org`. Enterprise or custom hosts are refused, never probed or
  provider-inferred.
- Repository root URL (`…/owner/repo`) — a container locator:
  inventory-then-select.
- Provider-native tree URL (`…/tree/<ref>/<path>`) — an exact skill
  directory.
- Provider-native blob URL (`…/blob/<ref>/<path>`) — an exact agent file
  or MCP document.
- Blob URL plus `#server-key` — an exact MCP server entry. The fragment is
  an application-owned addressing convention, not part of what the browser
  or provider resolves. Keys needing it are percent-escaped.

Branch names containing slashes make tree/blob URLs ambiguous
(`…/tree/feature/foo/skills/reviewer`). The ambiguity is resolved against
the repository's actual refs through the provider API — longest matching
ref wins; unresolvable ambiguity is a refusal with the reason stated. This
is implementation machinery, never operator input.

## 3. Imported resource identity

Imported identities are immutable:

- Skill: the folder name.
- Agent: the native name as its harness profile determines it — declared
  frontmatter/config name, file stem, or layout directory, per the
  profile's comparison rules. Conversion preserves identity across profiles.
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
small cross-target core. Field-level review follows the migration contract
the historical sections preserve:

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

Remote acquisition materializes source content into an inert temporary
workspace — never an execution surface — reusing the acquisition doctrine
of packs: bounded discovery, pinned refs, provenance evidence. Provider API
access is explicit per the recognized-hosts rule of §2; credentials come
only from the operator's existing provider authentication, never from
imported content. Release artifacts and attachments are out of scope;
repository content is the import surface.

## 9. Non-goals

- Provider-inference from arbitrary hosts, host probing, enterprise or
  self-managed provider deployments.
- Release artifacts, attachments, or packages outside repository content.
- Importing credential values.
- Renaming or aliasing imported identities, including destination-only
  aliasing.
- Merge or overwrite collision resolution in any mode.
- Multi-target emission in one invocation.

## 10. Open implementation questions

These are implementation-shaping facts to establish, not product decisions:

- The per-profile field matrix for agent conversion: which declared name
  is authoritative per harness, how layout-derived and declared names
  reconcile during conversion.
- Provider URL shapes and ref-matching behavior per host, verified against
  current GitHub, GitLab, and Bitbucket documentation.
- The exact diagnostic and approval-evidence shape for non-interactive
  import failures.
