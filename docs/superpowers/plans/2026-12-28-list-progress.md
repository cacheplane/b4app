# Progress in the Thread List Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A working thread whose turn has a plan shows how far along it is as a 40 pt strip in its row, on the Mac, the iPhone and the iPad.

**Architecture:** Both thread queries add the running turn's plan and the plan before it to the `activity` they already build. `ThreadActivity` turns the two into one small `PlanProgress` as it decodes, so one Swift rule serves both databases. The Mac publishes `thread.updated` when that value moves, and the mirror marks a thread changed when a plan row arrives.

**Tech Stack:** Swift 6, SwiftUI, PostgreSQL (Mac), SQLite (mirror), Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-28-list-progress-design.md` (approved).

## Global Constraints

- Branch `blove/list-progress` from a freshly fetched `origin/main`. One commit a task, files staged by name, trailer `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`. `swift format lint --strict --recursive Sources Tests Apps Package.swift` is clean before each.
- The owner, 2026-12-28: "build after plans are reviewed, pr, merge on green". Nothing is built before the owner's review of this plan. Then one pull request, merged once its own checks pass. The pictures go to the owner when it opens; merging does not wait for a reply to them, which replaces "the owner sees it before it merges" in the design.
- Colours only as `LLA` tokens. `WorkspaceUI` talks only to `WorkspaceClient`. No prompt, command or plan text in a log.
- Tests: `./Scripts/test-swift.sh --filter '<Suites>'`, one heavy run at a time on this Mac. Never the owner's app or data directory, but for the one read in Task 1.
- No migration, no hub change, no new synced column or relayed method. An older peer that omits the field shows the spinner.
- Strip: 40 by 4 pt. 2 to 8 steps are segments 2 pt apart; 9 or more are one bar whose current part is at least 3 pt. Done `muted`, now `working`, to come `ghost`.
- It shows only for `ThreadState.working` with a turn that is not terminal, at least two steps, one begun and not all done. Else the spinner.
- Mac: in the mark's place, the current step breathing. Phone: after the task marker and before the time, still, with the spinner leading; none at accessibility text sizes. Reduce Motion: nothing breathes. A step changes colour over 0.2 s.
- Spoken, at every size: "step 4 of 5" after the state.

## A decision the design left open

A plan's steps can finish out of order. The strip draws the count, not each step's own place: the done ones first, then the one under way. So "step 4 of 5" means three are done.

## Review Focus

1. A new turn in a thread whose last plan was finished: the old plan never shows as this turn's progress. Tasks 1 and 2.
2. Claude's list carried over with nothing new begun: spinner, not a nearly full strip. Task 1.
3. Hundreds of threads and one with a very long history: the list is no slower at rest. Task 2.
4. A plan rewritten many times without moving: no stream of list updates. Task 3.
5. A step finishing while a card's button is being pressed: the buttons are not held and nothing moves. Task 4.

---

### Task 1: The rule, and how long plans are

**Files:** Create `Sources/WorkspaceProtocol/PlanProgress.swift`, `Tests/WorkspaceProtocolTests/PlanProgressTests.swift`, `Tests/Fixtures/sidebar/plan-progress.json`. Modify `Attention.swift`.

**Produces:**

```swift
public struct PlanProgress: Codable, Sendable, Equatable {
  public var done: Int
  public var total: Int
  public static func of(_ list: TaskList?, after earlier: TaskList?) -> PlanProgress?
}
// ThreadActivity: public var planProgress: PlanProgress? = nil. Decodes `planProgress`, else works it out from
// `planRows: {"list": payload?, "earlier": payload?}`. Encodes only `planProgress`.
```

- [ ] **Step 1: Measure.** The owner's approval of this plan is their yes to this one read of their store: one read-only `SELECT` of `jsonb_array_length("payload"->'steps')` with its count, over rows of type `taskList`: numbers only, no text, no titles. If they say no, skip this step and say so. If more than a quarter of plans have over eight steps, tell the owner before Task 4.
- [ ] **Step 2: Write the fixture:** `cases`, each a `name`, `status` (the turn's), rows (`list`, `earlier`, and `subAgent` where one exists) and `expected` (`{done, total}` or null). Cases: `three-of-five` {3,5}; `carried-over` (earlier finished 2 of 4, now 1 more done, 1 under way) {1,2}; `carried-over-nothing-begun` null; `reopened` (done earlier, in progress now, one more to come) {0,2}; `between-steps` (1 done, none in progress, 2 pending) {1,3}; `all-done` null; `none-begun` null; `one-step` null; `cleared` null; `sub-agent-only` null; `ended-turn` null.
- [ ] **Step 3: Failing tests.** Every case by `of` (skipping the two only a query can tell, `sub-agent-only` and `ended-turn`). `activityDecodesEither`: `planProgress`, `planRows`, and neither. `activityEncodesNoPlanText`: the encoded JSON of one decoded from `planRows` has no `planRows` and no step's words.
- [ ] **Step 4: Run** `./Scripts/test-swift.sh --filter 'PlanProgressTests|AttentionTests'`. Expected: does not compile.
- [ ] **Step 5: Implement.** Leave out a step that is completed and whose text was completed in `earlier`; then the three conditions.
- [ ] **Step 6: Run** again. Expected: PASS. **Commit** "Say how far a turn is through its plan".

### Task 2: Both thread queries

**Files:** Modify `Sources/WorkspaceStorage/WorkspaceDatabase.swift`, `Sources/WorkspaceMirror/MirrorStore.swift` (`threadWithActivity` in each), `MirrorApply.swift`. Test `ActivityQueryTests.swift`, `MirrorActivityTests.swift`, `MirrorTransportTests.swift`.

- [ ] **Step 1: Failing tests.** In both query suites, `planProgressFollowsTheFixture`: every case written as rows and read by `thread(id:)` and by the list gives `expected`. In `MirrorTransportTests`, `aChangedPlanTellsTheList`: a synced change to a `taskList` item gives one `thread.updated` with the new progress, and one to any other item gives none.
- [ ] **Step 2: Run** `--filter 'ActivityQueryTests|MirrorActivityTests|MirrorTransportTests'`. Expected: FAIL.
- [ ] **Step 3: Implement.** `planRows` is null unless the latest turn's status is not `terminal`. `list` is the turn's last `taskList` item by `sequence` with no `parentNativeItemId`; `earlier` the thread's last one of any other turn. In `MirrorApply.finish`, insert into `touchedThreadIds` the thread of each touched item that is a `taskList`.
- [ ] **Step 4: Run** again. Expected: PASS.
- [ ] **Step 5: Time it.** A temporary store with 500 quiet threads and one of 20,000 items: the list's time on `main` and here, at rest and with that thread running without a plan (the longest search). At rest it is within 5%. Running, it adds under 10 ms; otherwise stop and bring the numbers back, since an index means the migration the design says is not needed.
- [ ] **Step 6: Commit** "Read the running turn's plan with the thread list".

### Task 3: The Mac tells the list

**Files:** Modify `Sources/Coordinator/SessionService.swift`. Test `Tests/CoordinatorTests/PlanStepRecordingTests.swift`.

- [ ] **Step 1: Failing test** `theListHearsOfAStepOnce`: a plan, the same plan again, a reworded step, then a finished step publish `thread.updated` for the first and the last only, after the plan's own event, each with the right `planProgress`. A deleted thread publishes none.
- [ ] **Step 2: Run** `--filter PlanStepRecordingTests`. Expected: FAIL.
- [ ] **Step 3: Implement.** After a `taskList` item's event is published, read the thread; if its `planProgress` differs from the last one kept for that turn, keep it and publish. Dropped with `planSteps` at the turn's end.
- [ ] **Step 4: Run** again. Expected: PASS. **Commit** "Tell the thread list when a plan moves on".

### Task 4: The strip

**Files:** Create `Sources/WorkspaceUI/Theme/PlanStrip.swift`, `Tests/WorkspaceUITests/PlanStripTests.swift`. Modify `SidebarRow.swift`, `SidebarMetrics.swift`. Test `SidebarViewsTests.swift`, `PhoneListViewsTests.swift`, `SidebarAnswerTests.swift`.

**Produces:**

```swift
struct PlanStripLayout: Equatable { struct Piece: Equatable { enum Kind { case done, now, next }
  var kind: Kind; var x: CGFloat; var width: CGFloat }
  static func pieces(_ progress: PlanProgress, width: CGFloat) -> [Piece] }
struct PlanStrip: View { let progress: PlanProgress; let breathes: Bool }
// SidebarMetrics: planStripWidth 40, planStripHeight 4 on both.
```

- [ ] **Step 1: Failing tests.**

```swift
@Test func eightAreSegmentsAndNineABar() {
  #expect(PlanStripLayout.pieces(.init(done: 3, total: 8), width: 40).count == 8)
  let bar = PlanStripLayout.pieces(.init(done: 15, total: 30), width: 40)
  #expect(bar.map(\.kind) == [.done, .now, .next])
  #expect(bar[0].width == 20 && bar[1].width == 3)
  // Near the end the done part gives way, so the step under way is still 3 pt.
  let last = PlanStripLayout.pieces(.init(done: 29, total: 30), width: 40)
  #expect(last.map(\.kind) == [.done, .now])
  #expect(last[0].width == 37 && last[1].width == 3)
}
```

`itAlwaysFillsItsWidth`: for every total from 2 to 60 and every `done` below it, pieces are in order, never overlap and end at 40. View tests: the title's leading edge and the row's height are the same with a strip and a spinner; its trailing edge is the same for every `done`; the phone has spinner, strip and time in that order, and no strip at an accessibility size; the spoken label has "step 4 of 5" once. In `SidebarAnswerTests`, `aStepFinishingHoldsNothing`: a row's progress changes and the card's answers stay live.

- [ ] **Step 2: Run** `--filter 'PlanStripTests|SidebarViewsTests|PhoneListViewsTests|SidebarAnswerTests'`. Expected: FAIL.
- [ ] **Step 3: Implement.** The breath is the current piece's opacity, 1 to 0.45 and back over 1.8 s, stopped where `ThreadMark`'s turn stops (Reduce Motion, a hidden sidebar) and never on the phone. The words go after the reason in `SidebarRow.accessibilityLabel(model:thread:accessories:)`.
- [ ] **Step 4: Run** again. Expected: PASS.
- [ ] **Step 5: Pictures,** light and dark: 2, 8, 9 and 30 steps, a long title, a task marker beside it, the selected row; the phone at ordinary and accessibility sizes, from the layout Simulator. These include what the owner has not seen drawn: a long plan and the iPhone's rows.
- [ ] **Step 6: Commit** "Show a working thread's progress in the list".

### Task 5: Record and pull request

- [ ] **Step 1:** Decision file, verification file (plan lengths if measured, query times), `AGENTS.md` lines on `PlanProgress` and `PlanStrip`.
- [ ] **Step 2: Run** `./Scripts/test-swift.sh`, both app builds, `./Scripts/test-ios-layout.sh` with its tests unedited, `Scripts/docs-index.sh --check`.
- [ ] **Step 3:** Review, fix, open the pull request, send the pictures, merge on green.
