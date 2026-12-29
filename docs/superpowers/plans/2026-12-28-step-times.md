# Step Times Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Under a finished turn's opened line on the Mac, each step of its plan shows when it ran and for how long, and the longest stands out.

**Architecture:** One pure rule, `StepTimes`, walks the items `TurnPlan` has filed under the steps and cuts the turn into stretches. `PlanRow` carries each step's result and `PlanStepRow` draws it.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-28-step-times-design.md` (approved).

## Global Constraints

- Branch `blove/step-times` from a freshly fetched `origin/main`. One commit a task, files staged by name, trailer `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`. `swift format lint --strict --recursive Sources Tests Apps Package.swift` is clean before each.
- The owner, 2026-12-28: "build after plans are reviewed, pr, merge on green". Nothing is built before the owner's review of this plan. Then one pull request, merged once its own checks pass. The pictures go to the owner when it opens; merging does not wait for a reply to them, which replaces "the owner sees it before it merges" in the design.
- Colours only as `LLA` tokens. `WorkspaceUI` talks only to `WorkspaceClient`. No prompt, command or plan text in a log.
- Tests: `./Scripts/test-swift.sh --filter '<Suites>'`, one heavy run at a time on this Mac. Never the owner's app or data directory.
- `WorkspaceUI` only, and only `DenseTranscript.Form.card`. The iPhone's and iPad's form gives the same entries as before.
- The row stays `CardMetrics.row` (28 pt) tall.
- The times add up exactly to the seconds the turn's line says.
- Nothing is drawn where the time is not known.

## Decisions

- Seconds are the differences of rounded-down boundaries, so they always add up.
- The track is 120 pt wide and is there only when the row has at least 440 pt; the time is there at every width. A bar is at least 3 pt wide.
- A stretch begins at its first item's `createdAt`. An item stamped before the stretch it follows, or after the turn's end, is held between the two.

## Review Focus

1. Items whose times go backwards (a clock set back, a synced thread): no negative time or bar. Task 1.
2. Two steps with the same words: each keeps its own time. Task 1.
3. A turn that took under a second, or whose end is not known: no times and no division by zero. Task 1.
4. An agent that returns to step 1 after step 2: two bars and one sum. Task 1.
5. A long step name in a narrow window: it is cut with an ellipsis, never pushed under the time. Task 2.

---

### Task 1: The rule

**Files:** Create `Sources/WorkspaceUI/ThreadCard/StepTimes.swift`, `Tests/WorkspaceUITests/StepTimesTests.swift`.

**Consumes:** `TurnPlan`, `DenseTranscript.duration(of:)`, `DenseTranscript.hasOpenWork(_:)`.

**Produces:**

```swift
struct StepTimes: Equatable, Sendable {
  struct Stretch: Equatable, Sendable { var from: Double; var to: Double }  // shares of the turn, 0…1
  var seconds: Int
  var stretches: [Stretch]
  var isLongest: Bool
  /// By `TurnPlan.Step.id`. Empty unless at least two steps have a time.
  static func of(_ plan: TurnPlan, turn: Turn?) -> [String: StepTimes]
}
```

- [ ] **Step 1: Failing tests,** with `CardFixture` (`runs(_:step:at:took:)`, `ended(took:)`). `CardFixture.finished` stays as it is; the suite builds its own items.

```swift
@Test func theDesignsTurn() {
  let times = times(took: 130, [("c1", 0, 2), ("c2", 1, 38), ("c3", 2, 50), ("c4", 3, 115)])  // id, step, at
  #expect(times.map(\.seconds) == [38, 12, 65, 15])
  #expect(times.map(\.isLongest) == [false, false, true, false])
  #expect(times[0].stretches == [.init(from: 0, to: 38.0 / 130)])
}
@Test func aStepReturnedToHasTwoStretches() {
  let times = times(took: 100, [("c1", 0, 0), ("c2", 1, 30), ("c3", 0, 60), ("c4", 1, 90)])
  #expect(times.map(\.seconds) == [60, 40])
  #expect(times[0].stretches.count == 2)
}
```

`itAlwaysAddsUp`: starts at fractions of a second (`0.4`, `1.9`, `7.6` of 11.2 s) sum to `duration(of:)`. `aStepWithoutWorkHasNoTime`: absent from the result, its time with the step before. `workBeforeTheFirstStepIsItsOwn`. `aTieHasNoLongest`. `noTimes`: one timed step, a plan whose work is all `loose`, a nil turn, a turn with open work, one whose submission is unknown, and one that took 0 s each give an empty result. `aClockSetBackGivesNoNegativeTime`: items at 0, 50, 20, 80 of 100 s keep every stretch in order and add up to 100. `aStoppedOrFailedTurnHasTimes`.

- [ ] **Step 2: Run** `./Scripts/test-swift.sh --filter StepTimesTests`. Expected: does not compile.
- [ ] **Step 3: Implement.** Gather every step's items with their step, in `sequence` order; a new stretch begins where the step changes; the first begins at 0 and the last ends at the turn's end.
- [ ] **Step 4: Run** again. Expected: PASS.
- [ ] **Step 5: Commit** "Work out how long each step of a finished turn took".

### Task 2: The rows

**Files:** Modify `TurnLine.swift` (`PlanRow`, `opened`), `TurnLineRow.swift` (`PlanStepRow`, `CardStepRow`). Test `TurnLineTests.swift`, `ThreadCardViewTests.swift`.

**Produces:** `PlanRow.time: StepTimes?` (default nil); `CardStepRow.time: StepTimes?` (default nil).

- [ ] **Step 1: Failing tests.** The opened line's `PlanRow`s carry their times, and `spoken` is "Run the sync tests, done, 1 minute 5 seconds, longest step". Without a time, `spoken` is as now. `theOtherFormIsUnchanged`: the same turn in `.line` gives entries equal to those without times. In `ThreadCardViewTests`, `stepTimesKeepTheRowsHeight`: every `plan-step` is 28 pt at 480 and 720, with a long step name.
- [ ] **Step 2: Run** `--filter 'TurnLineTests|ThreadCardViewTests|StepTimesTests'`. Expected: FAIL.
- [ ] **Step 3: Implement.** At the row's end, `ViewThatFits` of track and time (least width 440), then the time alone, as `ActivityTime.clock`, monospaced digits. Track: a 1 pt `rule` line with 6 pt bars, `muted`; the longest step's words, bar and time in ink. The step's words have the lower layout priority and are cut at the tail.
- [ ] **Step 4: Run** again with `CardMotionTests|StepRowTests`. Expected: PASS.
- [ ] **Step 5: Pictures,** light and dark at 480 and 720: the design's turn, a step returned to, a long name, an old turn without times.
- [ ] **Step 6: Commit** "Show when each step ran and for how long".

### Task 3: Real turns, record and pull request

- [ ] **Step 1: Look at one real Codex and one real Claude turn** with a plan of three steps, in a throwaway data directory and folder. Compare each step's start with what the turn did. If either runtime stamps a message at its end, so that a step starts late by more than a few seconds, note how much in the verification record. Archive the Codex thread by its created id with `Scripts/archive-test-threads.py`.
- [ ] **Step 2:** Decision file, verification file, one line in `AGENTS.md` on `StepTimes`.
- [ ] **Step 3: Run** `./Scripts/test-swift.sh`, both app builds, `Scripts/docs-index.sh --check`.
- [ ] **Step 4:** Review, fix, open the pull request, send the pictures, merge on green.
