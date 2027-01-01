# Plan draft: reading experience and UI quality of b4app's transcript

Lens: what the owner sees and feels. Other drafts may own the pipeline and telemetry; where this one needs them it says so.

**Basis.** b4app was read at `8c32e60e`. `origin/main` is `3dd6359d`, and #531 (`6a52b291`, D-426) adds `OlderHistory` paging to `TranscriptView.swift`, so every line number there must be found again before work starts. Threadplane is cited by lesson id from `lessons.md` in this directory (F1, G8 and so on) and by pull request. b4app's own findings are cited as in `b4app-state.md`; to avoid a clash with the lessons' F1 to F18, its faults F1 to F4 are written **fault 1 to fault 4** here.

**Certainty.** Nothing was built, run or timed for this plan. [code] means read in source, [record] means a number in the repo's records, [inferred] means neither. No fault below has been reproduced.

Paths are under `Sources/WorkspaceUI/` unless they start elsewhere. TV = `TranscriptView.swift`, DT = `DenseTranscript.swift`. Effort: S is one small pull request, M one or two, L a series.

---

## 1. The judgement in short

b4app already has most of what threadplane paid to learn: a parser that only appends, a reply's text held outside the big value, paced reveal, no animated following, one activity cue, a hold that a stream cannot break, and copy only on closed fences. What is left falls in five groups:

1. **The reader can lose their place.** The hold freezes scrolling but not which rows are drawn. On the iPhone's 12-row page this is reachable in an ordinary turn (fault 1, fault 2).
2. **The way back says too little**, and VoiceOver cannot tell who is speaking.
3. **The reveal is a first guess on an uneven clock**, and the last words can pop in. B4 replies are not paced at all.
4. **Opening a thread is all or nothing.**
5. **Blocks and work rows have gaps**: one-line table cells, endless fences, plain-text diffs, no copy for a reply, two vocabularies for the same step, and a running command whose output the Mac cannot show.

No frame number exists for the shipped apps, so the first phase measures. The place faults come next because they need a failing test, not a profile.

### Order

| Phase | Ships | Depends on |
| --- | --- | --- |
| 0. See it | Counters, geometry samples, replay harness, baselines | nothing |
| 1. The reader keeps their place | Anchored window, input-based intent | 0.1 (counters) for guards only |
| 2. The way back, focus, VoiceOver | Pill states, speakers, headings, keyboard | 1 |
| 3. The reveal | Frame clock, time-based pacing, drain, B4 replies | 0.2 and 0.3 |
| 4. Opening a thread | Parallel reads, tail first, loading cue | 0.3, 1.1 |
| 5. Blocks | Tables, fences, typography, copy, diffs | 0.2; 5.1 before 5.2 |
| 6. Work rows and motion | One vocabulary, live output, bounded steps, clocks | 0.1 |

Phases 2, 5 and 6 do not depend on one another. Each phase is its own series of pull requests and leaves the app whole.

---

## Phase 0. See it before changing it

### 0.1 Count the work and the movement, in ordinary CI

- **Problem.** Only `projections(of:)` (DT:202, DEBUG), `settledParses` and `madeChunks` are counted. Nothing counts row bodies, block bodies, scroll writes, or how far a line the reader is on moved.
- **Lesson.** J-series: counts first, since they do not flake under load. Threadplane found 205 of 274 follow writes redundant only by counting them, and a 117 to 1 px follow gap (#1790) only by sampling geometry on every step.
- **Change.** Both platforms.
  - A DEBUG, unobserved `TranscriptWork` counter (row bodies, block bodies, follow calls, windows computed), written beside the existing counters.
  - In the hosted tests' `Hosted` helper (`Tests/WorkspaceUITests/DenseTranscriptViewTests.swift`), a sampler that records after each tick: the **follow gap** (points below the viewport, when following) and the **drift** of a named row in window coordinates (when held). Reading the scroll origin is not enough: when rows leave the top, the origin can stand still while the text moves.
  - Tests that pin today's counts for one tick, one message start and one turn end.
- **Success.** Deterministic numbers for a tick and an event; drift is a number, not an opinion.
- **Risk.** A counter that is observed would cause the redraws it counts. It must be `@ObservationIgnored` or static.
- **Effort** M. **Depends on** nothing.

### 0.2 A Release replay of streaming, opening and scrolling

- **Problem.** The design's budget (no frame over 16 ms from our code, in release) has never been measured. `StreamingTickTimingTests` is debug, offscreen, 150 one-line rows, and draws the `.line` form, which the Mac no longer ships since D-399. `swift test` cannot run in release [record].
- **Lesson.** J: measure the shipped build and shape, one part removed at a time. b4app's own tab-switch record (D-334, 460 ms down to 81 to 84 ms) is the method to copy.
- **Change.** Extend the harness that owns `Tests/iOSLayout/Harness/TabFrameProbe.swift` with a replay: a fixture list of (elapsed, delta) pairs through `WorkspaceModel` and the real `TranscriptView`. Add a Release Mac host for the same replay with the `.card` form (new project configuration; none exists).
  - Fixtures: prose, one long paragraph, a 200-row table, a 500-line fence, a list, a burst of 20,000 characters, an approval arriving mid-reply.
  - Three readings, reported apart: streaming and following, streaming and held, opening (selection to first settled layout, split into read, projection, parse, layout).
  - Each record carries platform, form, build, row count, Reduce Motion and display rate. Never pool them.
  - Also report *visible steps per reply* and *characters per step*: the reveal's feel in numbers.
- **Success.** One gate record, `docs/verification/YYYY-MM-DD-transcript-baseline.md`, with median, p95 and max gap for each fixture on the Mac and a Release Simulator. A physical iPhone only through TestFlight.
- **Risk.** The Mac is shared and load has distorted earlier numbers (478 ms at load average over 480), so interleave the runs and record load. A display link sees main-thread scheduling, not presentation. Run by hand, never as a CI gate.
- **Effort** L. **Depends on** nothing.

### 0.3 Signposts at the moments that already exist

- **Problem.** Delta received, first append, tick, stream complete and thread opened are each one line of code, and none is stamped (`b4-measurement.md` 1.1).
- **Change.** An `OSSignposter` in `WorkspaceUI` around `MessageStream.tick`, `entries`, `openThread` and the dock's movement. Numbers and enums only: no text, title, path or thread id. Local, nothing uploaded, so the README's "There is no telemetry" stays true.
- **Success.** An Instruments trace of 0.2 can name the phase of any long frame. Off, the cost is not visible in 0.1's counts.
- **Risk.** Small. Received is not shown: the reveal is behind on purpose, so never report pacing as latency.
- **Effort** S.

### 0.4 One question for the owner

A read-only count of sizes in the local database (items per thread, characters per reply, rows per table, lines per fence, steps per turn; no content). It decides how much of Phases 4 and 5 matters. It reads the owner's data, so it needs their yes.

---

## Phase 1. The reader keeps their place

### 1.1 Anchor the window to a row while the reader holds the view

- **Problem.**
  - *Fault 1:* `window(_:shown:)` always returns the **last** `shown` entries (DT:327-339), and `hold()` sets only `holds` (TV:58-60). Rows that arrive below push rows out at the top, so held text moves.
  - *Fault 2:* `toggle` never grows `shown` (TV:51-54), though `reveal` does. On the iPhone's 12-row page (`tabPage`, DT:317) a turn opened to 12 steps can push out the very line that was pressed. D-255 accepted this at 150 rows; D-334 then cut the page to 12.
- **Lesson.** G5, anchor the window to a row and not to a count; F4 and F5, only the reader's action moves the reader; F11, nothing above opens or closes by itself.
- **Change.** Both platforms; the iPhone gains most.
  - Pure rule in DT: `window(_:shown:from:)`. With an anchor id, the window starts there and has no upper bound; without one, it is today's rule.
  - `TranscriptFolds` keeps `anchor`, the id of the first drawn entry, taken whenever `holds` becomes true (from `hold`, `toggle` and `reveal`), and cleared on `release`. "Show earlier" and #531's older pages move it upward.
  - If the anchored entry goes (messages fold, a reload), use the nearest later entry that survives, by the stored order. That case needs its own rule and test.
  - The row view keeps drawing only what the rule gives.
- **Success.** Failing tests first:
  - pure: the 12-row window of a 12-step turn, opened, contains `steps-<turn>`;
  - hosted: `readingBackIsNotPulledToTheEndByTheStream` again with `initialRows: 12` and several arriving messages; the held row's drift is at most 0.5 pt;
  - the existing window tests (`DenseTranscriptTests.swift` 975-1032) pass unedited.
- **Risk.** The window grows for as long as the reader holds it. In a very long turn that is more rows in an eager stack; report the count in 0.1 and do not cap it silently. On release the window shrinks in one step: it must happen at the end, under the bottom anchor. `Run.id` is the first entry's id (TV:466-469), so a sliding window rebuilds the first run; anchoring stops that while held but not while following. Give the first run a stable id in the same change if 0.1 shows the rebuild.
- **Effort** M. Amends D-237, D-255 and D-334.

### 1.2 Judge "the reader went back" by input, then by geometry

- **Problem.** `TranscriptEnd.intent` calls a step reading only if the height stood still in it (TV:139-143). During a fast stream the height changes often, so a small scroll back may be followed down again [inferred, U11]. `repinning` (TV:249-256) is a flag cleared in a later task to silence geometry the app itself caused.
- **Lesson.** F3: judge by input and direction, not by distance. Threadplane still lacks a clean rule for small upward scrolls and calls that a flaw. SwiftUI's scroll phases give what a web page must guess.
- **Change.** Both platforms.
  - Feed the phase to the pure rule: `intent(from:to:phase:)`. While the reader is interacting or the view decelerates from their gesture, any upward move is reading, whatever the height did. While the phase is idle or animating, no geometry is reading, except movement at a constant height, which stays the fallback for the scroller, Page Up and VoiceOver.
  - Remove `repinning` only if the tests pass without it; otherwise keep it and say why.
- **Measure first.** Whether macOS reports phases for a wheel, a trackpad, the scroller knob and Page Up is **not known here**. Start with a hosted probe that logs phases for each; if the Mac's are incomplete, ship the phase rule on iOS and keep geometry on the Mac.
- **Success.** A hosted test with a fence growing a line per tick while wheel events of a few points arrive: the hold is set on the first. The pure tests in `TranscriptReadingTests.swift` stay.
- **Risk.** Over-eager holds would stop following without the reader meaning it. A bounce at the end must not hold. D-233 and D-254 stand as rules.
- **Effort** M. **Depends on** 0.1.

### 1.3 Following does nothing when there is nothing to do

- **Problem.** Every revision calls `proxy.scrollTo("bottom")` (TV:340-343, 348-357) while `defaultScrollAnchor(.bottom, for: .sizeChanges)` also pins (TV:236). They may do the same work twice [inferred].
- **Lesson.** F12: make following idempotent, and measure before removing a mechanism. Threadplane counted 37 `scrollTo` calls in 2.87 s, 33 of them smooth, and replaced them with one direct write (#172).
- **Change.** Skip the call when the last geometry already says `reached` with a gap under a point. Keep both mechanisms until 0.2 shows the follow gap with each alone, on both platforms and both forms.
- **Success.** Follow calls per reply fall in 0.1's count; the follow gap does not grow in `aPinnedReaderStaysAtTheEndThroughAPacedReveal`.
- **Risk.** The two mechanisms cover different cases: content that shrinks, a dock that grows (D-258). **Speculative: needs the measurement.**
- **Effort** S.

---

## Phase 2. The way back, focus and VoiceOver

### 2.1 The pill says what is below

- **Problem.** "Jump to latest" (TV:259-273) reads the same whether a turn is running, a reply has arrived, or nothing happened. D-254 left the news out on purpose.
- **Lesson.** F8: a floating control takes no layout and says if work is live. #1955 is the warning: a pill that joined the layout moved the text by 44 px.
- **Change.** Both platforms. A pure `LatestCue.of(anchorEnd:entries:running:)` with three states:

  | State | Words |
  | --- | --- |
  | Nothing new | Jump to latest |
  | A reply or a message landed after the hold began | New reply |
  | A turn is running and nothing new landed | Working below |

  No count: a number that ticks while one reads is noise, and rows are not a unit the reader knows. Reserve the widest label's width so that the pill does not resize. An approval needs no state: it is in the card or the dock already.
- **Success.** Table test for the rule; a hosted test that a change of state moves no row; the owner's word on the wording.
- **Risk.** Restlessness. If the owner prefers the plain label, keep only the VoiceOver value. It must read turn facts, never the stream's revision, or it redraws on each tick.
- **Effort** S. Amends D-254. **Depends on** 1.1, whose hold gives "since when".

### 2.2 VoiceOver: who speaks, and how to move

- **Problem.** In `TranscriptRow` (TV:738-804) the owner's message and the reply are told apart only by a bubble. No rotor, no header association in a table (`Markdown/MarkdownTableView.swift` 10-45), and "Copied" is only drawn (TV:808-963). A fence is called "swift code", which is good. Announcements (D-279) were never heard with VoiceOver running [record].
- **Lesson.** Threadplane announces only that a response is complete, never tokens. b4app does this already; keep it. What it lacks is structure.
- **Change.** Both platforms.
  - A row's accessibility label starts with "You" or the agent's name, once per message and not per paragraph.
  - A "Messages" rotor over the drawn rows, and heading traits checked on `MarkdownText`'s headings.
  - Table cells read "column, value"; the header row is a header.
  - Copy announces "Copied" through the existing `announce` seam.
  - After the pill is pressed, focus goes to the last reply, since the pill that held it is gone (F14).
- **Success.** Accessibility-tree assertions in hosted tests, then a written pass by hand with VoiceOver on the Mac and an iPhone. The record must say what was really heard.
- **Risk.** Rotor entries for rows outside the window would point at nothing: list drawn rows only. Labels must not read stream text on each tick.
- **Effort** M.

### 2.3 Move through a thread from the keyboard (Mac)

- **Problem.** There is no command for the end of the thread or the message before. `ViewMenuCommands` in `Apps/macOS/B4App/B4AppMac.swift` has only the two sides.
- **Change.** Mac. "Jump to Latest" and "Previous Message" / "Next Message" in the View menu, through a focused scene value beside `ChromeActions` (`Chrome/MacShell.swift:10`). The target is a pure function of the drawn entries. A step back sets the hold, as any reading does.
- **Success.** Pure tests for the target; a hosted test that the keyboard stays in the field.
- **Risk.** Shortcuts must not take the field's own cursor keys. Check the palette's and the system's before choosing any.
- **Effort** S. **Depends on** 1.1.

### 2.4 Hold while the reader selects text (Mac; speculative)

- **Problem.** At the end of a growing reply, following moves the text under a selection being dragged [inferred, not seen].
- **Lesson.** F5: hold while a control in the transcript is in use.
- **Change.** Only if a trial on the running app shows it: a press inside the transcript's text suspends following until release, and a non-empty selection keeps it. `watchesPagePresses` (`Theme/PagePress.swift`) already reports presses that text views take.
- **Risk.** A stray click must not stop following for good.
- **Effort** S to M. **Trial first.**

---

## Phase 3. The reveal

### 3.1 Pace by time, on the display's beat

- **Problem.** The loop is `Task.sleep(1/60)` and then the work (`Streaming/RevealTicker.swift` 27-43), so a period is 16.7 ms plus work plus timer slack. A step is `max(minimumStep, (backlog + 11) / 12)` (`Streaming/MessageStream.swift` 108): it counts **ticks**, so a slow frame slows the text just when the machine is behind. D-252 left this open.
- **Lesson.** E-series: tie drawing to frames, not to arrivals. (Threadplane's drop from 982 token events to one visible flush in #186 came mostly from identity gating and felt "jumpy", so it is no proof for frame pacing.) Pacing by elapsed time is this plan's own step.
- **Change.** Both platforms.
  - Pure rule `RevealPace.count(backlog:elapsed:)`, tuned so that at 60 Hz it equals today's steps to a character.
  - A display-link ticker behind the same `RevealTicker` seam. `ManualTicker` gains an elapsed time, so the tests stay deterministic.
  - The link pauses when nothing is owed.
  - No request for 120 Hz yet. `CADisableMinimumFrameDurationOnPhone` is absent, and twice the ticks is twice the layout; decide it from 0.2.
- **Success.** 0.2's histogram: fewer doubled and empty frames, no worse p95, the same total time per reply. Pure tests: the same text is shown for one 33 ms step as for two of 16.7 ms.
- **Risk.** On the Mac a display link belongs to a view or a screen, so the store needs it handed in. A link that never pauses is the D-419 mistake again: assert that it stops.
- **Effort** M. **Depends on** 0.2. Amends D-252.

### 3.2 The last words do not pop in

- **Problem.** `turnFinished()` makes every stream immediate (`Streaming/MessageStreamStore.swift` 103-110), which cuts short the drain that `message.completed` started (`(backlog + 8) / 9` a tick, about 150 ms). How often is not known (U4).
- **Lesson.** F13: following and drawing outlast the end of the run.
- **Change.** Both platforms. The turn's end marks streams as closing and leaves the drain to finish by its own bound; the row reads the stored text when the drain ends. On the Mac the card already stands still for 0.5 s after a turn (`settles`, `ThreadCard/CardMotion.swift`), so a 150 ms drain fits inside it.
- **Measure first.** Count from replay how often `turn.finished` comes within 150 ms of `message.completed`. If rare, leave it.
- **Success.** The largest closing step falls from the whole backlog to one paced step; `theAnswerStaysPutWhenItsTurnEnds` and `anAnswerKeepsItsRowWhenItsTurnEnds` pass.
- **Risk.** A final text that differs from the stream must still win at once. Stop must feel immediate, so a stopped turn keeps today's rule.
- **Effort** S.

### 3.3 Tune the feel with the owner

- **Problem.** The numbers 12 and 9 are "the design's first guess", never tuned live (D-252). By arithmetic, a 1,200-character burst takes about 1.0 s to show and 20,000 characters about 1.55 s.
- **Change.** Replay real rhythms (Codex's small deltas, Claude's bursts) in the harness with two or three settings side by side and let the owner choose. Judge by visible steps per reply and time behind the text.
- **Success.** The chosen numbers and the reason are in a decision.
- **Risk.** Taste. Keep one setting for both platforms unless a trial says otherwise.
- **Effort** S. **Depends on** 3.1.

### 3.4 B4 replies stream like the others

- **Problem.** B4 text arrives as whole snapshots of the partial state (`Sources/Coordinator/ProtocolRecovery.swift` 192-193, `Sources/WorkspaceStorage/ProtocolProjection.swift` 85-100: "never additive deltas") and is drawn as settled text: whole parse, whole projection, no pacing. While it runs, the row also says "Partial reply." (TV:746-751), which reads as a fault.
- **Lesson.** H7 and A-series: declare what a message is; do not infer it by comparing texts. D-252 has the same rule.
- **Change.** Both platforms.
  - UI part: say "Partial reply." only once the turn has ended or been interrupted. S.
  - Pipeline part, for the pipeline draft: the coordinator, which knows that one snapshot follows another, says so, and `MessageStreamStore` takes a snapshot kind that replaces its target. A snapshot that extends what is shown is revealed at a pace; one that differs is drawn at once.
- **Success.** `settledParses` and `projections(of:)` do not grow with the number of snapshots; the wrong note is gone while a turn runs.
- **Risk.** Agent Protocol work is moving (breaking changes from 2026-12-13); agree the contract first.
- **Effort** S, then L. **Depends on** 3.1 for the pace.

### 3.5 Reduce Motion, and windows nobody sees

- **Problem.** With Reduce Motion, or off screen, every delta parses and lays out with no cap (`MessageStreamStore.swift` 57-77, `updatePacing` 75). A minimised window keeps ticking (P15).
- **Change.** Both platforms. Join the deltas of one frame and show them whole: still no paced movement, but at most one layout a frame. Treat an occluded Mac window as off screen.
- **Success.** At most one parse per frame in a counted test with pacing off; near-zero CPU in a minimised window mid-stream.
- **Risk.** Text that must be right at once, such as a turn's end, flushes.
- **Effort** S. **Depends on** 3.1.

---

## Phase 4. Opening a thread

### 4.1 Do not wait twice

- **Problem.** The old draft is saved, then `thread.read`, then `draft.read`, one after another (`WorkspaceModel.swift` 1522-1700). The parse cache is dropped at every change (`keepStreams`, 2881), so going back to a thread pays again.
- **Change.** Both platforms. Read the thread and the draft at once. Keep the settled documents of the last few threads, keyed by item id and text, with a bound on characters.
- **Success.** 0.2's opening split for A to B to A: the read is one wait, and the second parse is nil.
- **Risk.** Fault 4: `thread.read` has no sequence, so a stale answer can overwrite newer rows. Cache **documents only**, not rows, until that is fixed in the pipeline work.
- **Effort** M.

### 4.2 The end first, then the rest

- **Problem.** On the Mac and a regular-width iPad up to 150 rows are laid out in one go. Debug figures: 160 ms for 100 rows, 510 for 300 (D-237). Release was never measured.
- **Lesson.** G8: open at the tail and grow by frames. Threadplane's start fell from 2,617 to 115 ms at 10,000 messages with windowing and other changes together, on runs that missed its own idle criteria, so it is a lead and not a forecast. b4app's pager already does it (2, 6, 10, 12 rows; D-334).
- **Change.** Mac and wide iPad. A first window of a screen and a half, grown over display refreshes to 150, using 1.1's anchor so growth above moves nothing. The next batch waits while the reader scrolls.
- **Measure first.** Only if 0.2 shows a Release open over two frames of layout.
- **Success.** Selection to first readable rows; no drift while growing; the pinned end stays pinned.
- **Risk.** "Show earlier" and #531's row must not appear for an instant during growth. A Find or a "Show in Transcript" must wait for its row.
- **Effort** M. **Depends on** 1.1 and 0.2. Amends D-237.

### 4.3 A loading cue only when there is a wait

- **Problem.** "Loading thread…" shows at once, then everything (`ThreadsView.swift` 87-88, 116-118). For a fast read that is a flash.
- **Lesson.** F17: threadplane waits 300 ms before its cue (#180).
- **Change.** Both platforms. Show the field at once, and the cue only after 300 ms.
- **Success.** Hosted test with a held read and an injected clock: nothing at 250 ms, the cue at 350.
- **Risk.** A blank page that lasts is worse than a word: 300 ms is the ceiling. VoiceOver gets the cue at the same time.
- **Effort** S.

### 4.4 Come back to where you were (owner's call)

- **Problem.** A thread always opens at its end (TV:225-226, 307-311; U3).
- **Change.** If wanted: per window and in memory, remember the anchor row of a thread that was **held** when it was left, and return to it held, with 2.1's pill to go on. A thread left at its end opens at its end. A tap on a notification always opens at the end.
- **Risk.** Someone who expects the end may miss a new reply; the pill has to carry that. A thread that needs the owner should open at the end.
- **Effort** S after 1.1 and 2.1. Not stored or synced.

---

## Phase 5. Blocks

### 5.1 Know what an open block costs

- **Problem.** An open table is rebuilt whole each tick, and `InlineText` parses its whole paragraph again (`Markdown/MarkdownText.swift` 140-153). Only a fence has a timing test. The precedent is D-292: one late tick of a whole-rebuilt fence took 1.95 s, and 6 ms once it was chunked (debug).
- **Change.** Twins of `CodeFenceTimingTests` for a paragraph, a table and a list, at n and 16n, opt-in by `B4APP_TIMING`. Add the missing entry for `CodeFenceTimingTests` to AGENTS.md.
- **Success.** A ratio for each. Near 16 is fine; near 256 needs 5.2 or a paragraph equivalent.
- **Effort** S.

### 5.2 Tables one can read

- **Problem.** The grid is `fixedSize(horizontal: true)` (`Markdown/MarkdownTableView.swift` 10-45), so a cell of prose is one very long line to scroll sideways. On a phone that hides most tables.
- **Change.** Both platforms, by numbers in one metrics type:
  - a cell is as wide as its content up to a cap, then wraps;
  - no column shrinks below its longest word up to a floor, and the block still scrolls sideways when the sum is too wide;
  - a pure `TableColumns.widths(...)` gives the widths, so the rule can be tested;
  - finished rows are `Equatable` units, so a tick redraws only the last row;
  - while streaming, a column may widen but never narrow (F9), so rows do not breathe.
- **Success.** 5.1's table ratio near 16; a test that no width falls while a table streams; the four captures of `ListSnapshotTests.markdownReply`.
- **Risk.** Widening mid-stream can rewrap earlier rows, which changes height above the end. That is fine when following; when held, 1.1 keeps the top row but not a point inside the table. Alignment and text selection must survive.
- **Effort** M. **Depends on** 5.1.

### 5.3 Long code

- **Problem.** A 500-line fence is 500 lines of thread, and there is no wrap (TV:808-963). Tool output stops at 20 lines (`StepRowView.swift` 269-363), a reply's code never does.
- **Lesson.** H9, bound the size; F11, nothing closes by itself.
- **Change.** Both platforms. A settled fence over a limit (start at 60 lines, set after 0.4) shows its first part, then "Show all N lines". Copy always takes the whole. Rules that keep it calm:
  - a fence that was watched as it streamed never folds in front of the reader; the limit applies when a thread is opened;
  - the reader's choice wins and is kept by item and block id in `TranscriptFolds`, not in `@State`, which is lost when a row is rebuilt (`StepOutputBlock` has that fault: move it too);
  - "Wrap lines", per block, is a later step and only if asked for.
- **Success.** Pure rule test; a hosted test that settling moves nothing; copy equals the source.
- **Risk.** Hiding an answer. The cut must be plain, and VoiceOver must hear "60 of 500 lines".
- **Effort** M. **Owner's call.**

### 5.4 Rhythm

- **Problem.** Every block is 12 pt apart, a heading as far from the text it heads as from the text above it, and list items and headings have no line spacing while paragraphs have 4 (`Markdown/MarkdownText.swift`). In dark, a code block has no visible box, because `codeBg` and `surface` are one colour [record, 2026-11-17].
- **Lesson.** The chat UI guide treats spacing as tokens and hierarchy by space before size.
- **Change.** Both platforms. A pure `BlockSpacing.between(_:and:)` on the existing scale: more space above a heading (24 for levels 1 and 2, 16 below that) and less under it (8); list items spaced as paragraphs are; a hairline around code in dark. A heading of level 1 is 26 pt on the Mac and 28 on the phone, large inside a reply: try 22 with the owner.
- **Success.** Before and after captures in light and dark on both platforms, at the default and one accessibility size.
- **Risk.** Spacing depends on the block above only, so an appended block never moves an earlier one. Keep that.
- **Effort** S.

### 5.5 Copy a reply

- **Problem.** There is no copy for a whole reply, and a selection cannot cross blocks (D-252, "Not done"). The transcript has no context menu.
- **Lesson.** Threadplane reserves the row and shows it on hover; it had to shrink that reserved row from 52 to 28 px (#1580), since reserved emptiness is visible.
- **Change.** Use no reserved row. "Copy Reply" (the Markdown source) and "Copy as Plain Text" in a context menu on the reply, by long press on iOS and secondary click on the Mac, plus a Copy at the end of the Mac's turn line on hover, where the arrow already appears. The same as a VoiceOver action. Not for a reply that is still arriving, as in threadplane (`tp-history-sweep.md`).
- **Success.** The pasteboard equals the stored text, byte for byte.
- **Risk.** A context menu may take over the system's text-selection menu on either platform. Try that first; if it does, keep only the turn line's button and the accessibility action.
- **Effort** S to M.

### 5.6 Diffs in colour

- **Problem.** A file change is drawn as plain text (`StepRowView.swift` 250-255), in an app whose main output is changes to code.
- **Change.** Both platforms. A pure `DiffLines` classifies added, removed, context and hunk lines; the block tints them and keeps the plus and minus, so colour is never the only sign. The 20-line limit stays.
- **Success.** Table tests on real recorded diffs from the fixtures; contrast of 4.5 to 1 in both appearances; Increase Contrast checked.
- **Risk.** A line of code that starts with "-" outside a diff: colour only items known to be file changes.
- **Effort** S.

### 5.7 Math: decide, do not build

Math is drawn as typed (D-252). Threadplane carries a renderer; b4app would need a native one or a dependency. Count, under 0.4's consent, how many replies hold `$$` or `\[`. If it is close to none, record that and stop.

---

## Phase 6. Work rows and motion

### 6.1 One vocabulary for a step

- **Problem.** The card says "Reading X" and "Editing X" (`ThreadCard/WorkCard.swift`, about 600-620), while the opened row says "Read: X" or "File change (2 files)" (DT:144-171). A step's name changes as its turn ends, and the iPhone only ever sees the second.
- **Lesson.** H10: name a call from its arguments, in one place.
- **Change.** Both platforms. One pure `StepWords.of(item)` with a tense: `doing` ("Reading Package.swift") and `done` ("Read Package.swift"). `WorkCard` and `DenseTranscript.title` both ask it. A command stays the command; an unknown tool keeps its own name (H7).
- **Success.** One table test for both tenses, replacing the rows of `theStepTitleIsTheCardsWas` that change; captures.
- **Risk.** The phone's layout tests may look for the old words. "File change (2 files)" becomes "Edited 2 files".
- **Effort** S.

### 6.2 A running command's output on the Mac (owner's call first)

- **Problem.** `finished` drops steps in progress (`WorkCard.swift` 555-557), so the Mac cannot open the command it says is running. The iPhone can. Meanwhile the output still arrives four times a second and sets `detail` again (D-278, `outputFlushDelay` 250 ms). No decision was found that chose this.
- **Change.** Let the card's command row open to its last lines, up to 8, in a box of fixed height, so arriving output moves nothing. The text comes from a small store of its own beside `MessageStreamStore`, read by that one row. The iPhone's opened step reads the same store.
- **Success.** `projections(of:)` does not rise with output; the card's height is constant while output arrives.
- **Risk.** The card may ask at the same moment: a request always wins the room (`CardHeight`). If the owner does not want it, stop sending live output into the Mac's `detail` instead; that alone removes the redraws.
- **Effort** M. The store belongs with the pipeline draft.

### 6.3 Bound what an opened step draws

- **Problem.** An opened plan step or agent draws all its work (`WorkCard.swift` about 465 and 507); only the planless card stops at 8 (`latest`, 493).
- **Lesson.** H9.
- **Change.** Mac. The latest 8 under any opened step, then "Show all N". The choice is kept by step id.
- **Success.** Hosted card with a 300-command step: rows drawn, and the time to open, before and after.
- **Risk.** A failed step further up must stay reachable; say "1 failed" on the "Show all" row.
- **Effort** S.

### 6.4 Clocks that agree

- **Problem.** Each `ActivityClock` starts its own `.periodic(from: .now, by: 1)` (TV:684-697), so two clocks on one screen tick at different moments, and each tick is a redraw of its own.
- **Change.** Both platforms. Start every schedule on the whole second. Tabular digits, if any clock lacks them.
- **Success.** One wake a second with three agents at work; `theClockCountsAndTheProjectionDoesNot` passes.
- **Risk.** The first tick comes early, so a clock may show 1s after half a second. Compute from the start time, as now.
- **Effort** S.

### 6.5 Small motion repairs (Mac)

- **Ring to tick.** The working mark turns by Core Animation, but `RingToTick` starts its arc at twelve o'clock (`ThreadCard/CardMotion.swift` 97-125), so it may jump [inferred]. Take a slow-motion capture first; if it shows, start from the layer's present angle.
- **A plan step that is reworded.** If its identity follows its words, the row closes and opens. Check with a fixture of a rewritten plan [not verified]; if so, identify by position and origin.
- **Wrappers at rest.** Every Mac run carries the folding wrapper even when nothing folds (TV:441-445). Whether that costs anything is for 0.1. **Speculative.**
- **A guard for D-419.** Endless SwiftUI animation cost 42.2% of a core before it became 0.2%, and nothing forbids it. Add a source test, like `noSymbolIsNamedOutsideGlyph`, that fails on `repeatForever` outside a short list (one dormant use, `Theme/LLAControls.swift:199`).
- **Effort** S each. The guard needs no measurement and can go first.

---

## 2. Mac, iPhone and iPad: what stays different

| Subject | Same rule | Differs on purpose |
| --- | --- | --- |
| Window and hold (1.1, 1.2) | One pure rule | 150 rows, or 12 on a compact page |
| Work in a turn | One vocabulary (6.1), one bound (6.3) | Card on the Mac (D-393), activity line on the phone and iPad |
| Way back (2.1) | The same states | The Mac also has a menu command |
| Copy (5.5) | The same text | Hover on the Mac, long press on the phone |
| Tables (5.2) | One width rule | Cap and floor per platform |
| Reveal (3.1) | One pace | Nothing, unless a trial says so |
| Text size | Blocks follow `ScaledMetric` where they do today | Dynamic Type is iOS's. The Mac follows no text-size setting: a View menu command for it is worth asking the owner about, not planning |

The iPhone's own version of the card is a later design by the owner's plan, so nothing here moves the phone towards it.

---

## 3. Not proposed, and why

- **A lazy stack or a virtual list.** `LazyVStack` opened threads partway up and lost the end (D-237), and #376's trial stalled. Threadplane's windowing solved thousands of DOM rows; b4app draws 150 at most. Reopen only if Release numbers at 150 rows miss the budget after 1.1 and 4.2.
- **Animated following.** In threadplane 33 of 37 scroll calls in 2.87 s were overlapping smooth ones, replaced by one direct write (#172); lesson F1.
- **A fade per word or a typing caret.** Threadplane removed decoration (#471). With paced text it adds a redraw per word and a second cue (F17).
- **Throttling as the first remedy.** It hides cost and adds delay. Find the redraw first (lesson E).
- **Parsing off the main thread.** The parser is near linear: 100,000 characters in 0.355 s in total with `-O` [record]. A hop adds ordering faults. The settled parse at open might justify it, but only on 0.2's evidence.
- **Removing one of the two follow mechanisms now.** They cover different cases, and nobody has measured either (1.3).
- **A count on the pill.** See 2.1.
- **Opening thoughts, output or failures by themselves.** F11 and H11: the reader's choice wins, and rows above must not move.
- **"1 failed" back on the Mac's line.** The card's design removed it on purpose.
- **Timestamps on every message, avatars, reactions, branches.** Nothing in the owner's request or in the records asks for them.
- **Uploading any performance data.** The README says there is no telemetry. It needs the owner's own decision; everything here works on the device.
- **Threadplane's web answers** (scroll-anchoring CSS, `content-visibility`, resize observers, hydration). They have no counterpart here.
- **Find in thread.** It would be useful and is missing, but it is a feature with its own design (it must search rows that are not drawn). Worth asking the owner; not hidden in a quality plan.

---

## 4. Questions for the owner

1. May a script count sizes in the local database, with no content (0.4)?
2. Should the pill say "New reply" and "Working below" (2.1; D-254 left it out)?
3. Should the Mac's card show a running command's output (6.2)?
4. Should a thread left partway open there again (4.4)?
5. Should long code fold when a thread is opened, and at how many lines (5.3)?
6. Would find in thread or a Mac text-size command be worth a design of its own?

---

## 5. Rules every item keeps

- One pure rule, tested without a view, and a view that draws it. Platforms differ by numbers.
- Tests that fail first for faults. Counts before clocks. Motion tests call `SystemMotion.on()` in a process of their own, since CI's Macs have Reduce Motion on.
- A decision file per behaviour changed, numbered when the pull request opens, amending from the new file (D-237, D-252, D-254, D-255, D-334 are the likely ones). A gate record says what was seen by hand and what was not.
- The Mac's card, its 1.35 s hold on answers, and D-397's "one sheet" are not touched by anything here except 6.2 and 6.3, which must pass `CardMotionTests` and `ThreadCardViewTests` unedited.
- `WorkspaceUI` still talks only to `WorkspaceClient`, and the parser and colourer stay Foundation-only.

## 6. If only five things are done

1. 1.1, the anchored window: a likely fault an ordinary iPhone turn can reach.
2. 0.1 and 0.2, so that the rest is judged by numbers.
3. 3.1, time-based reveal on the display's beat.
4. 2.2, VoiceOver knows who speaks.
5. 5.2, tables that wrap.
