# Domain Docs

## Layout: single-context

- `GLOSSARY.md` at the repository root: domain vocabulary.
- `docs/adr/`: architectural decision records.
- `docs/agents/mamba-generators.md`: driving the `mamba` scaffolding CLI.

## Lifecycle module map

`lib/src/services/lifecycle_state_service.dart` is a large facade over the
collaborators in `lib/src/lifecycle/` (`backup_store.dart`, `ledger_store.dart`,
`transaction_journal.dart`, `transaction_completion.dart`,
`management_documents.dart`, `lifecycle_models.dart`, `lifecycle_context.dart`).

- `LifecycleIO` (`management_documents.dart`) is the filesystem seam: tests
  inject failures by subclassing it and overriding `rename`/`write`.
- `LifecycleContext.log` carries the injected `AppDiagnostics` logger;
  `LifecycleStateService(log:)` defaults to the shared silent logger.
- `runMutation` is the mutation envelope emitting `lifecycle.mutation.*`.

## CLI composition

- Composition root: `lib/agent_resource.dart` (`createExecutor` wires commands,
  `ManualCommand`, and `authoredPages`).
- Shared command bases: `AppCommand` (`lib/diagnostic_executor.dart`),
  `GuidedCreateCommand` (`lib/src/authoring/guided_create_command.dart`),
  `McpMutationCommand` (`lib/mcp_lifecycle_commands.dart`),
  `McpEvidenceCommand` (`lib/mcp_recovery_commands.dart`), and
  `LifecycleActionCommand` (`lib/lifecycle.dart`).
- Manual reference docs: `lib/src/manual_docs.dart` (shared builders/envs),
  `lib/src/manual_pages.dart` (authored section 5/7 pages), and
  `test/manual_documentation_test.dart` (applicability matrix and example
  validation).
- Release manual artifacts: `tool/manual_artifacts.dart` (generate/verify
  SHA-256 digest-bound manual trees).

## Before exploring

Read the root glossary and ADRs relevant to the area being explored.

If these files or directories do not exist, proceed silently. Do not
flag their absence or suggest creating them upfront. The domain-modeling
skill creates them lazily when terms or decisions are resolved.

## Use the glossary's vocabulary

Use defined domain terms in issue titles, proposals, hypotheses, and test
names. Avoid synonyms the glossary explicitly excludes.

If a needed concept is missing, reconsider whether it belongs to the
project's vocabulary; note genuine gaps for domain-modeling.

## Flag ADR conflicts

Surface contradictions explicitly instead of silently overriding decisions:

> Contradicts ADR-0007 (...), but worth reopening because…
