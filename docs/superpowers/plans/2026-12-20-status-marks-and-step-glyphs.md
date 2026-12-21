# Status Marks and Step Glyphs Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Redraw the app's status marks as the Discs family and give every step row in a turn a glyph that says what the step does.

**Architecture:** Pure geometry first (`MarkMetrics`, `MarkFigure`, `StepMarkDrawing`, `StepGlyph`: values and `Path`s in a 12 pt box, tested without a view), then the views that draw them (`ThreadMark`, `StepMarkView`, `StepGlyphView`), then the call sites that stop drawing their own (`StepRowView`, `TaskListRow`, `BackgroundTaskMark`, `LLAStatusIcon`, `TurnStatusBadge`). Everything stays in `Sources/WorkspaceUI`; no protocol, storage, sync or hub change.

**Tech Stack:** Swift 6, SwiftUI (`Shape`, `Path`, `ImageRenderer`), Swift Testing (`@Suite`, `@Test`, `#expect`).

**Spec:** `docs/superpowers/specs/2026-12-19-icon-system-design.md`, sections "Our own status marks" and "The step glyphs". The rest of that spec (roles and vocabulary for system symbols) is a second plan, `docs/superpowers/plans/2026-12-20-symbol-roles-and-vocabulary.md`; the two do not depend on each other.

## Global Constraints

- Every mark draws in the 12 pt box (`LLA.Metrics.mark`), centred on (6, 6); the tiny box is `LLA.Metrics.markTiny` (8 pt).
- Disc diameter: 9 on the Mac, 10.5 on the iPhone. Lines on screen, Mac then iPhone: finished ring 1.0 / 1.2; figure in a disc or ring 0.95 / 1.1; working ring 1.25 / 1.4; step mark 1.1 / 1.3; step glyph 1.0 / 1.15.
- Coordinates in the spec are for the 10.5 pt disc. The Mac draws disc marks scaled by 9/10.5 about the centre; the line weights above are after that scaling. Step marks and glyphs are not scaled.
- All lines have round caps and round joins.
- The figure in a disc is a hole (a cut-out), never a painted colour.
- No mark in the family uses `LLA.Color.danger`. The working arc is `LLA.Color.working` (lime) in both appearances; its track is ink at 22%.
- `ThreadState`, `Attention.ordered`, the badge, spoken labels and `ThreadMark.Motion`'s rules are unchanged.
- `WorkspaceUI` imports nothing new. The widget (`Apps/iOSWidget/`) keeps using `ThreadMark(state:animated:)` unchanged.
- `swift format lint --strict --recursive Sources Tests Apps Package.swift` passes before every commit.
- Commit only on this branch; do not push or open a pull request unless the owner asks.

## Review Focus

The spec does not pin these, and they are the likeliest to bite:

1. **A mark on a surface that is not the window background** (a selected row, the tab strip's glass, a tinted widget): the figure must show the surface, not a patch of `bg`. Pinned in Task 2 (`theFigureInADiscIsAHole`).
2. **A tool the table does not list** (an MCP tool, a `toolUse` with no name, an item type added later): the row takes "Use a tool", never nothing and never a crash. Pinned in Task 4 (`anUnlistedToolTakesTheToolGlyph`).
3. **An accessibility text size**: the marks grow with the text, and a step row still stacks and wraps with its glyph beside the title. Pinned in Task 4 (`atAnAccessibilitySizeTheGlyphStaysWithTheTitle`).
4. **Reduce Motion, and the surfaces that pass `animated: false`**: nothing moves, the working arc rests from twelve o'clock, and no pulse ring is drawn at all. Pinned in Task 2 (`aStillWorkingMarkRestsItsArcFromTwelve`, `aStillApprovalMarkIsOnlyItsDisc`) beside the existing `ThreadMark.Motion` tests.
5. **The tiny (8 pt) marks**: a figure must stay open, not fill in. Pinned in Task 2 (`theTinyFiguresStayOpen`); the gate in Task 6 looks at them on screen.

## File Structure

| File | Responsibility |
|---|---|
| `Sources/WorkspaceUI/Theme/MarkMetrics.swift` (new) | The family's numbers per platform. |
| `Sources/WorkspaceUI/Theme/MarkFigure.swift` (new) | The four figures inside a disc or ring, as filled `Path`s. |
| `Sources/WorkspaceUI/Theme/ThreadMark.swift` (modify) | A thread's state, redrawn; the working mark; the pulse. |
| `Sources/WorkspaceUI/Theme/StepMark.swift` (new) | `StepMarkDrawing` (which drawing a step or plan step takes) and `StepMarkView`. |
| `Sources/WorkspaceUI/Theme/StepGlyph.swift` (new) | `StepGlyph`: the eight glyphs, the row-to-glyph table, `StepGlyphView`. |
| `Sources/WorkspaceUI/StepRowView.swift`, `TaskListRow.swift` (modify) | Use `StepMarkView` and `StepGlyphView`; a failed step's title in ink. |
| `Sources/WorkspaceUI/Theme/BackgroundTaskMark.swift`, `BackgroundTasks/BackgroundTaskTileModel.swift`, `Theme/LLAStatusIcon.swift`, `ThreadsView.swift` (modify) | Take the family's drawings. |
| `Tests/WorkspaceUITests/MarkGeometryTests.swift`, `StepGlyphTests.swift`, `MarkPixels.swift` (new); `ThreadMarkTests.swift`, `StepRowTests.swift`, `TaskListRowTests.swift`, `BackgroundTaskTileTests.swift`, `SnapshotTests.swift` (modify) | Tests. |

---

### Task 1: The family's numbers and figures

**Files:**
- Create: `Sources/WorkspaceUI/Theme/MarkMetrics.swift`, `Sources/WorkspaceUI/Theme/MarkFigure.swift`
- Test: `Tests/WorkspaceUITests/MarkGeometryTests.swift`

**Interfaces:**
- Produces:

```swift
struct MarkMetrics: Equatable, Sendable {
  var disc, ringLine, figureLine, workingLine, stepLine, glyphLine: CGFloat
  static let mac: MarkMetrics
  static let phone: MarkMetrics
  /// `.mac` on macOS, `.phone` everywhere else (the same `#if os(macOS)` switch `LLA.Metrics.control` uses).
  static var current: MarkMetrics { get }
  /// The scale the disc marks are drawn at about the box's centre: `disc / 10.5`.
  var discScale: CGFloat { get }
}

enum MarkFigure: CaseIterable, Sendable {
  case pause, question, bang, check
  /// The figure as one filled outline. `rect` is the 12 by 12 box scaled to any size; `line` is the
  /// figure's line weight in the box's own units (before any disc scaling).
  func path(in rect: CGRect, line: CGFloat) -> Path
}
```

- [ ] **Step 1: Write the failing tests**

```swift
@Suite struct MarkGeometryTests {
  private let box = CGRect(x: 0, y: 0, width: 12, height: 12)
  private func close(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.02) -> Bool { abs(a - b) <= tolerance }

  @Test func theNumbersAreTheSpecs() {
    #expect(MarkMetrics.mac == MarkMetrics(disc: 9, ringLine: 1.0, figureLine: 0.95, workingLine: 1.25, stepLine: 1.1, glyphLine: 1.0))
    #expect(MarkMetrics.phone == MarkMetrics(disc: 10.5, ringLine: 1.2, figureLine: 1.1, workingLine: 1.4, stepLine: 1.3, glyphLine: 1.15))
    #expect(close(MarkMetrics.mac.discScale, 9 / 10.5))
    #expect(MarkMetrics.phone.discScale == 1)
  }

  @Test func thePauseBarsAreTwoRoundedBarsCentred() {
    let bounds = MarkFigure.pause.path(in: box, line: 1.1).boundingRect
    #expect(close(bounds.minX, 4.15) && close(bounds.maxX, 7.85))
    #expect(close(bounds.minY, 4.0) && close(bounds.maxY, 8.0))
    // The 1.3 gap between the bars is empty.
    #expect(!MarkFigure.pause.path(in: box, line: 1.1).contains(CGPoint(x: 6, y: 6)))
  }

  @Test func theBangIsAStemAndADot() {
    let path = MarkFigure.bang.path(in: box, line: 1.1)
    #expect(path.contains(CGPoint(x: 6, y: 5)))      // the stem
    #expect(!path.contains(CGPoint(x: 6, y: 7.6)))   // the gap
    #expect(path.contains(CGPoint(x: 6, y: 8.6)))    // the dot
    #expect(close(path.boundingRect.midX, 6))
  }

  @Test func theQuestionMarkIsAHookAndADot() {
    let path = MarkFigure.question.path(in: box, line: 1.1)
    #expect(path.contains(CGPoint(x: 6.05, y: 3.35)))  // the top of the hook
    #expect(path.contains(CGPoint(x: 6, y: 8.8)))      // the dot
    #expect(!path.contains(CGPoint(x: 6, y: 8.0)))     // the gap
  }

  @Test func theCheckRunsThroughItsThreePoints() {
    let path = MarkFigure.check.path(in: box, line: 1.2)
    for point in [CGPoint(x: 3.85, y: 6.15), CGPoint(x: 5.35, y: 7.65), CGPoint(x: 8.2, y: 4.5)] {
      #expect(path.contains(point))
    }
  }

  @Test func everyFigureScalesWithItsBox() {
    let big = CGRect(x: 0, y: 0, width: 36, height: 36)
    for figure in MarkFigure.allCases {
      let small = figure.path(in: box, line: 1.1).boundingRect
      let large = figure.path(in: big, line: 1.1).boundingRect
      #expect(close(large.width, small.width * 3, 0.1), "\(figure)")
    }
  }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter MarkGeometryTests`
Expected: does not compile ("cannot find 'MarkMetrics' in scope").

- [ ] **Step 3: Implement `MarkMetrics` in `Theme/MarkMetrics.swift`**

The values are the ones in `theNumbersAreTheSpecs`.

- [ ] **Step 4: Implement `MarkFigure.path(in:line:)` in `Theme/MarkFigure.swift`**

Build each figure in box units, scale to `rect` (`rect.width / 12`), and return one filled outline: stroke the open lines with `strokedPath(StrokeStyle(lineWidth:lineCap:.round,lineJoin:.round))` and add the bars and dots to the same path. Geometry, in box units:

| Figure | Geometry |
|---|---|
| `pause` | Two rounded rectangles 1.2 wide and 4.0 tall, corner radius 0.6, at x 4.15 and x 6.65, y 4.0. `line` is not used. |
| `question` | Stroke at `line`: an arc of radius 1.45 centred (6.05, 4.8), from the point (4.6, 4.8) over the top to the point (6.9, 5.98); then a cubic to (6.0, 7.25) with controls (6.38, 6.34) and (6.0, 6.66). A filled dot of radius `0.56 * line` at (6, 8.8). |
| `bang` | Stroke at `line + 0.2`: (6, 3.4) to (6, 6.6). A filled dot of radius `0.6 * (line + 0.2)` at (6, 8.6). |
| `check` | Stroke at `line + 0.1`: (3.85, 6.15) to (5.35, 7.65) to (8.2, 4.5). |

- [ ] **Step 5: Run the tests**

Run: `swift test --filter MarkGeometryTests`
Expected: 6 tests pass.

- [ ] **Step 6: Commit**

```bash
git add Sources/WorkspaceUI/Theme/MarkMetrics.swift Sources/WorkspaceUI/Theme/MarkFigure.swift Tests/WorkspaceUITests/MarkGeometryTests.swift
git commit -m "feat(marks): the status family's numbers and figures"
```

---

### Task 2: Redraw the thread marks

**Files:**
- Modify: `Sources/WorkspaceUI/Theme/ThreadMark.swift` (the `body`, the doc comment, the private `Cross` shape goes)
- Create: `Tests/WorkspaceUITests/MarkPixels.swift`
- Test: `Tests/WorkspaceUITests/ThreadMarkTests.swift`

**Interfaces:**
- Consumes: `MarkMetrics`, `MarkFigure` (Task 1).
- Produces:

```swift
public struct ThreadMark: View {
  /// As today, plus `box`: the side of the box in points, for a surface that draws the family larger
  /// (a connection's 16 pt icon). `nil` is 12, or 8 when `tiny`.
  public init(state: ThreadState, acknowledged: Bool = false, animated: Bool = true, tiny: Bool = false, box: CGFloat? = nil)
}

/// Test helper. Renders `view` with `ImageRenderer` at 8x and returns the alpha (0 to 1) at `point`,
/// given in the view's own points from its top-left.
@MainActor enum MarkPixels {
  static func alpha<V: View>(of view: V, at point: CGPoint) -> CGFloat
}
```

Every existing call site compiles unchanged.

- [ ] **Step 1: Write the failing tests** (add to `ThreadMarkTests`, keep the existing motion tests as they are)

```swift
  /// A point of the 10.5 pt disc's coordinates, where the platform draws it in the 12 pt box.
  private func onDisc(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    let s = MarkMetrics.current.discScale
    return CGPoint(x: 6 + (x - 6) * s, y: 6 + (y - 6) * s)
  }

  @Test func theFigureInADiscIsAHole() {
    let approve = ThreadMark(state: .approve, acknowledged: true, animated: false)
    #expect(MarkPixels.alpha(of: approve, at: onDisc(4.75, 6)) < 0.1)   // inside the left bar
    #expect(MarkPixels.alpha(of: approve, at: onDisc(6, 6)) > 0.9)      // the disc between the bars
    #expect(MarkPixels.alpha(of: approve, at: onDisc(6, 2)) > 0.9)      // the disc above them
    #expect(MarkPixels.alpha(of: approve, at: CGPoint(x: 0.5, y: 0.5)) < 0.1)
    let failed = ThreadMark(state: .failed, animated: false)
    #expect(MarkPixels.alpha(of: failed, at: onDisc(6, 5)) < 0.1)       // the stem of the "!"
    let reply = ThreadMark(state: .reply, animated: false)
    #expect(MarkPixels.alpha(of: reply, at: onDisc(6, 8.8)) < 0.1)      // the dot of the "?"
  }

  @Test func finishedIsARingNotADisc() {
    let finished = ThreadMark(state: .finished, animated: false)
    #expect(MarkPixels.alpha(of: finished, at: onDisc(6, 1.3)) > 0.5)   // on the ring, at the top
    #expect(MarkPixels.alpha(of: finished, at: onDisc(6, 3)) < 0.1)     // inside it, above the check
  }

  @Test func everyDiscMarkHasOneDiameter() {
    let radius = MarkMetrics.current.disc / 2
    for state in [ThreadState.approve, .reply, .failed, .finished, .working] {
      let mark = ThreadMark(state: state, acknowledged: true, animated: false)
      #expect(MarkPixels.alpha(of: mark, at: CGPoint(x: 6 - radius + 0.3, y: 6)) > 0.15, "\(state)")
      #expect(MarkPixels.alpha(of: mark, at: CGPoint(x: 6 - radius - 0.5, y: 6)) < 0.1, "\(state)")
    }
  }

  @Test func aStillWorkingMarkRestsItsArcFromTwelve() {
    // With `animated: false` the lime quarter runs from twelve o'clock to three; the rest is the 22% track.
    let metrics = MarkMetrics.current
    let r = metrics.disc / 2 - metrics.workingLine / 2
    let d = r * 0.7071
    let mark = ThreadMark(state: .working, animated: false)
    #expect(MarkPixels.alpha(of: mark, at: CGPoint(x: 6 + d, y: 6 - d)) > 0.9)   // half past one: the arc
    #expect(MarkPixels.alpha(of: mark, at: CGPoint(x: 6 - d, y: 6 + d)) < 0.4)   // half past seven: the track
  }

  @Test func aStillApprovalMarkIsOnlyItsDisc() {
    // Unacknowledged but still: the resting pulse ring is not drawn on top of the disc's edge.
    let still = ThreadMark(state: .approve, acknowledged: false, animated: false)
    let opened = ThreadMark(state: .approve, acknowledged: true, animated: false)
    let edge = CGPoint(x: 6, y: 6 - MarkMetrics.current.disc / 2 - 0.3)
    #expect(MarkPixels.alpha(of: still, at: edge) == MarkPixels.alpha(of: opened, at: edge))
  }

  @Test func theTinyFiguresStayOpen() {
    // The tiny box draws the 10.5 pt geometry scaled by 8/12.
    let u: CGFloat = 8.0 / 12.0
    let approve = ThreadMark(state: .approve, acknowledged: true, animated: false, tiny: true)
    #expect(MarkPixels.alpha(of: approve, at: CGPoint(x: 4.75 * u, y: 6 * u)) < 0.3)
    #expect(MarkPixels.alpha(of: approve, at: CGPoint(x: 6 * u, y: 6 * u)) > 0.7)
  }

  @Test func aLargerBoxScalesTheWholeMark() {
    let mark = ThreadMark(state: .failed, animated: false, box: 16)
    let s = MarkMetrics.current.discScale * 16 / 12
    #expect(MarkPixels.alpha(of: mark, at: CGPoint(x: 8, y: 8 - 4 * s)) > 0.9)  // the disc, above the "!"
  }
```

- [ ] **Step 2: Write `MarkPixels.alpha(of:at:)` in `Tests/WorkspaceUITests/MarkPixels.swift`**

`ImageRenderer(content: view)`, `scale = 8`, `nsImage` to `NSBitmapImageRep`, `colorAt(x:y:)` at `point * 8`; a missing image is alpha 0.

- [ ] **Step 3: Run the tests to see them fail**

Run: `swift test --filter ThreadMarkTests`
Expected: `aLargerBoxScalesTheWholeMark` does not compile (no `box:`); once that line is commented, the pixel tests fail against today's drawings. Restore the line.

- [ ] **Step 4: Redraw `ThreadMark.body`**

- Metrics: `tiny ? MarkMetrics.phone : MarkMetrics.current`. `u = size / 12`, where `size` is the `ScaledMetric` of `box ?? LLA.Metrics.mark` (or `LLA.Metrics.markTiny` when `tiny`).
- The disc marks draw in the 12-unit box and take `.scaleEffect(metrics.discScale)` about the centre; each line weight inside that group is the metric divided by `discScale`, times `u`.
- `approve`, `reply`, `failed`: `Circle().fill(LLA.Color.ink)` of diameter 10.5 with `MarkFigure.pause` / `.question` / `.bang` filled over it with `.blendMode(.destinationOut)`, the pair inside `.compositingGroup()`.
- `finished`: a ring of outer diameter 10.5 at `ringLine` in ink (`strokeBorder`), and `MarkFigure.check` filled in ink at `figureLine`.
- `working`: a ring of outer diameter 10.5 at `workingLine` in ink at 22%, and over it a quarter of the same ring (`trim(from: 0, to: 0.25)`, round cap) in `LLA.Color.working`, resting from twelve o'clock and turning once per 1.4 s linear, as the motion code does today.
- The pulse (only when `movement == .pulse`): a ring in ink at `ringLine`, diameter 10.5, drawn behind the composited disc and outside its compositing group, `scaleEffect(moved ? 1.6 : 1.0)`, `opacity(moved ? 0 : 1)`, with today's `.easeOut(duration: 1.25).repeatForever(autoreverses: false)`.
- `quiet`: `Color.clear`. The frame, the `.task(id: movement)` block and the accessibility modifiers stay as they are.
- Rewrite the type's doc comment to describe the new drawings.

- [ ] **Step 5: Run the tests**

Run: `swift test --filter ThreadMarkTests` then `swift test --filter "ThreadListTests|ThreadRowTests|BackgroundTaskTileTests"`
Expected: all pass (the fitting sizes of the regular and tiny marks are unchanged).

- [ ] **Step 6: Commit**

```bash
git add Sources/WorkspaceUI/Theme/ThreadMark.swift Tests/WorkspaceUITests/MarkPixels.swift Tests/WorkspaceUITests/ThreadMarkTests.swift
git commit -m "feat(marks): thread marks as discs with cut-out figures"
```

---

### Task 3: Step marks

**Files:**
- Create: `Sources/WorkspaceUI/Theme/StepMark.swift`
- Modify: `Sources/WorkspaceUI/StepRowView.swift` (the `mark` builder, the `symbol` helper goes, the title's colour), `Sources/WorkspaceUI/TaskListRow.swift` (`TaskStepMarkView` goes)
- Test: `Tests/WorkspaceUITests/MarkGeometryTests.swift`, `Tests/WorkspaceUITests/StepRowTests.swift`, `Tests/WorkspaceUITests/TaskListRowTests.swift`

**Interfaces:**
- Consumes: `MarkMetrics`, `ThreadMark` (Tasks 1, 2).
- Produces:

```swift
enum StepMarkDrawing: Equatable, Sendable, CaseIterable {
  case check, working, pause, bang, slashedCircle, bar, pendingRing, unknownRing, none
  init(_ mark: DenseTranscript.StepRow.Mark)
  init(_ mark: TaskStepMark)
  /// The drawing as one filled outline in the 12 by 12 box scaled to `rect`, at step line `line`.
  /// `nil` for `working` (drawn by `ThreadMark`), `unknownRing` (a dashed stroke) and `none`.
  func path(in rect: CGRect, line: CGFloat) -> Path?
}

/// A step's mark in the 12 pt box, growing with the text as `ThreadMark` does. Muted, except the "!" in ink.
struct StepMarkView: View {
  init(_ drawing: StepMarkDrawing, animated: Bool = true)
}

extension StepRowView {
  /// A failed step's title is ink; every other title is muted.
  static func titleIsInk(_ mark: DenseTranscript.StepRow.Mark) -> Bool
}
```

- [ ] **Step 1: Write the failing tests**

In `MarkGeometryTests`:

```swift
  @Test func aRowsMarkTakesItsDrawing() {
    typealias Mark = DenseTranscript.StepRow.Mark
    let expected: [(Mark, StepMarkDrawing)] = [
      (.done, .check), (.running, .working), (.waiting, .pause), (.failed, .bang),
      (.declined, .slashedCircle), (.unfinished, .bar), (.none, .none),
    ]
    for (mark, drawing) in expected { #expect(StepMarkDrawing(mark) == drawing, "\(mark)") }
  }

  @Test func aPlanStepsMarkTakesItsDrawing() {
    let expected: [(TaskStepMark, StepMarkDrawing)] = [
      (.done, .check), (.running, .working), (.pending, .pendingRing), (.unfinished, .bar), (.unknown, .unknownRing),
    ]
    for (mark, drawing) in expected { #expect(StepMarkDrawing(mark) == drawing, "\(mark)") }
  }

  @Test func theStepDrawingsAreTheSpecs() throws {
    let line: CGFloat = 1.1
    let check = try #require(StepMarkDrawing.check.path(in: box, line: line))
    for point in [CGPoint(x: 2.9, y: 6.3), CGPoint(x: 5, y: 8.4), CGPoint(x: 9.1, y: 3.8)] { #expect(check.contains(point)) }
    let pause = try #require(StepMarkDrawing.pause.path(in: box, line: line)).boundingRect
    #expect(close(pause.width, 2 * (line + 0.15) + 1.7) && close(pause.height, 5.2) && close(pause.midX, 6) && close(pause.midY, 6))
    let bar = try #require(StepMarkDrawing.bar.path(in: box, line: line)).boundingRect
    #expect(close(bar.width, 7) && close(bar.height, line) && close(bar.midY, 6))
    let bang = try #require(StepMarkDrawing.bang.path(in: box, line: line))
    #expect(bang.contains(CGPoint(x: 6, y: 4)) && bang.contains(CGPoint(x: 6, y: 9.4)) && !bang.contains(CGPoint(x: 6, y: 8)))
    let slashed = try #require(StepMarkDrawing.slashedCircle.path(in: box, line: line))
    #expect(slashed.contains(CGPoint(x: 6, y: 2)) && slashed.contains(CGPoint(x: 6, y: 6)) && !slashed.contains(CGPoint(x: 4.5, y: 4.5)))
    let pending = try #require(StepMarkDrawing.pendingRing.path(in: box, line: line)).boundingRect
    #expect(close(pending.width, 8))
    #expect(StepMarkDrawing.working.path(in: box, line: line) == nil)
    #expect(StepMarkDrawing.none.path(in: box, line: line) == nil)
  }
```

In `StepRowTests`:

```swift
  @Test func onlyAFailedStepsTitleIsInk() {
    typealias Mark = DenseTranscript.StepRow.Mark
    #expect(StepRowView.titleIsInk(.failed))
    for mark in [Mark.done, .running, .waiting, .declined, .unfinished, .none] { #expect(!StepRowView.titleIsInk(mark), "\(mark)") }
  }
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter "MarkGeometryTests|StepRowTests"`
Expected: does not compile ("cannot find 'StepMarkDrawing'").

- [ ] **Step 3: Implement `StepMarkDrawing` and `StepMarkView` in `Theme/StepMark.swift`**

Geometry in box units, L the step line; every outline is filled, strokes via `strokedPath` with round caps and joins:

| Case | Geometry |
|---|---|
| `check` | Stroke at L: (2.9, 6.3) to (5, 8.4) to (9.1, 3.8). |
| `pause` | Two rounded bars, each L + 0.15 wide and 5.2 tall, 1.7 apart, centred on (6, 6). |
| `bang` | Stroke at L + 0.25: (6, 2.5) to (6, 6.8). Dot of radius 0.6 × (L + 0.25) at (6, 9.4). |
| `slashedCircle` | Stroke at L − 0.15: a circle of radius 4, and (3.25, 8.75) to (8.75, 3.25). |
| `bar` | A rounded bar 7 wide and L tall, centred on (6, 6). |
| `pendingRing` | Stroke at 1: a circle of outer diameter 8 (as today's `strokeBorder`). |

`StepMarkView`: a `@ScaledMetric(relativeTo: .body)` box of `LLA.Metrics.mark`; `working` is `ThreadMark(state: .working, animated: animated)`; `unknownRing` is today's dashed 8 pt circle (`lineWidth: 1, dash: [2, 2]`); `bang` fills in `LLA.Color.ink`, every other outline in `LLA.Color.muted`; L is `MarkMetrics.current.stepLine`. The view sets no accessibility of its own (both callers hide it).

- [ ] **Step 4: Use it**

- `StepRowView.mark`: `StepMarkView(StepMarkDrawing(row.mark))`, hidden from accessibility as today; delete `symbol(_:_:)`. The title's `foregroundStyle` becomes `Self.titleIsInk(row.mark) ? LLA.Color.ink : LLA.Color.muted`.
- `TaskListRow`: replace `TaskStepMarkView(mark: step.mark)` with `StepMarkView(StepMarkDrawing(step.mark))`, keeping its alignment guide; delete `TaskStepMarkView`.

- [ ] **Step 5: Run the tests**

Run: `swift test --filter "MarkGeometryTests|StepRowTests|TaskListRowTests|DenseTranscriptViewTests"`
Expected: all pass.

- [ ] **Step 6: Commit**

```bash
git add Sources/WorkspaceUI/Theme/StepMark.swift Sources/WorkspaceUI/StepRowView.swift Sources/WorkspaceUI/TaskListRow.swift Tests/WorkspaceUITests
git commit -m "feat(marks): step marks drawn by the family; a failed step's title in ink"
```

---

### Task 4: Step glyphs

**Files:**
- Create: `Sources/WorkspaceUI/Theme/StepGlyph.swift`
- Modify: `Sources/WorkspaceUI/StepRowView.swift` (the `line` builder), `Sources/WorkspaceUI/DenseTranscript.swift` (`workingToolNames` loses `private`)
- Test: `Tests/WorkspaceUITests/StepGlyphTests.swift`, `Tests/WorkspaceUITests/StepRowTests.swift`

**Interfaces:**
- Consumes: `MarkMetrics` (Task 1); `DenseTranscript.StepRow` (`kind`, `item`), `DenseTranscript.workingToolNames`.
- Produces:

```swift
enum StepGlyph: String, CaseIterable, Sendable {
  case command, edit, read, web, tool, agents, plan, think
  /// The glyph a row takes; `nil` for a message row and a plan row, which draw as themselves.
  static func of(_ row: DenseTranscript.StepRow) -> StepGlyph?
  /// One filled outline in the 12 by 12 box scaled to `rect`, at glyph line `line`.
  func path(in rect: CGRect, line: CGFloat) -> Path
}

/// A glyph in its own 12 pt box, growing with the text. Hidden from accessibility: the title says it.
struct StepGlyphView: View {
  init(_ glyph: StepGlyph, color: Color = LLA.Color.muted)
}
```

- [ ] **Step 1: Write the failing tests**

`StepGlyphTests` builds rows with the helpers `StepRowTests` already has for a `DisplayItem` of a type and payload (reuse them; move them to a shared file if they are private).

```swift
@Suite struct StepGlyphTests {
  // glyph(type:name:kind:) builds a StepRow from a DisplayItem of `type`, payload ["name": name], and `kind`.

  @Test func eachItemTypeTakesItsGlyph() {
    #expect(glyph(type: "commandExecution") == .command)
    #expect(glyph(type: "fileChange") == .edit)
    #expect(glyph(type: "imageView") == .read)
    #expect(glyph(type: "webSearch") == .web)
    #expect(glyph(type: "subAgent", kind: .agent(steps: 2)) == .agents)
    #expect(glyph(type: "collabAgentToolCall") == .agents)
    #expect(glyph(type: "reasoning", kind: .thought) == .think)
  }

  @Test(arguments: [
    ("Bash", StepGlyph.command), ("Edit", .edit), ("Write", .edit), ("MultiEdit", .edit), ("NotebookEdit", .edit),
    ("Read", .read), ("Grep", .read), ("Glob", .read), ("LS", .read),
    ("WebSearch", .web), ("WebFetch", .web), ("Task", .agents), ("Agent", .agents),
    ("TodoWrite", .plan), ("ExitPlanMode", .plan), ("AskUserQuestion", .plan),
  ])
  func aNamedToolTakesItsGlyph(name: String, expected: StepGlyph) {
    #expect(glyph(type: "toolUse", name: name, kind: .other) == expected)
  }

  @Test func anUnlistedToolTakesTheToolGlyph() {
    for type in ["mcpToolCall", "dynamicToolCall", "toolCall", "imageGeneration", "somethingNew"] {
      #expect(glyph(type: type) == .tool, "\(type)")
    }
    #expect(glyph(type: "toolUse", name: "mcp__server__thing") == .tool)
    #expect(glyph(type: "toolUse", name: nil) == .tool)
  }

  @Test func aMessageAndAPlanRowTakeNone() {
    #expect(glyph(type: "agentMessage", kind: .message) == nil)
    #expect(glyph(type: TaskList.itemType, kind: .plan) == nil)
  }

  @Test func everyGlyphFitsItsBox() {
    let box = CGRect(x: 0, y: 0, width: 12, height: 12)
    for glyph in StepGlyph.allCases {
      let bounds = glyph.path(in: box, line: 1.0).boundingRect
      #expect(box.contains(bounds), "\(glyph)")
      #expect(bounds.width > 6 && bounds.height > 5, "\(glyph)")
    }
  }
}
```

In `StepRowTests.StepRowViewTests` (the hosted-view suite), beside `atAnAccessibilitySizeTheTitleWraps` and using its hosting helper:

```swift
    @Test func aStepRowsTitleStartsAfterItsMarkAndGlyph() {
      // Host a done commandExecution row with a short title at the default size, with the suite's helper.
      // Its fitting width is 20 more than the same row measured before this task: LLA.Metrics.mark + LLA.Space.s.
      // Measure the old width first (run the helper on today's view) and write it into the test as a number.
      #expect(fittingWidth(of: shortCommandRow) == oldWidth + LLA.Metrics.mark + LLA.Space.s)
    }

    @Test func atAnAccessibilitySizeTheGlyphStaysWithTheTitle() {
      // The same row with a long title at .accessibility2, hosted at the suite's row width, as
      // `atAnAccessibilitySizeTheTitleWraps` hosts it: taller than at the default size, and no wider than it was given.
      #expect(height(of: longRow, at: .accessibility2) > height(of: longRow, at: .large))
      #expect(fittingWidth(of: longRow, at: .accessibility2) <= rowWidth)
    }
```

`fittingWidth`, `height`, `rowWidth` and the two rows stand for what the suite already has (`NSHostingView` and its fitting size); use its helpers and names.

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter "StepGlyphTests|StepRowTests"`
Expected: does not compile ("cannot find 'StepGlyph'").

- [ ] **Step 3: Implement `StepGlyph` in `Theme/StepGlyph.swift`**

`of(_:)`, first match wins:

1. `row.kind == .message` or `.plan`: `nil`.
2. `row.kind == .thought`: `.think`.
3. `row.kind` is `.agent`, or the item's type is `subAgent` or `collabAgentToolCall`: `.agents`.
4. By item type: `commandExecution` → `.command`; `fileChange` → `.edit`; `imageView` → `.read`; `webSearch` → `.web`.
5. `toolUse`, by `payload["name"]`: Bash → `.command`; Edit, Write, MultiEdit, NotebookEdit → `.edit`; Read, Grep, Glob, LS → `.read`; WebSearch, WebFetch → `.web`; Task, Agent → `.agents`; any name in `DenseTranscript.workingToolNames` → `.plan`.
6. Anything else: `.tool`.

`path(in:line:)`, box units, every stroke at `line` unless noted, round caps and joins, returned as one filled outline:

| Glyph | Geometry |
|---|---|
| `command` | At `line + 0.1`: (2.4, 3.5) to (5.3, 6) to (2.4, 8.5); and (6.6, 8.9) to (9.8, 8.9). |
| `edit` | The closed polygon (8.3, 2.2), (9.8, 3.7), (4.3, 9.2), (2.3, 9.7), (2.8, 7.7). |
| `read` | A page: from (3.3, 1.8) to (6.8, 1.8), to (8.8, 3.8), down to (8.8, 9.6), a 0.6 corner to (8.2, 10.2), to (3.3, 10.2), a 0.6 corner to (2.7, 9.6), up to (2.7, 2.4), a 0.6 corner back to (3.3, 1.8). Two lines: (4.5, 6) to (7.5, 6) and (4.5, 7.9) to (7.5, 7.9). |
| `web` | A circle of radius 4.3 at (6, 6); an ellipse of radii 1.9 and 4.3 on the same centre; (1.8, 6) to (10.2, 6). |
| `tool` | The closed hexagon (6, 1.6), (9.8, 3.8), (9.8, 8.2), (6, 10.4), (2.2, 8.2), (2.2, 3.8); and from (6, 6) to (9.8, 3.8), to (6, 10.4) and to (2.2, 3.8). |
| `agents` | (3.4, 4) to (3.4, 8); (3.4, 6.2) to (6.6, 6.2), then a quarter arc of radius 2 centred (6.6, 4.2) to (8.6, 4.2), then to (8.6, 4.0). Filled dots of radius 1.1 at (3.4, 2.9), (3.4, 9.1) and (8.6, 2.9). |
| `plan` | (2.2, 3.5) to (3.1, 4.4) to (4.6, 2.7); (6.4, 3.7) to (9.8, 3.7); (2.2, 7.9) to (3.1, 8.8) to (4.6, 7.1); (6.4, 8.1) to (9.8, 8.1). |
| `think` | The closed star through (6, 1.6), (10.4, 6), (6, 10.4), (1.6, 6), each side a cubic: to (10.4, 6) with controls (6.45, 4.1), (7.9, 5.55); to (6, 10.4) with (7.9, 6.45), (6.45, 7.9); to (1.6, 6) with (5.55, 7.9), (4.1, 6.45); to (6, 1.6) with (4.1, 5.55), (5.55, 4.1). Stroked, not filled. |

`StepGlyphView`: a `@ScaledMetric(relativeTo: .body)` box of `LLA.Metrics.mark`, the outline filled in `color` at `MarkMetrics.current.glyphLine`, `.accessibilityHidden(true)`.

Before fixing the tool names, check them against what the adapters really send: search the fixtures under `Tests/ClaudeAdapterTests/Fixtures/` and `Tests/CodexAdapterTests/Fixtures/` for `"name"` values of tool items. A name the fixtures use for one of the listed actions and the table lacks is added to the table and to `aNamedToolTakesItsGlyph`; anything else stays "Use a tool".

- [ ] **Step 4: Draw it in `StepRowView.line`**

In the inner `HStack`, between `mark` and `title`: `if let glyph = StepGlyph.of(row) { StepGlyphView(glyph) }`. The stack's spacing is already `LLA.Space.s` (8). The opened output keeps its leading padding (`LLA.Metrics.mark + LLA.Space.s`): it starts under the glyph, so no output gets narrower.

- [ ] **Step 5: Run the tests**

Run: `swift test --filter "StepGlyphTests|StepRowTests|DenseTranscriptViewTests|DenseTranscriptTests|PlainTranscriptTests|TranscriptCorpusTests"`
Expected: all pass. A test that pins a step row's width changes by exactly 20; update the number and say so in the commit.

- [ ] **Step 6: Commit**

```bash
git add Sources/WorkspaceUI/Theme/StepGlyph.swift Sources/WorkspaceUI/StepRowView.swift Sources/WorkspaceUI/DenseTranscript.swift Tests/WorkspaceUITests
git commit -m "feat(steps): a glyph on every step row says what the step does"
```

---

### Task 5: Background tasks, connections and the turn badge

**Files:**
- Modify: `Sources/WorkspaceUI/BackgroundTasks/BackgroundTaskTileModel.swift:7,31-32`, `Sources/WorkspaceUI/Theme/BackgroundTaskMark.swift`, `Sources/WorkspaceUI/Theme/LLAStatusIcon.swift` (`LLASpinner` goes; it has no other user), `Sources/WorkspaceUI/ThreadsView.swift:423-442` (`TurnStatusBadge`)
- Test: `Tests/WorkspaceUITests/BackgroundTaskTileTests.swift`, `Tests/WorkspaceUITests/MarkGeometryTests.swift`

**Interfaces:**
- Consumes: `ThreadMark(state:animated:box:)`, `StepMarkView`, `MarkMetrics`.
- Produces:

```swift
// BackgroundTaskTileModel
enum Mark: Equatable { case running, stopping, danger, finished, stopped }

extension LLAStatus {
  /// The family's drawing for a connection: connected is finished, needs attention is failed,
  /// checking is working; `nil` is the ghost ring (not checked).
  var threadState: ThreadState? { get }
}

extension TurnStatusBadge {
  /// The working mark stands before the words while a turn is submitting, running or stopping on a reachable Mac.
  static func showsWorkingMark(status: TurnStatus, offline: Bool) -> Bool
}
```

- [ ] **Step 1: Write the failing tests**

In `BackgroundTaskTileTests` (use the suite's existing way of making a `BackgroundTask` in a state):

```swift
  @Test func aStoppedTaskIsNotMarkedFinished() {
    #expect(BackgroundTaskTileModel(task: task(state: .stopped)).mark == .stopped)
    #expect(BackgroundTaskTileModel(task: task(state: .completed)).mark == .finished)
    #expect(BackgroundTaskTileModel(task: task(state: .stopped)).outcome == "Stopped")
    #expect(!BackgroundTaskTileModel(task: task(state: .stopped)).outcomeIsDanger)
  }
```

In `MarkGeometryTests`:

```swift
  @Test func aConnectionTakesTheFamilysDrawings() {
    #expect(LLAStatus.ok.threadState == .finished)
    #expect(LLAStatus.attention.threadState == .failed)
    #expect(LLAStatus.busy.threadState == .working)
    #expect(LLAStatus.idle.threadState == nil)
  }

  @Test func theTurnBadgeShowsTheWorkingMarkOnlyWhileAnAgentWorks() {
    for status in [TurnStatus.submitting, .running, .stopping] {
      #expect(TurnStatusBadge.showsWorkingMark(status: status, offline: false), "\(status)")
      #expect(!TurnStatusBadge.showsWorkingMark(status: status, offline: true), "\(status)")
    }
    #expect(!TurnStatusBadge.showsWorkingMark(status: .waitingForUser, offline: false))
  }
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter "BackgroundTaskTileTests|MarkGeometryTests"`
Expected: does not compile (no `.stopped`, no `threadState`, no `showsWorkingMark`).

- [ ] **Step 3: Implement**

- `BackgroundTaskTileModel`: add `.stopped`; `.stopped` tasks map to it. Fix every `switch` over `Mark` the compiler names.
- `BackgroundTaskMark`: `.running` → `ThreadMark(state: .working, animated: animated)`; `.stopping` → a ring of the disc's diameter (`MarkMetrics.current.disc`, scaled with the box) at `workingLine` in ink at 22%; `.danger` → `ThreadMark(state: .failed, animated: false)`; `.finished` → `ThreadMark(state: .finished)`; `.stopped` → `StepMarkView(.bar)`.
- `LLAStatusIcon.glyph`: `if let state = status.threadState { ThreadMark(state: state, box: 16) } else { the ghost ring, as today }`. Its own accessibility modifiers already replace the mark's label. Delete `LLASpinner`.
- `TurnStatusBadge`: where it draws `ProgressView().controlSize(.mini)`, draw `ThreadMark(state: .working).accessibilityHidden(true)` when `showsWorkingMark(status: turn.status, offline: offline != nil)`.

- [ ] **Step 4: Run the tests**

Run: `swift test --filter "BackgroundTaskTileTests|BackgroundTasksViewTests|MarkGeometryTests|InspectorTests"`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add Sources/WorkspaceUI Tests/WorkspaceUITests
git commit -m "feat(marks): tasks, connections and the turn badge take the family's drawings"
```

---

### Task 6: The gate, and the records

**Files:**
- Modify: `Tests/WorkspaceUITests/SnapshotTests.swift:738-760` (the `rowShowsEachStateMark` capture), `docs/milestones.md`
- Create: `docs/decisions/D-NNN-status-marks-and-step-glyphs.md`, `docs/verification/YYYY-MM-DD-status-marks-and-step-glyphs.md`, captures under `docs/screenshots/`

- [ ] **Step 1: Extend the capture**

In the `rowShowsEachStateMark` render, under the existing rows of thread marks, add: a row of `ThreadMark(state:animated:false, tiny: true)` for every state; a row of `StepMarkView` for every `StepMarkDrawing` but `.none`; a row of `StepGlyphView` for every `StepGlyph`; and a row of `LLAStatusIcon` for the four `LLAStatus` values. Raise the capture's height to fit.

- [ ] **Step 2: Run the whole suite, the format check and both app builds**

Run:
```bash
swift build
swift test
swift format lint --strict --recursive Sources Tests Apps Package.swift
./Scripts/generate-project.sh
xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'
xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'
./Scripts/test-ios-layout.sh
```
Expected: every command succeeds. The iOS build also compiles the widget, which shares `ThreadMark`.

- [ ] **Step 3: Capture and look**

Run: `B4APP_SNAPSHOT_DIR="$TMPDIR/b4app-marks" swift test --filter SnapshotTests`
Look at `rowShowsEachStateMark-light.png` and `-dark.png`, and the transcript captures that show step rows. Check, and write down each result: the three ink discs differ at a glance; the figures are holes on the selected row; the finished ring and the working ring match the discs' diameter; the tiny figures are open; each glyph is legible at 12 pt; the lines are no heavier than the row's text. Copy the two mark captures to `docs/screenshots/status-marks-light.png` and `-dark.png`.

- [ ] **Step 4: Look at it running**

Build and run the Mac app and the iPhone app (Simulator) against a local coordinator with a thread in each state (the fixture runtimes will do). Look at: the sidebar and a turn's opened steps on the Mac; the thread list, the tab strip and the Home Screen widget on the iPhone; the approval pulse moving; Reduce Motion on; Bold Text on; both appearances. If a line weight needs a tenth of a point either way, or a tiny figure fills in, change the number in `MarkMetrics` and its test, and record the change. Archive any Codex thread a live run created with `Scripts/archive-test-threads.py --created-id`.

- [ ] **Step 5: Write the records**

- `docs/decisions/D-NNN-status-marks-and-step-glyphs.md`, numbered with `Scripts/docs-index.sh --next` when the pull request is opened, in the log's one-bullet style (read a recent file first). It states the family (the drawings, sizes and lines as built), the step marks and glyphs and the row-to-glyph table; that it amends D-204 (the marks), D-217 (failed is an ink disc with "!", not a danger disc with a cross), D-081 (the connection icon) and D-255 (the step row gains a glyph and a failed step's title is ink); and that the drawn marks and glyphs are a recorded exception to D-036's rule against icon sets, because they carry state.
- `docs/verification/YYYY-MM-DD-status-marks-and-step-glyphs.md`, first line `## YYYY-MM-DD: <title>`: the commands of Step 2 with their results, what Steps 3 and 4 found, and what was not checked.
- `docs/milestones.md`: one line, in the file's style, saying the status marks and step glyphs are implemented and how far they are tested.

- [ ] **Step 6: Check the records and commit**

Run: `Scripts/docs-index.sh --check`
Expected: passes.

```bash
git add Tests/WorkspaceUITests/SnapshotTests.swift docs/decisions docs/verification docs/milestones.md docs/screenshots
git commit -m "docs: record the status marks and step glyphs, with captures"
```
