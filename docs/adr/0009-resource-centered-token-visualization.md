# ADR-0009: Resource-centered token visualization

Status: accepted (supersedes the command-surface and report-contract parts of
ADR-0008)

## Context

ADR-0008 locked the tokenization backend, the exact-or-absent policy, the
body-only measurement region, and the interactive viewer interaction. Its
command surface, however, placed visualization in a top-level `visualize`
group that accepted a raw path and a `--kind` discriminator. That surface
duplicated resource identity logic the native inventories already own, gave
Context files a second, inconsistent frontmatter story, and produced a
schema-version-1 report that could not express per-resource metadata.

Issue #266 redesigns the surface around the resource groups users already
navigate: `skill`, `prompt`, `agent`, and `context` each gain `tokens` and
`view` subcommands.

## Decisions

### Command surface

- The top-level `visualize` group is removed with no aliases. `--kind`
  disappears; the parent command supplies the resource lens, recorded in
  every report as `skill tokens`, `prompt tokens`, `agent tokens`, or
  `context tokens` (and the matching `view` spellings).
- Skill, Prompt, and Agent commands take an optional positional resource
  name resolved through native discovery. `--as-path` interprets the
  positional as a filesystem path and rejects `--scope`/`--harness`, which
  are discovery filters only. Context commands take an optional positional
  filesystem path; `--scope` and `--harness` participate only in
  omitted-position discovery and are rejected when a path is supplied.
- `tokens` retains `--format text|json`; `view` remains interactive with no
  machine-readable stdout. Raw arbitrary-file visualization is removed.

### Name identity and matching

Name lookup is exact, case-sensitive, and whitespace-trimmed — no substring,
prefix, fuzzy, or ranked matching. Identity resolves in order: the declared
native metadata name when present, then a deterministic filesystem fallback
(Skill directory name, Prompt template filename stem, Agent definition
filename stem). Context files have no declared names and do not participate.

### Discovery

Omitted-position and name-position resolution search the same native
inventories the lifecycle commands use — never arbitrary recursive scans for
Skills, Prompts, or Agents, and never resource execution, runtime probes,
state mutation, adoption, or activation claims. Candidates must be valid
under resource-specific rules: Skills valid for at least one selected
consumer, Prompts classified as Prompts and valid, Agents passing inventory
validation, Context files recognized by catalog name with resolvable UTF-8
bodies. `--scope` defaults to `all`; `--harness` narrows the consumer set.

Candidates deduplicate by normalized path with project scope ordered before
user scope and deterministic path ordering; harness, destination, scope, and
validation detail merge into labels. Exactly one match resolves directly;
multiple matches use an interactive picker when a terminal is available and
fail deterministically with candidate paths and narrowing guidance
otherwise. An unmatched name exits nonzero; empty omitted-position discovery
prints a concise notification and exits successfully. Omitted-position
discovery is interactive-only.

Project Context discovery uses a bounded recursive scan from the project
boundary with fixed depth, entry, and directory budgets; it prunes `.git`,
`.dart_tool`, `node_modules`, `vendor`, `dist`, `build`, `out`, `target`, and
equivalents by name, implements no ignore-file semantics, and does not
follow links outside the bounded tree. User-scope Context discovery uses
exact harness-recognized user locations. Under `--harness`, only that
harness's catalog-backed filenames and locations participate; unfiltered
discovery also recognizes the legacy names `CODEX.md`, `CONTEXT.md`, and
`COPILOT.md`, which never appear under a harness filter but remain accepted
as explicit paths.

### Body separation, metadata, and unknown fields

Only instruction bodies are tokenized; harness overhead is always excluded.
Well-formed leading YAML frontmatter is metadata for Markdown Skills,
Prompts, Agent definitions, and Context files; malformed or unterminated
frontmatter-like text is body. TOML Agent definitions tokenize the
instruction string field; alternative instruction spellings remain body
fields. Prompt templates without frontmatter are all body. Context
frontmatter is excluded but never displayed or reported.

`--show-metadata` gates all metadata output on Skill, Prompt, and Agent
commands; without it metadata is omitted from text, JSON, and the viewer.
Enabled reports expose all parsed metadata including unknown fields as
ordinary JSON-compatible values. Unknown-field warnings are deterministic,
non-fatal, structured in JSON, rendered in text, and summarized in the TUI
metadata panel. `--harness` narrows the known-field schema where one exists;
without it, a field is unknown only when unknown across the supported
harness union for that resource form.

### Agent tool visualization

Agent reports and TUI metadata panels include a normalized tool section —
allowed, disallowed, and excluded (native exclusion terminology) — when
`--show-metadata` applies. Comma-separated and list declarations normalize
to deterministic lists; native spellings remain in the complete metadata.
The section states that these are declared tool metadata, not proof of
runtime availability.

### TUI changes

The viewer gains a metadata panel that starts visible when
`--show-metadata` applies and toggles with `m`; the description-only `d`
toggle is removed. Agent tool sections and unknown-metadata warnings render
in the panel. Gutter toggling (`g`), scrolling, the stats-bar tokenizer
control and centered exact-profile picker, exact-basis disclosure, and
quitting are unchanged from ADR-0008.

### Report contract: schema version 2

The token report is schema version 2: it records the command lens, resolved
path, title, resource kind, body-only scope statement, tokenizer profile and
basis with capabilities, counts, token IDs with half-open UTF-8 byte
offsets, excluded-frontmatter byte evidence, and — only under
`--show-metadata` for non-Context kinds — `metadata`, `unknownMetadata`,
and Agent `tools`. Schema version 1 reports are not emitted and no
compatibility reader is provided.

### Tokenizer library boundary

The pure tokenizer engine and vocabulary packs move behind the public
`package:agent_resource/tokenizer.dart` boundary. The visualization service
consumes that boundary; no tokenizer implementation detail leaks into
command or service layers. Golden exactness tests continue to verify token
IDs and UTF-8 file-relative offsets against reference corpora.

## Supersession of ADR-0008

Superseded: the top-level `visualize` command group and its `--kind`
discriminator; schema-version-1 report shape; the description-only `d`
toggle; raw path-centric invocation.

Still authoritative: phased pure-Dart backend; exact-or-absent policy;
per-profile capability truthfulness; body-only measurement region;
UTF-8 file-relative offsets; zebra viewer, gutter, stats-bar tokenizer
control, centered picker, and live re-tokenization interaction; deferred
FFI/provider-API paths behind the registry seam.

## Consequences

- CLI and JSON contracts break deliberately: schema v2, removed group, no
  aliases. Migration is documented by this ADR and the updated manual.
- Discovery adds read-only inventory traversals to interactive flows but
  executes nothing and mutates nothing.
- Context files gain consistent frontmatter exclusion without gaining a
  metadata surface.
- The public tokenizer boundary enables reuse without publishing a package.

## References

- ADR-0007 instruction resource terminology
- ADR-0008 visualize token inspection design
- Issue #266
