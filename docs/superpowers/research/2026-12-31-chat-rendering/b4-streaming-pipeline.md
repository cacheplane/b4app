# b4app streaming text pipeline: stream store, reveal, parser, block views, code colouring

Read-only research at commit 8c32e60e. Nothing was built, run or profiled. Labels: **[read]** = in the code or a record; **[infer]** = reasoned from it, mostly where SwiftUI's internals matter. Numbers come from the repo's own records unless marked "computed here" (a small arithmetic simulation of the pacing rule).

Paths: `UI/` = `Sources/WorkspaceUI/`, `SM/` = `Sources/StreamingMarkdown/`, `CH/` = `Sources/CodeHighlight/`.

---

## 1. How it works today

### 1.1 Data flow

```
AdapterEvent(message.delta)                       one per runtime delta, not coalesced
  WorkspaceModel.observe -> apply -> applyToDetail     UI/WorkspaceModel.swift:2590-2601, 2801-2814
     streams.append(delta, to: nativeItemId); return   (`detail` is NOT assigned)
  MessageStreamStore.append                            UI/Streaming/MessageStreamStore.swift:79-95
     one MessageStream per native item id, each with its own ticker
  MessageStream.append                                 UI/Streaming/MessageStream.swift:61-68
     received += delta; recount backlog in Characters; start ticker
  DisplayTicker (Task.sleep 1/60 s loop, main actor)   UI/Streaming/RevealTicker.swift:15-49
  MessageStream.tick -> reveal(upTo:)                  MessageStream.swift:102-129
     parser.push(slice); shown += slice; document = parser.document; onReveal -> store.revision += 1
  TranscriptRow.body reads streams.document(for: item) UI/TranscriptView.swift:786-795
     MarkdownText(document:, streaming:).equatable()
        MarkdownBlocksView: VStack + ForEach(blocks) { MarkdownBlockView.equatable() }   UI/Markdown/MarkdownText.swift:34-45
           InlineText (AttributedString(markdown:)) | CodeFence | MarkdownListView | MarkdownTableView | quote | rule
  StreamFollower.onChange(revision) -> proxy.scrollTo("bottom")   TranscriptView.swift:348-357, 340-343
```

Other entries **[read]**:

- `message.completed`: upserts the item, `streams.complete(id, finalText:)`, then assigns `detail`, so the transcript is regrouped (WorkspaceModel.swift:2814-2820, 2858).
- `turn.finished`, or a turn event or read with no active turn: `streams.turnFinished()` (WorkspaceModel.swift:2228, 2827, 2886).
- Another thread, no thread, a deleted thread, account change: `streams.reset()` (2120, 2884, 2955).

Codex and Claude message deltas are not coalesced anywhere before the client (CodexEvents.swift:119-123, ClaudeEvents.swift:595-600, SessionService.swift:2164-2168). The reveal tick is their only rate limiter, and only while pacing is `.paced`. Tool output is coalesced: at most one item write per 250 ms (`outputFlushDelay`, SessionService.swift:138, 2169-2184).

**This whole diagram is the Codex and Claude path only.** A B4 (Agent Protocol) reply never emits `message.delta` and never has a `MessageStream`; it arrives as whole-thread re-reads. See "Missed by the first pass", M1.

### 1.2 The stream (`MessageStream`)

- State: observed `document`, `phase`, `shown` (lines 14-17); unobserved `received`, parser, `revealed` (a UTF-8 offset), `backlogChars`, `minimumStep`.
- Tick rule (line 108): `step = min(backlog, max(minimumStep, ceil(backlog/12)))`, in Characters, so a grapheme is not cut.
- Completion (lines 70-86): final text that extends the received text is appended; a prefix of it (the phone's stale case) is ignored; anything else goes into a new parser and is shown at once. `minimumStep = ceil(backlog/9)`, so the rest drains in at most 9 ticks (150 ms nominal).
- `.immediate` pacing: Reduce Motion, or no transcript on screen (`updatePacing`, MessageStreamStore.swift:75-77). It reveals **per delta**, not per tick. The design had said "each tick reveals everything received"; D-252 records the change.

What the pacing numbers mean (computed here from the rule at an ideal 60 Hz):

| Burst (chars) | ticks to empty | seconds |
| ---: | ---: | ---: |
| 24 | 18 | 0.30 |
| 120 | 34 | 0.57 |
| 600 | 52 | 0.87 |
| 1,200 | 60 | 1.00 |
| 5,000 | 77 | 1.28 |
| 20,000 | 93 | 1.55 |

At steady rates of 300, 600 and 1,200 chars/s the standing backlog is about 44, 99 and 209 characters, i.e. about 150 to 175 ms behind. At or below 60 chars/s there is effectively none. D-252's "the backlog stays about 200 ms from empty" is right as steady-state latency, not as drain time after a burst.

### 1.3 The store (`MessageStreamStore`)

- `streams: [String: MessageStream]` is observed as one dictionary (line 14); `revision` is observed (16); `settled` and `handedOver` are unobserved caches (35, 38).
- `document(for:)` (140-153) picks: the winning stream's document; else the settled cache (keyed by item id, checked by full text equality); else the handed-over stream document if its text equals the stored text; else a **synchronous main-thread** `MarkdownParser.parse(stored)`.
- `turnFinished()` (103-110) sets every open stream to `.immediate` first, so everything is shown at once, then completes and hands over.
- `reset()` clears `settled` (112-118), so leaving a thread and coming back re-parses every drawn reply.

### 1.4 The parser

`MarkdownParser` (SM/MarkdownParser.swift): `buffer` (the unfinished line), `committed` top-level blocks, a `BlockState` (container stack plus one open leaf), and a kept `InlineProjection.Scan`.

- `push` without a newline: append to the buffer, then `advanceInlineScan` (13-19). With newlines: cut on UTF-8 `\n`, each complete line goes once through `BlockState.accept` (24-36).
- `document` (54-61): copies the state, applies the unfinished line to the copy with guesses (OpenLineProjection.swift:23-29), rebuilds the open path (`wrapping`, BlockState.swift:134-154), copies `committed` and appends the open block.
- `finish()`: flushes the buffer as a line, closes everything, stops guessing.

Costs, per push plus one read:

| Work | Cost | Where |
| --- | --- | --- |
| Completed line | read once, O(line) | BlockState.accept |
| Copy of `committed` on every read | O(top-level blocks), refcounts only | MarkdownParser.swift:56-59 |
| Open paragraph text | rebuilt O(paragraph), once in `push` and once in `document` | BlockState.swift:357-367; OpenLineProjection.swift:41, 144 |
| Inline scan | new bytes only, plus a memcmp of the old input, a copy of `decided.out` and an output string | InlineProjection.swift:73-96, 308-342 |
| Open fence read mid-line | one copy of the whole code | OpenLineProjection.swift:147-150 |
| Open table read mid-row | copy-on-write copy of the row array, in `push` and in `document` | OpenLineProjection.swift:119-120 |
| Open list or quote | copies of the child arrays along the open path | BlockState.swift:137-151 |

So the parser is linear in "lines read once", with small per-read copies proportional to the open top-level block. These are mostly memcpy and retains. The parser is unlikely to be the frame-time problem (section 3 has its numbers).

### 1.5 Identity

- Block id = path of positions: `"3"`, `"3.1.0"` (MarkdownDocument.swift:11; BlockState.swift:39, 218). It never changes once assigned. `InvarianceTests.aCommittedBlockNeverChanges` covers committed values.
- An open block may change *kind* at the same id (a table guess reverting to a paragraph). That swaps the `switch` branch in `MarkdownBlockView`, i.e. a new subtree **[infer]**.
- Table rows and cells are identified by offset (MarkdownTableView.swift:14, 20, 23), fence chunks by index (TranscriptView.swift:910). Both only append, so this is stable.

### 1.6 Block views

- Paragraph/heading/cell: `InlineText.body` runs Foundation's `AttributedString(markdown:, .inlineOnlyPreservingWhitespace)`, then `LinkPolicy.filtered` (a copy, one walk over runs), then `Text` (MarkdownText.swift:140-153; LinkPolicy.swift:14-21). Nothing is cached, by design (comment at 138). The design had asked for a cache by source text.
- Code: `CodeFence` with a reference-type `Colours` in `@State` (TranscriptView.swift:808-963). Open: 8-line `Chunk` views made once, plus one tail `Text`. The source and D-292 say the tail is "fewer than 16" lines; the loop at 867 actually bounds it at 9 (1 to 8 ended lines and the open one). Closed: one `AttributedString`, one `Text`.
- `CodeColouring.lines(of:open:)` (CH/CodeColouring.swift:41-70): a memcmp of the kept bytes, tokenizes only newly ended lines; the open line is plain; lines over 20,000 bytes stay plain.
- Table: one `Grid` in a horizontal `ScrollView`, `fixedSize` both ways (MarkdownTableView.swift:10-32).
- List: `VStack` of `HStack(.firstTextBaseline)`, with a hidden widest-number `Text` per ordered item to size the marker column (MarkdownText.swift:102-122).

### 1.7 Exactly what one tick does

1. Slice up to `step` characters; `String(slice)`; `parser.push`; `shown += slice`; `document =`; `revision += 1`. Three observed properties change. Only `document` (the row) and `revision` (the follower) normally have readers: `winningStream` short-circuits on `phase == .streaming`, so `shown` is not read while streaming (MessageStreamStore.swift:155-158).
2. `TranscriptRow.body` for the one streaming row: `document(for:)` and `isStreaming`.
3. `MarkdownText ==`: compares all blocks. Unchanged strings and arrays share storage, so this should be about O(block count) **[infer]**.
4. `MarkdownBlocksView.body`: a `ForEach` over every block of the reply; each frozen block stops at `.equatable()`.
5. The open block's body runs whole: full inline parse and text layout of the paragraph; or the fence tail; or **every row of the table**; or every item of the list down to its equatable blocks.
6. `StreamFollower` calls `proxy.scrollTo("bottom")` unless held. The size-change anchor `.defaultScrollAnchor(.bottom, for: .sizeChanges)` also acts (TranscriptView.swift:236), and two `onScrollGeometryChange` handlers evaluate (237, 249).
7. The enclosing stack is a plain `VStack` of up to 150 rows on the Mac (`DenseTranscript.page`, DenseTranscript.swift:313) or 12 on a compact page (`tabPage`, 317), so its placement is updated; sibling sizes should be cached **[infer]**.

### 1.8 Thread open

1. `thread.read` sets `detail`; `keepStreams` calls `reset()`, dropping the parse cache.
2. The transcript projects and windows the rows. Every drawn row is laid out, not lazily (D-237).
3. Per reply row: one full parse on the main thread, `AttributedString(markdown:)` per paragraph, heading and cell, full colouring and one `Text` per fence, all in the opening pass.
4. The recorded parse share is 0.115 s for 150 rows of 6 KB at `-O` (streaming foundation record, "Not verified"). Layout is much larger: D-237 measured about 160 ms for 100 rows and 510 ms for 300 (debug, before block markdown existed).

---

## 2. SwiftUI invalidation

| Reader | Observes | Invalidated by |
| --- | --- | --- |
| `TranscriptView.body` | `folds.holds/shown/kept`; on compact pages also `streams.hasReplies`, i.e. the `streams` dictionary (189-192) | hold changes, a new `detail` value; on the phone, any stream opening or closing |
| `StreamFollower` | `streams.revision` | every reveal of any stream |
| assistant `TranscriptRow` | the `streams` dictionary (through `winningStream`, when the item has a native id), then that stream's `phase`, `document` and, once complete, `shown` | its own reveals, **and any stream appearing or the turn's end** |
| `StepRowView` `.message` | same as above | same |
| `CodeFence` | its own `@State` | a changed value |

Findings:

- **A token is well isolated.** `detail` is untouched and `aTokenDoesNotRerunTheGrouping` (MarkdownViewTests.swift:159) proves the grouping does not rerun. It counts `DenseTranscript.entries` calls only. It does **not** count row or block body evaluations. The code comment at WorkspaceModel.swift:2811 says no test would notice the early return go.
- **A new message in a turn is not isolated.** `streams[id] = stream` changes the one observed dictionary, so every visible assistant row with a native id re-evaluates. Each then does a string equality and a document equality; block views are skipped. Modest, but it is O(rows) for each message.
- **The phone swaps stores under the page.** `rowStreams` returns the page's own `settledStreams` (`still`) while the live store has no replies, and the live store once it has (TranscriptView.swift:189-192; ThreadPager.swift:254-267). Each store has its own `settled` cache. Every swap gives the drawn rows a new `streams` reference, but the bulk re-parse happens **only at the first streamed reply after the thread was opened** (or after another `reset()`): then the live store's `settled` is empty, so every drawn reply is parsed again as the first token should appear. Later turns find those replies cached in both stores; a swap back parses in `still` only the replies it has not seen, normally the new one. The swap back also often does not happen at all: `turnFinished` hands over every stream of the turn, an entry leaves `handedOver` only when a row draws that item, and an ended turn's interim messages are folded and not drawn (DenseTranscript.swift:388-395), so `hasReplies` stays true until `reset()` or until the line is opened. Bounded by 12 rows (up to 14 with the reach-back) until "Show earlier" adds 150. `aPageUsesTheLiveStoreThroughTheDocumentHandoff` tests the flag with one message, not the parses. **[infer from code; not run]**
- **`streaming` is passed to every block** (MarkdownText.swift:41, 48-50) and is part of `MarkdownBlockView`'s equality, though only an open fence uses it. When a reply completes, the flag flips and every `MarkdownBlockView.body` of that reply re-evaluates in one frame, with `finish()`. That is one shallow body per block, not a re-parse: the `InlineText`, `CodeFence` (already closed) and `MarkdownTableView` values it makes are equal to the old ones and should be skipped **[infer]**. The `detail` reassignment and regroup happen at `message.completed` and again at `turn.finished`. On the Mac the card stands still for 0.5 s after the turn's end (`CardMotion.settles`; WorkspaceModel.swift:658-668), so its fold is a separate, later event.
- **`InlineText` relies on implicit equality.** It conforms to `Equatable`, but its call sites (55, 61; MarkdownTableView.swift:41) do not use `.equatable()`. The comment at 138 says the conformance keeps it from parsing again. The risk is smaller than it looks: `InlineText` has one stored property, a `String`, and no dynamic properties, so SwiftUI's ordinary comparison of a view's fields should also find an unchanged value equal, whether or not the custom conformance is used (it is inferred main-actor isolated under `InferIsolatedConformances`, Package.swift:5-12) **[infer: SwiftUI's comparison is not documented in detail]**. Nothing tests it. Where it would matter is under an open or re-evaluated parent: the cells of a streaming table, and every block when `streaming` flips. Treat it as a cheap test to write, not as a known cost.
- **Frozen siblings** are properly skipped: explicit `.equatable()` with stable ids.
- **Fence chunks** compare by `(index, generation)`, never by text (TranscriptView.swift:889-899). This is the best-behaved open block.

Layout is recomputed for the open block, the reply's `VStack`, the run's `VStack`, the transcript `VStack` and the scroll view, on each tick.

---

## 3. Existing performance work

| Record | What it did | Evidence |
| --- | --- | --- |
| D-237 | Plain stack over 150 rows; no lazy stack (its estimates broke bottom pinning) | debug: 160 ms/100 rows, 510 ms/300, 1.1 s/600, 2.5 s/1,200, 6.1 s/2,400 |
| D-252 (#230) | Append-only parser, one stream per message outside `ThreadDetail`, paced reveal, equatable blocks, settled cache | parser and tick numbers below |
| D-256 (#237) | A soft line break draws as a line break | behaviour, not speed |
| D-287 (#289) | Own line-based highlighter | streamed ratios at 16n of 21, 17 and 17 |
| D-292 (#304) | A line is coloured once, when it ends; 8-line chunks; only the tail is laid out | debug, 20 vs 320 lines at 24 chars/tick: 0.35 s vs 6.9 s (19.4x). At 160 lines, 529 s rebuilt whole every tick vs 3.3 s chunked; a late tick 1.95 s vs 6 ms |
| D-294 (#306) | Plain fences use the same chunks | chunk-count test |
| #376 | Compact pages start at 12 rows; offscreen reads bounded; work spread over successive display-link refreshes | first experiment: largest gap 460 ms at 150 rows to about 81-84 ms at 12. Middle runs: median tap to detail 550.5 to 417 ms, handoff gap up to 95.8 ms. **Final series** (Release harness, iPhone 17 Pro Simulator, 72 switches): median 364 ms, no display-link interval over 16.7 ms in 2,303 handoff and 4,247 extended intervals (docs/verification/2026-12-19-tab-frame-pacing.md) |
| D-419 | Marks that move forever go to Core Animation | working marks had used 42% of a core, one waiting card 24% |

Before the foundation, every token reassigned `ThreadDetail`, regrouped, and re-evaluated up to 150 rows (D-237, D-252).

**Timing tests**

- `ParserTimingTests` (CI, final process of Scripts/test-swift.sh:50): thread CPU time at n and 16n, five rounds, fails at 64x. Recorded debug ratios 14.9 to 20.6. At `-O`, a 100,000-character mixed reply one character per push took 0.355 s in total. At 200,000 to 400,000 characters the one-line cases grow 2.6 to 2.9x per doubling; the mixed reply's growth (2.4x per doubling) "was not traced to a cause". A likely cause **[infer]**: each `document` read copies the `committed` array (MarkdownParser.swift:56-59), so the total is reads times blocks. `t = 0.2765n + 0.0785n^2` (n in 100,000 characters) reproduces all four recorded points (0.074, 0.158, 0.355, 0.867 s). At one read per tick this is microseconds, so it is not a frame problem. An earlier trim bug had cost 2.84 s at 200,000 characters.
- `CodeColouringTimingTests` (CI, same process): same method.
- `CodeFenceTimingTests` (**not in CI**: the filter names only the two suites above): streams a fence into a hosted view.
- `StreamingTickTimingTests` (**not in CI**): one tick in a hosted 150-row transcript, debug, M1 Max: median 7.4 to 7.8 ms, p95 12.0 to 13.4 ms, worst 17.5 to 19.1 ms. Asserts only worst < 250 ms. It failed once at 478 ms with the machine's load average over 480 (2026-12-25 record).

**What the tests do not cover [read]**

- The table timing case pushes whole rows ending in a newline, so its unfinished line is always empty and the mid-row copy path is never timed. The fence-line cases do the same; the mid-line fence case runs with `reading: false`.
- The tick test's reply is 1,366 characters of tiny blocks (tables of 2 rows, a 1-line fence). It has no long paragraph, long table or long list.
- `CodeFenceTimingTests` adds the closing whole-block layout into the total and never reports it separately.
- Nothing measures **streaming** in a release build, in the running app, or on a device. Frame measurement does exist elsewhere: `Tests/iOSLayout/Harness/TabFrameProbe.swift` samples `CADisplayLink` in the Release layout harness (`LAYOUT_TAB_FRAMES=1`, `LAYOUT_TAB_LARGE=1`, manual; reports median, p95, max, intervals over 16.7 and 20 ms), but only for tab switches. The design's budget ("no frame over 16 ms from our code on the Mac") is recorded as not measured; the hill-climb rescore marks R12.1 to R12.3 (latency, unnecessary layout, memory) "Untested".
- There is no `os_signpost`, MetricKit or frame metric in `Sources` or `Apps` (grep); the display-link probes are in the test harness, by design kept out of the app (TabFrameProbe.swift:5-6). Loggers exist only outside this pipeline.

---

## 4. Suspected hot spots and risks

Ranked by my expectation of user-visible effect.

**H1. Streaming tables are redrawn whole on every tick.** `MarkdownTableView` is one block. Any new character changes `table`, so `body` rebuilds the `Grid` for all rows, copies `Array(enumerated())` for the rows and for each row, and the `Grid` must measure columns over all cells. Each cell has selectable text. There is no chunking like D-292's. Unchanged cells are probably not parsed again (their `InlineText` is equal), but all their views are made and compared and the `Grid` is placed again. Expect cost per tick proportional to cells, so quadratic over the stream **[infer; not measured]**. *Confirm:* a `CodeFenceTimingTests` twin for tables at 10 and 160 rows, 24 characters a tick, arriving mid-row; and count `InlineText.body` calls.

**H2. Long paragraphs re-parse and re-lay out whole on every tick.** Foundation's inline parse, link filter and text layout are all O(paragraph) at up to 60 Hz. D-256 makes this worse: lines separated by single newlines are one paragraph, so 120 such lines are one growing `Text`. *Confirm:* stream one 8,000-character paragraph, and 400 single-newline lines; plot tick time against length.

**H3. The settle spike.** On the last ticks and the turn's end, close together: the drain is replaced by a full reveal; `streaming` flips so all blocks of the reply re-evaluate; `finish()`; `detail` is assigned and the transcript regrouped; on the Mac the card moves. A closing fence also goes from chunks to one whole `Text`, built and laid out from scratch. Each is linear once. They do not all share a frame: `message.completed` and `turn.finished` are separate events, and the Mac's fold waits 0.5 s. Unchanged text is probably not parsed again. A dropped frame is plausible for a long reply or a long closing fence, not established. *Confirm:* log the worst tick around close and completion separately; assert block body counts at completion.

**H4. Thread open and return parse on the main thread, with no cache across switches.** `reset()` drops `settled`. The review's 0.115 s (150 rows of 6 KB, `-O`) is parse only and is listed as left open. Inline parsing and colouring come on top. *Confirm:* signposts around `document(for:)` misses, `InlineText.body` and `Colours.drawn`.

**H5. Compact pages re-parse at the first token of the first streamed reply after a thread is opened** (section 2); not on every turn. *Confirm:* assert `settledParses` across the first `append` in a page test.

**H6. The ticker is not a frame clock.** `Task.sleep(1/60)` plus work plus scheduling means the period is always longer than 16.7 ms, drifts against vsync, and sometimes gives a frame two ticks or none. It cannot use 120 Hz; nor would a display link on an iPhone by itself, since `CADisableMinimumFrameDurationOnPhone` is not in project.yml or any Info.plist (M4). The pacing constants count ticks, so a slow frame also slows the text. The record lists this as left open. Tab previews already use `CADisplayLink` (ThreadPager.swift:314-321). *Confirm:* record tick timestamps against display-link timestamps; count doubled and empty frames.

**H7. Follow work on every tick.** `scrollTo("bottom")` runs beside a size-change anchor that also pins the bottom. The design wanted the anchor alone if the scroll tests allowed; the follower was the fallback. I found no record of whether the anchor alone was enough. *Confirm:* time a tick with the follower removed and run the pinned-reader tests.

**H8. No rate cap when pacing is off.** Under Reduce Motion, or with no transcript on screen, every delta causes a push, a projection and a `revision` bump (and under Reduce Motion a scroll). Drawing coalesces per frame; parsing does not. On a phone showing the list, a hidden thread still parses each delta. *Confirm:* count reveals per second under Reduce Motion with a fast fake stream.

**H9. Occluded windows keep ticking.** `transcripts` counts `onAppear`/`onDisappear` only. Nothing in the pipeline reads `scenePhase` or window occlusion, so a covered or minimised Mac window probably still paces at 60 Hz **[infer]**. *Confirm:* CPU of a minimised window while streaming.

**H10. Long lists.** A top-level list is one open block until it ends. Item blocks are equatable, but the list's stack, its enumerated array and all marker views (including a hidden number `Text` per ordered item) are rebuilt every tick. Milder than H1.

**H11. Selectable text everywhere.** Every paragraph, heading, cell and fence has `.textSelection(.enabled)`, over 150 eagerly laid-out rows. On the Mac this may bring extra machinery per `Text` **[infer]**. *Confirm:* layout time of the same transcript with and without it.

**H12. Memory.** While a turn runs, each stream keeps `received`, `shown`, the parser and the document; `settled` keeps a text and a document per reply until the thread changes. No bound or measurement. Small in ordinary threads.

**Correctness risks near this code**

- `complete` compares UTF-8 byte by byte, and `winningStream` runs `starts(with:)` over the stored text on each evaluation of a completed row until the turn ends. Linear, but not a memcmp.
- `document(for:)` mutates caches during `body`. They are unobserved, so it is safe, but it is why `hasReplies` can go stale (H5).
- `StepRowView` hard-codes `streaming: false` (line 30). If a message inside an opened agent row ever streamed, its fence would take the whole-text path every tick. Today neither adapter streams child messages (Codex drops child deltas, CodexAgents.swift:244; Claude requires `parent == nil`, ClaudeEvents.swift:597), so this is latent only.

---

## 5. UI/UX behaviour today

**Streaming**
- Text flows at about 150 to 200 ms behind a fast stream and one character per tick when little is waiting. The 12 and 9 are "the design's first guess", never tuned on a live stream (D-252).
- When `turn.finished` follows `message.completed` closely, which I expect to be the usual case for a final reply **[infer]**, `turnFinished()` sets `.immediate` and the 150 ms drain is cut short: the tail pops in.
- Revealed text has no fade; it appears.
- Nothing half-typed flashes: list markers, breaks and closing fences are held; `**` is closed for display; `[text](` shows its text only. Tables appear at the first closed header cell. The one visible kind change is a table guess that turns back into a paragraph.
- The phone's relay gap never shows less than was shown and never replays (`revealedPrefix`).

**Scroll**
- Opens at the end; follows while the end is in view; any scroll back holds the view and shows "Jump to latest" (D-233, D-254, D-258). The pill does not say that new text has arrived.
- The follow is unanimated, so growth is a jump of one line at a time.

**Code**
- Dark card in both appearances, language label, sideways scroll, seven languages coloured. The open line is plain and colours when its newline comes. Copy appears once the fence closes or the reply ends.
- No wrap option, no line numbers, no height cap or collapse: a 500-line block takes 500 lines.

**Tables**
- Natural width with sideways scroll and no cap on cell width, so a prose cell is one very long line. Column widths move as rows stream **[infer]**.

**Selection and copy**
- Selection is per `Text`: one paragraph, one cell, one closed fence, and one chunk of an open fence (D-292). No selection across blocks.
- No Copy for a whole reply (D-252 "Not done"; the only transcript copies are code and step output).
- What a selection does when its paragraph grows under it, or when a fence closes and its chunks are replaced by one text, is untested. I expect the second to drop it **[infer]**.

**Other**
- Emphasis draws upright (no italic face). Images draw as alt text. Links open only for http, https and mailto. The user's own message is plain text.
- iPhone and iPad share these views; the differences are page size (12 rows at compact width), the store swap, and interactive keyboard dismissal.
- Reduce Motion: text appears per delta.

---

## 6. Gaps and open questions

1. **No measurement of the real app.** The first step should be signposts for tick, push, document, row body, inline parse, fence draw, settled parse and follow, plus a frame-interval sample while streaming. Everything in section 4 is ranked by reasoning.
2. **Is an unchanged `InlineText` skipped?** Probably yes (section 2). One body-count test answers it; `.equatable()` is a cheap safeguard. Do not plan around it as a known defect.
3. **Can the fence's chunk idea be generalised?** Tables (frozen rows in their own views, with fixed or remembered column widths) and long paragraphs (split at line breaks, which D-256 makes safe visually) are the two open-block kinds without it.
4. **Parsed inline text.** Should an `AttributedString` cache by source live beside the document cache, and should settled documents survive a thread switch (keyed by item id and text, with a bound)? Parsing is `Sendable` and could run off the main actor before the rows appear.
5. **Clock.** `CADisplayLink` with time-based pacing (characters per elapsed time) would remove the tick-count dependence and allow 120 Hz (on an iPhone only with the Info.plist key, M4). `RevealTicker` is already the seam.
6. **Turn-end drain.** Should `turnFinished` let the current drain end before handing over?
7. **Follow.** Is the follower still needed beside the size anchor, now that the Mac's card and field are inset in the scroll view (D-397)?
8. **Tests in CI.** `StreamingTickTimingTests` and `CodeFenceTimingTests` do not run there. Work counts (bodies, chunks, parses) would be stable on shared runners where times are not.
9. **Not found:** any trace of the running app, any device measurement, and any tuning of the pacing constants. (The mixed-reply growth at `-O` now has a likely cause, section 3.)

---

## Verification

Second reader, same commit (8c32e60e), by reading code, records and git only; nothing was built or run. "Confirmed" means the cited code or record says it, not that its effect was measured.

| # | Claim | Result | Evidence |
| --- | --- | --- | --- |
| 1 | A token does not change `ThreadDetail` or rerun the grouping; only the row and a zero-size follower read it | **Confirmed for Codex and Claude; wrong for B4** | WorkspaceModel.swift:2806-2813 returns before `detail = current` (2858). Readers of `revision`: only TranscriptView.swift:355. The row: 786-795. `apply` does nothing else for a delta but `noteRetry` and the announcement check. The follower does cause `scrollTo` and layout each tick. B4: M1 below |
| 2 | The parser is incremental and near linear, unlikely to be the frame bottleneck | **Confirmed**, and the untraced growth has a likely cause | MarkdownParser.swift:13-61, OpenLineProjection.swift:23-43. 0.355 s for 100,000 one-character pushes with 6,250 reads at `-O`. The quadratic fit is in section 3 |
| 3 | A streaming table is one view rebuilt whole each tick; mid-row path untimed | **Confirmed as code; cost still inferred** | MarkdownTableView.swift:10-32; OpenLineProjection.swift:119-120 appends to the copied `tableRows`; ParserTimingTests.swift:32-37 pushes only whole rows. Corrected: body rebuild and `Grid` placement cover all cells, but unchanged cells are probably not parsed again |
| 4 | The open paragraph is parsed by Foundation, filtered and laid out whole each tick, with no cache | **Confirmed** | MarkdownText.swift:137-152; BlockState.swift:355-367 ("Rebuilt on every read"); the design's line 167 asked for a cache by source text and D-252 records dropping it. D-256 joins lines with line breaks |
| 5 | Fences colour each line once, freeze 8-line chunks, and lay out a small tail; 529 s against 3.3 s, 1.95 s against 6 ms | **Confirmed**, tail bound corrected to at most 9 lines | CodeColouring.swift:41-70; TranscriptView.swift:861-876 (`while (chunks + 1) * 8 < ended`); D-292's "Tests" bullet; D-294. The numbers are one-off debug measurements at 160 lines |
| 6 | Completion concentrates work in a few frames, and all blocks lose equality | **Partly corrected** | The flag is in each block's equality (MarkdownText.swift:41, 48-50) and only line 70 uses it: confirmed. But the cost is one shallow body per block, `message.completed` and `turn.finished` are separate events, and the Mac's fold waits 0.5 s. A closing fence does become one new whole `Text` (TranscriptView.swift:848-852), at the fence's close, usually before the reply ends. CodeFenceTimingTests.swift:43-59 folds it into the total: confirmed |
| 7 | Settled replies are parsed synchronously in `body`, and the cache is dropped on every thread switch | **Confirmed** | MessageStreamStore.swift:112-118, 140-153; WorkspaceModel.swift:2882-2884; the 2026-11-17 record's "Left open" (0.115 s, 150 rows of 6 KB, `-O`). Exception: the iPhone's pager keeps a settled cache in each mounted page (ThreadPager.swift:254) |
| 8 | On compact pages the first token re-parses every drawn reply, and each turn's end swaps back | **Corrected** | The bulk re-parse is once per thread open, not once per turn, and the swap back is skipped after a turn with folded interim messages. Section 2 has the reasoning |
| 9 | The clock is a `Task.sleep(1/60)` loop counting ticks | **Confirmed**, with an addition | RevealTicker.swift:27, 36-41; MessageStream.swift:102-114; the record's "not frame-aligned". On an iPhone, 120 Hz also needs an Info.plist key (M4) |
| 10 | 1/12 and 9 were never tuned; `turnFinished` can cut the drain short | **Confirmed** | D-252; MessageStream.swift:84, 108; MessageStreamStore.swift:103-107. The burst table and steady lags were recomputed and match (24 to 18 ticks, 1,200 to 60, 20,000 to 93; backlog 44, 99, 209). How often the cut happens is still inferred |
| 11 | Performance is unmeasured where users feel it: no signposts, frame metrics or release timing | **Corrected** | True for streaming and for the shipped apps. But a Release display-link harness exists for tab switches, with percentiles (`TabFrameProbe`). Scripts/test-swift.sh:50 runs only the two CPU-time suites in CI: confirmed. Tick numbers (7.4 to 7.8 ms median, 17.5 to 19.1 ms worst, 1,366 characters): confirmed, and R12.1 to R12.3 are "Untested" |
| 12 | `InlineText` depends on SwiftUI honouring its `Equatable`, which decides whether cells and blocks are parsed again | **Overstated; corrected** | The call sites omit `.equatable()` and no test counts bodies: confirmed. But a view whose only field is an unchanged `String` should be skipped by the ordinary field comparison too. Low risk; test it, do not plan on it |

## Missed by the first pass

**M1. B4 (Agent Protocol) replies bypass the whole streaming pipeline.** This is the largest gap, and any plan that improves only `MessageStream` leaves B4 as it is.

- `messageDelta` is emitted in two places only: CodexEvents.swift:123 and ClaudeEvents.swift:600. Nothing in `Sources/B4Adapter`, `Sources/Coordinator/Protocol*.swift` or the projection emits one.
- What happens instead **[read]**: for each accepted frame of the runtime's event stream, `observeStagedProtocolThread` calls `recoverProtocolImage` (ProtocolRecovery.swift:348-359), which fetches the whole thread (57), re-encodes and decodes it (66-71), writes the image to PostgreSQL (126), and publishes a bare `thread.updated` (146; EventLog.swift:29-38). Frames that the fetched image already covers are then skipped (`Replay.next` returns nil when `seq <= applied`, AgentProtocolRecovery.swift:47-59), so the round trip itself limits the rate: at most one fetch at a time, each of the whole thread.
- The client answers `thread.updated` with `scheduleRefetch` (WorkspaceModel.swift:2637-2643): it waits `refetchDelay`, 200 ms (473), then does a full `thread.read` and assigns `detail` (2220-2230). One more pass follows if events came during the read. So text arrives in steps of at least 200 ms plus the read, not at a reading pace.
- Each step therefore does what D-252 removed for the others: `detail` is replaced, `DenseTranscript.entries` runs again, and the transcript's rows are re-evaluated.
- No stream exists for the item, so `document(for:)` misses the settled cache (the text changed) and **parses the whole reply on the main thread**, through `MarkdownParser.parse`, which calls `finish()`. The consequences **[infer]**: total parse work is quadratic in the reply's length; half-typed syntax is not guessed, so `**`, a half link or a table before its delimiter row can show as written while the reply grows; and `streaming` is false (TranscriptView.swift:791), so an open fence is drawn as `.whole` and laid out as one text at each step, without D-292's chunks, and already offers Copy.
- A growing item also carries `partial: true` (WorkspaceStorage/ProtocolProjection.swift:678), so the row shows the caption "Partial reply." while it streams (TranscriptView.swift:745-752, 794).
- The follower does not move the view, since `revision` does not change; the size-change anchor and `onChange(of: progress)` do that work.
- Options: feed the store from the client by comparing the new text with the last one when it only extends it (cheap; D-252 chose never to derive deltas by comparing texts, so this needs a decision), or have the coordinator emit `message.delta` from the protocol's own message frames. The first gives pacing, projection and chunks without a wire change.
- To confirm: count `settledParses` and `DenseTranscript.projections(of:)` over a fixture B4 reply read back in growing steps.

**M2. On the phone each delta runs SQLite queries under a lock.** `MirrorTransport.relayed` (MirrorTransport.swift:925-937) checks every live `message.delta` against the mirror: `store.item(threadId:nativeItemId:)?.final`. The two set lookups before it are false for a live message, so the query runs for every token. `MirrorStore.item` (537-550) is one `SELECT * FROM displayItems` (index `displayItemsByNativeId`, MirrorSchema.swift:265), a decode of the whole item when it is there, and one `SELECT status FROM turns`. It runs inside `MirrorStore.locked`, a `queue.sync` (879-882), and inside the transport's own state lock. So a token can wait behind a sync write, and other callers of the transport wait behind the token **[infer]**. This is off the reveal path, so pacing hides jitter up to the backlog, but it is per-token work the first pass did not count. An answer remembered per open item, dropped when the mirror changes, would remove it. No timing exists.

**M3. The repository already holds a lesson about per-frame SwiftUI changes.** D-419 and the comment in Theme/LayerMotion.swift say a repeating SwiftUI animation makes the main thread draw the whole window again for each frame: working marks took 42% of a core and one waiting card 24%. The reveal is also a per-frame SwiftUI change, up to 60 a second for as long as text flows. If the same mechanism applies **[infer]**, a tick has a floor cost set by the window (sidebar, card and transcript), which no improvement to the parser or the open block removes. The 7.4 to 7.8 ms debug median on a 1,366-character reply fits a fixed cost but does not prove one. Measure an almost empty tick (one character into a short paragraph) in a 1-row and a 150-row thread, in the real window, before choosing between fewer ticks (for example 30 a second, or a tick only when a word is ready) and cheaper ones.

**M4. 120 Hz on iPhone needs an Info.plist key that is missing.** `CADisableMinimumFrameDurationOnPhone` appears nowhere in project.yml, `Apps`, `Sources` or `Config`, and nothing sets `preferredFrameRateRange`. Apple requires the key before an iPhone app's display link runs above 60 Hz. Replacing `DisplayTicker` with `CADisplayLink` would therefore fix the frame alignment but not give 120 Hz there. Time-based pacing must come first, or doubling the tick rate halves the reading time (the step counts ticks).

**M5. A ready-made harness to extend.** `TabFrameProbe` with `LAYOUT_TAB_FRAMES=1` (Tests/iOSLayout/README.md, "For a manual tab timing run") already gives a Release build, a real `WorkspaceModel`, a fake relay, large threads and interval percentiles. A streaming scenario beside it (long paragraph, long table, long fence, mixed reply; Codex-style deltas and B4-style re-reads) is the shortest way to the measurement section 6 asks for. Its limits are its own: it runs on the Simulator, it measures main-thread scheduling and not GPU presentation, and it covers the phone. The Mac has no equivalent; `StreamingTickTimingTests` is debug only, because a release test bundle cannot run (2026-11-17 record).
