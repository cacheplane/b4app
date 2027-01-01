# b4app: the Mac thread card, motion and animation cost

Source read at `8c32e60e` (2026-12-31). Paths are under `/Users/blove/repos/b4app/.claude/worktrees/tab-strip-followups-be7143`; short names mean `Sources/WorkspaceUI/...` (TC = `ThreadCard/`). Read-only: nothing was built or run.
Marks: **[code]** read in source, **[record]** stated by a decision or gate record, **[inferred]** my reasoning, not measured.

## 0. Summary

- Streaming tokens do not touch the card. A delta reaches only `MessageStreamStore`; `detail` is not assigned (`WorkspaceModel.swift:2806-2813`).
- Everything else (tool start/end, message start/end, turn state, a request, live Codex command output every 250 ms, each refetch) replaces `detail`, and that re-projects the **whole thread** on the main actor: once with `DenseTranscript.entries` for the transcript and, while the card holds something (a turn, a request, a problem or a send), a second time with `WorkCard.of`. In a thread at rest `WorkCard.of` returns nil before it sorts (WorkCard.swift:215-216).
- The dominant idle cost was already found and removed. SwiftUI repeating animations made the main thread draw the whole window each frame: 42.2% of a core for the *thread list* with agents at work and 24.0% for one waiting card, then 0.2% and 0.0% with Core Animation (D-419, #519).
- What is left is *transient* SwiftUI motion (0.35 s spring, 0.56 s until still, 0.5 s edge-lighting `TimelineView`), the 60 Hz reveal, and 1 Hz clocks. By D-419's own mechanism each frame of those still draws the window.
- No automated test measures the cost of any of this. The only streaming tick benchmark hosts the transcript without the card, the inset or the composer, and CI does not run it.

## 1. How it works today

### 1.1 Structure

```
ThreadDetailView (ThreadsView.swift:70)
  TranscriptView(detail, streams, card: CardTranscript)            :172-177
    ScrollView > TranscriptContent (eager VStack)                  TranscriptView.swift:208-225, 402
  .safeAreaInset(edge: .bottom) { ThreadDock.background(bg) }      :109-113
     ThreadCardView.id(thread.id)                                  :351
       ForEach(ClosingRows<WorkCard>) > CardBox
         SharedRoom > ScrollView > VStack > ForEach(ClosingRows<Row>) > CardRow
         .calloutEdge(...)
     ComposerView (.onGeometryChange -> cardRoom.measured(field:)) :352-353
  .onGeometryChange -> cardRoom.measured(column:)                  :114
```

- `WorkCard.of` (TC/WorkCard.swift:207-268) is a pure projection from `ThreadDetail` to rows. `TurnPlan.of` (TC/TurnPlan.swift:27) files work under plan steps. `TurnLine`/`StepTimes` describe an ended turn.
- `CardTranscript` (TC/CardTranscript.swift:5-46) is the small Equatable value the transcript needs from the model. Non-nil selects `.card` form, nil (iPhone, iPad, previews) `.line`.
- The card holds the latest turn while it runs, while its agents run, while its outcome is unknown, or when held: signed-out failure, or 0.5 s "settling" (WorkCard.swift:164-168, CardProblem.swift:114-116).
- `CardRoom` (TC/CardRoom.swift:23-47): half the room while working, all but 120 pt while asking; 240 pt before measurement. It takes only the column's and the field's heights, neither of which moves with the card, so **there is no layout feedback loop**. Setters are guarded against equal writes (:44-45).

### 1.2 Work per streamed token and per tick [code]

1. `applyToDetail(.messageDelta)` appends to the stream and returns (`WorkspaceModel.swift:2806-2813`). `noteRetry` writes `retrying` only if it was non-nil (:2873).
2. While paced, `DisplayTicker` (a 1/60 s `Task.sleep` loop, not a display link: `Streaming/RevealTicker.swift:27`) reveals `ceil(backlog/12)` characters, parses, sets `document`, bumps `revision` (`MessageStream.swift:102-129`, `MessageStreamStore.swift:92`).
3. Re-evaluated: the one `TranscriptRow` reading that stream, and `StreamFollower`, which calls `scrollTo("bottom")` (`TranscriptView.swift:348-357, 340-343`).
4. `TranscriptEnd` is recomputed from scroll geometry; `reachedEnd`/`release` are guarded no-ops when nothing changes (:237-245, 63-65).
5. **Card: nothing.** No body in TC reads `revision`, `document` or `composerText` while the card only shows work. The exception is a multi-select, non-secret question: `answer` reads `model.typed` -> `composerText` (CardRequestView.swift:325-329, used at :276), so that row follows typing.

### 1.3 Work per event that is not a token

`tool.started/completed`, `message.started/completed`, turn events, requests and errors do `var current = detail; ...; detail = current` (:2801-2860). Running **Codex** commands add one every 250 ms each (only `CodexEvents.swift:124-128` emits `tool.output_delta`; Claude Code and B4 do not): the coordinator folds output deltas into a `tool.started` with the entire (capped) output (`SessionService.swift:138, 2169-2186, 2338-2357`). Turn, request and thread events also schedule a refetch 200 ms later (`refetchDelay` :473; :2157, 2698, 2714), which replaces all rows (:2127-2137).

One changed `detail` then runs, on the main actor:

| Step | Where | Cost |
|---|---|---|
| Equality of old and new `detail` before notifying | installed Observation macro has `shouldNotifyObservers`; `ThreadDetail` is Equatable (:66) | up to O(content) for refetched arrays; short-circuits on shared buffers [inferred] |
| `didSet` -> `settle(from:)` | :169-171, :658 | O(turns) |
| `ThreadDetailView.body` -> `CardTranscript.init` -> `cardFacts`, `heldTurn`, `WorkCard.turn` | ThreadsView.swift:179-181 | O(turns), some item scans on failures |
| `TranscriptContent.body` -> `entries` over **all** items, then `window` keeps 150 (up to 180: it reaches back at most 30 rows for a user message, :327-339) | TranscriptView.swift:415-421; DenseTranscript.swift:214-296, 327 | filter, dictionary, sort (the input is normally already in order, which Swift's sort handles in about linear time), `Tree`, group keys, then `cardLayout` (with `settled` copies and `TurnPlan.of`) for **every** ended turn, including hidden ones |
| `runs`, `ClosingRows.kept`, diff up to about 150 rows | TranscriptView.swift:437-446 | O(rows) |
| `ThreadCardView.body` -> `folds.open` + `WorkCard.of` | ThreadCardView.swift:46-49 | only when the card is not nil: second sort and second `Tree` over all items, `Pending` sort, `heldTurn` again, `TurnPlan.of`, `Builder` |
| `CardBox` -> `card.rows` diff | :160-168 | O(card rows) |

So while a turn runs the thread is sorted and tree-built twice per evaluation, and both are proportional to the whole thread, not to the window or the live turn. "Per event" is an upper bound: SwiftUI may merge several `detail` writes made before one update [inferred]. `heldTurn` is evaluated at least three times and `WorkCard.turn` more often.

### 1.4 Extra evaluations after a change [code]

- `redraws(asTheyGo:)` writes `closed` about 0.57 s after a row leaves (ClosingRows.swift:53-59): one more `CardBox`, `ThreadCardView` or `TranscriptContent` body.
- `redraws(atEndOf: hold)` writes `holdEnded` 1.35 s after any motion-relevant change (ThreadCardView.swift:13, 78; SidebarList.swift:413-421): a full extra `WorkCard.of`, **even when the card has no buttons**.
- `CardDoingRow` can sleep for up to 1 s, then swaps its words (:303-313).
- `settling` is set at the turn's end and cleared 0.5 s later: one projection each for card and transcript, the second with the fold animation.

A plan advancing one step is therefore roughly: event + refetch (if anything differs) + `closed` + `holdEnded`.

### 1.5 Thread open

`openThread` assigns `detail`; both projections run; up to 150 rows are laid out in an eager `VStack` (D-237: 100 rows about 160 ms, 300 about 510 ms, debug build [record]); the card appears at once because of `.id(thread.id)` (ThreadsView.swift:350-351). The first card layout uses the 240 pt cap until both geometry callbacks have reported, then may re-lay out once [inferred].

## 2. SwiftUI invalidation

| Read | View | Consequence |
|---|---|---|
| `model.detail`, `usage[connection]`, `connections`, `lastError`, `lastFailure`, `failedTurnId`, `settling`, `transcriptReveal`, `ownSends` | `ThreadDetailView.body` (via `cardFacts`, WorkspaceModel+CardRequests.swift:43-53) | Any connection status change or usage reading re-runs it. `TranscriptView` is not declared `Equatable`; whether SwiftUI's own field comparison skips its body when inputs are equal is unverified |
| the same facts + `questionProgress`, `retrying`, `sendingThreadId`, `answerStates` | `ThreadCardView.body` | Full `WorkCard.of` for, say, one ticked checkbox or an unrelated connection's status (the `connections` array is observed whole) |
| `folds.open`, `folds.holds`, `folds.shown` | `TranscriptContent.body` (`unfolded(card:)` reads `holds`, :72-79) | Starting or ending a scroll-back re-projects the thread once; so does opening any row |
| `folds.holds` | `TranscriptView.body` | `TranscriptContent` gets a fresh escaping closure `lineOpened` (:213), so it cannot be compared equal [inferred] |
| `room.asking` / `working` | `ThreadCardView.body` | Composer growing a line re-runs `WorkCard.of` |
| `accessibilityReduceMotion`, `sidebarShown`, list presence | marks, edge | fine-grained |

**Identity.** Good: rows key on item ids; plan steps on text plus occurrence (`plan-<turn>-<text>#n`, TurnPlan.swift:42), so moving a step keeps its row; `doing-<parent>` keeps one row while its command changes (WorkCard.swift:58-75); the card's id is constant (`"card"`). Weak: a reworded step is a new row that closes and opens; marks are switch branches, so `StepMarkView(.working)` is destroyed when progress leaves 0 (CardMotion.swift:106-122).

**State changed while drawing.** `ClosingRows.kept`, `AnswerHoldBox.note` and `TranscriptFolds.unfolded` mutate reference state inside `body` (ClosingRows.swift:22-38, ThreadCardView.swift:18-28, TranscriptView.swift:72-79). Deliberate (so no frame shows live buttons after a move) and close to idempotent, but correctness depends on when and how often SwiftUI evaluates the body. Adding `.equatable()` or splitting these views must respect that.

**No Equatable boundaries here.** `WorkCard`, `Row`, `Step`, `CardTranscript`, `Entry` are all Equatable, yet no card or transcript row view uses `.equatable()` except `MarkdownText` and code chunks. `CardRow` takes the whole `card`, `requests`, `thread` and a closure (:254-262), so one changed row re-evaluates all of them [inferred].

**Every transcript row on the Mac carries motion machinery at rest.** `.closes(...)` + `.transition(...)` (TranscriptView.swift:441-445) = opacity, two `.animation(value:)`, a custom `Layout`, a `clipShape`, hit testing, accessibility hiding. Once per run, so up to about 180 times (more after "Show earlier"). The clip at rest is a rect outset by 40 pt (CardMotion.swift:59-62), so it cuts nothing but is still in the tree. On iPhone (`card == nil`) none of this exists (:438-439).

## 3. Animation mechanisms

| What | Mechanism | Main-thread cost |
|---|---|---|
| Working ring (1.4 s/turn), approval pulse (1.25 s), plan strip breath (0.9 s each way), capsule ring (6 s) | `LayerMotion`: one `CAShapeLayer`, infinite `CABasicAnimation` (LayerMotion.swift) | none at rest |
| Waiting card's light: 18% dip, 6 s period, starting at the next whole 6 s after 8 s, all cards in phase | `BreathingLight`: SwiftUI content in its own hosting view, CA animates the opacity (BreathingLight.swift:16-38, 61-73) | none at rest; two hosted views per lit card (spill, line) |
| Edge lighting (0.5 s), release (0.45 s), sidebar arrival laps (3.7 s) | `TimelineView(.animation)` paused when `.still` (CalloutEdge.swift:142-155, 513) | every frame while active |
| Rows and card opening/closing | `.smooth(0.35)`, `CardRevealLayout` with animatable fraction; still after 1.6x = 0.56 s | layout and draw every frame |
| Words, marks, colours | `.smooth(0.2)`; words delayed 0.1 s in the card | every frame |
| Ring to tick | `Animatable` view (CardMotion.swift:97-125) | every frame, 0.35 s |
| Clocks | `TimelineView(.periodic(by: 1))` in `ActivityClock` (TranscriptView.swift:684-697) | one update a second *per clock* |
| Row's arrival in the list | `TimelineView(.animation)` for the arrival's whole life (ArrivalTrace.swift:99) | every frame for 10 s, although nothing changes from 3.5 s (0.5 s for an arrival without laps) to 8.5 s, when the hairline's 1.5 s fade begins |

### 3.1 Why Core Animation (D-419, D-418)

D-418 first noted that SwiftUI's repeating animation "has the main thread draw the window for each frame" and used CA for the capsules. The capsules' gate record then measured 37-43% of a core with the list's marks moving, *even with the list hidden*. #519 fixed it. Records (`docs/verification/2026-12-30-the-redesigns-open-items.md`; debug build, window in front, 12 s):

- agents at work: 42.2% -> 0.2% of a core
- one waiting card: 24.0% -> 0.0%
- open thread whose own card asks: 0.0% after; same with the list hidden: 0.1%
- on the thread-card test's window: main thread busy 10.3 of every 10.6 ms before, 0.1 of 12.5 ms after. That saturation also explains why GitHub's Macs "never got steady frames" in the card tests.
- "What the window server spends on the same movement was not measured."

Implementation details worth copying: animations keep `isRemovedOnCompletion = false`; stopping freezes through `speed = 0` + `timeOffset` and resumes in place (LayerMotion.swift:57-77); `BreathingLight` reads the presentation layer's opacity before removing (:18-24); the reach is a negative-inset host frame so the accessibility frame does not grow (:11-13, 52-57); hidden or occluded windows stop it (`WindowVisibility`, CalloutEdge.swift:571-613).

### 3.2 Height changes and scroll position

- **D-397's main idea:** the dock is a `safeAreaInset`, not a sibling below. The scroll view moves the conversation with the inset in the same layout pass, "with no correction afterwards".
- Rows are measured whole and clipped, anchored to the card's bottom, so text never rewraps and buttons sit still (CardRevealLayout:74-93).
- `ClosingRows` exists because SwiftUI drops a removed view from its stack's layout at once whatever its transition.
- Transcript anchors: `.bottom` for the initial offset; for size changes `.bottom`, or `.top` while held (TranscriptView.swift:235-236). `TranscriptEnd` subtracts `contentInsets.bottom` on macOS (:122-124).
- Turn end: 0.5 s still; then the card closes, messages fold and the line opens in one change (`folds.isFolding`, :404). A reader scrolled back keeps their messages unfolded (`keeps`), and an end brought into view *by the closing card* does not count as returning (`reachedEnd`, :86-88).
- Inside the card, `Aim` re-issues `scrollTo` on every content-height change for 0.56 s so the target ends where it should (ThreadCardView.swift:143-150, 179-181).
- Known, not fixed [record]: on GitHub's Mac a reader near the end was moved by up to the new reply's height when nothing was drawn between the reply and the close (`2026-12-28-mac-thread-card-motion.md`).

## 4. Existing performance work and what the tests prove

| Item | What it established |
|---|---|
| D-237 | Eager stack over the last 150 rows, since `LazyVStack` estimates broke bottom anchoring |
| D-252 | One stream per message outside `detail`; a test asserts `entries` is not called per token (`projections(of:)`, MarkdownViewTests.swift:203-218) |
| D-255 | The clock is the only view that reads time (DenseTranscriptViewTests.swift:471-479) |
| D-292/D-294 | Code coloured once per line; streaming fences in fixed chunks |
| D-334 | iPhone 12-row pages and frame pacing. `Tests/iOSLayout/Harness/TabFrameProbe.swift`: display-link gaps, iOS harness only. Not the only such probe: `CardMotionProbe.swift` beside it does the same for the phone list's cards (see "Missed by the first pass") |
| D-366 | The Mac's list redraws on no clock |
| D-393/396/397/399 | Card, problems, motion, card for everyone |
| D-409 | `StepTimes`; bars need 440 pt, raised to 480 by D-419 |
| D-418/D-419 | Core Animation for continuous motion |

**Tests of motion**

- `SystemMotion.on()` swizzles `NSWorkspace.accessibilityDisplayShouldReduceMotion` to false and posts the change notice, since GitHub's images set Reduce Motion and SwiftUI caches the first answer. Overriding only `\._accessibilityReduceMotion` leaves transitions without movement.
- `CardMotionTests.swift` extends `ThreadCardViewTests` (397 + 757 lines). `follow` lays out, displays, and reads accessibility frames about every 8 ms (`passHalfAFrame`, a busy run loop) until 0.56 s of stillness. Assertions: monotonic path within 1 pt, more than 3 distinct positions, constant gap between conversation and card, still field. The judgement of the *path* is skipped if any gap on the way exceeds **80 ms** (`isUnseen`, :115-118); where things begin and end is still asserted. `prepareToFollow` (:227-246) first demands 300 ms of steady sampling and fails the test if 60 s pass without it.
- `LayerMotionTests` and `CalloutEdgeWindowTests` assert that a CA animation *exists* with the right key path, duration and phase, and is absent under Reduce Motion, hidden list or hidden window. They would catch a mark reverting to SwiftUI, but only for the marks they name.
- `Scripts/test-swift.sh:23-25, 38-41` gives `motion` and `movement` their own processes at width 1 on CI.

**What they do not prove.** Accessibility frames are layout positions, not drawn frames; the 80 ms escape means one that hitches on its way passes rather than fails (only a main thread that is never steady for 300 ms beforehand fails, which is what the SwiftUI ring caused on GitHub's Macs). Nothing records main-thread time, dropped frames or body counts for the card.

`StreamingTickTimingTests`: 150 rows, 66 ticks, debug: median 7.4-7.8 ms, p95 12.0-13.4 ms, worst 17.5-19.1 ms; asserts only worst < 250 ms (`2026-11-17-streaming-text-foundation.md`). It needs `B4APP_TIMING`, CI excludes it (`test-swift.sh:50` runs only the parser and colouring suites), and it hosts `TranscriptView(detail:streams:)` with **no card**, so it covers the `.line` form, without `CardReveal` wrappers, inset, marks or composer. Layout only, not display.

No `os_signpost`, `OSSignposter`, MetricKit or `_printChanges` anywhere in `Sources` or `Apps`.

## 5. Suspected hot spots and risks

Ordered by expected value. All need measuring.

1. **Double whole-thread projection per event.** Evidence: 1.3. Worst while a Codex command prints (4 Hz per command) in a long thread, concurrent with a 60 Hz reveal. Confirm: signpost `entries` and `WorkCard.of` with item counts; replay fixtures of 100, 1,000 and 5,000 items. Fixes: one shared ordered/tree index per `detail`; cache ended turns' entries (their inputs are immutable once terminal, apart from open work and background tasks); project only as many groups as the window needs. Unlike the parser and code colouring, nothing checks linearity here.
2. **Live output invalidates views that do not show it.** A 250 ms flush changes `payload.aggregatedOutput`, which neither the card's `Doing` row (command name only) nor the in-card transcript (messages only) draws. The projections still run. In the Mac's thread the output of a running command is in fact **not reachable at all**: the live turn's transcript has messages only (TurnLine.swift:176) and the card opens finished work only (`finished`, WorkCard.swift:555-557 drops `inProgress`). The iPhone and iPad (`.line` form) do draw it in an opened row. Codex only. Fix: keep live output in its own observable store, as D-252 did for text.
3. **Transient motion redraws the window.** By D-419's mechanism, 0.56 s at 60 Hz is about 34 window draws (67 at 120 Hz) per card movement. Heaviest is an approval arriving: row spring + edge `TimelineView` (0.5 s) + two `BreathingLight` hosts given a new `AnyView` root on each update (BreathingLight.swift:48-50, 100-104) while the card's height changes, so the 6 pt spill blur and its blurred mask may be remade each frame. The comment "that alone changes and the blur is not made again" (CalloutEdge.swift:354) holds for opacity, not for size. Confirm: Animation Hitches trace of `anApprovalOpensAGapUnderItsStep`.
4. **Reveal plus motion on one main thread.** Reveal ticks (7-13 ms debug) and card springs coincide whenever a tool starts or ends mid-reply. Threads with both are untested for frame time.
5. **Per-row `CardReveal` at rest.** Up to 150 custom layouts and clips for an animation that runs on one or two rows. Confirm: the tick test with `card:` set versus nil. Fix: apply only to runs that are closing or in the turn being folded, taking care that adding a modifier does not change identity.
6. **An opened plan step is unbounded.** Without a plan the card shows the latest 8 (`latest(of:)`, WorkCard.swift:493); a plan step adds `opened(work)` with no limit (:465), and so do agents (:507), in an eager `VStack` that `SharedRoom` measures at its ideal height. A step with 300 commands lays out 300 rows, and each later event re-diffs them.
7. **One clock per running item.** `ActivityClock` starts its schedule at `.now` (TranscriptView.swift:688), so N agents tick at N phases: up to N window updates a second rather than 1. Fix: align to whole seconds (`ProfileMenu.swift:448` already anchors to a fixed date).
8. **Marks do not stop for an occluded window.** `ThreadMark` checks only Reduce Motion, `animated` and `sidebarShown` (ThreadMark.swift:71-76); `calloutEdge` and capsules also check visibility. No `preferredFrameRateRange` is set anywhere, so a 12 pt arc may hold a ProMotion display at a high rate. WindowServer cost is unmeasured [inferred].
9. **`LayerMotion.show` rebuilds on every update.** It resets bounds, path and colour whenever SwiftUI updates the view, and `move` never replaces an existing animation (:58), so changing `motion` in place would keep the old one. No current caller appears to do that.
10. **Return of repeating SwiftUI motion.** `LLAStateDot` still has `repeatForever` (LLAControls.swift:199). Its three call sites pass only `.waiting`/`.unknown`, so it is dormant. No test forbids `repeatForever`, though `GlyphTests` shows the repo already uses source-scanning guards.
11. **The hold's redraw** re-runs `WorkCard.of` 1.35 s after every plan change with nothing to hold. Cheap alone; skip when no button is shown.
12. **`holders(of:)`** runs up to two full projections *per step* (WorkCard.swift:278-284) on "Show in Transcript". Rare, but O(steps x thread).
13. **The reveal ticker is not display-synchronised.** `Task.sleep(1/60)` drifts against vsync, giving uneven steps however cheap a tick is [inferred].

## 6. UI and UX behaviours

**Mac**

- One card over the field: plan steps, the command under the current one, agents each with their own. The transcript shows only messages of the live turn; an ended turn is its reply plus one line.
- A command stays up at least 1 s; words fade in, never cross-fade; no bounce, glass or morph (spec, "Motion").
- Buttons are held 1.35 s after movement (1 s + 0.35 s). Ticks and command names move nothing.
- The card scrolls to its current step unless the owner opened something; it rests on whole rows while only working.
- Edge: blue asks, red failed; restart is blue. Increase Contrast removes spill and highlight; Reduce Transparency removes the spill.
- Opening a line moves the view only as far as needed and never puts the line above the top.
- "Jump to latest" appears while held.
- Reduce Motion: zero-length place changes, fades remain, static quarter arc, no breath.
- Shared rendering: paced reveal, eager 150-row page with "Show earlier", fenced code chunked while streaming then one text, horizontal scroll in code.

**iPhone and iPad.** No card. `.line` form: an activity line above the reply with the working mark (also `LayerMotion`), a clock and Show/Hide; requests, questions and problems are docked over the field (`DockedCards`, `DockedScroll`). Transcript under a soft `safeAreaBar`; no `CardReveal`; compact pages start at 12 rows. `CalloutEdge` and `PlanStrip` are used in the list, gated by `ListPresence`.

**Small visual issues seen in code** [inferred, not viewed]

- *Ring to tick can jump.* The ring turns in Core Animation at any phase, then is replaced by a SwiftUI arc that starts at twelve o'clock (CardMotion.swift:108-118). The arc should snap back by up to one turn as a step completes. Fix: start from the presentation layer's angle.
- *Spec against build.* The spec had the card's last mark become the line's; D-397 chose a separate fade-in.
- *Arrival trace* keeps its timeline live for 10 s though its frames are identical from 3.5 s to 8.5 s; only then does the hairline fade.

## 7. Gaps, open questions, suggested measurements

- No release-build number exists for any card or tick cost; all records are debug.
- No measurement of WindowServer/GPU, of 120 Hz displays, of long threads with the card, or of reveal and card motion together.
- Unverified: whether SwiftUI skips `TranscriptView.body` when `ThreadDetailView` re-runs with equal inputs; `_printChanges()` in a debug build would answer it.
- Unverified: which Observation macro version CI uses. The installed Swift 6.3.3 plug-in contains `shouldNotifyObservers`; it expands to `lhs != rhs` for Equatable values. The comment at WorkspaceModel.swift:2811 is about saving cost, and says no test can see its early return go, which fits a setter that already drops equal values. Even then a needless assignment pays the comparison and `didSet`.
- Physical iPhone and VoiceOver by hand are listed as unchecked in the records.

Suggested instrumentation, smallest first:

1. Signposts around `entries`, `WorkCard.of`, reveal tick, and `CardMotion` intervals, with item and row counts.
2. DEBUG counters like `projections(of:)` for `WorkCard.of` and card row bodies. Deterministic, so suitable for CI: for example "a token evaluates zero cards" and "an output flush evaluates zero projections" (would fail today, by reading; nobody has run it).
3. A linearity test for both projections by the `ParserTimingTests` method (thread CPU at n and 16n), growing the text per message as well as the item count.
4. `StreamingTickTimingTests` run against `ThreadDetailView`, with card, composer and a running command.
5. A scripted idle check of process CPU over 12 s per state (working, asking, 5 agents), repeating by script what D-419 did by hand.
6. A source guard forbidding `repeatForever` and any unlisted `TimelineView(.animation)`.
7. In-app: a display-link hitch counter over card movements and streaming, iOS harness first (it already exists for tabs), then `CADisplayLink` on macOS. `CardMotionProbe` already reads presentation layers per frame and is the better model.

## 8. History

`bb574d8a` #474 card and line (D-393) -> `d04415c2` #475 requests (D-394) -> `5803cc32` #477 problems (D-396) -> `c22abe72` #479 motion (D-397; adds `ClosingRows`) -> `fd4533b2` #488 for everyone (D-399) -> `3a20fbf7` #490 visible test window -> `bce5b31b` #493 lit edge (D-403) -> `86da5ec6` #503 `SystemMotion` -> `36ca11fe` #500 step times (D-409) -> `15dda0eb` #497 motion tests in their own process -> `24200bc2` #514 -> `d6138508` #519 Core Animation (D-419).

D-395 and D-398 fall inside the requested range but concern project sync and backups, not the card.

## Verification

Second reader, 2026-12-31, against `8c32e60e` by reading only. The statements above were corrected in place where marked. `origin/main` has since moved to `6a52b291` (#531, Hub recent window), which edits `TranscriptView.swift`, `ThreadsView.swift` and `WorkspaceModel.swift` (older history pages, a history notice). Nothing in `ThreadCard/` or `Theme/` changed, but line numbers in those three files will be off there.

| # | Claim | Verdict and evidence |
|---|---|---|
| 1 | Tokens touch only the streaming row and `StreamFollower` | **Confirmed.** `applyToDetail` returns before `detail = current` (WorkspaceModel.swift:2806-2813). `apply` sends `.messageDelta` to `applyToDetail` only (its `default` case). `noteRetry` writes only if a retry was shown. Both adapters emit `messageDelta` for agent messages, not thoughts (CodexEvents.swift:119-123, ClaudeEvents.swift:600). MarkdownViewTests.swift:203-218 asserts the count for `DenseTranscript.entries` on a `TranscriptView` with **no card**: nothing asserts it for `WorkCard.of`. The follower does call `scrollTo` on every reveal |
| 2 | Every non-token event projects the thread twice | **Corrected.** Twice only while the card holds something; once in a thread at rest (`guard ... else { return nil }`, WorkCard.swift:215-216, comes before the sort). "Two full sorts" overstates it: the items are already in sequence order. Whole-thread scope before windowing is confirmed (TranscriptView.swift:415-421), and so is the absence of a linearity test |
| 3 | Live output replaces `detail` 4 times a second and nothing on the Mac draws it | **Corrected, partly stronger.** 250 ms and the `tool.started` republish are confirmed (SessionService.swift:138, 2169-2186, 2338-2357). But only Codex emits output deltas. And on the Mac no opened row shows it either, so all of that work is for nothing there |
| 4 | D-419's numbers | **Confirmed** verbatim in the gate record: 42.2 to 0.2, 24.0 to 0.0, 10.3 of 10.6 ms before and 0.1 of 12.5 after. Scope: 42.2% was the thread *list* with agents at work. The open thread's asking card has an after figure (0.0%) but no before figure. D-418's record gives 37% to 43% for the window with the marks moving, list hidden or not |
| 5 | Transient motion runs per frame; an approval arriving is heaviest | **Mechanism confirmed, ranking inferred.** The 0.5 s line-in is `everyFrame` (CalloutEdge.swift:142-155) and `updateNSView` sets a new `AnyView` root on each update. During the line-in `EdgeLight(spread:)` really changes each frame, so that host must redraw; the spill's inputs do not change except its size. The card does no arrival laps (`arrival: nil`). No measurement exists |
| 6 | The inset, whole rows and fixed caps keep the conversation steady | **Confirmed** (D-397; CardMotion.swift:65-94; ClosingRows.swift; CardRoom.swift). The residual on GitHub's Mac is quoted correctly. One path was not mentioned: the `containerSize.height` observer (TranscriptView.swift:249-256), see below |
| 7 | Every Mac transcript row carries open/close machinery | **Confirmed with a changed number.** TranscriptView.swift:437-446. It is per *run* (a line and its step rows are one), and the window can hold up to 180 rows, not 150 |
| 8 | The tick benchmark does not stand for the Mac thread | **Confirmed.** `TranscriptView(detail:streams:)`, `worst < 250 ms`, medians 7.4 to 7.8 ms, worst 17.5 to 19.1 ms, 66 ticks. CI's timing process filters `ParserTimingTests|CodeColouringTimingTests`. Its record also says the release build of that test cannot run |
| 9 | Motion tests prove geometry, not smoothness | **Confirmed, with a limit:** end points are always judged and `prepareToFollow` fails after 60 s without steady sampling. No signpost, MetricKit or `_printChanges` exists in Sources or Apps. The only display link there is `ThreadPager`'s own animation (:279, :315), not a counter |
| 10 | An opened plan step or agent is unbounded | **Confirmed.** `opened(work)` in the plan branch and in the agents loop has no limit; `latest(of:)` with 8 is used only without a plan. Plan steps themselves are unbounded too |
| 11 | Small redundant redraws | **Confirmed**: `.periodic(from: .now, by: 1)` (TranscriptView.swift:688); the hold's redraw; `ThreadMark` stops only for Reduce Motion, `animated` and a hidden list. A Core Animation mark in an occluded window costs the app's main thread nothing, so that last one matters only for the window server. The arrival trace is worse than stated: about 5 s of its 10 are identical frames |
| 12 | One dormant `repeatForever`, no guard | **Confirmed.** It is the only one in Sources, Apps or Tests; the three callers pass `.waiting` or `.unknown`. No test names it |

Also corrected: D-334's probe is not the only display-link probe.

## Missed by the first pass

### A. Each tool event is encoded and decoded again on the main actor, output and all [code; cost not measured]

The projections are not the whole price of an event. `WorkspaceUI` is main-actor by default (Package.swift:9-10), and `applyToDetail` calls `event.payload["displayItem"]?.decode(DisplayItem.self)`. `JSONValue.decode` (WorkspaceProtocol/JSONValue.swift:104-107) is a round trip: it **encodes the value to JSON with sorted keys, then decodes that JSON**. `JSONValue.init(from:)` tries null, Bool and Double before String for each value.

For a running Codex command this happens on every 250 ms flush, on an item whose `aggregatedOutput` holds up to `liveOutputLimit` = 64,000 characters (SessionService.swift:144). `flushLiveOutput` also puts the text in the event **twice**, as `item` and inside `displayItem`, so about 128,000 characters travel and are decoded per flush, up to four times a second per command. Afterwards the Observation setter compares old and new `detail`, which reaches the changed string.

The coordinator pays as well: each output delta runs `text += delta; text.count > limit; String(text.suffix(limit))` (:2174-2175). `count` walks all characters, so each delta costs O(kept output), not O(delta). That is off the app's main thread, but it sits in the actor every event goes through.

Since the Mac's thread cannot show a running command's output (claim 3), all of it buys nothing there. Options, cheapest first:
1. Publish `displayItem` only, not `item` as well, for output flushes (check the CLI and phone consumers first).
2. Give output its own small event (item id and the new tail), applied to a store outside `detail`, as D-252 did for text.
3. Decode typed payloads off the main actor, or decode `JSONValue` directly without the JSON round trip. This helps every event, requests and turns included (a request opened is decoded in `applyRequestTarget`, `Announcement.of` and `applyToDetail`: three round trips).

Measure with a signpost round `applyToDetail`, separate from the projection signposts, or fixes to the projections will be credited with the wrong share.

### B. The projection's cost grows with the amount of text, not only with the number of items [code; cost not measured]

In the card's form `cardLayout` runs for every ended turn, hidden ones included (DenseTranscript.swift:263-280, TurnLine.swift:169-196). It uses `replies(in:)` and `isOwnMessage`, and `turnLine` calls `isOwnMessage` again (TurnLine.swift:204, 235). `isOwnMessage` does `text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty` (DenseTranscript.swift:487-491), which copies the trimmed text to learn only whether it is empty. So long replies in ended, off-window turns are copied, some more than once, on each projection.

Cheap fix: test for the first non-whitespace character (`contains { !$0.isWhitespace }`), which stops at once for nearly every message. A benchmark must vary message length as well as count, or it will not see this.

### C. A running command's output cannot be seen in the Mac thread [code]

This is a UX gap, not only a waste. While a command runs, the card shows its name and clock; the step's disclosure lists finished work only (`finished` excludes `status == inProgress`), and the transcript shows messages only. The owner can read the output after the command ends, or in the Background panel once it is a background task. The iPhone, in `.line` form, can open the running step. The coordinator already sends the tail four times a second for Codex. So the choice is to show it (an opened Doing row with the last lines, in its own store) or to stop sending it into `detail`. No decision about this omission was looked for beyond D-393 and D-397.

### D. A frame probe for card motion already exists, on iOS [code]

`Tests/iOSLayout/Harness/CardMotionProbe.swift` uses a `CADisplayLink`, reads **presentation layers** (`layer.presentation() ?? layer`), and logs for each frame in which a card moved the time, the interval since the last frame and the one before, whether answers were live, and every card's top and bottom. It covers the phone's *list* cards. That is what the Mac's `CardMotionTests` lack, since they read accessibility frames. A Mac hitch counter should be ported from this rather than designed anew. Like `TabFrameProbe`, whose own comment says so, a display link measures main-thread scheduling, not GPU presentation.

### E. Open question: the viewport observer during card motion [unverified]

`TranscriptView` also watches `ScrollGeometry.containerSize.height` (TranscriptView.swift:249-256, from D-258, #239, before the inset existed). Whenever it shrinks by more than 0.5 pt and the view is not held, it sets `repinning` and queues a task that calls `scrollTo("bottom")`. D-397 says the inset needs "no correction afterwards". That holds only if `containerSize` does not include the inset's change. `TranscriptEnd` subtracting `contentInsets.bottom` from `visibleRect` suggests it does not, so the observer should fire only when the window or a notice over the transcript changes the height. If it does include it, each frame of an opening card queues a scroll. One counter in that closure during `anApprovalOpensAGapUnderItsStep` settles it.
