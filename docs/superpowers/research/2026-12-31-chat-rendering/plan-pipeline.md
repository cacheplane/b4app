# Plan draft: rendering pipeline performance of the b4app transcript

Lens: cost per token, tick, event and thread open. Drafted 2026-12-31 by reading only; nothing was built, run or timed.

**Base.** Line numbers are for `8c32e60e` (this worktree). Work must start from `origin/main` (`3dd6359d`), where #531 shifts lines in `TranscriptView.swift`, `WorkspaceModel.swift` and `ThreadsView.swift`, and adds `WorkspaceModel+History.swift`.

**Labels.** [code] I read it for this plan. [record] a number in the repo's decisions or gate records. [state] taken from `b4app-state.md`, not re-read. [inferred] reasoning that needs a measurement. Lesson ids (B2, G5) are those of `lessons.md`.

**Short paths.** `UI/` = `Sources/WorkspaceUI/`; `WM` = `UI/WorkspaceModel.swift`; `TV` = `UI/TranscriptView.swift`; `DT` = `UI/DenseTranscript.swift`; `SS` = `Sources/Coordinator/SessionService.swift`.

---

## 1. Thesis

1. **The text path is right; the rest of the pipeline is not built like it.** A Codex or Claude token never touches `detail` (`WM:2806-2813`). Every other event replaces `detail` and re-projects the whole thread on the main actor, before the 150-row window is cut (`TV:415-421`).
2. **The main change is to give work events what text already has**: unchanged values stay the same values, one owner says what changed, and only the changed turn is laid out again.
3. **Windowing and new containers come last, and are not proposed here** (G1). The eager 150-row stack is a deliberate, tested choice (D-237).
4. **Nothing in the shipped apps is measured**, so most rankings are hypotheses. Phase 0 can reorder phases 2 to 5.
5. **Two correctness faults come before the speed work**, because caching and batching would build on them.

### Cost model today, and the target

n = items in the thread, w = drawn rows, b = the open block.

| Trigger | Today | Target | Item |
| --- | --- | --- | --- |
| Token | append, O(delta) | keep | guard only |
| Reveal tick | one parse, one row, O(b) inline parse and layout, one `scrollTo` | O(new text) where b is large | 5.x |
| Tool or message event | JSON encode and decode on main, O(n log n) projection, twice on the Mac while the card is up | lay out one turn; one shared sort | 2.x |
| Live command output (Codex, up to 4 Hz) | as above, with up to 64,000 characters | no `detail` write | 2.4 |
| Turn end | event, then a full read 200 ms later: at least two projections | an equal read changes nothing | 2.2 |
| First scroll tick back | one whole projection | no turn laid out | 2.5 |
| B4 stream frame | whole read, whole-reply reparse | incremental parse, paced reveal | 3.1 |
| Thread open | whole read, then draft read, parse on main, up to 150 rows in one pass | warm documents, stepped rows | 4.x |

---

## Phase 0. Measure (no behaviour change)

Lands first. Each later item quotes a before and an after from these tools.

### 0.1 Work counters that also exist in Release

- **Problem.** The only projection counter is `#if DEBUG` (`DT:197-208`). `WorkCard.of` has none, and neither do row and block bodies. `aTokenDoesNotRerunTheGrouping` therefore proves the transcript only. No test counts a tool event, a turn's end or a scroll.
- **Lessons.** J1 (counted work at two sizes), J16 (an injected counter), J2 (pair "not touched" with "an edit still shows"), J3 (assert the exact set), J4 (public behaviour, so the guard survives a rewrite), B5.
- **Change.** Both platforms. `UI/Streaming/RenderWork.swift`: a main-actor class of plain integers (`projections`, `groupsLaidOut`, `itemsSorted`, `cardBuilds`, `evidenceFormatted`, `settledParses`, `rowBodies`, `blockBodies`). It is not `@Observable`. Pass it into the projection and stream store, and to rows through an environment value that is nil by default and never changes. Keep `projections(of:)` until its tests move over.
- **Tests, in ordinary CI, at 20 and 1,000 items.** Apply an event sequence to the model and host the view: 50 deltas; one `tool.started`; one output flush; a turn's end with its refetch; one scroll-back. Assert today's real numbers. Each later item lowers them in the same pull request.
- **Success.** Every row of the table in section 1 except thread open has a count in CI.
- **Risk.** Body counts can vary with SwiftUI's update grouping. Assert exact counts for pure work, and the set of row ids for bodies. **Effort** M. **Depends on** nothing.

### 0.2 Signposts at the seams

- **Problem.** No `OSSignposter` in `Sources` or `Apps` [state], so an Instruments trace cannot be read by phase.
- **Lessons.** K4 (outside the observed state), K7 (duration and cause), K6 (from the user's moment).
- **Change.** `UI/Diagnostics/RenderSignposts.swift`. Intervals: `apply` by event kind (`WM:2634`), `project`, `card`, `settled parse`, `reveal` (around `parser.push`, in `MessageStream.reveal`, never inside the Foundation-only parser), `open` from selection to first settled layout. Metadata is counts and enums only; no `String`.
- **Success.** One trace of a running turn splits main-thread time among these intervals. **Risk** low. **Effort** S.
- **Boundary.** A per-turn record, an in-app page and MetricKit belong to the telemetry plan. This item supplies the seams.

### 0.3 A Release replay harness on the Mac, and a streaming scenario on iOS

- **Problem.** The one tick benchmark (`StreamingTickTimingTests`) is a debug build with short rows and no card. It stops its clock while the run loop turns, so its 7.4 to 7.8 ms median [record] is a lower bound for a tree the Mac no longer ships. `swift test` cannot run the suite in Release [state]. D-252's budget of no frame over 16 ms was never measured.
- **Lessons.** J10 (replay, control run, idle window), J12 (test what ships), J6 (report a set of numbers), J7 (interleaved pairs), J8 (journey, size, content, phase), J11 (keep the probe cheap).
- **Change.** Extend `Tests/macOSSmoke/Harness` with a probe that hosts the real `ThreadDetailView`, card and composer included, over a scripted transport. Extend `Tests/iOSLayout/Harness/TabFrameProbe.swift` with a streaming scenario. Seeded fixtures at 20, 200 and 2,000 items: prose, code, tables, a tool-heavy turn, one 100 KB reply. Journeys: following, reading back while a reply streams, opening A, B, A, a turn's end, 10 s idle.
- **Report.** Milliseconds beyond the frame budget per second, longest main-thread interval, counts over 16.7 and 50 ms, each by phase, with load, thermal state, refresh rate and Reduce Motion.
- **Use.** By hand, results in a gate record. It is not a CI time gate.
- **Risk.** Building tooling for its own sake: Threadplane spent about a month on trace tooling that never gave a frame rate (J11). Limit: one harness file per platform, no trace parsing. **Effort** M.

### 0.4 Cheap experiments that decide the order

| Question | Method | What it decides |
| --- | --- | --- |
| How long are real threads (items, turns, text, longest reply and output)? | read-only aggregate, counts and lengths only; **needs the owner's word, since it reads their data** | phase 2 before 4, or the reverse |
| How do `entries` and `WorkCard.of` grow at n and 16n, by item count and by text length? | the `ParserTimingTests` method (thread CPU time, interleaved, fail at 64 times) | how far 2.3 must go |
| Does a tick have a floor cost set by the window (D-419's finding applied to the reveal)? | one character into a short paragraph, in 1 row and in 150, real window, Release | 5.2 (fewer ticks) against 5.3 (cheaper ticks) |
| How do an open paragraph, list and table grow? | twins of `CodeFenceTimingTests`, 24 characters a tick, arriving mid-row | whether 5.3 and 5.4 exist at all |

**Effort** S. The CPU-time test joins the `B4APP_TIMING` step in CI. The hosted wall-clock twins stay by hand, as `CodeFenceTimingTests` does; add that suite to AGENTS.md, where it is missing.

---

## Phase 1. Correctness the later phases stand on

These may overlap a scroll or data-flow plan. They are here as dependencies. Each starts from a failing test.

### 1.1 Anchor the row window while the reader is held

- **Problem.** `window` always keeps the last `shown` entries (`DT:327-339`). `hold()` changes only `holds` (`TV:58-60`), so arrivals remove rows above a held reader. `toggle` also never grows `shown` (`TV:51-54`), unlike `reveal` (`TV:37-49`). On a 12-row iPhone page, opening a 12-step turn cuts out its own line. Follows from the code; not reproduced.
- **Lessons.** G5 (anchor to a row, and handle its removal), G6.
- **Change.** Both platforms, one pure rule: `DenseTranscript.window(_:shown:from:)`, where `from` is the id of the first drawn entry noted when a hold begins or a line is toggled. If that entry is gone, use the next surviving one, then the previous. `TranscriptFolds` stores the id and clears it on release.
- **Also.** `Run.id` is its first entry's id (`TV:466-469`), so a cut inside an opened turn renames the run on each arrival. The anchor stops that while held. When following, give the run the id of its line where it has one.
- **Success.** Pure tests: a 12-row window of an opened 12-step turn contains `steps-<turn>`; arrivals while held keep the first id; a fold at the turn's end adds nothing above. Hosted: the same row's frame does not move.
- **Risk.** Rows grow while held; the hold's end bounds that. `showOlderPage` on `origin/main` must use the same rule. **Effort** M. Amends D-237 and D-334.

### 1.2 Give whole-thread reads a position in the event stream

- **Problem.** `ThreadRead.Result` has no sequence (`Sources/WorkspaceProtocol/Commands.swift:537`). `refetch` and `loadDetail` assign `items` and `turns` outright (`WM:2221-2222`, `1665-1673`). An older read that lands after a newer event wins.
- **Lessons.** A1 (declare what an update is), C3.
- **Change.** The coordinator samples epoch and sequence **before** its database reads in `readResult` (`SS:896-903`). Rows are written before their events are published, so the read then covers at least that position. `MirrorTransport` does the same with its own sequence. The model notes the sequence of the last event applied per item and turn. A pure `ThreadMerge.adopt(read:at:over:)` keeps rows touched after the read's position.
- **Success.** Model test: hold a read's answer, apply `tool.completed`, release the read; the tool stays completed.
- **Risk.** Deleted rows must still go: a row missing from the read is kept only if an event newer than the read wrote it. **Effort** M.

### 1.3 Reconcile that converges

- **Problem.** After a gap every event is dropped (`EventCursor.swift:22-33`, `WorkspaceClient.swift:213-237`). `refreshSnapshot` takes sequence S, awaits servers, settings and environments, and only then resets the cursor to S (`WM:1208`, `1255-1264`). An event in between makes the next one a gap again. `SocketServer.serve` can start one: it reads the sequence, awaits the hello's write, then subscribes.
- **Change.** Keep events received during a gap in a bounded buffer. On `resetCursor(S)`, deliver those after S when they are contiguous, else ask again. In `SocketServer.serve`, subscribe before reading the sequence and skip events at or below it.
- **Success.** `WorkspaceClientTests` with a fake transport: deliver 1, skip 2, keep delivering while the reads are slow; one snapshot request, no event lost. **Risk** medium: this is the connection path. **Effort** M. **Lesson** B2 (never guess; fall back to a full pass).

---

## Phase 2. Make an event that is not a token cost one turn

The largest structural gap (B5, A7). Small, safe steps first.

### 2.1 Stop building text to answer yes or no

- **Problem.**
  - `isOwnMessage` copies the trimmed text to test emptiness (`DT:487-491`), for every ended turn.
  - `stepRow` decides `opens` through `ToolEvidence.detail` (`DT:852-855`), which pretty-prints a non-string `input` (`UI/ToolEvidence.swift`, `text(_:)`). Claude Code's tool inputs are objects, so each step of an opened turn pays this on every projection.
  - `ActivityLine.folded` carries whole items into the value that is compared; in `Sources` only `!folded.isEmpty` reads it (`DT:106`). Tests read its ids.
- **Lessons.** H4, B9.
- **Change.** Both platforms. `contains { !$0.isWhitespace }`; `ToolEvidence.hasDetail(of:)` by key presence; `folded` becomes ids.
- **Success.** `evidenceFormatted` is 0 per projection with every row closed. A table test over the corpus fixtures: `hasDetail == shows(detail)` for every item. **Risk** low; that equality is the guard. **Effort** S.

### 2.2 Keep the old values when a read says the same thing

- **Problem.** Each turn, request or thread event schedules a full `thread.read` (`WM:2637-2643`, 200 ms) that replaces every array with freshly decoded storage. The setter's equality check, if present, then compares every string. Any comparison downstream (2.3, SwiftUI's own) loses its fast path. `detail = current` is also assigned for event kinds that changed nothing (`WM:2855-2858`).
- **Lessons.** A6 (equal output is the same value and does not notify), A7 (the proof must survive every stage), B2, D3.
- **Change.** Both platforms. A pure `ThreadDetail.adopting(_ old:)` in the model layer: for each item, turn and task of the new value that equals the old, keep the old one. If nothing differs, do not assign. Run the deep comparison off the main actor, then recheck the generation guards that `refetch` already has. Apply it in `refetch`, `loadDetail` and `patchItems` (main).
- **Success.** A refetch that returns the same rows gives 0 projections and 0 card builds. A refetch with one changed item lays out one turn after 2.3. Paired test: one changed character still shows.
- **Risk.** The extra hop can let an event in between: merge by 1.2's rule after the hop, never before. **Effort** M. **Depends on** 1.2.

### 2.3 One ordered thread, and a layout cached per ended turn

- **Problem.** `entries` filters, sorts, builds the sub-agent tree and lays out every turn, hidden ones included (`DT:214-296`). `WorkCard.of` filters, sorts and builds a second `Tree` (`UI/ThreadCard/WorkCard.swift:218-221`) to draw one turn.
- **Lessons.** A7, B2, B5, C1, C5; and B1's order: isolate before windowing.
- **Change.** Both platforms.
  1. Extract a value `DenseTranscript.Order` (ordered items, tree, top level, group keys, plan left by each group). `entries`, `WorkCard.of`, `reveal` and `holders` take it.
  2. `ThreadProjector`, a main-actor class that is not observable, owned beside the detail (`@State` in `ThreadDetailView`, and in `ThreadPage` on the phone). It keeps the last `Order` and, per ended group, its `[Entry]` with the inputs that made it: items with descendants, turn, the open ids that concern it, its tasks, `earlier`, form, `inCard`. Same inputs, same array.
  3. Running groups are never cached.
- **Why comparing is cheap enough.** After one `upsert`, all other items share storage, so strings and dictionaries compare by identity first [inferred from the standard library; confirm in 0.4]. If the scan still shows at 2,000 items, let `upsert` report what changed and skip the scan (B2's certificate). Do not start there.
- **Success.** At 20 and at 1,000 items: a tool event lays out 1 group and sorts once for transcript and card together. Property test: cached equals fresh over random event sequences with folds, sub-agents, plans, superseded sends and open work (J2, J17).
- **Risk.** Stale rows, the usual price. Inputs that are easy to miss: `earlier` (a plan crosses turns), superseded sends, `unfolded`, and children that name another turn. `folds.unfolded(card:)` and `ClosingRows.kept` change state inside `body`, so the projector must not skip those calls. **Effort** L (two pull requests: `Order`, then the cache). **Depends on** 0.1, 1.1, 2.1, 2.2. New decision; amends D-255.

### 2.4 Live command output outside `detail`

- **Problem.** The coordinator republishes a running Codex command as `tool.started`, at most every 250 ms per item, with up to 64,000 characters, in the payload twice (`SS:138, 144, 2338-2361`). Each one is a `detail` write and a full projection. The Mac's card draws only finished work (`WorkCard.swift:555-557`), so none of it is visible there.
- **Lessons.** C6 (growing evidence gets its own channel), C4 (audit by kind of growing thing), E2.
- **Change, client only.** `LiveOutputStore`, held like `MessageStreamStore`. In `applyToDetail`, when `tool.started` differs from the held item only in `aggregatedOutput`, and the held item already has some output, write to the store and do not assign `detail`. The first output must still go through `detail`: until then a Codex command row cannot open, since `shows` ignores its `cwd` (`DT:711-714`). An opened step's output becomes a leaf view that alone reads the store. Completion clears the entry.
- **Success.** A fixture command printing 64 KB over 30 s: 1 projection for the first output, 0 for later flushes, on both platforms. An open iPhone step still grows.
- **Risk.** `detail` holds stale output until completion or a refetch. Copy, "Show all", "Show in Transcript" and the CLI (`ConversationCommands.swift:643`) must read the right source. **Effort** M.
- **Owner question.** Should the Mac show running output at all? No decision found that chose to hide it.
- **What stays.** Decoding, the socket, the database and the hub still carry it whole; see 6.1.

### 2.5 Keep folds and holds from re-projecting

- **Problem.** On the Mac `TranscriptContent.body` reads `folds.holds` through `unfolded(card:)` (`TV:72-79, 401`), so the first scroll tick back projects the thread inside the gesture. On both platforms the content gets a new `lineOpened` closure each time (`TV:213`), and `folds: TranscriptFolds()` allocates on each parent body (`TV:174`, `ThreadPager.swift:265`).
- **Lessons.** B3 (check who subscribes), B6 (the least stable input), B4 (run-wide flags are not row inputs).
- **Change.** After 2.3 a hold flip is a cache hit, so this is about the diff. Move the readers of `holds` into leaves: the pill, and a modifier for the size anchor. Hold `lineOpened` as a stable action object. Make the folds argument optional and create the default once. Pass the transcript only what it draws (items, turns, tasks, thread id), so a read marker or a request does not reach it. A usage or unrelated connection event should not rebuild the card: compute `cardFacts` in a small child that passes an `Equatable` value.
- **Success.** One scroll-back: 0 projections, 0 groups, row bodies `[]`. A usage event for another connection: 0 card builds.
- **Risk.** Medium. `defaultScrollAnchor` must change in the same update as the hold; the existing hosted scroll tests decide. **Effort** M. **Depends on** 2.3.

### 2.6 Decode once, off the main actor

- **Problem.** `JSONValue.decode` encodes to JSON with sorted keys and parses it again (`Sources/WorkspaceProtocol/JSONValue.swift:104-107`). `applyToDetail` calls it on the main actor for each item and turn event (`WM:2814-2822`).
- **Lessons.** A8 (take ownership once, at the boundary), E6 (bulk work is a good candidate for off-main).
- **Change.** Both platforms. `WorkspaceClient.handle(line:)` already runs on the client actor and yields in order. Decode the typed parts there (`displayItem`, `turn`, `thread`, `runtimeRequest`) and carry them beside the envelope as an uncoded field. Keep the `JSONValue` path for unknown kinds.
- **Success.** The `apply` signpost at 64,000 characters of output, before and after. No main-actor `JSONValue.decode` for those kinds. **Risk** low; order is unchanged. **Effort** M. **Needs 0.2 first**: at ordinary sizes it may be negligible.

### 2.7 Apply a burst as one change. Speculative

- **Problem.** `observe` applies events one at a time (`WM:2596-2599`). After a stall or a sync batch each is a `detail` write. SwiftUI may already fold writes made before its next update, so the gain is unknown.
- **Lessons.** C2 (a turn's end is its own hot path), E1 (first at once, last always).
- **Change, only if the harness shows bursts.** Drain what is ready, fold it into one `current`, assign once. A single event is never delayed. Keep each event's side effects in order (announcements, `streams.complete`, `turnFinished`). **Effort** M. **Depends on** 1.3.

---

## Phase 3. B4 replies join the streaming path

### 3.1 Feed a growing partial reply into a `MessageStream`

- **Problem.** For a B4 thread the coordinator publishes only `thread.updated`; the model waits 200 ms and reads the whole thread. No stream exists, so `document(for:)` misses its cache whenever the text grew and parses the whole reply on main (`MessageStreamStore.swift:140-153`). Text arrives in steps, and "Partial reply." stands under it while it grows (`TV:746-751`).
- **Lessons.** A1 (treat it as a declared snapshot), A4 (generation and phase), A5 (append, replace or violation, decided in advance), C4.
- **Change.** Both platforms, no wire change. The stored item already has what is needed: `payload.partial` declares an unfinished snapshot, and `nativeItemId` equals the item id (`ProtocolProjection.swift`, the insert). Add `MessageStreamStore.snapshot(_ text:for:)`, called where a read is adopted:
  - extends what was received: append the rest;
  - identical, or a shorter prefix: nothing;
  - anything else: a new generation, shown at once.
  - The first snapshot after opening mid-reply is shown whole, never replayed (`revealedPrefix` exists for this).
  - `partial` gone, or the turn ended: `complete`.
  - Hide "Partial reply." while the turn runs.
- **Success.** A fixture reply growing in 50 steps: `settledParses` is 0 while it grows and 0 at the end; the row's identity is kept; characters shown rise on each tick. Paired tests: a rewritten reply shows the new text; an interrupted reply keeps its note.
- **Risk.** The prefix check is O(reply) per read, not per tick. It amends D-252's "never derived by comparing texts", and the decision must say why a declared snapshot differs from a delta. **Effort** M. **Depends on** 1.2.

### 3.2 Narrow the read behind each frame. Needs a count first

The coordinator still fetches a whole image per accepted frame and the client still reads the whole thread. Count reads and bytes over one B4 run. If they matter, publish the changed items with the projection commit: `commit.changedItemIds` is already there. **Effort** M to L.

---

## Phase 4. Opening and switching threads

### 4.1 Keep parsed replies across a switch, and share them between stores

- **Problem.** `reset()` drops `settled` (`MessageStreamStore.swift:113-118`), so A, B, A parses A again. On the iPhone a page draws from its own `still` store until the live store has a reply (`TV:189-192`), so the first token after an open parses the drawn replies again. Recorded: 0.115 s for 150 replies of 6 KB at `-O` [record].
- **Lessons.** D10 (one parse per text), B7 (the live-to-settled handover is itself disruptive).
- **Change.** Both platforms. A `SettledDocuments` cache by item id and text, bounded by total UTF-8 bytes, least recently used out first. One instance per model, given to the live and the `still` stores. `reset()` keeps it; an account change clears it.
- **Success.** `settledParses` is 0 on the return to A and 0 at the first token after an iPhone open. A changed text parses again.
- **Risk.** Memory: record the footprint at the bound. Text of a deleted thread or signed-out account must go. **Effort** S.

### 4.2 Parse the first window before showing it, off the main actor

- **Problem.** Cold replies are parsed inside row bodies on main.
- **Lesson.** E6. **Change.** In `loadDetail`, between the read and `detail = next`, parse the replies of the first window in a detached task and seed `SettledDocuments`. Keep the generation guards. Parsing is bounded by the window, so first paint is not held up by history.
- **Success.** 0 main-actor settled parses on a cold open. The open interval must not grow; if parsing is not a visible share of it, drop this item. **Effort** S. **Depends on** 4.1, 0.3.

### 4.3 Read the draft beside the thread

- **Problem.** On an ordinary open `draft.read` starts after `thread.read` returns (`WM:1625-1660`). The tab path already reads both together (`PreparedThread`).
- **Change.** `async let` for both when switching threads. `draftReadsOwed.remove(id)` must move to before both reads start, as its comment requires. **Success** one round trip less in the `open` signpost. **Risk** draft restore order; `pendingDrafts` still wins. **Effort** S.

### 4.4 Draw the last screens first on the Mac

- **Problem.** Up to 150 rows are laid out in one pass. The recorded debug curve is 160 ms for 100 rows and 510 ms for 300 (D-237); 150 and Release were never measured.
- **Lessons.** G8 (open at the tail, grow by frames), G3 (never estimate). The repo's own precedent is D-334: 2, 6, 10, 12 rows, one step per refresh.
- **Change.** Mac and regular-width iPad. Reuse `previewLimit` and the pager's stepping: about two screens first, then batches per refresh up to 150. Rows stay eager and exactly measured, so D-237's fault does not return. Stop growing while the reader holds the view, and grow under 1.1's anchor.
- **Success.** Release harness, selection to first settled layout, at least six interleaved pairs, and the longest interval during growth. The end stays at the end through every step.
- **Risk.** Growth above a pinned end is where past attempts failed (D-237, the #376 trials). **Do not start unless 0.3 shows first layout is a large share of the open.** **Effort** M. **Depends on** 1.1.

Bounded or paged reads on open are in 6.2.

---

## Phase 5. The tick

### 5.1 Pass `streaming` only to the last block

- **Problem.** `streaming` is part of every block's equality (`MarkdownText.swift:48-50`), but only an open fence uses it (`:70`). At completion every block of the reply is evaluated again, at the busiest moment.
- **Lessons.** B4, B11, C2. **Change.** In `MarkdownBlocksView`, pass `streaming && block.id == blocks.last?.id`, applied at each level. Only the last block can still be open. A fence that its container closed offers Copy at once, which is correct.
- **Success.** Block bodies at completion are the last block only. Test nested fences in lists and quotes. **Effort** S. **Depends on** 0.1.

### 5.2 One display-aligned clock, paced by time

- **Problem.** `DisplayTicker` sleeps 1/60 s and then works (`RevealTicker.swift:36-41`), one loop per stream. Its period is longer than a frame, it drifts, and a slow frame slows the text because pacing counts ticks (`MessageStream.swift:102-114`).
- **Lessons.** E4, E8 (cancel on teardown), E3 (cheap ticks before fewer ticks).
- **Change.** Both platforms. A `CADisplayLink` ticker behind the existing `RevealTicker` seam, one per store, reporting elapsed time. The step is a pure function of backlog and elapsed time that gives today's step at 1/60 s. `ManualTicker` stays. Start at 60 Hz. If the floor cost (0.4) is large, use 30 Hz or per-word steps; if small, 120 Hz becomes an option, which on an iPhone also needs `CADisableMinimumFrameDurationOnPhone`.
- **Success.** Doubled and empty frames per reply fall in the harness; a forced 50 ms stall leaves the reveal on time. With no backlog, no link runs, and none outlives a closed thread.
- **Risk.** An invalid or hidden view gives no ticks on macOS, so completion must not depend on one. **Effort** M. Amends D-252. **Depends on** 0.4.

### 5.3 The open paragraph: parse only what is new. Speculative

- **Problem.** Each tick, `InlineText` runs `AttributedString(markdown:)` and the link filter over the whole open paragraph, then lays it out (`MarkdownText.swift:143-152`). D-256 joins single-newline lines into one paragraph, so it can be long.
- **Lessons.** D2, D3, D4. Precedent: D-292, where a late tick of a fence fell from 1.95 s to 6 ms (debug) [record].
- **Change, only if 0.4 shows growth.** Step one: at a line break where no inline marker is open (`InlineProjection.Scan` knows), keep the attributed text of the finished lines and parse only the rest. It is still one `Text`, so selection is unchanged. Step two, only if layout dominates: finished lines as frozen chunks while open, as fences do.
- **Success.** The 16n twin stays under 64 times. Chunk-invariance test: the same drawn text as a whole parse for random splits, with emphasis across line breaks. **Risk** wrong emphasis at a split. **Effort** M.

### 5.4 The open table: check before touching

The table's `Grid` body is rebuilt per tick (`MarkdownTableView.swift:10-32`), but `InlineText` holds only a `String`, so unchanged cells are probably skipped and the cost is the grid's measuring [inferred]. Run the twin first. If it is quadratic, key rows and compare them, or fix column widths while the table is open and settle once at the end, as one change. **Effort** M.

### 5.5 Stop pacing what nobody sees

- **Problem.** Pacing depends on transcripts on screen and Reduce Motion (`MessageStreamStore.swift:75-77`), not on window occlusion. With pacing off, every delta parses, with no cap.
- **Lessons.** E7, E2. **Change.** When occluded, buffer and reveal on return. Under Reduce Motion, fold deltas into one reveal per frame. **Success** 0 reveals in a minimised window; at most one parse per frame under Reduce Motion. **Risk** VoiceOver announcements must not wait on a reveal. **Effort** S.

---

## Phase 6. Below the view. Each needs its count first

| # | Item | Evidence | Gate | Effort |
| --- | --- | --- | --- | --- |
| 6.1 | Send live output as an append with an offset; write it to the database every few seconds and at completion; count UTF-8 bytes incrementally | `SS:2169-2184` calls `text.count` per chunk; each flush is a whole-payload change-log row (`SQL/0002_changes.sql:40-73`) that syncs to the hub | bytes on the socket and rows per noisy command; do 2.4 first. The CLI and `MirrorTransport`'s overlay must learn the event | L |
| 6.2 | Reads that carry less: honour `peek` on the Mac's wire for unopened threads, then a tail-first read | the Mac's `peekThread` asks for a whole read (`WorkspaceClient.swift:47-56`; `SS:896-903`) | `thread.read` count and bytes with three agents at work; needs 1.2. #531's `thread.history` pages are the pattern to reuse | M, then L |
| 6.3 | Fewer SQL statements per token; join deltas of one item within about 16 ms | about 7 to 8 statements per delta on two serial actors [state] | time from delta to publication with four streams. It affects latency, not frame rate | M |

---

## Budgets to hold afterwards

Counts gate in CI at the exact number; times are reported by hand beside them (J1, J5). The times are provisional until 0.3 gives a baseline.

| Journey | Count | Time (Release, reported) |
| --- | --- | --- |
| Delta | 0 projections, 0 card builds | |
| Tick | 1 row body; block bodies = the open block | p95 under half a frame |
| Tool event, 20 and 1,000 items | 1 sort, 1 group laid out | no interval over 16.7 ms |
| Later output flush | 0 projections | |
| Equal refetch | 0 projections | |
| Scroll-back | 0 projections, no row bodies | |
| Return to a thread | 0 settled parses | set from the baseline |
| 10 s idle | 0 projections, 0 ticks | about 0% of a core |

A pull request that removes a budget must name its replacement: Threadplane deleted the guard of a quadratic merge in a rewrite, and the bug came back to users (J4).

## Order and size

1. **Phase 0** (0.1, 0.2, 0.4 together; 0.3 alongside).
2. **Phase 1**: 1.1 and 1.2 first, 1.3 beside them.
3. **Phase 2**: 2.1, 2.4, 2.2, 2.3, 2.5. 2.6 and 2.7 only on evidence.
4. **Phase 3**: independent of 2.3, and can move up if the owner uses B4 threads most.
5. **Phase 4**: 4.1 and 4.3 are small and can go any time after 0.1.
6. **Phase 5**: 5.1 any time; the rest waits for 0.4.
7. **Phase 6**: only on counts.

If real threads turn out short (tens of items), 2.3 drops in value and phases 3, 4 and 5 go first. 2.1, 2.2, 2.4 and 5.1 are worth doing at any size.

**Every pull request**: focused suites through `Scripts/test-swift.sh --filter`; new inputs in `Scripts/ci_scope.py`; a `D-NNN` file numbered when the pull request opens; a gate record with paired numbers, and what they do not show; `docs/milestones.md`. New regression fixtures are run once against the parent commit (J15). Pure rules stay free of SwiftUI, and `StreamingMarkdown` gets no signposts.

---

## Not proposed, and why

- **`LazyVStack` or `List` for the transcript.** D-237: a lazy stack kept a wrong estimate and never laid out later messages. A lazy history over an eager tail stalled in the #376 trials.
- **An `NSTableView` or `UICollectionView` transcript with owned heights.** The right shape if a real window is ever needed (G3 to G7), but it risks selection, VoiceOver, motion (D-397) and folds. Reopen if, after phases 2 and 4, Release opening of 150 rows or deep "Show earlier" is still a felt cost.
- **TextKit in place of `Text`.** Loses features that must first be listed (D12). Reopen if 5.3's step two is not enough.
- **Parsing on another actor per tick.** The parser is close to linear and small per tick; a hop costs ordering and perhaps a frame (E6).
- **A bigger throttle as the first remedy.** It hides cost and makes text lumpy (E3, B8).
- **`.equatable()` on every row.** Bodies here change state on purpose, and closures defeat it. Fix the inputs (2.5).
- **One observable object per row.** Threadplane tried per-row signals read by a shared parent and undid it in 14.5 hours (B3).
- **Removing one of the two follow mechanisms.** Both have recorded reasons (D-087, D-258), and Threadplane's equivalent cut gave no layout gain (F12).
- **Warm `ThreadDetail`s for closed threads.** They need events applied off screen and 1.2 proven. 4.1 gives part of the gain for a fraction of the risk.
- **Fading or animating streamed text.** It adds work to the busiest view (I4).
- **Changing the pacing numbers 12 and 9 here.** That is tuning by eye, for the UX plan. 5.2 keeps today's behaviour.
- **Uploading any measurement.** `README.md` says there is no telemetry; that is the owner's decision.
- **Wall-clock gates in CI.** Load alone once took the tick test to 478 ms [state].

## What I could not establish

- Any Release timing, the floor cost of a tick, real thread sizes, or how many row bodies run per event.
- Whether the setter of `detail` skips equal writes in the shipped build. 2.2 does not depend on it.
- Whether identity fast paths make 2.3's comparison negligible at 2,000 items.
- How often gaps (1.3) or late reads (1.2) happen in use. Both faults are traced in code, not reproduced.
