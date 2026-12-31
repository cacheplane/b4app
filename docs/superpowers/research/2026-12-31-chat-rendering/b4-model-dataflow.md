# b4app: data flow from coordinator and mirror events to the transcript views

Read-only research at commit `8c32e60e` (PR #523). Paths are relative to `/Users/blove/repos/b4app/.claude/worktrees/tab-strip-followups-be7143`. Nothing was built, run or profiled for this report. Every number is quoted from the repository's own records, and its source is named.

Labels: **[read]** is stated by the code. **[inferred]** is my reasoning from the code and needs a measurement. Abbreviations: `WM` = `Sources/WorkspaceUI/WorkspaceModel.swift` (2,998 lines), `SS` = `Sources/Coordinator/SessionService.swift`, `MT` = `Sources/WorkspaceMirror/MirrorTransport.swift`.

## 0. In short

- The token path in the UI is good, for Codex and Claude. B4 (Agent Protocol) threads do not use it at all: see "Missed by the first pass", M1.
- Where the token path applies, a delta skips `ThreadDetail`, and a paced stream does at most one parse and one row redraw per tick (D-252).
- Everything else about a turn is coarse. Each message or tool start/completion decodes on the main actor, replaces the one observed `detail` struct, and reprojects the whole thread.
- Reads are whole-thread. The Mac has no paging, delta read or client cache, and even its "peek" reads everything.
- The transport is JSON lines on both platforms, including inside the phone's own process.
- The app has no signposts, MetricKit or frame metrics. Timing exists only in opt-in tests and an iOS test harness.

## 1. How it works today

### 1.1 The pipeline

```
Mac:   runtime -> adapter -> SessionService (PostgreSQL) -> EventLog -> SocketServer (NDJSON)
         -> UnixSocketTransport -> WorkspaceClient (actor) -> AsyncStream -> WorkspaceModel (main)
Phone: Mac HubLink -> hub -> MirrorRelay (actor) -> MirrorTransport (Mutex + SQLite, NDJSON in process)
         -> WorkspaceClient -> AsyncStream -> WorkspaceModel (main)
       hub change feed -> MirrorSync -> MirrorStore -> MirrorHost.publish -> MirrorTransport.publish -> same path
Both:  WorkspaceModel -> detail (one struct) -> TranscriptView, card, composer, dock
                      -> streams (MessageStreamStore) -> the one row reading that stream
```

### 1.2 What happens per streamed token

**Coordinator [read]**

1. The Codex or Claude adapter emits one `message.delta` per runtime delta. (Agent Protocol threads emit none.) It is an increment, not the text so far (`Sources/ClaudeAdapter/ClaudeEvents.swift:600`, `Sources/CodexAdapter/CodexEvents.swift:123`). Nothing coalesces it.
2. `SS.environment(_:)` (SS:2017-2304) redacts (2022), takes a connection (2035), reads the thread with `threadForEvent` (2041), and resolves the turn (1995-2014).
3. The delta is appended to the in-memory `streamed` text (2164-2168).
4. `publishVisibleEvent` runs `withVisibleThread` (`Sources/Coordinator/ThreadDeletes.swift:16-39`): BEGIN, advisory lock, `SELECT ... FOR SHARE`, publish, COMMIT. This part is isolated to the **`EventLog` actor**, not `SessionService` (`publishVisibleEnvelope(..., eventLog: isolated EventLog)`, SS:2702-2710), so those four synchronous statements also hold up every other publisher.

By my count that is about 7 to 8 PostgreSQL statements per token, all synchronous: 3 to 4 on `SessionService`, then 4 on `EventLog` **[counted from the calls]**. One of them is known: `threadForEvent` cost 0.53 ms on a 20,000-item thread, against 3.94 ms before the plan was left out (`docs/verification/2026-12-29-plan-progress-in-the-thread-list.md:16`).

5. `EventLog` keeps 1,000 events and fans out through unbounded streams. `Sources/Coordinator/SocketServer.swift:146-189` encodes and writes one line per event per client. There is no per-thread subscription, so the Mac app receives deltas of threads that are not open.

**Client [read]**

6. `ServerEnvelope.decode` parses each line twice, a peek and then the full envelope (`Sources/WorkspaceProtocol/Envelopes.swift:110-123`).
7. `JSONValue.init(from:)` tries nil, Bool, Double, String, array, object in turn with `try?` (`Sources/WorkspaceProtocol/JSONValue.swift:49-66`), so every string and container costs several failed attempts.
8. `WorkspaceClient` yields the event to an unbounded `AsyncStream` (`Sources/WorkspaceClient/WorkspaceClient.swift:166-172`).

**Main actor [read]**

9. `observe` (WM:2589-2607) calls `apply` once per event. There is no batching.
10. `apply` falls to `default`, then `applyToDetail` (WM:2801). `.messageDelta` calls `streams.append` and returns without assigning `detail` (2806-2813).
11. `MessageStream.append` adds the text and counts the characters of the backlog (`Sources/WorkspaceUI/Streaming/MessageStream.swift:61-68`).

### 1.3 What happens per reveal tick

- `DisplayTicker` is a `Task.sleep` loop of 1/60 s on the main actor, one per open stream (`Streaming/RevealTicker.swift`). It is not a display link.
- `tick` shows `max(minimumStep, ceil(backlog / 12))` characters (`MessageStream.swift:102-114`). After completion the rest drains within 9 ticks, 150 ms (D-252).
- `reveal` (119-129) pushes the slice into the append-only parser, and sets `shown` and `document`.
- The `TranscriptRow` that reads the stream redraws. `MarkdownText` and the code chunks are `Equatable`, so frozen blocks are skipped.
- `StreamFollower` sees `revision` move and calls `scrollTo("bottom")` (`TranscriptView.swift:348-357`).
- The transcript is a plain `VStack` (D-237), so a change of the last row's height is laid out in a stack of up to 150 rows.
- Off screen or with Reduce Motion, text is revealed on each delta rather than on a tick (`MessageStreamStore.swift:57-77`). The "one redraw per frame" bound does not hold there.

### 1.4 What happens per tool or message event

`message.started`, `message.completed`, `tool.started`, `tool.completed` (WM:2814-2821, 2858):

1. `payload["displayItem"].decode(DisplayItem.self)` runs **on the main actor**. `JSONValue.decode` re-encodes to JSON and decodes again (`JSONValue.swift:104-107`).
2. The items array is copied and upserted with a linear search (WM:66-101).
3. `detail = current` replaces the whole struct. Its `didSet` runs `settle(from:)` (WM:658-668).
4. Every view that read `detail` is evaluated again (section 2).

Running tool output is special, and only Codex has it: `tool.output_delta` for an item is emitted at `CodexEvents.swift:124-128` alone, and Claude's tool output arrives whole at completion. The chunks are gathered and flushed at most every 250 ms (`outputFlushDelay`, SS:138) as another `tool.started`, holding **all output so far** up to 64,000 characters (`liveOutputLimit`, SS:144), and in the payload twice, as `item` and `displayItem` (SS:2149, 2169-2184, 2338-2361). So a noisy command causes up to four full `detail` replacements a second, with payloads that approach 128 KB plus JSON overhead **[inferred size]**.

### 1.5 What happens per turn or thread event

- `turn.*`, `request.*` and `thread.updated` each apply at once, and also call `scheduleRefetch` (WM:2157-2176). It waits 200 ms (`refetchDelay`, WM:473), coalesces per thread, and runs once more if something changed during the read.
- `refetch` (WM:2178-2237) reads the **whole open thread** and replaces turns, items, requests and tasks.
- For another thread it peeks. The phone answers with a bounded SQLite read (MT:269-301). The Mac has no local transport, so `peekThread` sends a full `thread.read` (`WorkspaceClient.swift:47-55`). The coordinator uses `peek` only for Agent Protocol (SS:830) and returns every turn and item (SS:821-844, 896-903). The model then keeps only the row (WM:2221-2236).
- So with several agents at work on the Mac, each background turn event leads to a full transcript read of that thread, only to refresh its list row.
- A turn event decodes the same `Turn` in `apply`, again in `applyToDetail`, and possibly in `Announcement.of`.

### 1.6 What happens when a thread is opened

`openThread` (WM:1506-1559), then `loadDetail` (WM:1607-1701):

1. The outgoing draft is saved, and awaited.
2. The selection changes. `ThreadDetailView` shows "Loading thread..." (`ThreadsView.swift:116-118`).
3. `thread.read` with a 60 s timeout. No client cache is consulted.
4. After it, `draft.read`, serially.
5. `streams.reset()` drops every parsed document of the live store (WM:2882-2888). On the iPhone's tabs each mounted page also has its own settled cache, which survives (`ThreadPager.swift`, `ThreadPage.still`; `TranscriptView.rowStreams`). `detail = next`, `store(thread)`, pruning, `activeTurns`.
6. The transcript projects all items, lays out the last 150 rows without laziness, and parses each reply's Markdown in its row body on the main actor.

The whole transcript passes through about three JSON encodes and four decodes: result to `JSONValue` (encode and decode), response line, peek parse, full parse, then `result.decode` (encode and typed decode, `WorkspaceClient.swift:153`). The client's part runs on the client actor, not the main one.

On the iPhone's tabs a tap uses `prepareThread` instead: a typed, concurrent read with no JSON and no relay lock, activated at rest (D-334, PR #376). It is still the **whole** thread, not a bounded read (MT:269-289 calls `read` with no `peek`, MT:640-642); only `peekThread` is bounded. If the thread has an overlay or placeholder, a lock is busy, or the store was written meanwhile, it falls back to the ordinary JSON read. An ordinary open from the list still uses JSON `thread.read`.

### 1.7 Recovery

- A refresh reads the snapshot, then servers, view settings and environments, then `loadDetail` (WM:1204-1277).
- `reconcileAfter` (WM:2355-2365) calls `refreshSnapshot`, then `workspace.reconcile`, then `loadDetail` again. The open thread is read twice.
- On a gap the cursor does not advance (`Sources/WorkspaceClient/EventCursor.swift:22-33`). Later events also report a desync until a snapshot resets it, and the model runs one full `reconcileAfter` for each buffered desync (WM:2592-2595). Whether this queues up in practice is **[inferred]**.

### 1.8 The phone's differences

- **In-process NDJSON.** `MirrorTransport` serialises every event and response to lines that `WorkspaceClient` parses in the same process (MT:253-259, 1072-1081).
- **SQLite per delta.** `relayed` (MT:903-1004) calls `store.item(threadId:nativeItemId:)` for each delta (about MT:933; `MirrorStore.swift:537-552`), to see whether synced text is already final. It also copies the overlay value and appends to a second copy of the shown text.
- **One lock.** Deltas, sync publishing and an ordinary `thread.read` (SQLite read, overlay merge, JSON encoding) all hold the `state` mutex (MT:253-258, 523-538). A long open can delay live text **[inferred]**.
- **One watched thread.** `MirrorRelay.watchOnly` (209-212) watches the open thread alone. Other threads arrive by sync.
- **Sync batches are unpacked.** `publish` (MT:327-427) emits one event per touched thread and item. Each is its own `detail` assignment, and each `thread.updated` schedules a refetch.
- **Gaps.** The open item completes with the last known text, is muted, and resumes from a catch-up delta carrying the whole text (MT:938-960). The store never removes text already shown (D-252).
- **Oversize events.** The Mac's `HubLink.swift:323-366` encodes each event once to measure it and again to send it, and skips those over `hostFrameMax`, 262,144 bytes (`RelayWire.swift:250`). Skipped ones arrive by sync.
- **Tabs.** Neighbour pages are peeks of at most 48 items. A targeted page starts at 12 rows. An offscreen neighbour starts at 2 rows and grows by 4 per display refresh up to 12 (`Tabs/ThreadPager.swift`, `Tabs/NeighbourDetails.swift`).

## 2. SwiftUI invalidation analysis

### 2.1 What is observed

`WorkspaceModel` is one `@Observable`, main-actor class, so tracking is per property:

| Property | Written | Read by |
| --- | --- | --- |
| `detail` | each message/tool/turn/request event, each refetch | detail view, transcript, card, composer, dock, right panel, pager |
| `threads` | each `store(thread)` that differs | list, detail pane, tabs, cards |
| `streams` (own objects) | each reveal | the row reading that stream |
| `composerText` | each keystroke | composer, some card views |
| `lastError`, `lastFailure`, `usage`, `connections`, `settling` | various | card facts, so the detail view too |

`threads` also has a `didSet` that runs six pieces of upkeep on every change (WM:141-152): holds, briefs, tabs, import and failure tracking.

### 2.2 Equal assignments

The installed toolchain's Observation macro (Swift 6.3.3) emits `guard shouldNotifyObservers(_:_:)` in setters. I found this in the strings of `libObservationMacros.dylib`, not in a compiled app. It means:

- Assigning an equal `detail` or `threads` should not redraw.
- Each assignment still pays an `==` over the struct on the main actor. After a refetch no storage is shared, so an equal result compares every string and JSON payload.
- In-place writes (`dict[key] = value`) go through `_modify` and are not compared **[inferred]**. `refetch` writes `activeTurns[threadId]` without a check (WM:2231), while `loadDetail` does check.

### 2.3 What one `detail` change re-evaluates

- `ThreadDetailView.body`, which builds `CardTranscript(detail, in: model)` on the Mac (`ThreadsView.swift:172-185`).
- `TranscriptContent.body`, which runs `DenseTranscript.entries` over **all** items, then takes the window (`TranscriptView.swift:415-421`; `DenseTranscript.swift:214-296`). `entries` filters, sorts by sequence, builds a sub-agent tree and dictionaries, groups and lays out. So the projection is O(n log n) in the thread, not in the 150 rows drawn.
- `WorkCard.of(detail, ...)` (`ThreadCard/ThreadCardView.swift:43-89`), and the held turn again (`CardTranscript.swift:38-45`).
- The composer, which takes the whole `detail` (`ThreadsView.swift:341, 352`).
- Drawn rows. Identity is stable, but `TranscriptRow` and `StepRowView` are not declared `.equatable()`. SwiftUI's own field comparison decides, and those fields hold payloads. How many bodies really run is **[unmeasured]**.

### 2.4 What is already isolated

- A token does not run the projection (`aTokenDoesNotRerunTheGrouping`, with a DEBUG counter).
- `ActivityClock` is the only one-second reader (`TranscriptView.swift:684-697`).
- Endless movement is done by Core Animation (D-419).
- `streams.streams` is one observed dictionary. A stream starting or ending re-evaluates every row that read it, once per message.

## 3. Existing performance work

| Work | What it did | What it proved, with its limits |
| --- | --- | --- |
| D-237 (PR #210) | Lazy stack replaced by a plain stack of the last 150 rows, with "Show earlier" | A lazy stack kept wrong height estimates: threads opened partway up. Debug layout: about 160 ms for 100 rows, 510 for 300, 1.1 s for 600, 2.5 s for 1,200, 6.1 s for 2,400. 150 itself was not measured |
| D-252 (PR #230) | Own append-only parser, a stream per message outside `detail`, paced reveal | Parser close to linear. Mixed reply, `-O`: 0.073 s at 25,000 characters, 0.867 s at 200,000 |
| `StreamingTickTimingTests` | One tick in a hosted 150-row thread, debug, M1 Max | Median 7.4-7.8 ms, p95 12.0-13.4, worst 17.5-19.1. Asserts only worst < 250 ms. CI does not run it |
| D-292, D-294 (PRs #304, #306) | Code coloured once per line, laid out in 8-line chunks | At 160 lines, 529 s rebuilt whole against 3.3 s chunked. A late tick fell from 1.95 s to 6 ms (debug) |
| D-334 (PR #376) | iPhone tab pacing, read-ahead, 12-row pages, bounded peeks, delayed unrelated titles | Final series: median tap to model detail 364 ms (550.5 at first), 72 of 72 switches in budget, no interval over 16.7 ms in 2,303 handoff and 4,247 extended intervals. (373.5 ms and "every measured switch still missed the 16.7 ms frame budget at landing" are an intermediate build in the same record.) Simulator, fixtures, adjacent taps on the prepared path only |
| D-379 | A covered list keeps no clock | Removed a redraw a minute |
| D-410 | Plan progress read with threads, not per token | 0.53 ms against 3.94 ms per event read |
| D-419 (PR #519) | Marks and card light by Core Animation | List with working agents: 42.2% to 0.2% of a core. One waiting card: 24.0% to 0.0% (debug) |

`ParserTimingTests` (n against 16n, fail at 64 times) and `CodeColouringTimingTests` do run in CI, in their own process.

The D-252 record leaves these open in its own words or close to them (`docs/verification/2026-11-17-streaming-text-foundation.md`):

- A budget of no frame over 16 ms in a release build was never measured, and Instruments was not used.
- Pacing numbers were not tuned on a live stream.
- Settled replies are parsed on the main thread, and the cache is dropped on every switch: 0.115 s for 150 rows of 6 KB at `-O`.
- `DisplayTicker` is not frame-aligned.

## 4. Suspected hot spots and risks

Ordered by my guess at owner-visible benefit. None was profiled.

**H1. Whole-`detail` replacement per tool or message event.** WM:2801-2860; `TranscriptView.swift:415-421`. Cost grows with thread length while the turn runs. *Confirm:* signpost `applyToDetail`, `entries` and `WorkCard.of` with the item count, and replay a 2,000-item thread with 20 tool calls.

**H2. Live tool output re-sent whole at 4 Hz.** SS:138-144, 2169-2184, 2338-2361. Total bytes are quadratic in the output until the cap, and decoding is on the main actor. `text.count` is O(n) per chunk. *Confirm:* a fixture command printing 64 KB over 30 s; record bytes on the socket and main-thread time per event. Codex only. The same flush is also a database write that is synced to the hub (M4). *Direction:* append-only output deltas to a stream object, as D-252 did for text.

**H3. Full reads for small changes.** WM:2178-2237; `WorkspaceClient.swift:47-55`; SS:830, 896-903. The bounded scope exists in the client API but the Mac's wire drops it. *Confirm:* count `thread.read` calls, bytes and durations with three agents working in the background.

**H4. Thread open.** WM:1607-1701. Whole transcript, about seven JSON passes, serial draft read, no cache, parses dropped, eager layout of 150 rows. *Confirm:* signposts for request, decode, projection, first layout and parse. *Direction:* paged read, typed local decode, recent-thread cache, parse off the main actor, a smaller first window.

**H5. JSON bridging.** `JSONValue.swift:49-107`, `Envelopes.swift:110-123`. It multiplies H1 to H4. *Confirm:* a micro-benchmark decoding a real `thread.read` line now and directly to typed models.

**H6. Main-actor event burst.** WM:2589-2607. After a stall, a reconnect or a sync batch, every buffered event is applied by itself. The streams are unbounded, so there is no back-pressure. *Confirm:* record queue depth and events applied per frame. *Direction:* drain what is ready, fold it into one `detail`, assign once.

**H7. Reconcile repetition.** WM:2355-2365, 2592-2595; `EventCursor.swift:22-33`. It can also fail to converge while events keep coming (M2). *Confirm:* a unit test that drops one event, sends 50 more, some of them between the snapshot's answer and `resetCursor`, and counts snapshot requests.

**H8. Coordinator statements per token.** SS:2017-2168, `ThreadDeletes.swift:16-39`. It affects latency and other threads, since both actors (`SessionService`, then `EventLog`) are serial, rather than frame rate. *Confirm:* time per delta and deltas a second with four streaming agents. *Direction:* cache thread and turn identity for a running turn, and coalesce deltas for about 16 to 33 ms.

**H9. Phone lock and SQLite per delta.** MT:903-1004, 523-538. *Confirm:* signpost lock wait and hold; open a long thread while another device streams.

**H10. The ticker.** Sleep is at least 1/60 s plus the work, so it drifts against the display, may show two steps in one frame or none in the next, and cannot use 120 Hz **[inferred]**. *Confirm:* compare tick times with display-link times. *Risk of changing it:* `ManualTicker` tests must keep working.

**H11. Many inputs to the detail view.** `ThreadsView.swift:172-185` reads errors, usage, connections and settling. A usage event can rebuild the card transcript of the open thread. *Confirm:* `Self._printChanges()` in a debug build, or the SwiftUI instrument.

**H12. One very large reply.** The window counts rows, not size. D-334's record says so too: "A single very large answer can still be expensive." *Confirm:* the tick timing test with a last row of 100 KB.

Constraint on any fix: going back to a lazy stack has already failed for a known reason (D-237), and an estimated-height lazy history above an eager tail stalled in the D-334 trials.

## 5. Transcript behaviour for the owner

**Both platforms**

- A turn is the message, one activity line for the work, and the answer; opening the line shows a row per step (D-255).
- Text appears evenly, about 200 ms behind the stream, and finishes within 150 ms of completion. Reduce Motion shows it at once.
- Unfinished Markdown is drawn as its likely final form, so tables, code and bold do not flash as raw markers.
- The view follows the end. A reader who scrolls back is held in place and gets "Jump to latest". Only the reader's own send returns to the end (D-254).
- "Show earlier" adds 150 rows and keeps the place. There is no automatic loading.
- Opening a thread shows "Loading thread..." and then everything at once. No skeleton or cached transcript.
- Emphasis draws upright. Images show as alt text. Text cannot be selected across blocks (D-252, "Not done").

**Mac**

- The running turn's work is in a card over the field, and an ended turn folds to one line (D-393). Approvals, questions and problems open in the card's rows (D-394, D-396).
- The card and field are a safe-area inset, so the conversation and card move as one sheet (D-397).

**iPhone, and iPad at a compact width**

- Threads are pages among tabs, with read-only neighbours either side. The first page is 12 rows.
- A tap slides first. The live thread is mounted at rest, about 364 ms (356 to 375) after the tap in the Simulator fixture.
- Requests, questions and notices are docked over the field. The keyboard is dismissed by dragging.
- During a relay gap the reply stands still, then continues without losing or repeating text.

**iPad at a regular width** keeps the ordinary 150-row window and the docked requests, without the tabs.

## 6. Gaps and open questions

### 6.1 Telemetry today

- A search of `Sources`, `Apps`, `Package.swift` and `project.yml` found **no** `OSSignposter`, `os_signpost`, MetricKit or OpenTelemetry. `os.Logger` is used in the coordinator, adapters, mirror and iOS app, but there is none in `Sources/WorkspaceUI` or `Sources/WorkspaceClient`.
- Frame probes exist only in the iOS test harness (`Tests/iOSLayout/Harness/TabFrameProbe.swift`, `CardMotionProbe.swift`).

### 6.2 Measurements worth adding first

| Measure | Where | Answers |
| --- | --- | --- |
| Thread open: request, decode, projection, first layout | `loadDetail`, `TranscriptContent` | H4, H5 |
| `apply` time by event kind, items in thread | WM `apply` | H1, H2 |
| Events waiting and applied per frame | `observe` | H6 |
| Runtime delta to first shown character | adapter timestamp to `reveal` | H8, H10 |
| Tick lateness and reveal time | `MessageStream.tick` | H10, H12 |
| `thread.read` count, bytes, reason | client and coordinator | H3, H7 |
| Lock wait and hold | `MirrorTransport` | H9 |
| Main-thread hitches | display link in app, MetricKit on iOS | whether any of it is felt |

Names, counts, sizes and durations are enough. Message text, commands, paths and titles should never be in them (the repository's rule on secrets covers logs).

### 6.3 Not known

1. Frame times in a release build on a real Mac, and anything on a physical iPhone.
2. How large the owner's real threads are: items, bytes, longest reply, longest tool output. This decides between H1, H3 and H4.
3. Real delta rates per runtime, and how many threads stream at once.
4. How many row bodies run per `detail` change.
5. Whether the Observation equality check is in the shipped build. The CI toolchain may differ from the one I inspected.
6. How often gaps happen, on the socket or the relay.
7. Whether 150 rows is a good number on the Mac. D-237 says it was not measured by itself.

### 6.4 Not covered here

I did not read `ComposerView`, `WorkCard.of` or `StepRowView` in full, nor the block views' layout cost. Line numbers marked "about" may be a few lines off. The statement and JSON pass counts come from reading the call chain, not a trace.

## Verification

Second pass, by reading the cited code and records; nothing was built or run. "Confirmed" means the cited lines say it. Costs remain unmeasured unless a record is named.

1. **A token bypasses `detail`; at most one parse and one row redraw per tick while paced. Confirmed, for Codex and Claude only.** WM:2806-2813 appends and returns. `MessageStream.tick` and `reveal` push one slice per tick. Two small additions: every reveal also bumps `streams.revision`, so `StreamFollower` calls `scrollTo("bottom")` each tick; and `append` recounts the backlog's characters on every delta (`recount`), which is cheap while the backlog is short. Corrected scope: B4 threads never take this path (M1).
2. **Each message/tool start or completion replaces `detail` and reprojects the whole thread. Confirmed.** WM:2814-2821 and `detail = current` at the end of `applyToDetail`; `TranscriptContent.window` calls `DenseTranscript.entries` over `detail.items` before `DenseTranscript.window`. `prunePendingSends()` runs after each one too, passing all of `detail.items` (`SendState.swift:763-768`).
3. **Tool output is re-sent whole, up to 64,000 characters, twice per payload, up to every 250 ms. Confirmed, but Codex only.** SS:138, 144, 2169-2184, 2338-2361. The limit counts Swift Characters, not bytes. The interval is per running item, so two commands can flush twice as often. The only emitter of the item's `tool.output_delta` is `CodexEvents.swift:124-128`; `ClaudeEvents.swift:595-600` emits only text deltas.
4. **Reads are whole-thread, and the Mac's peek is too. Confirmed.** `readResult` (SS:896-903) selects every turn and item. The protocol says of `peek`: "The coordinator ignores it" (`WorkspaceProtocol/Commands.swift:516-520`); in fact it uses it once, to skip an Agent Protocol reconcile (SS:830). `threadRead` runs those selects, and row decoding, synchronously on the `SessionService` actor, so a large background read also delays every thread's deltas. The later JSON encoding is in the router, off that actor.
5. **No client cache or paging on open; draft read serially; parses dropped; 150 rows laid out eagerly. Confirmed for the Mac, corrected for the iPhone.** The draft is read after the thread in `loadDetail`, only when switching threads. The iPhone's tabs use `prepareThread` and per-page Markdown caches (text above corrected). The 0.115 s figure is in the D-252 record, line 50, and is the reviewer's own measurement at `-O`.
6. **JSON bridging: about three encodes and four decodes. Confirmed by recount.** Coordinator: `JSONValue(encoding:)` is an encode and a decode, and the response line is a second encode. Client: peek decode, full decode, then `result.decode`, an encode and a typed decode. Total 3 and 4. The encoder also sorts keys on every pass (`JSONCoding.encoder`, `.sortedKeys`). Not counted: decoding the PostgreSQL rows.
7. **Events are applied singly with no batching or back-pressure. Confirmed.** WM:2596-2599. It means one `detail` assignment per event, not necessarily one render per event: SwiftUI may fold assignments made before its next update. Measure before assuming a frame per event.
8. **Recovery repeats work. Confirmed, and worse than stated.** `refreshSnapshot` calls `loadDetail`, and `reconcileAfter` calls it again. See M2: it can also fail to converge.
9. **On the phone each delta costs a SQLite lookup and encoding under one mutex. Confirmed, with one correction.** `relayed` calls `store.item` for a delta of a thread that has an overlay, unless the item is already known completed or muted. `store.item` is two queries (the item, then its turn's status). The first pass's summary called `prepareThread` "bounded"; it reads the whole transcript. It also avoids only the transport's mutex: `MirrorStore.locked` is one serial queue (`queue.sync`, `MirrorStore.swift:879-883`), so a delta's lookup can still wait behind a prepared or peeked query while holding the transport's mutex.
10. **Deltas forwarded one for one, 7 to 8 statements each, to every client. Confirmed, with the actor corrected.** On `SessionService`: `db.connection`, `threadForEvent`, `db.turn` (plus `activeTurn` when the native turn is unknown). On `EventLog`: BEGIN, advisory lock, SELECT FOR SHARE, COMMIT. 0.53 ms against 3.94 ms is in the plan-progress record, line 16.
11. **The eager stack is deliberate; the 12-row page helped but landing still misses a frame. First half confirmed, second half WRONG.** D-237's numbers are as quoted. The D-334 record (`docs/verification/2026-12-19-tab-frame-pacing.md`) continues after the quoted sentence: later sections split the editor, title and transcript over successive refreshes (5 of 2,297 intervals missed), then reduced the offscreen batch, and the last 72-switch series had none over 16.7 ms and a median of 364 ms. A plan must not list "tab landing misses a frame" as an open defect on this evidence. What stays open there: physical hardware, live provider streaming during a switch, a sync that invalidates the prepared read, and distant jumps. The technique that got there is worth reusing: spread the work over successive display refreshes and start with fewer rows.
12. **No performance telemetry in the shipped code. Confirmed.** No match for signposts, MetricKit or OpenTelemetry in `Sources`, `Apps`, `Package.swift` or `project.yml`, and no logger in `WorkspaceUI` or `WorkspaceClient`. The only `CADisplayLink` in shipped code drives the tab pager (`ThreadPager.swift:279, 315`); it measures nothing. `Scripts/test-swift.sh:50` runs only the parser and code-colouring timing suites. The tick test asserts only worst < 250 ms.

## Missed by the first pass

### M1. B4 (Agent Protocol) threads have no token stream; every change is a whole-thread reread

`Sources/B4Adapter` contains no `message.delta`. `SessionService.environment` returns at once for an `agentProtocol` connection (SS:2034-2040), and `adapter(for:)` refuses one. Such threads go another way **[read]**:

- `ProtocolRecovery.swift`, the observe loop (about 320-370), handles each stream frame that moves the position (`replay.next`) by calling `recoverProtocolImage`: fetch the thread's image again from the server, install it in PostgreSQL, then publish. A running reply is stored as a whole message marked partial (about line 193; `ProtocolProjection.swift:88-101` says "never additive deltas").
- What clients get is one `thread.updated` with the thread row only (`EventLog.publishProtocolProjection`). There is no `message.*` event and no text.
- The model answers `thread.updated` with `scheduleRefetch`: 200 ms later a full `thread.read`, and `detail` replaced (WM, `apply` and `refetch`).

Consequences **[inferred]**: a B4 reply grows in steps no closer than about 200 ms plus a read, rather than at the paced reveal. No `MessageStream` exists for it, so `MessageStreamStore.document(for:)` misses its cache each time the text grows and parses the **whole** reply on the main actor. The work per step grows with both reply and thread. D-252's improvements (reveal, append-only parse, one-row redraw) do not reach these threads.

For a plan: either have the coordinator publish text growth as `message.delta` when the new partial text extends the old one, or let the client feed growth found in a refetch into a `MessageStream`. The first fits the existing contract better. Decide it early, because telemetry based on deltas will show nothing for B4 threads. *Confirm:* a fixture Agent Protocol run with a growing partial message; count `thread.read` calls, `settledParses` and server fetches.

### M2. After a gap, reconciling may never converge while tokens are streaming

Code path **[read]**:

1. On a gap `EventCursor.advance` leaves the cursor, and `WorkspaceClient.handle` yields only a desync; **the event itself is dropped**. Every later event is a gap too, and is dropped.
2. `refreshSnapshot` gets a snapshot at sequence S, then awaits `server.list`, view settings and environments, and only then calls `resetCursor(S)` (WM, about 1204-1265).
3. Events S+1 to S+k that arrived during those awaits were dropped as gaps. The next one is S+k+1, which against S is another gap.

So a reconcile ends the condition only if no event arrives between the coordinator's snapshot and `resetCursor`. With tokens streaming that window is rarely empty **[inferred]**. Until a quiet moment the model runs snapshot, two `loadDetail`s and `workspace.reconcile` again and again (and once per queued desync), while no live event reaches the UI. The test `aSnapshotOlderThanDeliveredEventsKeepsTheCursor` covers the case with no gap only.

How a gap can start on the Mac **[read]**: `SocketServer.serve` reads `eventLog.sequence` for the hello, then awaits writing the hello, and only then subscribes. An event published in between is never delivered. Connecting during a stream can therefore be enough, if an event falls in that gap. The early desync may also be lost, since `observe` subscribes to `desync()` only after the first snapshot; the next gap then reports it. The phone's transport numbers and yields under one lock, so this start does not apply there.

Fix directions, none needing UI work: subscribe before reading the hello's sequence; buffer events received during a gap and replay those after S; or call the existing `events.replay` after the snapshot. `WorkspaceModel` never calls `events.replay` (only `RecordingSession` does), though the coordinator keeps 1,000 events for it. This should come before any batching or coalescing of events, which would build on the same cursor. *Confirm:* with the fake transport, deliver 1, skip 2, then keep delivering while the snapshot and list reads are answered slowly.

### M3. A whole-thread read can put older items back over newer live ones

`ThreadRead.Result` carries no event sequence (`WorkspaceProtocol/Commands.swift:537-553`). `refetch` and `loadDetail` assign `read.items` and `read.turns` outright. Only requests are guarded, by `requestTargetRevisions`; the comment on `projectRequests` says stale reads "may still supply thread/turn/item data".

The coordinator reads rows, then encodes a large response outside the `SessionService` actor, while a small event for a later change can be written to the socket first by another task (`SocketServer.serve` has separate tasks for events and responses). The client then applies the event, and after it the older read **[inferred ordering]**. A completed tool can go back to running, or a new item vanish, until the next read. Message and tool events do not schedule a refetch, so the repair waits for the next turn, request or thread event; the turn's end always brings one. The larger the thread, the wider the window.

For a plan: put the snapshot's sequence in the read's result and discard or merge by it. Paged reads, a recent-thread cache and event coalescing all need that ordering anyway.

### M4. Each live-output flush is also a synced database write of the whole output

`flushLiveOutput` calls `updateDisplayItem`, and the `displayItemsChanges` trigger (`Sources/WorkspaceStorage/SQL/0002_changes.sql:40-73`) compares the old and new rows as JSON and inserts the **whole new `payload`** into `changes`. `HubSync.batch` sends change rows in order and does not fold several updates of one row together (`unsyncedChanges` is a plain select; batches hold at most 500 rows or 8 MiB, and only a payload over 1 MiB is replaced by a marker). So one noisy Codex command can write, and when a hub is joined upload, about 64 KB or more every 250 ms, on top of the socket traffic in H2 **[size inferred]**. The phone then receives the same output by the relay (when the frame fits 262,144 bytes) and again by sync.

For a plan: append-only output deltas on the socket fix the UI half only. The stored write needs its own slower cadence, or the change log needs to fold unsent updates of one column.

### M5. Pulling from the hub can hold up all live text

`withVisibleThread` takes the shared form of the advisory lock that `applyRemote` takes exclusively (`WorkspaceDatabase.swift:131-146, 343`). Because the wait happens synchronously on the `EventLog` actor, a pulled batch delays every thread's events, and `eventLog.sequence` and new subscriptions, until it commits **[read; duration unmeasured]**. This is a likely source of latency spikes that have nothing to do with rendering, so a "runtime delta to first shown character" measure needs a stamp before and after publication to tell the two apart.

### Smaller points

- One turn event causes several `detail` writes: `applyToDetail`, then the refetch's `detail = current`, then `store(thread)` writing `detail.thread` when the row differs.
- Each `thread.updated` of the open thread also leads to a `draft.read` (`reloadRemoteDraftIfIdle`), on the Mac too.
- Claude's reasoning is not streamed: a thinking block starts as an empty item and arrives whole (`ClaudeEvents.swift:583-600`). Codex streams only `item/agentMessage/delta` text. A long think is therefore silent in the event stream, which matters for the waiting experience and for any "time to first content" metric.
