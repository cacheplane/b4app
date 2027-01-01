# Threadplane: streaming markdown parsing and rendering

Research date 2026-12-31. Read-only: files, `git log/show`, grep. No tests, builds or benchmarks were run, so every number below is quoted from code, commits or docs.

**Sources**
- TP = `/Users/blove/repos/angular-agent-framework`, main at ae616351a.
- PM = `@cacheplane/partial-markdown`. `/Users/blove/repos/partial-markdown` does not exist. The source is `/Users/blove/repos/cacheplane/packages/partial-markdown`, whose local checkout is 0.5.11 (history through 0.6.1). TP runs **0.6.2**, read from `TP/node_modules/@cacheplane/partial-markdown/dist/index.mjs`; "PM l.N" means that file.
- "(inference)" marks conclusions drawn from code rather than stated in it.
- PR numbers are from commit subjects. GitHub itself was not consulted.

---

## 1. How it works today

### 1.1 Data flow

```
adapter -> message {id, content, delivery:{generation, phase}}
  -> per-message document owner   classify: noop | append(suffix) | replace | violation
  -> parser text normaliser       LF only; shortens hostile space runs
  -> push parser                  committed state + throwaway open-line projection
  -> immutable snapshot           structural sharing: unchanged subtree = same reference
  -> native views                 Angular @for track type:id / React key type:id
```

There are two parser owners in Angular (the neutral `libs/content` and `chat-streaming-md`), and one in React (`libs/content`).

### 1.2 The parser (PM 0.6.2)

**Committed state is line-buffered.** `pushInternal` (l.1831) loops over characters; only `\n` commits a line, through `handleBlockLine` (l.940). The unfinished line stays in `lineBuffer`. State is an immutable value: flat `nodes[]`, `mode`, `stack`, `listStack`, `tablePending`, citation and link-definition maps (l.2-41).

**The open line is a throwaway projection.** `buildVisibleTree` (l.2263) runs the *same* block handler on a copy of the state with `optimisticInline` and `optimisticBlock` set. Committed state never sees the guess. Nodes that differ from committed are `streaming`; the rest keep their status.

**Identity.** `reconcile` (l.2287) matches the old visible tree to the new one by a string key of parser node ID + kind + parent parser ID + sibling index (l.2571; the lifecycle design doc states the same rule). The IDs line up because the open line is re-projected from the same committed `nextId` on every push. A node at the same place with a changed kind (paragraph becoming a table) is a "reinterpretation" that may inherit the public ID (l.2322). Renderers therefore key by `type:id`, not `id` alone. IDs are unique among live nodes of one parser and are not comparable between parsers (README).

**Fast paths**, which update one node without rebuilding the tree:
- `incrementalPlainTextEntry` (l.2421): a top-level, single-text-child paragraph on its first line, when the chunk has none of ``\ * _ ~ ` [ ] ! ( ) < > $`` or newline (l.2233).
- `incrementalTableTextEntry` (l.2440): the chunk and the cell's text so far must both match `^[A-Za-z0-9]+$` (l.2234). A space ends it, so an ordinary token such as `" word"`, or any second word in a cell, takes the full path.
- The paragraph path also ends as soon as the line has any formatting (it needs exactly one text child equal to the whole line buffer). It saves the parser's `reconcile` only: `materialize` or the projection still walks the whole tree afterwards.
- Code-fence text, list items, blockquotes and later paragraph lines have **no** fast path (inference from the conditions).

**Immutable output.** `materialize` (l.2701) turns the live mutable tree into snapshots, caching by node in a `WeakMap` with version tuples. An unchanged subtree returns the same object. It still visits the entire tree on every call.

### 1.3 Open and unterminated constructs

| Construct | While open | Reference |
|---|---|---|
| `**bold`, `_em`, `` `code `` | Drawn as formatted to the end of the line, only if content follows the opener directly | PM l.610, l.635 |
| Link, image | Not optimistic: literal `[text](url` until closed | l.673 |
| Inline math | Only when closed. `$` followed by a digit or space is not math (currency guard) | l.172-187, l.453 |
| Display math | Streams line by line | l.172-187 |
| Inline HTML | Withheld until closed, up to 4,096 chars | l.424 |
| Code fence | Code block from the committed opener line; a partial closer (1-2 marks) on the open line is hidden | l.1231-1263 |
| Table header | Becomes a table at the first closed cell, `^\s{0,3}\|[^|]*\|`; stays a table while waiting for the delimiter row | l.1637, l.971-998, l.1076-1085 |
| Table body row | A row of the table from its first `\|`, padded or truncated to header width | l.1004, l.1675 |
| End of stream | `finish()` flushes the buffer, demotes a header with no delimiter to a paragraph, completes nodes, emits warnings | l.1860-2004 |

### 1.4 The content layer (`TP/libs/content/src`)

- `document/transition.ts:25` `classify`: the whole streaming contract. Same = noop. New `generation` = replace. `startsWith` prior content = append the suffix (l.42). Otherwise a named violation: completed-to-streaming, change after completion, shrink, divergence. Policy is `throw` or `rebuild`.
- `document/create-owner.ts:25`: one lifecycle for JSON and markdown. If the parser throws, `derived = null` (l.95) and the last accepted snapshot survives; the next append rebuilds from it (l.88). **The error is still rethrown (l.96)**, and `chat-streaming-md` does not use this owner and keeps no such fallback, so a parser throw still reaches the UI (see Verification 6).
- `markdown/projection.ts:114`: a second structural-sharing pass producing an owned, frozen, parent-less tree, so vendor objects never leak. An exhaustive typed field table makes a new vendor field a compile error.
- `markdown/parser-text.ts:44`: the shared input normaliser (one door is still outside it: see Verification 6). Normalises CRLF/CR, including a pair split across chunks, and shortens repeated spaces in steps of 128 (`SPARE`, l.3) on "risky" lines only.
- `markdown/markdown-url.ts:2`: link policy (section 4).
- `messages/create-message-content.ts`: one parser per message id, plus separate reasoning and reasoning-run owners; `violationPolicy: 'rebuild'` (l.231). Projecting identical input returns the **same rows array and row objects** (contract l.77-82, implementation l.269). Parsers of removed messages are disposed (l.274, l.296).

### 1.5 Views

**Angular, neutral** (`TP/libs/angular/markdown/src/markdown.component.ts`): one recursive template. Root tracked by `document.generation` (l.50), nodes by `type:id` (l.70). An outlet directive keeps the embedded view and replaces its context, so text changes never recreate DOM. The context carries `root`, which is a new object on every change, so every retained view in the message is refreshed per update: DOM is kept, but unchanged blocks are not skipped.

**Angular, chat** (`TP/libs/angular/chat/src/lib/streaming/streaming-markdown.component.ts`, `.../markdown/markdown-children.component.ts:35`): a component per node type, overridable through a registry. Children are keyed by index; table rows by id. Each node is an OnPush component whose input is the snapshot node, so here an unchanged subtree really is skipped by reference. It is the only one of the three renderers that does this inside a message.

**React** (`TP/libs/react/src/markdown/markdown.tsx`): recursive `NodeView` (l.218) keyed `type:id` (l.239), root keyed by generation (l.138). Skipping happens at the row: `const Row = memo(RowView)` (`libs/react/src/chat/message-list.tsx:916`). `NodeView` is not memoised, so the *active* message re-renders its whole tree per update (from code, not measured). Adding `memo` alone would not fix it: `Markdown` builds a new `sources` Map on every render (l.124) and passes it to every node.

**Highlighting.** Neither markdown view colours code. Blocks carry `language-*`, and the guides give a Shiki replacement view that keeps plain text visible until highlighting finishes (`apps/website/content/docs/{angular,react}/chat/guides/markdown.mdx` l.176 / l.119). A small linear tokenizer exists for Answer UI listings (`libs/answer-ui/src/view/highlight.ts`), separate from markdown fences: "It is no parser... the work grows with the length of the text and with nothing else."

**Math.** The app supplies KaTeX. React memoises the HTML per formula (`useMath`, l.152); both fall back to the raw source on failure.

---

## 2. History

| Date | Commit / PR | What happened | Lesson |
|---|---|---|---|
| 2026-04-06 | d4dd70c7f #27 | `marked` + `innerHTML`, full re-render | Baseline; visible jank followed |
| 2026-04-10 | af82a4729 #104 | Signal write in the content classifier crashed streaming (NG0600) | Derived parsing state must not write into the render pass |
| 2026-04-10 | 99c746352 #107 | Bespoke append-only DOM renderer (485 lines, 38 tests), 16 ms throttle, final `marked` re-render | Two renderers for one text; complexity to hide a missing model |
| 2026-05-02 | 10fa1fa09 #186 | **Deleted it.** `content.slice(lastContent.length)` froze when content briefly shrank. Replaced by rAF-batched full reparse, plus a trace harness | Length arithmetic is not a delta protocol |
| 2026-05-03 | 2a1c56319 #191 | Throttle removed; it collapsed visible token streaming | A coalescer can erase the streaming it should smooth |
| 2026-05-04 | 9c976aff0 #193 | Swapped to the PM syntax tree + components; needed `materialize()` because the live root kept one reference | Mutable model for the parser, immutable snapshot for the UI |
| 2026-05-04/05 | 5db3b7b2e #195, 11cdf33c1 #197 | Restored tables and tasks lost in the swap; row component was skipped, found only in a live browser | List the feature matrix before swapping a renderer |
| 2026-06-12/19 | 3fd150fc6 #663, a8b0d9198 #723 | Tracking children by object identity recreated DOM per chunk; keyed by position; regression guard with a negative control | Atomic replay in e2e "structurally cannot catch" streaming churn |
| 2026-06-23 | 5f9d8f224 #726 | Lazy KaTeX. The same bump added HTML nodes with no view: text vanished | An unknown node type must still show its text |
| 2026-06-24 | b80c9feee #734 (PM 0.5.0/0.5.1) | Open line rendered before its newline; unclosed emphasis and code drawn formatted | Project, do not commit |
| 2026-06-27 | b5962e73e #739 (0.5.2) | Table header drawn at once. Before: text, blank, raw pipes, table | Hold one shape through the wait |
| 2026-06-30 | 50c38138e #743 | `finish()` ran when an `isStreaming` flag flapped, giving raw pipes; added a 600 ms finalise debounce | A timer that guesses completion is a stopgap |
| 2026-07-05 | 9b93953e6 #744 (0.5.3) | Body rows stream inside the table | |
| 2026-07-06 | 9ec0cd852 #751 | Prefix-based dedupe upstream dropped bare `\|` deltas: 48 pipes on the wire, 35 accumulated | Check accumulated bytes before blaming the parser |
| 2026-07-06 | 03a8c787f #768 | Torture set: list, fence, nested inline, quote | |
| 2026-07-07 | 46830e2 (PM 0.5.6) | Partial closing fences flashed inside code | Closers need optimism too |
| 2026-07-12 | **b7baa45f7 #803**, f30e4a495 #804 | Explicit `{generation, phase}`; every timer deleted; snapshot rewrites get a new generation | Completion is data from the producer |
| 2026-07-12 | 7aed073 (PM #29, 0.5.8) | One canonical tree and event graph; no synthetic `-1` nodes | Projected and committed nodes need one identity space |
| 2026-08-12 / 09-02 | PM #32 (0.5.9), #40 (0.5.12) | Fast paths for long open paragraphs and table cells | Appending plain text is the common case |
| 2026-09-01 | 11b7417e8 #946 | Fences split one backtick at a time are guarded in the consumer | Guard against a dependency downgrade |
| 2026-09-28 | fe2726b43 #1182, 226c5f2a4 #1183 | Framework-neutral owner in `libs/content`, native views over it | One model, thin platform views |
| 2026-11-08 | **cb9b45c19 #1480** | Per-message signals so a tail delta visits no historical markdown view | Isolate history from the tail |
| 2026-11-12/19 | PM 0.5.13, 0.6.0, 0.6.1; TP 298bdb924 #1655 | Intraword `_` literal; info string `meta`; indented code; paragraph indentation stripped | Agent text is full of `snake_case` |
| 2026-11-13/21 | 0421e2a02 #1584, 1d0842f8a | App supplies the math renderer; an optional peer import had broken `ng serve` | Pass heavy renderers in |
| 2026-11-15 | e45233d4a #1601 | Copy on finished blocks; replaceable node views | |
| 2026-12-13 | 4c98340ee #1730 | Code titles, never drawn partially at chunk sizes 1-8 | |
| 2026-12-24 | **8f0375e2e #1925** | A CR in a fence opener made the parser *throw*: React chat unmounted, Angular change detection broke. Fixed by LF normalisation at both owners | A parser error must not take down the transcript |
| 2026-12-24 | 6999854f1 #1940 | The same bug at a third parse site and in prose copy | One input path |
| 2026-12-24 | b41320652 #1943 | U+2028/2029 in a fence opener; regex `.` excludes them. Fixed in PM 0.6.2 | Only LF is a line end; say so in the regex |
| 2026-12-26 | f210dda96 #1966 | Hostile space runs shortened; one shared `createParserText` | Bound the regex input |
| 2026-12-31 | 2cfd5ebd0 #2044 | Answer UI examples in 4+ mark fences kept inert, since PM does not know longer fences | An unsupported syntax can become an activation bug |

Two dead ends were kept in design docs as rejected options: committing the table header eagerly (`docs/superpowers/specs/2026-06-25-partial-markdown-streaming-table-header-design.md`; projection-only was chosen), and any lifecycle behaviour that "depends on wall-clock timing" (`2026-07-11-streaming-markdown-lifecycle-design.md`).

---

## 3. Performance techniques in use

| # | Technique | Problem solved | Measured effect |
|---|---|---|---|
| 1 | Append only the suffix to a push parser | Full reparse per token | None recorded for the parser |
| 2 | Structural sharing; reference equality is the skip signal | Unchanged blocks re-rendered | `projection.spec.ts`: 0 nodes, arrays or definitions allocated on a cached graph |
| 3 | Per-message owners and signals; identical rows returned | Each tail token visited all history | #1480, 20 historical messages: 0 historical document visits, 0 classifier updates, 0 template updates, 1 tail classifier update, for both stable and cloned message wrappers. (The test now expects 2 tail updates, because #1920 also publishes a completion.) At #1480 the parent still compared every message's content on each pass; #2009 (2026-12-29) added the tail-only path. The test says none is "a total-work or timing claim" |
| 4 | Keys by position or `type:id`; retained views | DOM recreated per chunk; focus and selection lost | NG0956 warnings: 0 |
| 5 | Single-node fast paths for plain text | Tree rebuilt per character | None recorded |
| 6 | Linear inline scanning: openers count only if a closer exists later on the line | O(n^2) on unmatched marks | d31ca5e (only when no `]` follows; see Verification 7): 20,000 `[` about 2.9 s, 20,000 backticks about 1.5 s; both to about 3-4 ms. The `[` run took 20,491 ms on CI with coverage (f803905) |
| 7 | Run shortening before regexes | Regexes cubic in spaces: "one short line could take minutes" | Budgets: whole text < 1,500 ms CPU, char by char < 4,000 ms, 400,000 spaces < 1,000 ms (`parser-text.spec.ts`) |
| 8 | Memoised math per formula | Every formula typeset per token | None recorded |
| 9 | Heavy work outside the default path: KaTeX, highlighters, answer-UI tracker | Startup weight | 463,129-byte initial-load budget (#1743) |
| 10 | Coalescing where it helps | Many classifier runs per frame | #186 trace: 800 words, 5,092 chars: 982 tuple events, 2 value syncs, 9 classifier updates, 1 flush. The 982 to 9 reduction came from Angular `@let` identity gating upstream, not from the frame batch, which only merged 9 into 1. The doc calls it "a feature, not a bug" but leaves a follow-up for a "jumpy" feel |

There is **no** `requestAnimationFrame` batching or `content-visibility` in the markdown components (grep). Outside them, Angular chat has an experimental, opt-in windowed history (`ɵprovideMeasuredHistory`, `compositions/chat/measured-history.ts`, #1766), and sessions take an opt-in `throttle` in ms, off by default (see Missed 3).

---

## 4. UI and UX behaviours

**Stability while streaming**
1. Avoid raw syntax flashes: tables should not show as pipes, bold as asterisks, or a closing fence as backticks in the code. Links are the known exception (section 7).
2. A shape holds once shown: one table from the first closed header cell on, including the wait for the delimiter row. Before that cell closes, `| Name ` is still a paragraph with a visible pipe.
3. A partial body row at the end of a cut-off reply stays in the table.
4. Partial metadata is withheld: a code title is drawn only when the info string is complete.
5. Focus on a link in a table row survives streamed updates (`markdown.component.spec.ts:56`).

**Code**
6. Copy exists only when the block is complete; "Copied" lasts 2,000 ms. It is hidden until hover or focus and always visible on touch.
7. Copy yields the author's original text, not the normalised parser text.
8. Long code scrolls horizontally in Angular chat; the neutral views wrap. Scroll areas are keyboard-focusable.

**Tables**
9. A wide table scrolls inside its own container, with edge shadows as the cue.

**Fallbacks: never lose text**
10. HTML is escaped text. Failed math shows its source. A failed image shows its alt text; the failure is remembered per URL.
11. A blocked link stays as visible text with no target.

**Link policy** (`markdown-url.ts`)
12. Allow-list: `http`, `https` for links and images; `mailto`, `tel` for links only; plain relative URLs. Control characters and an ambiguous `&` or `:` are refused, which stops an entity-encoded scheme. An accepted URL is returned exactly as written.
13. Trust comes from provenance, never model text: "Never infer permission from model text" (`create-message-content.ts`, `answerUi`).

**Text**
14. `white-space: pre-wrap` keeps soft breaks and `overflow-wrap: anywhere` contains long tokens. This made stray paragraph indentation visible, so PM 0.6.1 strips it.
15. Task checkboxes are custom-drawn because disabled native ones are too faint.

---

## 5. How it is tested and measured

- **Chunk invariance** (PM c5995a9 #17): any split must give the same finished tree. Property tests plus an adversarial fuzzer. These compare *finished* trees, so they cannot see mid-stream flashes.
- **Intermediate-frame assertions**: `streaming-markdown.table-stream.spec.ts` feeds a realistic table 6 characters at a time, but asserts only that there is never *more than* one table and that no paragraph contains `| zone.js` (the last row). A vanished table or a raw header would pass that sweep; stricter checks exist at a few hand-picked prefixes. `streaming-fence.spec.ts` (chunk sizes 1-7) calls `finish()` and checks the **final** node types only, so it is not an intermediate-frame test.
- **DOM identity**: the first paragraph is the same element after a second arrives (`streaming-markdown.identity.spec.ts`).
- **Negative control**: the NG0956 guard first proves it can observe the warning, then asserts its absence (`streaming-markdown.ng0956.spec.ts`). Each step now uses a new `generation`, so it exercises parser replacement, not appended deltas.
- **Work counters rather than clocks**: `ProjectionWork` counts visits and allocations; #1480 counts visits, classifier updates and template updates.
- **CPU time rather than wall clock** where time is unavoidable (`process.cpuUsage`). Wall-clock limits were removed from the fuzz suite after flaking (f803905).
- **Live browser sampling as a release gate**: DOM sampled about every 16 ms, requiring `tables === 1` and `pipeParagraphs === 0`; the pre-fix baseline recorded `framesTableWithPipe = 2`.
- **Parser benchmark** (cacheplane `tools/bench-markdown-lib.mjs`, #38): five workloads (mixed; 96-passage prose; 32-level list; 24x32 table; references), three chunkings (whole, 64 bytes, per character), median with relative MAD and retained heap, baseline against candidate in paired worktrees. Manual workflow; artifacts expire after 7 days. **I found no recorded results**, so the gains of 0.5.9 and 0.5.12 are not quantified in the repository.

---

## 6. Lessons, platform-neutral

1. **Separate commitment from presentation.** Keep the committed parse conservative and draw the open line from a throwaway copy. Guesses can then be bold, and wrong guesses cost nothing. (PM 0.5.0-0.5.3)
2. **Completion must be data.** Carry generation and phase from the producer. A flapping flag caused raw pipes; the 600 ms debounce was replaced within two weeks. (#743, #803)
3. **Classify every update as noop, append, replace or violation.** Length arithmetic froze the UI. Decide what a violation does in advance: loud in development, rebuild in production. (#186, #803)
4. **Give the UI immutable snapshots with shared unchanged parts.** Then "did this block change?" is a pointer comparison. (#193, #1182)
5. **Key views by kind plus stable ID, never by object identity.** Kind must be in the key because a node may be reinterpreted. (#663)
6. **Isolate the tail.** Unchanged messages should cost zero visits, even when upstream hands over fresh but equal wrappers. (#1480)
7. **Make plain-text append O(1) in the tree, through every layer.** A parser fast path followed by a full snapshot walk is still O(tree). Extend the fast path to code lines, list items and later paragraph lines, which threadplane has not done.
8. **Bound the scanner.** Any "search for the closer" loop needs a precomputed last-closer index or a cap. The known cases came from fuzzing and hostile-line tests; I found no field report. (d31ca5e, 0.5.13, #1966)
9. **Normalise input once, at one door.** The CR bug was fixed at five places in two PRs (two parser owners, then the Angular block tracker, the block locator and prose copy) because each read the source for itself. Keep the original for Copy and append checks. (#1925, #1940, #1966)
10. **A parser failure must degrade to text.** Keep the last good snapshot; never let one message remove the transcript. This is the lesson, not what threadplane does: #1925 removed the known cause, and a new parser throw would still propagate. (#1925)
11. **Unknown nodes must render their text.** (#726) Angular chat still draws nothing for a type missing from its registry (`markdown-children.component.ts:81`), and a consumer's registry replaces the default set whole.
12. **Suspect the delta path first.** Compare wire and accumulated content before editing the parser. (#751: 48 against 35)
13. **Do not throttle below visibility.** Coalesce to the display's frames; a second, signal-side throttle was removed because it "collapsed visible token streaming", and the #186 trace shows an 800-word reply reaching the view in one flush, mostly because of identity gating upstream. Throttling itself survived as an option: the docs advise off or 16 ms first, 50 ms at most for chat. (#186, #191)
14. **Defer decoration.** Show plain code or formula source at once and upgrade it later without moving layout more than needed. Cache by content. (#1584, Shiki guides)
15. **Test the frames between.** Final-tree tests and atomic replay passed while users saw flicker. Feed 1-8 character chunks and assert the whole visible shape at every step, with a negative control. Threadplane's own sweep is weaker than this (section 5). (#723, #744)
16. **Count work; time only CPU.** Counters are stable on shared machines, wall clocks are not. (f803905, #1480)
17. **Record performance numbers with the change.** Threadplane built a good benchmark but left no results behind.
18. **Inventory features before replacing a renderer.** The parser swap briefly lost tables and task lists (chat 0.0.20 to 0.0.22). (#193, #195, #197)

---

## 7. Open problems and weak spots

**Cost (all inference from code, not measured)**
- Three whole-tree walks per push of the active message: `reconcile`, `materialize` or the projection, then React's `NodeView`. One long reply is roughly O(n^2) over its life even though history is free.
- `reconcile` runs `scalarDelta` (`startsWith` over the full text) for *every* matched node, not only changed ones (l.2316), and compares a changed text by `JSON.stringify` of both strings (l.2550).
- `appendNode` / `replaceNode` copy the entire node array (PM l.94, l.98); each code line concatenates the text so far (l.1231-1263).
- `classify` runs `startsWith` over the full content on every update.
- The projection visits every node each update (its `ProjectionWork.visits` counter, `projection.ts:205`); caching saves allocations and downstream work, not the walk.

**Parser gaps**
- Fences longer than 3 marks are not recognised (l.46), hence #2044.
- A fence inside a list item closes the list and attaches to the root (l.1033-1037); a fence in a blockquote is not parsed as code (l.1424-1454). Both are common in agent output.
- A blank line closes a list (l.1010-1013), so loose lists split into several lists. Each ordered one keeps its own `start`, so the numbers still read correctly.
- A leading blank line in a code block appears to be lost (l.1257; inference, not executed).
- No setext headings; tables need a leading pipe; no multi-line link titles (README).
- Links flash literal `[text](url` until closed, and the half-typed URL inside is itself drawn as a live link (see Missed 4).

**Structure**
- Angular still has two markdown renderers and the old `marked` helper (`streaming/markdown-render.ts`).
- Angular chat has no explicit formula cache, but does not need one per token: `html` is a `computed` on the node, and an unchanged formula keeps its node (`markdown-math.component.ts`). It typesets again when the node's status changes.
- No built-in highlighting for ordinary fences, so incremental colouring of streaming code is unsolved there.

**Not established**
- Real frame times, memory or parser timings for current versions.
- Any effect of 0.5.9, 0.5.12 or #1480 in milliseconds.
- The first pass only listed `/Users/blove/repos/chat-ui-bench`. It does hold measured numbers: see Missed 1.

---

## Verification

Second pass, 2026-12-31, by reading the cited code and commits. Nothing was executed. "l.N" is still PM 0.6.2 `dist/index.mjs`. Statements that were wrong are already corrected above.

1. **Commit conservatively, present optimistically: confirmed.** `pushInternal` (l.1831-1845) commits only on `\n`; `buildVisibleTree` (l.2263-2286) runs the block handler on a spread copy with both optimistic flags and never assigns the result to `state`. CHANGELOG 0.5.0 to 0.5.3 says the same ("Projection-only: the committed parse is unchanged"). Limits: display math and code commit line by line, and the guess is not always clean (Missed 4).
2. **Completion must be producer data: confirmed.** The body of 50c38138e says `agent.isLoading() && i===last` "flaps false mid-stream" and adds the 600 ms debounce. The lifecycle design (#803) says "There is no timer, debounce, or quiet-period inference". `transition.ts:25-49` implements the contract.
3. **History isolated from the tail (#1480): confirmed for views, corrected for total work.** The spec's counts are as quoted at the commit. (a) HEAD expects 2 tail classifier updates, one for the delta and one for completion. (b) #1480 did not make history free: its own comment says "Intentionally scan content on every checked composition pass". Only #2009 (09bfe6bc9) lets `#reconcileOwnedMarkdownRows` start at the last message, when `ɵonlyTailChanged` can prove the prefix immutable (`chat.component.ts:1631-1642`). (c) This is the Angular chat. React gets it from `createMessageContent` returning the same row object plus `memo(RowView)`, and `project()` still loops over all messages.
4. **Reference equality is the skip signal; key by position or kind + ID: partly corrected.** Structural sharing is real in `materialize` (l.2703-2743) and `projection.ts:204-265`, and the "0 allocations" test is as described (it also asserts `visits > 0`). But only Angular chat uses it to skip blocks *inside* a message. The neutral Angular view passes `root` through every template context, and React's `NodeView` is unmemoised with a fresh `sources` Map. The parser's match key also includes the parser node ID, which the report had left out.
5. **Delta arithmetic and throttling were dead ends: half corrected.** The freeze from `content.slice(lastContent.length)` is confirmed by the Findings appendix of `2026-05-02-chat-pipeline-redesign-design.md`. Two qualifications: suffix arithmetic is still used today (`transition.ts:46`), safely, because `startsWith` and a generation check come first; and #191 removed one redundant "hand-rolled rawMessages throttle" in `agent.fn.ts`, not throttling as such. `createSession({ throttle })` exists today (`libs/langgraph/src/runtime/create-session.ts:367`), off by default.
6. **One door for text, non-fatal parser failure: first half mostly confirmed, second half refuted as a description of the code.** 8f0375e2e says the parser "throws when a fence's opening line contains a CR", unmounting React chat. But:
   - `create-owner.ts:92-96` keeps the old snapshot and then rethrows. React calls `source.project(snapshot)` during render (`use-message-content.ts`), and the only error boundary in `libs/react/src` is `SurfaceBoundary`, for generated surfaces (`surface.tsx:69`). A new parser throw would unmount React chat again.
   - `chat-streaming-md` calls the parser inside a `computed` with no `try` (`streaming-markdown.component.ts:178-220`). `prior` is assigned after the push, so if a push advanced the parser and then threw, the next update would push the same suffix again.
   - One door is still outside `createParserText`: `libs/angular/chat/answer-ui/src/row.ts:128` only replaces CR, so the tracker parser of an authorised Angular message does not get the run shortening of #1966.
7. **Scanners need hard bounds: confirmed, and the d31ca5e fix is narrower than stated.** The numbers match its commit body. The `[` guard is `cursor.i < lastRBracket` (l.531), so it helps only when no `]` follows. `[` repeated n times and then one `]` still scans to the end for each opener in `matchLinkOrImage` (l.673), and then runs three label regexes. Many bare `<` (`matchAutolink`, l.719) and many `$x` openers with no valid closer (`findMathCloser`) are also one full scan each. These are readings, not timings. While streaming, the whole open line is rescanned on every push that misses the fast path, which adds another factor.
8. **The active message is still costly: confirmed, and somewhat worse than described.** `reconcile` alone makes several full traversals (`preOrder`, `postOrder`, `visiblePreOrder`, `construct`, then filters), and `scalarDelta` runs `startsWith` over the text of every node. The fast paths are narrower than "plain text" (section 1.2). Correction: the third walk applies to React and to the neutral Angular view, not to Angular chat. No timings exist for this path.
9. **Flicker needs intermediate-frame tests with a negative control: principle confirmed, evidence corrected.** a8b0d9198 says atomic replay "structurally cannot catch" the regression, and the negative control is real. But the 6-character table sweep and `streaming-fence.spec.ts` do not assert what the report said (section 5), so do not copy them as models.
10. **Suspect upstream delta merging: confirmed.** 9ec0cd852: "wire had 48 pipes, accumulation 35". The fix merges by declared event kind: deltas are always appended, snapshots are reconciled by prefix, and late chunks are dropped by canonical message ID, never by comparing text.
11. **Decoration is app-supplied with a plain fallback: confirmed.** `markdown.tsx:152-204` and `:525`; `ChatMathRenderer.render` returns null until KaTeX loads, on error, or when absent. The Shiki guide highlights only when `status === 'complete'` and returns `defaultView` until then, so streaming code is never coloured, and the block changes appearance once at the end. Correction: Angular math needs no separate cache (section 7).
12. **Count work, use CPU time, record results: confirmed.** f803905 quotes 3,184 ms and 20,491 ms on CI, and `parser-text.spec.ts` uses `process.cpuUsage`. No parser benchmark results were found in cacheplane's docs or commit bodies, or on the local benchmark branches. The statement does *not* extend to whole-chat performance, which was measured elsewhere (Missed 1).

---

## Missed by the first pass

### 1. Measured whole-chat numbers exist, in `/Users/blove/repos/chat-ui-bench`

`docs/stock037-native-findings-20261106.md` (commit e0be907, #195) reports stock Threadplane 0.3.7 (Angular), two days **before** #1480. Setup: M1 Max, headless Chromium 156, a 6,400-byte reply as 200 deltas at 50 ms, three rounds. Figures are the median of the three per-run maxima.

| History | Journey | Longest main-thread task | Longest layout | Tasks of 50 ms or more, per round |
|---|---|---|---|---|
| 1,000 messages | following the reply | 28.8 ms | 1.9 ms | 0, 0, 0 |
| 1,000 | reading history | 63.6 ms | 2.0 ms | 1, 1, 1 |
| 10,000 | following the reply | 177.4 ms | 24.0 ms | 92, 89, 90 |
| 10,000 | reading history | 214.4 ms | 22.4 ms | 90, 87, 85 |

What this supports:
- With 200 deltas, about 90 long tasks means roughly one long task per two deltas at 10,000 messages (my arithmetic). At 1,000 messages the reply streamed without one. The cost grew with **history**, not with the reply, which fits the later work: #1480, #1732, #1735, #1766 (windowing), #1827 and #2009. That link is an inference; the report itself says the traces "do not assign causality".
- For comparison at 10,000 messages while following: CopilotKit 512 ms longest but only 4 long tasks; assistant-ui 1,050 ms and about 32; a plain-text Vercel SDK UI 129 ms and 2. A single maximum does not rank implementations.
- Its limits: the traces include the harness's own DOM scans, it states no FPS or CPU time, and it forbids cross-version speed-up claims. I found **no** after-#1480 result there; the owned-markdown comparison protocol (#200 to #203) was committed as "inactive".

Method worth copying: fixed seed and schedule, two journeys (following, and reading history), 1,000 and 10,000 messages, count of tasks over 50 ms as well as the maximum, failed runs kept in the denominator, and no FPS claim the evidence does not support.

### 2. The step after #1480: prove the prefix is unchanged, then do not look at it

`libs/core/src/contracts/message-history.ts` (#1827, #2009). The producer records, in a `WeakMap`, a shared key for two published message arrays whose earlier entries it has verified to be the same immutable objects. A renderer calls `ɵonlyTailChanged(previous, next)`; when true, `chat.component.ts:1642` starts its loop at the last message instead of 0 and skips the removal pass. When the adapter hands over mutable or unproven arrays, the full scan stays. #1480 made each historical row's work zero, while this removes the O(messages) comparison itself. The general form: let the owner of the data say "only the tail changed" rather than have every consumer rediscover it.

### 3. Pacing and windowing exist outside the markdown components

- `throttle` on `createSession` (off by default): the least time between two deliveries. "Throttling never drops the end of a run", and a change that ends the run is delivered at once. The guide (`docs/angular/langgraph/guides/streaming.mdx:254-282`) recommends off or 16 ms for a typing effect, 16 or 50 ms for a standard bubble, 150 ms for background summaries, and to raise it only when profiling shows a need.
- `ɵprovideMeasuredHistory()` (experimental, #1766, 2026-12-15): mounts rows within one viewport either side of the visible range, keeps a focused row mounted, caches row heights per wrapping width, estimates unmeasured prose rows from characters per line, holds the reader's anchor, and keeps the live answer outside the measured rows.

### 4. Frames that are still wrong while a line is open

Read from the parser; not executed. Good candidates for b4app's own frame tests.

| Open line | What is drawn | Why |
|---|---|---|
| `**bold*` (half a closer) | Bold text ending in a literal `*` | The single `*` is not a length-2 closer, so the optimistic run takes it as content (l.485-491, `matchPairedRun` l.615). Only code-fence closers got partial-closer handling (0.5.6) |
| `` ` `` or ` `` ` starting a fence | A paragraph of backticks, then a code block | Partial **openers** are not handled in the parser; the answer-UI layer hides only a bare three-mark opener for authorised messages |
| `-`, `1.` | A paragraph, then a list | The marker needs its trailing space. `projection.spec.ts` asserts this: `-` is a paragraph, `- item` a list with the same public ID |
| `\| Name ` | A paragraph with a pipe, then a table | Needs the first closed cell |
| `See https://exam` | A **live link** to the truncated address, whose target changes with each token | `matchAutolinkLiteral` (l.731) matches `https?://\S+` on the open line, and none of the three renderers (React `markdown.tsx:401`, neutral Angular, Angular chat `markdown-autolink.component.ts:12`) checks `status` before making an anchor |
| `[docs](https://exam` | `[docs](` followed by such a live link, replaced by the real link at `)` | `(` is an allowed character before an autolink literal |

The last two matter beyond looks: a reader can open a wrong address in mid-stream. A safe rule is to draw an address on the open line as plain text until a delimiter or the end of the message follows it.

### 5. Markdown tables now go through a data-grid row model

`createMarkdownTable` (`libs/answer-ui/src/tables.ts`; used by all three renderers since 68ad1b692, 2026-12-29). The first paint uses the native rows. On mount the view lazily loads Pretable's row model and feeds it each update as append, patch and trim by row ID (`view/grid-rows.ts`). A failed download leaves the readable table. Cells keep their original nodes, so links and citations inside stay the same elements. Every table update still filters all rows, computes the width and rebuilds the row list, so it is O(rows) per change; React skips it while `node.children` is the same array (`markdown.tsx:291`).

### 6. An authorised Answer UI message is parsed twice in Angular

`trackedMarkdown` (`libs/angular/chat/answer-ui/src/row.ts:110-130`) keeps a second parser over the same text beside the one in `chat-streaming-md`. `locateBlocks` (`libs/content/src/messages/answer-ui.ts:196-260`) then calls `scanFences` on the full content at every update of a message that names the block language, and on completion pushes the full text through one more parser as a check. Ordinary messages pay none of this. If b4app adds structured blocks, they should come from the one existing parse.
