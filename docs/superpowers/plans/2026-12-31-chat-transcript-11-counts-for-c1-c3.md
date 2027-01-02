# Counts for the Three Suspicions c1 to c3 Implementation Plan (Order step 11)

Amended 2027-01-02 for what landed since (D-436 to D-453); CI's runs take the place of the five local ones.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Say by count, for each of three suspected costs on the Mac, whether it is there: rewrapping as a side column slides (c1), measuring the whole draft (c2), and splitting a waiting file change again at each key (c3).

**Architecture:** Three hosted tests, c1's and c2's first written with the spec's "not confirmed" threshold, so running them gives the verdict. c3's has its verdict from step 1's record and is held to that step's key-press budget by `RenderWork.diffSplits`. c2 adds two DEBUG numbers to the Mac editor's coordinator. c1 adds a DEBUG recorder the test puts in the environment.

**Tech Stack:** Swift 6.2, SwiftUI, AppKit, `Synchronization`, Swift Testing, Python `unittest`. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`: Order step 11; section C, "Three suspicions: count first, design no fix"; "Where the sections disagree, this holds" (the c1 to c3 ruling); the last row of section E's table.

**Depends on:** step 1 (`RenderWork`, `TranscriptWorkload`, `WorkloadModel`, `TranscriptBudget`, `TranscriptWorkTests`) and step 4 (A1's hold). Steps 8 to 10 (pull requests 564, 565 and 566; D-448, D-449, D-453) are open. This branch, `blove/chat-transcript-11-counts`, was cut from step 10's head, `cb2bd60c`. Merge `main` in once the three have landed, before this merges. Read no verdict from a CI run until those three have passed CI, or a fault of theirs reads as one of c1 to c3. The record names the base. One branch, one pull request.

## Global Constraints

- **No fix is made or designed here.** "If not confirmed, record that and stop." A confirmed suspicion gets its own short design later (section E), which starts from the test left here. This plan therefore has no failing-test-then-fix cycle: the failing assertion is the finding.
- Every suspicion is traced, not reproduced. Claim counts, never speed.
- Counters are DEBUG only. There is no reset: read before and after and subtract. Every counting test uses its own thread id, never `t1`. They are for tests alone: no `InUseReport` field and no signpost. Prints and failure messages hold numbers, never the draft or the file.
- No behaviour changes, and no new work in a Debug app when no test is recording.
- `TranscriptWorkTests` and `ComposerTextViewTests` never call `SystemMotion.on()`. The c1 suite does, so it is listed under `movement` in `Scripts/test-swift.sh`.
- Fixtures and fake transports only. No assertion reads a clock.
- **The Mac is held by another session: nothing is built or run here.** Locally only these run: `swift format lint`, `python3 -m unittest discover -s Scripts/tests -p 'test_*.py'` (it stubs `swift`), `Scripts/docs-index.sh --check`, `Scripts/check_target_dependencies.py` (it reads the package's manifest and builds no target), `Scripts/ci_scope.py` and `git diff --check`. CI is the first compile and the only run.
- CI covers the Debug suites and the Debug builds of both apps. It has no Release build of `WorkspaceUI`: that waits for a free Mac, as does any local iPhone build, and neither holds the merge. No step needs Instruments, a recording or the app opened.
- **The Swift in this plan is uncompiled text.** Where a block does not fit the code, keep what it is for and say so.
- Tests, on a free Mac only: `./Scripts/test-swift.sh --filter '...'`, one run at a time. Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift`. Stage files by name. Trailer: `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`.
- `UI/` is `Sources/WorkspaceUI/`; `UT/` is `Tests/WorkspaceUITests/`.

## How a verdict is kept

Each test of c1 and c2 is written with the threshold in the middle column, and c3's with its budget. After the measuring run (below), do what the last column says, and put the numbers in the gate record either way.

| | Not confirmed when | If confirmed |
|---|---|---|
| c3 | `diffSplits` per key is 0 | Already confirmed by step 1's record (3 a key). The assertion is the budget for its event (Task 1, Step 4) |
| c2, key | at most 1 `height` measure per key | `keyPressMeasures` becomes the largest count of the two CI runs. Whoever improves it lowers it |
| c2, tick | 0 measures on a tick with the draft unchanged | `tickMeasures` becomes the largest count of the two CI runs for one reveal, rounded up. The same |
| c1, widths | at most 2 distinct text widths in one slide | The threshold assertion goes: how many steps a slide draws depends on the machine. The control and the end widths stay |
| c1, held row | the first visible row moved at most 0.5 pt | The assertion goes inside `withKnownIssue("c1, D-NNN")`. It does not depend on frames, and whoever fixes it is told, since the test then fails until the wrapper is taken away. If one CI run moved and the other did not, add `isIntermittent: true` and say in the record that the movement is not steady |

**With no free Mac, CI measures.** The two CI runs below stand for five local ones. The controller does this after Tasks 1 to 3, and with it the steps marked *(after the measuring run)*.

1. Commit Tasks 1 to 3, each with its thresholds as written (c3 at its budget), and push one draft pull request. This is the measuring run. It may be red, and a red c1 or c2 threshold is a finding. `--ci` goes on after a batch that fails, so one run gives every count.
2. Read the printed `c1`, `c2` and `c3` lines in the "Swift package tests" log. Any other failure is a fault, not a verdict.
3. Edit the thresholds by the table and push. This second run is the second sample and must be green. If a count comes out higher in it, take the higher one, say so, and push again.

A width run that prints "not judged" is no verdict. If neither run judges the slide at 10 turns, and none at 60 turns confirms c1, record c1's widths as "not judged, waits for a free Mac", never as "not confirmed". The held row does not depend on frames, so CI judges it, and it alone can confirm c1.

## Rulings of 2027-01-02

- **Two CI runs, not five local ones.** They are on GitHub's runner, not on a named Mac, and the record says so.
- **c3 is not open any more.** D-432's record has 3 splits a key where the spec allows none. Task 1 holds the same for a typed key and a large `Write`.
- **No budget is raised.** D-432 forbids it, so a typed key that costs more gets a budget of its own. `keyPressMeasures` and `tickMeasures` begin as the spec's thresholds and not as measured budgets: the measuring run may set them above that, and from then on they only go down.
- **Nothing is seen to fail first** but the case in `test_swift_batches.py`. Write no stand-in and push no test ahead of its counter; the record says it.
- **That the counters compile out in Release is known by reading**, until a Mac is free.
- **A tick whose control moved is "not judged"**, like a slide with no frames, and never "not confirmed".
- **D-438's held window changes nothing for c1:** a reader who went back keeps the rows that were drawn, and a page is still 150 rows.
- **The record is finished by a commit of its own** after the green run, since its links and last counts do not exist before.

## What the code says that the spec does not

Read at `3dd6359d`, where the spec's line anchors held, and again at `cb2bd60c`: `ComposerTextView.swift`, `ComposerField.swift` and `ComposerView.swift` have not changed; places in `TranscriptView.swift`, `MacShell.swift` and `CardRequest.swift` moved. These points were open or off:

1. **c3's place.** Section C says `CardRequestViewTests`; the ruling puts the count in B1's key-press budget, so it goes in `TranscriptWorkTests` and is held to the budget that is there, not to a second one. `CardRequestViewTests` is also an extension of `ThreadCardViewTests`, whose model hardcodes `t1`.
2. **"Lines split" needs no counter.** `FileChange.init` splits the whole difference, so lines are `diffSplits` times 5,000 for a `Write` of 5,000 lines. A `Write` is split once in `FileChange.init`; an `Edit` is split there and in `signed` before it (`CardRequest.swift:170-178`), which `diffSplits` counts as one.
3. **c2 names two layouts and counts one.** SwiftUI's hidden one-line `Text` (`ComposerField.swift:154-156`) has no call to count. The verdict is on `height` alone. The record says that a changed draft is laid out there too.
4. **c1's count depends on the machine.** The slide runs for 0.22 s by the clock. D-237 recorded about 160 ms to lay out 100 rows in a Debug build, so 150 rows may draw one step or none on the way and look unconfirmed. The width test therefore runs at 30 and at 150 rows, either of which confirms, and reads the column's own width too. If the column drew no step on the way, that run says nothing.
5. **Where the width is read.** The `VStack` inside `TranscriptContent.body`, before its padding: its last child, `Color.clear` with id `bottom`, takes the whole width, so the stack is exactly as wide as the text's room. With the sidebar at 240 and the panel at 300, a 1200 pt window goes from 672 to 612 pt of text, and a 1600 pt window stays at 672.
6. **`onGeometryChange`'s transform is `@Sendable`** and not on the main actor, so it cannot call `RenderWork`. The recorder has a lock of its own.
7. **Scroll bars take width.** On a Mac set to always show them the transcript's bar narrows the column, and the widths of point 5 no longer hold. The test sets overlay scrollers itself, as `SidebarViewsTests.aScrollBarNarrowsTheChip` does.

## Review Focus

1. The owner types in a draft of many lines, not one paragraph: it is counted too, since the field's shape differs. Pinned in Task 2.
2. A reply streams while the field is empty: no measure either. Pinned in Task 2.
3. A key is pressed while the change waits: the letter lands and the card still says how much would change. Pinned in Task 1.
4. A reader at the end as the panel opens: still at the end. Pinned in Task 3.
5. The panel is opened and closed again under a held reader: the row is back where it was. Pinned in Task 3.

---

### Task 1: c3, a waiting file change and a key press

> **Nothing is built or run here.** The Mac is held, so CI is the first compile and the only run, and no test can be seen to fail first. Steps marked *(after the measuring run)* are the controller's, once Tasks 1 to 3 are pushed: the task ends without them. The Swift below is uncompiled text: where it does not fit the code, keep what it is for and say so. `UI/` is `Sources/WorkspaceUI/`, `UT/` is `Tests/WorkspaceUITests/`.

c3 is already confirmed for an `Edit` and a draft set by the test: 3 splits a key in five equal runs (D-432), where the spec allows none. This task holds the same for a typed key and a `Write` of 5,000 lines, and checks that a key makes no card and no order. A count of 0 would contradict that record: explain it before writing "not confirmed".

**Files:**
- Modify: `UT/TranscriptWorkTests.swift` (from step 1; a new number in `TranscriptBudget` only if Step 4 says so)

**Interfaces:**
- Consumes from step 1: `RenderWork.counts(of:)`, kinds `diffSplits`, `cards`, `projections` and `orders` (step 9); `TranscriptWorkload(seed:turns:toolsPerTurn:textLength:mix:)`; `WorkloadModel` (`workload`, `transport`, `model`, `isAtRest`); `TranscriptBudget.keyPressDiffSplits`; the suite's private `hosted(_:_:)`, `settled(_:_:quiet:)`, `counts(_:)`, `spent(_:_:_:)` and `editor(in:)`. At HEAD: `HostedScreen`, `ScriptedTransport.setRead`, `emit`.
- Produces: `press(_ text: String, in screen: HostedScreen) throws`, private to the suite, for Task 2; c3's verdict. A later fix lowers the budget this test is held to, to 0.

- [ ] **Step 1: Write the test** in `TranscriptWorkTests`. Uncompiled:

```swift
/// c3: Claude waits to write a file of 5,000 lines while the owner types. Each split is of the whole file.
@Test func aKeySplitsAWaitingWriteWithinItsBudget() async throws {
  let work = TranscriptWorkload(seed: 9, turns: 4, toolsPerTurn: 3, textLength: 40, mix: .tools)
  try await hosted(work) { screen, live in
    var read = live.workload.detail
    let turn = try #require(read.turns.last)
    let file = (1...5_000).map { "line \($0)" }.joined(separator: "\n")
    let request = RuntimeRequest(
      id: "write", nativeRequestId: "n-write", threadId: read.thread.id, turnId: turn.id,
      adapterGeneration: 1, kind: .toolPermission,
      payload: [
        "answerable": true,
        "request": [
          "toolName": "Write", "input": ["file_path": "/tmp/long.txt", "content": .string(file)],
        ],
      ], createdAt: read.thread.updatedAt, updatedAt: read.thread.updatedAt)
    read.requests.append(request)
    live.transport.setRead(read)
    live.transport.emit(
      AdapterEvent(
        kind: .runtimeRequestOpened, connectionId: read.thread.connectionId, threadId: read.thread.id,
        turnId: turn.id, nativeIds: ["requestId": request.nativeRequestId], adapterGeneration: 1,
        payload: ["runtimeRequest": try JSONValue(encoding: request)]))
    try await screen.until("the answer to open") { screen.element("allow-once")?.enabled == true }
    try await settled(screen, live, quiet: .seconds(2))
    // The first key also gives the field something to send.
    try press("a", in: screen)
    try await settled(screen, live)
    var keys: [Int] = []
    for key in ["b", "c", "d", "e"] {
      let spent = try await spent(screen, live) { try press(key, in: screen) }
      keys.append(spent[.diffSplits, default: 0])
      for kind in [RenderWork.Kind.projections, .cards, .orders] {
        #expect(spent[kind, default: 0] == 0, "\(kind)")
      }
    }
    print("c3: \(keys) splits a key")
    let most = try #require(keys.max())
    #expect(most <= TranscriptBudget.keyPressDiffSplits, "\(keys) splits a key, of 5,000 lines each")
    #expect(live.model.composerText == "abcde")
    // The label's number is written with the locale's separator.
    let said = screen.elements.first { $0.identifier == "card-file" }?.label?.filter { $0.isNumber || $0.isLetter }
    #expect(said?.contains("5000added") == true)
  }
}
```

  - `hosted` hosts with Reduce Motion off and a visible window, rests for two seconds, checks `lastError`, closes and disconnects. The request is added as `aPlanToApproveIsParsedOnce` adds its own. The quiet of two seconds puts the redraw at the end of the card's hold (1.35 s) behind the count, as in step 1.
  - `press(_:in:)` is a new private helper: it finds the window's `ComposerNSTextView` by the suite's `editor(in:)` and calls `insertText(_:replacementRange: textView.selectedRange())`, so the text arrives by `textDidChange` as a key's does.
  - An approval gives the field no question to answer (`FieldAsk` has no target), so no answer hold ends inside a counted key.

- [ ] **Step 2: Check the counter first.** Before the first key, add `#expect(counts(live)[.diffSplits, default: 0] > 0)`: the card itself has split the file. Without it a zero per key would prove nothing.

- [ ] **Step 3: Run** *(after the measuring run)*. CI is the run (see "With no free Mac"). A failure on `.projections`, `.cards` or `.orders` is no verdict: stop and report it. By reading, the splits come from `ComposerView.inView` (`UI/ComposerView.swift:119-122`), which runs for the placeholder (331), the `DraftKey` (248), `canSend` and the button.

- [ ] **Step 4: Keep the verdict** *(after the measuring run)*. At or under the budget: keep it, and record "confirmed, 3 a key by D-432, N here". Over it: leave `keyPressDiffSplits` alone, since budgets only go down and another test uses it. Add `TranscriptBudget.typedKeyDiffSplits`, a first measurement of another event, hold this test to it, and say in the record that a typed key costs more than set text.

- [ ] **Step 5: Run the whole suite** *(after the measuring run)*. `TranscriptWorkTests` is in CI's `motion` batch. Expected: PASS in the second run.

- [ ] **Step 6: Commit** `test(composer): count the splits of a waiting write for each key`

### Task 2: c2, measuring the draft

> **Nothing is built or run here.** The Mac is held, so CI is the first compile and the only run, and no test can be seen to fail first. Steps marked *(after the measuring run)* are the controller's, once Tasks 1 to 3 are pushed: the task ends without them. The Swift below is uncompiled text: where it does not fit the code, keep what it is for and say so. `UI/` is `Sources/WorkspaceUI/`, `UT/` is `Tests/WorkspaceUITests/`.

**Files:**
- Modify: `UI/ComposerTextView.swift:104-136` (`Coordinator`)
- Modify: `UT/ComposerTextViewTests.swift`, `UT/TranscriptWorkTests.swift`

**Interfaces:**
- Consumes: Task 1's `press(_:in:)`; in `TranscriptWorkTests`, steps 1 to 10's private `made(_:turns:)`, `Reply`, `hosted(_:_:)`, `stream(_:to:_:_:)`, `drain(_:_:)`, `pass(_:)`, `editor(in:)` and `settled(_:_:quiet:)`; `MessageStreamStore.pacing` and `revision`; `ComposerTextViewTests`' own `host(_:)`, `settle(_:)`, `editor(in:)`.
- Produces, inside `#if DEBUG`, `ComposerTextView.Coordinator.measured` (uncompiled):

```swift
/// How often the draft was laid out to find its height, and how much of it, for tests.
struct Measured: Equatable { var calls = 0; var characters = 0 }
private(set) var measured = Measured()
```

  and `TranscriptBudget.keyPressMeasures`, `TranscriptBudget.tickMeasures`. Not a `RenderWork` kind: the editor knows no thread, and like `madeChunks` (`CodeFence.Colours`) the number belongs to an object the test's own window made. The comment over `TranscriptBudget` says when its numbers were measured: give the two new ones a line of their own, which says they start at the spec's thresholds.

- [ ] **Step 1: Write the key test** in `ComposerTextViewTests`, inside `#if DEBUG`. Uncompiled:

```swift
/// A draft of `characters`: one paragraph, or a line break every 80 characters.
private func long(_ characters: Int, lines: Bool) -> String {
  String((0..<characters).map { at -> Character in lines && at % 80 == 79 ? "\n" : at % 6 == 5 ? " " : "a" })
}

/// c2: one key lays the whole draft out once, whatever its length.
@Test(arguments: [1_024, 16_384], [false, true])
func aKeyMeasuresTheDraftOnce(_ size: Int, _ lines: Bool) async throws {
  let draft = Draft()
  draft.text = long(size, lines: lines)
  let window = host(draft)
  defer { window.window.close() }
  await settle(window)
  let textView = try #require(editor(in: window.host))
  let coordinator = try #require(textView.delegate as? ComposerTextView.Coordinator)
  try #require(textView.string.count == size)
  #expect(coordinator.measured.calls > 0)
  var keys: [Int] = []
  for typed in 1...4 {
    let before = coordinator.measured
    textView.insertText("b", replacementRange: textView.selectedRange())
    await settle(window)
    let calls = coordinator.measured.calls - before.calls
    #expect(coordinator.measured.characters - before.characters == calls * (size + typed))
    keys.append(calls)
  }
  #expect(draft.text.count == size + 4)
  // A changed draft has to be measured.
  #expect(keys.allSatisfy { $0 >= 1 })
  print("c2 key \(size) lines \(lines): \(keys) measures")
  let most = try #require(keys.max())
  #expect(most <= TranscriptBudget.keyPressMeasures, "\(keys) measures a key at \(size), lines \(lines)")
}
```

- [ ] **Step 2: Write the tick test** in `TranscriptWorkTests`, with the steps and helpers of `aTokenReachesOneBlock`. Uncompiled:

```swift
/// c2: a reply that grows does not measure a draft that does not.
@Test(arguments: [0, 1_024, 16_384]) func aTickLeavesTheDraftUnmeasured(_ size: Int) async throws {
  let workload = made(turns: 4)
  let reply = try Reply(workload)
  try await hosted(workload) { screen, live in
    live.model.composerText = String((0..<size).map { at -> Character in at % 6 == 5 ? " " : "a" })
    try await settled(screen, live)
    try await stream(reply.opening, to: reply.native, screen, live)
    try await settled(screen, live)
    #expect(live.model.streams.pacing == .paced)
    let textView = try #require(editor(in: screen.window.host))
    let coordinator = try #require(textView.delegate as? ComposerTextView.Coordinator)
    try #require(textView.string.count == size)

    // The control: with no delta the field is not measured, though the running turn's clock is drawn each second.
    var last = coordinator.measured
    var passes = 0
    try await screen.until("the field to rest") {
      let now = coordinator.measured
      passes = now == last ? passes + 1 : 0
      last = now
      return passes >= 10
    }
    let end = ContinuousClock.now + .seconds(2)
    while ContinuousClock.now < end { await pass(screen) }
    let moved = coordinator.measured.calls - last.calls
    print("c2 tick \(size): \(moved) measures with no delta")
    #expect(moved == 0, "the control")

    let before = coordinator.measured
    let revision = live.model.streams.revision
    try await stream(reply.rest, to: reply.native, screen, live)
    await drain(screen, live)
    try await settled(screen, live)
    let reveals = live.model.streams.revision - revision
    let calls = coordinator.measured.calls - before.calls
    print("c2 tick \(size): \(calls) measures, \(reveals) reveals")
    #expect(reveals > 0)
    #expect(live.model.composerText.count == size)
    #expect(calls <= TranscriptBudget.tickMeasures * reveals, "\(calls) measures in \(reveals) reveals at \(size)")

    // The zero was not a dead counter's.
    let untyped = coordinator.measured.calls
    try press("b", in: screen)
    try await settled(screen, live)
    #expect(coordinator.measured.calls > untyped)
  }
}
```

  - It expects `.paced` after the opening deltas: an immediate store reveals with no tick, and a zero would prove nothing.
  - **The control.** `settled` watches `RenderWork` alone, so the test waits also until `measured` has stayed the same for ten passes, and then makes passes with no delta for at least two seconds. The running turn's clock (`ActivityClock`, drawn by the card) redraws once a second, so a shorter control could miss it. If the control moves, something other than a tick measures the field: report it, and record the tick as not judged. For the green run the failed `#expect` then becomes a `guard` that prints "not judged" and returns.
  - Budgets start at the spec's thresholds: `keyPressMeasures = 1`, `tickMeasures = 0`. Allow at most `tickMeasures` for each reveal.

- [ ] **Step 3: Skipped: there is no local build.** That the tests do not compile without `measured` is known by reading.

- [ ] **Step 4: Count in `height(forWidth:maxLines:)`,** straight after `setAttributedString` (`UI/ComposerTextView.swift:127-128`), inside `#if DEBUG`: one call and `measureStorage.length` characters. The early return for a width of 0 lays nothing out and is not counted.

- [ ] **Step 5: Run** *(after the measuring run)*. CI is the run: the key test is in its last ordinary batch, the tick test in `motion`. Any budget exceeded is "confirmed"; PASS is "not confirmed". Expected from reading: the key test may fail, since a SwiftUI stack can ask for a size several times in one pass. A key that measured nothing is a fault of the count, not a verdict: report it. The tick is open: the composer is a safe-area inset of the transcript, so it may or may not be laid out with it. If `characters` is not `calls` times the length, a measure was not of the whole draft: report that before going on.

- [ ] **Step 6: Keep the verdicts** *(after the measuring run)* by the table of "How a verdict is kept": the largest count of both CI runs, over all sizes and shapes. The key and the tick are judged apart, and either confirms c2.

- [ ] **Step 7: Read for Release.** Read the new `#if DEBUG` code with its contents taken out, and check that nothing outside such a block names the coordinator's `measured` (`CardRoom.measured(column:)` and `measured(field:)` are another thing). The Release build itself waits for a free Mac.

- [ ] **Step 8: Commit** `test(composer): count the draft's measures by key and by tick`

### Task 3: c1, the column's width

> **No Swift is built or run here; only Step 1's Python test is.** The Mac is held, so CI is the first compile and the only run, and no Swift test can be seen to fail first. Steps marked *(after the measuring run)* are the controller's, once Tasks 1 to 3 are pushed: the task ends without them. The Swift below is uncompiled text: where it does not fit the code, keep what it is for and say so. `UI/` is `Sources/WorkspaceUI/`, `UT/` is `Tests/WorkspaceUITests/`.

**Files:**
- Create: `UI/TranscriptWidths.swift`, `UT/ColumnSlideTests.swift`
- Modify: `UI/TranscriptView.swift` (`TranscriptContent.body`, 571-585 with steps 8 to 10 in), `Scripts/test-swift.sh:27` (`movement`), `Scripts/tests/test_swift_batches.py:73-76`

Pull request 556 (open) also edits both scripts. Keep both sides in a merge.

**Interfaces:**
- Consumes from step 1: `WorkloadModel`, `TranscriptWorkload` mix `.prose`, `RenderWork` kinds `projections` and `rowsDrawn`. From step 4: the hold, seen on screen as `jump-to-latest`. At HEAD: `MacShell(model:)`, `SidebarPeek`, `SidebarState`, `InspectorState`, `SystemMotion.on()`, `HostedScreen(_:size:simulatesVisibleWindow:)`, `passHalfAFrame()`.
- Produces, in `UI/TranscriptWidths.swift`, which imports SwiftUI, and Synchronization inside `#if DEBUG` (`RenderWork.swift` imports nothing and stays so). The class and the environment value are inside `#if DEBUG`. Uncompiled:

```swift
/// The widths a transcript was laid out at, in order, for a test that puts one in the environment.
nonisolated final class TranscriptWidths: Sendable {
  nonisolated struct Step: Equatable, Sendable { var text: CGFloat; var column: CGFloat }
  func note(_ step: Step)      // under a Mutex, both rounded to half a point
  var steps: [Step] { get }
}
extension EnvironmentValues { @Entry var transcriptWidths: TranscriptWidths? = nil }
```

  and `View.recordsTranscriptWidth()`, which is outside `#if DEBUG` with only its body inside, since `TranscriptView` calls it in every build. In Release its body is `self`. The target's code is on the main actor by default, so the class and its nested type are each marked `nonisolated`.

- [ ] **Step 1: List the suite.** In `test_hosted_suites_run_once_in_their_batches`, add `'ColumnSlideTests/theTextIsWrappedOnceForASlide'` to the tuple whose batch is `[3]`. Run `python3 -m unittest discover -s Scripts/tests -p 'test_swift_batches.py' -v`. Expected: FAIL. Add `ColumnSlideTests` to `movement` in `Scripts/test-swift.sh`. Run again: PASS. This runs here as written, and is the only test of this plan that is seen to fail first.

- [ ] **Step 2: Write the width test** in the new file, `#if os(macOS) && DEBUG`, `@Suite(.serialized) @MainActor struct ColumnSlideTests`, with `init() { SystemMotion.on() }`.

A private `Slide` holds the `WorkloadModel`, a `TranscriptWidths` and the `HostedScreen`. `init(turns: Int, window: CGFloat)`:
  - workload: seed 13, 3 tools a turn, `textLength` 600, mix `.prose`. Each ended turn draws three rows (message, line, reply), so 10 turns are about 30 rows and 60 turns fill the window of 150;
  - saves `SidebarState(isOpen: true)` and `InspectorState(isOpen: false)` to the model's preferences before the shell is made;
  - hosts `MacShell(model:)` with `SidebarPeek()`, the recorder and `\._accessibilityReduceMotion` false in the environment, `window` by 700 pt, `simulatesVisibleWindow: true`;
  - waits for `transcript`, `composer` and `isAtRest`, gives the transcript's scroll view `scrollerStyle = .overlay` and calls `tile()`, then waits for ten passes that add no step and two seconds since the last count changed (the card's hold, 1.35 s).

`func toggle() async throws` presses `inspector-toggle` by `accessibilityPerformPress`. It then lays out, calls `displayIfNeeded()` and `passHalfAFrame()` until 0.6 s have passed and no step has been noted for 0.3 s. It must not read the accessibility tree meanwhile: walking 150 rows would cost the slide its frames.

`func stepsOfOpening() async throws -> [TranscriptWidths.Step]` opens the panel by `toggle()` and returns the last step at rest, then every one since. One CI run gives few slides, so it is tried again, closing the panel between, until an opening drew more than two column widths, three times at most. Judge the first that did, and print "not judged" only when none did; the last opening is returned then. The tests below are uncompiled.

```swift
/// c1: the panel opens beside the sidebar, and the text goes from its full width to a narrower one.
@Test(arguments: [10, 60]) func theTextIsWrappedOnceForASlide(turns: Int) async throws {
  let slide = try await Slide(turns: turns, window: 1200)
  defer { slide.close() }
  let steps = try await slide.stepsOfOpening()
  #expect(steps.first == .init(text: 672, column: 960) && steps.last == .init(text: 612, column: 660))
  let widths = Set(steps.map(\.text))
  // Fewer means the machine drew nothing on the way, which says nothing about the text.
  guard Set(steps.map(\.column)).count > 2 else { return print("c1 \(turns): not judged") }
  print("c1 \(turns): \(widths.count) widths, \(slide.rows) rows")
  #expect(widths.count <= 2, "\(steps.map(\.text))")
}

/// The control: with room to spare the column narrows and the text keeps its width.
@Test(arguments: [10, 60]) func withRoomTheTextKeepsItsWidth(turns: Int) async throws {
  let slide = try await Slide(turns: turns, window: 1600)
  defer { slide.close() }
  let steps = try await slide.stepsOfOpening()
  #expect(steps.first?.column == 1360 && steps.last?.column == 1060)
  #expect(Set(steps.map(\.text)) == [672])
}
```

`rows` is `rowsDrawn` divided by `projections` for the thread. In both tests expect it to be above 0, and at least 150 at 60 turns.

- [ ] **Step 3: Write the reader's tests** in the same suite, both at 60 turns and 1200 pt. Uncompiled:

```swift
/// c1: a reader who went back keeps the row they read as the column narrows, and as it widens again.
@Test func aHeldReadersRowStaysAsTheColumnNarrows() async throws {
  let slide = try await Slide(turns: 60, window: 1200)
  defer { slide.close() }
  try await slide.scrollToTheMiddle()
  #expect(slide.screen.has("jump-to-latest"))
  let row = try slide.firstVisibleRow()
  try await slide.toggle()
  let narrow = try slide.top(of: row)
  try await slide.toggle()
  let back = try slide.top(of: row)
  print("c1 held row: \(narrow - row.top) pt narrower, \(back - row.top) pt back")
  #expect(abs(narrow - row.top) <= 0.5)
  #expect(abs(back - row.top) <= 0.5)
}

/// One at the end is still there.
@Test func aReaderAtTheEndStaysThere() async throws {
  let slide = try await Slide(turns: 60, window: 1200)
  defer { slide.close() }
  try await slide.toggle()
  #expect(!slide.screen.has("jump-to-latest"))
  #expect(slide.distanceToEnd <= LLA.Metrics.margin + 8)
}
```

  - The transcript's scroll view is the window's `NSScrollView` with the tallest document (never the sidebar's or a `ComposerScrollView`). `HostedScreen.scroll(by:)` takes the first one, which here is the sidebar's.
  - `scrollToTheMiddle()` moves its clip view up to half the document, by the two calls in `TranscriptScrollTests.Hosted.scroll(to:)` (`UT/DenseTranscriptViewTests.swift:854-858`), and waits for `jump-to-latest`. Copy them: `Hosted` makes a window of its own.
  - `firstVisibleRow()` is the topmost element whose label is the whole text of a reply (600 characters, each different; compare with the ends trimmed, as the parser drops them) and whose top edge is below the top of the element `transcript`. `top(of:)` is that distance, found again by the same label. A row cut by the top edge is passed over, since its own first line may rewrap.
  - `distanceToEnd` is what `TranscriptEnd.init(_:)` calls `below`: the document's height, less the clip view's bottom edge above its bottom content inset. `margin + 8` is where it turns `away`. It is a read and moves nothing, unlike `Hosted.distanceToEnd()`, which scrolls to the end.

- [ ] **Step 4: Skipped: there is no local build.** That the tests do not compile without `TranscriptWidths` is known by reading.

- [ ] **Step 5: Implement the recorder and the modifier.** `recordsTranscriptWidth()` is a DEBUG modifier that reads `\.transcriptWidths`. With none it returns its content unchanged, so an app built in Debug does no more than before. With one it adds (uncompiled):

```swift
.onGeometryChange(for: TranscriptWidths.Step.self) { [widths] proxy in
  let step = TranscriptWidths.Step(
    text: proxy.size.width, column: proxy.bounds(of: .scrollView)?.width ?? 0)
  widths.note(step)
  return step
} action: { _ in }
```

  The note is in the transform because the action runs at most once a frame. Put `.recordsTranscriptWidth()` in `TranscriptContent.body` straight after `.redraws(asTheyGo: closing, ended: $closed)` (581) and before the first `.padding` (582).

- [ ] **Step 6: Run** *(after the measuring run)*. CI's `movement` batch is the run: one test at a time. Read the printed lines.
  - The end widths say that the press opened the panel. If no run judges the slide at 10 turns, check that `ThreadCardViewTests`' motion tests pass in the same CI run and read `toggle()` again; a fault there is fixed before a verdict is drawn. If there is none, the machine drew nothing on the way: unless a slide at 60 turns confirmed c1, record "not judged, waits for a free Mac", never "not confirmed".
  - The control failing means the recorder is wrong, not the suspicion.
  - Expected from reading: the widths and the held row both confirm c1.
  - `aReaderAtTheEndStaysThere` should pass. If it fails, that is a fault of its own: report it and take it out of this pull request.

- [ ] **Step 7: Keep the verdicts** *(after the measuring run)* by the table of "How a verdict is kept". The widths and the held row are judged apart, and either confirms c1. If the row moves only one way, wrap only that line in `withKnownIssue`; if only one of the two CI runs moved it, add `isIntermittent: true`.

- [ ] **Step 8: Read for Release.** `ColumnSlideTests`, `MacShellTests`, `TranscriptScrollTests` and `RenderWorkTests` run in CI. Read the `#if DEBUG` blocks with their contents taken out, and check that nothing outside one names `TranscriptWidths` or `transcriptWidths`. The Release build itself waits for a free Mac.

- [ ] **Step 9: Commit** `test(window): count the widths a side's slide lays the thread out at`

### Task 4: Record the three verdicts

> This task starts after the measuring run (see "With no free Mac, CI measures"): write the record then, and finish it in a commit of its own after the green run. Nothing is built or run locally. `UI/` is `Sources/WorkspaceUI/`.

**Files:**
- Create: `docs/decisions/D-NNN-three-suspected-costs-counted.md`, `docs/verification/YYYY-MM-DD-three-suspected-costs-counted.md` (the day it is run)
- Modify: `AGENTS.md` (the Layout bullet step 1 added for `RenderWork.swift`), `docs/milestones.md`

**Interfaces:**
- Consumes: the numbers of Tasks 1 to 3; step 1's baseline record.
- Produces: for section E's row "Width change, composer measuring, file-change re-split", which of the three may start a design.

- [ ] **Step 1: Write the gate record:** the base and commits; links to both CI runs, the measuring one first, and GitHub's runner as the machine; Debug build; one table with, for each of c1 to c3, the threshold, each run's counts and "confirmed", "not confirmed" or "not judged". Then:
  - c3: splits a key, and lines a key (splits times 5,000); step 1's first `keyPressDiffSplits` beside it.
  - c2: calls and characters a key at both sizes and shapes; measures and reveals for the ticks. Say that a key's hidden one-line `Text` is read from the code and not counted.
  - c1: widths and rows at 10 and 60 turns, which runs were not judged, and the held row's movement each way.
  - Not checked: Release, how the slide looks, a divider's drag, a live resize, the sidebar's own slide, the iPhone's rotation and text size, and Codex's file change, which the composer does not split because it passes no item. Also:
    - Nothing was built or run locally, so no test was seen to fail before its counter existed.
    - The counts are from two CI runs and not five on a named Mac; only c3 has those, from D-432.
    - No Release build has this change, so that the counters compile out is known by reading.
    - The app was not opened. Nothing is claimed about speed.
    - Any width run that was not judged, and any tick whose control moved. A slide that CI cannot judge is "not judged", never "not confirmed".
  - Which tests are findings and which are guards. Findings: `aKeyMeasuresTheDraftOnce`, `aTickLeavesTheDraftUnmeasured`, `theTextIsWrappedOnceForASlide` (only when judged) and `aHeldReadersRowStaysAsTheColumnNarrows`. Afterwards the first two are guards at their numbers, the third keeps its end widths (and its threshold if not confirmed), and the fourth is a guard or a known issue. Guards from the start: `aKeySplitsAWaitingWriteWithinItsBudget` (its verdict is D-432's), `withRoomTheTextKeepsItsWidth`, `aReaderAtTheEndStaysThere`, and the checks that letters land, the draft keeps its length, and the card says 5,000 added. No test here proves a fix.

- [ ] **Step 2: Write the decision.** Take its number with `Scripts/docs-index.sh --next` when the pull request opens, which is with the measuring push: open pull requests hold numbers up to D-453. Put the number in `withKnownIssue`'s comment too, and never commit `D-NNN`. It says, for each suspicion, confirmed or not. For a confirmed one it gives the number that starts a design and the one below which it is dropped (the threshold), and that no fix is chosen here. For one not confirmed: closed. For one not judged: open, and what would judge it. It rests on step 1's "Counts gate, time informs" (D-432). The spec names no decision for this step to amend, so it amends none.

- [ ] **Step 3: Update `AGENTS.md`:** one sentence in the `RenderWork.swift` bullet (line 39) for `UI/TranscriptWidths.swift` (`TranscriptWidths`: environment, DEBUG, `ColumnSlideTests`) and `ComposerTextView.Coordinator.measured`. In `docs/milestones.md` add a checklist line after D-453's (570) and a table row after it (1132). Both say `implemented` / "Implemented only" until CI has passed, then fixture-tested, and name the record. `Scripts/ci_scope.py` needs no edit: `Sources/` and `Tests/WorkspaceUITests/` already select the Mac jobs, and `Scripts/` selects every job. The SwiftPM cache key needs no bump (D-425).

- [ ] **Step 4: Check and commit.** `Scripts/docs-index.sh --check`, the format lint, `python3 -m unittest discover -s Scripts/tests -p 'test_*.py'` and `git diff --check`. Expected: all pass. CI does the full test run and builds both apps in Debug, the iPhone's for the Simulator; a local iPhone build waits for a free Mac. Note in the record the "Swift package tests" job's length beside its 45-minute limit: it took about 33 minutes on pull request 563, and this adds 14 hosted cases. Commit: `docs: record what the three suspected costs count`
