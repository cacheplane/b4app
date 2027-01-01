# Threadplane: streaming structured content (partial JSON, tool calls, generative UI)

Source: `/Users/blove/repos/angular-agent-framework` at `ae616351a` (0.5.0-rc.9, 2026-12-31). Paths are relative to it unless they start with `b4app:` (the worktree `/Users/blove/repos/b4app/.claude/worktrees/tab-strip-followups-be7143`).

Method: source, `git log`/`show` and docs only. Nothing was built, run or measured here; every number is quoted from the repository. **Read** = seen in code or a commit. **Inferred** = my conclusion.

Caveat on the parser: the workspace `libs/partial-json` left the repository on 2026-05-15 (45bbf7d23) for the npm packages `@cacheplane/partial-json` and `@cacheplane/json-stream`. The main checkout's installed copies are 0.1.1, older than the lockfile (0.3.2 and 0.1.2). I read 0.1.1 there and the current source from another worktree's `node_modules` (the packages ship no `src/`; the TypeScript cited below is the `sourcesContent` of `dist/index.mjs.map`). The two differ a lot in cost (section 3).

---

## 1. How it works today

### 1.1 Data flow

```
runtime events (AG-UI deltas / LangGraph chunks)
  -> argument text per call ---- 1.3  best-effort `args` (re-read from the start each time)
  -> message text -------------- 1.2  classify: prose | json-render | A2UI | pending
                                        -> JSON owner (append only) -> node tree
                                        -> materialize / project (structural sharing)
                                        -> spec -> readiness gate -> mounted component
tool calls + results ----------- 1.5  scope to message -> group -> phase -> summary row
                                        -> collapsed rows + always-visible outcomes
```

### 1.2 JSON text to a stable tree

- **Kernel** (`json-stream` 0.1.2, `src/internals.ts`): characters edit a flat node table. One draft per chunk copies the table once; changed containers are only marked dirty, walking up until an already dirty ancestor, and are rebuilt once at the end of the chunk, children before parents (a child's id is always higher). An unchanged array or object returns its previous reference.
- **Materializer** (`partial-json` 0.3.2, `src/materialize.ts`): node to plain value through a `WeakMap`; a parent decides "changed" by comparing its children's cache *entries*; contents are compared only when a different node took a child's place (a repeated key). Node identity is stable across pushes, and each node is `pending | streaming | complete`. It is strict, not a repair library: truncated is "in progress", malformed is an error.
- **Owner** (`libs/content/src/json/create-json.ts:17-77`, shared lifecycle in `libs/content/src/document/create-owner.ts:25-107`): callers give the *cumulative* text with a `generation`; the owner decides no-op, append (feeds only the suffix) or violation (`throw` or `rebuild`). A throwing parse drops the derived tree but keeps the accepted text. Re-entrant publishes are coalesced.
- **Projection** (`libs/content/src/json/projection.ts:35-111`): frozen snapshot handed to views. "A finished node never changes again" (:41-42), so a complete subtree is returned from cache without a visit. Arrays and records keep their prior reference when shallowly equal.
- **Depth guard** (`libs/content/src/json/depth.ts`): limit 128 (:4). Scans only the new piece; its string/escape state survives chunk boundaries (:21-38). The comment records that the deepest real document in the repository has 10 levels and that parsers overflow the stack near 3,000.
- **Classification** (`libs/content/src/messages/classify-message-content.ts:95-125`): the first non-space character decides. `{` followed by `"` or `}` is a UI candidate, any other `{` is prose at once. A strict prefix of the A2UI marker is `pending`, which draws nothing. At completion nothing stays pending; a full `JSON.parse` happens only then, and text that fails it falls back to the partial tree or to Markdown.
- **Mixed messages** (`libs/content/src/message-parts/index.ts:29-69`): an interactive block's key is `index:epoch`. It keeps the longest source seen in an epoch, so a parser that briefly withholds a line, or identical text streamed again, keeps its mounted view. Correcting one block does not restart finished neighbours.
- **Row identity** (`libs/content/src/messages/create-message-content.ts:249-417`): a row object is reused when its message, Markdown, reasoning and calls are unchanged; the array too.

### 1.3 Tool arguments

Two runtime readers that do not use the incremental kernel, and one helper that does:

- **LangGraph** (`libs/langgraph/src/runtime/streaming-tool-calls.ts:90-200` parser, `:212-240` projection): concatenates `argsText`, then `parsePartialJson(fragment.argsText)` re-reads the whole text. A `WeakMap` caches per call map, so any change to one call re-parses all unfinished calls in that graph, and `ownValue` copies the result. This runs inside `publish()`, once per stream event, so the `throttle` option does not reduce it (see Missed by the first pass, 1).
- **AG-UI** (`libs/ag-ui/src/runtime/message-projection.ts:109-168`): scans the whole text, closes it, then tries `JSON.parse` on up to four candidates. Unchanged calls are reused by identity (:192-196). `selectCalls` also runs `JSON.parse` on the arguments of every root call, finished ones included, and it runs three times per projection (:189, :242, :530).
- `libs/angular/a2ui/src/partial-args-bridge.ts` *is* incremental: `push(toolCallId, argsSoFar)` gives the parser only `slice(state.args.length)` (:231-247). It dispatches an envelope only once its node's status is `complete` (:262-281), because a prefix "can already have every required property". Since #1692 the chat itself no longer feeds it; it is a public helper.

### 1.4 Tree to views

- **Angular chat**: `streaming/content-classifier.ts:106-193` pushes deltas and resets when the text is not an extension. `streaming/parse-tree-store.ts:78-88` runs guard, push, materialize, signals. (Both under `libs/angular/chat/src/lib/`.)
- **Heavy code is deferred**: `primitives/chat-generative-ui/chat-generative-ui.component.ts:42-68` uses `@defer (on immediate)` with "Loading view…" only after 150 ms and error text. React: `libs/react/src/chat/lazy-render-spec.ts`, lazy in the browser and synchronous on the server; `surface.tsx`'s boundary contains a failing view (skeleton while streaming, words when done, retry on new content).
- **Readiness gate** (`libs/angular/render/src/lib/internals/element-readiness.ts:18-31`): an element shows its fallback while any resolved prop is undefined or its schema fails. `null` counts as ready.
- **Mount latch** (`render-element.component.ts:223-231, 294`): once the real component has mounted it stays mounted, even if a prop goes away. The latch is not permanent: hiding the element, making it a repeat, or a new component class clears it, and the next mount passes the gate again (:226-227, :293-297). Repeat rows have latches keyed by *index* and injectors kept by index and path (:233-248, :542-569), since replacing an injector remounts.
- **State**: a spec's seed is written only where the value is undefined or still the last seeded partial (`chat-generative-ui.component.ts:97-123`), so the reader's edits win. `signal-state-store.ts` compares before it sets and notifies once per batch.
- **React** `libs/react/src/chat/generative-ui.tsx`: by default only finished elements are drawn; opt-in `progressive` (:329-348) mounts once `type` is finished and lets strings grow, while other props, children, visibility and repeats wait. `on` bindings exist only when the whole element is complete.

### 1.5 Tool activity, reasoning, plan

`libs/angular/chat/src/lib/primitives/`:

- `chat-tool-calls/chat-tool-calls.component.ts`: `groups` (:363-438) exits at once for an empty message (:366). Consecutive calls group; a sub-agent's call is its own card. **Group keys are reconciled by which member calls they share** (:409-421), so a reorder or prepend keeps the mounted view. A 1 s timer exists only while a group runs (:480-498). A throwing app label or outcome callback is contained (:595).
- `chat-tool-activity/activity-summary.ts:8-88`: one pure rule for the line's words. Phase precedence (while anything runs the *words* are the running call's, with "Failed" as a cue): error, running, waiting, pending, stopped, complete, unknown.
- `chat-tool-activity/chat-tool-activity.component.ts:63-78`: a call with no result after delivery ended is stopped, waiting or "Status unavailable", never success.
- `chat-reasoning/`, `chat-trace/`, and `disclosure-state.ts`: disclosure rules; a manual choice is stored with the message (`ROW_DISCLOSURES`) and survives recycled rows. **Only reasoning and trace use this.** An open tool group is a `Set` inside the component (`chat-tool-calls.component.ts:440-454`) and an open call row is the native `<details>` state, so both are lost when measured history removes the row.
- React equivalents: `libs/react/src/chat/tool-activity.tsx`, `reasoning.tsx`.

---

## 2. History

| Date | Commit | What happened | Lesson |
|---|---|---|---|
| 04-08 | `docs/research/partial-json-parsing-research.md` | Surveyed libraries: none had both incremental parsing and stable references. Quotes outside figures: about 5.4 ms per re-parse at 5 KB, 19-20 ms over 50 KB; Aha.io 16.7 s to 43 ms (388x) | Re-parse is fine when small and a cliff when large; identity matters as much as parse time |
| 05-11 | 59dded0a5 #246 | Skeleton, `undetermined` became `pending`, dispatcher JSON hidden | Never flash the raw form of something you are about to draw |
| 05-12 | f0e8fc3dd #261, then 1a7dd1c4a #269 | Envelopes dispatched progressively; one went before its component had an id, was never retried, and the surface never mounted | "Looks structurally complete" is not "closed" |
| 05-12 | ddf14a76b #252 | Fallback plus one-way mount latch; moved from a computed to an effect | Readiness is a gate to enter, not a condition to stay |
| 05-13 to 05-16 | f8f23e557 #295, 70882c0f5 #297, then 62b57360f #371 | A second, per-component progressive renderer. **Silent regression in v0.0.32 and v0.0.33: nested children were empty.** #371 bypassed it and routed back through the proven path; the dead directive was deleted on 09-06 (4c1db10c6 #1039). Tests had used fake component types | Do not keep a second renderer for the streaming case; test with the real catalogue |
| 05-15 | 45bbf7d23 | Parser extracted to its own package, shared with another product | |
| 05-18 | 73df2baf1 #446 | Tool calls fell back to the thread's whole list, so every bubble drew every tool | Missing scope must mean "none", not "all" |
| 06-17, 06-23 | 9320e5606 #680, dbc6643cb #730 | Schema gate passed unit tests and failed live (the coordinator dropped the schema); then emits after destroy | One atomic snapshot in an e2e never exercises streaming churn |
| 09-08 | 758f624c1 #1062 | Rows bound to `$item` were stuck on the fallback | Readiness is per row, not per template |
| 09-08 | 1b0cc5ede #1078 | The bridge had rebuilt its parser and re-pushed everything for each update, deliberately, to "avoid delta-tracking bugs". Now suffix only | The simple form was quadratic, worst on fast-forward |
| 09-30 | ea13bfa95 #1205 | Owned, frozen JSON snapshots | |
| 10-07 | 4812a9527 #1274 | The reduced-motion list named classes that did not exist, so real loops froze mid-frame | Generate or scan such lists; do not hand-keep them |
| 11-05 | f34eca5f5 | Tail update of a 10,000-message transcript: message-signal reads 15,007 to 7 (also 7 at 20 messages). "Work-count evidence, not latency". It counts calls of one signal only: every row is still rendered and projected, and the spec asserts at most 100, not 7 | Assert that work does not depend on history length |
| 11-06 | 12c669dc3 #1453 | Messages with no tools did registry, grouping and sub-agent work. Now zero reads at 20 and at 1,000 rows | The empty case is the common one; exit first |
| 11-07 | f9d35fdfc #1478 | Matched live benchmark: same scripted agent, five UIs | |
| 11-09 to 11-13 | 396f2b6dc #1493, b21349fe3 #1515, 2228cb58b #1529, 344abcb89 #1538, 09cb5d7be #1539, 282ca2ee8 #1551, 80cf9228f #1581, 699634034 #1586 | Collapsed by default, progress line, plan steps, sources and outcomes outside the fold, readable names, one reasoning panel per turn; a *running* client tool had read "Status unavailable" | Settle one quiet line, but keep results outside it |
| 11-19 | 6e6bd5f27 #1647, e50b1cc60 #1648 | Whole-element drawing made elements pop in; opt-in progressive strings, then a placeholder for pending props | |
| 11-21 | 655833e13 #1685 | New runtime contract. Introduced LangGraph's whole-text `parsePartialJson`, and removed the default 16 ms notification interval (now opt-in `throttle`) | The quadratic pattern fixed in #1078 came back in another layer |
| 11-22 | aac95c734 #1691, 08ae3f772 #1692 | Minimal app initial JS 1,556 to 1,526.5 to **1,071 kB** (gzip 394 to 300). The UI renderer alone was 450 kB. A 15 kB telemetry chunk leaked in through a shared chunk and was cut to 0 | Load by content seen, and hold it with a budget in CI |
| 12-15 | b750a0436 #1766 | Measured, recycled history rows; disclosures kept without keeping rows | Reader state must live outside the row |
| 12-21, 12-22 | f5727c7f4 #1851, 826b91c32 #1880, 3b1e8ddc9 #1890 | React lazy renderer; A2UI on first interactive message; catalogues and inspectors deferred with loading and error states | A deferred thing needs loading, failure and retry states |
| 12-24 | b84750f17 #1930 | "a dashboard of 1,000 elements took 3 to 5 s on a fast laptop"; a large chunk is now linear | An "incremental" parser can still be quadratic (section 3) |
| 12-25 | 0f23f06a4 #1960, d4c3d234e #1968 | Layout alignment: container query moved to the whole activity, tight line height, and under reduced motion a static ring instead of nothing | Reduced motion replaces a cue; it does not remove it |
| 12-26 | f210dda96 #1966 | 128-level limit; reasoning ends when the answer or a tool starts; scrolling never moves away from a control in use or selected text | |
| 12-29 | 09bfe6bc9 #2009 | Immutable row values shared between projections | |

---

## 3. Performance techniques

1. **Suffix-only parsing.** Problem: rebuild and re-push per update, O(n^2). Effect: each character is parsed once, tested including repeated cumulative updates (`partial-args-bridge.performance.spec.ts`). No timing stated.
2. **One draft per chunk with dirty marking.** The old kernel (0.1.1) copied the whole node table for *every character or value* and rebuilt every ancestor; the old materializer fingerprinted each subtree's text at every level. So it was append-only and still quadratic in nodes and in depth. Effect: 1,000 elements from 3-5 s to linear for one large chunk (#1930); the json-stream 0.1.2 changelog gives the after figure, "a 73 kB document with 1,000 nested records takes about 10 ms instead of several seconds". Deep nesting had cost about 4.6 s at 3,000 levels (`docs/superpowers/specs/2026-12-22-generative-ui-design.md`).
3. **Compare entries, not contents.** Structural sharing is only cheap when "did this change?" is a pointer comparison.
4. **Finished means frozen.** In `projection.ts:41-42` complete nodes are returned without a visit, so the cost is the open path plus one step per direct child of each open container (`:51`, `:64-67`: an open array of 1,000 finished items is still 1,000 steps). `materialize` has no such exit and walks the whole tree.
5. **Validate only the new piece** (depth guard, resumable state).
6. **Cheap test while streaming, full validation once.** First-character classification, then one `JSON.parse` at the end.
7. **Mount latch and keys that survive** re-sent text, reorder and correction. Prevents remounts, which cost more than an update and lose state.
8. **Load by content.** 1,526.5 to 1,071 kB for a plain chat (#1692).
9. **Measure before adding a thread.** A worker for compilation was rejected: over 18 recorded answers at 6x CPU slowdown the longest first step was 21 ms and later ones under 7 ms; worst case, 60,000 characters, 62 ms (442 ms at 6x) (same design document).
10. **Early exit for the empty case** (#1453) and **one shared agent-wide computation** (`loosePlacement`, `WeakMap` per agent, :82-108) rather than one per message.
11. **Rejected lines do not come back.** `libs/content/src/a2ui/message-reader.ts` consumes complete lines only and remembers rejected ones, so an error is neither recompiled nor re-reported per chunk.
12. **Debug costs nothing when off.** `streaming/trace.ts` call sites are guarded so arguments are not even built; live inspection stops at 500 components (`message-surfaces.component.ts:43`).

---

## 4. UI and UX rules

From code and `docs/design/chat-ui-guide.md` (its sections marked Target are intent, not proof of behaviour).

**The settled line.** One line: "Used 3 tools", "Used 2 tools · 1 failed". Closed by default.

**While running.**
- Closed: the current step in the call's own words ("Reading Array.prototype.toSorted"), shimmer on that text, elapsed time in tabular digits.
- Open: the heading turns static, "Working · 1 of 3 done"; ticks above, current row moving, later plan steps dimmed. Future steps appear only when the agent declared a plan, and only while it runs.
- One moving element per view. Animate only opacity and transform; 150 ms, 250 ms for travelling panels, ease-out.

**What must not be inside the fold.** Results, receipts, sources, requests and failures. Failures are de-duplicated into one panel *below* the group that does not move when it opens; the row says only "Failed". Retry names its target, follows the explanation, appears only when idle, and is withdrawn once a later identical call exists.

**Honest status.** Unknown is "Status unavailable". Reasoning with unknown duration says "Show reasoning", never "<1s".

**Labels.** Built from the arguments, so repeated calls to one tool differ; a fallback humanises the tool's name.

**Disclosure.** The reader's choice wins, with one exception: when reasoning starts streaming again a manual *close* is forgotten, a manual open is kept (`chat-reasoning.component.ts:109-119`). Automatic opening happens only where it moves nothing already on screen: reasoning opens itself for the first step only (`chat-reasoning.component.ts:92`). It closes when the answer or a tool starts, not when the message ends. A group with focus inside stays open.

**Motion of the group itself.** Expand and collapse are instant (native disclosure or `hidden`); only the chevron turns (140-150 ms) and the running dot breathes (1.6 s). I found no height animation.

**Layout.** 34 px rows, 44 for touch; a 20 x 20 mark; a 2 px rail that ends at the last mark. First three sources or outcomes, then "More". Trace body scrolls at 250 px.

**Accessibility.** One polite, atomic live region for the group. Reduced motion and forced colours keep a static cue.

**Generative UI.** Skeleton says "Building UI…" with three bars. A loading word appears only after 150 ms. Streaming text may grow in place; numbers, structure and *actions* wait until complete.

---

## 5. How it is tested and measured

- **Work counts**: bytes given to the parser (`partial-args-bridge.performance.spec.ts`); spies in `chat-tool-calls-empty-scope.spec.ts` count reads at 20 and 1,000 rows, print JSON lines (`empty-scoped-tool-groups-v1`) and assert that host elements are the same objects.
- **Matched live benchmark** (`tools/tool-rendering-benchmark/README.md`): a scripted local agent streams real protocol events to five UIs with identical prompts, arguments and results, checked by hash. It records DOM transition timelines and screenshots at fixed sizes, and asserts facts such as "every layout keeps the activity closed, each result one disclosure away". It states that it measures presentation, not latency. Reports live outside git, so I found no result figures there.
- **Restore parity**: the deep-workflow scenario lists each fact as visible, behind a disclosure or absent, live and after reload, and records the differences.
- **Bundle budgets** in CI (`scripts/react-parity/verify-angular-package.mjs`), and browser layout tests (`apps/website/e2e/docs.spec.ts`, 88 lines from #1968).
- **Gap**: I found no committed frame-time or token-to-paint measure for tool rows or generative UI in this area.

---

## 6. Lessons for any platform, with what they mean for b4app

b4app statements are from a short read of the named files, not a review.

1. **Incremental input does not mean incremental work.** #1930: append-only parser, 3-5 s for 1,000 elements. Count nodes *touched* per update.
2. **Fix a pattern in every layer.** #1078 removed whole-text re-parsing; #1685 reintroduced it for arguments. Put the rule in one place and test it there.
3. **Identity must survive every later step.** One view-model builder that allocates per element undoes the parser's sharing (section 7, items 3 and 4). In b4app, `WorkCard.of` (`b4app:Sources/WorkspaceUI/ThreadCard/WorkCard.swift:207-268`) sorts all of the thread's items, builds a parent tree and groups the lot on each evaluation, though the card shows one turn. `DenseTranscript.entries` does the same for the transcript (`b4app:Sources/WorkspaceUI/DenseTranscript.swift:214`). Finished turns could be cached by their items' revision, with only the live turn rebuilt. Inferred to grow with thread length; not measured.
4. **Never build evidence to answer yes or no.** Threadplane mounts closed rows with their formatted arguments (section 7, item 5). b4app has the same mistake in another form: `opens = shows(ToolEvidence.detail(of: item))` (`DenseTranscript.swift:852, 855`) builds the whole detail, including pretty-printed sorted JSON of a structured input (`ToolEvidence.swift:37-75`), then keeps a Boolean. This is per *drawn* row and per projection: closed plan steps and closed lines make no `StepRow`, so the cost is in opened lines and steps, opened agents and turnless work. One place pays it with everything closed: in a turn with no plan and no command in progress, `WorkCard.swift:589` calls `stepRow(last…)` only to read its `duration`, which formats the last command's evidence at every card evaluation. For a string input and output (the common command) `detail` copies references and is cheap; the JSON encoder runs only for a structured input or output, or for the raw fallback. `StepOutput` builds the detail again to draw it. Decide `opens` from key presence, and format only the opened row. Its drawing is already right: the output is only created when open, cut to 20 lines, raw payloads to 2,000 characters.
5. **Give large, growing evidence its own channel.** A changed string inside a big row invalidates everything compared with it. b4app already keeps reply text outside `ThreadDetail`. A running command's output does not have that: every 250 ms up to 64,000 characters are written into the item's payload and the whole item is published (`b4app:Sources/Coordinator/SessionService.swift:138-144, 2335-2362`), so (inferred) the row and the card are projected again even when closed. The buffer also runs `text.count` on each delta (:2175), a walk of the whole string in Swift. Only Codex emits these deltas (`CodexEvents.swift:123-128`); the other adapters do not. Send deltas or a length and tail, and full text only to an opened row. The cost outside the UI is larger than this: see Missed by the first pass, 3.
6. **Dispatch on "closed", not on "looks complete"** (#269, and `partial-args-bridge.ts:262-281`). Never enable an action from partial data. The same applies to a request card's command or diff.
7. **Readiness is one-way.** Once something is drawn, a transient missing field must not take it away (#252). For b4app: a plan or tool row should not vanish or change kind while a runtime rewrites its item.
8. **Key by membership, not position or first element** (`chat-tool-calls.component.ts:409-421`). b4app's plan steps are keyed by text plus occurrence (`TurnPlan.swift:6-8, 38`): safe for reorder, but a reworded step becomes a new row: `ClosingRows` keeps the old one drawn while it closes and the new one opens (`ThreadCardView.swift:160-170`). The id is also the step's *open* key (`CardFolds`, `open.contains(step.id)`), so a step the reader had opened closes itself when it is reworded. The placing rule already falls back to index for rewording (:64-67); the row id does not.
9. **Do not keep a second renderer for streaming** (#371). If the live card and the settled line must differ in look, they should share the projection; b4app's `TurnPlan` and `DenseTranscript.Rows` already do.
10. **The reader's disclosure wins and lives outside the row** (#1766, reasoning and trace only; threadplane's tool groups do not follow it yet). b4app's `CardFolds` and `TranscriptFolds` already do.
11. **Open automatically only where nothing already read moves** (`steps() < 2`).
12. **Keep results, failures and requests out of the fold,** and in one place that does not move when it opens.
13. **Unknown is not success; running is not unknown** (#1551). b4app's "Unfinished" and "Stopped" follow this.
14. **Label from the arguments.** "Read X" four times is useful; "Read file" four times is not.
15. **Tick only what runs, at the leaf.** A clock should redraw a clock. b4app's `ActivityClock` is already a leaf in a row.
16. **Bound depth and size once, at the edge,** and state what happens past the limit. Per-piece checks must be resumable.
17. **Avoid flicker by withholding ambiguity briefly.** Draw nothing for a strict marker prefix; delay a loading word by 150 ms.
18. **Lazy means four states:** loading, loaded, failed, retry. In a native app the same rule covers highlighting, diffs and large output rather than code size.
19. **Reject a worker until numbers ask for it.** Main-thread parse was fine once work was linear.
20. **Test work counts at two sizes** (20 and 1,000 or more) and assert equality, or exactly zero as #1453 does (threadplane's own 10,000-message spec asserts only a bound of 100). A count proves only the operation it counts, so name the expensive one. It is stable on a busy CI Mac where timings are not. b4app already counts projections in debug builds (`DenseTranscript.projections(of:)`); the next counters are items sorted, details formatted and rows re-evaluated per event.
21. **Test with real token streams.** Four separate bugs here (#371, #680, #730, #1062) passed tests that used fake types or one atomic snapshot.

---

## 7. Open problems and weak spots

1. **Per-update cost still follows document size.** Read: `diffStates` loops over all nodes on each push, `visit` walks the tree on each materialize, and the table is copied once per chunk. CHANGELOG for #1930 says so: "Each update still reads the whole answer". `projection.ts` skips finished subtrees; the materializer does not.
2. **Tool arguments are re-read whole on each change** in both runtimes (section 1.3). O(n^2) for long arguments such as a file body. The bridge avoids it in the parser but not around it: `isValidJsonPrefix(argsSoFar)` rescans and `startsWith` compares the full text on each push (`partial-args-bridge.ts:233, 241`). Its performance test counts only bytes given to the parser, so it cannot see this.
3. **React discards the tree's identity.** `renderable()` (`generative-ui.tsx:373-422`) makes new element, prop and child objects for each chunk, and `render-spec.tsx`'s recursive `Element` has no memo (its only `useMemo` is the interaction, :330) and copies props with `ownRenderValue`. So the whole tree re-renders per chunk (inferred from the code).
4. **Angular leaks identity in two places**: an element with `{statePath}` is a new object each chunk (`libs/angular/render/deferred/normalize-json-render-spec.ts:44-83`), and `resolvedInputs` passes the whole `spec` (`render-element.component.ts:489-504`).
5. **Closed tool rows are mounted** with raw arguments and results in the DOM (`chat-tool-activity.component.ts:257-291`, React `tool-activity.tsx:178-233, 436-484`), only hidden.
6. `chat-tool-views.component.ts` parses the result string on each recompute; the shared message projection filters all calls for each message (`create-message-content.ts:352`), messages x calls per change; the sub-agent card finds calls with a linear search (`chat-subagent-card.component.ts:261-266`).
7. **No stated latency target** for this area, and live benchmark results are not in the repository.
8. **Not verified**: behaviour in a running app, the unread parts of `projection.spec.ts` and `create-json.spec.ts`, and the unread parts of the React transcript. (Throttling is now answered: nothing throttles updates before the parsers.)

---

## Verification

Second reader, 2026-12-31. Each claim was checked against the cited source or commit; nothing was built or run. Statements above were corrected where they stand.

1. **Append-only parser still quadratic (#1930): confirmed.** json-stream 0.1.2 `edit()` keeps one draft (`nodes ??= state.nodes.slice()`), `markDirty` stops at a dirty ancestor, and rebuilds run once in descending id order. "3 to 5 s" is from the design document changed by #1930, section 13 item 8; "Each update still reads the whole answer" is from `CHANGELOG.md`. The library's changelog adds the after figure: 73 kB, 1,000 nested records, about 10 ms. The materializer's fingerprinting was fixed separately, in partial-json 0.3.2.
2. **Tool arguments re-read on every change: confirmed, and worse than stated.** `streaming-tool-calls.ts:224-233`; `message-projection.ts:127-168`. In AG-UI, `selectCalls` parses *all* root calls' arguments three times per projection. In LangGraph the parse is in `publish()`, before the throttle.
3. **#1078 fixed the parser only: confirmed.** The diff replaces "Reset the parser to a fresh state and feed the entire cumulative string ... avoids delta-tracking bugs" with a suffix push. `startsWith` and `isValidJsonPrefix(argsSoFar)` are still whole-text on each push (`partial-args-bridge.ts:233, 241`), so the bridge as a whole is still quadratic with a smaller constant. The spec feeds one character at a time, twice each, and asserts `parsed.bytes === args.length`.
4. **React generative UI loses parser identity: confirmed.** `renderable()` makes a new `elements` map, element, `props` (`mapValues`) and `children` array each time; `Element` has no memo; `ownRenderValue` deep-copies and freezes raw and resolved props, and `RenderSpec` deep-copies the whole state model on each render (`render-spec.tsx:145-151, 370-372`). Bound: this is one row. The tree is a `useMemo` on the row's content (`generative-ui.tsx:511-545`) and `Row` is `memo` (`message-list.tsx:916`), so other messages do not re-render. A single changed prop inside `node.value` keeps its reference until `ownRenderValue` copies it.
5. **Act on closed nodes, one-way readiness: corrected in part.** Closed-node dispatch is confirmed (`:262-281`; #269's message says the surface "never mounted via the live-stream path" because `dispatchedCount` had moved on). The original #269 fix waited for a root id; waiting for `complete` came on 2026-12-21 with 37c57548b #1853. The latch is reset by hiding the element, by a repeat, and by a change of component class, and repeat latches are by index, not path.
6. **Second streaming renderer was a dead end: corrected in part.** Cause and releases confirmed from #371's message (v0.0.32, v0.0.33; zero inputs reached the component; "fake type / empty Map tests"). #371 did not remove it: it bypassed it. The directive was deleted on 2026-09-06 in 4c1db10c6 #1039. #680 failed live because the coordinator dropped the schema, #730 because the replay e2e renders one atomic snapshot; #1062's message says a demo hid the bug by latching early, not that a snapshot test did.
7. **One settled line, results outside the fold, unknown is not success: confirmed.** Outcomes, failure panel, receipts and result templates are siblings after `.ctc__group-body` (`chat-tool-calls.component.ts:229-261`). Path corrected: `activity-summary.ts` is in `chat-tool-activity/`. The guide's 6.2 and 6.3 rules are headed Target, and its own status table marks "Grouped failure alert" as Open (no styles applied).
8. **Group identity by shared members, disclosure outside the row: corrected.** Member overlap is confirmed (:409-421), as is focus restoration after a reorder (:422-434). The second half is wrong for tools: `disclosureOverride()` is used only by `chat-reasoning` and `chat-trace`; tool groups keep `expandedGroups` in the component, with keys (`activity-group-N`) that restart in a new instance, so recycling a row closes its group. Reasoning's manual close is also reset when streaming resumes.
9. **Work counting at two sizes is the most robust guard: corrected in part.** Figures confirmed (15,007 to 7; 7 at 20 messages). That spec asserts `<= 100`, renders all 10,000 rows with a 180 s limit, and counts `agent.messages()` calls only. #1453 is the better model: it asserts exactly 0 exclusion, grouping, registry and sub-agent reads at 20 and at 1,000 rows, and the same host elements. "Most robust" is the author's judgement, not something the repository states.
10. **Load by content; worker rejected on numbers: confirmed.** 1,556 to 1,526.5 to 1,071 kB, gzip 394 to 300 (#1692 message). The worker figures (21 ms, 7 ms, 62 ms, 442 ms at 6x) are for *compiling Answer UI programs* in Chromium, not for JSON parsing; do not quote them for parsing.
11. **b4app builds evidence to compute `opens`: corrected in part.** The calls are at `DenseTranscript.swift:852` and `:855`, but `stepRow` is reached only through `Rows.entries` (rows that are drawn) and `WorkCard.swift:589`. With everything closed the transcript pays nothing; the card pays for one item, only in a turn with no plan, only to read a duration. Text input and output are not formatted at all. Worth fixing (key presence, and calling `duration` directly), but it is a small win, not a main cost.
12. **b4app re-projects more than the live turn, output republished in its item: confirmed.** `WorkCard.of` filters, sorts and builds `Tree` over all items on each evaluation, and `DenseTranscript.entries` separately does the same, then `TurnPlan.of` for every ended turn in the thread before `window` cuts to 150 rows. `applyToDetail` upserts the item and assigns `detail` (`WorkspaceModel.swift:2814-2818`, end of function), so both run on each flush. Text deltas return early and do not. `text.count` at :2175 is confirmed; the text is also copied, because the dictionary still holds it while `+=` runs.
13. **b4app's plan-step id by text: confirmed, with a further effect.** `TurnPlan.swift:42`. A reworded step also loses its open state (the id is the fold key). `TurnLineTests.aRewordedStepKeepsItsWork` tests the filing of work, not the row or fold. Using the index alone would break the reorder case the comment at :7 protects; match by text first, then by index among unmatched steps, as threadplane does by member overlap.

## Missed by the first pass

### 1. Pacing sits after the expensive work, and the default pace was removed

Until 2026-11-21 the LangGraph adapter told its listeners at most every 16 ms. #1685 (655833e13) made that opt-in: `createSession({ throttle })`, "Off when omitted, `false` or `0`" (`libs/langgraph/src/runtime/create-session.ts:361-367, 995-998`). The upgrade guide lists "The previous 16 ms notification interval | `throttle: 16`" (`apps/website/content/docs/angular/chat/migrations/upgrading.mdx:211`), and the streaming guide recommends off first, then 16 ms, 50 ms for a standard bubble, 150 ms for background text. AG-UI has no such option in `create-session.ts`.

How it works (`session-hooks.ts:264-295`): leading call at once, then one trailing call after the interval; a change that ends the run is urgent and is delivered immediately; the last change is always delivered. "The snapshot itself is never delayed."

That last sentence is the important limit. Every stream event runs `observeStreamingToolCalls` and then `publish('running')` (`create-session.ts:2855, 2881`), and `publish` projects the streaming calls, re-reading all argument text (:1637-1641). The throttle wraps only the subscriber (:4880-4894). So it saves rendering and saves no parsing or projection. With 50 events a second and a 100 KB argument the parser reads about 5 MB a second whatever the throttle says (arithmetic from the code, not measured).

Lesson for b4app: put the pace before the projection, or make the projection lazy, so skipped frames cost nothing. Keep threadplane's three delivery rules: first change at once, last change always, end of turn never waits. b4app's 250 ms output flush is on the right side of its publication, but is trailing only, so the first line of output also waits 250 ms.

### 2. Threadplane formats tool evidence eagerly too, for every call

`#resolveActivity` (`chat-tool-calls.component.ts:539-558`) runs `literal(tc.args)` and `literal(tc.result)`, indented `JSON.stringify`, for every grouped call, whether or not the group or row is open; React does it at `message-list.tsx:570-571`. For Angular the map is one `computed` over the message's groups (:524-527), so a change to one call formats all calls of that message again, including the finished ones. With a call whose arguments are streaming, each delta re-parses its text (section 1.3) and then formats it all again into a hidden `<pre>`.

The reason it cannot simply be deferred is the API: the application's `toolOutcome` callback receives `argumentsText` and `resultText`, and decides whether a completed call is shown as failed, which the closed line must say. Outcome needs *data*, not formatted text. The lesson for b4app: a closed row's facts (failed, count, duration, whether it opens) should come from typed fields, never from the display text. `literal` also guards depth: past the nesting limit it writes one line, because indentation grows with the square of depth (`libs/angular/chat/src/lib/utils/literal.ts:5-19`); b4app's `ToolEvidence.text` pretty-prints without such a guard.

### 3. b4app's live output costs most outside the UI

The first pass looked only at re-projection. `flushLiveOutput` (`Sources/Coordinator/SessionService.swift:2338-2362`) does this for each running Codex command, up to four times a second, with up to 64,000 characters:

1. reads the thread and the item from PostgreSQL, and writes the whole payload back;
2. the `displayItemsChanges` trigger (`Sources/WorkspaceStorage/SQL/0002_changes.sql:27-73`) compares old and new rows as JSON and inserts a `changes` row holding the *entire new payload column*;
3. publishes an event that carries the payload twice, as `item` and inside `displayItem`; the event is encoded for each client over the socket, decoded in the app, and kept in the `EventLog` replay buffer;
4. any event nudges the hub push (`HubSync.swift:371-374`), which waits 250 ms and sends the unsynced changes (:695-700, :738-746), so when a hub is linked the same text goes out again as a full column.

A chatty command at the limit is therefore about 64 KB x 4 per second into the change log and about 128 KB x 4 per second on the socket: roughly 15 MB of change-log rows per minute (arithmetic from the code for ASCII text; not measured, and it needs a command printing continuously). Nothing I found merges superseded changes to one column before they are pushed.

Suggested order of work: (a) stop sending the payload twice; (b) keep live output out of the synced row until the command ends, or write it rarely; (c) send clients an append with an offset, held in a store outside `ThreadDetail` as `MessageStreamStore` does for replies; (d) count bytes written, published and pushed per second of output, as the measurement that shows the gain.

### 4. Smaller points

- `resolveMessageToolCalls` finds each id with `all.find` over the whole thread's calls (`resolve-message-tool-calls.ts:24-33`), and the React row projection filters all calls for each message (`create-message-content.ts:352-356`). Both are messages x calls. b4app's `Tree` and group dictionary already avoid that shape.
- While a call streams, `agentToolCalls` makes a new merged list on each delta (`read-agent.ts:63-76`), so every message's tool scope is recomputed even though only one message changed; the per-call view objects keep identity through a `WeakMap`.
- A group that is running shows only calls that *named* themselves; a call withheld by AG-UI until its arguments are closed appears through `streamingToolCalls` in Angular. I found no reader of `streamingToolCalls` in `libs/react/src`, so React Chat shows such a call only once its arguments are final (from a text search, not from running it).
