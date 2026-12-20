> **Historical design record except section 0** — section 0 records the
> currently approved creation/forms rework design; later sections are the
> historical baseline except where section 0 explicitly preserves them. See
> [README.md](../README.md) and [docs/guides/](guides/) for current guidance.

# Plugin scaffold and validate command workflow

Resolves [#146](https://github.com/louiss0/agent_resource/issues/146) for the
portable Plugin scaffolding chart
([#140](https://github.com/louiss0/agent_resource/issues/140)). This document
specifies the exact CLI surface, interactive flow, per-target package shapes,
preview/apply boundaries, output and failure behavior, and the conformance
and regression tests that make creation-focused scaffolding and validation
implementation-ready. Historical migration/import sections remain as safety
background unless section 0 supersedes them. It does not implement any
behavior, run any client, or claim runtime activation.

## 0. Creation rework amendment — current approved design

> **Current amendment.** This section is the approved design direction for the
> next scaffold/validate rework. It supersedes every conflicting command-surface,
> flag, noninteractive, body-file, unattended, dry-run, stored-plan, plan-id,
> review-content, import-selection, mode-selection, and cancellation statement
> in the historical sections below. The historical sections remain useful for
> the package safety, publication, validation, remote-snapshot, and future
> import-mapping invariants that this amendment explicitly preserves.

### 0.1 Product direction

`plugin scaffold` becomes a **creation-focused guided forms workflow**. It
authors fresh Skills, Agents, and MCP server entries into one target package.
Import is an additive extension, not a mode: there is no Fresh/Import/Both
mode and no `--mode` flag. The repeatable `--import-skill`, `--import-agent`,
and `--import-mcp` locators and their validation posture are specified in
[plugin-scaffold-import.md](plugin-scaffold-import.md); everything this
amendment says about fresh authoring applies unchanged alongside them.
Migration beyond single-resource import remains separately specified work.

Noctua is the interaction foundation. Multi-step input is presented through
Noctua `PaginatedForm` field sets, with Noctua fields, validation feedback,
and fixed review components. Ad hoc line-based prompt loops are not part of the
product surface. Small amounts of ordinary terminal output are still permitted
for editor handoff, validation failures, publication results, and draft notes.

The default product surface is interactive. A `--no-interactive` escape hatch
creates deterministic placeholder files for the resource names explicitly
committed through resource flags; it is not a complete unattended authoring
surface and carries no content fields.

A run either uses the interactive forms or `--no-interactive`. One invocation
still creates exactly one target package. The user-facing target spelling is
`generic` rather than `portable` for both scaffold and validate; the internal
model may continue to call the portable target `portable`.

### 0.2 Exact command surface

```text
agent_resource plugin scaffold <name> [description]
  --target generic|claude|antigravity
  --parent <directory>
  --skill <name>         repeatable, name-only
  --agent <name>         repeatable, name-only
  --mcp <name>           repeatable, name-only
  --import-skill <locator>   repeatable, see plugin-scaffold-import.md
  --import-agent <locator>   repeatable, see plugin-scaffold-import.md
  --import-mcp <locator>     repeatable, see plugin-scaffold-import.md
  --approve-import <name>    repeatable, see plugin-scaffold-import.md
  --editor <command>
  --no-interactive

agent_resource plugin validate <package-directory>
  --target generic|claude|antigravity
  --format text|json
```

Built-in help is not a feature flag. Every other scaffold control/content flag
from prior designs is removed: no `--mode`, no `--name`, no TOML object
fragments, no metadata flags, no target-presentation objects, no asset flags,
no `--unattended`, no `--format`, no `--dry-run`, no `--apply`, no `--plan-id`,
no `--yes`, and no `--show-content`.

The positional `<name>` is required and is validated against the selected
target's manifest-name grammar. The optional positional `[description]` seeds
the manifest description.

`--target`, `--parent`, and `--editor` are optional pre-answers only. The
repeatable resource flags carry **names only**. They commit those resource
names before the forms begin; they never carry descriptions, bodies, transport
configuration, metadata, presentation data, or file paths. Blank, invalid, or
duplicate supplied names are usage errors before forms begin. `--agent` with
the generic target is a usage error.

A name supplied through `--skill`, `--agent`, or `--mcp` is a commitment. In
interactive operation the corresponding form displays that name as fixed text
rather than an editable field. In `--no-interactive` operation that exact name
selects the placeholder file or entry that is created. The single exception
is collision repair under
[plugin-scaffold-import.md](plugin-scaffold-import.md): when a fresh resource
collides with a selected import, the interactive repair may rename the fresh
resource — never the import — because not-yet-authored content carries no
external identity. Once the resource's authoring form begins, the name is
fixed without exception.

`--no-interactive` requires an explicit `--target` and at least one resource
name or import flag. It conflicts with `--editor`. It never asks questions,
opens an editor, creates instruction drafts, or scans sources. Import flags
remain valid in this mode: import processing follows the non-interactive
validation posture of
[plugin-scaffold-import.md](plugin-scaffold-import.md) — decision points are
failures with precise diagnostics, never prompts, defaults, or skips.

### 0.3 Noctua interaction contract

- Noctua `PaginatedForm` is the required container for multi-step input.
  `SingleForm` may be used only for a genuinely isolated single-step resource
  or confirmation surface; selector, input, and confirmation behavior must not
  be reimplemented with line-based prompt components.
- The logical workflow may be implemented as a chain of Noctua forms. At
  minimum a setup `PaginatedForm` is followed by generated authoring
  `PaginatedForm` surfaces. Further splits are permitted at dynamic resource,
  transport, optional-section, and editor handoff boundaries because field-set
  cardinality and branching are not known statically. Every input surface in
  the chain is still a Noctua form, and the user-visible order remains the
  order in this section.
- A composition-layer interaction adapter owns running Nocterm/Noctua,
  extracting fixed submission maps, returning domain values, and deciding when
  a form session is complete. Services receive values or callbacks and never
  import UI packages.
- Forms use stable field labels because labels become keys in Noctua's fixed
  submission map and targets for validation focus actions.
- Domain validation is application-owned, matching Noctua's separation of
  concerns. Validation failures preserve every answer, render a
  `ValidationSummary`, and expose focus actions back to the invalid fields.
  This supersedes the older imperative “re-prompt immediately” wording while
  preserving its user-facing guarantee: invalid answers are explained and can
  be corrected without losing work.
- Escape and Ctrl+C are controlled cancellation at form prompts and return
  status 7. The interaction adapter must implement this explicitly around or
  within Noctua/Nocterm; do not assume the field components alone provide
  process-level cancellation semantics.
- Ordinary scalar text answers are trimmed before validation. Instruction
  bodies are the explicit exception: their edited bytes are preserved exactly.
- Blank answers never cancel now that controlled cancellation exists. For
  required fields blank is invalid; for optional scalar/list fields blank means
  absent.
- Checkbox and multi-select fields start with nothing pre-checked. An empty
  optional selection means “none”.
- Selector order is deterministic: target shows Generic first.
- Optional inputs are absent when blank. Opt-in metadata and target
  presentation sections default to false; final publication also defaults to
  false.
- Free-form ordered lists use newline-delimited `MultilineTextInput` fields,
  one entry per line, rather than comma-separated input. This preserves commas
  and spaces inside entries. Key/value lists use `KEY=VALUE` with the first
  `=` separating key from value.
- The parent field keeps the current-directory convenience default. Missing,
  non-directory, or occupied interactive parent answers are validation errors
  attached to that field. An explicitly supplied `--parent` whose destination
  is occupied is a usage error instead. Destination occupancy is checked
  immediately after target/name/parent resolution and again by the publication
  boundary because the filesystem can change.
- Diagnostics remain on the diagnostic side channel. They may record field
  kind, form step, outcome, and failure category, never typed instruction
  bodies, credential values, environment values, or header values.

### 0.4 High-level form order

The fixed logical order is:

1. package target and destination;
2. resource commitments and additional resource names;
3. the import phase of
   [plugin-scaffold-import.md](plugin-scaffold-import.md) — acquisition,
   inventory, explicit selection, conversion review, and collision check —
   when import flags are present, before any fresh authoring so imported
   identities and collisions are known first;
4. resources in strict global order **Skills → Agents → MCP**;
5. shared metadata;
6. target presentation and referenced icon/logo assets;
7. emission and static validation;
8. compact review, final confirmation, and immediate publication.

Generic hides the additional-Agent field and all Agent pages. Committed
resource names cannot be removed or renamed, excepting only the fresh-side
collision repair of section 0.2. Within each type, flag-named
entries are authored first in flag order; additional entries follow in the
order declared in the setup form. A type may have only committed entries or
only additional entries, but the complete plugin must contain at least one
Skill, Agent, or MCP server.

Logical resource order within each type follows authoring order, while the
emitted physical file list remains deterministically path-sorted. Final
duplicate names within a type are invalid. For path-derived Skills and Agents,
names that differ only by letter case are also duplicates because they can
collide on case-insensitive filesystems. MCP names remain JSON keys and use
exact duplicate detection.

### 0.5 Noctua paginated-form wireframe

This wireframe is the normative inventory of information the interactive flow
collects. It is a logical wireframe, not a pixel-perfect layout. Backticked
labels are stable submission keys. Values supplied by flags or committed in
setup are shown as fixed text rather than editable fields.

#### Setup form

```text
PaginatedForm: Plugin scaffold setup
|
+- FieldSet 1: Package
|  +--------------------------------------------------------------+
|  | Plugin scaffold                                              |
|  |                                                              |
|  | Plugin name      <name>                    [fixed positional] |
|  | Target           ( ) Generic  ( ) Claude  ( ) Antigravity     |
|  |                  ^-- `target`; pre-answered/fixed by --target |
|  | Parent directory [__________________________________________] |
|  |                  ^-- `parent`; default: current directory     |
|  | Destination      <parent>/<name>          [derived FormNote]  |
|  |                                             [Next >]          |
|  +--------------------------------------------------------------+
|
+- FieldSet 2: Resource commitments
|  +--------------------------------------------------------------+
|  | Committed resource names                    [FormNote/fixed]  |
|  |   Skills: names from repeated --skill, in flag order          |
|  |   Agents: names from repeated --agent, in flag order          |
|  |   MCP:    names from repeated --mcp, in flag order            |
|  |                                                              |
|  | Additional Skill names, one per line:                         |
|  | [____________________________________________________________]|
|  | [____________________________________________________________]|
|  |                  ^-- `additional_skill_names`, optional        |
|  |                                                              |
|  | Additional Agent names, one per line:                         |
|  | [____________________________________________________________]|
|  |                  ^-- `additional_agent_names`, optional        |
|  |                  hidden for Generic                            |
|  |                                                              |
|  | Additional MCP server names, one per line:                    |
|  | [____________________________________________________________]|
|  |                  ^-- `additional_mcp_names`, optional          |
|  |                                             [Finish setup]    |
|  +--------------------------------------------------------------+
```

The setup form validates name syntax, duplicates, target-specific Agent
support, and the presence of at least one total resource before the generated
authoring form is constructed. Resource types are inferred from committed
flags and nonblank additional-name fields; there is no separate type-selection
question.

#### Generated authoring form

```text
PaginatedForm: Plugin authoring
|
+- FieldSet: Skill <skill-name>              repeated in skill order
|  +--------------------------------------------------------------+
|  | Skill <skill-name>                                           |
|  |                                                              |
|  | Skill name       <name>          [fixed from setup/flags]    |
|  | Description      [__________________________________________] |
|  |                  ^-- `skill_<name>_description`, required     |
|  | Instruction body External editor required       [FormNote]    |
|  |                  opened at this resource boundary             |
|  | Script files     [MultiFilePickerField......................] |
|  | Reference files  [MultiFilePickerField......................] |
|  | Asset files      [MultiFilePickerField......................] |
|  |                  copied under scripts/, references/, assets/  |
|  | Model-invocable  [ ] Yes, allow model invocation              |
|  |                  ^-- `skill_<name>_model_invocable`, default  |
|  |                  false; asked last                            |
|  |                                             [Next >]          |
|  +--------------------------------------------------------------+
|
+- FieldSet: Agent <agent-name>              repeated in agent order
|  +--------------------------------------------------------------+
|  | Agent <agent-name>                                           |
|  |                                                              |
|  | Agent name       <name>          [fixed from setup/flags]    |
|  | Description      [__________________________________________] |
|  |                  ^-- `agent_<name>_description`, required     |
|  | Tools, one per line:                                          |
|  | [____________________________________________________________]|
|  | [____________________________________________________________]|
|  |                  ^-- `agent_<name>_tools`, optional           |
|  | Instruction body External editor required       [FormNote]    |
|  |                  opened at this resource boundary             |
|  |                                             [Next >]          |
|  +--------------------------------------------------------------+
|
+- FieldSet: MCP <server-name> transport     repeated in MCP order
|  +--------------------------------------------------------------+
|  | MCP server <server-name>                                     |
|  |                                                              |
|  | Server name      <name>          [fixed from setup/flags]    |
|  | Transport        ( ) stdio  ( ) streamable HTTP               |
|  |                  ^-- `mcp_<name>_transport`                   |
|  |                                             [Next >]          |
|  +--------------------------------------------------------------+
|
+- FieldSet: MCP <server-name> stdio          only when stdio chosen
|  +--------------------------------------------------------------+
|  | stdio transport                                              |
|  | Command          [__________________________________________] |
|  | Args, one per line, order preserved:                          |
|  | [____________________________________________________________]|
|  | Environment entries, KEY=VALUE one per line:                  |
|  | [____________________________________________________________]|
|  | Working directory [_________________________________________] |
|  |                  hidden/invalid for Claude                    |
|  |                                             [Next >]          |
|  +--------------------------------------------------------------+
|
+- FieldSet: MCP <server-name> HTTP           only when HTTP chosen
|  +--------------------------------------------------------------+
|  | streamable HTTP transport                                    |
|  | URL              [__________________________________________] |
|  | Headers, KEY=VALUE one per line:                              |
|  | [____________________________________________________________]|
|  |                                             [Next >]          |
|  +--------------------------------------------------------------+
|
+- FieldSet: Metadata gate
|  +--------------------------------------------------------------+
|  | Configure shared metadata? [ ] Yes           default false    |
|  |                                             [Next >]          |
|  +--------------------------------------------------------------+
|
+- FieldSet: Metadata details                 only when gate accepted
|  +--------------------------------------------------------------+
|  | Shared metadata                                              |
|  |                                                              |
|  | Version          [__________________________________________] |
|  | Description      [__________________________________________] |
|  |                  seeded by positional [description]           |
|  | Author name      [__________________________________________] |
|  | Author email     [__________________________________________] |
|  | Author URL       [__________________________________________] |
|  | Homepage         [__________________________________________] |
|  | Repository       [__________________________________________] |
|  | License          [__________________________________________] |
|  | Keywords, one per line:                                       |
|  | [____________________________________________________________]|
|  |                                             [Next >]          |
|  +--------------------------------------------------------------+
|
+- FieldSet: Presentation gate                Claude/Antigravity
|  +--------------------------------------------------------------+
|  | Configure target presentation? [ ] Yes       default false    |
|  |                                             [Next >]          |
|  +--------------------------------------------------------------+
|
+- FieldSet: Presentation details             only when gate accepted
|  +--------------------------------------------------------------+
|  | Target presentation                                          |
|  |                                                              |
|  | Display name     [__________________________________________] |
|  |                                                              |
|  | Claude only:                                                  |
|  | Icon package path      [./assets/icon.png__________________]  |
|  | Icon source file       [SingleFilePickerField...............] |
|  | Documentation URL      [__________________________________]   |
|  | Support URL            [__________________________________]   |
|  | Privacy-policy URL       [__________________________________] |
|  | Terms-of-service URL     [__________________________________] |
|  |                                                              |
|  | Antigravity only:                                             |
|  | Logo package path      [assets/logo.png_____________________] |
|  | Logo source file       [SingleFilePickerField...............] |
|  | Suggested prompts, one per line:                              |
|  | [____________________________________________________________]|
|  |                                             [Next >]          |
|  +--------------------------------------------------------------+
|
+- FieldSet: Review and publication
   +--------------------------------------------------------------+
   | FormReview.fixed                                             |
   |   target, destination, package name, resource counts/names,   |
   |   metadata summary, asset paths, validation result, warnings, |
   |   and draft notes                                             |
   |                                                              |
   | Publish this plugin? [ ] Yes                  default false   |
   |                                             [Publish plugin]  |
   +--------------------------------------------------------------+
```

Field-set repetition is generated after setup. Conditional transport and
target-presentation inputs are part of the generated field sets, but invalid
or irrelevant fields are neither validated nor emitted. Noctua labels may use
stable machine-oriented suffixes internally even when the visible text is more
human-readable.

### 0.6 Fresh resource field behavior

Every fresh resource is represented by generated Noctua field sets. Names are
fixed before authoring begins: flag-supplied names are committed at invocation,
and additional names are committed when the setup form is submitted. Resource
name fields are displayed as fixed text, never editable inputs.

**Skill field-set order:** name, required description, instruction-body
handoff, optional supporting files, then the model-invocable confirmation last
with default false. A false answer emits the negative harness extension
`disable-model-invocation: true`; a true answer omits that negative key. Skill
bodies must be nonblank.

Skill supporting files are optional. `MultiFilePickerField` values select
regular non-link local files. Script selections copy to
`skills/<skill>/scripts/<basename>`, reference selections to
`skills/<skill>/references/<basename>`, and asset selections to
`skills/<skill>/assets/<basename>`. Copies are byte-exact and inert. Duplicate
destination basenames, unsafe source files, link inputs, and budget violations
are validation errors. Nested layout and custom renames are not authored in
this rework; users may rearrange files after publication.

**Agent field-set order:** name, required description, optional tools,
instruction-body handoff. Tools are newline-delimited; blank means the list is
absent and omitted. Tool validation checks only the documented target
shape/pattern, never runtime availability. Agent bodies must be nonblank.
Claude emits the native comma-separated scalar form and Antigravity emits its
YAML sequence form.

**MCP field-set order:** server name, transport, then transport-specific
fields. Stdio collects command, newline-delimited ordered args,
newline-delimited `KEY=VALUE` environment entries, and target-permitted `cwd`;
HTTP collects URL and newline-delimited `KEY=VALUE` headers. These remain the
canonical MCP field vocabulary; cross-transport fields are invalid and fields
a target cannot express are never silently dropped. Commands must be nonblank.
HTTP URLs must be absolute HTTP(S) URLs without userinfo or fragments; HTTPS
is required except for localhost and loopback IP literals, matching the MCP
mapping evidence. Key/value entries must contain `=`; the key before the first
`=` must be nonblank, while the value may be empty or contain additional `=`
characters. Duplicate environment keys are invalid exactly; duplicate header
keys are invalid case-insensitively and header names must be valid HTTP field
names. Claude never asks for `cwd` because its documented plugin MCP shape
cannot express it. Credential-like env/header keys are rejected under
the existing normalized-token policy; the validation summary explains the
rejection and focuses the key/value field. Values are not inspected for
secret-looking content, but they are always redacted from review and
diagnostic output.

### 0.7 Editor-based bodies and protected drafts

Fresh Skill and Agent bodies use the existing protected instruction-draft and
editor machinery once per resource. There is no body-file prompt or flag. The
editor opens an empty working file; resource-specific guidance is printed in
the terminal before launch so template text cannot accidentally become package
content. The explicit `--editor` flag participates in the existing editor
selection chain; if it is absent, the existing environment/platform fallback
applies.

The Noctua field set treats the body as an external-editor handoff rather than
a multiline form field. The interaction adapter must leave or suspend terminal
UI cleanly before launching the editor and must not interleave editor output
with form rendering. Bodies are collected at the resource boundary in the
strict Skills → Agents → MCP order.

Generated Markdown preserves the exact edited body bytes. No trimming or
newline normalization is applied. Bodies remain valid UTF-8 within the
existing instruction-size boundary.

If a completed body fails validation, the flow explains the problem and asks
whether to reopen the editor (default yes). This confirmation may be a small
Noctua `SingleForm`. Declining re-edit discards only that in-progress resource,
prints its protected draft id/path, and returns to that type's additional-name
or review flow. It does not cancel the whole plugin session.

Drafts live in user-level Agent Resource state. Cancellation, failure, or a
declined final publication retains session drafts. Successful publication
cleans only drafts whose bodies actually became published resources; discarded
resource drafts remain available for recovery. A cleanup failure after verified
publication is still publication success with a warning naming retained
drafts. Draft resume is outside this rework.

### 0.8 Metadata, presentation, and assets

The metadata gate is opt-in (default no). When accepted, the metadata detail
surface is shown; inside it, blank skips optional fields. Fields are presented in the
existing declaration order: version, description, author name/email/URL,
homepage, repository, license, then keywords. The positional description is
shown as the current value. Author is emitted in object form; author
email/url require an author name. Keywords are newline-delimited, reject blank
and exact duplicate entries, and preserve authored order. Homepage,
repository, and author URLs retain the existing loose string validation.

Target presentation is another opt-in gate (default no), shown only for
Claude or Antigravity. When accepted, the presentation detail surface is
shown; blank skips optional presentation fields. Claude fields
are display name, icon, documentation URL, support URL, privacy-policy URL,
and terms-of-service URL. Antigravity fields are display name, logo, and
suggested prompts. Form labels use human-readable names while emission uses
each target's documented manifest spelling (for example `displayName` and
camelCase URL keys where required). Presentation URL fields are strict
absolute HTTP(S) URLs without userinfo or fragments. Suggested prompts are
newline-delimited and must be nonblank and unique when present.

Icon/logo references are package asset paths. Their fields use conventional
PNG defaults: `./assets/icon.png` for Claude and `assets/logo.png` for
Antigravity; users may edit them. A nonblank reference enables the matching
`SingleFilePickerField` for the local source file. Source files must be
regular non-link files, copies are byte-exact and inert, package paths remain
safely under `assets/`, and the existing per-file and aggregate file-copy
budgets apply. This rework has no user-authored arbitrary unreferenced asset surface.

### 0.9 Validation, review, and publication

After forms and editor handoffs, the exact package is emitted into private
in-memory/temp state and statically validated before review. If validation
fails, the session prints diagnostics and exits nonzero without publishing;
targeted repair loops are not part of v1.

The review is compact and value-conscious: target, destination, resource
counts and names, asset paths, validation result, warnings, supporting-file
counts, and draft notes. It never shows instruction bodies, file contents,
secret values, environment values, or header values. It does not show a plan
fingerprint because there is no plan-id or reentry surface.

The review field set uses Noctua `FormReview.fixed` because the answers were
captured by earlier form submissions and application-owned editor/draft state.
Final publication remains an explicit confirmation defaulting to no. Declining
it is controlled cancellation, exits 7, publishes nothing, and retains drafts.

Noctua's retryable submission pipeline must not own the filesystem publication
side effect. The form captures the final decision; after the form completes,
the command performs publication once through the existing verified no-replace
boundary. This prevents Noctua operational-error retry from repeating an
uncertain publication. Accepting publication therefore means: no overwrite, no
merge, no cross-filesystem fallback, no success claim for an unverified
placement, and no deletion of uncertain destinations. Success output prints
the published path, concise next-step guidance, and any draft-cleanup warning.

### 0.10 `--no-interactive` placeholder creation

`--no-interactive` is a narrow skeleton-creation path, not unattended
authoring. It is intended for users who want the file names represented by
their committed resource flags created immediately so they can fill content in
their own editor afterward.

In this operation:

- the positional `<name>` and explicit `--target` are required because no
  target picker can run.
- `--parent` defaults to the current directory.
- at least one of `--skill`, `--agent`, `--mcp`, or an import flag is
  required;
- resource names are validated and de-duplicated before anything is written;
- no forms, prompts, editor launches, draft records, source scanning beyond
  the import acquisition/validation posture of
  [plugin-scaffold-import.md](plugin-scaffold-import.md), or review are
  performed;
- the destination must be unoccupied and publication uses the same verified
  no-replace boundary as interactive scaffold;
- output states plainly that placeholders are incomplete and may fail
  `plugin validate` until edited.

Placeholder output is deterministic and inert:

- one target-appropriate manifest carrying the committed package name and the
  optional positional description when supplied;
- `skills/<skill-name>/SKILL.md` for each committed Skill, containing clearly
  marked placeholder frontmatter/body rather than executable instructions;
- `agents/<agent-name>.md` for each committed Agent on targets that support
  Agents, containing clearly marked placeholder frontmatter/body;
- the target-appropriate MCP file containing one clearly marked inert
  placeholder entry per committed server name. Placeholder entries must not
  name a real executable, connect to a real endpoint, or include credentials;
- no supporting files, metadata, presentation, icons, logos, or additional
  resources are synthesized.

Placeholders are author-only output. They are not managed installations,
runtime activation, validation success, or evidence that a harness can load
the package.

### 0.11 `plugin validate` expansion

The validation expansion remains part of this same rework:

- user-facing target spelling becomes `generic`;
- Agent files are assessed with the full native schemas rather than merely
  inventoried;
- documented Claude and Antigravity layouts are inventoried, including
  Antigravity flat and `agent.md` directory forms;
- duplicate Agent names are diagnosed;
- curated presentation fields are type/URL-validated;
- icon/logo references must resolve to safe existing package asset files;
- unrelated harness-exclusive capabilities remain inventoried as not assessed;
- validation remains static, documentation-targeted, read-only, and never
  executes hooks, MCP servers, scripts, clients, or harnesses.

The existing Antigravity harness evidence/catalog must be refreshed against
the current official custom-subagent documentation before implementing these
rules; the current in-repo catalog is not assumed complete.

### 0.12 Acceptance evidence changes

The rework's tests use scripted terminal interaction or Nocterm test harnesses
only as test harnesses; they do not define a scripted product surface.
Required evidence includes:

1. exact command-surface parser tests, including rejection of removed flags
   such as `--mode`, invalid/duplicate resource names, Generic agents,
   `--no-interactive` without an explicit target, `--no-interactive` without
   resource names, and `--no-interactive` with `--editor`;
2. terminal-requirement tests proving interactive nonterminal invocation fails
   before scanning, editing, or draft creation, while `--no-interactive` does
   not require a terminal;
3. controlled cancellation tests for Escape/Ctrl+C at every Noctua form family,
   with status 7 and no destination/package writes;
4. Noctua `PaginatedForm` sequencing tests: setup before generated authoring,
   flag-named entries fixed and first, extras second, strict Skills → Agents →
   MCP ordering, Generic Agent hiding, and target-specific conditional fields;
5. validation-feedback tests proving invalid answers preserve form state,
   produce label-targeted `ValidationIssue`s, and expose focus actions;
6. newline-list parsing tests for additional names, tools, args, env, headers,
   keywords, and suggested prompts, including commas/spaces inside values,
   ordering, duplicates, and blank handling;
7. parent validation and occupied-destination tests, including the explicit
   `--parent` usage-error distinction;
8. fresh Skill/Agent/MCP form tests, including hidden Claude `cwd`,
   risky-key validation, required descriptions, nonblank bodies, and committed
   names never becoming editable;
9. editor/draft tests for empty editor seeds, clean terminal handoff,
   invalid-body re-edit, discarded resource recovery notices, published-only
   draft cleanup, retained drafts on cancellation/declined publication, and
   cleanup-failure warnings;
10. supporting-file and presentation asset tests for regular-file admission,
    byte-exact copies, safe destinations, basename collisions, budgets, strict
    URLs, and conventional icon/logo defaults;
11. `--no-interactive` golden trees for each target proving exact placeholder
    file names, deterministic inert MCP entries, no editor/draft creation,
    occupied-destination refusal, and output that warns validation may fail;
12. golden package trees for interactive fresh packages across all targets,
    including native Agent emission;
13. review/publication tests proving no content or secret values are displayed,
    decline exits 7, publication is same-invocation only, Noctua retry never
    owns the publication side effect, and the verified no-replace boundary
    remains intact;
14. expanded validation goldens and diagnostics for native Agents,
    presentation metadata, icon/logo assets, duplicate Agent names, and
    `generic` spelling.

Form sessions may create protected user-state instruction drafts, but review
still never writes the plugin destination, management records, visible staging,
plan stores, or package content before accepted publication.

### 0.13 Out of scope for this rework

- Migrating existing installations into a plugin with cutover or lifecycle
  adoption. Single-resource import is no longer out of scope as a concept —
  it is specified in
  [plugin-scaffold-import.md](plugin-scaffold-import.md) — but it is
  additional implementation work beyond this creation rework, and migration
  of managed installations remains separately specified.
- Unattended complete authoring, structured content flags, request files,
  TOML fragments, stdin bodies, body files, and JSON output for scaffold.
  `--no-interactive` creates placeholders only.
- Dry-run, stored plans, plan-id reentry, apply, `--yes`, or content display.
- Generic-target Agents, vendor extension authoring, arbitrary unreferenced
  assets, nested/custom renamed fresh supporting files, and harness-exclusive
  component types beyond the approved Agent support.
- Draft resume, validation repair loops, multi-target output in one
  invocation, runtime activation claims, client installation, and plugin
  lifecycle management.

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
