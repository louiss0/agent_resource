# ADR 0007: Instruction resource terminology

- Status: accepted
- Date: 2026-12-29

## Context

ADR-0004 used **Instruction resources** as the closed transfer-family label
for Skills, Prompts, and Agent definitions. Instruction inspection and
visualization need a broader term for resources whose primary consumable
content is instructions, including Context files. Context files ordinarily
derive applicability from harness-recognized placement rather than required
metadata, while the other members use native metadata or structural
declarations, but their publication and ownership lifecycle also differs.

## Decision

Broaden **Instruction resources** to mean Skills, Prompts, Agent definitions,
and Context files. The term remains exclusive: MCP registrations, Plugins,
hooks, Context templates, and other content are not Instruction resources
merely because they contain instructions.

Introduce **Transferable instruction resources** for the subset that resource
transfer can move or convert as file/directory-oriented units: Skills,
Prompts, and Agent definitions. ADR-0004's transfer behavior is unchanged.
Context files remain outside that subset because Context injection is one-shot
publication and injected destination files are not tracked as transfer units.
Metadata differences describe authoring and recognition forms; they are not
the transfer boundary.

## Consequences

The terminology in ADR-0004 is superseded, but its transfer semantics remain
authoritative. Transfer UI, manuals, and guides use **Transferable instruction
resources** for the closed Skill/Prompt/Agent family. Visualization and other
read-only instruction analysis may use the broadened **Instruction resources**
term. Future Context transfer support requires an explicit lifecycle decision;
it is not implied by the broadened vocabulary.
