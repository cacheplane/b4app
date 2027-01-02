# Chat transcript: defects, evidence and measurement

Design, 2026-12-31. Read against `main` at `3dd6359d`.

**Status of every claim here.** Nothing in this document was built, run or timed in b4app. Every fault is traced from code and none has been reproduced; every cost is a reading of code. The first step of each fix is therefore a failing test, and no speed is claimed anywhere.

The research behind it is in `docs/superpowers/research/2026-12-31-chat-rendering/` (24 reports: ten on threadplane's chat, five on b4app, a lesson catalogue, a state map, five drafts and two critiques).

## Intent

The owner asked to improve the chat's interface and rendering performance in b4app using what was learned building threadplane's chat (`~/repos/angular-agent-framework`), and to consider measurement and telemetry.

The research changed the shape of the request. b4app's streaming text is already built the way threadplane ended up (D-252: an append-only parser, a live reply outside the thread's main value, a paced reveal). What b4app lacks is what threadplane learned later and more painfully:

1. Faults in ordering and windowing look like rendering bugs and are found last.
2. Work that is not a token (tool events, turn ends, rereads) is where the cost hides.
3. Nothing sticks unless counted work is gated at two sizes.

So this design fixes four traced faults, adds the means to count and time the transcript's work, makes four changes that are cheap whatever the numbers say, and adds local measurement of real use. It deliberately holds back every optimisation whose need is unproven.

## Goals

- A reader who scrolled back keeps their place, and "Show" never removes the line that was pressed (A1).
- Live events never stop after a gap, and repairs do not pile up (A2).
- A late read never puts older rows over newer events (A3).
- A healthy B4 reply does not say "Partial reply." while it grows (A4).
- One counter design, a seeded workload and growth tests, so later work is gated by counts and ratios (B).
- Four cheap changes: no evidence text built for closed rows, one shared order for the transcript and the card, a reveal paced by elapsed time, a bounded cache of settled documents (C).
- Local, content-free numbers from real use, shown in Diagnostics (F).

## Non-goals

- Virtualising or windowing by measured height. D-237 chose an eager stack for recorded reasons, and threadplane's own windowing pairs met none of their stated criteria.
- Projection caches, equatable rows, off-main decoding, tail-first open, open-table and open-paragraph chunking, a display link. Each waits for a number from section B (section E lists what would start each).
- Reading polish (copy reply, diff colours, rhythm, VoiceOver speakers, file paths as links, images). Listed in section D for the owner; not designed here.
- Any upload of any number.

## Anti-goals

- Claiming a speed gain without a count or a paired Release measurement.
- A second copy of any rule. Every behaviour here is one pure rule plus a view that draws it.
- A timing gate in CI that a busy Mac can fail.
- Breaking README line 3, "There is no telemetry."

## Constraints

- AGENTS.md's module layers: `WorkspaceProtocol` and `WorkspaceClient` are Foundation-only; `WorkspaceUI` talks only to `WorkspaceClient`; only `SessionService` writes turns and items.
- Decisions are amended from a new `docs/decisions/D-NNN-<slug>.md`, numbered when the pull request opens (`Scripts/docs-index.sh --next`).
- Tests use fixtures and fake runtimes. CI gates on counts and n-against-16n CPU ratios, never wall-clock time.
- Reduce Motion, the Mac's `.card` form and the phone's `.line` form are all covered by each change.
- The owner is the only user, so wire changes may break compatibility; a hub release is still a real step and is avoided (only A4 touches a shared sync fixture).

## Approaches

Three ways of staging the work were put to the owner.

1. **Defects and evidence first (chosen).** Fix the four faults test-first with the counters alongside, then the cheap changes, then what the owner decides, then speculative work only if numbers ask for it. Chosen because the faults need no benchmark, and A2 and A3 give batching and caching a sequence they can trust.
2. **Measure first.** Build all measurement and change nothing until numbers exist. Safest against wasted work, but leaves the iPhone's window faults in place.
3. **Visible changes first.** Start with B4 streaming, live output and reading polish. Soonest to see, but built on unverified event ordering.

Within the chosen approach, two calls differ from the research's merged order, both found when the sections were re-read against current main:

- **A2 does more than the three named changes.** Atomic subscribe, early registration and coalescing remove the known source of gaps, but a gap from any other source would still not converge while a reply streams. Two small client rules close that (deliver the event that revealed the gap; hold events in their existing stream while the repair's snapshot is out).
- **A1 settles the window at release, not in `toggle`.** The drawn row count is known only after `body` has run.

## Order

Each line is one pull request unless its section says otherwise. A2 lands before A3 (both edit `observe`). B1 lands first so the faults' tests can use the generator, and F1 lands before the fixes so there are numbers from before them.

| Step | What | Section |
|---|---|---|
| 1 | Counter, seeded generator, growth tests, tick test with the card; CI keeps the timing JSON (with the narrowing of `Scripts/tests/test_ci_scope.py:324` and `if: always()`) | B (B1), C |
| 2 | Small fixes: privacy manifest, dSYMs, `repeatForever` | C |
| 3 | Broken-rule counters and the Diagnostics section, so a baseline exists before the fixes | F (F1) |
| 4 | Window rule | A1 |
| 5 | Connection: gaps and repairs | A2 |
| 6 | Reads carry their position; one merge rule | A3 |
| 7 | B4: `live`, no "Partial reply." while live | A4 (first item) |
| 8 | Signposts | B (B2) |
| 9 | Evidence text for closed rows; shared order | C (8, 9) |
| 10 | Reveal by elapsed time; unseen windows; settled documents | C (10, 11) |
| 11 | The counts for the three suspicions c1 to c3 | C |
| 12 | Stall meter, `/slow`, spans | F (F2, F3) |
| by hand | Census; Release floor trace; MetricKit trial | B (B3), F (F4) |

## Where the sections disagree, this holds

The sections below were written separately and checked separately. A reviewer read the whole as a builder would; these rulings settle what it found, and override the section text.

- **Numbering.** A section's "item N of the merged order" or "phase A/E" refers to the research's order, not the table above. B's "item 8" is C 8 (step 9). F's "phase A, item 5" is the privacy manifest (step 2).
- **"The shared counter" is two things.** `RenderWork` (B) is DEBUG-only and counts drawing work for tests. The stored fault counters (F1) count gaps, repairs and reads in use. A2's gap and repair reasons go to F1. A1's drawn row count is a new `RenderWork` kind, `rowsDrawn`.
- **How tests see a repair.** Until A2 lands, a repair shows in `ScriptedTransport.recorded` as `workspace.reconcile`; after it, as `events.snapshot`. B's tests that count repairs follow A2.
- **`staleReadsRefused` counts reads, not rows**: one for a read refused whole, and one for a read accepted in which at least one newer row was kept. It is then comparable with `readsOvertaken`. `LiveRows.adopt` reports which of the two happened.
- **An older `events.snapshot` over newer events, outside the gap repair** (wake, `removeServer`, `serverRemoved`, an unseen connection, sign-in, the phone's swiped question) is **not fixed in this series**. The open thread heals because `refreshSnapshot` rereads it; another thread whose turn ended while the snapshot was out can go on showing "running". A2's decision records this as a known limit, and A2's text that it "is F4 (A3)" is wrong. F1 gains a counter, `snapshotsOvertaken` (an event applied between a snapshot's request and its answer), to say whether it happens.
- **c1 to c3** get their own step (11). c3's count lives in B1's key-press budget: B1 records today's `diffSplits` as the baseline, and step 11 judges it against c3's threshold.
- **D.13 after A3** takes its turns and items from `upToDate(_:asked:)`, which alone calls `LiveRows.adopt`, since A3 removes `transcriptItems(of:)`. Turns are not in `LiveRows` (D-444).
- **The goal for "Show"** is A1's: the pressed line stays, except that a line more than 300 rows from the end goes behind "Show earlier" at release.
- **Decisions amended**, as the sections have it: A1 amends D-255, D-237, D-334, D-233. A2 extends D-080 and amends D-269. A3 amends D-426. A4's first item extends D-316; its second would amend D-252. C 10 and 11 amend D-252; the privacy fix amends D-051; C extends D-393 and D-419; C 9 leaves D-255 unchanged.

## Decisions the owner has to make

Nothing in the numbered steps waits on these, except where noted.

1. **Census.** May a read-only script run once over the local store, for each flavour in use? It prints counts and lengths only, but reads every message's text to measure it, and is a one-time exception to "only the coordinator opens the database". It decides whether projection or thread-open matters more. (B, item 6)
2. **B4 replies with the paced reveal** (D.13). This needs a narrow exception to D-252's rule that text is never derived by comparing texts: a declared snapshot is appended when the old text is a verified prefix, and restarts otherwise. Without it A4 still removes the wrong note, but B4 text keeps arriving in steps. (A4, second item)
3. **Live command output in the Mac card.** D-278 decided a running Codex command shows its output as it prints; since D-393 the Mac card shows none, and no decision records that. Either show it through a client-only store outside `detail`, or stop sending it into `detail`. Not designed here until answered.
4. **Numbers on in every flavour**, hosted included? Proposed yes, since nothing is sent. (F)
5. **README line 3**: leave as is (proposed), or add "Performance numbers stay on your device". (F)
6. **`/slow`** as the name of "that felt slow", and whether the Mac wants a shortcut. (F)
7. **MetricKit trial** on the owner's Mac and iPhone for a week, with one deliberate hang on each. (F4)
8. **Debug symbols kept** under `~/.b4app/symbols`: default the newest five per flavour, about 195 MB each. (C)
9. **A jump that cannot reach its step** ("Show in Transcript" when the history is still on the Mac): a visible notice, or VoiceOver only (default). (A1)
10. **When the hand-run Release trace may take the screen.** (B, item 7)

## Calls made in writing this, for the owner to check

- The held window is capped at 300 rows. A choice, not a measurement. (A1)
- The settled-document cache is bounded at 2 MB. A guess. (C)
- The counter (`RenderWork`) is DEBUG-only; Release carries only section F's fault counters. This settles the drafts' disagreement in favour of keeping `Equatable` views free of environment reads. (B)
- The census is a hand-run script, not an `agent-workspace doctor` flag. (B)
- The rulings under "Where the sections disagree" are mine: the stale snapshot outside a repair is recorded as a limit and counted, not fixed; the fault counters land before the fixes; `staleReadsRefused` counts reads.
- "Skip the follow when already at the end", an event gate with replay, a whole-model reducer, an output-append wire, a HUD and a phone report over the relay are dropped, for the reasons in `critique-feasibility.md`.

## D. Held for the owner, not designed

Independent of each other; each would get its own short design: live command output (decision 3); VoiceOver saying who speaks; copy a whole reply; diffs in colour (D-287 deferred it); spacing and the dark code box (`0x161617` on `0x161617`); one vocabulary for steps between card and line (amends D-255); a bound on opened steps; file paths in replies as links; local images; a mark on a reply cut off by a lost link; long-code folding (conflicts with D-236); states on the end button (D-254); returning to a kept place.

## E. Only if section B shows the cost

Each needs a number that starts it and a number below which it is dropped; the builder of B1 records the baseline that sets them.

| Work | Started by |
|---|---|
| Kept instances on reread, stable closures, per-turn projector, equatable rows (in that order, stopping when the budget is met) | `entries` or `WorkCard.of` growing worse than linearly, or a per-event count budget exceeded in a thread of the census's 95th-percentile size |
| Off-main decode and parse; tail-first open | thread-open span (F3) dominated by decode, parse or layout in Release |
| Open table and open paragraph chunking | growth tests for an open block at n and 16n, and the census showing such blocks occur |
| Display link | elapsed-time pacing (C 10a) still uneven in a Release trace |
| Burst batching | a rate sweep showing a tick over budget at a rate agents reach |
| Width change, composer measuring, file-change re-split | the counts in section C (c1 to c3) |

---

## A1. The row window under a reader

Paths: `TV` = `Sources/WorkspaceUI/TranscriptView.swift`, `DT` = `Sources/WorkspaceUI/DenseTranscript.swift`. Lines are at `3dd6359d`. Both faults are **traced, not reproduced**: the first step of each is a failing test.

#### Problem

A thread draws its latest `folds.shown` rows: 150 (DT:313), or 12 on an iPhone tab (DT:317, `Tabs/ThreadPager.swift:266`). `DenseTranscript.window` (DT:327-338) always counts from the end.

- **F1, rows slide away under a reader.** `hold()` (TV:66-68) stops the scrolling, not the window. Once the thread is longer than the window, a row that arrives below removes one at the top (unless the look-back to a user's message keeps the start for a moment). The size anchor is then `.top` (TV:259), so the text being read should jump.
- **F2, "Show" can remove its own line.** `toggle` (TV:59-62) never grows `shown`; `reveal` does (TV:50-54). Opened steps are rows. On an iPhone, a 12-step turn pushes out its own line, with "Hide" on it. D-255 deferred this when the window was 150 rows. D-334 made it 12.
- **The first run changes identity.** `Run.id` is its first drawn entry's id (TV:501-504). When the cut is inside an opened turn, each arrival gives that run a new id. SwiftUI rebuilds it and loses row state such as "Show all" (`StepRowView.swift:272`).
- **A jump fails silently.** `reveal` (TV:338-352) waits one `Task.yield()`, then calls `scrollTo`. Nothing says whether the row was there, and two quick requests both run.

#531 added a second caller, `showOlderPage` (TV:36-40, used at TV:469). It must follow the same rule.

#### Design: one rule, two extents (Mac and iPhone)

**The pure rule**, in `DenseTranscript`, replaces `window(_:shown:)`:

```swift
enum Extent { case latest(Int); case held(Place) }
struct Place: Equatable {
  var first: String          // the first row drawn when the hold began
  var rows: Set<String>      // every row drawn then
  var earlier = 0            // rows asked for above it since
}
struct Window { var hidden: Int; var entries: [Entry]; var later = 0; var firstRun: String? = nil }
static func window(_ entries: [Entry], _ extent: Extent) -> Window
```

- `.latest(n)` is today's rule, unchanged, with its look-back to a user's message. Keep `window(_:shown:)` as a one-line wrapper so the present tests stay as they are. They compare whole `Window`s (`DenseTranscriptTests.swift:1002`), so the new fields keep their defaults when nothing is cut.
- `.held(place)`:
  - **Start:** the first entry whose id is in `place.rows`, less `place.earlier`. If `earlier` is above 0, or `first` itself has gone (its turn folded), apply the same look-back. Take its reach from `place.rows.count` (at most `page`, a fifth), since few rows may be left.
  - **End:** the last entry whose id is in `place.rows`, plus at most `heldLimit` more. `later` counts the rows left out below.
  - **No row survives** (another thread, a reload): `.latest(shown)`.
- `firstRun` is nil when the first drawn entry begins its run. When the cut is inside a run, it is the id of that *uncut* run. Extract the "joins" test from `runs` (DT:888-907) and walk back with it. `Run` stores its id: `firstRun`, if there is one, for the first run; its first entry's id otherwise. This keeps the identity while following too.

**`TranscriptFolds` holds the state.** `holds` becomes `place != nil`, so there is one fact, not two.

| Call | Effect |
|---|---|
| `draw(entries)` | Asked by `TranscriptContent.window` in `body` when `previewLimit` is nil. Returns the window and notes its ids and `later` in an `@ObservationIgnored` property. |
| `hold()`, `toggle(id)` | If not held, `place` is taken from the noted window (no rows noted: no hold). If held, `place` stays, with one exception: a `toggle` while `earlier > 0` first takes a new `place` from the noted window, with `earlier = 0`. `earlier` is a count, so rows opened between it and `first` would otherwise move the start. |
| `showEarlier(keeping:)` | Holds as above, then `earlier += page`, `shown += page`, `kept = first`. |
| `showOlderPage(keeping:)` | Held: exactly `showEarlier`. Not held: `shown += page`, no hold (as today). |
| `reveal(_:in:)` | Grows `shown` as today, then takes a new `place` from that `.latest(shown)` window. |
| `reachedEnd` | If `later > 0`, adds the noted ids to `place.rows` and stays held: the next rows appear below. Otherwise as today (TV:94-96). |
| `release()` | Not held: nothing, as today (or the look-back's extra rows would raise `shown` at each send). Held: `shown = max(shown, min(noted row count, heldLimit))`, then `place = nil`, `kept = nil`. |
| `reset()` | Clears `place` directly and sets `shown = initialRows`. It must not call `release()`, which would grow `shown`. |

**Gap 1: the opened line must outlive the hold.** If the anchor alone kept it, reaching the end would release, the window would go back to 12 rows, and the line would vanish again. So `release()` turns what is drawn into the new count. This is `toggle`'s persistent growth, settled when the count is next read. `toggle` therefore needs no entries and no second projection. Usually the rows drawn do not change at release; the look-back may add a few above. Closing a turn before release gives its rows back.

**Gap 2: the first row's id is known only in `body`.** Writing observed state there is not allowed. The note is unobserved, and is read later, from a press or the geometry closure. `TranscriptFolds.unfolded(card:)` (TV:75-87) already works this way. Nothing drawn depends on the note, so it needs no redraw.

**The cap: `heldLimit = 2 * page` (300 rows).** It does two things:

1. While held, at most 300 rows are drawn below the last row the reader had. Later ones wait for the reader to reach the end of what is drawn, or for "Jump to latest". The start never moves to make room, since that is the fault itself.
2. At release, a hold leaves at most 300 rows drawn, unless "Show earlier" or `reveal` asked for more.

300 is a choice, not a measurement. D-237 recorded about 510 ms to lay out 300 rows in a debug build; it gives no release or device figure. What remains of D-255's deferral: a line more than 300 rows from the end goes behind "Show earlier" once the reader returns to the end.

#### Design: a jump has an outcome (F15)

- `DenseTranscript.reveal` (DT:950-982) returns nil for two cases: no such item (DT:953), and work the Mac's card holds (DT:967). Return `enum Destination { case row(Reveal), card, missing }`. Tests that unwrap the optional change with it (`DenseTranscriptTests.swift:111-154`, `TurnLineTests.swift:277`).
- `TranscriptView` keeps one jump task in `@State`. A new request, "Jump to latest", a send or another thread cancels it.
- After the yield, ask the note whether the row is drawn. If so, `scrollTo` and report `.shown`. If not, yield again, up to a small fixed number of turns, then report `.notDrawn`.
- `enum RevealOutcome { case shown, inCard, missing, notDrawn, superseded }` goes back through a `revealed: (TranscriptReveal, RevealOutcome) -> Void` closure. Both callers pass it (`ThreadsView.swift:183`, `ThreadPager.swift:264`). The model ignores an outcome whose `serial` is not the newest.
- `.shown` means the row was drawn and the scroll was asked for. SwiftUI does not confirm a scroll, so do not claim more.
- For `.missing` and `.notDrawn` the model calls `announce` (`WorkspaceModel.swift:796`). A visible notice is the owner's question below. `.inCard` is not a failure: `ThreadCardView.swift:85-88` answers it.

This can be a second commit in the same pull request.

#### Tests to write first

**Pure**, in `Tests/WorkspaceUITests/DenseTranscriptTests.swift`, "the window of latest rows" (line 975), using its `rows(_:usersAt:)`, `user`, `command`, `message` and `numbered`. Write 1 and 2 first against today's `window(_:shown: folds.shown)`: both fail on their assertions. Then move them to `folds.draw(_:)`, called before and after each step, since `toggle` leaves `shown` alone until release. 3 to 7 need the new API.

1. `anOpenedTurnKeepsItsLineOnATab`: `TranscriptFolds(initialRows: tabPage)` and one ended 12-step turn. After `toggle("t1")` the window contains `steps-t1`. It still does after `release()`.
2. `rowsArrivingBelowAReaderRemoveNone`: hold, append 20 rows; the first id is the same and `later` is 0.
3. `aHeldWindowWhoseFirstRowFoldedBeginsAtTheNextThatIsLeft`: also check that the turn's line is drawn when it is within the look-back.
4. `aHeldWindowStopsAtItsLimitAndGoesOnFromThere`: 1,000 arrivals leave 700 in `later`; `reachedEnd` keeps the hold and draws 300 more.
5. `earlierRowsAndAnOlderPageMoveAHeldWindowAlike`: the same start from both calls. Then open a turn among those earlier rows: the first row stays.
6. `aReleaseKeepsWhatIsDrawnUpToTheLimit`, and `reset` returns to 12.
7. `theFirstRunKeepsItsIdAsTheCutMovesThroughIt`, beside `runsKeepALineAndItsRowsTogether` (`StepRowTests.swift:273`).

**Hosted**, in `TranscriptScrollTests` (`DenseTranscriptViewTests.swift:573`). Give `Hosted.init` (line 705) an `initialRows:` parameter.

8. `readingBackOnATabKeepsTheRowBeingReadInPlace`, beside `readingBackIsNotPulledToTheEndByTheStream` (line 1368). Use 12 rows with replies tall enough to scroll. Let several messages arrive in the running turn, then end it. Compare **the frame of one row of an earlier, ended turn** through `frames(_:)`, within 0.5 pt, after the arrivals and again after the end. The first comparison is the one that should fail today: the end folds the new messages and can bring the rows back. The present test compares only the scroll origin, over 39 rows that are all drawn, so it cannot see F1.
9. `jumpToLatestAfterMoreThanTheLimitArrivedEndsAtTheEnd`, and the same for a send. This guards the new release; it is not a fault today.
10. `theNewestOfTwoRevealsWins`: outcomes `.superseded`, then `.shown`. `Host` and `HostView` (lines 659 and 684) need a `reveal` and the closure.

The hosted suite runs on the Mac with the shared `TranscriptView`. The iPhone's scroll view needs a by-hand check in the Simulator. Do not call it tested otherwise.

#### Decisions

One new decision; take its number when the pull request opens.

- **Amends D-255:** the deferred item "A window cut inside an opened turn or agent is accepted".
- **Amends D-237:** the window is the latest rows only while following. A hold can leave the count above one page.
- **Amends D-334:** the twelve rows are where a tab starts, and a hold can raise them.
- **Amends D-233:** reaching the end of the drawn rows releases the hold only when nothing is left out below.
- **D-426 stands.** Only what `showOlderPage` does with a page changes, not how history is read.

The plain eager stack and the scroll anchors stay.

#### What could regress, and its guard

- **A release that changes the rows** (over 300 drawn, or rows waiting below) in the same update as `scrollTo("bottom")`. TV:253-255 warns that such a scroll reads the old layout. Test 9 decides. If it fails, scroll on the next main-actor turn, as `repinning` does (TV:274-278).
- **`onChange(of: folds.shown)` (TV:298-300)** scrolls to `kept`. `release()` now changes `shown`, so `kept` must be cleared with it. Guard: `aLongThreadDrawsItsLatestPageAndShowsEarlierInPlace` (line 1334), extended to scroll back to the end.
- **An older page now lands outside a held window** until `showOlderPage` runs, so "Show earlier" can briefly replace `OlderHistoryRow`. Its `load()` must still call `show()` after its task is cancelled. Guards: `reachingTheTopAsksForOneOlderPageAndKeepsTheReadersPlace` (882) and `aTranscriptTooShortToScrollAsksUntilItFills` (900).
- **Opening in place:** `openingATurnLeavesItsLineWhereItWas` (913), `openingAStepLeavesItsRowWhereItWas` (936), `showingAllOfAnOutputHoldsTheView` (971).
- **The Mac's folding turn.** `reachedEnd` must keep its `keeps` test (D-397). At that release rows fold while the count grows, so earlier rows can enter above. Guard: `CardMotionTests`; add one case over 150 rows.
- **iPhone tabs:** `testLargeTabOpensAtLatestAndCanShowEarlier` (`Tests/iOSLayout/UITests/TabStripTests.swift:96`).
- **Cost.** A tab can keep up to 300 rows laid out until the thread is left, or more after "Show earlier", as today. Report the drawn row count through the shared counter design (item 6 of the merged order).

#### Left to the builder

- Names, and whether `Place` and `window` move to their own file beside `DenseTranscript`.
- How many turns a jump waits before `.notDrawn`.
- Whether a revealed row taller than the view should show its top (today `.center`).

#### Not covered

A hold keeps the distance from the content's top. If rows *above* the reader but inside the window change height, the text still moves: a rewrap when a column's width changes, rotation, a text-size change, or a turn above folding on the iPhone. This needs a row-and-offset correction, and measuring first.

#### Owner's question

When "Show in Transcript" cannot reach its step (for example, its history is still on the Mac), should the screen say so? Until answered: VoiceOver announces it, and nothing visible changes.

---

## A2. Connection: event gaps (F3)

Lines are from main `3dd6359d`. `WM` is `Sources/WorkspaceUI/WorkspaceModel.swift`, `WC` is `Sources/WorkspaceClient/WorkspaceClient.swift`. **Everything here is traced, not reproduced.** Nobody has counted a gap in real use.

One pull request, both platforms, no view changes.

### The problem

Every event has a sequence number. A client that sees a number skipped has a gap: it missed something and must read a fresh snapshot (spec, line 308).

1. **The coordinator can open a gap at connect (Mac).** `SocketServer.serve` reads `eventLog.sequence` for the hello (`Sources/Coordinator/SocketServer.swift:153`), awaits the write (157), then subscribes (158). An event published in between is never sent.
2. **An early gap is reported to nobody.** `connect()` subscribes to events before the first snapshot (WM:959), but `observe` registers for `desync()` after it (WM:2621).
3. **After a gap, live events stop.** `EventCursor.advance` leaves the cursor still (`EventCursor.swift:30`), and the client drops the event and signals (WC:232-233). Every later event is then a gap too.
4. **Repairs pile up.** The desync stream is unbounded (WC:175-181). Each signal runs a whole `reconcileAfter` (WM:2622-2624): snapshot, open thread, `workspace.reconcile`, open thread again (WM:2384-2394).
5. **A repair may not end the gap.** The coordinator reads sequence S before its rows (`Router.swift:324-330`). The model then awaits servers, settings and environments before `resetCursor(S)` (WM:1270-1279). Events that arrive meanwhile are dropped, so the next one is a gap again.

After the hello, the Mac's events pass through one unbounded stream and one ordered socket. One other source of gaps was found: a line that does not decode is dropped silently (WC:214), for example an event kind this build does not know (`EventKind` has no fallback, `Events.swift:4`).

**iPhone.** `MirrorTransport` numbers, sends and answers under one lock (`MirrorTransport.swift:72-74`, `1097-1107`), so problem 1 cannot happen. A gap needs a line that fails to encode (1105) or decode. The client and model are shared, so problems 2 to 5 apply there too, except that the phone refuses `workspace.reconcile` (`MirrorTransport.swift:157`).

### Correction to the research

The feasibility critique asks for three changes: atomic subscribe, early registration, coalesced repairs. They are right but **not enough**. They remove the known source and the pile-up, but not problem 5. If a gap starts any other way during a streaming reply, each repair is followed by another until the stream pauses. Moving `resetCursor` earlier only narrows the window, because S is read before the snapshot's rows and its reply.

Steps 3 and 5 below close it without a new buffer.

### Design

#### 1. Subscribe and sequence in one actor turn

`Sources/Coordinator/EventLog.swift:40`. Replace `subscribe()`; do not keep both:

```swift
public struct EventSubscription: Sendable {
  public let sequence: Int                       // the last event published before `events` began
  public let events: AsyncStream<EventEnvelope>  // begins at sequence + 1
}
public func subscribe() -> EventSubscription
```

It is public, as `EventLog` is. The method must not suspend. `serve` calls it first, builds the hello from its `sequence`, writes the hello, then starts the task group. Events published during the write wait in the stream. `HubSync.swift:377` and `HubLink.swift:190` take `.events`; so do the tests in `HubPullTests` and `HubLinkRelayTests`.

#### 2. Register for desync before the first snapshot

In `connect()`, call `client.desync()` beside `client.events()` (WM:959) and pass the stream to `observe`. A gap seen before S costs one needless repair. Accept that; it is rare and harmless.

#### 3. A gap moves the client on

In `WorkspaceClient.handle` (WC:232), on `.gap`: signal the desync, reset the cursor to this event, and deliver the event. One hole then gives one signal, and live events go on.

`EventCursor` does not change: it reports, and the client decides. Leave `.epochChanged` alone; one connection has one epoch.

`RecordingSession` stays safe. Its own `RecordingBuffer` cursor throws on a gap (`RecordingSession.swift:41-43`), and the desync signal still invalidates the recording.

#### 4. One repair running, at most one waiting

Create the desync stream with `bufferingPolicy: .bufferingNewest(1)`. `observe` already takes signals one at a time. Together these are the whole rule: signals during a repair become one more repair.

The repair is a new `repairAfterGap()`, not `reconcileAfter("reconnect")`. It clears `briefFailures`, runs `refreshSnapshot`, and calls `refreshBriefs()`. `refreshSnapshot` already rereads the open thread (WM:1284).

It does not send `workspace.reconcile`. A gap means this viewer missed lines, not that the coordinator lost track of a runtime. That call may take up to 120 seconds (WM:2392) and would block the waiting repair. `reconcileAfter` stays for wake (`B4AppMac.swift:140`); correct its comment, which also names the link coming back.

**A failed repair must be tried again.** Today the next dropped event signals again. After step 3 nothing would. If the snapshot request throws, wait by `reconnectDelays` on the model's clock and retry. Stop when it succeeds, when the client is replaced, or when `showsStore` is false.

#### 5. Hold events while the repair's snapshot is out

`refreshSnapshot` assigns `threads` and `activeTurns` outright (WM:1246, 1261). With step 3, a turn's end could be applied and then undone by an older snapshot. No later signal would correct it.

`connect()` already solves this: events wait in their `AsyncStream` until the snapshot is in. Do the same here:

- `repairAfterGap` sets the hold on the main actor **before** it sends the request.
- `observe`'s loop waits on the hold before each `apply`.
- The hold ends once the snapshot's lists and presence are applied, before `server.list` is awaited (between WM:1269 and 1270). It also ends on every early return and error, and during a retry's wait.
- The held events are then applied in order, **all of them**, including those at or before S. Thread and turn rows are whole values, so the last one wins. Text deltas are not in the snapshot, so skipping them would lose words.
- **The repair must not move the cursor to S.** The coordinator writes events and responses from two tasks (`SocketServer.swift:166-182`), so a response can overtake events at or before S. With the reset at WM:1279, those late events would be dropped as duplicates. An older held event would then have the last word: a turn could stay "running". After step 3 the cursor follows the stream by itself, so no reset is needed. In `refreshSnapshot`, reset only while `link != .ready` or when the snapshot's epoch differs from the cursor's.

An event applied before the hold was published before S was read, so the snapshot covers it.

Only the repair holds. Wake and other callers of `refreshSnapshot` still apply events while their request is out; the comment at WM:1212-1218 and `aSnapshotDoesNotUndoLaterPresence` depend on it.

### Why no buffer and no replay gate

- The queue exists already: the client's event stream. Step 5 pauses its reader for one request. A second buffer needs its own bound, overflow rule and drain order.
- Replay cannot repair the phone. `MirrorTransport` keeps no events and answers `events.replay` with an empty list (`MirrorTransport.swift:505-514`).
- Replay cannot repair an undecodable line on the Mac: the same line would come back.
- A snapshot is needed anyway when the 1,000-event buffer has rolled over (`EventLog.swift:51-56`). One repair path is easier to trust than two.

### Tests to write first

None has been run. "Fails today" is a reading of the code.

**Coordinator**, `EventLogTests` (`Tests/CoordinatorTests/CoordinatorTests.swift:349`)
- `aSubscriptionBeginsRightAfterItsSequence`: publish from another task while subscribing many times; each stream's first event is `sequence + 1`. It does not compile until the method exists.

**Socket**, a new suite using `SocketServer.start(socketPath:eventLog:plainDispatch:…)` as `SocketServerShutdownTests` does
- `theFirstEventFollowsTheHello`: while a task publishes, connect repeatedly with raw `UnixSocketTransport`; the first event after each hello is `hello.sequence + 1`. This is a race, so it may pass by luck today. The atomic method is the guarantee; the test guards the wiring.

**Client**, beside `deliversOrderedEventsAndSignalsDesyncOnGap` (`Tests/WorkspaceClientTests/ClientTests.swift:182`), with `FakeTransport` and `Delivered`
- `eventsAfterAGapAreDelivered`: send 1, 3, 4, 5; all four arrive, with one desync. Fails today: only 1 arrives.
- `signalsNobodyHasTakenBecomeOne`: send 1, 3, 5, 7 before reading the desync stream, then `transport.close()` (not `client.close()`, which can finish the streams before the lines are read); it yields once. Fails today: three.

**Model**, new `Tests/WorkspaceUITests/EventGapTests.swift` beside `LinkReconnectTests`. Add one method to `ScriptedTransport` (`AttentionModelTests.swift:141`): `lose(_ count: Int = 1)`, which raises `sequence` and sends nothing. Hold and release snapshots with `script(.eventsSnapshot, [.hold])` and `release`. Copy the snapshot builder in `HostPresenceTests.swift:252`, with the sequence, threads and active turns as parameters.

1. `aGapWhileEventsKeepComingIsRepairedOnce`. Connect. Hold the next snapshot. `lose()`, then emit `t1` titled "one" (sequence 2). When the request is held, emit `t1` titled "two" (3). Release a snapshot at 2 that holds "one" and an unseen thread `t2`. Expect "two" and `t2`. Emit one more event, wait for it, then expect two snapshot calls in all: connect and one repair. Fails today: sequence 3 is dropped and asks for another snapshot.
2. `aTurnsEndDuringTheRepairStands`. As above, with `turn.finished` arriving while the snapshot is out and the snapshot still listing the turn as active. The turn stays ended. It guards step 5: today it may pass, because the dropped event asks for a second snapshot.
3. `aGapBeforeTheFirstSnapshotIsRepaired`. Hold connect's own snapshot, lose one, emit one, release a snapshot at 0. Expect a second snapshot call. Fails today: nobody is registered.
4. `gapsDuringARepairMakeOneMore`. Two more gaps while a repair is held give three snapshot calls in all. Today: four.
5. `aRepairThatFailsIsTriedAgain`, with `TestClock`. Events emitted during the wait are applied. Fails today: nothing waits to retry.
6. `aGapAsksForNoReconcile`: `calls(.workspaceReconcile)` is empty. Fails today.
7. `anEventTheSnapshotOvertookIsStillApplied`. While the repair is held, emit the turn as running (3). Release a snapshot at 4 with no active turn. Wait for the repair's `usage.read`, which follows the reset (WM:1291), then emit `turn.finished` (4). The turn ends. It guards the cursor rule in step 5, not a fault of today.

All assert counts and state, never time.

### Decisions

Record one new decision. It:
- extends **D-080** (events subscribed before the first snapshot; the cursor never moves back within an epoch) to desync registration, to what a gap does, and to a snapshot on a ready link leaving the cursor alone;
- notes that **D-034** is untouched: wake still reconciles;
- amends **D-269**, which lists "the app's reconnect after a gap" among what runs `reconcileAll`: a gap no longer sends `workspace.reconcile`.

D-185, D-189 and D-265 are not amended. The spec's rule stands: a gap still requires a fresh snapshot.

### What could regress

| Risk | Guard |
| --- | --- |
| An event applied twice or out of order | `aSnapshotOlderThanDeliveredEventsKeepsTheCursor` (`ClientTests.swift:203`) and model tests 1 and 2 |
| Presence undone by a snapshot | `aSnapshotDoesNotUndoLaterPresence` (`HostPresenceTests.swift:249`) |
| Reconnect after a restart | `LinkReconnectTests` |
| Wake's reconcile | `OwnSendTests.swift:61` covers only the reread; no model test checks that wake sends `workspace.reconcile`. Add that check |
| A partial recording accepted | `rejectsGapEpochAndAccountChanges` (`RecordingSessionTests.swift:19`, the buffer only); add a gap case for the whole session |
| Socket shutdown, now that `serve` subscribes earlier | `SocketServerShutdownTests` |
| A hold that never ends, freezing the window | Model test 5; release in a `defer` as well |
| `account.changed` waiting behind the hold | `readsSentForTheOldAccountAreDropped` (`SignInTests.swift:318`) covers a plain refresh only. Add one: a sign-out during a held repair leaves no threads once the hold ends |

If the coordinator does not answer, live events pause for up to the 15-second request timeout. Today they would be dropped.

### Known limits

- Text deltas lost in the gap leave a hole in the streaming reply. `message.completed` replaces it with the final text (WM:2847-2848).
- `loadDetail` can still put an older read over newer events. That is F4 (A3), as is the same hazard in the other `refreshSnapshot` callers. If A3 makes `apply` take the envelope, land this first; both edit `observe`.
- While connecting, `resetCursor(S)` can still mark an event on its way as a duplicate. The snapshot covers its rows, and `observe` would skip it anyway (WM:2626). Leave it.
- `agent-workspace` `send` reads `events()` and not `desync()` (`ConversationCommands.swift:398`). After step 3 it goes on past a gap, where today it prints nothing more and waits for its timeout.

### Left to the builder

- The hold's form (a task handle or a small waiter), and how `refreshSnapshot` reports that its lists are in.
- How many rounds the two race tests run.
- Passing the desync reason, now discarded at WM:2623, to the shared counter design (gaps and repairs). Do not add a separate counter here.

### Questions for the owner

None.

---

## A3. Reads that carry their place in the event stream (F4)

Lines are from main `3dd6359d`. `WM` is `Sources/WorkspaceUI/WorkspaceModel.swift`, `WM+H` is `WorkspaceModel+History.swift` beside it, `MT` is `Sources/WorkspaceMirror/MirrorTransport.swift`, `SS` is `Sources/Coordinator/SessionService.swift`. **Everything here is traced, not reproduced.**

One pull request, both platforms, no view changes. Land it after A2: both edit `observe`.

### The problem

1. **An old read replaces newer rows.** `ThreadRead.Result` has no place in the event stream (`Sources/WorkspaceProtocol/Commands.swift:541-551`). Three paths assign its turns and items outright: `loadDetail` (WM:1688-1695), `reconcileThread` (WM:1805-1809) and `refetch` (WM:2247-2257). If the read was taken before `tool.completed` and lands after it, the tool goes back to running. Message and tool events schedule no refetch (WM:2744-2745), so this can last until the turn ends.
2. **Events during an open are lost.** `selectedThreadId` moves first (WM:1560). `loadDetail` then awaits the read and the draft (WM:1644, 1664-1666). Until `detail` is set, `applyToDetail` drops the new thread's rows (WM:2832).
3. **The reverse also happens.** A read can land before older events are applied. Those events then put older rows over it.
4. **`activeTurns` has the same fault.** It is set from the read's turns (WM:1702-1703, 1811, 2260).
5. **#531 has a second, partial rule.** On the phone, `shown(_:under:)` (WM+H:57-61) lets a live item win over a page unless `unfinishedItems` holds it. It ignores when the page was asked for. An unfinished item heard again after the request loses to the page's older copy.

Requests (`projectRequests`, WM:2751) and background tasks (`BackgroundTaskMerge.folded`) have their own guards. Leave them alone.

### Design

#### 1. The read says where it stands

In `Sources/WorkspaceProtocol/Events.swift`:

```swift
public struct EventPosition: Codable, Sendable, Equatable {
  public var epoch: String
  public var sequence: Int
}
```

Add `position: EventPosition?` to `ThreadRead.Result`. Decode it if present, encode it if present. `thread.reconcile` shares the type and gets it too. Do not call it `sequence`: `DisplayItem.sequence` is a row's order in the thread.

**The contract:** the rows hold at least everything that events up to `position` said. They may hold more. So the position is taken *before* the rows.

**Mac.** Sample it as the first line of `readResult` (SS:896-903), not at the start of `threadRead`, which may first reconcile and publish. The contract holds because `SessionService` writes a row before it publishes its event (for example SS:2348-2350).

Do not `await eventLog.sequence` there. `publish` can wait on the hub pull's lock while it holds the `EventLog` actor (SS:2702-2706), and opening a thread would then wait too. Give `EventLog` a `nonisolated var position`, backed by a `Mutex` that `publish` sets. `readResult` stays synchronous.

**iPhone.** `MirrorTransport` uses its own epoch and sequence, never the Mac's:

| Read | Where to stamp |
| --- | --- |
| `thread.read` (MT:530-545) | `state.sequence`, under the lock already held |
| `peekThread` (MT:298-308) | in the `withLock` that copies the overlay, before the store reads |
| `prepareThread` (MT:276-293) | inside the activation closure's lock, onto the prepared read; `takePreparation` has just proved the rows unchanged |

The overlay keeps the contract for turns and finished items: `relayed` stores a row before it emits the event (MT:1027-1028), and `publish` runs after the store has the synced rows. An item only begun is an exception; see Known limits.

One small fix belongs here. When a start arrives after a completion, `relayed` keeps the completion but still emits the start (MT:997-1001, 1028). The new rule would trust that newer event. Store the overlay and return without emitting it.

#### 2. One pure merge rule

New file `Sources/WorkspaceUI/LiveRows.swift`: a `nonisolated` struct, Foundation and `WorkspaceProtocol` only. It holds, for the selected thread, each item and turn heard by event, with the event's sequence and, for items, whether its end was heard. `WorkspaceModel` keeps one, `@ObservationIgnored`, and starts it afresh where `unfinishedItems` is cleared today (WM:430), and whenever a new client says hello (WM:956). A new stream numbers from its own start, so an old E or R must never meet a new one.

**A read at R against an event at E**
- E > R: the event's row stands, even if the read lacks it.
- E ≤ R: the read's row stands.
- A row the read lacks, with no event after R, goes. Rows the history merge removed (D-031) must not linger.
- A read older than the last one taken for this thread changes no turns, items or history state.
- An event at or before the last read taken does not write its row into `detail`. On a thread that is not `local` it is still recorded, for the page rule.

**A page asked for at A against a live item heard at E**
- The live item stands if its end was heard, or if E > A.
- Otherwise the page's copy stands.

This is today's page rule plus "or E > A", with one more change: an item known only from a read now gives way to a page (below). It replaces `unfinishedItems`, `noteUnfinished` and the `copies` comparison in `hold` (WM+H:237-239).

**Two details**
- An event marked `unfinished: true` (MT:1047-1058) restates an old row after a gap. It replaces the row and clears "ended", but keeps the earlier E (0 if there is none).
- When `history` is not `local`, the read's items are only what was heard live (`Commands.swift:548-550`), so the read is not whole. Keep its heard items for the page rule. Treat a read item with no event as heard at 0 and not ended: today it beats a page, but nobody knows whether it ended, and the page was read from the Mac. When `history` is `local`, forget everything at or before R; this bounds the memory. Turns are always whole.

It needs three operations: `hear` a row (false when a read covers it), `adopt` a read (nil when it is an older one), and lay items `over` pages.

Keep today's orders: items by `(sequence, id)`, turns as the read gives them, with later ones placed by `createdAt`.

#### 3. Wiring the model

- **Know the place.** `observe` passes `envelope.sequence` with the event (WM:2625-2628) and keeps it as `appliedSequence`. Set that and the stream's epoch from the hello (WM:956), not from `covered`: on a reconnect `refreshSnapshot` rereads the open thread (WM:1284) before `observe` begins. Give `apply` an optional second parameter, `sequence: Int? = nil`. Without one the row is always written, and is heard at `appliedSequence`; the dozens of test calls then compile and behave as now. Do not default it to `appliedSequence` itself: that equals the last read's R, so the rule would drop the row.
- **Hear before the guard.** Record the selected thread's rows at the top of `apply`, before `activeTurns` is set (WM:2716-2722) and before `applyToDetail` returns for a missing detail (WM:2832). This fixes problem 2.
- **Skip only the row write** when `hear` returns false, and for a turn the change to `activeTurns`, which the read has already set. Stream completion, announcements, `turnFinished()` and clearing `stopStates` still run: they are not in the read.
- **All three paths use `adopt`,** for the selected thread, after their last `await` (in `loadDetail`, after the draft). Set `activeTurns` and call `keepStreams` with the merged turns. Keep `predatesRunningTurn`; it still covers a turn known only from a snapshot.
- **A read with no position** uses `appliedSequence` as it was when the request was sent. Everything applied before the request was already stored, so this is a safe lower bound. It covers an older coordinator and scripted test reads. The same holds if the read's epoch is not the stream's.
- **Pages always use that lower bound.** A page comes from the Mac's database, whose sequence means nothing on the phone. Take A once, in `startHistory` before its task starts (WM+H:164-177), and store it with each item in `LoadedHistory`.
- **Peeks do not merge.** Neighbour details have their own order (`showNeighbour`).
- `transcriptItems(of:)` goes away; `patchItems` stays for `hold`. Correct the comment at WM:2749-2750.

A2's held events may arrive after a read that covers them. The rule handles that, and their text still streams.

#### 4. What crosses which wire

| Wire | Change |
| --- | --- |
| Mac app and CLI to coordinator (local socket) | One optional field. No protocol bump. `thread show --json` prints it. |
| Phone model to `MirrorTransport` | The same field, inside the process |
| Relay and hub | **None.** `thread.read` is not a `RelayMethod`. `ThreadHistoryPage` and `ThreadHistoryChunk` do not change. |
| `Tests/Fixtures/sync/*.json`, `Hub/` | **None.** Only `thread.history` is there (`relay.json:60`). |

### Tests to write first

None has been run. "Fails today" is a reading of the code.

**The first test**, beside `olderPendingReadCannotRestoreSettledRequest` (`Tests/WorkspaceUITests/RequestAnswerTests.swift:335`), with the same three paths and `ScriptedTransport`'s `.hold` and `release`:

`aReadFromBeforeAnEventDoesNotUndoIt(path:)`. Open with a running tool and turn. Hold the read. `emit` `tool.completed` and `turn.finished` and wait until they show. Release the old rows. The tool and turn stay ended and `activeTurns` stays empty. It needs no new API and fails today on all three paths. Use `transport.emit`, not `model.apply`: only `emit` gives a sequence. Set `refetchDelay` back to an hour once the read is held, or the follow-up refetch hides the fault.

**Then, on the model**
- `anEventDuringTheOpenIsShown`, beside `staleInitialReadStillBuildsDetailWithoutSettledCard` (`RequestAnswerTests.swift:376`): answer the read, hold the draft, emit `tool.completed`, then a `thread.updated` with a new title. Wait for the title in `threads`, release. Fails today.
- `aReadThatCoversAnEventIsNotUndoneByIt`: a read at position 2 (epoch `scripted-epoch`) lands, then event 1 arrives with an older row. This and the next need the new field, so they do not compile today.
- `anOlderReadAfterANewerOneChangesNothing`.
- `aRowTheReadNoLongerHasGoes`. A guard; it passes today.
- `aReconnectStartsTheNumbersAgain`, beside `LinkReconnectTests`: apply several events, reconnect to a second `ScriptedTransport`, then emit its event 1. (Both use one epoch name, so the reset must follow the hello, not a change of epoch.) The row shows. A guard against old numbers.

**Pure**, new `Tests/WorkspaceUITests/LiveRowsTests.swift`: each line of the rule, and a seeded property test. A small store writes versions and publishes; reads are taken at random and delivered late. The shown row is never older than the last version published at or before the newest event applied or read taken, and the end equals the store. Do not assert that a row never goes back: a read may show a write before its event, and an earlier event may follow.

**Phone pages**, `Tests/WorkspaceUITests/MirrorModelTests.swift`, with `loadedOlder()` and `Older.request()`: `anItemHeardDuringAPageReadStands`. Drop and return the Mac, take the request, deliver `message.started` and wait for it, then answer with an older copy of the same item. Fails today.

**Phone transport**, `Tests/WorkspaceMirrorTests/MirrorTransportTests.swift`: a read, a peek and an activated preparation carry the last published sequence, beside `publishEmitsThreadConnectionAndItemEventsInSequence` (315); and `aLateStartIsNotAnnounced`, beside `lateDeltaForACompletedItemIsIgnored` (783).

**Coordinator**, `SessionTests.swift`: read repeatedly while the fake Codex runs a turn. For each read, every item whose end was published at or before `position` has ended in the read. Add an `EventLogTests` case for `position`.

### Decisions

Record one new decision: the contract, the two rules, and that pages use the time of asking.

- It **amends D-426** in one respect: how the phone lays its pages under live items. D-426's text does not state the present rule; only the code does.
- **D-031** stands: the merge still removes and renumbers rows. **D-252** stands: no text is compared and streams are untouched. The rules for requests (**D-253**) and background tasks (**D-306**, **D-308**) stand.

### What could regress

| Risk | Guard |
| --- | --- |
| A completed item loses to a page, or a cut-short one never heals | `theMacsCopyEndsAMessageThatWasCutShort` (`MirrorModelTests.swift:1074`) must pass unchanged |
| Reading the newest page again | `MirrorModelTests.swift:948-1069` |
| A thread served again | `aThreadServedAgainGoesBackToTheMirror` (1141) |
| A stale read ends a live stream | the test around `AttentionModelTests.swift:587`; its read has no position and must still be taken |
| A synced row takes finished text back | `aSyncedRowOfAStreamingItemKeepsItsLiveText` (`MirrorTransportTests.swift:844`) |
| A prepared read differs from a live one | `MirrorTransportTests.swift:735` compares them whole, so both stamps must agree |
| Settled requests return | `RequestAnswerTests` |

No speed is claimed.

### Known limits

- On the phone a read prefers the synced row to a relayed item that has only begun (MT:675-678), and sync drops that item from the overlay (MT:446). A running tool's output can step back until its next event. Items carry no time of change, so this rule cannot tell which is newer.
- An event for a thread with no overlay is passed on but not kept (MT:930-933). One that arrives just as its thread is opened can be missing from the read; sync brings its row.
- Text deltas during an open are still dropped, so a reply opened midway starts midway until it completes.
- A page asked for before an item began can hold its end. If that end's event is then lost, the older live copy stands until the newest page is read again, normally when the turn ends.
- A row written with no event of its own can stay behind a live copy until the next read. The next `thread.updated` brings one.
- The thread row itself (title, pin) is not covered. `thread.updated` always schedules a refetch.

### Left to the builder

- How `adopt` reports the rows it kept, for section F's `staleReadsRefused`. Do not add a counter here.
- Confirming that the remaining writers of items and turns in `SessionService` store before they publish. I read the main ones.

### Questions for the owner

None.

---

## A4. B4 (Agent Protocol) replies

References are to `3dd6359d`. Everything here is traced from code, not reproduced or timed. `WM` is `Sources/WorkspaceUI/WorkspaceModel.swift`, `TV` is `Sources/WorkspaceUI/TranscriptView.swift`.

### How a B4 reply arrives today

1. For each stream frame past the position already read, the coordinator reads the whole thread from the server again and installs it (`Sources/Coordinator/ProtocolRecovery.swift:348-360`, `126-129`).
2. It publishes only `thread.updated`, with no text (`ProtocolRecovery.swift:146`, `Sources/Coordinator/EventLog.swift:29-38`).
3. The model waits 200 ms and reads the whole thread (`WM:2666-2672`, `2182-2200`, `2203-2266`; the delay is `WM:488`). On the phone, a synced row of the open thread also arrives as `message.completed` (`Sources/WorkspaceMirror/MirrorTransport.swift:389-412`).
4. No `MessageStream` exists, so `MessageStreamStore.document(for:)` parses the whole reply each time its text grew (`Sources/WorkspaceUI/Streaming/MessageStreamStore.swift:140-153`). Text appears in steps, with no paced reveal.

### A.4 No "Partial reply." while the run is live (now)

**Problem.** The coordinator sets `partial` for a message whose record is `open` *or* `interrupted` (`ProtocolRecovery.swift:193`). `open` is still growing; `interrupted` really is partial. Both become `payload.partial` (`Sources/WorkspaceStorage/ProtocolProjection.swift:678`), so `TranscriptRow.note` writes "Partial reply." under a healthy, growing reply (`TV:816-823`, drawn at `865`). Mac and iPhone share this row.

**Why the turn cannot be the signal.** An item's `turnId` can be null:

- A run started elsewhere has no local turn.
- The stream can beat the send's receipt. The item is stored with a null `turnId`, and the link is filled in later (`COALESCE` at `ProtocolProjection.swift:692`; `Sources/WorkspaceStorage/ProtocolOperations.swift:309-317`).
- Messages outside the current run's activity ids are saved with no turn (`Sources/WorkspaceStorage/ProtocolRecovery.swift:320-342`).

**Design.** The coordinator knows the answer, so it says so in the payload.

- *Pure rule*, beside `runningSegment` in `Sources/Coordinator/ProtocolRecovery.swift`: a message is live when its record is `open`, its `turnID` is `recovery.turn.turnID`, and that turn's state is `running` or `waiting`. No maintenance check is needed: an image under maintenance is refused before it is installed (`Sources/B4Adapter/AgentProtocolRecovery.swift:36`). Do not reuse `runningSegment`: it is nil while an approval is pending, and the note would flash at each one. History pages (`:295`) pass no turn, so nothing there is live.
- *Storage*: add `live: Bool = false` to `ProtocolProjectionPresentation`. Write `payload["live"] = true` beside `partial`, and compare it in `sameImage` (`ProtocolProjection.swift:626`). No migration.
- *Keep `partial` as it is.* `DenseTranscript.replies(in:)` reads it to keep an unfinished reply out of the fold (`Sources/WorkspaceUI/DenseTranscript.swift:446-465`). Clearing it while live would change what folds.
- *One reader*: a computed property on `DisplayItem` in `WorkspaceProtocol`, with its key as a constant (as `PlanStep.payloadKey` does). D.13 uses it too.
- *Note rule*, in `TranscriptRow.note`: live and partial says nothing. `effectsUncertain` still says "External effects are uncertain.", live or not. Partial and not live says what it says today.

**The flag must not go stale.** It is stored and synced, so three cases need care:

1. *The observer ends for good* (retries spent, a refusal, the connection's settings changed). Remove `live` from that thread's `protocol.v1.` items and publish `thread.updated`. Do it at the end of the observer task (`Sources/Coordinator/ProtocolConversation.swift:156-167`), in its body, since a `defer` cannot await the publish. Do it only if `protocolConversations[key]` holds no other conversation than this one: `reconcileProtocolConversation` closes and reopens (`:387-389`), and the old task must not clear the new one's flag. The reopen awaits before it registers the new conversation, so a clear can still land in between; the new conversation's first image puts the flag back, and the note can show for that moment. A reconnect inside the loop clears nothing. While the session is `closing`, clear nothing: its database is about to close, and case 2 covers it.
2. *The coordinator stopped or died.* Do the same for every such item in `SessionService.start()` (`Sources/Coordinator/SessionService.swift:156`), before any observer opens. Its comment says historical B4 facts stay unchanged there (`:155`); `live` is not history, so amend the comment. Until that start, a phone still holds the old flag and shows no note. The next `thread.read` that is not a peek reopens the observer (`:829-832`) and restores the flag if the run still lives.
3. *The subscription goes quiet before the end.* `refreshQuietTurns` rechecks only when a **local** turn is active (`ProtocolConversation.swift:356-359`). A run with no local turn is never rechecked. Let it also go on when there is no local turn and `current.recovery?.turn?.state == .running`. The later code uses `active.id` to count receipt lookups (`:369-376`); skip that part when there is no local turn. The cost is one thread read per quiet interval (4 s, `SessionService.swift:36`) while such a run is silent.

After a clear, "Partial reply." is true: it is all this Mac knows.

**Tests to write first.**

- `Tests/WorkspaceUITests/ConnectionsModelTests.swift`, beside `protocolCardsUseOnlyAuthorizedChoicesAndSeparateUncertainEffects` (line 42): `aGrowingProtocolReplyHasNoPartialNote`, with `turnId` nil. Four cases: live; live with uncertain effects; not live; not live with uncertain effects.
- `Tests/CoordinatorTests/ProtocolPermissionTests.swift`, in `verifyResumedReply` (line 326, run by `AccountManagerTests.protocolApprovalResumesWithOneStreamingReply`, line 705): after `showReply("rea")`, `payload["live"] == true`; after `showReply(nil)`, absent. Then an interrupted record, which has `partial` and no `live` (`RecoveryPeer.showReply`, line 73, scripts only open and completed records, so give it a state), and an open record on a thread with no local turn, which has `live`.
- `Tests/CoordinatorTests/ProtocolOperationTests.swift`, run from `AccountManagerTests` like its neighbours: one test each for the observer's end (beside the `closeProtocolConversation` check, line 220), start-up, and a quiet run with no local turn (beside `verifyQuietReads`, line 253, which already shortens `protocolQuietInterval`). `OperationPeer` answers with an empty `activity` (line 870), so it needs an open message record.

**Existing tests and fixtures that change.** `Tests/Fixtures/sync/agent-protocol.json` holds `{"text": "partial 7", "partial": true}`. `RecoveryPeer`'s turn is `waiting` with an open record of the same turn, so the row it is compared with gains `live`, and the fixture must too. Three suites read it: `ProtocolPermissionTests` (lines 519-528), `MirrorStoreTests.protocolMirrorReceivesOnlyPublicPresentation` (line 220, whose literal at 229 changes) and the hub's `public_protocol_payloads_round_trip_through_feed_and_snapshot` (`Hub/crates/b4hub-db/tests/protocol_floor.rs`). The hub test compares each payload with the fixture's own, so no hub code change is expected; run both suites.

**Regression guards.** `interruptedProtocolReplyStaysVisibleBeforeTheLastMessage` (`DenseTranscriptTests.swift:180`) guards the fold. `verifyResumedReply` guards the draft's text and identity.

**Decisions.** A small new entry that extends D-316. It amends nothing in D-252. An older phone ignores the key and shows today's note.

**Left to the builder.** The property's name; whether the clear is one SQL statement or two; whether a restored backup needs a sweep beyond start-up.

### D.13 Declared snapshots with the paced reveal (owner decides)

**Problem.** The text cost and the stepping above. The design cures those two only. The whole-thread reads on both sides stay; count them before narrowing them.

**Design, Mac and iPhone.** A live item is a *declared snapshot*: the runtime says "this is all of the text so far". Comparing two snapshots is safe where merging deltas by text is not.

- *Pure rule*, new in `Sources/WorkspaceUI/Streaming/`: given the received text and the next snapshot, answer `same`, `append(suffix)` or `restart`. Append only when the UTF-8 bytes received are a proper prefix of the snapshot's, as `MessageStream.complete` checks (`MessageStream.swift:73`). A shorter or different text is a `restart`.
- *Restart*: a new `MessageStream` for that id, shown whole at once. `revealedPrefix` set to the full text does this already. Count restarts for tests.
- *First sight*: a reply already growing when its thread opens is shown whole; only later text is paced. A reply that first appears while the thread is open is paced from its start.
- *One entry point* on `MessageStreamStore`, given the items about to be drawn. It feeds live ones, completes a declared stream whose item is no longer live (the flag's removal is the explicit end; never infer it from quiet), and drops one whose item is gone. The store remembers which ids are declared. Codex and Claude streams never pass through the rule.
- *Call sites*: `loadDetail` (`WM:1693`), `reconcileThread` (`WM:1808`), `refetch` (`WM:2252`) and the phone's item event (`WM:2843`). Pass the merged items (`transcriptItems(of:)`), not `read.items`. Always run it after `keepStreams` or `turnFinished()`, and before assigning `detail`.

**Traps.**

1. **`refetch` ends every stream when no turn is active** (`WM:2254-2256`); `keepStreams` (`WM:2917-2918`) and `applyToDetail` (`WM:2855-2857`) do the same. For a run with no local turn, each reread would end the stream, and the next would replay the reply from its first word. `turnFinished()` must leave declared streams alone; only the entry point ends them.
2. **The phone calls growth a completion.** `MirrorTransport.publish` sends `message.completed` for a touched item (`:399`), and `WM:2847-2849` completes the stream. For a live item, call the entry point instead.
3. **The final message can have a new id.** A live sample (0.15.16; `docs/verification/2026-12-26-protocol-reply-recovery.md`) streamed under a draft id and settled under a checkpoint id. The stored draft is deleted and another item appears. Without a handover, the reveal is cut and the reply is parsed again. The settled draft record's `payload.messageId` names the final message. Have the coordinator put the draft's item id in the final item's payload, and move the stream to it. Recheck this on the pinned B4 version first.
4. **Stale reads.** A read older than the shown text looks like a restart. Build A.3 (`thread.read` carries its sequence) first.
5. **`effectsUncertain`** is a note, not text. It must still appear and disappear while the stream wins over the stored text.
6. **A very long reply loses its payload on the phone.** Over 1 MiB, `SyncFilter.truncated` (`Sources/Coordinator/HubSync/SyncFilter.swift:87-91`) sends a marker with no `text` and no `live`. That must complete the stream as shown, never restart it as empty.

**Tests to write first.**

- `Tests/WorkspaceUITests/MessageStreamStoreTests.swift`, with its `item` helper and `ManualTicker`: a reply growing in k snapshots ends with `settledParses == 0`; a different text and a shorter one each restart once and show the new text; `turnFinished()` between two snapshots replays nothing; the id handover parses nothing.
- `Tests/WorkspaceUITests/AttentionModelTests.swift`, beside the stale-read test that ends at line 596, with `ScriptedTransport.setRead` and no turns: three growing reads keep one stream, and an ordinary finished thread still ends its streams.
- `Tests/WorkspaceUITests/MirrorModelTests.swift`: a synced live row leaves the stream open.

These are counts, so CI can hold them.

**Regression guards.** The rest of `MessageStreamStoreTests`, above all `aStaleCompletionDoesNotBlankTheRow` and `theStoredTextWinsOnceTheTurnFinishes`; and `aPageUsesTheLiveStoreThroughTheDocumentHandoff`, because `hasReplies` now becomes true for B4 threads and picks the page's store (`TV:211-214`).

**Decisions.** Amends D-252: "Deltas are appended as they arrive and never derived by comparing texts." The exception is only for a runtime whose item is declared live. D-252's explicit completion, reveal numbers and "never less than was shown" stand, except that a restart may show less, because the runtime replaced its text.

**Alternative, not chosen.** The coordinator could emit `message.delta` from the difference. That moves the same comparison into the coordinator, and a rewrite has no delta to send. It would also need the phone's relay overlay to agree with the synced rows.

**Left to the builder.** Type and method names; how the stream moves between ids; whether the replaced row needs a stable view identity.

### Order and owner question

A.4 depends on nothing here. D.13 needs A.4's flag and A.3.

**For the owner:** should B4 replies get the paced reveal, accepting a narrow exception to D-252? Without it, A.4 still removes the wrong note, and the text keeps arriving in steps.

---

## B. Evidence

Read at `3dd6359d`. Costs are traced from code, not reproduced; nothing was built or timed. `UI/` is `Sources/WorkspaceUI/`; `UT/` is `Tests/WorkspaceUITests/`.

Rule for the whole section: **counts gate, growth ratios gate, milliseconds inform.** Three pull requests: B1 (items 1 to 4 and 8), B2 (item 5), B3 (items 6 and 7, by hand).

### 1. One counter

**Problem.** The only guard on projection is a private DEBUG counter (`UI/DenseTranscript.swift:197-208`). `WorkCard.of` (`UI/ThreadCard/WorkCard.swift:207`), evidence text and block bodies have none.

**Decision: DEBUG only.** The drafts disagreed. What Release needs is different: faults seen in use, which section F counts separately. If the Release replay harness (phase E) is built, widen the condition then.

**Design.** New `UI/RenderWork.swift`, Mac and iPhone. `WorkspaceUI` is main-actor by default, so no lock is needed.

```swift
enum RenderWork {
  enum Kind { case projections, turnsLaidOut, cards, evidence, blockBodies, parses, diffSplits }
  static func note(_ kind: Kind, _ amount: Int = 1, in thread: String?)  // body is #if DEBUG
  #if DEBUG
    static func counts(of thread: String) -> [Kind: Int]
  #endif
}
```

There is no reset. A test reads before and after and subtracts. Every test uses its own thread id, so parallel suites cannot collide. `CardFixture` and `ThreadCardViewTests.model` hardcode `t1`; never count on those.

| Kind | Noted at | Thread id from |
|---|---|---|
| `projections`, `turnsLaidOut` (groups, plus turns with no items) | `DenseTranscript.entries`, 214 | first item, as now |
| `cards` | `WorkCard.of`, 207 | `detail.thread.id` |
| `evidence` | `ToolEvidence.detail(of:)`, `UI/ToolEvidence.swift:37` | the item |
| `diffSplits` (one per file) | `CardRequest.card(of:)`, where Codex's files are built (`UI/ThreadCard/CardRequest.swift:323-324`) and in its Claude edit branch (331) | the request |
| `parses` (whole texts) | `MessageStreamStore.document(for:)`, 149; `CardPlan`, `UI/ThreadCard/CardRequestView.swift:158` | the item; a new constant on `CardPlan` |
| `blockBodies` | `MarkdownBlockView.body`, `UI/Markdown/MarkdownText.swift:52` | a new constant, below |

- **Block bodies.** `MarkdownBlockView` is skipped through its synthesised `Equatable`. `Environment` is not `Equatable`, so an `@Environment` property would stop that conformance being made. Pass a plain `thread: String = ""` from `MarkdownText` (its callers are `TranscriptView.swift:860`, `StepRowView.swift:30` and `CardRequestView.swift:164`) down through nested blocks, lists included. It is equal on both sides, so skipping is unchanged. An empty id is not counted.
- **Live parses** need no counter: `MessageStreamStore.revision` rises once per reveal, and each reveal pushes to the parser once. One exception: a final text that differs from what arrived is parsed whole (`MessageStream.replace`, 132).
- **Full reads and desync repairs** need none either. `ScriptedTransport.recorded(_:)` (`UT/AttentionModelTests.swift:103`) already lists every `thread.read` (peeks included: they carry `peek: true`) and `workspace.reconcile`. Since #531, `thread.history` also rewrites `detail.items` (`WorkspaceModel+History.swift:239`); count it apart.
- **Existing counts.** `projections(of:)` goes; its two callers move (`MarkdownViewTests.swift:203`, `DenseTranscriptViewTests.swift:471`). `settledParses` and `madeChunks` stay: each belongs to an object its test made, so it cannot collide.

**Test first:** `aTokenDoesNotRerunTheGrouping` (`MarkdownViewTests.swift:159`) rewritten on `RenderWork`, also expecting no `parses`. It fails today only because `RenderWork` does not exist: the zero itself already holds. Keep its name, which `Scripts/tests/test_swift_batches.py:86` uses.

### 2. One thread generator

New `UT/TranscriptWorkload.swift`: Foundation and `WorkspaceProtocol` only, so a later harness can compile the same file.

`TranscriptWorkload(seed:turns:toolsPerTurn:textLength:mix:)` gives `detail`, the opened ids and an ordered event script. Use a small written-out generator (SplitMix64), never `SystemRandomNumberGenerator`. The seed fixes the content; the thread id is a fresh UUID.

- Mixes: prose; markdown (move the text of `MarkdownViewTests.everyKind` here and let that suite read it: its file is Mac-only and imports AppKit); tools with object inputs; a plan with `planStep` payloads; agents two deep; one noisy command; one file approval.
- Every mix has a failed step, an unfinished one and an opened turn.
- Start at 20, 150 and 1,000 items. Replace these after the census.

**Test first:** one seed gives equal content twice, and every mix draws each kind of row it promises.

### 3. Growth tests and count budgets

**Growth.** New `UT/TranscriptGrowthTimingTests.swift`, copying the method of `Tests/StreamingMarkdownTests/ParserTimingTests.swift`: thread CPU time, n and 16n, five interleaved rounds, fastest of each, only under `B4APP_TIMING`. Copy `expectLinear`, as `CodeColouringTimingTests` does.

| Test | Grows | Limit now | Limit later |
|---|---|---|---|
| `entries`, both forms; `WorkCard.of` | item count | below 64 | the same |
| the same three | text length, items fixed; one turn opened (the card's `soleId`), every step row in it closed | below 64 | below 64, unchanged. Step 1 measured about 1.7 here, so a lower limit would pass before item 8 and prove nothing; item 8 is held by the count of `.evidence` (0 for closed rows) |

- Projection is meant to be linear in the **thread**: the window is cut afterwards (`UI/TranscriptView.swift:446-452`).
- The second row matters because undrawn text is read today: `isOwnMessage` trims each reply of an ended turn (`DenseTranscript.swift:487-491`), and `stepRow` builds evidence for each closed row of an opened turn (852, 855). A closed turn's steps never reach `stepRow`, so the test must open one, with object inputs: a string input is not copied. `WorkCard.doing` calls `stepRow` only for a duration (`UI/ThreadCard/WorkCard.swift:589`).
- A limit of 64 lets growth of four times linear pass, so also keep the ratio as JSON.
- Prove the work: check the entry count and the last row's id, and that the card is not nil.

**Count budgets.** New `UT/TranscriptWorkTests.swift`, Mac, in the ordinary batch. Host the real `ThreadDetailView` over `ScriptedTransport`, as `ThreadCardViewTests.Live` does (line 16), and use `emit`. Run at 20 and 400 items. Do not call `SystemMotion.on()` here: it changes the whole process, and this batch is shared. Count per reveal, so the numbers hold with Reduce Motion on or off.

| Event | Expected from reading | Budget |
|---|---|---|
| Text token | 0 projections, 0 cards, 0 whole parses; 1 block body per reveal for a plain paragraph (a list or quote has nested ones) | the zeros exact now |
| `tool.started`, turn running | 1 projection, 1 card, every turn laid out | the first measured numbers |
| Live output flush, which arrives as `tool.started` (at most every 250 ms, `SessionService.swift:138, 2170`) | as above, though the card draws none of it | the same; 0 if section D moves output out of `detail` |
| Key press, one of Claude's edits waiting for approval | 0 projections, several `diffSplits` (`ComposerView.swift:117-140` makes the request again at each use; it passes no item, so Codex's changes, which are on the item, count 0) | the first measured number |

SwiftUI may merge or repeat evaluations, so assert exact zeros and "at most" elsewhere. Whoever improves a number lowers it. Pair each zero with "an edit in the middle still shows".

Two traps. Turn, request and `thread.updated` events also schedule a full reread (`WorkspaceModel.swift:2672, 2727, 2743`); let it settle before a tool event. An error on screen can build a second card (`UI/Sidebar/SidebarErrorBanner.swift:15`); keep `lastError` nil.

### 4. The tick test gets a card

**Problem.** `UT/StreamingTickTimingTests.swift:48-51` hosts `TranscriptView` with no `card:`, so it times a form the Mac no longer shows. It also leaves the run-loop turn out of its clock (65-71). With Reduce Motion on, the reveal happens inside `append` (line 75), before the clock starts.

**Design.** Host `ThreadDetailView` with a model built as `WorkspaceModel(transportProvider:streams:)`, passing a paced store with a `ManualTicker` (the initialiser takes `streams`, `WorkspaceModel.swift:800`). `Phone.macModel` (`UT/NewThreadDraftTests.swift:97`) does not pass it, so give that helper a `streams` parameter. Call `SystemMotion.on()` first; the suite is run by its own filter, so no other suite sees it. Time `append`, `fire`, both layouts **and** the run-loop turn in thread CPU time, which does not count sleeping. Run 1 and 75 turns and record both. Keep the 250 ms guard and the check that the whole reply is shown. It stays out of CI. Its old numbers are not comparable; say so in the gate record.

### 5. Signposts

New `UI/TranscriptSignposts.swift`, one `OSSignposter(subsystem: "com.cacheplane.b4app", category: "transcript")`, both platforms, Release included. The wrapper accepts only a `StaticString` name, `Int` values and an `EventKind`, so content cannot be passed. No ids, titles or paths.

Bare line numbers are `UI/WorkspaceModel.swift`.

| Name | Around | Values |
|---|---|---|
| `open` | `loadDetail`, 1622 to `detail = next`, 1695 | items |
| `read` | the requests at 1644 and 2222 | items |
| `apply` | `applyToDetail`, 2830, not for a token | event kind |
| `project` | `TranscriptContent.window`, `TranscriptView.swift:446` | items, entries |
| `card` | `WorkCard.of` in `ThreadCardView.body`, `ThreadCardView.swift:47` | rows |
| `reveal` | `MessageStream.reveal`, `MessageStream.swift:119-129` | bytes |
| `turn-ended` (event) | `turnFinished()` at 2857, for `.turnFinished` only | none |

Call them from views and the model, never inside `entries`, `WorkCard` or `StreamingMarkdown`: the pure rules stay pure and the parser stays Foundation-only. The other calls of `turnFinished()` (2255, 2918) run on any read of a thread at rest, so they mark no end. `project` does not contain layout, and `reveal` is not a drawn frame.

**Test first:** beside `noSymbolIsNamedOutsideGlyph` (`UT/GlyphTests.swift:83`), a source check that `OSSignposter` appears in this one file.

### 6. Census of real sizes

Needs the owner's yes. It reads the text of every message to measure it, though it prints numbers only. It also breaks a recorded rule once: `README.md:215` says only the coordinator opens the cluster. Hence a hand-run script.

The bundled PostgreSQL has no `psql`. Use `python3` with `ctypes` over `.build/postgres/lib/libpq.5.dylib`, as in the draft `b-census.py` in `docs/superpowers/research/2026-12-31-chat-rendering/`; the SQL is `b-census.sql` beside it. I ran both on a throwaway cluster with four invented rows: the numbers were right and a `DELETE` was refused. They have not touched the owner's store.

- Connect with `host=$TMPDIR/b4app port=5432 user=$USER dbname=<database>` (`b4app-beta` for beta, `b4app-local` for local) while the coordinator runs. The database is `workspace` or `workspace_<id>`; list them from `pg_database`.
- The script runs `BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY`, a 60 s `statement_timeout`, then `ROLLBACK`. It prints no ids and no type names.

```sql
SELECT 'threads' AS what, count(*) AS n,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY coalesce(i.n,0)) AS items,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY coalesce(t.n,0)) AS turns,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY coalesce(i.bytes,0)) AS bytes
FROM "threads" h
LEFT JOIN (SELECT "threadId", count(*) n, sum(octet_length("payload"::text)) bytes FROM "displayItems" GROUP BY 1) i ON i."threadId" = h."id"
LEFT JOIN (SELECT "threadId", count(*) n FROM "turns" GROUP BY 1) t ON t."threadId" = h."id"
WHERE h."userDeletedAt" IS NULL;

SELECT CASE WHEN "role"='user' THEN 'user' WHEN "role"='system' THEN 'system' WHEN "role"='tool' THEN 'tool'
            WHEN "type"='agentMessage' THEN 'reply' ELSE 'thought' END AS kind, count(*) AS n,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY coalesce(char_length("payload"->>'text'),0)) AS text,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY coalesce(char_length(coalesce("payload"->>'aggregatedOutput',"payload"->>'output')),0)) AS output,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY octet_length("payload"::text)) AS bytes
FROM "displayItems" GROUP BY 1 ORDER BY 1;

SELECT 'turns' AS what, count(*) AS n,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY c.tools) AS tools,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY c.items) AS items
FROM (SELECT t."id", count(d."id") AS items, count(d."id") FILTER (WHERE d."role"='tool') AS tools
      FROM "turns" t LEFT JOIN "displayItems" d ON d."turnId" = t."id" GROUP BY t."id") c;

WITH r AS (SELECT "id", replace("payload"->>'text', E'\r', '') AS t FROM "displayItems"
           WHERE "role"='assistant' AND "type"='agentMessage'),
blocks AS (SELECT r."id", max(char_length(b)) AS longest FROM r, regexp_split_to_table(r.t, E'\n[ \t]*\n') b GROUP BY 1),
lines AS (SELECT r."id", max(char_length(l)) AS longest, count(*) FILTER (WHERE l ~ E'^[ \t]*[|]') AS pipes,
                 count(*) FILTER (WHERE l ~ E'^[ \t]*```') AS fences FROM r, regexp_split_to_table(r.t, E'\n') l GROUP BY 1)
SELECT 'replies' AS what, count(*) AS n,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY blocks.longest) AS longest_block,
  percentile_disc(ARRAY[0.5,0.9,0.99,1]) WITHIN GROUP (ORDER BY lines.longest) AS longest_line,
  count(*) FILTER (WHERE lines.pipes > 1) AS with_table, max(lines.pipes) AS most_table_lines,
  count(*) FILTER (WHERE lines.fences > 0) AS with_fence
FROM blocks JOIN lines USING ("id");
```

The four values are the median, 90th, 99th and maximum. A "block" is text between blank lines, so a table counts as one: read it as an upper bound for paragraphs. `thought` is every other assistant item, Codex's `plan` included.

### 7. A tick's floor cost, by hand

**Question.** Does a one-character reveal cost the same with one row as with 150? If so, fewer ticks help and lighter rows do not.

Use the macOS smoke project in `-configuration Release`: it mounts the shipped `WorkspaceRootView` over a real coordinator with a fake Codex. Untried: no script builds it that way. `SmokeHost.seedReading` already seeds over 200 rows in its `long` mode (`Tests/macOSSmoke/Host/SmokeHost.swift:206`); the small case is a new thread. Add one mode to `fake-codex.py` that sends one character every 100 ms for 20 s. The fake resumes any thread id it has no special case for (`fake-codex.py:486`), so the seeded `thr_reading` should take a message; confirm it first. Record with Instruments' SwiftUI template and read main-thread CPU between `reveal` marks.

**Measuring rules, for this and every later timing:**

1. At least 10 runs a side, alternating, a fresh process each. Fewer decide only go or stop.
2. First a control: a fixed, unrelated job. If it is well off its own record, print no times and keep the counts.
3. Read only between the marks, never the whole trace.
4. Prove the work: the text on screen equals the script's.
5. Record commit, configuration, window size, display rate, Reduce Motion, load, swap and thermal state.
6. State the spread between identical runs beside each result. Claim nothing smaller.
7. Compare only within one session. Do not commit traces: they can hold paths and window titles.

### 8. CI

- `Scripts/test-swift.sh:50`: add `TranscriptGrowthTimingTests` to the last filter. Extend the assertion at `Scripts/tests/test_swift_batches.py:43` with it: that line looks for a substring, so it would pass unchanged and guard nothing. `TranscriptWorkTests` falls into the ordinary batch; add an assertion beside `aTokenDoesNotRerunTheGrouping`.
- `.github/workflows/ci.yml:253-258`: set `B4APP_TIMING_DIR: ${{ runner.temp }}/timing` in `&swift-tests`. Add an `&upload-timing` step (`continue-on-error: true`) and reuse it in `queue-mac` after `*swift-tests` (533). Section C lists this too; whichever lands first does it.
- `Scripts/ci_scope.py` needs no edit: `Tests/WorkspaceUITests/` already selects `apple`, and unknown scripts select every job.
- Once by hand, and in the gate record: add a second `detail` write per token and a quadratic loop, and see each guard fail.

### Decisions, risks, what is left

- **New decision:** "counts gate, time informs", with DEBUG-only counters. It extends D-252's timing suite and amends no decision. Update `AGENTS.md`'s timing lines. The census is a one-time exception to the README rule; its record holds the numbers.
- **Could regress:** settled blocks redrawing after `thread` is added (guard: the new token budget, and `CodeFenceViewTests` for chunks); the last CI process growing longer.
- **Left to the builder:** values of n that take milliseconds rather than microseconds, and whether 400 hosted items is quick enough in Debug.
- **Not now:** Release harness, rate sweep, soak.

**For the owner:** (1) May the census run, once per flavour in use? (2) When may the hand trace take the visible screen? It needs a quiet Mac.

---

## C. Cheap and safe changes

Line numbers are for `3dd6359d`. `UI/` is `Sources/WorkspaceUI/`, `DT` is `UI/DenseTranscript.swift`, `Tests/` is `Tests/WorkspaceUITests/`. Every problem is **traced, not reproduced** or timed, so claim counts, not speed. Each heading is one pull request. Counters are the evidence section's `RenderWork` (DEBUG, keyed by thread). A counting test uses a thread id of its own: `CardFixture` and `ThreadCardViewTests.model` share `t1`.

### 8. Build no text for closed rows (both platforms)

**Problem.** `stepRow` builds all of `ToolEvidence.detail` to learn whether a row opens (DT:852, 855). That pretty-prints a non-string `input`, which every Claude tool step has, as JSON (`UI/ToolEvidence.swift:69-77`). `WorkCard.doing` pays the same for a duration alone (`UI/ThreadCard/WorkCard.swift:589`). `isOwnMessage` copies the trimmed text to see whether it is empty (DT:487-491; callers DT:448, 507 and `UI/ThreadCard/TurnLine.swift:204, 235`).

**Design.** Add `ToolEvidence.hasDetail(of:)`. Because of the raw fallback, `shows(detail)` is false only for a payload whose sole evidence is a string `cwd`. So `hasDetail` is true when any of these holds:

- `cwd` is not a string (missing, null, or the payload is no object);
- `input ?? arguments` is present and not null (`""` and `"  "` count);
- `aggregatedOutput ?? output` is present, **null included** (null reads as `.empty`, which is drawn);
- `exitCode` is a number;
- `changes` is a non-empty array.

Pick each value through a helper shared with `detail(of:)`: a present null `input` must still hide `arguments`. Use `hasDetail` at DT:852 and 855; `WorkCard.doing` then needs no change. An opened agent (DT:785-788) needs only a new `ToolEvidence.output(of:)`, which counts as `evidence` too, and `hasDetail`. Delete `shows` (DT:711-714).

`isOwnMessage` becomes `text.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }`. Do **not** use `Character.isWhitespace`, as the research proposed. Comparing every scalar on this Mac, I found they differ on U+200B: a zero-width space alone would become an answer.

**Failing test first.** In `ToolEvidenceTests`, with its `tool(_:_:)` helper: `hasDetailIsWhatTheDetailShows`, a table over every key as missing, null, `""`, whitespace, object and wrong type, with and without `cwd`. The oracle is the old `shows`, copied into the test. `TranscriptCorpusTests.check(_:)` repeats it for every scenario it is given. `DenseTranscriptTests`: an open turn of closed steps counts no `evidence`; a U+200B message is no answer (true today: it guards the new test).

**Decisions.** None amended. **Risk:** a row gains or loses its button; `StepRowTests` and `TranscriptCorpusTests` guard it.

### 9. One order and tree (rule: both; sharing: Mac)

**Problem.** Filter, sort and `Tree` are written four times: `entries` (DT:228-234), `reveal` (DT:954-957), `WorkCard.of` (`WorkCard.swift:218-221`) and `holders` (275-276). With a card showing, the Mac runs the first and third for each change of `detail`. They also differ: only `entries` drops the items of a send that never left once a later turn exists (DT:221-226).

**Design.** A pure `ThreadOrder` in a new `UI/ThreadOrder.swift`: `init(items:turns:)` applies the superseded filter, `drawn`, the stable sort (sequence, then offset), `Tree`, `topLevel` and `groupKeys`. All four callers read it. The card gains the superseded rule.

To build it once a change, add `ThreadOrderMemo`, an unobserved `@MainActor` class. On the Mac `ThreadDetailView` owns it and passes it in the environment to the transcript and the dock both (`cardRoom` goes to the dock alone, `UI/ThreadsView.swift:117-120`); with none, callers build directly. Its key is the items array's storage address and count, plus the superseded ids. It retains that array, so the address cannot be reused; the price is one shallow copy when `detail.items` next changes in place. Never compare contents. Call it after `WorkCard.of`'s early return (`WorkCard.swift:215`).

Entries and cards stay uncached until a measurement asks for it.

**Failing tests first.** `WorkCardTests`, using `CardFixture`: `theCardReadsTheTranscriptsOrder`, beside `aSendThatNeverLeftTakesNothingFromTheTurnBefore`. Turns: `F.ended(openWork: 1)`, then two never-sent ones. Items: the first turn's message and agent, `t2`'s message, a turnless command, `t3`'s message. `entries` gives the command to the first turn and leaves it to the card; the card gives it to `t2` and drops it, so today it is drawn nowhere. Expect "✓ 1 step". A single never-sent turn before a running one shows no difference. `ThreadCardViewTests`: one new item adds 1 to a new `RenderWork` kind, `orders`, not 2.

**Decisions.** Extends D-393; D-255 is unchanged. **Risk:** a stale order. Guards: `WorkCardTests` and the reveal tests at `DenseTranscriptTests:109-145`. The builder decides whether `SidebarErrorBanner.swift:15` takes the memo.

### 10. Reveal by elapsed time, and only for a window that is seen

#### 10a. Pace (both)

**Problem.** `DisplayTicker` sleeps 1/60 s and then works (`UI/Streaming/RevealTicker.swift:27-43`), and `MessageStream.tick` takes one step a call (`MessageStream.swift:102-113`). So a slow frame slows the text, and the 150 ms drain is nine ticks of any length.

**Design.** Keep D-252's numbers and make its tick a unit of time. A pure `RevealPace` holds the time owed in whole nanoseconds. Given elapsed time, backlog and minimum step, it runs today's rule once for each whole 1/60 s owed, stops when the backlog is empty, and carries the remainder. No whole beat means no parse; several make one `reveal`, so one parse. A late tick catches up, uncapped.

`onTick` gains the elapsed `Duration`. `DisplayTicker` takes an injected clock beside its injected `frame` and measures from an effective `start()`, so idle time never counts. Clear the owed time when the stream drains. `ManualTicker.fire()` still means one beat and gains `beats:`.

**Failing test first.** `MessageStreamTests`, beside `pacedRevealMovesByATwelfthOfTheBacklogPerTick`: with 120 characters waiting, one tick of three beats shows 29, as three ticks do, with one `onReveal`. Then: two half-beats equal one, and completion drains within nine beats however grouped.

**Decision.** Amends D-252. **Risk:** text may move slightly faster, since real ticks run long; watch one live reply. `MessageStreamTests` must pass with no change but `onTick`'s argument.

#### 10b. Who is watching (both)

**Problem.** `MessageStreamStore` counts transcripts that appeared (`MessageStreamStore.swift:53-77`). A covered or minimised window still counts, so its ticker runs on.

**Design.** Replace the count with viewers by id, each `{ isSeen, reduceMotion }`. One pure rule: paced when **any** viewer is seen without Reduce Motion, else immediate. Two windows on one thread share the store. Today's registration (`UI/TranscriptView.swift:238-245`) gains an id.

On the Mac, `isSeen` comes from `WindowVisibility`, now private in `UI/Theme/CalloutEdge.swift:571`. Move it to `UI/Theme/WindowVisibility.swift`, no longer private and otherwise unchanged. On iOS, `scenePhase == .background` is unseen; `.inactive` is still seen. Do not use `appearsActive`: an inactive window can still be read.

Unseen means the existing `.immediate`, so the window is right on return. This stops the timer, but each delta still parses; holding it back can wait for a count.

**Failing test first.** `MessageStreamStoreTests`, beside `theRevealFollowsReduceMotionAndTheScreen`, which moves to the new registration: two viewers, one unseen, stays paced; both unseen shows everything and stops the ticker; one seen again paces only new text.

**Decision.** Amends D-252. **Risk:** test windows sit below the desktop, so real occlusion can turn pacing off in them. Pass `simulatesVisibleWindow: true` in `DenseTranscriptViewTests.Hosted`, `MarkdownViewTests.aTokenDoesNotRerunTheGrouping` and `StreamingTickTimingTests`, or `paced(_:)` times out and the others stop testing pacing.

### 11. Keep settled documents across a thread switch (both)

**Problem.** `keepStreams` calls `streams.reset()` for another thread (`UI/WorkspaceModel.swift:2914-2916`), which empties `settled` (`MessageStreamStore.swift:113-118`). Opening A, B, then A parses A's replies again on the main actor. Each iPhone page has its own store for settled replies (`UI/Tabs/ThreadPager.swift:254`). The live store draws the rows only while it has replies (`TranscriptView.swift:211-214`); when it does, it parses the page's settled replies again.

**Design.** Keep each store's `settled` as it is: what is on screen is never evicted. Add a second level, `SettledDocuments` (`UI/Streaming/`), one per model, given to the live store and to every page's.

- One entry per item id: thread id, text, document. A hit needs equal text. A growing B4 reply replaces its own.
- Written on every parse and handover; read when `settled` misses. A hit also drops the item's native id from `handedOver`, or `hasReplies` stays true.
- Bounded by the UTF-8 bytes of the texts. The least recently used thread goes first; the newest always stays. Start at 2 MB, a guess, and record the footprint by hand on both platforms.
- `reset()` leaves it alone. `forgetWorkspace` (`WorkspaceModel.swift:2931`) empties it, since it holds message text. `forget(threadId:)` (2112) removes that thread's entries, open or not.

`CardPlan` (`UI/ThreadCard/CardRequestView.swift:149-162`) keeps its one-text memo and is counted as `parses`. `MarkdownText(text:)` has no caller but tests; leave it.

**Failing test first.** Change `MarkdownViewTests.aSettledDocumentIsParsedOnce`: its last line expects a new parse after `reset()` (3) and should expect 2. Add to `MessageStreamStoreTests`: changed text misses; a second store on the cache does not parse; eviction spares the newest thread; forgetting an account or thread leaves nothing.

**Decision.** Amends D-252. **Risk:** stale text, or another account's; the text check and the last test guard it. `aPageUsesTheLiveStoreThroughTheDocumentHandoff` guards the handover.

### Separate small fixes

**Privacy manifest (iPhone).** `Apps/iOS/B4App/PrivacyInfo.xcprivacy` has an empty `NSPrivacyAccessedAPITypes`, though its comment asks for an entry before `UserDefaults` is used, and `Apps/iOS/B4App/MirrorHost.swift:224` uses it. Add `NSPrivacyAccessedAPICategoryUserDefaults` with reason `CA92.1` and correct the comment. I found no file-date, uptime or disk-space use in the iOS-linked modules. Test first: scan those sources as `GlyphTests.noSymbolIsNamedOutsideGlyph` does and require an entry for each API found. Amends D-051.

**dSYMs (Mac and iPhone).** `Scripts/package.sh` keeps none, so the next build overwrites them; `Scripts/upload-ios.sh:67` deletes the last archive. Add `keep_symbols` to `Scripts/package-dist.sh`: copy the app's, coordinator's and CLI's dSYMs to `~/.b4app/symbols/<flavour>-<UTC time>/` (`B4APP_SYMBOLS_DIR` overrides), and fail if a UUID from `dwarfdump --uuid` differs from the packaged binary's. `upload-ios.sh` copies its archive's `dSYMs`. Test in `Scripts/tests/package-dist.bats`, with a `dwarfdump` stub.

**`repeatForever`.** One use, `UI/Theme/LLAControls.swift:199`, and it never runs: all three callers pass `.waiting` or `.unknown`. Delete the pulse, keep a still ring. Test beside `GlyphTests`' scan: none in `Sources` or `Apps`. Extends D-419.

**CI timing JSON.** `Scripts/test-swift.sh:50` runs the timing suites, which write JSON only when `B4APP_TIMING_DIR` is set. Set it in the `swift-tests` step (`.github/workflows/ci.yml:253`) to `${{ runner.temp }}/timing`, beside the test cluster's directory. Add an anchored upload step with `if: always()` and `continue-on-error: true`, reused in `queue-mac` after `*swift-tests` (533). `Scripts/tests/test_ci_scope.py` forbids `continue-on-error` anywhere after the package job's Test step (`test_swift_cache_contains_a_clean_test_build_before_the_suite_runs`): narrow that check to the Test step itself, and add one that both jobs upload.

### Three suspicions: count first, design no fix

Each is a DEBUG count in a hosted test. If not confirmed, record that and stop.

**c1. Column width (Mac).** `MacShell` animates the middle's width for 0.22 s (`UI/Chrome/MacShell.swift:247, 293`); every drawn row may rewrap at each step.
*Count:* distinct text widths of `TranscriptContent` in one slide (recorded in an `onGeometryChange` transform), rows drawn, and how far a held reader's first visible row moved. Host `MacShell` as `MacShellTests` does, with 150 rows, `SystemMotion.on()` and a simulated visible window, in a new suite listed under `movement` in `test-swift.sh`. Open the panel at 1200 pt with the sidebar shown.
*Control:* at 1600 pt the text keeps its full width, so the count must be 1.
*Confirmed:* more than two widths, or a held row that moved over 0.5 pt.

**c2. Draft measuring (Mac).** `ComposerTextView.Coordinator.height` copies and lays out the whole draft (`UI/ComposerTextView.swift:122-137`), and `ComposerField` lays it out again on one line (`UI/ComposerField.swift:153-156`).
*Count:* `height` calls and characters measured, per key and per reveal tick, at 1 KB and 16 KB. Keys: `ComposerTextViewTests`' `host(_:)`. Ticks: a hosted `ThreadDetailView`.
*Confirmed:* more than one whole-draft measure per key, or any on a tick with an unchanged draft.

**c3. Pending file change (Mac).** `FileChange.init` splits the whole difference (`UI/ThreadCard/CardRequest.swift:119-133`). `ComposerView.inView` rebuilds the request (`UI/ComposerView.swift:119-122`), at least twice a body: for the placeholder (331) and the `DraftKey` (248).
*Count:* `RenderWork.diffSplits` and lines split per key, with a pending Claude `Write` of 5,000 lines, in `CardRequestViewTests`.
*Confirmed:* any split on a key press.

### Order and the one owner question

Do 9 after 8, since both edit `DT`; the rest are independent. The counts, and the counting tests in 8 and 9, need the evidence section's counter first.

**Owner:** how many builds' symbols should stay on this Mac? The last local Release set is about 195 MB. Default: the newest five per flavour.

---

## F. Measurement in use, on this device only

Read at `3dd6359d`; nothing was run. `WM` = `Sources/WorkspaceUI/WorkspaceModel.swift`.

**Goal.** Say whether fixed faults still happen, and where real use feels slow. Delete a number that decides nothing after two releases.

Four pull requests, all for Mac and iPhone: **F1** broken-rule counters, store and Diagnostics; **F2** stall meter and "That felt slow"; **F3** spans; **F4** a MetricKit trial. F1 must not delay the defect fixes, so its counts must mean the same before and after A2 (connection) and A3 (reads).

### Shared ground

**Files**, in a new `Sources/WorkspaceUI/InUse/`: `InUseReport.swift` (the closed `nonisolated Codable` schema and caps), `InUseRecorder.swift` (main actor, **not** `@Observable`, owned by `WorkspaceModel`, read by no transcript view), `InUseSection.swift`. The DEBUG work counters for tests are separate.

**Schema.** Numbers and closed enums, with one typed exception, the binary's `UUID`.

```swift
struct InUseReport { var schema: Int; var platform: Platform; var builds: [Build]; var felt: [SlowMoment] }
struct Build { var id: BuildIdentity; var firstDay: Int /* yyyymmdd */; var faults: Faults
               var stalls: [StallSummary]; var opens: [OpenRecord]; var turns: [TurnRecord] }
struct BuildIdentity { var major, minor, patch, number: Int; var binary: UUID; var flavor: FlavorTag; var debug: Bool }
```

Unknown enum values decode as `.unknown`. Durations are whole microseconds. A stage not seen is nil, never 0. Thread size is a band of items: up to 12, 50, 200, 1,000, more. Caps: 4 builds (1 Debug), 100 opens and 100 turns per build, 10 slow moments; oldest out first.

**Build identity.** Two Mac builds look alike: `Scripts/package.sh:251` sets only the marketing version, and `project.yml:21` fixes the build number at 1. Read `LC_UUID` from the image that holds this code, by `#dsohandle` (check this in a Debug build). `WorkspaceUI` cannot read the flavour (`WM:559`), so each app passes a `FlavorTag` as it does `SignInConfiguration`. The tag matters: **beta and prod on the iPhone share one bundle id** (`Config/Flavor-beta.xcconfig`, `Flavor-prod.xcconfig`), and so one `UserDefaults`. The coordinator is another binary and can be older: show its version beside the gaps.

**Storage.** One key, `inUse`, through `WM.preferences` (`WM:515`, `LocalPreferences.swift:7`). Write at most once in 30 s, on Quit (beside `persistDraftNow`, `B4AppMac.swift:157`) and on `.background` (`MirrorHost.swift:754`); never on a tick. The iOS privacy manifest needs its `UserDefaults` entry first (phase A, item 5): the list is empty today, against its own comment (`Apps/iOS/B4App/PrivacyInfo.xcprivacy`).

**Tests first**, in a new `InUseReportTests.swift` beside `LocalPreferencesTests.swift`:
1. `everyStringIsAnEnumOrTheBinary` walks the encoded JSON against a list of keys and values. Control: a type with a free string fails.
2. `theCapsHold`: 10,000 records in, the capped number out.
3. `recordingSendsNothing`: a turn streamed over `ScriptedTransport` gives the same `methods()` with and without the recorder.

### F1. Broken-rule counters

**Problem** (traced, not reproduced). A gap drops the event and signals `desync` (`WorkspaceClient.swift:232-233`). The cursor does not move (`EventCursor.swift:30`), so each later event is another gap until a snapshot, and each signal runs a whole `reconcileAfter` (`WM:2622-2623`). A signal sent before `WM:2621` registers reaches nobody. Nothing records any of it. A2 changes all of this; the counters show whether it worked.

| Counter | Counted where | Decides |
| --- | --- | --- |
| `gaps` | `WorkspaceClient.handle`: the first `.gap` since the cursor last advanced or was reset | Above 0 after the connection fix, with a current coordinator: a second source exists. |
| `eventsMissed` | same moment: event sequence minus cursor sequence, minus 1 | How big the holes are. Not "events dropped": after A2 the client delivers the event after a hole |
| `epochChanges` | same, first of a run | Should stay 0: a restarted coordinator means a new connection and a new hello, which sets the epoch. Above 0 is a fault |
| `repairs` | the desync task, `WM:2623`: once per signal taken, not per retry | More than gaps plus epoch changes: coalescing fails |
| `liveTextCut` | `applyToDetail` (`WM:2830`): a completion with `unfinished: true` | Phone: how often the relay ends live text. `gaps` there should stay 0 |
| `readsOvertaken` | `loadDetail`, `refetch`, `reconcileThread` (`WM:1787`): an item or turn event was applied while the thread's read was out | Upper bound on stale reads, countable today |
| `staleReadsRefused` | A3's `adopt` kept a newer row | The real rate, and whether that fix earns its keep |
| `endBursts` | `MessageStreamStore.turnFinished()` (`:103`), before `.immediate`: count, sum and largest number of characters not yet shown | Rare or tiny: drop the "drain the last words" item |

- The client keeps a cumulative `faults` value. The model adds the difference at each repair, at each store write and when `observe` ends (`WM:2629`), so signals nobody heard still count.
- `staleReadsRefused` reads "Not measured" until A3 lands.
- `turnFinished()` has several callers (`WM:2255`, `2857`, `2918`). Count only with streams present and pacing `.paced`.
- Also store reads and turns, as denominators.

**Failing tests first.** `ClientTests.swift`, beside `deliversOrderedEventsAndSignalsDesyncOnGap`: sequences 1, 3, 4 give one gap and one missed event, before A2 and after it. `MessageStreamStoreTests.swift` with `ManualTicker`: a stream ended after one tick reports the exact remainder. In `AttentionModelTests.swift`: with the thread open, hold its next `thread.read`, emit an item, release; `readsOvertaken` is 1. (On a first open there is no `detail`, and `applyToDetail` returns at `WM:2832`, so count before that guard.)

**Guards.** `theStoredTextWinsOnceTheTurnFinishes`, `theRevealFollowsReduceMotionAndTheScreen`, `aSnapshotOlderThanDeliveredEventsKeepsTheCursor`.

**Diagnostics.** `DiagnosticsView` serves both platforms. Add "On this device" **outside** `if let report = model.diagnostics` (`DiagnosticsView.swift:13`), so it shows without a coordinator.
- `LLAFacts` rows for this build and the one before, each with its sample count. No samples reads "Not measured". Under 20 samples: median and worst only.
- **Copy** puts the stored JSON on the pasteboard by `Clipboard.copy` (in `TranscriptView.swift`). **Clear** empties the store.
- Footnote: "Kept on this device. The app never sends it. Main thread only."
- Read once on appearing.

The words are a pure static function, tested as in `ThreadDeleteDiagnosticsTests`. `openingDiagnosticsRefreshesACachedMirrorReport` guards the page.

### F2. Main-thread stall meter

`MainThreadStalls` measures how long the main thread went without returning to wait. It is not a frame rate: it does not see the render server or the GPU.

**Design.** Two `CFRunLoopObserver`s on the main loop in `.commonModes`: `.afterWaiting` first, and `.beforeWaiting` at order 2,000,001, after Core Animation's, as in `Tests/iOSLayout/Harness/DrawnScreens.swift`.
- **Do not end a span at `.exit`.** AppKit leaves the run loop to dispatch a key or click (my knowledge, not checked), so that would miss input handling. Only waiting ends a span, nested loops included.
- A pure `StallRule` turns (activity, wall, CPU) into spans. Wall is `SuspendingClock`, so sleep is no stall. CPU is `clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)`, as in `ParserTimingTests.swift`. Wall without CPU means blocked or not scheduled.
- Buckets end at 8, 16.7, 33, 50, 100, 250, 500 and 1,000 ms, then above; wall and CPU, per phase and size band, with total time and time beyond 16.7 ms.
- A pure `StallPhase.of`: `opening`, `streaming`, `settling` (1.5 s after a turn), `other`. Drop spans while the app cannot be seen (Mac `occlusionState`, iPhone scene phase). `isDetailOnScreen` is wrong here: it is false for an inactive Mac window the owner may be watching.
- Only the app targets call `start()`, never a test's model.

**Positive control, before any number is believed.** `MainThreadStallTests` turns the real loop as `StreamingTickTimingTests.turnRunLoop` does. Run the work inside the loop and turn the loop until it waits. A 100 ms `usleep` gives wall at least 90 ms above CPU; spinning until the thread has used 100 ms gives at least 100 ms of both. Assert only lower bounds: other suites share the main thread. Then by hand in Release: block 100 ms in a key press (Mac) and a tap (iPhone). If either is missing, stop.

**Its own cost.** One scripted stream in Release, meter on and off, 10 runs each; record CPU time and the noise floor. Proposed budget: 0.1% of a core.

**Decides.** Little beyond 16.7 ms while streaming: close the tick, table, paragraph and display-link items as not felt. Growing with size: projection caching moves up. Mostly `opening`: work on opening. Wall and CPU usually far apart: take wall times only from the phone and the harness.

**Guard.** Beside `aTokenDoesNotRerunTheGrouping` (`MarkdownViewTests.swift:159`): recording adds no projection.

**"That felt slow".** The recorder keeps the last 60 s in memory: spans over 16.7 ms, phase changes, faults, and later F3's records. The command freezes them first of all into a `SlowMoment`, and answers "Kept the last minute on this device."
- Add `CommandID.feltSlow` to `CommandCatalog.all`, the Mac's `.workspace` commands, and `slashCommands` (`CommandCatalog.swift:291`) beside `.newThread`, as `/slow`, which also serves the iPhone. `/new` is not offered on the new-thread screen, so neither is `/slow`. Diagnostics gets a button too.
- It must work with no coordinator: put it with the cases that answer before the link check (`CommandCatalog.swift:443`, `466`). `SlashCommands.swift:166` and `312` give only `.newThread` the `.workspace` target; include it there.
- A command's `.completed` words are only spoken by VoiceOver (`PaletteView.swift:32`, `SlashCommands.swift:328`). Diagnostics therefore lists the kept moments.
- Test first, in `PaletteTests.swift`: running it stores one moment and sends nothing. The lists pinned at lines 582 and 868 gain `/slow`, as do the count and positions in `PaletteSmokeTests.swift:182-184`; `SlashListTests` guards the heights.

*Decides* which journey the Release harness replays. A moment with no stall points away from the main thread.

### F3. Spans

Durations on an injected `ContinuousClock`, never across two devices; thread ids are keys in memory only. Sleep or leaving the foreground marks a record `interrupted`, kept out of medians.

**Thread open**, from `openThread` (`WM:1521`): pressed; old draft saved (`WM:1541`, `1545`, awaited before the read); read answered (`WM:1644`); new draft read (`WM:1664-1666`, a second request before anything shows); published (`WM:1695`); settled, the first wait at least one loop turn later. Tags: prepared tab, size band, first or repeat, superseded. `loadDetail` also refreshes, so only `openThread` starts a record.
*Decides:* mostly read, page it; mostly after publishing, cache documents or draw fewer rows; mostly a draft, revisit that order.

**Turn stages:** send pressed (`WM.send` at `WM:2303`, `relaySend` at `SendState.swift:443`, `startThread` at `:471`), accepted, first event, first delta (`WM:2835`), first shown (`onReveal`), last delta, ended. Tags: `ConnectionKind`, outcome, `delta` or `reread` (B4 today, with no first delta), paced, joined or new. Deltas are heard only for the open thread (`WM:2832`), so a turn left midway has no later delta stages.
*Decides:* mostly before the first event, better waiting words, not rendering; delta to shown, the reveal; send to accepted, the relay.

**Test first**, with an unsaved draft and `ScriptedTransport` holding `draft.save`, then `thread.read`, then `draft.read`: each wait lands in its own stage. A stopped turn keeps its outcome.

### F4. MetricKit, a trial only

Headers mark hang diagnostics for macOS 12 and iOS 14; delivery to a Developer ID Mac app is unproven. On a branch, a subscriber in each app target logs counts and duration buckets for a week, with one deliberate hang per device. Readable stacks: propose it properly, with kept dSYMs. Nothing: drop it. Raw payloads carry system text and never enter `InUseReport`.

### Not collected, on purpose

Text, titles, commands, tool or model names, paths, URLs, error words; any thread, turn, item, account or device id, or a hash of one; clock times (they are working hours); typing rhythm; features used.

### README and decisions

`README.md:3`, "There is no telemetry.", stays true: the app sends none of this. State two limits: a system backup copies preferences, and Universal Clipboard can carry a Copy to the owner's other devices. Any upload needs a new decision.

One new decision records the closed list, local only, and the removal rule. It amends none. It follows D-035 (redaction is not proof) by having no field for text; D-252's reveal numbers stand; reuse `Glyph.diagnostics` (D-385).

**Left to the builder:** detecting "settled" if SwiftUI draws in a later turn; the report's real size (if too large, inject a file-backed `LocalPreferences`).

### Owner's questions

1. On in every flavour, `hosted` included? Proposed: yes.
2. Is `/slow` the right name, and does the Mac want a shortcut?
3. Leave `README.md:3` as it is, or add "Performance numbers stay on your device"? Proposed: leave it.
4. May the MetricKit trial run on your devices for a week?

---

