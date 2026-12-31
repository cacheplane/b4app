# Counts for the Three Suspicions c1 to c3 Implementation Plan (Order step 11)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Say by count, for each of three suspected costs on the Mac, whether it is there: rewrapping as a side column slides (c1), measuring the whole draft (c2), and splitting a waiting file change again at each key (c3).

**Architecture:** Three hosted tests, each first written with the spec's "not confirmed" threshold, so running it gives the verdict. c3 uses step 1's `RenderWork.diffSplits` and key-press budget. c2 adds two DEBUG numbers to the Mac editor's coordinator. c1 adds a DEBUG recorder the test puts in the environment.

**Tech Stack:** Swift 6.2, SwiftUI, AppKit, `Synchronization`, Swift Testing, Python `unittest`. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`: Order step 11; section C, "Three suspicions: count first, design no fix"; "Where the sections disagree, this holds" (the c1 to c3 ruling); the last row of section E's table.

**Depends on:** step 1 (`RenderWork`, `TranscriptWorkload`, `WorkloadModel`, `TranscriptBudget`, `TranscriptWorkTests`) and step 4 (A1's hold). Branch from a freshly fetched `origin/main` after steps 1 to 10. One branch, one pull request.

## Global Constraints

- **No fix is made or designed here.** "If not confirmed, record that and stop." A confirmed suspicion gets its own short design later (section E), which starts from the test left here. This plan therefore has no failing-test-then-fix cycle: the failing assertion is the finding.
- Every suspicion is traced, not reproduced. Claim counts, never speed.
- Counters are DEBUG only. There is no reset: read before and after and subtract. Every counting test uses its own thread id, never `t1`.
- No behaviour changes, and no new work in a Debug app when no test is recording.
- `TranscriptWorkTests` and `ComposerTextViewTests` never call `SystemMotion.on()`. The c1 suite does, so it is listed under `movement` in `Scripts/test-swift.sh`.
- Fixtures and fake transports only. No assertion reads a clock.
- Tests: `./Scripts/test-swift.sh --filter '...'`, one run at a time. Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift`. Stage files by name. Trailer: `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`.
- `UI/` is `Sources/WorkspaceUI/`; `UT/` is `Tests/WorkspaceUITests/`.

## How a verdict is kept

Each test is written with the threshold in the middle column. After the first run, do what the last column says, and put the numbers in the gate record either way.

| | Not confirmed when | If confirmed |
|---|---|---|
| c3 | `diffSplits` per key is 0 | The assertion becomes `<= TranscriptBudget.keyPressDiffSplits`, step 1's baseline (Task 1, Step 4). Whoever improves it lowers it |
| c2, key | at most 1 `height` measure per key | `keyPressMeasures` becomes the largest count of five runs. Whoever improves it lowers it |
| c2, tick | 0 measures on a tick with the draft unchanged | `tickMeasures` becomes the largest count of five runs for one reveal, rounded up. The same |
| c1, widths | at most 2 distinct text widths in one slide | The threshold assertion goes: how many steps a slide draws depends on the machine. The control and the end widths stay |
| c1, held row | the first visible row moved at most 0.5 pt | The assertion goes inside `withKnownIssue("c1, D-NNN")`. It does not depend on frames, and whoever fixes it is told, since the test then fails until the wrapper is taken away |

## What the code says that the spec does not

Read at `3dd6359d`. The spec's line anchors hold. These points were open or off:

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

**Files:**
- Modify: `UT/TranscriptWorkTests.swift` (from step 1; `TranscriptBudget.keyPressDiffSplits` only if Step 4 says so)

**Interfaces:**
- Consumes from step 1: `RenderWork.counts(of:)`, kinds `diffSplits`, `cards`, `projections`; `TranscriptWorkload(seed:turns:toolsPerTurn:textLength:mix:)`; `WorkloadModel` (`workload`, `transport`, `model`, `isAtRest`); `TranscriptBudget.keyPressDiffSplits`; the suite's `settled(_:_:quiet:)`, which takes the screen and the `WorkloadModel`. At HEAD: `ThreadCardViewTests.Live`, `HostedScreen`, `ScriptedTransport.setRead`, `emit`.
- Produces: `press(_ text: String, in screen: HostedScreen) throws`, private to the suite, for Task 2; c3's verdict. A later fix lowers `keyPressDiffSplits` to 0.

- [ ] **Step 1: Write the test** in `TranscriptWorkTests`.

```swift
/// c3: Claude waits to write a file of 5,000 lines while the owner types. Each split is of the whole file.
@Test func aKeyDoesNotSplitAWaitingWrite() async throws {
  let work = TranscriptWorkload(seed: 9, turns: 4, toolsPerTurn: 3, textLength: 40, mix: .tools)
  let live = try await WorkloadModel(work)
  let thread = work.detail.thread.id
  let file = (1...5_000).map { "line \($0)" }.joined(separator: "\n")
  let request = RuntimeRequest(
    id: "write-\(thread)", nativeRequestId: "n-write", threadId: thread, turnId: "t4",
    adapterGeneration: 1, kind: .toolPermission, state: .pending,
    payload: [
      "answerable": true,
      "request": [
        "toolName": "Write", "input": ["file_path": "/tmp/long.txt", "content": .string(file)],
      ],
    ], createdAt: "2026-12-27T11:00:00.000Z")
  // ... setRead with the request added, emit it, host, wait for `allow-once` to be enabled, `settled` with `quiet: .seconds(2)`
  try press("a", in: screen)
  try await settled(screen, live)
  var keys: [Int] = []
  for key in ["b", "c", "d", "e"] {
    let before = RenderWork.counts(of: thread)
    try press(key, in: screen)
    try await settled(screen, live)
    let after = RenderWork.counts(of: thread)
    keys.append(after[.diffSplits, default: 0] - before[.diffSplits, default: 0])
    for kind in [RenderWork.Kind.projections, .cards] {
      #expect(after[kind] == before[kind], "\(kind)")
    }
  }
  let most = try #require(keys.max())
  #expect(most <= 0, "\(keys) splits a key, of 5,000 lines each")
  #expect(live.model.composerText == "abcde")
  // The label's number is written with the locale's separator.
  let said = screen.elements.first { $0.identifier == "card-file" }?.label?.filter { $0.isNumber || $0.isLetter }
  #expect(said?.contains("5000added") == true)
  #expect(live.model.lastError == nil)
}
```

  - The elided setup is what `aPlanToApproveIsParsedOnce` in the same suite does for its request (`setRead`, then `runtimeRequestOpened`). The quiet of two seconds puts the redraw at the end of the card's hold (1.35 s) behind the count, as in step 1. Close the screen and disconnect the model as the other tests do.
  - `press(_:in:)` is a new private helper: it finds the window's `ComposerNSTextView` as the suite already does and calls `insertText(_:replacementRange: textView.selectedRange())`, so the text arrives by `textDidChange` as a key's does.
  - The first letter also turns `hasText` on, so it is not counted.
  - The `0` is the spec's threshold: any split on a key press confirms c3.

- [ ] **Step 2: Check the counter first.** Before the first key, add `#expect(RenderWork.counts(of: thread)[.diffSplits, default: 0] > 0)`: the card itself has split the file. Without it a zero per key would prove nothing.

- [ ] **Step 3: Run five times.** `./Scripts/test-swift.sh --filter 'TranscriptWorkTests/aKeyDoesNotSplitAWaitingWrite'`. Expected from reading: FAIL, with several splits a key (`ComposerView.inView`, `UI/ComposerView.swift:119-122`, runs for the placeholder (331), the `DraftKey` (248), `canSend` and the button). FAIL is "confirmed", PASS is "not confirmed". A failure on `.projections` or `.cards` is neither: stop and report it. Step 1 found no projection on a key, and nothing that makes the thread's card reads the draft.

- [ ] **Step 4: Keep the verdict.** Confirmed: replace the `0` with `TranscriptBudget.keyPressDiffSplits`. The two should be equal, since a split is counted by file and not by size. If the largest of the five runs is above it, a typed key costs more than step 1's set text: raise the budget to it, say so in its comment and in the record. Not confirmed: keep the `0`, and say in the record why step 1's number is not 0, if it is not.

- [ ] **Step 5: Run** `./Scripts/test-swift.sh --filter 'TranscriptWorkTests'`. Expected: PASS.

- [ ] **Step 6: Commit** `test(composer): count the splits of a waiting write for each key`

### Task 2: c2, measuring the draft

**Files:**
- Modify: `UI/ComposerTextView.swift:104-136` (`Coordinator`)
- Modify: `UT/ComposerTextViewTests.swift`, `UT/TranscriptWorkTests.swift`

**Interfaces:**
- Consumes: Task 1's `press(_:in:)`; step 1's `WorkloadModel` (`ticker`), `TranscriptWorkload.events`, `settled(_:_:quiet:)`; `ComposerTextViewTests`' own `host(_:)`, `settle(_:)`, `editor(in:)`.
- Produces, inside `#if DEBUG`, `ComposerTextView.Coordinator.measured`:

```swift
/// How often the draft was laid out to find its height, and how much of it, for tests.
struct Measured: Equatable { var calls = 0; var characters = 0 }
private(set) var measured = Measured()
```

  and `TranscriptBudget.keyPressMeasures`, `TranscriptBudget.tickMeasures`. Not a `RenderWork` kind: the editor knows no thread, and like `madeChunks` (`CodeFence.Colours`) the number belongs to an object the test's own window made.

- [ ] **Step 1: Write the key test** in `ComposerTextViewTests`, inside `#if DEBUG`.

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
  let most = try #require(keys.max())
  #expect(most <= TranscriptBudget.keyPressMeasures, "\(keys) measures a key at \(size), lines \(lines)")
}
```

- [ ] **Step 2: Write the tick test** in `TranscriptWorkTests`.

```swift
/// c2: a reply that grows does not measure a draft that does not.
@Test(arguments: [0, 1_024, 16_384]) func aTickLeavesTheDraftUnmeasured(_ size: Int) async throws
```

  The steps are those of `aTokenReachesOneBlock` at 4 turns: two deltas, `settled`, then the other 22, each with `ticker.fire()` and a pass, then drain the ticker. Keep the hosting that test has by then, since step 10 may have changed it. Before the first delta set `model.composerText` to `size` characters (words with a space every sixth) and settle. Take the coordinator from the window's `ComposerNSTextView`. Assert, over the 22 deltas:

```swift
#expect(reveals > 0)  // the change of `model.streams.revision`
#expect(model.composerText.count == size)
let calls = coordinator.measured.calls - before.calls
#expect(calls <= TranscriptBudget.tickMeasures * reveals, "\(calls) measures in \(reveals) reveals at \(size)")
```

  Budgets start at the spec's thresholds: `keyPressMeasures = 1`, `tickMeasures = 0`. Allow at most `tickMeasures` for each reveal. Once more after the ticks, type one letter and expect `measured.calls` to rise, so that the zero was not a dead counter.

- [ ] **Step 3: Run.** `./Scripts/test-swift.sh --filter 'ComposerTextViewTests|TranscriptWorkTests'`. Expected: FAIL to compile, no member `measured`.

- [ ] **Step 4: Count in `height(forWidth:maxLines:)`,** straight after `setAttributedString`: one call and `measureStorage.length` characters. The early return for a width of 0 lays nothing out and is not counted.

- [ ] **Step 5: Run Step 3's command five times.** Any budget exceeded is "confirmed"; PASS is "not confirmed". Expected from reading: the key test may fail, since a SwiftUI stack can ask for a size several times in one pass. A key that measured nothing is a fault of the count, not a verdict: report it. The tick is open: the composer is a safe-area inset of the transcript, so it may or may not be laid out with it. If `characters` is not `calls` times the length, a measure was not of the whole draft: report that before going on.

- [ ] **Step 6: Keep the verdicts** by the table above: the largest count over both sizes and shapes. The key and the tick are judged apart, and either confirms c2.

- [ ] **Step 7: Run** Step 3's command, then `swift build -c release --target WorkspaceUI`. Expected: PASS, no new warning.

- [ ] **Step 8: Commit** `test(composer): count the draft's measures by key and by tick`

### Task 3: c1, the column's width

**Files:**
- Modify: `UI/RenderWork.swift` (from step 1), `UI/TranscriptView.swift` (`TranscriptContent.body`, 420-434 at HEAD)
- Create: `UT/ColumnSlideTests.swift`
- Modify: `Scripts/test-swift.sh:25`, `Scripts/tests/test_swift_batches.py:71-76`

**Interfaces:**
- Consumes from step 1: `WorkloadModel`, `TranscriptWorkload` mix `.prose`, `RenderWork` kinds `projections` and `rowsDrawn`. From step 4: the hold, seen on screen as `jump-to-latest`. At HEAD: `MacShell(model:)`, `SidebarPeek`, `SidebarState`, `InspectorState`, `SystemMotion.on()`, `HostedScreen(_:size:simulatesVisibleWindow:)`, `passHalfAFrame()`.
- Produces, inside `#if DEBUG` in `RenderWork.swift`:

```swift
/// The widths a transcript was laid out at, in order, for a test that puts one in the environment.
nonisolated final class TranscriptWidths: Sendable {
  struct Step: Equatable, Sendable { var text: CGFloat; var column: CGFloat }
  func note(_ step: Step)      // under a Mutex, both rounded to half a point
  var steps: [Step] { get }
}
extension EnvironmentValues { @Entry var transcriptWidths: TranscriptWidths? = nil }
```

  and `View.recordsTranscriptWidth()`, whose body is `self` in Release.

- [ ] **Step 1: List the suite.** In `test_hosted_suites_run_once_in_their_batches`, add `'ColumnSlideTests/theTextIsWrappedOnceForASlide'` to the tuple whose batch is `[3]`. Run `python3 -m unittest discover -s Scripts/tests -p 'test_swift_batches.py' -v`. Expected: FAIL. Add `ColumnSlideTests` to `movement` in `Scripts/test-swift.sh`. Run again: PASS.

- [ ] **Step 2: Write the width test** in the new file, `#if os(macOS) && DEBUG`, `@Suite(.serialized) @MainActor struct ColumnSlideTests`, with `init() { SystemMotion.on() }`.

A private `Slide` holds the `WorkloadModel`, a `TranscriptWidths` and the `HostedScreen`. `init(turns: Int, window: CGFloat)`:
  - workload: seed 13, 3 tools a turn, `textLength` 600, mix `.prose`. Each ended turn draws three rows (message, line, reply), so 10 turns are about 30 rows and 60 turns fill the window of 150;
  - saves `SidebarState(isOpen: true)` and `InspectorState(isOpen: false)` to the model's preferences before the shell is made;
  - hosts `MacShell(model:)` with `SidebarPeek()`, the recorder and `\._accessibilityReduceMotion` false in the environment, `window` by 700 pt, `simulatesVisibleWindow: true`;
  - waits for `transcript`, `composer` and `isAtRest`, gives the transcript's scroll view `scrollerStyle = .overlay` and calls `tile()`, then waits for ten passes that add no step and two seconds since the last count changed (the card's hold, as in Task 1).

`func toggle() async throws` presses `inspector-toggle` by `accessibilityPerformPress`. It then lays out, calls `displayIfNeeded()` and `passHalfAFrame()` until 0.6 s have passed and no step has been noted for 0.3 s. It must not read the accessibility tree meanwhile: walking 150 rows would cost the slide its frames.

```swift
/// c1: the panel opens beside the sidebar, and the text goes from its full width to a narrower one.
@Test(arguments: [10, 60]) func theTextIsWrappedOnceForASlide(turns: Int) async throws {
  let slide = try await Slide(turns: turns, window: 1200)
  defer { slide.close() }
  let steps = try await slide.stepsOfOpening()  // the last step at rest, then every one since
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

- [ ] **Step 3: Write the reader's tests** in the same suite, both at 60 turns and 1200 pt.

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
  - `scrollToTheMiddle()` moves its clip view up to half the document, as `TranscriptScrollTests.Hosted.scroll(to:)` does, and waits for `jump-to-latest`.
  - `firstVisibleRow()` is the topmost element whose label is the whole text of a reply (600 characters, each different; compare with the ends trimmed, as the parser drops them) and whose top edge is below the top of the element `transcript`. `top(of:)` is that distance, found again by the same label. A row cut by the top edge is passed over, since its own first line may rewrap.
  - `distanceToEnd` is what `TranscriptEnd.init(_:)` calls `below`: the document's height, less the clip view's bottom edge above its bottom content inset. `margin + 8` is where it turns `away`.

- [ ] **Step 4: Run.** `./Scripts/test-swift.sh --filter 'ColumnSlideTests'`. Expected: FAIL to compile, `cannot find 'TranscriptWidths' in scope`.

- [ ] **Step 5: Implement the recorder and the modifier.** `recordsTranscriptWidth()` is a DEBUG modifier that reads `\.transcriptWidths`. With none it returns its content unchanged, so an app built in Debug does no more than before. With one it adds:

```swift
.onGeometryChange(for: TranscriptWidths.Step.self) { [widths] proxy in
  let step = TranscriptWidths.Step(
    text: proxy.size.width, column: proxy.bounds(of: .scrollView)?.width ?? 0)
  widths.note(step)
  return step
} action: { _ in }
```

  The note is in the transform because the action runs at most once a frame. Put `.recordsTranscriptWidth()` in `TranscriptContent.body` after `.redraws(asTheyGo:ended:)` and before the first `.padding`.

- [ ] **Step 6: Run Step 4's command five times, with nothing else running.** Read the printed lines. At 10 turns the slide must be judged at least once. If it never is, the test drives the slide wrongly: check that `ThreadCardViewTests`' motion tests pass on this Mac, and fix `toggle()` before drawing a verdict. The control failing means the recorder is wrong, not the suspicion. Expected from reading: the widths and the held row both confirm c1. `aReaderAtTheEndStaysThere` should pass; if it fails, that is a fault of its own, so report it and leave it out of this pull request.

- [ ] **Step 7: Keep the verdicts** by the table above. The widths and the held row are judged apart, and either confirms c1. If the row moves only one way, wrap only that line in `withKnownIssue`.

- [ ] **Step 8: Run** `./Scripts/test-swift.sh --filter 'ColumnSlideTests'`, then `'MacShellTests|TranscriptScrollTests|RenderWorkTests'`, then `swift build -c release --target WorkspaceUI`. Expected: PASS, no new warning.

- [ ] **Step 9: Commit** `test(window): count the widths a side's slide lays the thread out at`

### Task 4: Record the three verdicts

**Files:**
- Create: `docs/decisions/D-NNN-three-suspected-costs-counted.md`, `docs/verification/YYYY-MM-DD-three-suspected-costs-counted.md` (the day it is run)
- Modify: `AGENTS.md` (the Layout bullet step 1 added for `RenderWork.swift`), `docs/milestones.md`

**Interfaces:**
- Consumes: the numbers of Tasks 1 to 3; step 1's baseline record.
- Produces: for section E's row "Width change, composer measuring, file-change re-split", which of the three may start a design.

- [ ] **Step 1: Write the gate record:** commit, Mac, and Debug build; one table with, for each of c1 to c3, the threshold, the five runs' counts and "confirmed" or "not confirmed". Then:
  - c3: splits a key, and lines a key (splits times 5,000); step 1's first `keyPressDiffSplits` beside it.
  - c2: calls and characters a key at both sizes and shapes; measures and reveals for the ticks. Say that a key's hidden one-line `Text` is read from the code and not counted.
  - c1: widths and rows at 10 and 60 turns, which runs were not judged, and the held row's movement each way.
  - Not checked: Release, how the slide looks, a divider's drag, a live resize, the sidebar's own slide, the iPhone's rotation and text size, and Codex's file change, which the composer does not split because it passes no item.

- [ ] **Step 2: Write the decision.** Take its number with `Scripts/docs-index.sh --next` when the pull request opens. Put the number in `withKnownIssue`'s comment too. It says, for each suspicion, confirmed or not. For a confirmed one it gives the number that starts a design and the one below which it is dropped (the threshold), and that no fix is chosen here. For the others: closed. It rests on step 1's "Counts gate, time informs" (cite its number). The spec names no decision for this step to amend, so it amends none.

- [ ] **Step 3: Update `AGENTS.md`:** one sentence in the `RenderWork.swift` bullet for `TranscriptWidths` (environment, DEBUG, `ColumnSlideTests`) and `ComposerTextView.Coordinator.measured`. Add one `Fixture-tested` line to `docs/milestones.md`. `Scripts/ci_scope.py` needs no edit: `Sources/` and `Tests/WorkspaceUITests/` already select the Mac jobs, and `Scripts/` selects every job. The SwiftPM cache key needs no bump (D-425).

- [ ] **Step 4: Check and commit.** `Scripts/docs-index.sh --check`, the format lint, `python3 -m unittest discover -s Scripts/tests -p 'test_*.py'`, the iPhone build (`./Scripts/generate-project.sh`, then `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'`), and `./Scripts/test-swift.sh` once in full. Expected: all pass. Commit: `docs: record what the three suspected costs count`
