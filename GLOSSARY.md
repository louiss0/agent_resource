# Agent Resource

Agent Resource manages resources consumed by AI coding harnesses while preserving their native formats and compatibility differences.

## Directories

**Process working directory**:
The actual current working directory of the Agent Resource process. It is invocation state, not an operation context that a command option can override.

**Scan directory**:
The directory from which resource inventory begins. In project scope it also begins the bounded ancestor chain used for project inventory; it is not necessarily the project root.

**Operation directory**:
The directory a command treats as the location of one inspection, authoring, configuration, pack, or lifecycle operation. Relative operation paths and, when applicable, the operation's project or state context are evaluated from it, but it does not change the process working directory.

**Project directory**:
The directory within a project whose context selects project discovery, project-scoped state, or native-configuration meaning. It need not be the project root, but an explicit project root must contain it.

## Diagnostics

**Diagnostic side channel**:
Opt-in operational logging delivered on stderr without replacing contractual command output. It is silent by default.

**Verbosity count**:
The parsed number of verbose occurrences: zero is silent, one enables operational records, two enables external-effect debug records, and three enables transaction/store trace evidence.

**Event identity**:
A stable dot-separated attribute naming one operational event, such as `acquisition.started`. Messages are human-readable; event identities are machine-stable.

**Diagnostic attributes**:
Structured operational metadata using snake_case names. Attributes exclude secrets, credential values, instruction bodies, plan bodies, environment values, full argv, and provider response bodies.

**Failure category**:
An application-owned summary of a failure phase or outcome, used instead of arbitrary exception text in diagnostics.

## Language

**Resource**:
A skill, prompt, agent definition, MCP server configuration, plugin, or context file that a coding harness can consume.

**Instruction resources**:
Resources whose primary consumable content is instructions for a coding harness: Skills, Prompts, Agent definitions, and Context files. Context files ordinarily derive applicability from harness-recognized placement rather than required metadata, while the other members use native metadata or structural declarations for identity, selection, invocation, or behavior. The term excludes MCP registrations, Plugins, hooks, Context templates, and other instruction-bearing content even when those resources contain instructions.
_Avoid_: behavior resources, agentic resources

**Transferable instruction resources**:
The subset of Instruction resources that resource transfer can move or convert as file/directory-oriented units: Skills, Prompts, and Agent definitions. Context files are excluded because Context injection is one-shot publication and injected destination files are not tracked as transfer units.

**Portable Plugin**:
A package conforming to a published Agent Plugins specification. It is distinct from a source Pack and from a harness-native plugin format.

**Plugin discovery root**:
The selected directory of a catalog-less Pack in which to look for Portable Plugins. It is an inventory boundary, not necessarily the root of a Plugin package.

**Plugin cutover**:
The optional retirement of the original resources after migration to a Portable Plugin, distinct from creating the package.

**Reviewed migration snapshot**:
The exact remote source content and evidence bound to a Plugin migration review. It is not an installation snapshot or an update source.

**Plugin availability**:
The presence of a Portable Plugin package and marketplace registration for a consuming harness to discover. Availability establishes neither client installation, enablement, loading, nor authentication.

**Client installation handoff**:
An explicit delegation to a consuming harness's own installation mechanism so that the harness may materialize and manage a Portable Plugin in its client-owned state. It is not direct manipulation of that state nor proof of runtime activation.

**Project enablement entry**:
The exact project configuration setting that declares whether a local-marketplace Plugin is enabled for a trusted project. It is a selected configuration unit, not ownership of the containing file or proof of effective precedence.

**Harness-specific publication**:
The copy and registration state Agent Resource creates for one consuming harness. It establishes neither usability in another harness nor client installation or runtime activation.

**Owned publication unit**:
The exact copy or configuration entry Agent Resource creates and manages for one harness-specific publication. It never includes unrelated entries in the containing file nor state owned by a consuming harness.

**Recovery selector**:
The stable reference to one owned unit and its fingerprinted evidence for recovery review. It identifies the state under review; it is not approval to restore and never widens ownership to the containing file.

**Compatible portable subset**:
The portable Plugin behavior a selected harness is qualified to consume without conversion. It is a compatibility boundary, not a claim of full Agent Plugins conformance.

**Direct filesystem activation**:
A harness installation mode in which placing a Plugin in a discovery root can make it active without a separate enablement step. Such placement is activation, not mere availability.

**Shared activation**:
Plugin content or configuration placed in repository scope with the intent that collaborators may receive or activate it. It is distinct from activation on the installing user's machine.

**Prompt**:
Reusable instructions intended for explicit user invocation rather than automatic model selection through a harness's normal skill-invocation mechanism. A Prompt's argument and execution semantics depend on its applicable profile.

**Skill-backed prompt**:
A skill recognized as a Prompt for a selected Harness through that Harness's native controls disabling automatic model invocation, without a separate Agent Resource classification label.

**Global prompt**:
A harness-neutral, Skill-backed prompt intended for cross-project use and configured for manual-only invocation by the supported consuming harnesses. A harness-specific prompt installed at user scope is not, by scope alone, a Global prompt.

**Global-compatible prompt form**:
A Prompt representation documented to support shared manual-only use across the supported Harnesses, independently of its installation scope or actual cross-project availability.

**Harness-specific prompt**:
A Prompt authored for an explicitly selected harness's native conventions and supported fields, independently of whether it is available in one project or across projects.

**Native prompt template**:
A harness-native instruction template expanded on explicit user invocation, distinct from a Skill-backed prompt and subject to its own substitution semantics.

**Named native field**:
A documented native field of one resource kind and profile, supplied by name to a shared authoring operation. An unsupported field is refused with the supported names rather than ignored.

**Supported native field matrix**:
The documented set of named native fields for one resource kind and profile, with their value shapes, requiredness and supported clearing or inheritance. Accepting one field name across profiles does not establish equivalent semantics.

**Authoring plan**:
A read-only proposal for a native authoring or conversion operation, carrying the proposed native content, the reviewed observations and a stable plan identity. Building one writes nothing.

**Authoring publication**:
The reviewed publication of one authoring plan into its native location. It never rebuilds the proposal: a changed plan, a changed source, an occupied target or an unverified authority refuses the publication.

**Author-only output**:
A published native output without an ongoing installation record. It is untracked, not inert: a harness may still discover a file placed in one of its native roots.

**Authoring receipt**:
The evidence of one authoring act for an unmanaged output. A receipt is not an installation record, it does not bind an update source and it never adopts a source or an output.

**Authoring recovery copy**:
The protected copy of the previous bytes of an edited, replaced or retired source. It is evidence of the earlier content, not an installation record, and it does not restore ownership of the source.

**Instruction draft**:
An application-owned, protected editing copy of instruction text retained until explicit discard or successful publication cleanup. A draft records authoring intent, not publication approval or installation ownership, and resuming it requires fresh current-state review.

**Editor interaction**:
One editing session over a protected instruction draft. It ends in an edited draft, an unfinished session, a hand-over of the draft as a body file, or a cancellation. It never grants permission to publish.

**Editor command**:
The operator's choice of the editor program and its arguments. It names one program and never carries an instruction to a command processor.

**Editor configuration**:
The parsed spelling of one editor as an executable and an argument vector. It names one program and never carries an instruction to a command processor. It is read from an explicit choice or from the `VISUAL`/`EDITOR` configuration variables.

**Saved-and-finished acknowledgement**:
The operator's confirmation that the edited instructions were saved and that the editing is over. It permits the draft to be read and reviewed; it is never a decision to publish.

**Authoring transaction**:
The versioned evidence of one ordinary authoring publication. It binds the reviewed plan, the published target, the reviewed source and the phase of the publication, and it is the authority of an interrupted publication. It is not an installation record.

**Recovery review identity**:
The digest of the current observations of one transaction and of the recovery it permits. It is the approval of one reviewed recovery or cleanup, and it is invalidated by any change of the observed state.

**Prompt pack installation**:
The installation of valid, supported skill-backed Prompts through the existing native Skill installation and its safety machinery. It keeps the Skill ownership record of the installed resource and it never adopts a standalone template or a Pi target.

**Prompt selection**:
The explicit selection of the Prompt resources of a pack for one or more requested targets. Every selected resource must be a valid Prompt in the view of every requested target, and the selection is refused as a whole when one resource does not qualify.

**Prompt scope**:
The declared and discovered Prompt sources of a pack. It holds the declared Skill entries, the declared Prompt entries and the Prompt discovery root. A declared catalog is authoritative, and the same source path declared twice is a conflicting declaration. The Prompt selection of a pack holds the sources of the scope that are a Prompt in a consumer view.

**Native Prompt view**:
The classification, the validity, the installation support and the diagnostics of one native source in one consuming harness. A source can be a Prompt for Claude and an ordinary Skill for Codex, and the view never states one universal classification.

**Native placement**:
The observed location context of a resource: project, user, uninstalled source, or unknown. Compatibility of a native form does not establish its placement, availability, or activation.

**Ownership-unverified observation**:
A discovered resource whose management authority could not be verified. Unverified ownership establishes neither a managed installation nor an unmanaged resource.

**Harness**:
An AI coding environment whose supported resources, native formats, and installation conventions determine how a resource can be used. A consuming harness is the harness whose native rules govern a particular resource view.

**Harness profile**:
An explicit compatibility target describing the resource conventions Agent Resource follows for a harness, with an identified documentation baseline.

**Documentation-targeted**:
A compatibility claim based on an identified official documentation baseline, without implying that the native harness behavior has been runtime-verified.

**Runtime-verified**:
A compatibility claim supported by a recorded check of a specific behavior on an identified harness release, client, and operating-system environment.

**Skill destination**:
The storage convention selected for a skill: Claude-specific, Codex-specific, or shared. Destination is independent of installation scope and consuming harness compatibility.

**Shared destination**:
Skill storage intended for use by multiple compatible harnesses, without exclusive harness ownership or a guarantee that every harness discovers it.

**Installation scope**:
Whether an installation belongs to one project or the user's cross-project environment, independently of its destination and consuming harnesses.

**Discovery occurrence**:
A resource candidate found at a location and installation scope, with any known consuming-harness relationships recorded separately; discovery alone establishes neither validity nor management ownership.

**Managed installation**:
A particular resource installation that Agent Resource has created or explicitly adopted and tracks for lifecycle operations; its identity is tied to its recorded installation location, not merely its name or source.

**Copied installation**:
A managed installation whose resource contents are a separate copy owned for lifecycle management, rather than a link to a user-owned source.

**Canonical skill installation**:
A managed skill installation whose owned contents are shared with consuming harnesses through explicitly tracked exposures, without assigning competing ownership of those contents to each harness.

**Harness exposure**:
A recorded way a harness can discover an installed resource, directly or through an associated link; an exposure does not establish that the harness loaded or activated the resource.

**Linked installation**:
A managed installation that owns only a link entry pointing to a resource; its target remains outside that installation's ownership.

**Installation baseline**:
The recorded state of a managed installation against which later changes are assessed; copied installations track their owned contents, while linked installations track the owned link entry separately from target-content observations.

**Recovery backup**:
A retained prior state of a managed installation that can support verified restoration; a linked installation's backup preserves the link, not a historical snapshot of its target.

**Managed replacement**:
Replacing the owned entry at a recorded installation location while continuing the same managed installation identity.

**Conversion lineage**:
The recorded relationship between a source resource and its converted successor, preserving their history without treating distinct installation locations or native forms as one managed identity.

**Conversion restore**:
An explicitly reviewed reversal of a completed conversion using retained source evidence, distinct from recovering an interrupted conversion or automatically adopting an unmanaged resource.

**Coordinated transaction reservation**:
The persisted claim of one pending coordinated conversion over its source and target participants, their installation identities, and their native names. The reservation is held by the recorded evidence rather than by the current occupant of a path, so a changed or missing occupant neither releases it nor proves the path free.

**Participant reference**:
The immutable intent of one coordinated conversion published in the scope that does not coordinate it, so that the reservation is visible to a mutation that cannot reach the coordinating scope. A participant reference is a discovery hint, never permission to act in another scope.

**Mutation plan**:
A reviewable proposal for changing a resource installation and its management records, based on observations rather than reserved filesystem state or permission to bypass safety checks.

**Resource origin**:
Where a resource came from, distinct from where it is installed; an origin may be unknown, declared, or supported by recorded evidence.

**Pack**:
A resource collection offered by a source, which may contain Skills, Agent definitions, or multiple resource types. Its available contents are distinct from the subset installed by a user; it is not itself an individual managed installation.

**Skill pack**:
A Pack offering Skills, often identified by its source repository owner and name, such as `mattpocock/skills`; the source may also offer other resource types.

**Reviewed resource inventory**:
The resource paths known at a Pack's last successful review for a resource type, including paths the user declined to install. Skills are identified by resource-folder paths and Agent definitions by native file paths; this inventory is distinct from installation ownership and installed-version state.

**Recorded snapshot ref**:
A reference to a retained historical installation snapshot, associated with the source evidence and content needed to identify that historical state. It selects a rollback version independently of the current meaning or availability of an upstream Git ref.

**Unmanaged resource**:
An existing resource that Agent Resource may discover and inspect but has not created or explicitly adopted for lifecycle management.

**Adoption**:
An explicit action that brings an existing unmanaged resource installation under Agent Resource's management.

**Resource transfer**:
The reviewed movement of a resource from one harness, scope, or native occurrence to another, with target verification before source retirement. Conversion may be part of transfer, but transfer is distinct from copying, installation, adoption, and exposure management.

**Whole-installation transfer**:
A managed resource transfer whose unit is the complete managed installation: installation identity, content, exposures, derived artifacts, backups, lineage, and lifecycle records move together. Moving only one harness exposure is exposure management, not transfer.

**Transfer-specific MCP exception**:
The deliberate transfer-only boundary in which an MCP registration may move as a managed or unmanaged shared-file entry without prior adoption and without the ordinary risk acknowledgement, while entry-only preservation, validation, fresh-state checks, and credential redaction remain mandatory.

**Agent definition**:
Native configuration and instructions describing a specialized agent for a harness, distinct from a skill or persistent context file.

**Agent role binding**:
A native registration associating a named agent role with configuration sources and inheritance context, distinct from a standalone agent file.

**Common Pi Agent profile**:
Agent Resource's shared declaration contract for the two selected Pi subagent extensions, not a Pi-core format or a claim of identical runtime behavior.

**Parent configuration change**:
An explicitly requested change to harness settings shared by the parent session and potentially multiple agents, distinct from changing one agent definition.

**Agent composition**:
Constructing an agent definition from supported declarations and resource references while preserving the consuming harness's semantics; it does not imply runtime orchestration.

**Agent portability**:
The extent to which an agent definition's requirements and behavior can be represented in another harness, including altered, lost, or unverified semantics.

**Agent authoring**:
Creating, cloning, editing, or composing a native Agent definition without implying cross-harness conversion or runtime orchestration.

**Operation request**:
A bounded, versioned JSON document selecting one explicit operation, native source/target, context, declarations, and field-specific decisions; it is not a universal Agent schema.

**Plan identity**:
The stable identifier of a Mutation plan, bound to its request and relevant source, target, reference, parent, and decision observations rather than timestamps or random transaction IDs.

**Conversion field account**:
The per-field evidence for Agent portability, recording represented, altered, inherited, unresolved, unrepresentable, or deliberately omitted declarations and their native provenance.

**MCP server registration**:
A named native configuration entry declaring one Model Context Protocol server for a consuming harness. It is configuration, not content: it lives inside a shared native file, can name a local executable or a remote endpoint, and can carry credential references. Managing it never implies launching or connecting to the server.

**MCP server entry**:
The managed unit of MCP support: one named server registration at one harness, one scope, one native configuration location, and one server name. A location without an ownership record is unmanaged.

**MCP transport**:
The declared way a server is reached: stdio through a command, or streamable HTTP through a URL. A registration selects exactly one transport, and validation rejects fields that do not belong to the selected transport.

**Exposure note**:
A deterministic, source-qualified observation about a declared execution surface and its conditions; not a security score, effective-tool enumeration, or enforcement certification.

**Agent graph**:
A bounded set of typed native dependency nodes and relationship edges with declaration provenance, resolution bases, coverage, and relationship-specific blockers.

**Readiness**:
Whether complete static correctness, reference, destination, ownership, and field-decision checks permit a reviewed publication; never a claim of runtime activation or enforcement.

**Context file**:
Persistent project, folder, or user instructions placed at a harness-recognized location (such as `AGENTS.md` or `CLAUDE.md`) and consumed by a coding harness.
_Avoid_: Agent template, agent definition

**Context template**:
A named, reusable body of context instructions stored and managed by Agent Resource for editing and injection into target context files.
_Avoid_: Agent template, agent definition

**Validation**:
Checking a resource for correctness and conformance to its applicable specification and target harness requirements.

**Validation profile**:
An identified set of resource correctness checks that distinguishes specification requirements, product restrictions, and target-harness rules.

**Linting**:
Identifying suspicious, inconsistent, or discouraged resource patterns that may still be valid.

**Effective configuration**:
The resolved safe preferences for one invocation, together with the user and
project configuration paths and each value's origin. It is a read-only view,
not a claim that a consuming harness applied the setting.

**Eligible preference**:
A durable setting Agent Resource can remember at user or project scope:
install targets, Skill installation method, or snapshot retention. Approvals,
adoption authority, destructive consent, risk acknowledgements, and
credentials are not eligible remembered values.

**Configuration publication**:
The trusted-local, cooperating-writer handoff of a reviewed configuration to a
live path through lifecycle coordination, private staging, backup/quarantine
evidence, and same-filesystem rename. It refuses detected unsafe or stale
conditions and makes no crash, power-loss, hostile-writer, or universal
metadata-fidelity guarantee.

**Value origin**:
Where one effective value came from: an explicit argument, project
configuration, user configuration, pack configuration, path detection, or a
built-in default.

**Resource-centered token visualization**:
The `tokens` and `view` subcommands on the Skill, Prompt, Agent, and Context
groups that resolve one Instruction resource through its native identity and
report exact local token counts for its instruction body only. It replaced
the removed top-level `visualize` group and its raw-path `--kind` surface
(ADR-0009).
_Avoid_: visualize group, raw visualization

**Visualization discovery**:
The read-only name- and path-based candidate search behind omitted-position
and name-position visualization commands. It traverses the same native
inventories as lifecycle commands, filters candidates by validity, scope,
and harness lens, deduplicates by normalized path, and never executes
resources, probes runtimes, mutates state, or claims activation.

**Resource-name resolution**:
The exact, case-sensitive, whitespace-trimmed lookup that maps one positional
name to visualization candidates. Identity is the declared native metadata
name when present, otherwise a deterministic filesystem fallback: Skill
directory name, Prompt template filename stem, or Agent definition filename
stem. There is no substring, prefix, fuzzy, or ranked matching.

**Visualization metadata**:
The parsed non-body fields of a Skill, Prompt, or Agent resource — frontmatter
or native definition fields — disclosed only under `--show-metadata`. It
never enters token counts, spans, or byte counts, and unknown fields are
reported as structured non-fatal warnings. Context files have no
visualization metadata.

**Harness/scope lens**:
The `--harness` and `--scope` filters that narrow visualization discovery,
validity, and known-metadata-field judgments to selected consuming harnesses
and installation scopes. A lens is an inspection filter, never a claim of
runtime activation or loading.

## Documentation

**Canonical command spelling**:
The user-facing invocation and reference-documentation spelling `agent_resource`. Package names or publication identifiers using hyphens do not create a second command spelling.
_Avoid_: agent-resource as a command invocation

**Manual page**:
Reference documentation for one command scope or one authored non-command topic.

**Manual root**:
A documentation directory that directly contains manual section folders such as `man1`, `man5`, and `man7`.

**Applicability-exhaustive reference**:
The documentation doctrine that every relevant manual category is mandatory for each command scope: examples, intentional exit statuses, cross-references, input descriptions, output contracts, interaction/cancellation behavior, safety/review semantics, files, and environment variables are authored when applicable, without meaningless filler when a category does not apply.

**Canonical exit-status taxonomy**:
The application-wide meaning of statuses 0–7: success; invocation or usage failure; invalid selected resource/configuration/package/native document; incomplete bounded processing; pre-mutation refusal or blocking; failed mutation with reviewed state restored; invalid/interrupted persisted evidence or required recovery; and user cancellation.

**Exact qualified executable**:
The native executable artifact that passed the release smoke and qualification gates in its operating-system build job.

**Digest-bound manual artifact**:
A generated manual tree plus evidence recording the digest of the exact qualified executable that generated it. Publication must verify that digest against the executable artifact before packaging.

**Operator-actionable file contract**:
The stable file locations a command user is expected to supply, inspect, or manage directly: explicit input/output paths, native resource or configuration documents, user/project configuration files, and exposed state/evidence locations. Transient journal, staging, quarantine, and backup internals are implementation custody documented by the state and lifecycle manual pages, not repeated as command-local file entries.

## Plugin import

**Import source**:
One occurrence of `--import-skill`, `--import-agent`, or `--import-mcp` naming where one resource or resource container comes from: a local path or a remote repository URL. An import source is a locator, never a selection by itself.

**Canonical remote locator**:
The remote URL as the single source of truth for repository, ref, and path within the repository. No parallel ref or subpath fields exist, so nothing can contradict the URL. Any git-reachable host is a valid container locator because the git protocol carries no provider inference; provider-native tree and blob grammars are recognized on the documented SaaS hosts, and exactness everywhere else uses the locator fragment convention.

**Exact import locator**:
A locator identifying exactly one resource: a local path ending at the skill folder, a local path ending at the agent file including its extension, a remote tree or blob URL, or any remote URL carrying a locator fragment. Exactness is what makes a decision-free import possible.

**Locator fragment**:
The application-owned, host-independent `#`-suffix convention on a remote URL. `#<ref>:<path>` addresses exact content at one ref and path, and `#<ref>:<path>@<key>` addresses one MCP server entry inside the addressed document. It is never part of what a browser, provider, or git remote resolves.

**Container locator**:
A locator identifying a source that must be inventoried before selection: a remote repository root URL, or a local MCP configuration file. Inventory never selects; selection is explicit and interactive, and a non-interactive run that reaches one fails with diagnostics naming the required decision.

**MCP server key fragment**:
The server-key carrying form of a locator fragment, identifying exactly one server entry inside the addressed configuration file — `#server-key` on a provider-native blob URL, or the `@<key>` component of a host-independent locator fragment.

**Pure copy**:
The import publication doctrine that nothing about the source survives publication: no manifest metadata, no sidecar, no update lineage. Provenance is run-time review and reporting evidence only, and a published plugin is indistinguishable from hand-authored content.

**Imported resource identity**:
The immutable natural identity of an imported resource: the skill folder name, the agent's native name as its harness profile determines it, or the MCP server key. Imported identities are never renamed, aliased, or rewritten; a name that cannot be used is a collision, not a rename opportunity.

**Import conversion**:
The full native conversion of a source resource into the form the plugin's target requires, across all supported harness profiles. Conversion is reviewed field by field; safety-significant omissions are refused outright, never approved.

**Target fitness**:
The representability of an imported resource in the plugin target's envelope after conversion and documented-equivalent mapping. Every resource kind is subject to it, not only agents; what the target cannot express is a validation failure detected as early as the target is known. An agent import into a target without agent support is the earliest-detectable instance.

**Import collision**:
A same-kind namespace collision between selected imports, or between an import and a fresh scaffolded resource. Collisions are never merged, overwritten, or aliased. Interactive repair offers deselection of an import always, and renaming of a fresh resource only — renaming is collision repair for not-yet-authored content, never a mutation of imported identity.

**Import approval**:
A per-resource blanket approval, bound to one named resource, covering its non-safety conversion omissions. It is explicit and per-resource precisely so that no approval covers unknown or unreviewed resources.

**Import mode orthogonality**:
The rule that import flags are valid in every scaffold mode — interactive, `--no-interactive`, and `--schema` — and modes never prohibit them. What differs is validation posture: interactive mode asks and repairs, while non-interactive validation fails with precise diagnostics naming each decision it could not make. It never silently defaults and never silently skips.
