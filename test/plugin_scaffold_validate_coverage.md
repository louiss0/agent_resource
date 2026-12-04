# Plugin scaffold/validate — spec §8 acceptance-evidence coverage

Maps every item of `docs/specs/plugin-scaffold-validate-workflow.md` §8
(acceptance evidence) to named, passing tests. Both layers drive the CLI or
service surface with scripted terminal answers; no test executes a client,
server, script, or network (provider/acquisition traffic is faked or served
on loopback only where the acquisition layer itself is under test).

Test names below omit the `group(...)` prefixes; paths are relative to the
repository root. Run everything with `dart test`.

## Golden-tree layer

1. **Minimal scaffold per target** — exact published bytes per target.
   - `test/src/plugin/plugin_package_emitter_test.dart`:
     `emits exactly root plugin.json for portable`,
     `emits exactly .claude-plugin/plugin.json for claude`,
     `emits exactly root plugin.json for antigravity` (name-only source).
   - `test/plugin_scaffold_test.dart`:
     `publishes the exact minimal tree for every target` — CLI-level exact
     file sets and manifest bytes per target via `--target/--name/--parent`.
   - `test/plugin_validate_test.dart` (golden round-trip):
     `minimal name-only <target> package validates intact`.

2. **Full metadata per target** — every supported key in answer order, unset
   keys absent, `author` in each target's documented shape.
   - `test/src/plugin/plugin_package_emitter_test.dart`:
     `emits every supported key in answer order for portable|claude|antigravity`,
     `omits unset metadata keys and emits a name-only author`.

3. **Fresh Skill with approved files** — exact `skills/<skill>/` tree bytes,
   identical across targets.
   - `test/src/plugin/plugin_package_emitter_test.dart`:
     `emits identical skills bytes for every target`,
     `rejects a skill without SKILL.md`,
     `rejects a skill file path that escapes the package`,
     `rejects a skill name that escapes the skills directory`.
   - `test/plugin_scaffold_test.dart`:
     `collects a fresh Skill, an MCP server and metadata` (published tree).

4. **MCP emission per target** — exact `mcp.json` / `.mcp.json` /
   `mcp_config.json` bytes.
   - `test/src/plugin/plugin_package_emitter_test.dart`:
     `emits the portable mcp.json envelope`,
     `emits the claude .mcp.json envelope`,
     `emits the antigravity mcp_config.json envelope`,
     `omits the MCP file when no servers are authored`,
     `emits cwd for portable and antigravity stdio entries`,
     `refuses cwd for claude, which has no documented equivalent`,
     `rejects duplicate MCP server names`,
     `rejects transport-inconsistent server fields`.

5. **MCP import mapping per source profile** — one fixture per documented
   equivalent mapping per profile, emitted per target.
   - `test/src/plugin/plugin_import_mapping_test.dart` (group
     `MCP import mapping per source profile`):
     `claude profile equivalents map and emit per target`,
     `codex profile equivalents map and emit per target`,
     `pi profile equivalents map and emit per target`,
     `antigravity profile equivalents map and emit per target`.

6. **Multi-source migration** — combined local + repository-snapshot imports
   produce the exact merged tree with no duplication.
   - `test/src/services/plugin_scaffold_remote_test.dart`:
     `merges a local and a remote source into one plan without duplication`
     (exact sorted package file keys; byte-exact local and remote Skill
     contents).
   - `test/src/plugin/plugin_import_mapping_test.dart` (group `merge
     contract`): `refuses duplicate Skill and server names across selections`.
   - `test/src/plugin/plugin_import_test.dart`:
     `a fresh Skill claiming an imported name is a merge conflict`.

7. **Import fidelity** — preserved Skill sidecars and approved additional
   paths appear exactly; unapproved additional paths do not.
   - `test/src/plugin/plugin_import_test.dart`:
     `imports a selected local Skill through the guided flow` (exact sorted
     `outcome.plan.package.files` keys and byte-exact contents, including the
     approved `draft.md`/`notes.md` additional paths),
     `an unselected additional path is omitted after review` (`leftBehind`
     reports the omission).

8. **Validation round-trip** — golden fixtures validate intact under their
   own target; corrupted variants produce exactly their expected diagnostic
   code lists; detection selects the correct target without `--target`.
   - `test/plugin_validate_test.dart` (group `golden round-trip`):
     `emitted <target> package validates intact and detects` (explicit
     `--target` and detection agree),
     `minimal name-only <target> package validates intact`,
     `corrupted golden variants produce their diagnostic codes` (asserts the
     exact ordered diagnostic code list per corrupted variant through the
     `--format json` envelope).
   - `test/plugin_validate_test.dart` (verdicts):
     `detects claude and antigravity without --target`.

## Property matrix layer

1. **Planning writes nothing** — no destination, management state, visible
   staging, or plan store.
   - `test/plugin_scaffold_test.dart`: `planning writes nothing anywhere`,
     `--dry-run prints the plan and reports no writes`.
   - `test/src/services/plugin_scaffold_service_test.dart`:
     `plans a minimal package without touching the filesystem`.

2. **Occupancy** — file, empty directory, and link at the destination each
   refuse before placement with the occupant byte-identical afterward.
   - `test/src/services/plugin_publication_service_test.dart`:
     `refuses an occupied directory destination before staging`,
     `refuses an existing empty directory destination`,
     `refuses an occupied file destination and leaves it intact`,
     `refuses a linked destination and leaves the link untouched`,
     `refuses a destination beneath a linked ancestor`.
   - `test/src/plugin/no_replace_directory_move_test.dart`:
     `refuses an existing file destination and leaves it byte-identical`,
     `refuses a linked destination and leaves the occupant untouched`,
     `refuses an existing empty directory destination`.
   - `test/src/services/plugin_scaffold_apply_test.dart`:
     `an occupied destination refuses and leaves the occupant`,
     `a racing occupant after the check is left untouched and reported`.

3. **Drift** — changed local import, advanced remote ref, or differing
   destination invalidates plan identity and refuses apply.
   - `test/src/services/plugin_scaffold_service_test.dart`:
     `a changed import file refuses apply as drift and reports the new id`,
     `a differing destination refuses apply as drift`,
     `unrelated filesystem drift does not invalidate the plan`,
     `a different destination or content changes the plan identity`,
     `a stale --plan-id replans and reports the current identity`.
   - `test/src/services/plugin_scaffold_apply_test.dart`:
     `an advanced remote ref yields a new plan identity and the stale apply
     is refused`.
   - `test/plugin_scaffold_test.dart`: `a stale --plan-id is refused with the
     current identity`.

4. **Snapshot expiry** — expired, missing, or changed reviewed snapshot
   refuses apply offline.
   - `test/src/services/plugin_scaffold_apply_test.dart`:
     `apply refuses a missing snapshot`, `apply refuses an expired snapshot`,
     `apply refuses a changed snapshot`,
     `apply refuses a snapshot of the wrong source kind`,
     `apply refuses an unknown snapshot identity`.
   - `test/src/plugin/remote_snapshot_store_test.dart`:
     `an expired snapshot is refused on read`,
     `a malformed snapshot identifier is refused before lookup`,
     `a tampered payload byte fails digest verification`.

5. **Approval binding** — non-safety omissions publish only with explicit
   approvals; safety-relevant omissions refuse unconditionally.
   - `test/src/plugin/plugin_import_mapping_test.dart`:
     `refusing the cwd omission refuses the whole entry`,
     `declining the relocation refuses the entry`,
     `credential and reference material refuses without asking`,
     `codex env_vars forwarding refuses the entry unconditionally` (and the
     sibling `env_http_headers` case),
     `a ./ command escaping the source refuses without asking`.
   - `test/src/plugin/plugin_import_test.dart`:
     `an unselected additional path is omitted after review`.
   - `test/src/services/plugin_scaffold_remote_test.dart`:
     `declining the digest confirmation stops before the payload download`,
     `declining acquisition authorization performs no network exchange`.
   - `test/src/services/plugin_scaffold_service_test.dart`:
     `review offers publication; declining keeps the plan`,
     `--yes skips only the publication confirmation`.

6. **Credential hygiene** — no literal credential, environment value, or
   signed locator in any output, plan, report, or package byte.
   - `test/src/plugin/plugin_import_mapping_test.dart`:
     `adversarial env values carry only portable placeholders` (literal,
     multiline, unicode, and pre-redacted values are policy-omitted and never
     appear in the report JSON or emitted entry),
     `credential and reference material refuses without asking`.
   - `test/src/plugin/plugin_import_test.dart`:
     `MCP imports never carry literal credential values` (report JSON,
     emitted `mcp.json`, and `displayContent`).
   - `test/src/services/plugin_scaffold_service_test.dart`:
     `displayContent carries exact bytes with secrets redacted`.
   - `test/src/mcp/mcp_redaction_test.dart`: the shared redaction suite
     (`redacts literal credential values but discloses references`,
     `envelope() has the versioned shape and redacts centrally`,
     `renderText() redacts centrally and is deterministic`, …).
   - Remote side: `test/src/plugin/remote_source_resolver_test.dart`
     (`sends the named bearer credential to the API origin`,
     `clone URL credentials are stripped before pinning`,
     `a repository selector strips userinfo from the clone URL`),
     `test/src/services/plugin_scaffold_remote_test.dart`
     (`a named credential variable reaches the acquisition request`).

7. **Interactivity** — no usable terminal is a usage refusal writing
   nothing; no request-file input; no unattended content mode; `--yes` never
   answers a content question.
   - `test/plugin_scaffold_test.dart`:
     `requires a usable terminal and writes nothing`,
     `rejects positional and request-file style input at parse time`,
     `--format json conflicts with the interactive flow`,
     `--yes never answers a content question`.
   - `test/src/services/plugin_scaffold_service_test.dart`:
     `refuses to ask when no question callback is wired`.

8. **Interactive ordering** — required questions precede the opt-in section;
   unsupported settings are explained and never offered.
   - `test/plugin_scaffold_test.dart`:
     `asks the required questions in spec order`,
     `pre-answer flags skip their questions only`,
     `unsupported settings are explained as deferred`.

9. **Cancellation** — explicit cancel at any scaffold prompt returns status
   7 with no writes.
   - `test/plugin_scaffold_test.dart`:
     `a blank answer cancels with status 7 at the first prompt`,
     `a blank answer cancels with status 7 mid-flow`.
   - `test/src/services/plugin_scaffold_service_test.dart`:
     `declining the apply confirmation cancels with status 7`.

10. **Validation read-only** — package tree byte-identical after any verdict;
    no invocation writes anywhere.
    - `test/plugin_validate_test.dart`:
      `validation writes nothing inside or outside the package`.
    - `test/src/plugin/plugin_package_validator_test.dart` (group `common`):
      `leaves the package tree byte-identical`.

11. **Validation verdicts** — intact exits 0; diagnostics exit nonzero with
    every diagnostic in deterministic order; ineligible root and ambiguous
    detection are usage refusals, never guesses.
    - `test/plugin_validate_test.dart` (group `eligibility refusals`, all
      status 4): `refuses a missing package root`, `refuses a file package
      root`, `refuses a blank package directory`, `refuses a directory
      without any target marker`, `refuses ambiguous detection naming
      --target`, `refuses undetected target naming --target`,
      `an explicit --target still requires an eligible root`.
    - `test/plugin_validate_test.dart` (group `verdicts`):
      `validates an intact detected portable package`,
      `detects claude and antigravity without --target`,
      `honors an explicit --target over detection`,
      `a mismatched explicit --target is a verdict, not a guess`,
      `reports every diagnostic and exits 2 on an invalid package`,
      `a warning-only package still exits 0 and lists the warning`,
      `--format json emits the versioned envelope`,
      `--format json failure carries the same envelope payload`.
    - `test/plugin_validate_test.dart` (group `linked roots`):
      `a linked package root is a usage refusal, not a verdict`.
    - Deterministic diagnostic order is asserted exactly by
      `corrupted golden variants produce their diagnostic codes` (ordered
      code lists) and `reports every diagnostic and exits 2 on an invalid
      package`.

12. **Boundary** — no Pack registration, harness publication, client state,
    enablement, lifecycle enrollment, or removal of any original.
    - `test/src/services/plugin_scaffold_apply_test.dart`:
      `publication enrolls no pack, lifecycle or client state` (the complete
      `.agent-resource` footprint is authoring receipts only; banned state
      path names absent; published tree is exactly the emitted package),
      `apply binds the reviewed snapshot offline, publishes and cleans it up`
      (zero provider/acquisition traffic at apply; the acquired workspace
      the snapshot was reviewed from is untouched).
    - `test/src/plugin/plugin_boundary_test.dart`: the whole boundary-
      detection suite (`the walk never traverses a link`,
      `the contained walk never traverses a link`, …).
    - `test/src/services/plugin_scaffold_remote_test.dart`:
      `declining acquisition authorization performs no network exchange`.

## Safety failures

Each named regression:

- **Containment escape in an import path** —
  `test/src/plugin/plugin_import_mapping_test.dart`:
  `a ./ command escaping the source refuses without asking`,
  `a ./ command dependency that is a link refuses without asking`,
  `a missing ./ command dependency refuses without asking`,
  `inventory refuses a linked Skill source directory`,
  `inventory refuses a linked MCP file`,
  `refuses unsafe, reserved and colliding supporting paths` (merge contract);
  `test/src/services/plugin_scaffold_remote_test.dart`:
  `refuses an unsafe MCP path inside a remote source`.
- **Archive traversal in a remote snapshot** —
  `test/src/services/acquisition_service_test.dart`:
  `rejects archive traversal before writing outside the workspace`
  (asserts nothing is written outside),
  `extracts tar.gz and rejects linked archive entries`,
  `rejects duplicate archive members instead of overwriting`;
  `test/src/plugin/remote_models_test.dart`:
  `refuses unknown fields and unsafe staged paths`;
  `test/src/plugin/remote_snapshot_store_test.dart`:
  `a single staged file publishes under its safe name`.
- **Duplicate component names** —
  `test/src/plugin/plugin_import_mapping_test.dart`:
  `refuses duplicate Skill and server names across selections`;
  `test/src/services/plugin_scaffold_remote_test.dart`:
  `refuses duplicate component names across local and remote sources`;
  `test/src/plugin/plugin_import_test.dart`:
  `a fresh Skill claiming an imported name is a merge conflict`;
  `test/src/plugin/plugin_package_emitter_test.dart`:
  `rejects duplicate MCP server names`, `rejects duplicate skill names`.
- **Case-variant destination collisions** —
  `test/src/services/plugin_publication_service_test.dart`:
  `refuses a case-variant sibling collision`,
  `refuses case-variant package path collisions`;
  `test/src/services/plugin_scaffold_apply_test.dart`:
  `a case-variant sibling refuses publication`.
- **Symlinked destinations** —
  `test/src/services/plugin_publication_service_test.dart`:
  `refuses a linked destination and leaves the link untouched`,
  `refuses a destination beneath a linked ancestor`;
  `test/src/plugin/no_replace_directory_move_test.dart`:
  `refuses a linked destination and leaves the occupant untouched`;
  validation-side link escapes are under *validation reads escaping the
  package root* below.
- **Oversized payloads** —
  `test/src/plugin/plugin_import_mapping_test.dart`:
  `an oversize Skill file refuses the import`;
  `test/src/services/acquisition_service_test.dart`:
  `enforces direct-file input limits and acquisition deadlines` (64 MiB
  input limit);
  `test/src/plugin/remote_models_test.dart`:
  `budgets match the remote review contract` (remote payload/staged-file/
  materialized/entry/depth budgets are contract constants enforced inside
  `remote_import_acquisition_service.dart`).
- **Budget exhaustion mid-inventory** —
  `test/src/plugin/plugin_import_mapping_test.dart`:
  `a Skill tree beyond the depth budget refuses the import`,
  `inventory refuses an MCP document over the entry budget`,
  `inventory refuses a TOML document over the depth budget`.
- **Redaction correctness under adversarial values** —
  `test/src/plugin/plugin_import_mapping_test.dart`:
  `adversarial env values carry only portable placeholders`,
  `credential and reference material refuses without asking`;
  `test/src/mcp/mcp_redaction_test.dart` (whole suite, including
  `redaction is idempotent` and `isReference recognizes only whole
  references`);
  `test/src/plugin/plugin_import_test.dart`:
  `MCP imports never carry literal credential values`;
  `test/src/services/plugin_scaffold_service_test.dart`:
  `displayContent carries exact bytes with secrets redacted`.
- **Validation reads escaping the package root** —
  `test/src/plugin/plugin_package_validator_test.dart`:
  portable group (`refuses a plugin.json link that resolves outside the
  root`, `refuses a skills link that resolves outside the root`, `skips a
  Skill whose directory link escapes the root`, `skips a Skill whose
  SKILL.md link escapes the root`, `refuses an mcp.json link that resolves
  outside the root`, `refuses an extension directory link that escapes the
  root`, `refuses any nested package link that escapes the root`);
  claude group (`refuses a manifest link that resolves outside the root`,
  `refuses an .mcp.json link that resolves outside the root`, `refuses a
  skills link that resolves outside the root`, `skips a Skill whose
  directory link escapes the root`, `refuses any nested package link that
  escapes the root`, `follows package links that stay inside the root`);
  antigravity group (`refuses a plugin.json link outside the root`,
  `refuses a skills link outside the root`, `refuses a dangling link
  outside the root`);
  `test/plugin_validate_test.dart`:
  `a linked package root is a usage refusal, not a verdict`;
  `test/src/plugin/plugin_boundary_test.dart`: `the walk never traverses a
  link`, `the contained walk never traverses a link`, `the contained walk
  never starts through a linked ancestor`.
- **Cross-filesystem publication refusal** —
  `test/src/services/plugin_publication_service_test.dart`:
  `a cross-filesystem move refusal cleans staging and copies nothing`
  (also `an unsupported platform refusal cleans staging` for the sibling
  refusal path); the move itself is covered by
  `test/src/plugin/no_replace_directory_move_test.dart`.
