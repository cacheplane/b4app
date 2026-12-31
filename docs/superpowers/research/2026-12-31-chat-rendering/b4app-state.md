# b4app today: how a thread's transcript gets from an event to pixels

Consolidated from five verified reports (`b4-transcript-view`, `b4-streaming-pipeline`, `b4-model-dataflow`, `b4-mac-card-motion`, `b4-measurement`, all in this directory). I re-read the source where they disagreed or where a finding ranks high. Read-only: nothing was built, run or timed.

**Commit read: `8c32e60e`.** All line numbers are for it. `origin/main` is now `3dd6359d`; section 0.2 says what changed there.

**Labels.** **[code]** read in source. **[record]** a number or statement from the repo's decisions or gate records. **[inferred]** reasoning about SwiftUI or cost that nobody has measured. **(re-read)** I checked it myself for this document.

**Short paths.** `UI/` = `Sources/WorkspaceUI/`. `WM` = `UI/WorkspaceModel.swift`. `TV` = `UI/TranscriptView.swift`. `DT` = `UI/DenseTranscript.swift`. `TC/` = `UI/ThreadCard/`. `SS` = `Sources/Coordinator/SessionService.swift`. `MT` = `Sources/WorkspaceMirror/MirrorTransport.swift`.

---

## 0. The picture in one page

### 0.1 Main statements

1. **Streaming prose from Codex and Claude is in good shape.** A token never touches `ThreadDetail`. A paced reveal does one incremental parse and redraws one row per tick (D-252).
2. **B4 (Agent Protocol) replies get none of that.** They emit no `message.delta`. Each change is a whole-thread re-read, at least 200 ms apart, with the whole reply re-parsed on the main actor.
3. **Everything that is not a token is coarse.** Any change to the one observed `detail` value re-projects the whole thread on the main actor, and does it a second time on the Mac while the card holds something. The 150-row window is cut after that work, so it bounds layout only.
4. **There are probable correctness faults, not only slow paths.** The row window slides under a reader who scrolled back. "Show" on an iPhone can remove the line that was pressed. After an event gap, reconciling can fail to converge while tokens stream. A late whole-thread read can put older rows over newer ones. All four follow from the code; none has been reproduced.
5. **Nothing in the shipped apps measures rendering.** The design's budget, no frame over 16 ms from our code in a release build, was never measured [record]. Every ranking in section 3 is therefore a hypothesis.

### 0.2 What `origin/main` changes

Commits after `8c32e60e`: #526, #531, #534, #535. Only #531 (D-426, `6a52b291`) and #534 (the tab menu, UIKit) touch the UI. From the diff (re-read):

- `ThreadDetail` gains `history` (`local`, `loading`, `onMac`).
- `TranscriptView` and `TranscriptContent` gain `older: OlderHistory?`, which holds a closure, so one more input that SwiftUI cannot find equal while pages remain **[inferred]**.
- `OlderHistoryRow` loads an older page by itself 250 ms after it comes into view. This is the first automatic loading at the top. `showOlderPage` grows `shown` by 150 each time, and the rows stay laid out.
- `WorkspaceModel+History.swift` merges the held pages into `detail.items`, so each page or newest-page read is another `detail` change and projection.
- `DT` is unchanged, so the projection findings and both window faults still apply.
- No hub sets a limit yet (D-426), so nobody meets this path today.

**A plan should start from `origin/main`,** and re-anchor line numbers in `TV`, `WM` and `ThreadsView.swift`.

### 0.3 Where the reports disagreed, and what is right

| Point | Resolution |
| --- | --- |
| Projections per event on the Mac | Two while the card holds a turn, send, request or problem; one for a thread at rest. `WorkCard.of` returns nil before its sort (`TC/WorkCard.swift:215-216`, re-read) |
| Open fence's tail | At most 9 lines (1 to 8 ended, plus the open one), not "fewer than 16" as the comment says (`TV` `while (chunks.count + 1) * chunkLines < ended`, re-read) |
| iPhone re-parse of drawn replies at the first token | Once per thread open, not once per turn. The settled cache of the live store survives `turnFinished()`; only `reset()` clears it (`MessageStreamStore.swift:103-118`, re-read) |
| "Tab landing still misses a frame" | Out of date. The final 72-switch series had no interval over 16.7 ms in 2,303 handoff intervals [record, 2026-12-19] |
| Does `@Observable` skip equal writes? | The macro plug-in in the local Xcode 26.6 contains `shouldNotifyObservers`, and CI selects Xcode 26.6 as well (`ci.yml:188-192`), so the same toolchain is likely in both (re-read). Not confirmed in a compiled app. A skipped write still pays a deep `==` |
| `InlineText` lacks `.equatable()` at its call sites | Low risk. Its only field is a `String`, so the ordinary field comparison should skip it. Write a body-count test; do not plan on it as a defect |
| Live command output | Codex only. Claude's output arrives whole at completion |
| D-419's 42.2% and 24.0% | They describe the **thread list** (marks at work, one waiting card), not the transcript |

---

## 1. The pipeline, hop by hop

There are three routes to the same views. A is Codex or Claude on the Mac. B is the same thread on the iPhone. C is a B4 thread, on either.

### 1.1 Route A: a Codex or Claude token on the Mac

| # | Hop | Work per token | Where |
| --- | --- | --- | --- |
| 1 | Adapter emits `message.delta` (an increment, not coalesced) | one event | `Sources/ClaudeAdapter/ClaudeEvents.swift:600`, `Sources/CodexAdapter/CodexEvents.swift:123` |
| 2 | `SessionService.environment`: redact, read the connection, thread and turn | 3 to 4 synchronous PostgreSQL statements on the session actor. `threadForEvent` alone: 0.53 ms on a 20,000-item thread [record] | `SS:2017-2060` |
| 3 | Append to the in-memory `streamed` text | O(delta) | `SS:2164-2168` |
| 4 | Publish under the thread's visibility lease: BEGIN, shared advisory lock, `SELECT … FOR SHARE`, COMMIT | 4 synchronous statements **on the `EventLog` actor**, so every publisher waits | `SS:2702-2710`, `Sources/WorkspaceStorage/ThreadDeletes.swift:16-39` (re-read) |
| 5 | Socket: one JSON line per event per client. No per-thread subscription, so the app also gets deltas of threads that are not open | one encode | `Sources/Coordinator/SocketServer.swift:146-189` |
| 6 | `WorkspaceClient.handle(line:)`: a peek decode, then the full decode, on the client actor; the cursor check; yield to an unbounded stream | two parses | `Sources/WorkspaceProtocol/Envelopes.swift:110-123`, `Sources/WorkspaceClient/WorkspaceClient.swift:213-237` |
| 7 | `observe` → `apply` → `applyToDetail` on the main actor, one event at a time. `.messageDelta` appends to the stream and returns without assigning `detail` | O(delta) | `WM:2589-2600`, `2801-2813` (re-read) |
| 8 | `MessageStream.append`: `received += delta`, count the backlog's characters, start the ticker | O(backlog) | `UI/Streaming/MessageStream.swift:61-68, 94` |

**Per tick** (about 60 a second while there is a backlog):

| # | Hop | Work per tick | Where |
| --- | --- | --- | --- |
| 9 | `DisplayTicker`: sleep 1/60 s, **then** work. Not a display link; one per open stream | period = 16.7 ms + work + slack | `UI/Streaming/RevealTicker.swift:27-43` |
| 10 | Reveal `max(minimumStep, ceil(backlog/12))` characters, `parser.push`, set `shown` and `document`, bump `revision` | incremental parse, plus small copies in proportion to the open top-level block | `MessageStream.swift:102-129` |
| 11 | The one `TranscriptRow` that reads the stream; `MarkdownText`; frozen blocks stop at `.equatable()` | O(blocks) compares | `TV:786-795`, `UI/Markdown/MarkdownText.swift:34-45` |
| 12 | The open block is drawn whole. Paragraph: a full `AttributedString(markdown:)`, link filter, text layout. Table: every row of the `Grid`. List: its stack and markers. Fence: only the tail | **O(open block)**, except fences | `MarkdownText.swift:140-153`, `MarkdownTableView.swift:10-32`, `TV:841-877` |
| 13 | `StreamFollower` sees `revision` and calls `scrollTo("bottom")`; the `.sizeChanges` bottom anchor acts as well | two mechanisms for one end | `TV:348-357, 340-343, 236` |
| 14 | Layout of the block, the reply, the run, the eager `VStack` and the scroll view; two geometry observers | up to about 150 children placed; sibling sizes probably cached **[inferred]** | `TV:237-256, 395-409` |

The only recorded tick cost: median 7.4 to 7.8 ms, p95 12.0 to 13.4, worst 17.5 to 19.1. It is a debug build, offscreen, with no card or composer, a 1,366-character reply, and the run-loop turn is left out of the clock. Treat it as a **lower bound for a tree the Mac no longer ships**.

**Completion.** `message.completed` drains the rest in at most 9 ticks (150 ms nominal). `turnFinished()` sets every stream to `.immediate` first, so if the turn's end follows closely, the tail appears at once (`MessageStreamStore.swift:103-110`).

### 1.2 Route A: an event that is not a token

`message.started/completed`, `tool.started/completed`, turn and request events, on the main actor:

1. `payload["displayItem"].decode(DisplayItem.self)`. This **encodes the `JSONValue` to JSON with sorted keys and decodes that JSON again** (`Sources/WorkspaceProtocol/JSONValue.swift:104-107`, re-read). `WorkspaceUI` is main-actor by default (`Package.swift:9-10`).
2. `upsert`: a linear search by id; a re-sort on append (`WM:84-91`).
3. `detail = current` (`WM:2858`): an `==` against the old value if the setter guards, then `didSet` → `settle(from:)`.
4. `ThreadDetailView.body` → `CardTranscript.init` → `cardFacts` (`UI/ThreadsView.swift:172-185`, `TC/CardTranscript.swift:38-46`).
5. `TranscriptContent.body` → `DenseTranscript.entries` over **all** items: filter, sort, sub-agent tree, group keys, one layout per turn including hidden ones. Only then does `window` keep the last 150 (`TV:415-421`, `DT:214-296, 327-339`, re-read).
6. `ThreadCardView.body` → `WorkCard.of`: a second filter, sort and `Tree` over all items, to draw one turn (`TC/WorkCard.swift:207-268`).
7. Diff of up to about 150 rows (180 with the reach-back). On the Mac each run carries `.closes` and `.transition` even at rest (`TV:437-446`).
8. `progress` changes → `follow` (`TV:283-291`); the composer, which takes the whole `detail`, is evaluated again.
9. Turn, request and `thread.updated` events also schedule a **full `thread.read`** 200 ms later, which replaces every array (`WM:473, 2157-2237`).

Costs inside step 5 that grow with **text**, not only with item count [code]:

- `isOwnMessage` copies the trimmed text to learn whether it is empty (`DT:487-491`, re-read). It runs for every ended turn, some more than once.
- `stepRow` learns whether a row opens through `ToolEvidence.detail`, which pretty-prints a non-string `input` as JSON (`UI/ToolEvidence.swift:66-75`, re-read). Every Claude Code tool step has an object `input`. This is paid for each step of an opened turn, on every projection.

**Live command output (Codex).** The coordinator republishes a running command as `tool.started` at most every **250 ms**, with **all** output so far up to **64,000 characters**, and puts it in the payload twice, as `item` and in `displayItem` (`SS:138, 144, 2169-2184, 2338-2361`, re-read). So one noisy command causes up to four passes of steps 1 to 8 a second. The Mac thread draws **none** of that output while the command runs: the card shows its name, and opens finished work only (`TC/WorkCard.swift:555-557`). Each flush is also a database write whose whole payload enters the synced change log (`Sources/WorkspaceStorage/SQL/0002_changes.sql:40-73`).

**A turn's end on the Mac.** Turn event → refetch 200 ms later → `settling` for 0.5 s → card closes, messages fold and the line opens in one 0.35 s spring (`TC/CardMotion.swift`). Then a `closed` redraw at about 0.57 s, and the hold's redraw 1.35 s after a change that moved the card's answers. Expect several projections, close to the reveal's drain.

### 1.3 Route A: opening a thread on the Mac

1. Save the outgoing draft, awaited (`WM:1522-1535`).
2. Selection changes; "Loading thread…" (`ThreadsView.swift:116-118`).
3. `thread.read`: every turn and item, no paging, no client cache. About three JSON encodes and four decodes in all; the client's part is off the main actor (`SS:896-903`, `WM:1625-1630`).
4. `draft.read`, **after** the thread, not beside it.
5. `keepStreams` → `streams.reset()` drops every parsed document (`WM:2881-2888`). A → B → A parses A again.
6. `detail = next` → projection of every item (twice if the card has something).
7. Each drawn reply is parsed on the main actor inside its row's body, then inline-parsed, coloured and laid out. Every row is laid out eagerly.

Recorded debug layout (D-237, before block markdown existed): 100 rows 160 ms, 300 rows 510 ms, 600 rows 1.1 s, 1,200 rows 2.5 s, 2,400 rows 6.1 s. **150 was not measured by itself.** Parsing 150 replies of 6 KB: 0.115 s at `-O`.

### 1.4 Route B: the same thread on the iPhone

**Live text**

1. The Mac's `HubLink` forwards events of watched threads. It encodes each once to measure it and again to send it, and skips a frame over 262,144 bytes, which then arrives by sync (`Sources/Coordinator/HubSync/HubLink.swift:350-362`, `Sources/WorkspaceSync/RelayWire.swift:250`).
2. Hub → `MirrorRelay` (it watches the open thread only) → `MirrorTransport.relayed`.
3. Under the transport's one lock, each live delta asks SQLite whether the item is already final: the item row, and its turn's status when it has one (`MT:925-937`, `MirrorStore.swift:537-552`, re-read).
4. `emit` encodes the event to a JSON line that `WorkspaceClient` parses again **in the same process** (`MT:1072-1081`, re-read).
5. From here, route A's hops 6 to 14.

After a relay gap, a catch-up delta carries the whole text, and the store never shows less than it did (D-252).

**Everything else** comes from the hub's change feed: `MirrorSync` → `MirrorStore` → `publish`, one event per touched thread and item, each its own `detail` assignment. Ordinary reads are the same `thread.read`, in JSON, inside the process.

**Views.** `ThreadPager` mounts the current page and both neighbours. Differences from the Mac:

- `.line` form: an activity line over each reply. No card, so one projection for the live page.
- A page shows **12** rows (up to 14 with the reach-back); "Show earlier" adds 150 (`DT:313-339`).
- A neighbour is a peek of at most 48 items, grown 2 → 6 → 10 → 12 rows, one step per display refresh (`UI/Tabs/ThreadPager.swift:39-77`).
- `ThreadPage` is `Equatable`, but its body still reads `model.detail` for the live page (`:241-267`).
- A page draws from its own `still` store until the live store has a reply (`TV:189-192`). The first token after an open swaps stores and parses the drawn replies again.
- A tab tap prepares the thread during the slide with a typed, concurrent read, still of the whole thread. Landing then spreads the editor, title and transcript over successive refreshes (D-334). Median tap to live detail: 364 ms in the Simulator [record]. Opening from the list uses the ordinary JSON read.

The iPad at a regular width uses the `.line` form with the Mac's 150-row window and no tabs.

### 1.5 Route C: a B4 thread

1. For each accepted frame of the server's stream, the coordinator fetches the **whole thread image** again, installs it in PostgreSQL, and publishes a bare `thread.updated` (`Sources/Coordinator/ProtocolRecovery.swift:348-359`, `EventLog.swift:29-38`, re-read). `SessionService.environment` returns at once for such a connection (`SS:2034-2040`).
2. The model waits 200 ms, then does a full `thread.read` and replaces `detail` (`WM:2637-2643`, `2178-2237`).
3. No `MessageStream` exists for the reply. `document(for:)` misses its cache whenever the text grew, and parses the **whole** reply on the main actor.

What the owner sees follows **[inferred, not viewed]**: text grows in steps of 200 ms or more, unfinished Markdown may show raw, an open fence is laid out whole and offers Copy, and "Partial reply." stands under the reply while it grows (`TV:743-752`, re-read). Total parse work is quadratic in the reply's length.

### 1.6 Cost summary

| Trigger | Coordinator | Main actor | Grows with |
| --- | --- | --- | --- |
| Token (Codex, Claude) | about 7 to 8 SQL statements | append | delta and backlog |
| Tick | none | one parse, one row, one `scrollTo`, stack placement | **open block**; row count, weakly |
| Tool or message event | SQL write, publish | JSON round trip, `==`, 1 to 2 projections, diff | **whole thread**, items and text |
| Live output flush, up to 4 a second per command (Codex) | SQL write, change-log row | the same, with up to 64,000 characters twice | output and whole thread |
| Turn, request, thread event | the same, plus a full read | the same twice: event, then refetch | whole thread |
| B4 stream frame | full fetch and install | a full read per 200 ms or more, whole-reply parse | whole thread and reply |
| Thread open | full read | projection, parse, eager layout | whole thread, then up to 150 rows |
| Card or fold movement (Mac) | none | layout and draw per frame for about 0.56 s | card and window size **[inferred]** |

---

## 2. What invalidates what

| State | Written by | Re-evaluates | Verdict |
| --- | --- | --- | --- |
| `MessageStream.document` | each reveal | that stream's row | Good, tested |
| `MessageStreamStore.revision` | each reveal of any stream | `StreamFollower` only → `scrollTo` | Good |
| `MessageStreamStore.streams` (one dictionary) | a stream opens; a turn ends | every drawn row with a native id; on iPhone also `TranscriptView.body` through `hasReplies`, so the projection | Once per message, O(rows) |
| `WM.detail` (one struct) | every non-token event, every refetch, the read marker | detail view, transcript and its projection, card, composer, dock, right panel | **Coarse: the main problem** |
| `detail.thread.*`, `detail.requests` | read marker, thread row, requests | the same set, though the projection uses neither | Avoidable |
| `WM.threads` | each stored row that differs | list, tabs, cards; a `didSet` with several pieces of upkeep (`WM:141-152`) | Outside the transcript |
| `connections`, `usage`, `lastError`, `lastFailure`, `failedTurnId`, `settling` | their own events | on the Mac, `ThreadDetailView.body` and `ThreadCardView.body` with a full `WorkCard.of` | An unrelated connection or usage event rebuilds the card |
| `questionProgress`, `retrying`, `answerStates`, `sendingThreadId` | card interaction | `ThreadCardView.body` | One tick of a checkbox reruns `WorkCard.of` |
| `TranscriptFolds.holds` | the reader leaves or reaches the end | `TranscriptView.body`. On the Mac also `TranscriptContent.body` directly, since `unfolded(card:)` reads `holds` (`TV:72-79, 401`) | **A whole-thread projection at the start of a scroll gesture** |
| `TranscriptFolds.open`, `shown` | Show, Hide, "Show earlier" | `TranscriptContent.body` | Opening one step projects the thread |
| `CardRoom` | the composer's or column's height | `ThreadCardView.body` | A draft that wraps reruns `WorkCard.of` |
| `holdEnded`, `closed` | 1.35 s and about 0.57 s after a movement | card, transcript | Extra evaluations, even with no buttons to release |
| Time | `ActivityClock`, once a second | one `Text` per running row | Good, tested; each clock has its own phase |
| `composerText` | each key | composer; the card's row for a multi-select question | Good |

**Inputs that cannot be found equal** [shapes from code; effect inferred]:

- `lineOpened: { … }` captures the scroll proxy (`TV:213`).
- `folds: TranscriptFolds()` as a default argument, and `TranscriptFolds(initialRows:)` in the pager, allocate a new object on each parent body (`TV:174`, `ThreadPager.swift:265`).
- `.environment(\.holdTranscript) { … }` (`TV:223`); each drawn line's and step's toggle closure (`TV:502-537`).
- `older` on `origin/main`.

D-377 is this repo's proof that the class of problem matters: a navigation destination that was never found equal froze the iPhone in a layout loop.

**Identity is mostly sound.** Entries, blocks, plan steps and the card keep stable ids. The weak point is a `Run`, whose id is its **first entry's** id (`TV:466-469`). If the window cuts inside an opened turn, the run's id changes with each arriving row **[inferred: the run is rebuilt]**.

**State changed inside `body`.** `folds.unfolded(card:)`, `ClosingRows.kept`, `AnswerHoldBox.note` and `document(for:)` mutate unobserved state while drawing. This is deliberate, but it makes "how often the body runs" part of behaviour. Anyone who adds `.equatable()` or splits these views must allow for it.

---

## 3. Hot spots and rough edges, ranked

Ranked by expected value to the owner, faults before speed. Severity is my estimate. "Cheapest check" is the smallest thing that would confirm or dismiss the item.

### 3.1 Correctness faults (prove with a failing test first)

| # | Suspicion | Evidence | Severity | Cheapest check |
| --- | --- | --- | --- | --- |
| **F1** | **The row window slides under a reader who scrolled back.** `window` always keeps the last `shown` entries; `hold()` freezes scrolling, not the window. As rows arrive, rows leave the top and the text being read moves. At a turn's end the reverse can add rows above | `DT:327-339`, `TV:55-65` (re-read). The hosted scroll test uses about 38 entries against 150 | **High on iPhone** (12 rows), low on the Mac (over 150) | The hosted test `readingBackIsNotPulledToTheEndByTheStream` (`Tests/WorkspaceUITests/DenseTranscriptViewTests.swift`) with `initialRows: 12` and several arriving messages; compare one row's frame, not the scroll origin |
| **F2** | **"Show" on an iPhone can remove the line that was pressed.** `toggle` never grows `shown`, unlike `reveal`; the step rows it adds are entries, so 12 steps push the user's message and the line out | `TV:37-54` (re-read). D-255 accepted the case at 150 rows; D-334 cut the page to 12 | **High on iPhone**: an ordinary turn reaches it | Pure test: the 12-row window of a 12-step turn opened must contain `steps-<turn>`. Probably one fix with F1: anchor the window by first drawn id |
| **F3** | **After a gap, reconciling may not converge while tokens stream.** Events after a gap are dropped. `refreshSnapshot` takes sequence S, awaits servers, settings and environments, then resets the cursor to S. An event in between makes the next one a gap again | `EventCursor.swift:22-33`, `WorkspaceClient.swift:213-237`, `WM:1204-1265, 2355-2365, 2592-2595` (re-read). A gap can start at connect: `serve` reads the sequence, awaits the hello's write, then subscribes (`SocketServer.swift:146-158`) | **High if it happens**: live text stops and full reads repeat. Frequency unknown | Client test with a fake transport: deliver 1, skip 2, keep delivering while the reads are slow; count snapshot requests. Then log how often `desync` fires |
| **F4** | **A whole-thread read can put older rows over newer events.** `ThreadRead.Result` has no sequence, and `refetch` and `loadDetail` assign `items` and `turns` outright | `WM:2215-2230`; only requests carry a revision | Medium; wider with long threads. The turn's end repairs it | Model test: hold a read's answer, apply `tool.completed`, release the read; the tool must not go back to running |

F3 and F4 also come first for a technical reason: event batching, paged reads and a thread cache all need a sequence that can be trusted.

### 3.2 Performance

| # | Suspicion | Evidence | Severity | Cheapest check |
| --- | --- | --- | --- | --- |
| **P1** | **B4 replies bypass the streaming pipeline** | Section 1.5 | **High for B4 threads** | Fixture reply that grows in steps: count `settledParses` and `projections(of:)`. Both counters exist |
| **P2** | **Whole-thread projection per event, twice on the Mac while a turn runs** | Section 1.2 | **High in long threads**, small in short ones | Time `entries` and `WorkCard.of` at n and 16n by the `ParserTimingTests` method, growing item count **and** text length |
| **P3** | **Live Codex output at 4 Hz through `detail`**, invisible on the Mac | Section 1.2 | **High while a noisy command runs** | A fixture command printing 64 KB over 30 s: count projections (the Mac should need none) and socket bytes |
| **P4** | **Opening a thread**: whole read, serial draft read, cold parses on main, 150 eager rows | Section 1.3 | **High**; felt on every switch | One interval from selection to first settled layout, split into read, projection, parse and layout. Release build, A → B → A |
| **P5** | **An open table or long paragraph is redrawn whole each tick**; lists more mildly. D-256 joins single-newline lines into one paragraph, which makes this worse | `MarkdownTableView.swift:10-32`, `MarkdownText.swift:137-152` (re-read). D-292 is the precedent: one late tick of a whole-rebuilt fence took 1.95 s, 6 ms chunked (debug) | Medium; high for long tables | Twins of `CodeFenceTimingTests` for a paragraph, table and list at n and 16n, 24 characters a tick, arriving mid-row |
| **P6** | **Reprojection as the reader starts to scroll** | `holds`, section 2 | Medium in long threads: it lands inside a gesture | `projections(of:)` across one scroll-back in the hosted test. Expect 1, want 0. Stabilising `lineOpened` alone fixes only the iPhone and iPad |
| **P7** | **The ticker is not on the display's beat.** Uneven steps; a slow frame slows the text, since pacing counts ticks | `RevealTicker.swift:36-41` (re-read); left open by D-252's record | Medium: smoothness | Log tick times against display-link times; count doubled and empty frames. 120 Hz on an iPhone also needs `CADisableMinimumFrameDurationOnPhone`, which is absent, and time-based pacing |
| **P8** | **A tick may have a floor cost set by the window.** D-419 found that SwiftUI's repeating animation made the main thread draw the whole window each frame. The reveal is also a per-frame SwiftUI change | D-419 [record]; its application to the reveal is inferred | Unknown, and it decides the strategy | One character into a short paragraph, in a 1-row and a 150-row thread, in the real Mac window. If equal and large, make fewer ticks before making cheaper ones |
| **P9** | **Full reads for small changes.** On the Mac a background thread's turn event reads its whole transcript to refresh one list row | `WM:2193-2205`, `WorkspaceClient.swift:45-56` (re-read), `SS:896-903` | Medium with several agents at work | Count `thread.read` calls and bytes with three agents in the background |
| **P10** | **Transient card motion redraws the window** for about 0.56 s, heaviest as an approval arrives, and overlaps the reveal | `CardMotion.swift`, `UI/Theme/CalloutEdge.swift:142-155` | Medium | Animation Hitches trace of one approval arriving mid-reply |
| **P11** | **SQL per token** on two serial actors. A pulled sync batch also holds the lock that publishing waits for | Section 1.1, hops 2 and 4; `WorkspaceDatabase.swift:131-146` | Medium: latency and jitter, not frame rate | Stamps before and after publication; deltas a second with four streams |
| **P12** | **The phone's lock and SQLite read per delta** | `MT:925-937` | Medium to low: pacing hides jitter up to the backlog | Lock wait and hold while a long thread opens and another streams |
| **P13** | **The settle spike**: full reveal, flag flip on every block, regroup, and a long fence rebuilt as one text | `MessageStreamStore.swift:103-110`, `TV:845-852` | Low to medium; plausible for long replies | Report the closing tick by itself in `CodeFenceTimingTests` |
| **P14** | **An opened plan step or agent has no row limit** in the card | `TC/WorkCard.swift:465, 493, 507` | Low; high for a step with hundreds of commands | Host the card with a 300-command step |
| **P15** | **A hidden or minimised window keeps ticking**; with pacing off, every delta parses with no cap | `MessageStreamStore.swift:57-77` | Low to medium: battery | CPU of a minimised window mid-stream |
| **P16** | **Small, certain waste**: trimmed copies, JSON encoding for `opens`, `item` sent twice, a clock phase per row, the hold's redraw with no buttons, motion wrappers on every row at rest | Sections 1.2 and 2 | Low each | Fold into P2's benchmark; fix as found |

### 3.3 UX rough edges

| # | Edge | Evidence | Check |
| --- | --- | --- | --- |
| **U1** | A running command's output cannot be seen in the Mac thread. The iPhone can open it | `TC/WorkCard.swift:555-557`; no decision found that chose this | Ask the owner: show it, or stop sending it into `detail` |
| **U2** | "Jump to latest" does not say that something new arrived | D-254, "Left out" | Owner's call |
| **U3** | No scroll position is kept per thread; a thread always opens at its end | `TV:225-226, 307-311` | Owner's call |
| **U4** | The end of a reply can pop in: the turn's end cuts the 150 ms drain short | `MessageStreamStore.swift:103-107` | Record how often `turn.finished` arrives within 150 ms of `message.completed` |
| **U5** | The pacing numbers 12 and 9 are "the design's first guess", never tuned live. Computed: a 1,200-character burst takes about 1.0 s to show, 20,000 about 1.55 s | D-252 | Replay real streams, tune by eye |
| **U6** | Following moves in whole-line jumps; revealed text has no fade | `TV:340-343` | Slow-motion capture |
| **U7** | "Loading thread…", then everything at once | `ThreadsView.swift:116-118` | P4 |
| **U8** | A plan step's ring can snap back to twelve o'clock as it becomes a tick | `CardMotion.swift:97-125` **[inferred]** | Slow-motion capture |
| **U9** | No Copy for a whole reply; no selection across blocks. A selection in a growing block may be lost **[inferred]** | D-252, "Not done" | Try by hand |
| **U10** | Table cells have no width cap, so a prose cell is one long line. A 500-line fence takes 500 lines | `MarkdownTableView.swift`, `CodeFence` | Owner's call |
| **U11** | A fast stream may delay "the reader went back": a step in which the height also changed is not read as reading, so that tick follows the end again | `TranscriptEnd.intent`, `TV:139-143` **[my inference]**; the next still step catches it | The hosted test with a fence growing a line per tick while wheel events arrive |
| **U12** | Claude's reasoning arrives whole, so a long thought is silent | `ClaudeEvents.swift:583-600` | It affects any "time to first content" metric |

---

## 4. What is good and must not regress

| Rule | Decision | Held by |
| --- | --- | --- |
| A token does not touch `ThreadDetail` or rerun the projection. One stream per message, deltas never derived by comparing texts | D-252 | `aTokenDoesNotRerunTheGrouping` (transcript only: nothing covers `WorkCard.of`, or row and block bodies) |
| The parser is append-only: a completed line is read once, block ids never change, cost is close to linear | D-252 | `ParserTimingTests`, `InvarianceTests` |
| Half-typed Markdown is drawn as its likely final form; no raw markers flash | D-252 | parser tests |
| Never less text than was shown, no replay after a relay gap | D-252 | `MessageStreamStoreTests` |
| A code line is coloured once; an open fence lays out only its tail; plain fences too | D-292, D-294 | chunk-count tests (CI); `CodeFenceTimingTests` (not CI) |
| **Eager stack, not lazy.** `LazyVStack` kept wrong height estimates, opened threads partway up and lost the end | D-237 | scroll tests. A lazy history above an eager tail also stalled in the #376 trials |
| A reader who scrolled back holds the view; only their own send from this app returns them to the end | D-233, D-254 | hosted scroll tests |
| The end stays in view when the dock grows | D-258 | `theEndStaysInViewWhenTheDockGrows` |
| One activity line per turn. The clock is the only reader of time | D-255 | `theClockCountsAndTheProjectionDoesNot` |
| A reply keeps its row when its turn ends | D-255 | `anAnswerKeepsItsRowWhenItsTurnEnds` |
| The Mac: one card, one line, one field. Requests and problems are in the card | D-393, D-394, D-396, D-399 | `ThreadCardViewTests` |
| The card, its rows and the conversation move as one sheet, by a safe-area inset, with no scroll correction. Buttons stand still and are held 1.35 s | D-397 | `CardMotionTests` |
| Endless motion is Core Animation's, never SwiftUI's. List with agents at work 42.2% → 0.2% of a core; one waiting card 24.0% → 0.0% | D-419 | `LayerMotionTests`, for the marks they name. **No guard forbids `repeatForever`;** one dormant use remains (`LLAControls.swift:199`) |
| iPhone tabs: 12-row pages, bounded peeks, landing spread over display refreshes | D-334 | the frame probe, by hand |
| A covered list keeps no clock | D-379 | redraw-count test |
| A navigation destination holds only what can be found equal | D-377 | `testPushingThePageSettles` (CI) |
| Plan progress is not worked out per token | D-410 | 0.53 ms against 3.94 ms per event read [record] |

Techniques this repo has already proved and can reuse: freeze finished parts into equatable chunks (D-292); keep fast state outside the big value (D-252); spread work over display refreshes and start with fewer rows (D-334); move the container by an inset rather than correct the scroll (D-397); give endless motion to Core Animation (D-419); count work by its cause rather than time it (D-377).

---

## 5. What is measured, and what is not

### 5.1 Measured

| Instrument | Covers | In CI |
| --- | --- | --- |
| `ParserTimingTests`, `CodeColouringTimingTests` | thread CPU at n and 16n, fail at 64 times | Yes; numbers are discarded, since `B4APP_TIMING_DIR` is not set |
| `projections(of:)` (DEBUG only), `settledParses`, `madeChunks` | deterministic work counts | Yes |
| `testPushingThePageSettles` | layout requests between two served main-queue blocks | Yes. **The best model for a check that load cannot break** |
| `StreamingTickTimingTests` | one tick, debug, 150 short rows, no card | No |
| `CodeFenceTimingTests` | a hosted fence, n and 16n, wall clock | No; also missing from AGENTS.md |
| `TabFrameProbe`, `CardMotionProbe` (iOS harness) | display-link gaps in tab switches; list-card positions per frame | By hand |
| `FixtureTrace.watchMainThread` | main-thread stalls over 0.25 s, with stacks | Harness; lines collected by CI |
| Stored `Turn.createdAt`, `DisplayItem.createdAt` | the runtime's share of the wait: turn recorded → first item begun | Already in the database, unused for this |

`StreamingTickTimingTests` cannot simply be added to CI. GitHub's Macs have Reduce Motion on, so the store becomes `.immediate`, the ticker never runs, and the test would time layout only.

### 5.2 Not measured

- **Anything in the shipped apps.** No signposts, MetricKit, hitch or hang capture. `WorkspaceUI` and `WorkspaceClient` have no logger.
- Any streaming or thread-open number in a **release** build. `swift test` cannot run the suite in release [record, 2026-11-17]; a harness app is needed. The iOS harness has been run in Release; the Mac smoke harness has no Release run set up.
- The card, inset and composer in a tick; an item event; a projection; a thread open; scrolling; one long paragraph, table or list.
- The regular-width iPad, a physical iPhone, 120 Hz displays, the window server and GPU, and memory (the hill climb's R12.1 to R12.3 are "Untested").
- `thread.read` counts and bytes, `desync` counts, queue depth, delta rates, delta to first shown character.
- **The owner's real thread sizes.** This decides P2 against P4. A read-only aggregate over the local database (counts and lengths, no content) would answer it before any code is written. It needs the owner's word, since it reads their data.

### 5.3 Traps for whoever measures

- Received is not shown. The reveal is behind on purpose, about 150 to 200 ms; never report pacing as latency.
- Record Reduce Motion, platform, form (`card` or `line`), build and row count with each sample. Never pool them.
- Delta-based metrics show **nothing** for B4 threads.
- A display link measures main-thread scheduling, not presentation.
- Mac figures taken with working marks on screen before D-419 are obsolete.
- `tick()` is before layout and commit, so no single line of code means "drawn".

---

## 6. Constraints on a plan

**Module layers (AGENTS.md)**

- `WorkspaceProtocol` and `WorkspaceClient` are Foundation-only and link on iOS: no AppKit, NIO, GRDB or Subprocess.
- `StreamingMarkdown` and `CodeHighlight` are Foundation-only, and `WorkspaceUI` is their only user. Signposts belong around `parser.push` in `MessageStream`, not in the parser.
- `WorkspaceUI` talks only to `WorkspaceClient`; it never imports the mirror, sync or storage, and never touches processes, sockets, files or secrets. Anything that writes measurements goes through an injected protocol, as `LocalPreferences` does, or to the coordinator.
- `SessionService` is the only writer of turns, items and requests. Only the coordinator opens PostgreSQL; only the phone opens the mirror.
- MetricKit would sit in the thin app targets.

**Shape of the code**

- One pure rule, tested without a view, plus a view that only draws it: `DenseTranscript`, `WorkCard.of`, `CardProblem.of`, `TranscriptEnd.intent`. F1 and F2 belong in `DenseTranscript.window` or beside it. Never a second copy of a rule.
- Injected clocks and tickers (`RevealTicker`, `ManualTicker`, the model's `now`). A new frame clock must keep that seam.
- Platforms differ by numbers in one metrics type, not by second rules. The Mac's `.card` and the phone's `.line` forms must both be covered.

**Records**

- One file per decision, `docs/decisions/D-NNN-<slug>.md`; one gate record per verification, `docs/verification/YYYY-MM-DD-<slug>.md`. Take the number when opening the pull request (`Scripts/docs-index.sh --next`); main already holds up to D-429. Amend from the new file, and run `Scripts/docs-index.sh --check`.
- Keep `docs/milestones.md` and AGENTS.md current. Do not reformat `docs/roadmaps/*.md`.
- Decisions a plan would probably amend: D-237 (window), D-252 (pacing, ticker; "deltas are never derived by comparing texts", if B4 text is fed that way in the client), D-255 (opened lines), D-334 (page size), D-393 (live output).

**Tests and CI**

- Ordinary tests use fixtures and fake runtimes. Live tests are opt-in and never in CI. Never present a mock as a working integration.
- Prefer **work counts and n-against-16n CPU ratios** to wall-clock limits. The tick test once took 478 ms from load alone (load average over 480).
- A motion test calls `SystemMotion.on()` and runs in a process of its own. CI batches are set in `Scripts/test-swift.sh`; new inputs go in `Scripts/ci_scope.py` (D-358); new Mac steps go in their parallel job, with the YAML anchors reused in Queue Mac (D-348).
- Local: `./Scripts/test-swift.sh --filter`, one heavy suite at a time, timing in isolation. The iOS layout suite is long (D-420, D-421), so prefer pure tests.
- `swift format lint --strict` must pass.

**Behaviour**

- Reduce Motion: text is shown per delta, places change at once, fades stay. Improvements must cover this path too, which has no rate cap today.
- VoiceOver, large text, Increase Contrast and Reduce Transparency paths exist and are tested in part.
- The bodies that mutate state (section 2) limit where `.equatable()` can go.

**Privacy**

- `README.md:3`: "There is no telemetry." The spec puts product analytics outside v0. Signposts, counters and an on-device page keep both true. **Any upload needs the owner's decision,** a decision record, the README line, the iOS privacy manifest and Apple's answers. The LangSmith preview (D-395, D-422) sets the bar for consent.
- A performance record is a closed set of numbers and enums: no text, title, path, command or thread id.
- The iOS privacy manifest already looks out of date for `UserDefaults` (`b4-measurement.md`, section 6.2). It is a separate small fix.

**Freedom**

- The owner is the only user of b4app and B4, so wire and storage changes may break compatibility (the owner's standing note). A hub release is still a real step, so prefer changes that need none.

---

## 7. What this suggests for the plan's order

Inference from the above, for the planner to accept or reject:

1. **Ask the cheap questions first.** Real thread sizes; `entries` and `WorkCard.of` at n and 16n; the floor cost of a tick (P8). They decide the order of the rest.
2. **Fix the faults** (F1 to F4) test-first. They need no profiling, and F3 and F4 are the base for batching, paging and caching.
3. **Add deterministic counters to ordinary CI**: projections, card builds, row and block bodies per tick and per event. They turn sections 2 and 4 into guards before anything is changed.
4. **Then narrow `detail`**: live output outside it (P3), one shared and cached projection (P2), and a stream for B4 text (P1).
5. **Then the open path** (P4) and the open blocks (P5), with signposts and a release replay harness to show the gain.

---

## 8. Limits of this document

- Nothing was run. Every number is from the repo's records, or arithmetic marked "computed".
- F1 to F4 were traced in code; none was reproduced.
- Not studied: the composer's own cost, the hub's relay internals, the right panel, and the sidebar beyond its share of the window's redraw.
- Statement, encode and decode counts come from reading call chains, not a trace.
