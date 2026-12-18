# Plugin scaffold/validate — spec §0.12 acceptance-evidence coverage

Maps every item of `docs/specs/plugin-scaffold-validate-workflow.md` §0.12
(acceptance evidence changes, creation/forms amendment) to named, passing
tests. Tests drive the CLI or service surface with scripted terminal answers
or Noctua form harnesses; no test executes a client, server, script, or
harness. Run everything with `dart test`.

Test names omit `group(...)` prefixes; paths are repository-relative.

## §0.12.1 — command-surface parser tests

- `test/plugin_scaffold_test.dart`:
  `exposes the exact creation surface in help` (help carries exactly the
  amended flags and none of the removed controls),
  `rejects every removed scaffold control` (`--mode`, `--name`, `--format`,
  `--dry-run`, `--apply`, `--plan-id`, `--yes`, `--show-content`,
  `--unattended`, `--editor` rejected at parse time),
  `rejects the internal portable target spelling`,
  `rejects a blank resource name`,
  `rejects a path-unsafe resource name`,
  `rejects duplicate and case-colliding resource names`,
  `rejects Agent commitments for the generic target`,
  `requires an explicit --target` / `requires at least one resource flag` /
  `requires --no-interactive when --schema is passed` (the three
  `--no-interactive` usage rules),
  `rejects a manifest name outside the target grammar`.
- `test/plugin_scaffold_process_test.dart`:
  `rejects removed scaffold controls before any write`,
  `rejects the internal portable target spelling`,
  `enforces --no-interactive requirements and conflicts` (process-level).
- `test/src/plugin/plugin_target_spelling_test.dart`: the full `generic`
  spelling seam, including `parse rejects the internal portable spelling`.
- `test/plugin_validate_test.dart`:
  `rejects malformed invocations at parse time` (including
  `--target portable` rejection on the validate surface).

## §0.12.2 — terminal-requirement tests

- `test/plugin_scaffold_test.dart`:
  `requires a usable terminal and writes nothing` (interactive nonterminal
  invocation fails before the lane, before scanning/editing/draft creation —
  the lane is never invoked and the filesystem is byte-identical),
  `publishes without any terminal` (`--no-interactive` needs no terminal).
- `test/plugin_scaffold_process_test.dart`:
  `interactive invocation exits 4 without a terminal` (process-level),
  `publishes deterministic placeholder trees without a terminal`.
- `test/src/plugin/interaction/noctua_form_session_adapter_test.dart`:
  `fails before building or running when an interactive terminal is
  unavailable`.

## §0.12.3 — controlled cancellation at every Noctua form family

- `test/src/plugin/interaction/noctua_form_session_adapter_test.dart`:
  `Escape is controlled cancellation`,
  `Ctrl+C is controlled cancellation rather than unmediated process
  shutdown`,
  `stops a form sequence at controlled cancellation`,
  `detects terminal shutdown without submission or cancellation as
  incomplete`.
- `test/src/plugin/interaction/plugin_interactive_scaffold_workflow_test.dart`
  — every family exits 7 with no destination/package writes:
  `setup cancellation exits 7 before bodies, resources, or destination
  writes` (setup form),
  `resource-form cancellation exits 7 without creating drafts` (generated
  resource forms),
  `metadata cancellation exits 7 before emission, review, or publication`
  (metadata/presentation form),
  `review cancellation exits 7 before publication` (review/publication
  form).

## §0.12.4 — Noctua PaginatedForm sequencing

- `test/src/plugin/interaction/plugin_scaffold_setup_form_test.dart`:
  `is a PaginatedForm with Package before Resource commitments` (setup
  before generated authoring),
  `renders committed resource names as fixed text in flag order, never
  editable fields` (flag-named entries fixed and first),
  `selecting Generic dynamically removes the Agent field without cancelling
  answers` (Generic Agent hiding).
- `test/src/plugin/interaction/plugin_resource_authoring_form_test.dart`:
  `orders strict global Skills then Agents then MCP, committed entries
  first in setup order` (strict ordering, extras second),
  `Generic hides every generated Agent step`,
  `transport comes first with deterministic stdio then streamable HTTP
  choices`,
  `constructs only stdio fields after stdio and only HTTP fields after
  HTTP` (target-specific conditional fields).

## §0.12.5 — validation feedback

- `test/src/plugin/interaction/plugin_scaffold_setup_form_test.dart`:
  `maps domain failures to label-targeted ValidationIssues`,
  `submission order is stable and validation feedback exposes a focus
  action while preserving answers`.
- `test/src/plugin/interaction/plugin_resource_authoring_form_test.dart`:
  `maps invalid domain answers to label-targeted ValidationIssues`,
  `a validation failure preserves answers and exposes a focus action for
  the invalid label`.
- `test/src/plugin/interaction/plugin_metadata_presentation_form_test.dart`:
  `maps metadata failures to label-targeted ValidationIssues`.

## §0.12.6 — newline-list parsing

- `test/src/plugin/newline_list_parser_test.dart`: ordering, commas/spaces
  inside values, duplicates in first-repeated order, blank handling,
  first-equals-splitting for env/header-style entries.
- `test/src/plugin/plugin_resource_authoring_test.dart`:
  `builds a PluginAuthoredAgent and preserves commas and spaces inside
  newline tools`,
  `builds a stdio PluginMcpServer with newline args and env preserving
  commas, spaces, order, and extra equals`,
  `builds an HTTP PluginMcpServer with newline headers ...`.
- `test/src/services/plugin_metadata_presentation_service_test.dart`:
  `parses newline keywords preserving commas, spaces, order and rejecting
  exact duplicates`,
  `converts Antigravity presentation and newline suggested prompts`,
  `rejects duplicate and more than three suggested prompts`.
- Additional-names newline parsing:
  `test/src/plugin/interaction/plugin_scaffold_setup_form_test.dart`
  `blank optional lists mean absent and never cancellation`,
  `interprets a fixed submission by trimming scalars and parsing newline
  lists`.

## §0.12.7 — parent validation and occupied destinations

- `test/src/services/plugin_scaffold_setup_service_test.dart`:
  `rejects missing and non-directory parents on the parent field`,
  `rejects an occupied interactive destination on the parent field`,
  `does not classify the same occupancy as a usage error without an
  explicit parent` (the explicit `--parent` usage-error distinction),
  `nonblank relative parent still resolves from the current cwd`.
- `test/plugin_scaffold_test.dart`:
  `refuses an occupied destination before any write`,
  `refuses a missing explicit parent directory`,
  `honors an explicit parent directory`.

## §0.12.8 — fresh Skill/Agent/MCP forms

- `test/src/plugin/interaction/plugin_resource_authoring_form_test.dart`:
  `orders fixed name, required description, required multiline body, file
  pickers, then checkbox default false` (committed names never editable),
  `orders fixed name, required description, newline tools, then required
  multiline body`.
- `test/src/plugin/plugin_resource_authoring_test.dart`:
  `rejects duplicates, blank descriptions, missing bodies, and Generic
  agents with targeted issues` (required descriptions, nonblank bodies),
  `rejects malformed, duplicate, and credential-like env or header keys
  without inspecting values` (risky-key validation),
  `uses token-aware credential-key rejection without banning noncredential
  lookalikes`,
  `validates portable cwd rooting and containment while allowing
  Antigravity literal cwd`,
  `rejects cross-transport fields and Claude cwd while ignoring irrelevant
  blank hidden answers` (hidden Claude `cwd`).

## §0.12.9 — editor/draft behavior

The #247 amendment removes the plugin-creation external-editor handoff
entirely: Skill and Agent instruction bodies are ordinary multiline form
fields, the workflow creates no drafts, and
`plugin_editor_handoff.dart`/`plugin_body_collection_service.dart` are
deleted. What remains:

- `test/src/services/editor_interaction_service_test.dart` and
  `test/src/services/editor_interaction_transport_test.dart`: clean
  terminal handoff, documented waits, batch-launcher refusal, redaction
  (machinery retained for non-plugin authoring lanes).
- `test/src/plugin/interaction/plugin_interactive_scaffold_workflow_test.dart`:
  `composes setup, strict resource order, metadata, validation, review,
  and one publication`,
  `declining publication exits 7, publishes nothing, and creates no
  drafts`,
  `resource-form cancellation exits 7 without creating drafts`,
  `metadata cancellation exits 7 before emission, review, or publication`.

## §0.12.10 — supporting files and presentation assets

- `test/src/plugin/plugin_resource_authoring_test.dart`:
  `rejects missing files, links, directories, unsafe basenames, and budget
  violations` (regular-file admission),
  `rejects the aggregate copy budget across script, reference, and asset
  files` (budgets),
  `rejects duplicate destination basenames within one file kind` /
  `rejects destination basenames colliding case-insensitively` (basename
  collisions),
  `rejects Windows-uncreatable destination basenames` (safe destinations).
- `test/src/plugin/plugin_creation_emitter_test.dart`:
  `copies supporting files byte-exact under kind directories` (byte-exact
  copies),
  `refuses non-strict presentation URLs` (strict URLs),
  `refuses non-image presentation asset extensions`,
  `refuses asset paths outside assets/`.
- `test/src/services/plugin_presentation_asset_service_test.dart`:
  `admits a regular file and plans a byte-exact copy under assets`,
  `rejects link and non-regular sources without reading content`,
  `rejects per-file and aggregate byte budgets before admission`,
  `rejects package paths that escape or leave assets`.
- `test/src/plugin/interaction/plugin_metadata_presentation_form_test.dart`:
  `the Claude gate defaults false; accepting it shows conventional icon
  fields and strict URL fields` (conventional icon/logo defaults),
  `the Antigravity presentation form uses the conventional logo path and
  newline prompts`.

## §0.12.11 — `--no-interactive` golden trees

- `test/plugin_scaffold_test.dart`:
  `publishes the golden generic placeholder tree`,
  `publishes the golden claude placeholder tree with agents`,
  `publishes the golden antigravity placeholder tree` (exact placeholder
  file names per target; output warns validation may fail),
  `refuses an occupied destination before any write`,
  `placeholder publication writes only the destination tree` (no
  editor/draft creation, no staging residue or other state).
- `test/plugin_scaffold_process_test.dart`:
  `publishes deterministic placeholder trees without a terminal`,
  `publishes claude and antigravity placeholder trees` (process-level
  determinism).
- `test/src/plugin/plugin_placeholder_source_test.dart`:
  `builds inert skill, agent, and MCP placeholders`,
  `placeholder MCP entries name no real executable or endpoint`
  (deterministic inert MCP entries).

## §0.12.12 — interactive golden package trees across all targets

- `test/src/plugin/interaction/plugin_interactive_scaffold_workflow_test.dart`:
  `writes the golden interactive package tree for every target` (exact
  file sets and byte-exact published content for generic, claude and
  antigravity, including native Agent emission and its absence for the
  generic target),
  `a real verified no-replace publication writes the golden package at the
  destination`.
- `test/src/plugin/plugin_creation_emitter_test.dart`:
  `emits skills, agents, MCP and presentation deterministically`,
  `emits claude agents with comma-separated tools`,
  `emits antigravity agents with a YAML tools sequence`.
- `test/plugin_validate_test.dart` golden round-trip group:
  `emitted <target> package validates intact and detects`.

## §0.12.13 — review/publication

- `test/src/plugin/interaction/plugin_interactive_scaffold_workflow_test.dart`:
  `the fixed review is value-conscious and contains no content or secret
  values` (no content or secret values displayed),
  `declining publication exits 7, publishes nothing, and creates no
  drafts` (decline exits 7),
  `the workflow invokes the publication boundary exactly once and does not
  retry occupancy` (same-invocation-only publication; Noctua retry never
  owns the publication side effect),
  `an uncertain placement is recovery-required`.
- `test/src/plugin/interaction/plugin_review_publication_form_test.dart`:
  `renders FormReview.fixed before the confirmation and defaults
  publication to no`,
  `only an explicit yes is publication consent`.
- `test/src/plugin/no_replace_directory_move_test.dart` and
  `test/src/services/plugin_publication_service_test.dart`: the verified
  no-replace boundary.
- `test/src/plugin/interaction/plugin_interactive_scaffold_workflow_test.dart`:
  `a successful run leaves only the destination tree and no other state`
  (no visible staging, plan stores, management records, client state or
  lifecycle enrollment; protected drafts are the only pre-publication
  state and are cleaned after accepted publication).

## §0.12.14 — validation goldens and diagnostics

- `test/plugin_validate_test.dart` golden round-trip group:
  `emitted <target> package validates intact and detects`,
  `corrupted golden variants produce their diagnostic codes`,
  `displays inventoried agents in text and json reports`,
  `validates an intact detected portable package` (output spells
  `target: generic`).
- `test/src/plugin/plugin_agent_validation_test.dart`:
  `validates Claude frontmatter types and enums` (full native schemas),
  `inventories flat and exact lowercase agent.md directory forms`,
  `requires name and description and validates field shapes`,
  `diagnoses duplicate effective agent names deterministically` /
  `diagnoses case-insensitive duplicate Antigravity names` (duplicate
  Agent names),
  `accepts safe Claude icon and strict HTTPS presentation URLs` /
  `rejects missing Claude icon assets and non-HTTPS URLs` /
  `accepts safe Antigravity logo and validates suggested prompts`
  (presentation metadata and icon/logo assets).
- `test/src/plugin/plugin_package_validator_test.dart` and
  `test/src/plugin/portable_plugin_package_validator_test.dart`:
  per-target intact/corrupted diagnostics, harness-exclusive inventory,
  link safety, read-only verification.
- `test/src/plugin/plugin_target_spelling_test.dart`: the `generic`
  user-facing spelling seam.

## Issue #247 amendment — multiline bodies and `--schema` mode

- Multiline instruction bodies:
  `test/src/plugin/interaction/plugin_resource_authoring_form_test.dart`
  `orders fixed name, required description, required multiline body, file
  pickers, then checkbox default false`,
  `orders fixed name, required description, newline tools, then required
  multiline body`,
  `Enter inside Skill body field inserts a newline and exact multiline
  content round-trips`,
  `blank and oversized body validation focuses the body input`;
  `test/src/plugin/plugin_resource_authoring_test.dart`
  `builds a PluginAuthoredSkill with trimmed description, exact body, and
  byte-exact copied files`,
  `rejects an empty or blank instruction body with a targeted issue`;
  `test/src/plugin/interaction/plugin_interactive_scaffold_workflow_test.dart`
  `the default resource runner authors Skill and Agent in single
  continuous forms without editor handoff`.
- `--schema` mode:
  `test/plugin_scaffold_test.dart` group `plugin scaffold --schema mode`
  (`requires --target and at least one resource flag`,
  `rejects malformed JSON, bare names, non-objects, and arrays without
  writing`,
  `rejects unknown fields, wrong types, null values, and missing required
  fields`,
  `publishes valid authored Skill, Agent, stdio MCP, and HTTP MCP packages
  across targets`,
  `rejects blank bodies, blank descriptions, duplicate/case-colliding
  names, and generic Agents`,
  `rejects supporting-file duplicate basenames and budget failures
  without writing`,
  `rejects cross-transport MCP fields, Claude cwd, and credential-like
  keys without echoing values`,
  `refuses occupied destination and preserves existing content`),
  `publishes authored packages for the generic and claude targets`,
  `requires --no-interactive when --schema is passed`;
  `test/src/plugin/plugin_schema_parser_test.dart` decode rules,
  resource parsing, blank-cwd normalization, and field-targeted issue
  reporting;
  `test/src/plugin/plugin_resource_authoring_test.dart` group
  `structured schema resolution`;
  `test/plugin_scaffold_process_test.dart` `enforces --no-interactive
  requirements and conflicts` (process-level `--schema` gate) and
  `publishes an authored schema package without a terminal` (process-level
  terminal-free schema publication, exact body bytes, malformed-JSON
  usage error, occupied-destination refusal).

## `--cwd` plugin-directory mode

`--cwd` is a boolean flag: the current working directory itself becomes
the plugin root. The package tree merges into it (same-path files
overwritten, unrelated entries preserved, nothing deleted) instead of
creating `<parent>/<name>/`. It applies to interactive,
`--no-interactive` and `--schema` modes and cannot be combined with
`--parent`.

- `test/src/services/plugin_scaffold_setup_service_test.dart`: `--cwd`
  resolution to the current directory, `--cwd`/`--parent` conflict,
  non-directory current-directory rejection, and
  `resolveNonInteractivePluginDirectory`.
- `test/src/services/plugin_publication_service_test.dart` group
  `publishIntoDirectory`: merge semantics, same-path overwrite,
  unrelated-entry preservation, occupied-link/conflict refusal,
  staging cleanup, partial-merge honesty, and post-merge byte
  verification.
- `test/plugin_scaffold_test.dart` group `plugin scaffold --cwd
  directory mode`: conflict rejection in every mode, placeholder and
  `--schema` publication directly into the current directory, non-empty
  merge without asking in `--no-interactive`, and `--cwd` passed to the
  interactive lane as a fixed pre-answer.
- `test/plugin_scaffold_process_test.dart`:
  `publishes a schema package into the current directory without a
  terminal` (compiled-process merge into a non-empty working directory,
  `--cwd`/`--parent` conflict).
- `test/src/plugin/interaction/plugin_scaffold_setup_form_test.dart`:
  `renders a fixed --cwd plugin directory as text with no parent
  field`, `a fixed --cwd submission resolves the plugin directory
  itself`.
- `test/src/plugin/interaction/plugin_interactive_scaffold_workflow_test.dart`
  group `plugin directory (--cwd) mode`: merge-boundary publication,
  non-empty-directory review flag, and real merge publication
  preserving unrelated entries.
- `test/src/plugin/interaction/plugin_review_publication_form_test.dart`
  group `merge into an existing directory`: the default-no merge
  confirmation renders before the publish decision and both answers
  must be yes.

## Retained machinery note

The amendment removes the import/migration and stored-plan scaffold lanes
entirely; their library code (`plugin_scaffold_service`,
`remote_import_acquisition_service`, `plugin_import_*`, `remote_*`,
`canonical_json`) was unreachable from the amended surface and is deleted.
What survives is explicitly retained machinery:

- `lib/src/services/plugin_publication_service.dart` — the verified
  no-replace publication boundary both creation modes publish through.
- `lib/src/plugin/plugin_file_observation.dart` — the value-free content
  observations the publication boundary consumes (trimmed from the
  historical `plugin_scaffold_plan.dart`; plan identity, `--apply`
  reentry, remote snapshot observations and `--show-content` display are
  gone).
- `lib/src/plugin/plugin_package_validator.dart`,
  `portable_plugin_package_validator.dart`, `plugin_agent_validation.dart`
  — the validation core `plugin validate` and pre-review static
  validation share.
- `lib/src/services/instruction_draft_service.dart` — the protected
  user-state draft machinery; retained for the non-plugin authoring
  lanes (guided authoring, context templates, `agent create`). The
  plugin-creation lane no longer creates drafts.
- `lib/src/services/acquisition_service.dart` and
  `guided_authoring_service.dart` — broadly used pack/skill/agent lane
  machinery unrelated to the removed plugin import surface.

Removed by the #247 amendment (multiline bodies and `--schema` mode):
`lib/src/plugin/interaction/plugin_editor_handoff.dart` and
`lib/src/services/plugin_body_collection_service.dart` — the
plugin-creation external-editor handoff is gone entirely; bodies are
authored inline and `--schema` publishes fully authored JSON resources.
