# b4app: transcript view, projection and scrolling

Read-only study of `/Users/blove/repos/b4app/.claude/worktrees/tab-strip-followups-be7143` at 8c32e60e (2026-12-31). Nothing was built or run.
Paths are relative to `Sources/WorkspaceUI/` unless they start with `Sources/`, `Tests/` or `docs/`.
**[code]** = read in source. **[recorded]** = a number from the repo's own records. **[inferred]** = my reasoning about SwiftUI or cost; needs a measurement.
Checked by a second reader; see "Verification" at the end. `origin/main` has since moved past 8c32e60e and changes `TranscriptView.swift` (#531; see "Missed by the first pass", 2).

## 0. In short

- The transcript is an **eager `VStack` in a `ScrollView`** over the last 150 *entries* (12 on the iPhone's tab pages), not lazy and not a `List` (D-237).
- **Text streaming is well isolated.** A token never touches `ThreadDetail`; one row plus a zero-size follower re-evaluate, at most ~60 times a second (D-252). A test pins that the projection does not rerun.
- **Everything else is not isolated.** Any change of `model.detail` (tool start/end, 250 ms live command output, turn state, read marker, request, background task) re-projects the *whole thread* synchronously on the main actor. On the Mac it does so twice (transcript and card) while the card has something to show: a running or held turn, a send on its way, a request or a problem. An idle thread is projected once.
- **Opening a thread** reads and decodes every item, then parses and lays out up to 150 entries on the main thread, with a cold markdown cache each time.
- **One probable reader-visible defect:** the window is "the last N entries", recomputed as entries arrive. A reader who scrolled back can lose rows from above them. On the iPhone N is 12. The same rule lets a press of "Show" on an iPhone line push that very line out of the window (section 4, item 1).
- **No measurement covers** projection, thread open, item events, scrolling, or the Mac's card form. There is no signpost, MetricKit or hitch telemetry in `Sources` or `Apps`.

## 1. How it works today

### 1.1 View tree

```
ThreadsView.pane (ThreadsView.swift:33)
└ ThreadDetailView (:70)            reads model.detail, threadNotice, pending send, ownSends, reveal, card facts
  ├ Mac / iPad regular: TranscriptView                      (:100-115, :172)
  │   Mac:  .safeAreaInset(bottom) { ThreadDock = ThreadCardView + ComposerView }
  │   iPad: .safeAreaBar(bottom)   { ThreadDock = DockedCards + ComposerView }
  └ iPhone: PagedThread → ThreadPager → ThreadPage (Equatable) → TranscriptView per mounted tab
TranscriptView (TranscriptView.swift:147)
└ ScrollViewReader > ScrollView
  ├ TranscriptContent (:370)  VStack { ForEach(runs) { VStack { ForEach(entries) } } }
  └ background: StreamFollower (:348)  0x0 leaf reading streams.revision
```

Why eager: a `LazyVStack` kept its estimate for an unmeasured row when the bottom edge was pinned. A thread with a 120-line first reply opened partway up it and later messages were never laid out; a short thread could stop following its stream (TranscriptView.swift:396-399, D-237, PR #210). Three lazy workarounds were tried and dropped (D-237).

### 1.2 Data

`ThreadDetail` (WorkspaceModel.swift:66) is one value: `thread, turns, items, requests, backgroundTasks`, held in one observed property, `WorkspaceModel.detail`.

- `upsert(item)` (:84): linear `firstIndex` by id, else append and re-sort all items. Mutating the copy while `detail` still holds the array forces a copy of the array [inferred from copy-on-write].
- `messageDelta` returns before `detail = current` (:2806-2813), so text does not touch `detail`.
- Every other kind reaches `detail = current` (:2858).
- `item.decode(DisplayItem.self)` re-encodes the `JSONValue` to `Data` and decodes it (Sources/WorkspaceProtocol/JSONValue.swift:104). It is called from the model, whose target defaults to `MainActor` (Package.swift:10, :117-120), so on the main thread.
- Turn, request and `thread.updated` events also schedule a **full `thread.read`** 200 ms later (:473, :2158-2236), which replaces all arrays. For the open thread there is no item limit; the coordinator runs `SELECT * FROM displayItems WHERE threadId` (SessionService.swift:897-899, WorkspaceDatabase.swift:787). Decoding that is in the `WorkspaceClient` actor, off main (WorkspaceClient.swift:21, :153), but goes line → `JSONValue` → `Data` → typed.

### 1.3 Projection: `DenseTranscript.entries` (DenseTranscript.swift:214-296)

Pure, called from `TranscriptContent.window` in the body (TranscriptView.swift:415-421). Steps, all over the **whole thread**:

1. Drop superseded never-sent turns; build a turn dictionary (:224-227).
2. `drawn` filter, then `enumerated().sorted` by `(sequence, offset)` (:228), though `ThreadDetail.items` is already in sequence order.
3. `Tree(ordered)`: native-id dictionary, then an ancestor walk per child with a fresh `Set` (:725-751).
4. `groupKeys`, then bucket items by turn (:239-257).
5. Per turn, `layout` (:376) or `cardLayout` (ThreadCard/TurnLine.swift:169): settle each item, filter by role, choose the reply, count steps, build the line.
6. Then `window(_:shown:)` keeps the tail (:327-338), begun at a user message if one is within `min(150, shown)/5` rows before the cut.
7. `runs` (:888) groups a line with its step rows into one column child.

So cost is O(n log n + total message text), independent of the 150-row window. Details that make the constant large [code]:

- `isOwnMessage` (:487) makes a whitespace-trimmed **copy of the whole message text** to test for emptiness. It runs over every reply in `replies(in:)` (:448), again over folded messages in `activityLine`/`turnLine` (:507, TurnLine.swift:204), and again in `canOpen` (TurnLine.swift:235).
- `stepRow` computes `opens` through `ToolEvidence.detail` (:852-855), which for a non-string `input` or `arguments` runs a new **pretty-printed, sorted-key `JSONEncoder`** (ToolEvidence.swift:66-73) just to learn it is not nil. This applies to each top-level step of an *opened* turn in the `.line` form (iPhone, iPad), on every projection, before the window cuts; in the Mac's card form only to the rows that are listed (the work of an opened plan step, or the latest 8 commands of a turn with no plan). Every Claude Code tool step has an object `input` (Sources/ClaudeAdapter/ClaudeEvents.swift:1268-1271), so it always pays; a Codex command has none, and pays only for an MCP call's `arguments` or a payload with nothing known in it. `WorkCard` also builds a whole `stepRow` just to read the last command's duration (ThreadCard/WorkCard.swift:589). It runs again when an opened row draws (StepRowView.swift:166).
- `repeatsLastMessage` (:794-803) splits and rejoins two whole texts per opened agent.
- `ActivityLine.folded` carries full `DisplayItem`s, command output included (:57), so an entry is a heavy value to compare.

### 1.4 The Mac card runs a second projection

`ThreadCardView.body` (ThreadCard/ThreadCardView.swift:43-51) calls `WorkCard.of` (ThreadCard/WorkCard.swift:207-268), which again filters, sorts, builds `Tree`, `groupKeys`, `TurnPlan` and `Rows` over the whole thread, to draw one turn. It returns nil *before* the sort when there is no running or held turn, no send, no pending request and no problem (:215-216), so an idle thread does not pay for it. `DenseTranscript.reveal` projects up to twice more, on "Show in Transcript" only.

### 1.5 Work per streamed token and tick

| Stage | Work | Where |
|---|---|---|
| Delta arrives | main-actor `apply`; copy of `detail` value taken, not written | WorkspaceModel.swift:2801-2813 |
| | `received += delta`; `recount()` counts Characters of the whole *backlog* | Streaming/MessageStream.swift:61-68, :94 |
| Tick (`Task.sleep(1/60)`, one ticker per stream) | reveals `max(1, ceil(backlog/12))` characters; drained within 9 ticks on completion | :102-114, :84; RevealTicker.swift:27-43 |
| | `parser.push(slice)`, `document = parser.document`, `revision += 1` | MessageStream.swift:119-129; MessageStreamStore.swift:92 |
| SwiftUI | the one `TranscriptRow` whose stream changed; `MarkdownText`, then each block's `.equatable()` skip | TranscriptView.swift:789-793; Markdown/MarkdownText.swift:39-42 |
| | open block only: `AttributedString(markdown:)` over its whole source, then link filter | MarkdownText.swift:143-151 |
| | open fence: tail of under 16 lines rebuilt; ended lines kept in 8-line chunks | TranscriptView.swift:841-877, D-292, D-294 |
| Follow | `StreamFollower.onChange` → `scrollTo("bottom")`, *and* the `.sizeChanges` bottom anchor | :348-357, :236, :340 |
| Geometry | two `onScrollGeometryChange` transforms, cheap | :237-256 |

Not run per token: the projection, `TranscriptContent.body`, other rows (`MarkdownViewTests.aTokenDoesNotRerunTheGrouping`, Tests/WorkspaceUITests/MarkdownViewTests.swift:159). That test hosts the Mac/iPad arrangement (no `settledStreams`). On an iPhone page `TranscriptView.body` reads the store's observed `streams` dictionary through `hasReplies` (TranscriptView.swift:189-192, MessageStreamStore.swift:122), so the *first* token of each message, and the turn's end, do re-evaluate the body, and with it the projection [inferred]; later tokens do not.

### 1.6 Work per non-text event

Tool start, tool end, message start, message end, turn change:

1. main-thread encode + decode of the item, 2. `upsert`, 3. `detail = current`, 4. `ThreadDetailView.body`, 5. `TranscriptView.body`, 6. whole-thread projection, 7. diff of up to 150 rows, 8. on the Mac `CardTranscript.init` and `WorkCard.of`, 9. composer.

**Live command output is a steady source.** The coordinator folds `tool.output_delta` into a `tool.started` republished at most every **250 ms**, carrying up to **64,000 characters** of `aggregatedOutput` (Sources/Coordinator/SessionService.swift:138, :144, :2169-2184, :2338-2357). A noisy command therefore costs up to four full passes a second, each with a 64 K JSON round trip on main, though a closed line or the card's command row shows none of that output.

**A turn's end is a burst.** `turn.finished` writes `turns`; `thread.updated` writes `detail.thread` (:2070); `readTurnId` is written (:2039); the refetch writes items 200 ms later (:2216-2229); on the Mac `settling` is set and cleared after 0.5 s (:663-666, CardMotion.swift:17). Each distinct change is another pass [code for the writes; coalescing within one update inferred]. It coincides with the reveal's drain, the fold and the 0.35 s spring.

### 1.7 Work per thread open

1. Save the outgoing draft (awaited), `thread.read`, then a `draft.read` when switching (WorkspaceModel.swift:1530, :1629, :1652).
2. `streams.reset()` discards the settled-markdown cache (:2882-2885; MessageStreamStore.swift:113-118). A→B→A parses A again.
3. Projection of every item (twice on the Mac when the card has something to show, see 1.4).
4. The drawn replies parsed on main inside row bodies (`document(for:)`, MessageStreamStore.swift:140-153), then inline parse per block, fence colouring, layout of every row.
5. `defaultScrollAnchor(.bottom, for: .initialOffset)` for a new scroll view. On the Mac the same `TranscriptView` identity shows the next thread; `onChange(of: progress)` then follows to the end (:283-291).

Recorded eager-layout cost, debug, 720 pt [recorded, D-237]: 100 rows 160 ms, 300 rows 510 ms, 600 rows 1.1 s, 1,200 rows 2.5 s, 2,400 rows 6.1 s. 150 was never measured. Parsing 150 rows of 6 KB took 0.115 s in `-O`; the review recorded both the main-thread parse and the cache drop as left open (docs/verification/2026-11-17-streaming-text-foundation.md, "Not verified").

**A thread of thousands of items:** layout is bounded, everything before it is not. Read, transport, decode, equality check and projection stay linear or worse, on open, on each item event, and on each refetch. "Show earlier" adds 150 rows per press (TranscriptView.swift:28-32), all kept laid out, so a deep reader walks up the D-237 curve. D-237 lists "a thread of thousands of rows in the running app" as not checked.

### 1.8 iPhone pager

`ThreadPager` mounts the current page and both neighbours eagerly in an `HStack` (Tabs/ThreadPager.swift:129). Pages start at 12 rows (`tabPage`, DenseTranscript.swift:317). Neighbours are bounded peeks of 48 items (NeighbourDetails.swift:14), grown 2 → 6 → 10 → 12 rows, one step per display-link frame (`TabPageBuffer.advance`, ThreadPager.swift:39-77). `ThreadPage` is `Equatable` (:241-247). Landing splits selection, editor, title and transcript over successive frames (`TabPreviews.step`, :320-344). This is the only part of the area with a real frame-pacing harness.

## 2. SwiftUI invalidation

| Reads | View | Consequence |
|---|---|---|
| `model.detail` and all of `cardFacts` (connections, `lastError`, `lastFailure`, `settling`, usage reading) | `ThreadDetailView.body` (ThreadsView.swift:172-185; ThreadCard/WorkspaceModel+CardRequests.swift:43-53; CardTranscript.swift:38-46) | a usage report or an unrelated connection status change rebuilds the `TranscriptView` value |
| `folds.holds`, `folds.shown` | `TranscriptView.body` (:236, :260, :275) | see below |
| `folds.open`, `folds.shown` | `TranscriptContent.body` | opening one step reprojects the whole thread |
| `streams.revision` | `StreamFollower` only | good |
| `streams` dictionary + one stream's `document`, `phase` | each row with a `nativeItemId` | all such rows re-evaluate when any stream opens or all close; not per token |
| `context.date` | `ActivityClock` only (:684-697) | one Text per running row, 1 Hz; pinned by `theClockCountsAndTheProjectionDoesNot` |

**Observation short-circuits equal writes.** The installed toolchain is Swift 6.3.3 and its `libObservationMacros.dylib` contains the generated `shouldNotifyObservers(_:_:)` guard. So a refetch that returns identical rows should not redraw; it costs a deep `==` of the whole thread on main (fresh string storage defeats identity fast paths) [inferred from the macro]. In-place mutations (`detail?.thread.readTurnId = …`) may not take that path.

**`ThreadDetail` is one observed unit.** `entries` needs `items`, `turns` and `backgroundTasks`, but a change of `thread.updatedAt`, `thread.readTurnId` or `requests` re-evaluates the transcript too.

**Inputs that are never equal** [code for the shapes; effect inferred]:
- `lineOpened: { … }` captures the proxy (:213), so whenever `TranscriptView.body` runs, `TranscriptContent.body` runs, and with it the projection. **Hence flipping `holds` (the reader's first scroll tick back, and the return to the end) reprojects the thread and diffs 150 rows in the middle of a scroll gesture**, and builds or removes "Jump to latest". On the Mac there is a second, direct cause that needs no inference about closures: `TranscriptContent.body` itself calls `folds.unfolded(card:)` (:401), which reads the observed `holds` (:74). Stabilising `lineOpened` alone would therefore fix only the iPhone and iPad.
- `folds: TranscriptFolds()` is a default argument (:174; also ThreadPager.swift:265), so every parent body allocates an `@Observable` object that `State` throws away, and the view value differs each time.
- `.environment(\.holdTranscript) { … }` writes a new closure each body (:223), which reaches every open `StepOutputBlock`.
- `toggle` closures on `ActivityLineRow`, `StepRowView`, `TurnLineRow`, `PlanStepRow` (:502-537): each drawn line's body reruns on each projection. `TranscriptRow` has only an item and a store, so it can be skipped.
- `StepRowView.message` uses `MarkdownText` without `.equatable()` (StepRowView.swift:30), unlike `TranscriptRow` (:793).

**Identity.** Entries have stable ids (item id, `steps-<turn>`, `note-…`; :30-42). Markdown blocks use path ids; fence chunks compare by index and generation. `anAnswerKeepsItsRowWhenItsTurnEnds` guards the answer. Weak point: a `Run`'s id is its *first entry's* id (:466-469). If the window is cut inside an opened turn, the first entry changes with each arriving row, so that whole run is a new view each time [inferred]. Offset ids are used for table cells, list markers aside, plan steps and changes; fine for append-only data.

**Side effects in a body.** `folds.unfolded(card:)` (:72, called :401) and `ClosingRows.kept` (ClosingRows.swift:22) mutate ignored state while drawing. Deliberate and documented, but they make "how many times did the body run" part of behaviour, which matters to anyone who adds caching or extra `Equatable` skips.

**Layout.** Every row is measured on open. During streaming SwiftUI can reuse the other rows' sizes, but the outer stack still places ~50 to 150 children per tick [inferred]. Text of an open paragraph, a list's stack or a table's `Grid` is laid out whole per tick. On the Mac `CardReveal` is an animatable `Layout` (CardMotion.swift:65-94), so each frame of a row opening or closing lays out the card, or the transcript stack for a fold.

## 3. Existing performance work

| Decision | What | What it proved |
|---|---|---|
| D-237 (#210) | eager stack, 150-row window | correct end anchoring; debug layout curve above |
| D-252 (#230) | own append-only parser, streams outside `detail`, paced reveal | linear parser (ratios 15 to 21 at 16n); projection not rerun per token |
| D-287, D-292, D-294 (#289, #304, #306) | fence colouring once per line, 8-line chunks | 160-line fence: 529 s whole-rebuild vs 3.3 s chunked; late tick 1.95 s vs 6 ms (debug) |
| D-255 (#235) | one line per turn; the clock is the only view reading time | tick does not reproject |
| #376, docs/verification/2026-12-19-tab-frame-pacing.md | 12-row pages, bounded peeks, staged landing | 201-item switch: largest gap 460 ms → 81-84 ms by window size alone; final 72 taps with 0 of 2,303 handoff intervals over 16.7 ms (Simulator) |
| D-379 | covered iPhone list stops its minute ticks | no redraw under a thread |
| D-377 | navigation destination must be comparable | removed a main-thread layout loop caused by a never-equal view; the same class of problem as section 2 |
| D-397 (#479) | card and field as an inset of the transcript | end keeps its distance from the card without corrective scrolls |
| D-419 | endless motion moved to Core Animation (`LayerMotion`, `BreathingLight`) | SwiftUI animation redraws the window each frame: 42.2% → 0.2% of a core for the *sidebar list* with agents at work, 24.0% → 0.0% for one waiting card (debug build, 12 s, docs/verification/2026-12-30-the-redesigns-open-items.md); neither is a transcript measurement |

Timing tests:
- `StreamingTickTimingTests`: 150 rows, 720x480, debug. Median 7.4-7.8 ms, p95 12.0-13.4, worst 17.5-19.1. The clock is stopped while the test turns the run loop (up to 5 ms per tick), so whatever SwiftUI does inside that turn is not in these numbers: treat them as a lower bound. Asserts only under 250 ms, needs `B4APP_TIMING`, **not run in CI**. One later run under load hit 478 ms (docs/verification/2026-12-25-mac-window-columns.md).
- `CodeFenceTimingTests`, `ParserTimingTests`, `CodeColouringTimingTests`: linearity by ratio (fail at 64 for 16x input).

What the tick test does not cover: the Mac's shipping form (`card` is nil and there is no `ThreadCardView`), a long reply (it is 1,366 characters), code-heavy history, items arriving while text streams, or release builds. The design budget of "no frame over 16 ms from our code" has never been measured in release (docs/verification/2026-12-12-hill-climb-rescore-and-phone.md, R12.1 "Untested").

## 4. Suspected hot spots and risks

Ordered by my estimate of value. All are from reading; each says how to confirm.

1. **Sliding window under a reader who scrolled back (correctness).** `window` always takes the last `folds.shown` entries (:327-338). `holds` stops following but does not freeze the window. When new entries arrive, rows leave the *top* of the content; the size anchor is then `.top` (:236), so the text being read should jump by the removed height. Needs over 150 entries on the Mac, but only over **12 on the iPhone**, where each interim message of a running turn adds an entry. `readingBackIsNotPulledToTheEndByTheStream` uses about 38 entries against a 150 window, so it cannot see this. *Confirm:* the same hosted test with `TranscriptFolds(initialRows: 12)` and several arriving messages; assert the same row's frame, not only the origin (the origin may stay still while content moves). *Direction:* anchor the window by first drawn id while held.
   - **The reverse at a turn's end:** interim messages fold, `entries` gets shorter, and the window reaches further back, so rows are *added* above a held reader [code for the count; effect inferred].
   - **Opening a line has the same fault, and needs no scrolling back.** `toggle` (:51-54) sets `open` and `holds` but, unlike `reveal` (:37-49), never grows `shown`. The steps it adds are entries, so the window's start moves down by as many rows. On an iPhone page (12 entries, up to 2 of look-back) the latest turn `[user, line, reply]` loses its own user message and the pressed line once it opens to 12 or more rows; a line standing at position `i` (from 0) of a full window is lost once it opens to `i + 2` or more. The reader presses "Show" and the line, with its "Hide", is replaced by "Show earlier" and the last steps. D-255 accepted this when the window was 150 ("more than about 150 rows ... Real, deferred"); D-334 cut it to 12 and did not revisit it. No test opens a line in a 12-row window. *Confirm:* a pure test: `DenseTranscript.window(entries(open: ["t1"]), shown: 12)` for a 12-step turn does not contain `steps-t1`. *Direction:* the same anchor by first drawn id, or grow `shown` by the rows opened.
2. **Whole-thread projection per item event, twice on the Mac** (1.3, 1.4, 1.6). *Confirm:* `DenseTranscript.projections(of:)` already counts calls in debug; time `entries` and `WorkCard.of` at 100, 1,000 and 5,000 items by the existing n/16n method. *Direction:* cache ended turns' entries by turn, share one sorted order and `Tree`, project the tail first.
3. **Live command output at 4 Hz with up to 64 K** (1.6). *Confirm:* signpost `applyToDetail` during a command that prints steadily. *Direction:* keep live output outside `detail`, as text streams are, or skip it when its row is closed.
4. **Cold open and re-open** (1.7). *Confirm:* signposts from selection to first settled layout, split into read, decode, projection, parse, layout; A→B→A in release. *Direction:* keep a small per-thread document cache; parse off main; first paint a few screens and grow, as the pager does.
5. **Reprojection at the start of a scroll** through `holds` (section 2). *Confirm:* the projection counter across one scroll-back in the hosted test. *Direction:* move the `holds` readers (anchor, pill) into leaves; stabilise `lineOpened`; on the Mac also stop `unfolded(card:)` from reading the observed `holds` in the content's body.
6. **iPhone store flip.** A page draws from `still` until the live store has a reply (`rowStreams`, :189-192). At the first delta *after the thread is opened* all drawn rows get the live store, whose `settled` cache lacks them, so the drawn replies are parsed again. It is once per open, not once per turn: `turnFinished()` keeps `settled` (only `reset()`, a thread switch, clears it), so later turns find them there. The flip back happens only when every handed-over document is taken: then `hasReplies` goes false and the next evaluation returns to `still`, which has to parse the reply that just finished. A turn that streamed an interim message leaves it folded at the end, no row asks for it, its entry stays in `handedOver`, and the page stays on the live store until the thread is switched (and the document stays in memory that long). Bounded by 12 rows, more after "Show earlier", but it lands on the first token and just after the last. *Confirm:* sum `settledParses` on both stores over one turn.
7. **JSON encoding in `opens`** and whole-text trimming in `isOwnMessage` (1.3). Small, local fixes; the first grows with an opened turn's step count. *Confirm:* microbenchmark an opened 200-step turn.
8. **Open block cost per tick.** `InlineText` re-parses the open paragraph and `Text` relays it whole each tick: quadratic in the paragraph's length; tables relay their whole `Grid`. Acceptable for ordinary prose. No timing test covers a long paragraph, list or table view (parser tests do not include the view). *Confirm:* a `CodeFenceTimingTests` twin for them.
9. **Ticker.** `Task.sleep(1/60)` plus work is never a true 60 Hz, is not aligned to the display, and each stream has its own (RevealTicker.swift:27-43); already noted as deferred in D-252's record. Pacing depends on transcripts on screen and Reduce Motion only (MessageStreamStore.swift:75-77): an occluded or minimised Mac window appears to keep ticking and laying out. *Confirm:* CPU with the window minimised mid-stream. The reveal also stays paced and laid out below a reader who is scrolled back.
10. **Double following.** The size anchor and an explicit `scrollTo` both run per tick (1.5). Possibly redundant, but both exist for recorded reasons (D-087, D-258), so change only with `TranscriptScrollTests`.
11. **Thread switch on the Mac may first draw the new thread with the old `shown`** (a reader who had pressed "Show earlier" three times has 600), since `reset()` runs in `onChange` after the body (:307-311) [inferred].
12. **The window counts entries, not work.** 150 entries can be 50 short turns or 50 very long replies; D-255 also records, as deferred, that opening a turn with over ~150 rows can push its own line out of the window; on the iPhone the number is about 12 (item 1).

## 5. Behaviour today

**Scroll** (one hold, `TranscriptFolds.holds`)
- Opens at the end; follows while the end is in view (within 8 pt). Following rests with the bottom padding below it.
- "Reading" = the top edge moved up over content of the same height with the end marker out of view (`TranscriptEnd.intent`, :139-143, D-233). Growth, layout passes and the dock's changes are not reading (`repinning`, :249-256, D-258).
- Opening any line, step or "Show all N lines" also holds. "Jump to latest" shows whenever held.
- Released by reaching the end, the reader's own send from this app (D-254, not a send from another device), another thread, or the pill. Mac only: a card that closes and brings the end into view does not release a reader who was a little way back (`reachedEnd`, :86).
- "Show earlier, N more" adds 150 and keeps the first row at the top. There is no automatic loading at the top (at 8c32e60e; `origin/main` loads older pages from the Mac there for a thread the hub withholds, #531), no scroll memory per thread, no jump between turns and no unseen count on the pill (the last left out by D-254).

**Reveal.** One twelfth of the backlog per tick, about 200 ms from empty; the rest within 150 ms of completion. No cursor or fade. Reduce Motion or no transcript on screen shows everything at once.

**Blocks.** Paragraphs, headings (3 sizes), lists, task lists, quotes, tables, fences, breaks. Tables and code scroll sideways in their block. Copy on a fence appears once it closes or the reply ends. An open fence's last line is plain until its newline; selection stays within a chunk until it closes. No selection across blocks, no copy for a whole reply, images as alt text only.

**Work.**
- iPhone and iPad: one activity line per turn over the reply (working mark, running step's name, clock), opening to step rows and nested agents (four levels). Requests are docked over the composer; `DockedScroll`/`DockedDrawing.move` (DockedScroll.swift:87) goes to a request cut by the top edge, `SharedRoom`/`OverField` make them give way to the field (D-381).
- Mac: the running turn's work is in the card over the field; the transcript has only its messages; an ended turn is its reply and then one line (D-393). Requests and problems open in the card (D-394, D-396).

**Motion.**
- iPhone and iPad: rows open with `withAnimation(.none)`.
- Mac: line and step toggles are also `.none`; at a turn's end the card stands 0.5 s, then the card closes, messages fold and the line opens under one 0.35 s spring with 0.2 s fades (CardMotion.swift). A reader who scrolled back keeps the unfolded messages until they return.
- iPhone pages slide 0.32 s; under Reduce Motion they cross-fade.

## 6. Gaps and open questions

- **No runtime measurement at all**: no signposts, hang or hitch capture, only `os.Logger` in the coordinator, adapters and mirror. Useful first points: `applyToDetail` by event kind and size; projection duration and item count; card build; settled-parse count and time; selection → detail → first settled layout; reveal tick interval and lateness; `holds` transitions.
- **No budget tests** for projection linearity, thread open, or passes per turn. A cheap, deterministic one: assert the number of projections over a scripted turn, using the counter that exists.
- What are real sizes? Items, turns, text and output per thread were not looked up (that would need the owner's data).
- Release-build and device numbers for a 150-row open are missing; so is any iPad regular-width measurement (it opens at 150 rows, not 12).
- Would today's lazy stack (macOS/iOS 26) still show D-237's defect? The tests that caught it exist. #376 found an estimated-height lazy history above an eager tail stalled on the third large switch, so this is not free.
- Must `ThreadCardView` stay eager for a turn with hundreds of steps opened? Its rows are an eager stack in a second scroll view with no window beyond "N earlier" (the latest 8 commands, TurnPlan.swift, plan-less turns only).
- I did not time anything, trace SwiftUI, or verify the inferred items with `Self._printChanges()`. I did not study the parser's internals, the composer, or the mirror's read path beyond what is cited.

## Verification

Twelve claims checked against the source at 8c32e60e and the cited records. Nothing was built or run. Line numbers without a file are `TranscriptView.swift`.

1. **Eager `VStack` over the last 150 entries, 12 on tab pages; lazy rejected for its estimates. Confirmed.** :396-402; `page` and `tabPage` at DenseTranscript.swift:313, 317; ThreadPager.swift:265; D-237 has the reason, the three dropped workarounds and the debug numbers (160 ms / 510 ms / 1.1 s / 2.5 s / 6.1 s). Up to 30 rows (2 on a tab page) are added to reach a user's message.
2. **A token is isolated to its row and the follower. Corrected in part.** The early return (WorkspaceModel.swift:2806-2813), the follower (:348-357) and the test are as stated. Two limits: on an iPhone page the first token of each message re-runs the body through `hasReplies`; and the 7.4-7.8 ms figure leaves out the run-loop turn (StreamingTickTimingTests.swift, `tick()`: `spent` is taken, then `turnRunLoop()`, then the clock restarts).
3. **Any change of `detail` re-projects the whole thread before the window is cut. Confirmed.** :415-421; DenseTranscript.swift:214-296, 327-338. The property is WorkspaceModel.swift:169.
4. **The Mac runs a second whole-thread pass for the card. Corrected: only while there is a card.** WorkCard.swift:210-216 returns nil before the sort at :218 for an idle thread. While a turn runs, which is when item events arrive, the claim holds, so the item-event cost stands; the cold-open cost of an idle thread is one projection, not two.
5. **Live output republishes the item up to 4 times a second with up to 64,000 characters, encoded and decoded on main. Confirmed.** SessionService.swift:138, 144, `flushLiveOutput`; JSONValue.swift:104-107; WorkspaceModel.swift:2814-2816; Package.swift default isolation. The size is in Characters, so bytes can be more.
6. **The window slides under a held reader. Confirmed in code, effect not reproduced.** `window` depends only on `entries.count` and `shown`; `hold()` changes neither. The existing tests use 38 entries or edit `shown` themselves. Extended with the opened line and the turn's end (section 4, item 1).
7. **Open reads and projects everything; the settled cache is dropped on each switch. Confirmed.** No limit in `readResult` or `displayItems(threadId:)`; `keepStreams` to `reset()` (WorkspaceModel.swift:2882-2884, MessageStreamStore.swift:113-118); 0.115 s is the reviewer's `-O` figure, recorded as left open.
8. **The first scroll tick back re-runs the projection. Confirmed, cause corrected.** On the iPhone and iPad through the never-equal `lineOpened` closure (inferred); on the Mac also directly, since the content's body reads `folds.holds` in `unfolded(card:)` (:74, :401). The report's fix would not have worked on the Mac.
9. **JSON encoding for `opens`, trimmed copies for `isOwnMessage`. Confirmed, narrowed.** DenseTranscript.swift:487-491, 852-855; ToolEvidence.swift `text(_:)`. A string `input` is not encoded; which runtimes and forms pay is now in 1.3.
10. **The iPhone switches stores each turn and re-parses. Corrected.** The drawn replies are re-parsed at the first token after an open, not each turn, and a turn with a folded interim message never switches back. Rewritten in section 4, item 6.
11. **Window size and Core Animation gave the largest gains. Confirmed, with scope.** 460 ms to 81.4-83.5 ms, and 0 of 2,303 handoff intervals over 16.7 ms, are in 2026-12-19-tab-frame-pacing.md. The final result came from the staged landing and read-ahead too, not from the window alone; with transcript and composer both removed a 60 ms gap remained. These are main-thread display-link gaps in the Simulator, Release harness, not presented frames. The D-419 percentages are for the sidebar list, not the transcript.
12. **No runtime UI telemetry; no timing test for projection, open, item events, scrolling or the card. Confirmed.** No `OSSignposter`, `os_signpost`, `MetricKit` or `MXMetric` in `Sources` or `Apps`. What does exist is test-side only: `Tests/iOSLayout/Harness/TabFrameProbe.swift` and `CardMotionProbe.swift` (display-link probes), reusable for the first measurements. R12.1 is "Untested".

## Missed by the first pass

1. **On the iPhone, "Show" can remove the line that was pressed.** Worked out in full in section 4, item 1. It follows from three pieces of code read together: `toggle` does not grow `shown` (:51-54), step rows are entries (DenseTranscript.swift:397-419), and tab pages show 12 (`previewLimit` is nil for the page on screen, ThreadPager.swift:228, so `folds.shown` = 12 applies). A turn of 12 steps is ordinary, so this is easier to reach than the scroll-back case and needs no running turn. On the Mac it takes a line near the top of the 150-row window; its card form lists only the latest 8 commands of a plan-less turn, which makes it rarer still. "Show earlier" gets the line back, by laying out up to 150 more rows. The fix belongs with the scroll-back fix: one window anchored by id.

2. **`origin/main` already changes this area (#531, D-426, 6a52b291), and a plan should start from it.** The hub may withhold old threads' transcripts from a phone (no limit is set on any hub yet). For such a thread:
   - `ThreadDetail` gains `history` (`local`, `loading`, `onMac`), so its equality has one more field.
   - `TranscriptView` and `TranscriptContent` gain `older: OlderHistory?` and `historyIsEmpty`. `OlderHistory` holds a closure made anew in the computed `model.olderHistory`, one more input that is never equal while a page remains.
   - `OlderHistoryRow`, in place of "Show earlier" once every held row is drawn, loads the next page 250 ms after it comes into view, and `showOlderPage` grows `shown` by 150 each time. This is the first automatic loading at the top, and each page adds to the eager stack for good.
   - `WorkspaceModel+History.swift` keeps the pages in memory and merges them into `detail.items` (a filter, a sort by `(sequence, id)`, sets of ids) on the main actor on every full read of the open thread, and reads the newest page again when a turn ends or the Mac returns. Each adds a detail change, so a whole-thread projection.
   - `DenseTranscript.swift` is unchanged there, so the projection findings and both window faults still apply. Line numbers here for `TranscriptView.swift` and `WorkspaceModel.swift` shift by a few dozen.

3. **The coordinator's side of live output is also linear per chunk.** For every `tool.output_delta`, SessionService.swift (the `.toolOutputDelta` case, about :2169-2175) copies the kept text out of its dictionary, appends, and calls `text.count`, which walks every Character of up to 64,000, whatever the 250 ms flush does. Each flush then writes the whole payload to PostgreSQL and encodes it for the event. A command printing many small chunks pays this per chunk on the session actor. It is not UI work, but a plan that moves live output out of `detail` should fix both ends (send the tail or the delta; count UTF-8 bytes incrementally).
