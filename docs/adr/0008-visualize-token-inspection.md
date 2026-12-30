# ADR-0008: Visualize token inspection design

Status: accepted (design locked via prototypes; backend, interaction, and
measurement decisions remain authoritative — the command surface, report
contract, and description toggle are superseded by ADR-0009)

## Context

Users need to inspect how instruction resources (Skills, Prompts, Agent
definitions, Context files per ADR-0007) tokenize before publishing them.
Tokenization is model-specific; no universal exact tokenizer exists.

Key external constraints established by research:

- Claude's current tokenizer is unpublished. Exact local Claude tokenization
  is impossible; only the remote count_tokens API (count-only, credentials,
  content leaves machine) or clearly-labeled heuristics are available.
- Gemini models share the Gemma tokenizer (SentencePiece), exact locally
  possible but requires a second engine or FFI.
- OpenAI tiktoken encodings are implementable in pure Dart; the old Dart
  `tiktoken` package matched upstream Python tiktoken on a 32-case
  adversarial corpus but lacks o200k_base and offsets.
- `hf_tokenizers` FFI covers Hugging Face tokenizer.json broadly but its
  build hooks are incompatible with `dart compile exe`; adoption would force
  migrating the release pipeline from single-file executables to bin+lib
  bundles. Rejected for v1.

## Decisions

### Backend: phased pure-Dart

1. v1 ships a pure-Dart tiktoken adapter (cl100k_base first, o200k_base
   after), vocabulary embedded compressed in the executable. Single-file
   release preserved; fully offline.
2. EXACT OR ABSENT: no heuristic or estimated tokenization ships at all.
   A labeled estimate is still a false number. Unsupported providers are
   omitted from the picker; requesting one fails with a plain explanation
   (e.g. Claude's tokenizer is unpublished — exact local visualization is
   impossible). Claude and Google/Gemini are explicitly out of scope.
3. Exactness claims are per-profile capabilities, never global: every report
   states tokenizer profile, basis (exact local / provider),
   and capabilities (count, ids, boundaries, offsets).
4. Supported exact profiles are the tiktoken-family byte-level BPE set:
   openai:cl100k_base and openai:o200k_base (v1), then mistral:tekken,
   qwen, deepseek, glm, kimi as incremental data packs. All share one
   pure-Dart engine (regex pre-split, byte-level BPE merges); each lab
   contributes only a data pack (regex pattern, merge ranks, special-token
   policy) plus golden validation against that lab's reference
   implementation (Python tiktoken, mistral-common, or the lab's published
   tokenizer). Open-weight labs must publish tokenizers to run their
   weights, so exact local support is guaranteed obtainable for them.
   Vocabulary files require a per-lab license check before embedding
   (Mistral core models are Apache 2.0).
5. FFI adoption is deferred, not foreclosed. Revisit only if exact coverage
   outside the byte-level BPE family becomes a hard requirement.
6. Validation: golden differential tests against Python tiktoken across an
   adversarial corpus (Unicode, contractions, whitespace, CJK, emoji, CRLF).
7. Byte offsets are UTF-8 file-relative; derived by cumulative token-byte
   lengths. No line-ending normalization before tokenization.

### Architecture

`TokenVisualizationService.visualize(request) -> report` — a deep module
separating instruction document resolution, tokenizer registry/adapters,
and span/report generation. `lib/visualize.dart` is the thin command layer.

### Measured region: body only

Frontmatter is NEVER tokenized. It is harness metadata, not instruction
content. Instead: frontmatter `name` renders as the viewer title;
`description` is toggleable and reported in characters (never tokens).
Stats, gutters, and ratios measure the instruction body only.

### TUI interaction (locked via interactive prototype)

- Passive scrolling viewer; zebra alternating token fills.
- Stats region: labeled dashboard grid (tokens/chars/bytes/lines/chars-per-tok/
  basis) + composition/scope row; scope line always states "body only,
  harness overhead excluded".
- Line gutter (line numbers + per-line token counts) toggleable with `g`.
- Description bar toggleable with `d`.
- Tokenizer selection: a focusable control embedded in the middle of the
  stats bar showing the active profile and its exact/heuristic status dot.
  Two focus contexts exist: file view vs tokenizer control. `tab`/`t` moves
  focus to the control; when focused, arrows/enter open the picker.
- The picker list itself is vertically centered in the viewport. Selection
  re-tokenizes live. `esc` returns focus to the file view.
- `--tokenizer <profile>` selects the initial profile at startup.

## Consequences

- Release pipeline unchanged (single-file executables).
- Binary grows by embedded vocabulary data (cl100k ~1-2 MB compressed).
- Heuristic profiles must never be visually confusable with exact ones.
- Provider-API counting adapters (remote, opt-in) remain possible future
  work behind the same registry seam.

## References

- Prototypes (throwaway): `tool/visualize_tokens_prototype.slideshow.html`,
  `tool/visualize_statsbar_prototype.slideshow.html`,
  `tool/visualize_final_prototype.html`
- ADR-0007 instruction resource terminology
