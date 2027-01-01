# Threadplane: streamed events to transcript state

Repository: `/Users/blove/repos/angular-agent-framework`, main at ae616351a (2026-12-31). Paths below are relative to it.
Method: read-only source and git reading. No tests, builds or benchmarks were run, so every number is one stated in a commit, PR or doc. "Inferred" marks my own conclusions.

## 1. How it works today

### 1.1 The three layers

1. **Runtime reducers**, framework-neutral: `libs/langgraph/src/runtime/` and `libs/ag-ui/src/runtime/`.
2. **Core contract**: `libs/core/src/contracts/message-history.ts` holds the internal certificates that let a renderer know "only the tail changed".
3. **Consumers**: Angular signals plus an imperative row list (`libs/angular/...`), and React (`useSyncExternalStore` plus `memo` rows).

### 1.2 LangGraph data flow (the mature path)

| Step | Where | What happens |
|---|---|---|
| Wire event | `create-session.ts` ~2790-2900 | Each event is projected (`projectStream`, l.2819). All candidate changes commit together, and only if the attempt still owns the session. |
| Projection | `stream-projection.ts:155-648` | Classifies the frame: delta when `messageMetadata` is present, else snapshot (l.170). Exact echoes keep the held row's identity (437-444). Settles tools and deliveries. |
| Reduction | `message-reducer.ts:395-581` | `createMessageBatch`: position hint verified by ID, lazy draft copy, tail fast path. |
| Shared representation | `shared-transcript.ts` | `Tail` = immutable base prefix + length + last message. |
| Ownership | `ownership.ts` | Deep-freezes external input once; returns `previous` when nothing changed. |
| Publication | `publication.ts:48-59`; `create-session.ts:1605-1715` | Synchronous `publish('running')` per event (l.2881). An unchanged snapshot notifies nobody. Reentrant publishes queue. |
| Subscription | `session-hooks.ts:270-295` | Optional per-listener throttle. |

There is **no coalescing in the reducer**. State is always current; pacing belongs to each listener or to the UI framework. In Angular the framework's change-detection scheduler does the coalescing: each event only does `source.set(...)` (`libs/angular/src/agent.ts:591`), and effects and templates run at the next tick with the latest value. There is no `requestAnimationFrame` on the text path today (see Missed, item 1).

### 1.3 Event modes

`message-reducer.ts:48-74` defines three, and they are the heart of correctness:

- **delta** appends.
- **snapshot** is interim and cumulative. A shorter one that is a *prefix* of the held text does not shrink it: the test is `previous.content.startsWith(incoming.content)` (`mergeMessage`, 799-863). A snapshot that diverges, shorter or not, replaces the text unless the generation is already locked. So a text comparison is still used here, on purpose, for this one declared kind.
- **canonical** replaces exactly, including to shorter text, and locks `(id, generation)` against late deltas.

A completed generation cannot reopen. Recovery creates a new generation (`run-recovery.ts`).

### 1.4 Live tail separate from settled history

`shared-transcript.ts` (128 lines) represents a streaming transcript as `{prefix, length, last}`. Each version points **directly** at one immutable base, never at the previous version, so versions do not form a retained chain. Replacing the live assistant row is O(1). The internal `messages` field is a lazy getter, materialized and cached only when someone reads it. **Who reads it matters:** the public `getSnapshot()` copies the snapshot with a spread (`ɵsnapshotGetter`, `message-history.ts:15-30`), which reads the getter, so every version read through the public API costs an O(n) array copy. Only `ɵrenderSnapshot` plus `ɵagentMessageRows` avoid it. Angular's default (unwindowed) transcript still reads `agent.messages()` (`chat-transcript.component.ts:337`), so it copies the array once per tick; only the opt-in measured history is copy-free (333). React always uses the public getter (`libs/react/src/use-agent.ts:31`).

`message-history.ts` attaches an opaque key to arrays whose prefix has been *verified* identical:

- `ɵrecordMessageHistory` (55) marks same length and same assistant tail ID.
- `ɵsameMessageHistory` (84) and `ɵonlyTailChanged` (94) are the renderer's queries.
- Unmarked data always takes full reconciliation. IDs, length and `Object.isFrozen` are never treated as proof (`ownership.ts:36`).

### 1.5 Angular consumer

- `libs/angular/src/agent.ts:574-592, 797-815`: one source signal, one `computed` per field, so unchanged fields do not notify.
- `chat-transcript.component.ts` (428): rows are embedded views keyed by message ID.
  - The current answer lives in its own container (291-296), apart from history.
  - `#reconcile` (343-427) starts at the last index when the history key matches. It then runs `view.detectChanges()` only on a row whose identity, content, role, index or container changed.
- `chat.component.ts:1631-1722`: the per-row Markdown classifier has the same tail-only path; unchanged content/generation/phase is skipped.
- `measured-history.ts` (705): **experimental, opt-in** windowing. It mounts the viewport ±1 viewport, 16 rows initially, all when there are 32 or fewer. The live answer sits outside the measured rows.

### 1.6 AG-UI and React

These are less optimized (grep confirmed neither the AG-UI runtime nor the React package uses the certificates, so Angular Chat over AG-UI also takes the full reconciliation path every tick).

- `libs/ag-ui/src/runtime/text-messages.ts:24-99`: each text delta scans every ID (duplicate check), copies the array (`[...previous]`) and freezes it.
- `message-projection.ts:504-694`: `projectMessages` walks the whole transcript, and builds a Map of all previous messages, once per observation that is read (`session-publication.ts`: `present` runs on the first read; Angular reads on every notification). `selectCalls` (70-120) parses every tool call's arguments again, from three callers (189, 242, 530). Identity is preserved at the end, so rendering is saved but the projection is O(N).
- `reconcile-transcript.ts:21-76`: on a snapshot, its order wins and local-only rows stay after their nearest surviving anchor.
- React `message-list.tsx:916`: `Row = memo(RowView)`. The list still recomputes several `useMemo` maps over all rows and calls `rows.map` when `rows` changes (958-990, 1317). Skipping unchanged rows depends on stable props. I did not trace every row prop.

## 2. History

| Date | Commit / PR | What happened | Lesson |
|---|---|---|---|
| 05-02 | 35e0712fe #174 | `track $index` tore down rows per emission; now `track message.id`. Transient empty arrays mid-stream skipped. | Key by identity, never position. |
| 05-02 | b2bface0f #175 | A random optimistic ID per recompute recreated the row per token. | IDs are minted once, outside derivation. |
| 05-02 | 1545b65dc #176 | Matched messages by content to keep IDs. Later removed. | A text-equality fallback is a bug in waiting. |
| 05-02 | #177 | `values` snapshots lag deltas; merge, never replace. MutationObserver then showed 2 row adds, 0 removals (was 3 adds + 1 remove + 1 add). | Snapshots may be stale. |
| 05-02 | 9da6ba927 #186 | Append-only DOM renderer (`content.slice(lastContent.length)`) froze silently when content shrank. Replaced by about 30 lines of RAF-batched full reparse; classifiers keyed by ID; trace harness added. **This replacement lasted two days**: #193 (9c976aff0, 05-04) went back to pushing deltas into an incremental parser and removed the RAF. | Delta arithmetic needs a divergence check and a reset. Full reparse was a stopgap, not the end state. |
| 05-03 | cccd8444a #191 | Removed a hand-made `rawMessages` throttle because it "collapsed visible token streaming". | Stacked throttles add up to visible lumps. |
| 05-08 | aebe2ca86, a97721f75 #218 | `existing + incoming` fallback duplicated an answer: 1,520 characters vs 830 (1.83x). Fixed with a narrow heuristic. The captured 1,213-event fixture (841 canonical characters) **did not reproduce the bug**: its chunks accumulated correctly without the fix. The PR calls the change "defense-in-depth", tested only by a synthetic case; the cause was inferred, not proven. | A captured fixture proves nothing until it fails on the old code. |
| 07-06 | 9ec0cd852 #751 | That family of prefix heuristics dropped real deltas: 48 pipes on the wire, 35 rendered, 13 chunks lost, broken tables. Replaced by declared event kind plus canonical lock. | Never reconcile by comparing text with text. |
| 09-17 | recovery spec | A silent close had been reported as success. Now `interrupted`, partial text kept, Retry only when provably not dispatched. | Absence of evidence is not completion. |
| 09-21 | bf48ca566 #1116 | Framework-neutral runtime with its own reducer. | |
| 11-01/02 | 6643790a1 #1431 | In the old Angular bridge (`stream-manager.bridge.ts`), a 10,001-row snapshot made 50,015,001 predicate visits; replaced by a first-index map. Longest renderer task 219-244 -> 169-192 ms (follow). Unchanged classifier pushes 500 -> 0. | Find `findIndex` inside a loop first. |
| 11-04 | 1c22d08bc #1437 | Fresh empty arrays for tool calls/subagents invalidated all history per token. 3 empty publications per 3 deltas -> 0. | Empty-to-empty must be silent. |
| 11-06..08 | #1453, #1475, #1480 | Empty tool groups (501 reads each removed), shared config reads 501 -> 1, OnPush bodies (500 historical bodies skipped). | Per-row constant work dominates at scale. |
| 11-20/21 | 60617cc49; 655833e13 #1685 | Angular adapter replaced by the neutral session; its 16 ms default throttle went with it (option added in 734ad7e04). | |
| 12-12 | 37f7843d7 #1719 | The neutral reducer was O(n²) at completion: `findIndex` plus a full array copy per message. **It was never fixed there, not un-fixed:** that reducer dates from #1116 (09-21), six weeks before #1431 repaired only the parallel old bridge; #1685 (11-21) then moved Angular onto the unrepaired one. Batched; median completion 5,124 -> 98 ms, median longest task 5,145 -> 165 ms (10,000 rows, 200 deltas, three runs per build). Long-task *count* did not move (118 vs 119). | With two implementations, a performance fix and its count test must go to both, or be a gate on switching. |
| 12-12/13 | 0303d7b9f #1728 | Live response isolated from history templates. | Section 3. |
| 12-13 | 8c1de6804 #1732 | History keys. | Section 3. |
| 12-13 | 11110a8f5 #1735 | Row controls observe run state directly. | Section 3. |
| 12-15/16 | b750a0436 #1766, f44df101b #1785, 5da85f71b #1790 | Opt-in measured history; then a WebKit ResizeObserver-loop fix; then follow late growth only while pinned. | Windowing brought follow-up bugs at once. |
| 12-18 | b02e87670 #1808 | Verified echoes skip merge: 20,000 merge calls and 10,000 candidates -> 0. | |
| 12-18 | 905676c8e #1811 | Snapshot ownership calls 4 -> 2 over two publishes. | Capture once. |
| 12-18 | 29f8efddf #1817 | Removed per-row bookkeeping on ordered completion. | |
| 12-19 | 36c528828 #1827 | Suffix-scoped streaming scans. | |
| 12-26 | f210dda96 #1966 | Keep reading place, focus, selection. | |
| 12-29 | 09bfe6bc9 #2009 | Shared prefix `Tail`, lazy public array. | Change the representation last, once the contract is known. |

All dates are 2026. The arc: **identity bugs -> semantics bugs -> algorithmic complexity -> render isolation -> certificates -> shared representation.**

Unmerged prototypes (2026-12-20, branch `blove/multi-turn-revisions` and siblings) go further: checkpoint-bound incremental frames (ece41fe5e), a revision graph (2844edfbb, 64b39e909), and a 32-way paged trie for settled history (6cb1a85eb). They are not on main.

## 3. Performance techniques

| Technique | Problem | Stated effect |
|---|---|---|
| First-index map / batch reducer (#1431, #1719) | O(n²) snapshot merge | 50,015,001 visits -> linear; completion 5,124 -> 98 ms |
| Live row isolated from history (#1728) | Every history template checked per tick | 10,000 -> 0 checks across 105 ticks; time in >=50 ms tasks 8.99 -> 8.14 s. **Count of such tasks rose, 98.5 -> 110.5**; >=100 ms fell 14.5 -> 10.5 |
| Certified history key (#1732) | Renderer still walked history | 0 history visits in 156 updates after the response row was inserted (separate probe); against #1728, median of six alternating runs: long tasks 100.5 -> 63.5; long-task time 6.05 -> 3.74 s |
| Controls read run state themselves (#1735) | Run end re-rendered every row to toggle a button | 10,000 -> 0 template checks; *instrumented* completion tick 40.6 -> 13.7 ms, in a replay that has no Edit or Regenerate commands. End-to-end completion stayed about 95 ms |
| Exact-echo reuse (#1808) | Terminal frame re-merges all history | 20,000 merge calls -> 0 |
| Fewer temporary structures (#1817) | Garbage per completion | 20,002 position-map, 10,001 generation-map and 10,001 candidate writes, 10,001 wrappers removed |
| Suffix scope and lock-miss cache (#1827) | Per-delta scans | 200 deltas at 10,000 rows: 16,001,200 -> 2,000,200 element visits; with 2,500 settled tools, 3,126,250 ID comparisons per delta skipped |
| Shared prefix `Tail` (#2009) | The remaining array copy per delta | In the *measured-history* journeys only, no transcript copies through settlement (the default transcript, React and public `getSnapshot()` still copy per version read); ordered 10,000-row completion is 10,003 validation visits and one replay. No elapsed-time claim |
| Skip empty-to-empty (#1437) | False invalidation | 3 -> 0 publications |
| RAF coalescing (#186; removed by #193 two days later) | Parse per token | 9 classifier updates -> 1 flush (5,092 characters). The drop from 982 token events to 9 was **not** RAF: the spec attributes it to stable message references stopping the template's `@let` from re-evaluating |
| Incremental parser session plus structural sharing (#193, #803; current) | Re-rendering unchanged Markdown | One parser per `generation`, only the appended text pushed, `materialize()` keeps unchanged subtrees reference-equal. No timing found |
| Measured history (#1766, #1790) | Mounted row count | Opt-in. Follow gap 78 -> about 1 px windowed, 117 -> 1 px full |

**On coalescing.** The code changed direction more than once:

- April (99c746352 #107): everything, messages included, went from no throttle to 16 ms.
- May (#191) took messages back out; from then the old adapter throttled most fields at 16 ms but deliberately *not* messages.
- Its comment relied on the framework coalescing same-frame emissions.
- The current session does not throttle unless asked (langgraph README 826-831).
- `throttleListener` encodes the rules worth keeping: leading edge, one trailing call, the snapshot itself never delayed, the last change always delivered, and a run-ending change delivered immediately.

The 1-flush trace has a caveat. The spec calls it "a feature", but also leaves an open follow-up about a "jumpy" feel. One flush for a whole answer means the text appeared all at once: it is evidence of a *failure* to stream visibly in that run, or of a throttled tab, not of good coalescing (inferred). The renderer it measured no longer exists.

## 4. UI/UX behaviours and rules

- **Text does not shrink mid-stream** from a lagging snapshot that is a prefix of what is shown; a divergent snapshot or an authoritative final may correct it.
- **Keep the row when identity changes legitimately.** A reasoning-only row keeps its view when the answer arrives under another ID (`chat-transcript.component.ts:368-373`).
- **Do not move a row the person is using.** Selection, focus or drag stops a move between containers (376-384, #1966).
- **Follow only while pinned.** Re-pin on the person's own send or a thread replacement. Late growth is followed only if still pinned (#1790).
- **No smooth scrolling per token.** It queued about 12 overlapping animations a second and looked jerky; now a direct scroll (`chat.component.ts:1319-1350`).
- **Reasoning time** ends at the first text, tool call or completion. Restored history shows no invented duration (`reasoning-timing.ts`).
- **A stopped or interrupted answer keeps its partial text.** Recovery offers Retry, Check status or an explanation, according to proof.
- **Run-state changes affect controls, not message bodies** (#1735).

## 5. How it is tested and measured

- **Deterministic operation counts.** `testing/transcript-work.ts` (84 lines) proxies arrays to count index visits and lock freezes, with no clock. `terminal-work.spec.ts` runs 100/1,000/10,000 rows across 6 completion kinds and bounds visits by a multiple of length.
- **Scale invariants.**
  - `shared-transcript.spec.ts`: 200 deltas over 10,000 rows expose 0 public arrays.
  - `measured-history.spec.ts`: fewer than 128 history reads per step.
- **Render-work spies.** `chat-render-work.spec.ts` asserts 0 history reads for certified deltas *and* that a middle edit falls back and appears.
- **Differential testing.** #1817 compared new and old reducers on 2,016 combinations and 1,000 generated streams.
- **Captured wire fixtures.** The dedup fixture is a real 1,213-event stream, but it never failed on the old code (#218). The convincing one is #751: replaying captured events through the old guard reproduced the corruption byte for byte.
- **Mutation check.** The recovery spec requires inverting each new assertion, since interrupt tests there had passed vacuously.
- **Browser benchmarks.** 10,000 rows + 200 deltas, before/after medians, long-task count and total, follow gap, reading drift. Where the host was busy (#1808, #2009), the PRs make no timing claim.
- **Trace harness.** `NGAF_CHAT_STREAM_TRACE` logged bridge, classifier and flush events. Today it is `THREADPLANE_CHAT_STREAM_TRACE` or `window.__threadplaneChatTrace` (`libs/angular/chat/src/lib/streaming/trace.ts`), and **only one call site is left**, `content-classifier.ts:189`; the bridge and flush events are gone. I found no production telemetry for render cost. Session milestones exist (see Missed, item 5).

## 6. Lessons

1. **Fix semantics before speed.** Declare whether an event is delta, snapshot or authoritative. The lost table pipes (#751, proven by byte-identical replay) came from inferring that by comparing text; the duplicated answer (#218) was attributed to the same cause but never reproduced. Comparing text stays legitimate for events *declared* to be cumulative snapshots.
2. **Stable identity is the first performance feature.** Index keys and regenerated IDs destroyed rows per token (#174, #175).
3. **Hold the live message apart from settled history**, in both state and view tree. With the certificates it removes per-update *template and reconciliation* work on history (#1728, #1732). #1728 alone still scanned the list each tick, and per-token cost is fully independent of thread length only for LangGraph with measured history (#2009).
4. **Tell the renderer what changed.** Reference-equal rows still cost an O(n) walk to discover; a "same history" token removes the walk (#1732).
5. **A token must be proven and must fail safe.** Issue it only after a verified comparison; everything else reconciles fully. Test the fallback as hard as the fast path.
6. **Unchanged output must be the same object and must not notify.** This includes empty collections (#1437).
7. **Run state must not be an input to history rows.** Let the small control observe it (#1735).
8. **The end of a turn is its own hot path.** Completion took 5.1 s (#1719). Measure start, stream, completion and reopen separately.
9. **Keep state immediate and pace in one place.** Always deliver the last value, and bypass pacing at completion. An extra throttle in front of the framework's own batching looked worse (#191). Here that one place is Angular's scheduler, not the Markdown renderer.
10. **Use an incremental parser with an explicit generation, phase and reset.** Delta arithmetic on content that can shrink fails silently (#186), but the project did not settle on idempotent full reparse: it kept that for two days (#193), then made the contract explicit in #803. Within a generation text may only be appended; shrinking or diverging throws in development and rebuilds the parser in production.
11. **Guard complexity with counts, not clocks.** Counts survive a busy machine. #1431's count test covered only the old bridge, so the same O(n²) in the neutral reducer went unseen until #1719.
12. **Report the metrics that got worse.** #1728 removed all history checks yet the long-task count rose; #1735 cut a tick by two thirds with end-to-end completion unchanged. Zero redundant work is not the same as perceived speed.
13. **Windowing comes after cheap rows.** It needs height estimates, anchoring, focus and accessibility work, brought immediate follow-up bugs, and is still opt-in here.
14. **Capture external data once at the boundary**, then trust ownership inside (#1811).
15. **Avoid version chains.** Each streaming version should reference one base, or memory is retained per token (#2009).

## 7. Open problems and weak spots

- **The wire still resends the full thread** in `values` frames, so each terminal frame costs an O(n) pass. Incremental transport exists only as prototypes.
- **AG-UI is O(N) per token** (scan, copy, projection, argument reparse), and React has no history token. The optimizations are not uniform.
- **Growing text is replaced per delta**: `mergeMessage` builds a new content string each time. Real cost depends on the engine's string representation; I found no measurement.
- **Default event pacing is absent** in the neutral session: one synchronous publish per event.
- **Reading public `messages` is O(n) per version.** One consumer that reads it per update undoes the sharing, and the default Angular transcript, React and any app calling `getSnapshot()` do exactly that.
- **Complexity.** `create-session.ts` is 4,994 lines, and the reducer's many WeakMap/WeakSet proofs are hard to hold in mind. Bundle headroom at #2009 was 118 bytes (471,595 of 471,712).
- **Long tasks remain**: 74-86 tasks of >=50 ms "across arms" (before and after alike) at #1431, 118 vs 119 at #1719, and 63.5 after #1732, at 10,000 rows. These come from different benchmark runs.
- **10,000 rows is a stress case.** I found no stated distribution of real thread lengths, so its relevance to a typical thread is unknown.

### Coverage notes

Read in full or nearly so: the reducer, sharing, ownership, publication and history-contract files, and the nine named commits' diffs (some long outputs in parts). The 2026-05-08 spec was read in full and its plan in part. The other two named plans were read through their design specs, headings and key passages, not line by line. React was only sampled.

## Verification

Second pass, 2026-12-31, by an independent checker. Read: the reducer, shared transcript, ownership, publication, message-history, reasoning timer, stream projection (first part), transcript component, Markdown component, the AG-UI reducer and projection, the named commits, and the GitHub PR bodies (where nearly all the measurements are; the commit messages do not contain them). No benchmark was rerun. The sections above are already corrected.

| # | Claim | Result | Evidence |
|---|---|---|---|
| 1 | Declare events as delta, snapshot or canonical; never compare text with text | **Corrected in part** | Modes confirmed (`message-reducer.ts:48-74`). #751 confirmed: 48 vs 35 pipes, 13 dropped chunks, byte-identical replay. But #218's 1,520 vs 830 was a live observation whose cause was never reproduced: the PR says the fixture "didn't reproduce the original 1.83x duplication". And snapshot mode still uses `startsWith` in `mergeMessage`; #751 kept that deliberately. The rule is "never for deltas" |
| 2 | Stable row identity comes first (#174, #175) | **Confirmed** | 35e0712fe changes `track $index` to `track message.id`; b2bface0f says `randomId()` ran on every recompute and tore down the row on every token |
| 3 | Completion is its own hot path; a rewrite brought back O(n²) | **Corrected** | Numbers confirmed in PR #1719. The history is wrong: `git show bf48ca566:libs/langgraph/src/runtime/message-reducer.ts` already has the per-message `findIndex` and `[...messages]` on 09-21, before #1431 (11-01/02), which touched only `libs/langgraph/src/lib/internals/stream-manager.bridge.ts`. Long-task count was unchanged, 118 vs 119 |
| 4 | #1728 isolated the live response | **Confirmed** | PR body: 10,000 to 0 over 105 ticks; 8.99 to 8.14 s; 98.5 to 110.5; 14.5 to 10.5; six runs, "background CPU load varied". It also says completion still checked history once and reconciliation still scanned the list |
| 5 | #1732 history key skips the walk; unmarked data is fully reconciled | **Confirmed** | `ownArray` issues the key only when the first changed index is the last one and the previous array is owned; `chat-render-work.spec.ts` tests 0 reads and the middle-edit fallback. The timing was for "the initial version" of the PR against #1728 |
| 6 | #1735 run state is observed by controls | **Confirmed, qualified** | `message-control-state.ts` supplies a host-scoped signal. 40.6 to 13.7 ms is an instrumented tick in a replay without Edit or Regenerate |
| 7 | #2009: immutable prefix plus tail, array built only when read, no copies | **Corrected** | Structure confirmed (`shared-transcript.ts:12-34, 80-87`). "No copies" holds only for readers of the private path. `chat-transcript.component.ts:337`, React's `use-agent.ts:31` and `ɵsnapshotGetter`'s spread all build the array. The PR title says "measured Angular chat", and its body says "Reading each public version can still cost O(n)" |
| 8 | Published per event; opt-in per-listener pacing, last change delivered, bypassed at run end | **Confirmed, qualified** | `create-session.ts:2881, 4880-4895` (urgent = status is not `running`); `throttleListener` 270-295. Missing part: Angular coalesces downstream. The 200-delta workload produced 105 streaming ticks in #1728 (that the two fixtures are the same is inferred from the PR descriptions) |
| 9 | #1437: empty publications invalidated history | **Confirmed, evidence separated** | 3 to 0 per subject over three deltas, by guarding empty-to-empty in the old bridge. `publication.ts:59` is unrelated later work (31f71650f #1923, 12-24). In the neutral session the guarantee comes from `ownArray` returning the previous reference and a `computed` per field. #1437 deliberately left *non-empty* results always fresh, because the SDK mutated them in place |
| 10 | Delta arithmetic was replaced by idempotent frame-batched rendering | **Corrected** | True of #186 on 05-02, false of the product. #193 (05-04) removed the RAF and the reparse. The current component slices and pushes the delta (`streaming-markdown.component.ts`, `#process`). 982 to 9 was reference stability, not RAF |
| 11 | Complexity guarded by counts and differential tests | **Confirmed** | `transcript-work.ts`; `terminal-work.spec.ts` (3 sizes x 6 kinds, end-of-stream visits must be 0, a tail-only frame 0); #1817: 2,016 combinations and 1,000 streams. Limit: the probe does not see plain numeric loops, as its header says, and the differential comparison was a one-off, not a committed test as far as I found |
| 12 | Remaining gaps: O(n) terminal frames, O(N) AG-UI, prototypes unmerged | **Confirmed** | `text-messages.ts:36-41, 107`; `message-projection.ts:70, 504`; ece41fe5e and 64b39e909 are only on `blove/*` branches. Add React and Angular's default transcript to the O(n) list |

## Missed by the first pass

**1. The text renderer went round a full circle, and its final contract is the most transferable part.**

| Date | Commit | Rendering of streaming Markdown | Pacing |
|---|---|---|---|
| 04-10 | 99c746352 #107 | Before it: `marked.parse` of everything and an `innerHTML` replacement per token. After: an append-only DOM writer (485 lines), with one full render at the end | Default throttle 0 -> 16 ms |
| 05-02 | 9da6ba927 #186 | Writer deleted (it froze when content shrank). Full reparse into `innerHTML` | One RAF per frame |
| 05-04 | 9c976aff0 #193 | `@cacheplane/partial-markdown`: push the delta when the new text starts with the old, else reset the parser. Rendered through a component per node | RAF removed; framework tick |
| 07-12 | b7baa45f7 #803 | Explicit document `{generation, phase, content}`; the 600 ms "content went quiet" timer that used to call `finish()` was deleted | Framework tick |
| 07-12 | f30e4a495 #804 | An authoritative rewrite of a *completed* AG-UI message gets a **new generation**, so the parser is replaced. The first version of #803 had dropped such rewrites and a generated UI never appeared | |

What the current contract is (`libs/angular/chat/src/lib/streaming/streaming-markdown.component.ts`; design in `docs/superpowers/specs/2026-07-11-streaming-markdown-lifecycle-design.md`):

- The view takes *one atomic value*. Separate `content` and `streaming` inputs had allowed a new phase to be seen with old content.
- `generation` names one response attempt. Same generation means append-only; retry, regenerate and resume get a new one.
- `finish()` runs exactly once, from the runtime's terminal event, never from a timer, global "loading" state or being the last message.
- Four violations are named: complete-to-streaming, change after completion, shrink, divergence. Development throws; production rebuilds the parser from the full text.
- `materialize(parser.root)` turns the parser's mutable tree into a snapshot that shares unchanged subtrees, so the framework sees a new root but skips unchanged blocks. #193 hit this at once: the parser's stable root reference made signal equality hide every mid-stream update.

This is the missing link between the reducer's `delivery {generation, phase, outcome}` and the view: the reducer's proof that text only grew is what makes incremental parsing safe. Lesson for b4app: carry an explicit generation and phase with the text, and treat a non-prefix change as a parser reset. Full reparse per frame should not be presented as Threadplane's conclusion.

**2. The settled-history optimizations reach only one of the four main paths.** From the code:

| Path | Transcript array per update | Renderer walk |
|---|---|---|
| LangGraph, Angular, measured history (opt-in) | not built | tail only |
| LangGraph, Angular, default | O(n) copy per tick | tail only |
| LangGraph, React | O(n) copy per version read | all rows mapped, then `memo` |
| AG-UI, either framework | O(N) per delta plus an O(N) projection | full reconciliation |

Benchmarks of one path must not be quoted for another. A reference copy of a normal-sized thread is cheap (inferred), so the larger gains came from not running history *templates* and from removing O(n²), not from removing the last copy. #2009 claims no elapsed-time gain and cost +2,538/-468 lines. For b4app, take the isolation and tail certificate before any shared-prefix type.

**3. The proof of an unchanged prefix has to survive every stage between reducer and view.** `reasoning-timing.ts` sits between the two (`create-session.ts`, `reasoningTimer.observeRows(rowsOf(state))`) and stamps durations onto rows, which would produce a new array and break the token on every publication. It therefore keeps its own `{source, result, stampedPrefix}` and rebuilds only the tail when the source prefix is certified. The snapshot-ownership step does the same (`ownMessages`), as do the scroll-prompt list, classifier cleanup and new-reply tracker (`chat.component.ts:1331, 1409, 1638`; `libs/content/src/messages/new-replies.ts:43`). One decorating or filtering step that rebuilds the list silently returns the whole system to O(n) per update, and still renders correctly, so only a count test finds it. In b4app, check each projection between the store and the transcript for this.

**4. Tail certificates have narrow conditions.** `ɵrecordMessageHistory` needs equal non-zero length, assistant tails and the *same tail ID*. `ɵonlyTailChanged` also accepts one appended assistant row, but the default transcript calls the stricter `ɵsameMessageHistory` (`chat-transcript.component.ts:354`), so the update that inserts a response, a user message, a tool row or an edit takes the full path. #1732's "0 visits in 156 updates" is worded "after response insertion" for this reason. A turn with many tool rows therefore has more full passes than the benchmark's single text answer (inferred). Any invalidated historical row also forces a full pass.

**5. Telemetry hooks that exist (relevant to the measurement part of the request).** The neutral session records first-seen wall-clock milestones: `streamStartedAt`, `streamErrorAt {at, kind}`, `interruptReceivedAt`, `interruptResolvedAt`, `threadCreatedAt`, `threadPersistedAt`, `toolCallStartedAt`, `toolCallCompletedAt` (`libs/langgraph/src/runtime/lifecycle.ts`), as a source separate from the transcript so it causes no row updates. "Nothing here is stored or sent." Angular Chat adds `inputSubmittedAt`, `firstMessageSent`, `messageCount` (`libs/angular/chat/src/lib/lifecycle.ts`). Limits: `streamStartedAt` is the first *event* of any run and is set once per session, so it is not time to first visible token, and cannot give per-turn latency. I found no milestone for first text, last text, settled or first paint. b4app would need per-turn values: submit, first event, first visible text, last text, settled.
