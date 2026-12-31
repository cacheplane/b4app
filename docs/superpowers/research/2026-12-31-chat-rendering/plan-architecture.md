# Plan draft: architecture, testability and regression safety for the b4app transcript

Drafted 2026-12-31 from `lessons.md`, `b4app-state.md`, the `b4-*.md` and `tp-*.md` reports, and my own reading of the b4app code at `8c32e60e` plus the diff to `origin/main` (`3dd6359d`). Read-only: nothing was built, run, timed or viewed.

**Labels.** **[read]** I read it in source. **[record]** a number from b4app's own records. **[inferred]** reasoning that needs a measurement. **[outside]** knowledge of Swift or Apple frameworks, not checked here. Lesson ids (A1, B2, J4, ...) refer to `lessons.md`; F, P and U ids to `b4app-state.md`.

**Short paths.** `UI/` = `Sources/WorkspaceUI/`, `WM` = `UI/WorkspaceModel.swift`, `TV` = `UI/TranscriptView.swift`, `DT` = `UI/DenseTranscript.swift`, `SS` = `Sources/Coordinator/SessionService.swift`. Lines are for `8c32e60e`; re-anchor on `origin/main`, where D-426 (#531) changed `TV`, `WM` and `ThreadsView.swift`.

---

## 1. The argument in one page

b4app already made the right cut once. D-252 moved streaming text out of `ThreadDetail`, and a test holds it (`aTokenDoesNotRerunTheGrouping`, `Tests/WorkspaceUITests/MarkdownViewTests.swift:203-218`). Everything else that changes during a turn still goes through one value, `WM.detail`, and is worked out again from nothing.

I would move four boundaries, in this order:

| Boundary | Today | Proposed |
| --- | --- | --- |
| Event stream to model | One event at a time; a gap drops events until a snapshot; a read may overwrite newer rows | An event gate that repairs gaps, reads stamped with a sequence, one fold per batch |
| Model to projection | Fresh storage on each reread, so "unchanged" costs a deep compare | Unchanged rows keep their old instance |
| Projection to views | `DenseTranscript.entries` and `WorkCard.of` each sort and group the whole thread per change | One shared index, one cached result per turn |
| Turn to row | Never-equal closures; `holds` read by the content; state changed while drawing | Value rows, one stable actions object |

Under all four goes a base that does not exist yet: **a replayable script of coordinator events, counters that also work in Release, and a table of exact work budgets per event.** It lands first. Each later step lowers a number in that table in the same pull request.

Threadplane's history gives the reasons for this order:

- Its worst freeze (5.1 s at the end of a turn, #1719) shipped after a rewrite deleted the budget that guarded it (#1685; J4).
- Its first per-row isolation widened redraw and was repaired 14.5 hours later (#1480, #1488; B3).
- Windowing before identity and isolation hid faults (G1).

**Honest limit.** No cost below has been measured. The faults in phase 1 need no profile, only a failing test. Phases 3 and 4 have a gate: if the numbers say real threads are short and projection is cheap, stop after the parts marked "worth it anyway".

---

## 2. Phase 0: a base that can say "better" and "not broken"

Nothing here changes behaviour. Parts can land separately.

### 0.1 Work counters that exist in Release

- **Problem.** The only projection counter is `#if DEBUG` and global, keyed by thread (`DT:197-208`). A Release harness cannot read it, and `swift test` cannot run this suite in Release [record, 2026-11-17]. `settledParses` (`UI/Streaming/MessageStreamStore.swift:40`) and `madeChunks` (`TV:837`) are the better pattern. Nothing counts `WorkCard.of`, row bodies, block bodies, `detail` assignments or `scrollTo`.
- **Lesson.** J16 (threadplane passes `ProjectionWork {visits, nodes, arrays, definitions}` into the projection), J1, J11.
- **Change (both platforms).** A final class `TranscriptWork` in a new `UI/Measure/`: plain integers plus the set of ids touched since the last `take()`. Fields: `detailAssigned`, `indexBuilds`, `itemsVisited`, `groupsLaidOut` (ids), `cardBuilds`, `rowBodies` (ids), `blockBodies`, `parses`, `evidenceFormatted`, `follows`. It is an optional, unobserved reference on `WorkspaceModel` and in the environment, nil in the apps. Pure functions take it as `work: TranscriptWork? = nil`; a body does `let _ = work?.row(id)`, as the probes in `PhoneListViewsTests.swift` already do. Replace `projections(of:)` once its two users have moved.
- **Measured by.** A test that nil and non-nil give equal output. A control: an extra read of `streams.revision` in the content must fail the token budget.
- **Risk.** A counter read by a view could itself invalidate, so it must never be `@Observable` (K4). **Effort** S. **Depends on** nothing.

### 0.2 Transcript scripts: recorded, seekable, deterministic

- **Problem.** Tests build `ThreadDetail` by hand and assign it (`Host` in `DenseTranscriptViewTests.swift:659-680`). They skip decoding, event order, rereads and the 200 ms refetch, which is where F3, F4 and the turn-end burst live. `TranscriptCorpusTests` has good hand-written scenarios, but as finished states. `agent-workspace docs-record` has the right shape (`RecordedEvent`: sequence, `elapsedMs`, kind, fields; `Sources/WorkspaceClient/RecordingSession.swift:5-11`), but takes B4 threads only and drops the fields a transcript needs.
- **Lesson.** J9, J10, J15. The profiler `libs/answer-ui/e2e/transcript.ts` replays recorded replies at 12 characters per 60 ms with a `--control` run. #751 was solved by replaying the wire byte for byte. #1078 found that seeking a recording was quadratic.
- **Change.** A test-support directory `Tests/TranscriptReplay/`, compiled into `WorkspaceUITests` as a support target (as `CodexTestSupport` is) and by path into the two harness projects. By my reading, `Scripts/ci_scope.py` already sends such a path to the Apple, apps and layout jobs.
  1. **`TranscriptScript`**: JSON lines, a header (version, source, seed), then `{afterMs, event}` with the real `AdapterEvent`, so nothing is a second wire format.
  2. **`ReplayTransport: WorkspaceTransport`**, grown from `ScriptedTransport` (`AttentionModelTests.swift:13`). It answers `events.snapshot`, `events.replay`, `thread.read` and `draft.read` from the state *at the current position*. Four ways to run: step to event k, a burst, real time at a rate, and seek with a checkpoint every 200 events. Faults can be injected: drop event k, hold a read's answer, disconnect.
  3. **Two sources of scripts.** *Recorded*: a `CoordinatorTests` case runs the fake runtimes (`fake-codex.py`, `fake-claude.py` and their `.jsonl` recordings) through the real `SessionService`, takes `EventLog`'s envelopes, normalises ids and times, and compares them with the committed file, so a script cannot drift from the coordinator. *Generated*: a seeded history of 20, 200, 2,000 and an extreme number of items, mixing prose, code, tables, tool-heavy turns, sub-agents, a plan, a failure and one 100 KB reply (J8).
- **First scripts.** Codex prose; Claude with 40 tools and a plan; Codex with 64 KB of command output over 30 s; nested sub-agents; an approval mid-reply; a B4 reply growing by reread; a turn end closely followed by its refetch; a dropped event.
- **Measured by.** Each finished script draws what `TranscriptCorpusTests` or a fresh read draws. A regression script is run once against the parent commit and must fail there, and the gate record says so (J15).
- **Risk.** Large fixtures: keep recordings small, generate the big ones. A script is fixture evidence, never a claim that a runtime works. **Effort** M. **Depends on** nothing.

### 0.3 The budget table

- **Problem.** The good rules in section 4 of `b4app-state.md` are mostly held by one text-token test. Nothing holds the tool path, turn end, scroll or thread open, and that test uses no `card`, so it does not test the Mac's shipped tree.
- **Lesson.** J1, J3 (assert the exact set), J4 (write it against public behaviour), J17 (the real row with every optional input), B5 and C6 (tool deltas, not only text).
- **Change.** One suite, `TranscriptBudgetTests`: play a script through a real `WorkspaceModel` and the hosted real view, in the `.card` and the `.line` form, at two sizes. **Commit today's true numbers first**, even the bad ones; each later pull request lowers its row.

| Moment | Expected today, from reading | Target | Step |
| --- | --- | --- | --- |
| Text delta (Codex, Claude) | 0 projections, 0 cards | keep; row bodies are exactly the live row | 0.3 |
| Tool started or completed, Mac | whole thread twice | groups laid out are exactly the running turn, 1 card | 3.1, 3.2 |
| Live output flush, Mac | whole thread twice, up to 4 a second per command | 0 assignments of `detail`, 0 of everything | 2.3 |
| Turn end, with its refetch | several projections | only that turn laid out; 0 parses of settled replies | 2.2, 3.2 |
| Reread that changed nothing | deep compare of everything | 0 groups, 0 notifications | 1.2 |
| First scroll tick back | 1 projection | 0 | 3.3 |
| One step opened | whole thread | that turn only | 3.2 |
| Usage or connection event | whole-thread card build | 0 groups laid out | 3.1, 3.2 |
| Burst of 20 events | 20 assignments | 1 per batch | 2.2 |
| Thread A to B to A | all drawn replies parsed again | 0 parses if A did not change | 4.1 |

- **Rule to record in the decision.** A change that deletes or loosens a row must name what replaces it. This is the guard threadplane lacked in #1685.
- **Risk.** SwiftUI may evaluate a body twice for its own reasons, so sets of ids are exact while body counts may need "at least 1, at most 2". Motion tests need `SystemMotion.on()` in their own process; these counts do not depend on motion if tests drive a `ManualTicker`. **Effort** M. **Depends on** 0.1, 0.2.

### 0.4 Time, by hand, in Release

- **Problem.** The design's budget, "no frame over 16 ms from our code", was never measured [record]. The tick test times a debug build, without the card, and leaves out the run-loop turn (`StreamingTickTimingTests.swift:61-73`).
- **Lesson.** J5, J6, J7, J10, J12.
- **Change.** Signposts around `apply`, `entries`, `WorkCard.of`, the reveal and thread open, in `WorkspaceUI` only (`StreamingMarkdown` stays Foundation-only). A Release replay host on the Mac beside `Tests/macOSSmoke/Harness`, and a streaming scenario beside `TabFrameProbe`, both playing 0.2's scripts. Report milliseconds beyond the frame per second, the longest main-thread interval, the phase (streaming and following, streaming and held, scrolling, opening, turn end) and a 10 s idle window. Alternate old and new builds for at least six pairs, and record load, display rate and Reduce Motion. It never gates CI.
- **Three questions it must answer before phase 3 starts:**
  1. Cost of `entries` and `WorkCard.of` at n and 16n, by items and by text length (P2).
  2. The floor cost of a one-character tick, in 1 and in 150 rows (P8).
  3. How many projections SwiftUI really runs for a burst of events (section 4.2 depends on it).
- **Risk.** A shared, busy Mac makes timings useless, and a month of tooling is easy to spend (J11). Stop at one table. **Effort** M. **Depends on** 0.2.

### 0.5 The size of real threads (needs the owner's word)

A read-only aggregate over the local database: items, turns, longest reply, longest output, steps per turn, as counts and percentiles, with no text, title, path or id. It decides whether 3.2b and 4.2 are worth building. **Effort** S.

---

## 3. Phase 1: make sequence and place trustworthy

Four suspected faults, each traced in code and **none reproduced**. Each starts as a failing test. They come before any speed work because batching, caching and paging all rest on a correct sequence. No profile is needed.

### 1.1 An event gate that repairs a gap instead of dropping events (F3)

- **Problem [read].** After a gap the cursor stands still (`EventCursor.swift:30`) and each later event is dropped with one more desync (`WorkspaceClient.swift:227-236`). Each desync runs `reconcileAfter` (`WM:2593-2595`). `refreshSnapshot` takes sequence S, awaits servers, settings and environments, and only then resets the cursor to S (`WM:1208-1264`). Any event in between is dropped, and the next one is a new gap. A gap can begin at connect: `serve` reads the sequence, awaits the hello's write, then subscribes (`SocketServer.swift:151-158`). The repair already exists and no client uses it: `events.replay` over a 1,000-event buffer (`EventLog.swift:51-56`, `Router.swift:200-208`).
- **Lesson.** A5 (classify every update and decide beforehand what a violation does), A10, C3.
- **Change (both; the phone's transport stays as it is).**
  - `EventGate`, a pure value in `WorkspaceClient`, replaces direct use of the cursor. States: `live`, and `repairing(buffer)`. On a gap it keeps arriving events and asks for `events.replay(after: cursor)`. The answer fills the hole, duplicates fall away, the buffer drains in order. On `snapshot_required`, or past a bound on the buffer, it reports **one** desync and goes on buffering.
  - `resetCursor(S)` then releases buffered events after S instead of losing them. It already refuses to go backwards within an epoch (`WorkspaceClient.swift:93-96`); keep that.
  - `EventLog.subscribe()` returns its sequence and stream together, in one actor turn, and `serve` uses that for the hello.
  - `observe` folds several waiting desyncs into one reconcile.
- **Measured by.** `ReplayTransport` drops event 2 and keeps sending while the reads are held: exactly one replay, no snapshot, all events delivered once and in order. With the replay refused: exactly one snapshot request. Then a `desync` count in Diagnostics, since nobody knows how often this happens.
- **Risk.** Delivering an event twice, or holding one forever; hence the bound, and a property test over random drops, duplicates and epoch changes. **Effort** M. **Depends on** 0.2 (faults). Records a D-entry.

### 1.2 Reads carry their sequence, and unchanged rows keep their instance (F4, and the base for phase 3)

- **Problem [read].** `ThreadRead.Result` has no sequence (`Sources/WorkspaceProtocol/Commands.swift:537-553`). `refetch` and `loadDetail` assign `turns` and `items` outright (`WM:2220-2230`, `1673-1679`), so a read issued before `tool.completed` and answered after it puts the running row back. Requests alone have a revision guard. Also, each reread brings fresh strings and dictionaries, so finding out that nothing changed is a deep compare on the main actor.
- **Lesson.** A1 (a reread is a declared snapshot), A6 (unchanged output is the same value), A7, B2, C3.
- **Change (both).**
  - The coordinator reads `eventLog.sequence` **before** its selects, as `events.snapshot` does (`Router.swift:323-329`). Rows are written before their events are published, so the read then holds everything up to that sequence. The phone's transport uses its own sequence under the lock it already takes. `apply` receives the envelope, not only the event.
  - One pure function, `ThreadDetail.adopting(read, journal)`. The journal is the sequence of the last event applied to each item and turn of the open thread. A row touched after the read's sequence keeps the live version, including one the read lacks. A row equal to the held one keeps the **held instance**. Otherwise the read wins.
  - Every path that replaces rows goes through it: `loadDetail`, `refetch`, the third assignment (`WM:1791`), and on `origin/main` `transcriptItems(of:)` and `patchItems`.
- **Why the instance matters.** Comparing two values that share storage is close to free in the standard library [outside; confirm in 0.4]. That lets phase 3 *check* "unchanged" by value and need no certificate that could lie.
- **Measured by.** Hold a read, apply `tool.completed`, release: the tool stays completed. A reread that changed nothing causes 0 notifications. Property test: any interleaving of events and reads ends equal to a fresh read.
- **Risk.** Rows that a read rightly removed could linger, so test a history reload and a deletion. D-426's pages have their own newer-wins rule (`unfinishedItems`), which must become part of this rule and not stand beside it. **Effort** M. **Depends on** 1.1.

### 1.3 The window is anchored to a row while the reader holds it (F1, F2)

- **Problem [read].** `window` always takes the last `shown` entries (`DT:327-339`). `hold()` freezes scrolling, not the window (`TV:58-60`). Rows arriving below remove rows above, and the text being read moves. `toggle` never grows `shown` (`TV:51-54`), so with the phone's 12 rows (`DT:317`), opening a 12-step turn can remove the pressed line itself. Cutting inside an opened turn also changes a `Run`'s id, which is its first entry's (`TV:466-469`).
- **Lesson.** G5, F3, A2, H5.
- **Change (both).** A pure `TranscriptWindow` beside `DenseTranscript.window` with two states:
  - `tail(rows)`, today's rule, while following;
  - `from(entry, group)`, from the moment `holds` becomes true until release: the start is fixed at the first drawn row and rows are only added below. If that entry is gone (a turn folded), use the first entry of its group, then the next group. "Show earlier" and D-426's `showOlderPage` move the anchor up a page.

  Compute `runs` before the cut and keep the uncut run's id. Remember the anchor where `holds` is written (`toggle`, `hold`, `showEarlier`, `reveal`), not while drawing.
- **Measured by.** Pure: a 12-row window of an opened 12-step turn contains `steps-<turn>`. Hosted: hold, let several messages arrive, end the turn, and compare **one row's frame in window coordinates**, at 12 and at 150 rows. Today's test compares the scroll origin over about 38 rows and cannot see the fault.
- **Risk.** A reader who holds for an hour lets rows build up; the counters will show it, and return to the end trims them. Trimming at release must not move the view: do it in the same update as the jump to the end. **Effort** M. **Depends on** 0.2. Amends D-237, D-255 and D-334.

---

## 4. Phase 2: one edge between events and the model

### 2.1 A pure reducer for the open thread (no behaviour change)

- **Problem [read].** `applyToDetail` (`WM:2801-2860`) mixes the new value of `detail`, streams, announcements, errors and pruning in a 2,998-line class. Batching cannot be added safely, and the phase 0 tests can only reach it through the whole model.
- **Lesson.** A4, E5. Threadplane could move its reducer to two frameworks because it was pure.
- **Change.** `ThreadDetailReducer.apply(event, to: &detail) -> [Effect]`, where an effect is `stream(id, delta)`, `complete(id, text)`, `turnEnded`, `announce`, `fail`. The model carries out the effects in order. `ReplayTransport`'s own state uses the same reducer, so the test server and the app cannot disagree; only the scripts recorded from the real coordinator check the reducer itself.
- **Measured by.** The existing model tests unchanged, and every script gives the same final `detail` as before. **Risk** order of effects: `turnFinished()` before or after `detail` changes decides whether a reply flickers, so move code, do not improve it. **Effort** M. **Depends on** 0.2.

### 2.2 Batches at the edge, clocked by the main actor itself

- **Problem.** `observe` applies one event per loop (`WM:2596-2599`); each assignment pays the setter's compare and `didSet`. The phone is worse at one point: `MirrorTransport.publish` turns a synced batch into one event per touched thread and item (`MirrorTransport.swift:327-427`). **Whether this causes extra projections is not known**: SwiftUI may fold assignments made before its next update.
- **Lesson.** E1 (first at once, last always, end never waits), E2, E3 (do not throttle as the first remedy), C2.
- **Change (both).** `WorkspaceClient` offers `eventBatches()`: whatever has arrived since the consumer last asked, never empty, in order. There is **no timer**. An idle app gets batches of one with no added wait; an app busy with layout gets larger batches. The model folds a batch through the reducer into one local value, carries out the effects in order, and assigns `detail` once. The phone uses the same consumer: its synced batch simply arrives together. Leave the recorder and the CLI on `events()`.
- **Gate.** Build only if 0.4's third question shows several assignments or projections per frame in a burst or at a turn's end. Otherwise do 2.1 and 2.3 and stop.
- **Measured by.** The burst row of the budget. Property test: any split of a script into batches gives the same final state, the same effects and the same announcements. One batch of 1,000 text deltas stays O(total text).
- **Risk.** Code between two events that reads `self.detail` (`resolvePendingSends`, `markReadIfNeeded`, `scheduleRefetch`, `settle(from:)`). `settle` compares old and new, so a turn that begins and ends inside one batch would skip the card's half second; give it a test and decide. Threadplane collapsed a reply into one visible flush (B8), so also assert the number of visible steps. **Effort** M. **Depends on** 1.1, 2.1.

### 2.3 Live command output leaves `detail` (P3)

- **Problem [read].** Every 250 ms per running Codex command, up to 64,000 characters go out twice in one event, with a database write that enters the synced change log (`SS:138-144, 2169-2184, 2338-2361`). The model decodes it on the main actor and replaces `detail`, and the Mac then projects twice, though the card draws none of that output while the command runs (`WorkCard.swift:555-557`).
- **Lesson.** C6, B5, A1, C4 ("audit by kind of growing thing"): D-252's cut made for the second growing thing.
- **Change.**
  - *Wire:* publish the existing kind `tool.output_delta` with `{itemId, from, text}`, where `from` is the byte offset in the whole output, still gathered for 250 ms but **sending the first chunk at once** (E1). No `displayItem`.
  - *Store:* the row is written far less often (say every 5 s), and always at completion, turn end, reconcile and stop.
  - *Client:* `LiveOutputStore` beside `MessageStreamStore`, keyed by native id, keeping the last 64,000 characters in chunks; only an opened step row on the phone and iPad reads it. An offset that does not fit marks the output as incomplete until the next stored row; it is never guessed.
  - *Relay:* add the kind to `HubLink`'s forwarded list, with a catch-up on watch as for replies. The smaller frames also stop hitting the 262,144-byte limit (`HubLink.swift:357`).
- **Measured by.** The output row of the budget (0 on the Mac), socket and change-log bytes for the 64 KB script, and the final output byte for byte equal.
- **Risk.** A crash loses up to 5 s of a running command's output; the owner should agree. `followPlan`, background tasks and the CLI read `aggregatedOutput`, so check each. The phone must not show an older stored output over a newer live one. **Effort** L. **Depends on** 1.2, 2.1. Amends D-393's record. The question "should the Mac show live output?" (U1) stays the owner's; this makes a yes cheap.

### 2.4 B4 replies become declared snapshots (P1)

- **Problem [read].** An Agent Protocol reply is reread whole and parsed whole on every step (`ProtocolRecovery.swift:348-359`, `WM:2637-2643`, `MessageStreamStore.document(for:)`). It has no stream, no pacing, and says "Partial reply." while it grows (`TV:743-752`).
- **Lesson.** A1, exactly: *a reread is a declared snapshot; append only a verified prefix, otherwise start again.* A4, D10.
- **Change (both).** In `adopting` (1.2), a message with `partial` in a running turn yields the effect `snapshot(id, text)`. `MessageStreamStore.declare` appends the suffix when the held text is a true prefix; otherwise it begins a new stream and counts it. A thread opened mid-reply shows what exists at once and paces only what follows. When `partial` goes, `complete`. No "Partial reply." while the stream is open. These items use their own id as native id, by the storage query I read (`Sources/WorkspaceStorage/ProtocolRecovery.swift:130`); confirm that on a recorded script.
- **Measured by.** A reply growing in k steps: parsed characters equal its length, not k times it (threadplane's #1078 test counts exactly this). A rewritten reply and a shortened one both show the new text.
- **Risk.** D-252 says deltas are "never derived by comparing texts". This is the narrow exception and needs its own D-entry: only for a runtime that declares snapshots, never for Codex or Claude. It does not fix the whole-thread read. **Effort** M. **Depends on** 1.2, 2.1.

---

## 5. Phase 3: a shared index and one result per turn

**Gate:** 0.4's first question. The counts will improve whatever the times say, and J5 warns that a count is not a speed-up. If `entries` plus `WorkCard.of` takes well under a millisecond at the owner's real sizes, do 3.1 and 3.3 and stop.

### 3.1 `TranscriptIndex`: order, tree and groups worked out once

- **Problem [read].** `entries` filters, sorts, builds a `Tree` and groups (`DT:224-257`). `WorkCard.of` filters, sorts, builds a second `Tree` and calls `groupKeys` again to draw one turn (`WorkCard.swift:218-243`). `DenseTranscript.reveal`, `WorkCard.holders`, `ancestors` and `SidebarErrorBanner.swift:15` repeat parts of it.
- **Lesson.** C1, C5, L5 (two hand-kept copies drift).
- **Change (both).** A pure value `TranscriptIndex` (ordered items, tree, top level, group keys, items by group, place by id), made from `detail.items` and passed to all of them. The present functions stay as conveniences that build an index first, so the tests still compile. The view that owns a thread (`ThreadDetailView`; on the phone each `ThreadPage`) holds one unobserved memo and hands the same index to transcript and card. A changed item with the same id, sequence, turn and parent reuses the structure and swaps the item; anything else rebuilds. Skip the sort when the order already holds.

  Two certain wastes go at the same time (H4): `isOwnMessage` trims a copy of the text to test emptiness (`DT:487-491`), and `stepRow` pretty-prints JSON to learn whether a row opens (`DT:847-856`, `ToolEvidence.swift:66-73`). `ToolEvidence.opens(_:)` answers from the presence of keys, with a table test that it always equals `shows(detail(of:))`.
- **Measured by.** `indexBuilds` is 1 per item event on the Mac, not 2, and 0 for a usage or connection event. `evidenceFormatted` is 0 until a row opens. **Worth it anyway**, whatever the timing.
- **Risk.** Low, since the output is unchanged. The one subtle point is the reuse test, held by the differential test below. **Effort** M. **Depends on** 0.3, 1.2.

### 3.2 `TranscriptProjector`: immutable rows kept per turn

- **Problem [read].** `entries` lays out every group, including those the window then drops (`DT:263-278`, `TV:415-421`). A tool event in turn 40 redoes turns 1 to 39, and all rows are fresh values.
- **Lesson.** B2, A7, D3 ("finished means frozen"), J2. In-house precedent: D-292's frozen code chunks.
- **Change (both).** A final, unobserved `TranscriptProjector` that keeps, per group, its input and its `[Entry]`. The input is plain and `Equatable`:
  - the group's items and their descendants, and its `Turn`;
  - `form`, and whether the group is in the card, held or unfolded;
  - the open ids, but the empty set while the group itself is closed;
  - the background tasks its items name;
  - the plan left by earlier groups (`earlier`, `DT:261-275`), which is easy to forget.

  An equal input returns the stored rows. After 1.2 that compare is mostly pointer checks. The rules stay in `layout` and `cardLayout`; the projector only decides whether to call them, so there is **one** rule and no second renderer (D10). The window (1.3) is cut from the joined result, and "Show earlier, N more" keeps its count.
- **3.2b, only if 0.5 finds threads of several thousand items:** a revision per item kept by the reducer, so that the per-group compare is skipped too. This is threadplane's certificate (#1732). It can be wrong in a way a value compare cannot, so it does not come first.
- **Measured by.** `groupsLaidOut` is exactly `[running turn]` for a tool event. **Differential test:** over all scripts, all corpus scenarios and seeded random sequences of events, toggles, card turns and rereads, the projector's result equals a fresh `entries`. Paired with "an edit in the middle still shows" and a control in which one input is left out of the key and the test must fail (J2; threadplane's #1817 compared 2,016 combinations and 1,000 streams).
- **Risk.** Stale rows, the usual price of a cache. In local builds, also compare with a fresh projection now and then and `assertionFailure` on a difference, until the gate record is written. **Effort** M. **Depends on** 3.1, 0.3.

### 3.3 Rows that can be found equal, and no redraw because the reader touched the scroll wheel (P6)

- **Problem [read].** `TranscriptContent.body` calls `folds.unfolded(card:)`, which reads the observed `holds` (`TV:72-79, 401`), so the start of a scroll reprojects on the Mac. `TranscriptView.body` reads `holds` too, and gives the content a fresh `lineOpened` closure that captures the scroll proxy (`TV:213, 236, 260`), so the iPhone probably does the same **[inferred]**. Each line and step gets a fresh toggle closure (`TV:503-536`). `unfolded(card:)`, `ClosingRows.kept` and `AnswerHoldBox.note` change state while drawing, so *how often a body runs is part of behaviour*.
- **Lesson.** B3, B4, B6, F10, E5. D-377 is b4app's own proof of the danger.
- **Change (both).** In this order, each its own commit:
  1. `unfolded(card:)` reads an unobserved mirror of `holds`. `release()` bumps an observed `folding` value **only when a kept turn will really fold**. Starting a hold then touches nothing in the content.
  2. The scroll anchor and "Jump to latest" move into a small modifier that alone reads `holds`.
  3. One `TranscriptActions` object per transcript (toggle, open a line, show earlier) replaces the per-row closures; it is compared by reference. The proxy lives there.
  4. `RunView: View, Equatable` compares its entries, its slice of the open ids, the names it shows and the identity of `streams` and actions. It reads the live stream itself, as `TranscriptRow` does today.
- **Measured by.** The scroll row of the budget (0). A tool event evaluates only the running turn's rows. The scroll, fold and card motion suites unchanged.
- **Risk: the highest in this plan.** `.equatable()` over a view that relied on an extra evaluation leaves something undrawn: a closing row that never leaves, or a clock that stops. So 1 to 3 land and settle before 4, and 4 is tested with every optional input filled in (J17). Do not add `.equatable()` to `ThreadCardView`: its hold must be noted in the pass that draws the buttons (D-397). **Effort** M. **Depends on** 3.2.

---

## 6. Phase 4: the open path and what follows

Smaller items that the earlier boundaries make safe. Other drafts will cover open blocks (long tables and paragraphs) and scrolling in more depth.

### 4.1 Keep settled documents across a thread switch (P4, part)

`keepStreams` calls `streams.reset()`, which drops every parsed document (`WM:2882-2884`, `MessageStreamStore.swift:113-118`). Move the settled cache out of the store of live streams into a `SettledDocuments` cache keyed by item id and text, bounded by text size, for the last few threads, and shared with the phone's pages, so that the parse at the first token after an open goes too (`TV:189-192`). Forget it at sign-out and at thread deletion. **Lesson** D10, G11, A8. **Measured by** the A, B, A row, and footprint after A, B, A. **Risk** memory, and text of a signed-out account staying in it: `forgetWorkspace` must clear it, with a test. **Effort** S. **Depends on** 0.3.

### 4.2 Decode and first parse away from the main actor (measure first)

`JSONValue.decode` encodes to JSON and decodes again (`JSONValue.swift:104-107`), on the main actor for every item event (`WM:2815`). First move `displayItem` and `turn` decoding into the client's batch (2.2), giving typed events with an `unknown` case that keeps the raw value (D8). Then, only if 0.4 shows the parse in a slow open, parse the drawn replies of a read beside the read. **Lesson** E6: threadplane rejected a worker until numbers asked for it, and per-tick parsing should stay where it is. **Risk** ordering: a document that arrives late must not replace a stream. **Effort** M. **Depends on** 2.2, 4.1, 0.4.

### 4.3 The Mac opens at its tail (measure first)

The Mac lays out up to 150 rows in one pass; the only figures are debug ones from before Markdown blocks (100 rows 160 ms, 300 rows 510 ms, D-237 [record]). The phone's pager already grows 2, 6, 10, 12 rows by display refresh (D-334). With 1.3's anchor the Mac can do the same above a pinned end. **Lesson** G8, and G1: not a lazy container. **Risk** rows growing above a reader who scrolls at once, which is what 1.3 is for. **Effort** M. **Depends on** 1.3, 0.4.

---

## 7. How to stage it so that it stays fixed

| Threadplane regression | Rule here |
| --- | --- |
| #1685 deleted three work specs with the code they guarded; a quadratic merge reached users (5.1 s) | Budgets are written against events and drawn rows, never private types. A pull request that removes a row names its replacement |
| #1480 gave rows their own signals and widened redraw; repaired by #1488 in 14.5 hours | Assert *which ids* were evaluated, in the real tree with the card, at two sizes |
| #1431 fixed one of two copies | One index for transcript, card, reveal and holders (3.1) |
| #1728 removed 10,000 checks and the long-task *count* rose | Counts in CI, one Release table by hand per phase, and report what got worse |
| #743 inferred completion from 600 ms of silence | Completion stays an event; 2.4 uses `partial`, never quiet |
| #191 merged by text prefix and lost characters for two months | Prefix compare only for a declared snapshot; count every restart |
| #107 and #297 kept a second renderer beside the first | A cache in front of one rule. No feature flag that keeps two transcripts alive |
| #1567: a stacked merge undid 49 files | After each stacked merge, check on `main` that the budget rows still stand |

Working rules:

1. **One seam per pull request**, in three steps: extract with no change; switch over with the differential test; delete the old path in the same series.
2. **Semantics before speed.** Phase 1 merges before phase 3 begins.
3. **Both forms, every time.** `.card` and `.line`, 12 and 150 rows, and one script through `MirrorTransport`, since the phone's edge emits different events from the same work.
4. **A soak.** Run each phase in the local flavour for a few days of real use before a beta. Watch the counts of desync, stream restart and projector mismatch.
5. **Records.** One D-entry each for 0.3's rule, 1.1, 1.2, 1.3, 2.3, 2.4 and 3.2; one gate record per phase with the before and after rows and what was not checked. AGENTS.md gains the names `EventGate`, `TranscriptIndex`, `TranscriptProjector`, `LiveOutputStore` and the budget suite.

**Suggested pull requests**

| Series | Items | Ships by itself? |
| --- | --- | --- |
| 0 | 0.1 + 0.2; 0.3; 0.4; 0.5 if allowed | yes, no behaviour change |
| 1 | 1.3; 1.1; 1.2 | yes, each fixes a suspected fault |
| 2 | 2.1; 2.3; 2.4; 2.2 if the gate says so | yes |
| 3 | 3.1; 3.2; 3.3 in four commits | yes |
| 4 | 4.1; then 4.2 and 4.3 by measurement | yes |

1.3 needs only 0.2's generated scripts, so it can go early: it is probably the fault the owner meets most, on the iPhone.

---

## 8. Not proposed, and why

| Idea | Why not |
| --- | --- |
| `LazyVStack`, `List`, `NSTableView` or `UICollectionView` for the transcript | D-237 and D-334 record failures with estimated heights. Threadplane windowed last (G1) and needed fixes the same day and the next. The bounded eager window gives exact heights. Reopen if 0.4 shows layout, not projection, dominating at 150 rows after phase 3 |
| One observable object per settled row | B3's trap: any read in a shared body widens redraw. Values plus one stable reference do the job |
| Splitting `detail` into many observed properties | After 3.2 an extra evaluation is cheap, while split state can be drawn half updated (A4: phase and content move together). Reconsider only if counts still show waste |
| A timer or throttle on events | E3. It hides cost, delays the first change, and threadplane removed it for messages. 2.2 batches with no timer |
| Revision certificates from the start | They can be wrong without a sound; a value compare on shared storage cannot. See 3.2b |
| Projection on a background actor | It adds an ordering problem and perhaps a frame of delay (E6). Remove the repeated work first |
| Moving the parser off the main actor per tick | It is incremental and near linear by its CI timing tests |
| Coordinator changes for "SQL per token" (P11) and the phone's lock (P12) | They affect latency more than frames and belong to a pipeline plan. The scripts and signposts here will show whether they matter |
| Paged `thread.read` on the Mac | Worth it only if 0.5 finds very long threads. 1.2 is the condition for doing it safely |
| Wall-clock limits in CI | A tick once took 478 ms from host load alone [record]. Gate on counts |
| Recording the owner's threads as fixtures | Private content. Shapes only, and only with the owner's word |
| Uploading any measurement | `README.md:3` says there is no telemetry; that is the owner's decision |
| Tuning the reveal, a display-link ticker, animated text | Real questions (P7, U5, U6), but not about boundaries. They need 0.4's floor-cost answer first |

---

## 9. Questions for the owner

1. May a read-only count of thread sizes run over the local database (0.5)?
2. Live command output: is losing up to about 5 s of a *running* command's output in a coordinator crash acceptable (2.3)? Should the Mac show live output at all (U1)?
3. When a reader scrolled back and the turn ends, is "nothing above or below my place moves until I return to the end" the wanted rule, even if the transcript stays longer meanwhile (1.3)?

## 10. What I could not establish

- Any cost: projection, card build, tick floor, thread open. All rankings are hypotheses.
- Whether SwiftUI folds several `detail` assignments into one projection (decides 2.2).
- Whether F1 to F4 happen in practice, and how often a gap occurs.
- That comparing values with shared storage is as cheap as 3.2 assumes for `DisplayItem.payload`. One micro-benchmark in 0.4 settles it; if it is not, 3.2b moves up.
- How the new budget suite behaves on GitHub's Macs. Body counts there may need a small tolerance.
