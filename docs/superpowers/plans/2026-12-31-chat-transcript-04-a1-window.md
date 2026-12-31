# Transcript Window Under a Reader Implementation Plan (Order step 4, section A1)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A reader who scrolled back keeps the rows they are reading, "Show" never removes the line that was pressed, and "Show in Transcript" reports what became of it.

**Architecture:** `DenseTranscript.window(_:_:)` becomes one pure rule with two extents, `.latest(n)` (today's) and `.held(place)`. `TranscriptFolds` holds the place, reads the ids last drawn from an unobserved note, and turns the rows drawn into the new count at release. `TranscriptView` only draws the window, keeps one jump task and reports its outcome to the model.

**Tech Stack:** Swift 6, SwiftUI, Observation, Swift Testing, AppKit-hosted views in tests, XCUITest for the iPhone.

**Spec:** `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`, section A1 and "Where the sections disagree, this holds". Read both.

**Branch and dependencies:** one branch, one pull request. Depends on Order step 1 (B1) for `RenderWork`, used by Task 4 only. Order step 3 (F1) lands before it but shares no name with it. Steps 5 to 12 do not have to wait for each other's code here, but step 8 wraps `TranscriptContent.window` and step 9 edits `DenseTranscript.reveal`, so both follow this one.

## Global Constraints

- `heldLimit = 2 * page` (300 rows); `page` stays 150, `tabPage` stays 12. 300 is a choice, not a measurement: say so wherever it is written.
- `.latest(n)` is today's rule unchanged, with its look-back to a user's message. `window(_:shown:)` stays as a one-line wrapper, so the present tests of it are not edited.
- The rule is pure and lives in `DenseTranscript`; views only draw it. `WorkspaceUI` talks only to `WorkspaceClient`.
- Never write observed state in `body`. The note of what was drawn is `@ObservationIgnored`.
- `TranscriptFolds.holds` means `place != nil`: one fact, not two.
- The eager stack (D-237), the scroll anchors and D-426's history reads stay as they are.
- Both forms (`.card` on the Mac, `.line` on the phone) and Reduce Motion are covered by each change.
- Claim no speed. CI gates on counts, never on wall-clock time. The faults are traced, not reproduced, until the failing tests below run.
- The iPhone's scroll view is checked by hand in the Simulator. Do not call it tested otherwise.
- Tests use fixtures only. Run suites one at a time: `./Scripts/test-swift.sh --filter '<Suite>'`.
- Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift`. End each commit message with the attribution trailer in force in your session.

## Review Focus

Inputs A1 implies but does not list a test for, most likely first. Each has its test in the task named.

1. The reader presses "Show" on a line that only the look-back brought in, after the turn they were reading folded: the line stays (Task 3, `openingALineTheLookBackBroughtInKeepsIt`).
2. The reader pressed "Show earlier", then reaches the end of what is drawn while rows still wait below: the top does not move (Task 3, `reachingTheEndAfterShowEarlierDoesNotMoveTheTop`).
3. A reload replaces every row while the view is held: the latest rows are drawn, and the next scroll holds those (Task 3, `aHoldWhoseRowsAreAllGoneTakesTheOnesDrawn`).
4. The iPhone's reader leaves a tab and comes back after a "Show in Transcript": the old jump does not run again (Task 5, `aRequestIsAnsweredOnce`).
5. "Show in Transcript" names an item the transcript does not draw: nothing opens and the window does not grow to the whole thread (Task 5, `aRevealOfARowThatIsNotDrawnLeavesTheWindowAlone`).

## Where the spec and the code differ

Read at `3dd6359d`. These rulings are part of the plan.

- `window(_:_:)` cannot fall back to `.latest(shown)` when no held row survives, since `Place` has no count. `TranscriptFolds.draw` makes that choice. The pure rule falls back to `.latest(page)` so that it is total.
- The spec's `reachedEnd` adds the noted ids to `place.rows` and keeps `earlier`. After "Show earlier" the noted ids include the earlier rows, so `earlier` would be counted twice and the top would move. It takes a new place from the note instead (`earlier = 0`).
- The spec's exception for `toggle` (`earlier > 0`) is too narrow: see Review Focus 1. A toggle takes a new place whenever the first row drawn is not `place.first`, which includes `earlier > 0`.
- `reset()` must not clear the note. It runs from `onChange`, after `body` has drawn the next thread; if nothing it writes changes, `body` does not run again, and an empty note would stop every later hold.
- The spec leaves the announcement's words open. This plan uses "That step is not in the transcript." for both `.missing` and `.notDrawn`. The owner can change it.
- `TranscriptContent.Run` is private, so the identity test needs it internal, with a static maker.

## File Structure

| File | Responsibility |
|---|---|
| Create `Sources/WorkspaceUI/TranscriptWindow.swift` | `extension DenseTranscript`: `page`, `tabPage`, `heldLimit`, `Extent`, `Place`, `Window`, `window` (the first two, `Window` and `window` move here from `DenseTranscript.swift:311-338`) |
| Modify `Sources/WorkspaceUI/DenseTranscript.swift` | `joins`, used by `runs` (888-907); `Destination`, returned by `reveal` (950-982) |
| Modify `Sources/WorkspaceUI/TranscriptView.swift` | `TranscriptFolds` (7-108), the jump (323-352), `TranscriptContent.window` (446-452), `Run` (500-504) |
| Modify `Sources/WorkspaceUI/BackgroundTasks/WorkspaceModel+BackgroundTasks.swift` | `RevealOutcome`, `WorkspaceModel.revealed(_:_:)` |
| Modify `Sources/WorkspaceUI/ThreadsView.swift:180`, `Sources/WorkspaceUI/Tabs/ThreadPager.swift:260` | pass `revealed` |
| Tests | `DenseTranscriptTests`, `StepRowTests`, `TurnLineTests`, `DenseTranscriptViewTests` (`TranscriptScrollTests`), `CardMotionTests`, `BackgroundTasksModelTests`, all in `Tests/WorkspaceUITests/` |

---

### Task 1: The first run keeps its identity as the cut moves

**Files:**
- Create: `Sources/WorkspaceUI/TranscriptWindow.swift`
- Modify: `Sources/WorkspaceUI/DenseTranscript.swift:311-338, 884-907`, `Sources/WorkspaceUI/TranscriptView.swift:472, 500-504`
- Test: `Tests/WorkspaceUITests/StepRowTests.swift` (beside `runsKeepALineAndItsRowsTogether`, line 273)

**Interfaces:**
- Consumes: nothing.
- Produces:
  - `struct DenseTranscript.Window: Equatable, Sendable { var hidden: Int; var entries: [Entry]; var later = 0; var firstRun: String? = nil }`
  - `static func DenseTranscript.joins(_ entry: Entry, after last: Entry) -> Bool`
  - `struct TranscriptContent.Run: Identifiable { var id: String; var entries: [DenseTranscript.Entry] }`, no longer private
  - `static func TranscriptContent.runs(of window: DenseTranscript.Window) -> [Run]`

- [ ] **Step 1: Write the failing test against today's API**

```swift
/// The cut moves through an opened turn as rows arrive: its run is one run all the while.
@Test func theFirstRunKeepsItsIdAsTheCutMovesThroughIt() {
  let firsts = [400, 401, 420].map { count in
    let items = numbered(
      [item("u1", role: .user, type: "userMessage")]
        + (1...count).map {
          item(
            "c\($0)", role: .tool, type: "commandExecution", status: "completed", payload: ["command": "ls"])
        } + [item("a1", role: .assistant, type: "agentMessage", payload: ["text": "Done."])])
    let all = DenseTranscript.entries(items: items, turns: [turn()], open: ["t1"])
    let window = DenseTranscript.window(all, shown: DenseTranscript.page)
    return DenseTranscript.runs(window.entries).first?.first?.id
  }
  #expect(firsts == ["steps-t1", "steps-t1", "steps-t1"])
}
```

- [ ] **Step 2: Run it and see the fault**

Run: `./Scripts/test-swift.sh --filter 'theFirstRunKeepsItsIdAsTheCutMovesThroughIt'`
Expected: FAIL, the ids are `c252`, `c253`, `c272`.

- [ ] **Step 3: Implement**

  - Move `page`, `tabPage`, `Window` and `window(_:shown:)` with their comments to `TranscriptWindow.swift`; add `later` and `firstRun` to `Window`.
  - Extract `joins(_:after:)` from `runs`, and have `runs` use it.
  - `window` sets `firstRun` when it cuts: walk back from the cut while the entry joins the one before it. Nil when the first drawn entry begins its run, and when nothing is cut.
  - `TranscriptContent.runs(of:)` gives the first run `window.firstRun ?? its first entry's id`, every other run its first entry's id. `rows(_:)` draws from it in both branches (with and without the card).

- [ ] **Step 4: Move the test to the new API and add the case that is not cut**

Replace the closure's last line with `return TranscriptContent.runs(of: window).first?.id`, and add to `DenseTranscriptTests`, after `theWindowBeginsAtANearbyUserMessage`:

```swift
@Test func aWindowThatBeginsARunNamesNone() {
  #expect(DenseTranscript.window(rows(400, usersAt: [240]), shown: DenseTranscript.page).firstRun == nil)
  #expect(DenseTranscript.window(rows(20), shown: DenseTranscript.page).firstRun == nil)
}
```

- [ ] **Step 5: Run the suites**

Run: `./Scripts/test-swift.sh --filter 'DenseTranscriptTests|StepRowTests|ClosingRowsTests'`
Expected: PASS, with no other test edited.

- [ ] **Step 6: Lint and commit**

```bash
git add Sources/WorkspaceUI Tests/WorkspaceUITests
git commit -m "Keep the first run's identity as the transcript's cut moves"
```

---

### Task 2: The held extent, as a pure rule

**Files:**
- Modify: `Sources/WorkspaceUI/TranscriptWindow.swift`
- Test: `Tests/WorkspaceUITests/DenseTranscriptTests.swift` ("the window of latest rows", line 975)

**Interfaces:**
- Consumes: Task 1's `Window` and `joins(_:after:)`.
- Produces, in `DenseTranscript`:
  - `enum Extent { case latest(Int); case held(Place) }`
  - `struct Place: Equatable { var first: String; var rows: Set<String>; var earlier = 0 }`
  - `static let heldLimit = 2 * page`
  - `static func window(_ entries: [Entry], _ extent: Extent) -> Window`

- [ ] **Step 1: Write the failing tests**

```swift
private func place(_ range: Range<Int>, earlier: Int = 0) -> DenseTranscript.Place {
  .init(first: "e\(range.lowerBound)", rows: Set(range.map { "e\($0)" }), earlier: earlier)
}

@Test func aHeldPlaceDrawsItsRowsAndAtMostTheLimitBelow() {
  let window = DenseTranscript.window(rows(1_040), .held(place(28..<40)))
  #expect(window.hidden == 28)
  #expect(window.entries.first?.id == "e28" && window.entries.last?.id == "e339")
  #expect(window.later == 700)
  #expect(window.hidden + window.entries.count + window.later == 1_040)
}

@Test func earlierRowsAreCountedFromTheFirstAndLookBackToAUsersMessage() {
  let plain = DenseTranscript.window(rows(400), .held(place(388..<400, earlier: 150)))
  #expect(plain.hidden == 238)
  // Twelve rows give a reach of two.
  let near = DenseTranscript.window(rows(400, usersAt: [236]), .held(place(388..<400, earlier: 150)))
  #expect(near.hidden == 236)
  let far = DenseTranscript.window(rows(400, usersAt: [235]), .held(place(388..<400, earlier: 150)))
  #expect(far.hidden == 238)
}

@Test func aPlaceWithItsFirstRowDoesNotLookBack() {
  #expect(DenseTranscript.window(rows(400, usersAt: [387]), .held(place(388..<400))).hidden == 388)
}

@Test func aPlaceWithNoRowLeftIsTheLatestPage() {
  let gone = DenseTranscript.Place(first: "z", rows: ["z"])
  let all = rows(400)
  #expect(DenseTranscript.window(all, .held(gone)) == DenseTranscript.window(all, .latest(DenseTranscript.page)))
}
```

- [ ] **Step 2: Run and see them fail**

Run: `./Scripts/test-swift.sh --filter 'DenseTranscriptTests'`
Expected: does not compile, `Place` is not defined.

- [ ] **Step 3: Implement `window(_:_:)`**

  - `.latest(n)`: the body of today's `window(_:shown:)`, which becomes `window(entries, .latest(shown))`.
  - `.held(place)`: the start is the index of the first entry whose id is in `place.rows`, less `place.earlier`, not below 0. Look back to a user's message only when `earlier > 0` or that first entry's id is not `place.first`; the reach is `min(page, place.rows.count) / 5`. The end is the last entry whose id is in `place.rows`, plus at most `heldLimit`.
  - The look-back and `firstRun` are each one function, used by both extents.

- [ ] **Step 4: Run and see them pass**

Run: `./Scripts/test-swift.sh --filter 'DenseTranscriptTests|StepRowTests'`
Expected: PASS.

- [ ] **Step 5: Lint and commit**

```bash
git add Sources/WorkspaceUI/TranscriptWindow.swift Tests/WorkspaceUITests/DenseTranscriptTests.swift
git commit -m "Add the held extent to the transcript's window rule"
```

---

### Task 3: A hold keeps its rows, and an opened line outlives it

This is the fix for F1 (rows slide away under a reader) and F2 ("Show" removes its own line).

**Files:**
- Modify: `Sources/WorkspaceUI/TranscriptView.swift:7-108` (`TranscriptFolds`), `446-452` (`TranscriptContent.window`)
- Test: `Tests/WorkspaceUITests/DenseTranscriptTests.swift`, `Tests/WorkspaceUITests/DenseTranscriptViewTests.swift:573` (`TranscriptScrollTests`)

**Interfaces:**
- Consumes: Task 2's `Extent`, `Place`, `heldLimit`, `window(_:_:)`.
- Produces, on `TranscriptFolds`:
  - `func draw(_ entries: [DenseTranscript.Entry]) -> DenseTranscript.Window`
  - `private(set) var place: DenseTranscript.Place?`, `var holds: Bool { place != nil }`
  - `func draws(_ row: String) -> Bool`: whether the note holds the row (Task 5 uses it)
  - `hold()`, `toggle(_:)`, `showEarlier(keeping:)`, `showOlderPage(keeping:)`, `reveal(_:in:)`, `reachedEnd(from:to:)`, `release()`, `reset()` keep their signatures
  - test helper `Hosted.init(_:live:ticker:initialRows:)`, default `DenseTranscript.page`

- [ ] **Step 1: Reproduce both faults with pure tests against today's API**

In `DenseTranscriptTests`:

```swift
@Test func anOpenedTurnKeepsItsLineOnATab() {
  let items = [user("u")] + (1...12).map { command("c\($0)") } + [message("answer", text: "Done.")]
  let folds = TranscriptFolds(initialRows: DenseTranscript.tabPage)
  func drawn() -> [String] {
    ids(DenseTranscript.window(entries(items, turns: [turn()], open: folds.open), shown: folds.shown).entries)
  }
  #expect(drawn() == ["u", "steps-t1", "answer"])
  folds.toggle("t1")
  #expect(drawn().contains("steps-t1"))
  folds.release()
  #expect(drawn().contains("steps-t1"))
}

@Test func rowsArrivingBelowAReaderRemoveNone() {
  let folds = TranscriptFolds(initialRows: DenseTranscript.tabPage)
  func draw(_ count: Int) -> DenseTranscript.Window {
    DenseTranscript.window(rows(count), shown: folds.shown)
  }
  #expect(draw(40).entries.first?.id == "e28")
  folds.hold()
  let after = draw(60)
  #expect(after.entries.first?.id == "e28")
  #expect(after.later == 0)
}
```

- [ ] **Step 2: Reproduce F1 in the hosted transcript**

In `TranscriptScrollTests`, first give `Hosted.init` its `initialRows:` parameter. Then, beside `readingBackIsNotPulledToTheEndByTheStream` (line 1368):

```swift
/// An ended turn whose reply is taller than most of the view.
private func tallTurn(_ number: Int) -> [DisplayItem] {
  let id = "t\(number)"
  let from = number * 100
  return [
    user("u\(number)", turn: id, sequence: from), step("s\(number)", turn: id, sequence: from + 1),
    message(
      "a\(number)", turn: id, sequence: from + 2, text: "Turn \(number) is done.\n\n" + lines(12)),
  ]
}

/// A tab draws twelve rows. Those that arrive below a reader take none away above them.
@Test func readingBackOnATabKeepsTheRowBeingReadInPlace() async throws {
  let detail = ThreadDetail(
    thread: conversation(), turns: (1...5).map { turn($0) } + [turn(6, .running)],
    items: (1...5).flatMap(tallTurn) + [
      user("u6", turn: "t6", sequence: 600), message("m6-0", turn: "t6", sequence: 601, text: "Looking."),
    ], requests: [])
  let view = try Hosted(detail, initialRows: DenseTranscript.tabPage)
  defer { view.close() }
  try await view.scrollToEnd()
  try await view.scroll(to: view.origin - 300)
  #expect(view.folds.holds)
  func read() -> CGRect? { view.frames { ($0.label ?? "").hasPrefix("Turn 5 is done.") }.first }
  let before = try #require(read(), "the row being read is not drawn")

  let height = view.documentHeight
  view.host.detail.items += (1...6).map {
    message("m6-\($0)", turn: "t6", sequence: 601 + $0, text: "Still looking, \($0).")
  }
  try await view.until("the messages are drawn") { abs(view.documentHeight - height) > 1 }
  try await view.settle()
  let during = try #require(read(), "the row being read is gone")
  #expect(abs(during.maxY - before.maxY) <= 0.5, "the messages moved it by \(during.maxY - before.maxY)")

  let grown = view.documentHeight
  view.host.detail.turns[5] = turn(6)
  try await view.until("the messages fold") { abs(view.documentHeight - grown) > 1 }
  try await view.settle()
  let after = try #require(read(), "the row being read is gone")
  #expect(abs(after.maxY - before.maxY) <= 0.5, "the end moved it by \(after.maxY - before.maxY)")
}
```

- [ ] **Step 3: Run and see the faults**

Run: `./Scripts/test-swift.sh --filter 'anOpenedTurnKeepsItsLineOnATab|rowsArrivingBelowAReaderRemoveNone|readingBackOnATabKeepsTheRowBeingReadInPlace'`
Expected: three FAILs on assertions: `steps-t1` missing after the toggle; `e48` instead of `e28`; the row moved or gone after the six messages. Keep this output for the gate record. If the hosted test passes, F1 is not what the spec traced: stop and report before going on.

- [ ] **Step 4: Move the two pure tests to `draw`, and write the rest of the hold's tests**

In the first test `drawn()` becomes `ids(folds.draw(entries(items, turns: [turn()], open: folds.open)).entries)`; in the second `draw(_:)` becomes `folds.draw(rows(count))`. Then add:

```swift
private func tab() -> TranscriptFolds { TranscriptFolds(initialRows: DenseTranscript.tabPage) }
private func atEnd(_ folds: TranscriptFolds) {
  let end = TranscriptEnd(height: 1_000, top: 520, reached: true, away: false)
  folds.reachedEnd(from: end, to: end)
}

/// The turn a reader is in the middle of ends, and its messages fold.
private func aFoldUnderAReader() -> (folds: TranscriptFolds, items: [DisplayItem]) {
  let items = [user("u")] + (1...16).map { message("m\($0)") }
  let folds = tab()
  let running = folds.draw(entries(items, turns: [turn("t1", .running, nil)]))
  #expect(running.entries.first?.id == "m5")
  folds.hold()
  return (folds, items)
}

@Test func aHeldWindowWhoseFirstRowFoldedBeginsAtTheNextThatIsLeft() {
  let (folds, items) = aFoldUnderAReader()
  #expect(ids(folds.draw(entries(items, turns: [turn()])).entries) == ["u", "steps-t1", "m16"])
}

@Test func openingALineTheLookBackBroughtInKeepsIt() {
  let (folds, items) = aFoldUnderAReader()
  _ = folds.draw(entries(items, turns: [turn()]))
  folds.toggle("t1")
  let opened = ids(folds.draw(entries(items, turns: [turn()], open: folds.open)).entries)
  #expect(opened.prefix(2) == ["u", "steps-t1"])
  #expect(opened.last == "m16")
}

@Test func aHeldWindowStopsAtItsLimitAndGoesOnFromThere() {
  let folds = tab()
  _ = folds.draw(rows(40))
  folds.hold()
  #expect(folds.draw(rows(1_040)).later == 700)
  atEnd(folds)
  #expect(folds.holds)
  let next = folds.draw(rows(1_040))
  #expect(next.later == 400)
  #expect(next.entries.first?.id == "e28" && next.entries.last?.id == "e639")
}

@Test func reachingTheEndAfterShowEarlierDoesNotMoveTheTop() {
  let folds = tab()
  _ = folds.draw(rows(400))
  folds.showEarlier(keeping: "e388")
  #expect(folds.draw(rows(1_400)).hidden == 238)
  atEnd(folds)
  let next = folds.draw(rows(1_400))
  #expect(folds.holds && next.hidden == 238 && next.later == 400)
}

@Test func earlierRowsAndAnOlderPageMoveAHeldWindowAlike() {
  let all = rows(400)
  let (pressed, read) = (tab(), tab())
  _ = pressed.draw(all)
  pressed.showEarlier(keeping: "e388")
  // The other's page comes from the Mac, above the rows it had.
  _ = read.draw(Array(all.suffix(100)))
  read.hold()
  #expect(read.draw(all).hidden == 388)
  read.showOlderPage(keeping: "e388")
  for folds in [pressed, read] {
    #expect(folds.draw(all).hidden == 238)
    #expect(folds.shown == 162 && folds.kept == "e388" && folds.holds)
  }
  // A turn among the earlier rows opens: the first row stays.
  let steps = (0..<12).map { DenseTranscript.Entry.item(command("s\($0)")) }
  pressed.toggle("t")
  #expect(pressed.draw(Array(all.prefix(301)) + steps + Array(all.suffix(99))).entries.first?.id == "e238")
}

@Test func anOlderPageUnderAFollowerHoldsNothing() {
  let folds = tab()
  _ = folds.draw(rows(5))
  folds.showOlderPage(keeping: "e0")
  #expect(!folds.holds && folds.kept == nil && folds.shown == 162)
}

@Test func aReleaseKeepsWhatIsDrawnUpToTheLimit() {
  let folds = tab()
  _ = folds.draw(rows(40))
  folds.release()
  #expect(folds.shown == 12)
  folds.hold()
  _ = folds.draw(rows(90))
  folds.release()
  #expect(!folds.holds && folds.kept == nil && folds.shown == 62)
  #expect(folds.draw(rows(90)).entries.first?.id == "e28")
  folds.hold()
  _ = folds.draw(rows(1_000))
  folds.release()
  #expect(folds.shown == DenseTranscript.heldLimit)
  let latest = folds.draw(rows(1_000))
  #expect(latest.later == 0 && latest.entries.count == 300)
  folds.hold()
  folds.reset()
  #expect(folds.shown == 12 && !folds.holds)
  // The rows drawn last are still known, so the next scroll back holds.
  folds.hold()
  #expect(folds.holds)
}

@Test func aHoldWhoseRowsAreAllGoneTakesTheOnesDrawn() {
  func others(_ count: Int) -> [DenseTranscript.Entry] { (0..<count).map { .item(message("z\($0)")) } }
  let folds = tab()
  _ = folds.draw(rows(40))
  folds.hold()
  #expect(folds.draw(others(40)).entries.first?.id == "z28")
  folds.hold()
  #expect(folds.draw(others(50)).entries.first?.id == "z28")
}
```

- [ ] **Step 5: Implement the hold in `TranscriptFolds`**

The note is one `@ObservationIgnored private` value: the first id drawn, the set of ids drawn, and `later`. "Takes a place" below means a new `Place` from the note with `earlier = 0`; with nothing noted it does nothing.

| Call | Effect |
|---|---|
| `draw` | `.held(place)` if any entry's id is in `place.rows`, else `.latest(shown)`. Writes the note. Writes nothing observed. |
| `hold()` | Takes a place if there is none, or if none of `place.rows` is in the note. |
| `toggle(_:)` | Opens or closes as today. Takes a place as `hold()` does, and also when the note's first id is not `place.first`. |
| `showEarlier(keeping:)` | `hold()`, then `place.earlier += page`, `shown += page`, `kept = first`. |
| `showOlderPage(keeping:)` | Held: `showEarlier`. Not held: as today. |
| `reveal(_:in:)` | Grows `shown` as today, then `place` from the ids of `window(entries, .latest(shown))`; `kept = nil`. |
| `reachedEnd(from:to:)` | Keeps its `keeps` test first (D-397). Past it: if the note's `later > 0`, takes a place; else `release()`. |
| `release()` | Not held: nothing. Held: `shown = max(shown, min(rows noted, heldLimit))`, `place = nil`, `kept = nil`. |
| `reset()` | Clears `open`, `place` and `kept`, sets `shown = initialRows`; does not call `release()` and leaves the note. |

Write each observed property only when its value changes. Correct the comments on `holds`, `hold()` and `release()`.

`TranscriptContent.window(_:)` returns `folds.draw(entries)` when `previewLimit` is nil, else `DenseTranscript.window(entries, shown: previewLimit)`, which notes nothing. Keep the function's name: step 8's `project` signpost goes round it.

- [ ] **Step 6: Run the new tests, then every scroll test**

Run: `./Scripts/test-swift.sh --filter 'DenseTranscriptTests|StepRowTests|TurnLineTests'`, then `./Scripts/test-swift.sh --filter 'TranscriptScrollTests'`
Expected: PASS. Unedited and passing among them: `reachingTheTopAsksForOneOlderPageAndKeepsTheReadersPlace`, `aTranscriptTooShortToScrollAsksUntilItFills`, `openingATurnLeavesItsLineWhereItWas`, `openingAStepLeavesItsRowWhereItWas`, `showingAllOfAnOutputHoldsTheView`.

- [ ] **Step 7: Lint and commit**

```bash
git add Sources/WorkspaceUI/TranscriptView.swift Tests/WorkspaceUITests
git commit -m "Keep a reader's rows and the line they opened"
```

---

### Task 4: The release, over the limit and in the card, and the row count

**Files:**
- Modify, only if Step 3 says so: `Sources/WorkspaceUI/TranscriptView.swift` (the two releases that scroll, 284-287 and 318-322)
- Test: `Tests/WorkspaceUITests/DenseTranscriptViewTests.swift`, `Tests/WorkspaceUITests/CardMotionTests.swift`

**Interfaces:**
- Consumes: from Order step 1, `RenderWork.note(_ kind: Kind, _ amount: Int = 1, in thread: String?)`, `RenderWork.counts(of thread: String) -> [Kind: Int]` and the kinds `projections` and `rowsDrawn` (step 1's plan adds `rowsDrawn` already and notes it once per cut in `TranscriptContent.rows(_:)`: do not note it again); Task 3's `Hosted(initialRows:)`, `tallTurn(_:)` and `draws(_:)`.
- Produces: `TranscriptScrollTests.heldPast(_:)`, a test helper.

- [ ] **Step 1: Write the guards for a release over the limit**

These guard the new release. The first two are not a fault today.

```swift
/// A tab held while `count` messages arrive in the running turn, more than the hold draws.
private func heldPast(_ count: Int) async throws -> Hosted {
  let detail = ThreadDetail(
    thread: conversation(), turns: (1...5).map { turn($0) } + [turn(6, .running)],
    items: (1...5).flatMap(tallTurn) + [user("u6", turn: "t6", sequence: 600)], requests: [])
  let view = try Hosted(detail, initialRows: DenseTranscript.tabPage)
  try await view.scrollToEnd()
  try await view.scroll(to: view.origin - 300)
  #expect(view.folds.holds)
  let height = view.documentHeight
  view.host.detail.items += (1...count).map {
    message("m\($0)", turn: "t6", sequence: 600 + $0, text: "Message number \($0).")
  }
  try await view.until("the messages are drawn") { view.documentHeight > height + 1 }
  try await view.settle()
  #expect(view.folds.holds && !view.folds.draws("m\(count)"), "the last one waits below")
  return view
}

private func isAtTheLast(_ view: Hosted, _ count: Int) async throws {
  try await view.until("the hold is released") { !view.folds.holds }
  try await view.settle()
  #expect(view.atEnd || view.atDocumentEnd, "below the viewport: \(view.below)")
  #expect(view.folds.draws("m\(count)") && view.folds.shown == DenseTranscript.heldLimit)
}

@Test func jumpToLatestAfterMoreThanTheLimitArrivedEndsAtTheEnd() async throws {
  let view = try await heldPast(400)
  defer { view.close() }
  #expect(view.press { $0.identifier == "jump-to-latest" })
  try await isAtTheLast(view, 400)
}

@Test func aSendAfterMoreThanTheLimitArrivedEndsAtTheEnd() async throws {
  let view = try await heldPast(400)
  defer { view.close() }
  view.host.sent += 1
  try await isAtTheLast(view, 400)
}
```

Extend `aLongThreadDrawsItsLatestPageAndShowsEarlierInPlace` (line 1334) at its end:

```swift
  // Back to the end: the count grew with the hold, and the row kept at the top is let go of.
  try await view.scrollToEnd()
  try await view.until("the hold is released") { !view.folds.holds }
  try await view.settle()
  #expect(view.folds.kept == nil && view.folds.shown == 2 * DenseTranscript.page)
  #expect(view.atDocumentEnd, "below the viewport: \(view.below)")
```

- [ ] **Step 2: Write the card's case over a page**

In `CardMotionTests`, after `aReaderJustOverTheCardKeepsWhatTheyRead` (line 472). Its fixtures, `goBack`, `goToEnd`, `now` and `text` are that suite's own.

```swift
/// In a thread longer than a page the ended turn folds as the reader returns, and earlier rows come in above.
@Test func aLongThreadsTurnFoldsWithTheReaderAtTheEnd() async throws {
  let names = (1...80).map { "o\($0)" }
  let older = names.flatMap { [F.user("u-\($0)", turn: $0), F.says("r-\($0)", turn: $0, "Older \($0).")] }
  let turns = names.map { F.ended(.completed, $0) } + [F.ended(.completed, "t0")]
  let transport = ScriptedTransport()
  let model = try await model(turns + [F.turn()], older + Self.long + F.working, transport: transport)
  let screen = try await screen(model)
  defer { screen.close() }
  try await screen.until("the card") { screen.has("card-doing") && screen.has("show-earlier") }
  try await Task.sleep(for: .milliseconds(300))
  goBack(screen, by: 160)
  try await screen.until("the way back") { screen.has("jump-to-latest") }
  let turn = F.ended()
  try now(
    model, transport, .turnFinished, ["turn": try JSONValue(encoding: turn)], turns + [turn],
    older + Self.done)
  try await screen.until("no card") { !screen.has("turn-card") }
  #expect(!screen.has("turn-line"))
  for _ in 0..<20 where !screen.has("turn-line") || screen.has("jump-to-latest") {
    goBack(screen, by: 40)
    try await Task.sleep(for: .milliseconds(200))
    screen.window.host.layoutSubtreeIfNeeded()
    goToEnd(screen)
    try await Task.sleep(for: .milliseconds(200))
    screen.window.host.layoutSubtreeIfNeeded()
  }
  try await screen.until("its line") { screen.has("turn-line") && !screen.has("jump-to-latest") }
  let field = try #require(frame(screen, "composer"))
  let reply = try #require(text(screen, "All done"))
  #expect(reply.minY >= 0 && reply.maxY <= field.minY, "\(reply) \(field)")
  await model.disconnect()
}
```

- [ ] **Step 3: Run them, and move the scroll only if they say so**

Run: `./Scripts/test-swift.sh --filter 'TranscriptScrollTests'`, then `./Scripts/test-swift.sh --filter 'ThreadCardViewTests'`
Expected: PASS. If either release test ends short of the end, the scroll read the old layout, as `TranscriptView.swift:253-255` warns: in "Jump to latest" and `onChange(of: sent)` call `folds.release()` at once and `proxy.scrollTo("bottom", anchor: .bottom)` in a `Task { @MainActor in }`, as the shorter viewport's `repinning` does (274-278). Put both in one `private func returnToEnd(_ proxy: ScrollViewProxy)`. Run again: PASS. Note in the gate record which it was.

- [ ] **Step 4: Report the held rows through the counter**

In `TranscriptScrollTests`. The suite's thread id is shared, so this one has its own. It is a guard: it passes once Task 3 is in, and shows that a hold by itself draws no more rows.

```swift
#if DEBUG
  @Test func theRowsATabDrawsAreCounted() async throws {
    var detail = twelveTurns()
    let id = UUID().uuidString
    detail.thread.id = id
    for index in detail.turns.indices { detail.turns[index].threadId = id }
    for index in detail.items.indices { detail.items[index].threadId = id }
    let view = try Hosted(detail, initialRows: DenseTranscript.tabPage)
    defer { view.close() }
    try await view.settle()
    let before = RenderWork.counts(of: id)
    view.folds.hold()
    try await view.settle()
    let after = RenderWork.counts(of: id)
    // SwiftUI may draw more than once: each time it is the twelve rows.
    let times = after[.projections, default: 0] - before[.projections, default: 0]
    #expect(times >= 1)
    #expect(after[.rowsDrawn, default: 0] - before[.rowsDrawn, default: 0] == 12 * times)
  }
#endif
```

A hold and a release each redraw the transcript once, now that `draw` reads `place`. If step 1's `TranscriptWorkTests` budgets show it, report the numbers rather than raise a budget for a token, which must stay at zero projections.

- [ ] **Step 5: Run, lint and commit**

Run: `./Scripts/test-swift.sh --filter 'TranscriptScrollTests|TranscriptWorkTests|MarkdownViewTests'`
Expected: PASS.

```bash
git add Sources/WorkspaceUI Tests/WorkspaceUITests
git commit -m "Guard the transcript's release past its limit"
```

---

### Task 5: A jump has an outcome (F15)

**Files:**
- Modify: `Sources/WorkspaceUI/DenseTranscript.swift:950-982`; `Sources/WorkspaceUI/TranscriptView.swift` (`TranscriptFolds.reveal`, the view's `init`, "Jump to latest" at 284-287, its `onChange`s at 318-334 and `reveal(_:proxy:)` at 338-352); `Sources/WorkspaceUI/BackgroundTasks/WorkspaceModel+BackgroundTasks.swift`; `Sources/WorkspaceUI/ThreadsView.swift:180-184`; `Sources/WorkspaceUI/Tabs/ThreadPager.swift:260-268`
- Test: `DenseTranscriptTests.swift:109-162`, `TurnLineTests.swift:276-295`, `DenseTranscriptViewTests.swift` (`Host` 659, `HostView` 684), `BackgroundTasksModelTests.swift:101-127`

**Interfaces:**
- Consumes: `TranscriptFolds.draws(_:)` from Task 3; `TranscriptReveal`; `WorkspaceModel.announce`.
- Produces:
  - `enum DenseTranscript.Destination: Equatable, Sendable { case row(Reveal), card, missing }`
  - `static func DenseTranscript.reveal(itemId:items:turns:form:holds:) -> Destination`
  - `nonisolated enum RevealOutcome: Equatable, Sendable { case shown, inCard, missing, notDrawn, superseded }`, beside `TranscriptReveal`
  - `TranscriptView.init(… reveal:, revealed: @escaping (TranscriptReveal, RevealOutcome) -> Void = { _, _ in }, older: …)`
  - `func WorkspaceModel.revealed(_ request: TranscriptReveal, _ outcome: RevealOutcome)`

- [ ] **Step 1: Write the failing pure tests**

In `DenseTranscriptTests.swift`, at file scope, `extension DenseTranscript.Destination { var row: DenseTranscript.Reveal? }` (the reveal of `.row`, else nil). The four `#require(DenseTranscript.reveal(…))` calls add `.row`, and `TurnLineTests`' helper becomes `.row?.groups`. Then:

```swift
@Test func revealOfAnUnknownItemIsMissing() {  // was revealOfAnUnknownItemIsNil
  let (items, turns) = revealThread()
  #expect(DenseTranscript.reveal(itemId: "nope", items: items, turns: turns) == .missing)
}

@Test func aRevealOfARowThatIsNotDrawnLeavesTheWindowAlone() {
  let folds = TranscriptFolds(initialRows: DenseTranscript.tabPage)
  _ = folds.draw(rows(400))
  folds.reveal(.init(groups: ["t1"], rowId: "gone"), in: rows(400))
  #expect(folds.shown == 12 && folds.open.isEmpty && !folds.holds)
  #expect(!folds.draws("gone"))
}
```

In `TurnLineTests.aCommandIsRevealedInItsStep` the last line becomes:

```swift
  #expect(
    DenseTranscript.reveal(itemId: "c1", items: F.numbered(F.working), turns: [F.turn()], form: .card)
      == .card)
```

- [ ] **Step 2: Write the failing model test**

In `BackgroundTasksModelTests`, after `revealInTranscriptAsksForTheLaunchingStep`:

```swift
@Test func aStepThatCannotBeShownIsSaidForTheNewestRequestOnly() async throws {
  let task = BackgroundTaskFixture.task("a", displayItemId: "i1")
  let (model, _) = try await open(tasks: [task])
  var heard: [String] = []
  model.announce = { heard.append($0) }
  model.revealInTranscript(task)
  let old = try #require(model.transcriptReveal)
  model.revealInTranscript(task)
  let new = try #require(model.transcriptReveal)
  model.revealed(old, .missing)
  for outcome in [RevealOutcome.shown, .inCard, .superseded] { model.revealed(new, outcome) }
  #expect(heard.isEmpty)
  model.revealed(new, .missing)
  model.revealed(new, .notDrawn)
  #expect(heard == Array(repeating: "That step is not in the transcript.", count: 2))
  await model.disconnect()
}
```

- [ ] **Step 3: Write the failing hosted tests**

Give `Host` `var reveal: TranscriptReveal?` and `var outcomes: [RevealOutcome] = []`, have `HostView` pass both (`revealed: { _, outcome in host.outcomes.append(outcome) }`), and give `Hosted` `func layout() { root.layoutSubtreeIfNeeded() }`, which lets the view see a change without giving a waiting task its turn.

```swift
private func asks(_ item: String, _ serial: Int) -> TranscriptReveal {
  TranscriptReveal(threadId: Self.thread, itemId: item, serial: serial)
}

@Test func theNewestOfTwoRevealsWins() async throws {
  let view = try Hosted(twelveTurns())
  defer { view.close() }
  try await view.settle()
  view.host.reveal = asks("s1-1", 1)
  view.layout()
  view.host.reveal = asks("s2-1", 2)
  view.layout()
  try await view.until("both outcomes") { view.host.outcomes.count == 2 }
  try await view.settle()
  #expect(view.host.outcomes == [.superseded, .shown])
  let window = try #require(view.scroll.window)
  let viewport = window.convertToScreen(view.scroll.convert(view.scroll.bounds, to: nil))
  let row = try #require(
    view.frames { $0.identifier == "step-row" && ($0.label ?? "").hasSuffix("--filter s2-1") }.first)
  #expect(viewport.contains(row), "\(row) is not in \(viewport)")
}

@Test func aRequestIsAnsweredOnce() async throws {
  let view = try Hosted(twelveTurns())
  defer { view.close() }
  let request = asks("s1-1", 1)
  view.host.reveal = request
  try await view.until("the outcome") { view.host.outcomes == [.shown] }
  // An iPhone tab that is left and shown again has its request taken away and given back.
  view.host.reveal = nil
  try await view.settle()
  view.host.reveal = request
  try await view.settle()
  #expect(view.host.outcomes == [.shown])
  // The jump is over: a send has none to end.
  view.host.sent += 1
  try await view.until("the hold is released") { !view.folds.holds }
  try await view.settle()
  #expect(view.host.outcomes == [.shown])
}

@Test func aJumpToAnUnknownStepSaysSoAndMovesNothing() async throws {
  let view = try Hosted(twelveTurns())
  defer { view.close() }
  try await view.settle()
  let origin = view.origin
  view.host.reveal = asks("nope", 1)
  try await view.until("the outcome") { !view.host.outcomes.isEmpty }
  try await view.settle()
  #expect(view.host.outcomes == [.missing] && !view.folds.holds)
  #expect(abs(view.origin - origin) <= 0.5)
}

/// A send, or another thread, ends a jump that has not come to its row.
@Test(arguments: [true, false]) func aJumpEndsWhenTheReaderGoesElsewhere(bySending: Bool) async throws {
  let view = try Hosted(twelveTurns())
  defer { view.close() }
  try await view.settle()
  view.host.reveal = asks("s1-1", 1)
  view.layout()
  if bySending { view.host.sent += 1 } else { view.host.detail.thread.id = "other" }
  view.layout()
  try await view.until("the outcome") { !view.host.outcomes.isEmpty }
  try await view.settle()
  #expect(view.host.outcomes == [.superseded] && !view.folds.holds)
}
```

- [ ] **Step 4: Run and see them fail**

Run: `./Scripts/test-swift.sh --filter 'DenseTranscriptTests|TurnLineTests|BackgroundTasksModelTests|TranscriptScrollTests'`
Expected: does not compile, `Destination` and `RevealOutcome` are not defined.

- [ ] **Step 5: Implement**

  - `DenseTranscript.reveal`: no such item gives `.missing`; work the card's turn holds gives `.card`.
  - `TranscriptFolds.reveal(_:in:)` does nothing when `entries` lacks `rowId`.
  - `TranscriptView` keeps `@State private var jump: (request: TranscriptReveal, task: Task<Void, Never>)?` and the last request it took. `onChange(of: reveal)` ignores a request equal to the last taken. `.card` reports `.inCard` and `.missing` reports `.missing` at once.
  - One `private func endJump()` cancels the task, reports `.superseded` for its request there and then (so outcomes keep the requests' order), and clears `jump`. A new request, "Jump to latest", a send and another thread call it first.
  - The task: `await Task.yield()`, then while `!folds.draws(rowId)` wait 16 ms, at most `private static let jumpTurns = 10` times; it returns silently whenever it is cancelled. Drawn: `scrollTo(rowId, anchor: .center)` and `.shown`. Else `.notDrawn`. It clears `jump` before it reports either, so a later send does not report `.superseded` for a jump that is over. It waits by sleeping since a row of yields can come round again before the run loop lays anything out; ten is a choice. `.shown` means the scroll was asked for: say so in the enum's comment.
  - `WorkspaceModel.revealed`: ignores a request whose `serial` is not `transcriptReveal?.serial`; for `.missing` and `.notDrawn` calls `announce("That step is not in the transcript.")`; nothing visible changes.
  - `ThreadsView` and `ThreadPager` pass `revealed: model.revealed`. `ThreadCardView.swift:85-88` is unchanged.

- [ ] **Step 6: Run and see them pass**

Run the command of Step 4, then `./Scripts/test-swift.sh --filter 'ThreadCardViewTests'`, whose suite `CardMotionTests.swift` and `CardRequestViewTests.swift` extend (`aStepAskedForComesIntoViewInTheCard`, `aStepAskedForComesIntoViewInAnEndedTurn`, `aReaderElsewhereKeepsATurnWhenTheNextBegins`).
Expected: PASS.
If `theNewestOfTwoRevealsWins` or `aJumpEndsWhenTheReaderGoesElsewhere` reports only `[.shown]`, SwiftUI joined the two changes and one layout pass did not deliver the first: after setting the first request call `view.layout()` until `view.folds.open` contains `t1`, ten times at most, without awaiting.

- [ ] **Step 7: Lint and commit**

```bash
git add Sources/WorkspaceUI Tests/WorkspaceUITests
git commit -m "Report what became of Show in Transcript"
```

---

### Task 6: The iPhone, the records and the pull request

**Files:**
- Create: `docs/decisions/D-NNN-the-transcripts-window-under-a-reader.md`, `docs/verification/<date>-the-transcripts-window-under-a-reader.md`
- Modify: `AGENTS.md` (Layout), `docs/milestones.md` (beside the activity line's entry, line 745)

**Interfaces:**
- Consumes: everything above.
- Produces: the decision number, which later plans cite for `Extent`, `Place` and `heldLimit`.

- [ ] **Step 1: Run the full suite and build the iPhone app**

Run: `./Scripts/test-swift.sh`, then `./Scripts/generate-project.sh && xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'`
Expected: every test passes; `BUILD SUCCEEDED`.

- [ ] **Step 2: Run the iPhone's tab tests**

Run: `./Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/TabStripTests`
Expected: PASS, with `testLargeTabOpensAtLatestAndCanShowEarlier` among them.

- [ ] **Step 3: Check the iPhone's scroll view by hand in the Simulator**

On a thread with a running turn, in its tab. Record what was seen for each, or that it was not done:

1. Scroll back to an ended turn while messages arrive, until the running turn ends: the text being read stays where it is.
2. Press "Show" on an ended turn of twelve or more steps: its line, with "Hide", stays. Scroll to the end: the line is still in the transcript above.
3. "Show earlier", then "Show" on a turn among those rows: the first row stays.
4. "Show in Transcript" from the Background page, then leave the tab and come back: the transcript does not jump again.
5. The same for a step whose history is still on the Mac: nothing on the screen moves or changes. The Simulator has no VoiceOver, so record that the spoken sentence was not heard; `aStepThatCannotBeShownIsSaidForTheNewestRequestOnly` is what covers it.

- [ ] **Step 4: Write the decision**

Use the log's format (`AGENTS.md`, "Decisions and gate records"), with `D-NNN` until the pull request opens. It says:

- Amends D-255: "A window cut inside an opened turn or agent is accepted" no longer stands. What remains: a line more than 300 rows from the end goes behind "Show earlier" once the reader returns to the end.
- Amends D-237: the window is the latest rows only while following, and a hold can leave the count above one page.
- Amends D-334: the twelve rows are where a tab starts, and a hold can raise them.
- Amends D-233: reaching the end of the drawn rows releases the hold only when nothing is left out below.
- D-426 stands: only what `showOlderPage` does with a page changes.
- 300 is a choice, not a measurement. D-237 recorded about 510 ms to lay out 300 rows in a debug build, and there is no release or device figure.
- The rulings under "Where the spec and the code differ" above that changed the rule: a new place at the end of the drawn rows and at a toggle.
- `.shown` means a scroll was asked for. A step that cannot be shown is announced to VoiceOver; whether the screen should say so is the owner's open question.
- Not covered: rows above the reader but inside the window that change height (a rewrap, rotation, text size, a turn above folding on the iPhone) still move the text.

- [ ] **Step 5: Write the gate record, `AGENTS.md` and the milestone**

- The gate record holds Task 3 Step 3's failing output, the passing runs, whether Task 4 Step 3 moved the scroll, `rowsDrawn` for a tab at rest, and Step 3's list.
- `AGENTS.md`, in the Layout entry that names `DenseTranscript.swift`: "`Sources/WorkspaceUI/TranscriptWindow.swift` is the one rule for which rows a transcript draws (`DenseTranscript.window`: `.latest(n)` while following, `.held(place)` under a reader, at most `heldLimit` rows below theirs; D-NNN). `TranscriptFolds` holds the place and notes what was drawn, unobserved; nothing else sets how many rows show. `DenseTranscript.reveal` says where a step is (`Destination`), and `TranscriptView` reports each 'Show in Transcript' as a `RevealOutcome`."
- `docs/milestones.md`: one checked line that says fixture-tested, and by hand in the Simulator only for what Step 3 did.
- `Scripts/ci_scope.py` needs no change: the new source and every test are under paths that already select the Apple jobs. No suite is added, so `Scripts/test-swift.sh` needs none either.

- [ ] **Step 6: Take the number, check and open the pull request**

Run: `Scripts/docs-index.sh --next`; rename the decision file and replace `D-NNN` in it, `AGENTS.md`, `docs/milestones.md` and the gate record. Then `Scripts/docs-index.sh --check` and `swift format lint --strict --recursive Sources Tests Apps Package.swift`.
Expected: both exit 0, and `grep -rn "D-NNN" AGENTS.md docs/decisions docs/verification docs/milestones.md` finds nothing this branch added.

```bash
git add AGENTS.md docs
git commit -m "Record the transcript's window under a reader"
```

The pull request's text says that the faults were first reproduced by the tests of Task 3, that no speed is claimed, and what was not checked on an iPhone.
