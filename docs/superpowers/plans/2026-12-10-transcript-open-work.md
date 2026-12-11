# Transcript and composer for open work: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A turn that ended while its agents still run is drawn as running, its agents' rows run until they end, a stopped agent reads "Stopped", a runtime turn is a group of its own, and the composer offers Stop beside Send while a thread has open work.

**Architecture:** Every rule is in the projection, `DenseTranscript` (no SwiftUI), and in one pure function the composer reads; the views keep drawing what they are given. `Turn.openWork` and `Turn.origin` are on main (D-259, D-263), and `turn.interrupt` already stops open work with no active turn (D-263), on the Mac and through the relay. This change writes no protocol, coordinator, hub or mirror code.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-11-19-runtime-turns-and-open-work-design.md`, section "Transcript and composer" (change 5 of "Order of work").

## Global Constraints

- Base: `origin/main`. Independent of PRs 249 (Claude) and 252 (Codex): it keys on the adapter-neutral contract, an agent item's `payload.agent == true` and its `status`, never on one runtime's item type. Tests build Claude-shaped agent items (`toolUse` `Task`) with `agent: true`; PR 252's `subAgent` type is not on main.
- "A terminal turn with open work draws its line as running: the mark turns, the running agent is named, the clock counts from the turn's start. When open work reaches zero the line shows its count and duration."
- "While a turn has open work, every top-level message of it stays visible, as for a running turn."
- "An agent row is running while its item is `inProgress` and its turn has open work, even though the turn is terminal. Its `inProgress` children are running too. Any other `inProgress` step of a terminal turn is still drawn as unfinished."
- "A `stopped` agent is drawn with the unfinished mark and the word 'Stopped'."
- "A runtime turn (one whose `origin` is set) is a group of its own with no message above it: its line if it did any work or is running, then its answer. A wake-up turn that only replies is just the reply."
- "Stop stands beside Send while a turn is active or the thread has open work." Sending during an active turn stays refused until change 6: while a turn is active the composer is as today (Stop in Send's place).
- `WorkspaceUI` talks only to `WorkspaceClient`; no new imports. The phone and the Mac share every rule (the composer and the projection are shared code).
- `swift format lint --strict --recursive Sources Tests Apps Package.swift` clean; `Scripts/docs-index.sh --check` passes.
- Decision: one file `docs/decisions/D-NNN-transcript-open-work.md` (number from `Scripts/docs-index.sh --next` when the PR opens), gate record `docs/verification/2026-12-10-transcript-open-work.md`, a `docs/milestones.md` line, and AGENTS.md's DenseTranscript sentence names the rule.

## Review Focus

1. A turn from before change 3 with an agent left `inProgress` and `openWork` 0 still reads "Unfinished", never running (no clock that never stops). — Task 1 test `anOldTurnsOpenAgentStaysUnfinished`.
2. An agent the coordinator closed as `stopped` reads "Stopped"; a tool step a turn left open reads "Unfinished", as today. — Task 1 tests.
3. `openWork` drops to 0 while the thread is open: the line goes from running to "N steps · duration" with no stale clock, and the duration runs to the last agent's end (`updatedAt`). — Task 1 `theLineEndsWhenOpenWorkReachesZero`.
4. A runtime turn arriving between two owner turns is never merged into the owner's group, and a turnless item after it joins it, not the owner's. — Task 2 tests.
5. Stop with open work and no active turn is offered only when `canStop` holds (runtime reachable, no stop waiting) and is absent once open work is 0. — Task 3 test.

---

### Task 1: The projection draws open work

**Files:**
- Modify: `Sources/WorkspaceUI/DenseTranscript.swift` (`layout`, `activityLine`, `settled`, `statusLabel`, `Rows.entries`, `stepRow`)
- Modify: `Sources/WorkspaceUI/TaskListRow.swift:15` only if the word change below reaches it (task-list steps keep `stopped` → unfinished; leave it if untouched)
- Test: `Tests/WorkspaceUITests/DenseTranscriptTests.swift`

**Interfaces:**
- Produces: `DenseTranscript.isOpenAgent(_ item: DisplayItem) -> Bool` (`payload.agent == true` and status `inProgress`); `static func hasOpenWork(_ turn: Turn?) -> Bool` (`turn.status == .terminal && turn.openWork > 0`). `statusLabel("stopped") == "Stopped"`, `statusLabel("unfinished") == "Unfinished"`.

Rules, in the projection:
- `layout`: a group whose turn `hasOpenWork` is treated as `running` for what is visible (every top-level message and the plan) and always has its line.
- `activityLine`: such a turn's state is `.running`; `startedAt` is the turn's `createdAt`; `runningName` is the newest open agent's title (via the existing `runningName(of:tree:)`, which finds it once `settled` leaves it in progress); no duration.
- `settled`: a terminal turn with open work keeps an open agent (`isOpenAgent`) and every descendant of it `inProgress`; `Rows.entries` passes that down (a child settles under its row's turn, so pass a flag `underOpenAgent` from the agent to its children). Everything else in a terminal turn settles as now, but the word for a tool step is `unfinished` (was `stopped`), so the stored `stopped` of a closed agent stays distinguishable. Task lists keep writing `stopped` for their steps (`TaskListRow` reads it).
- `stepRow`: mark `.unfinished` for `unfinished`, `stopped` and `unknown`, as before; the spoken state comes from `statusLabel`, so a stored `stopped` speaks "Stopped" and a settled one "Unfinished". A running agent of a terminal turn has `mark == .running` and a `startedAt` (the clock).
- `duration(of:)` is unchanged: a terminal turn's duration is `updatedAt − createdAt`, and the coordinator moves `updatedAt` when it writes `openWork` (D-263), so it runs to the last agent's end.

- [ ] **Step 1: Write the failing tests** (add an `agent:` flag to the `agent(...)` helper that sets `payload["agent"] = true`, and an `openWork:` parameter to `turn(...)`):
  - `aTerminalTurnWithOpenWorkDrawsARunningLine`: user, agent `a1` (`inProgress`, agent: true), message "I started an agent." in turn `t1` terminal completed openWork 1. Expect the line `state == .running`, `text == "Agent: find the slow query"`, `startedAt == began`, `duration == nil`, `marked`; the message is drawn after the line; no `.note`.
  - `itsOpenAgentRunsAndItsOtherStepsDoNot`: same turn, plus command `c1` `inProgress` at top level and child `k1` (`inProgress`, parent `a1`); open `[t1, a1]`. Expect row `a1` mark `.running` with `startedAt`, `k1` `.running`, `c1` `.unfinished` and `state == "Unfinished"`.
  - `everyMessageStaysVisibleWhileOpenWorkRuns`: two messages with a step between them, openWork 1: both messages drawn after the line, closed.
  - `theLineEndsWhenOpenWorkReachesZero`: agent `completed`, openWork 0, `updatedAt` = began + 72s: line `.ended`, `text == "1 step"`, `durationText == "1m 12s"` (use `ActivityTime.duration(72)` for the expected string).
  - `aStoppedAgentReadsStopped`: agent stored `stopped`, openWork 0: row mark `.unfinished`, `state == "Stopped"`.
  - `anOldTurnsOpenAgentStaysUnfinished`: agent `inProgress` **without** `agent: true`, openWork 0, terminal: row `.unfinished`, `state == "Unfinished"`, line `.ended`. And the same with `agent: true` but openWork 0: also unfinished.
  - Update existing tests that assert a settled step's payload status is `"stopped"` to `"unfinished"` (the drawn word "Unfinished" is unchanged).
- [ ] **Step 2:** `swift test --filter DenseTranscript` — the new tests fail.
- [ ] **Step 3:** Implement the rules above.
- [ ] **Step 4:** `swift test --filter "DenseTranscript|TaskList|TranscriptView"` — all pass; lint clean.
- [ ] **Step 5:** Commit `feat(ui): a turn's open work draws as running until its agents end`.

### Task 2: A runtime turn is a group of its own

**Files:**
- Modify: `Sources/WorkspaceUI/DenseTranscript.swift` (only if a test fails: grouping already keys on `turnId`)
- Test: `Tests/WorkspaceUITests/DenseTranscriptTests.swift`

**Interfaces:**
- Consumes: Task 1's `hasOpenWork`.

- [ ] **Step 1: Write the tests** (`turn(...)` gains `origin:`):
  - `aRuntimeTurnStandsAloneAfterTheOwnersTurn`: `t1` (user, agent completed, message) then runtime `t2` (`origin: "task-notification"`, message "The query sorts without the index.") — entries: `u1`, line `t1`, `t1`'s reply, then `t2`'s reply, no line for `t2`, no user entry in `t2`'s group.
  - `aRunningRuntimeTurnHasItsLine`: runtime `t2` `.running` with no items: one `.line` `steps-t2` `.running`, nothing above it.
  - `aRuntimeTurnThatWorkedHasItsLine`: runtime `t2` terminal with a command and a message: line then message.
  - `aTurnlessItemAfterARuntimeTurnJoinsIt`: a turnless system item after `t2`'s message is drawn in `t2`'s group.
  - `theWindowNeverStartsInsideARuntimeTurnsGroupForLackOfAUser`: not needed if `window` keeps its rule; skip unless a test above shows a problem.
- [ ] **Step 2:** Run; if all pass, the projection already holds the rule and only the tests are committed. If one fails, fix it in `layout`/`groupKeys` and say why in the commit.
- [ ] **Step 3:** Commit `test(ui): a runtime turn is a group of its own` (or `feat(ui): ...` with the fix).

### Task 3: Stop beside Send while the thread has open work

**Files:**
- Modify: `Sources/WorkspaceUI/ComposerView.swift` (`sendOrStop`, `canSend`)
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift` (`ThreadDetail.openWork`)
- Modify: `Sources/WorkspaceUI/Palette/CommandCatalog.swift:428-435` (`threadStop` availability)
- Test: `Tests/WorkspaceUITests/DenseComposerTests.swift` or a new `Tests/WorkspaceUITests/ComposerControlsTests.swift`; `Tests/WorkspaceUITests/PaletteTests.swift`

**Interfaces:**
- Produces: `ThreadDetail.openWork: Int` (sum of `turns.map(\.openWork)`); `ComposerView.Controls` enum `{ send, stop, sendAndStop }` and `static func controls(activeTurn: Turn?, openWork: Int) -> Controls`: active turn → `.stop`; else open work > 0 → `.sendAndStop`; else `.send`.

- [ ] **Step 1: Write the failing tests:** `controls(activeTurn: nil, openWork: 0) == .send`; `(nil, 2) == .sendAndStop`; `(running turn, 0) == .stop`; `(running turn, 1) == .stop`. Palette: a thread with no active turn and a terminal turn of openWork 1, opened, `canStop` true → `threadStop` `.available`; openWork 0 → unavailable "No turn is running." (keep the words).
- [ ] **Step 2:** Run; they fail.
- [ ] **Step 3:** Implement. In `.sendAndStop` the composer draws Stop (the same `ComposerCircleStyle` button, identifier `stop`, disabled when `!model.canStop(thread)`) just before Send (identifier `send`, enabled by `canSend` as today); Stop calls `model.stop()`, which already sends `turn.interrupt` (coordinator stops open work with no active turn). `WorkspaceModel.stop()` and the relay path need no change; confirm by reading `SessionService.turnInterrupt` and `RelayExecutor` `.turnInterrupt`. The `.stop` case keeps today's disabling (`nativeTurnId == nil`, stopping, reconciling). The palette's `threadStop`: with no open turn but `detail.openWork > 0` and the thread opened and `canStop`, it is available.
- [ ] **Step 4:** `swift test --filter "Composer|Palette"`; build both apps: `xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'` and the iOS scheme (`./Scripts/generate-project.sh` first if the project is missing).
- [ ] **Step 5:** Commit `feat(ui): Stop stands beside Send while a thread's agents work`.

### Task 4: Docs, full suite, and a look in the app

**Files:**
- Create: `docs/decisions/D-NNN-transcript-open-work.md`, `docs/verification/2026-12-10-transcript-open-work.md`
- Modify: `docs/milestones.md`, `AGENTS.md` (the DenseTranscript sentence: "a turn with open work draws as running until its agents end; a runtime turn is a group with no message")

- [ ] **Step 1:** Decision (amends D-255 and D-263): the rules from Tasks 1–3, the `unfinished` word split and why, Send stays refused during an active turn until change 6, and the parked items.
- [ ] **Step 2:** Full suite in CI's halves (`B4APP_TEST_POSTGRES_DIR=/tmp/b4pg-vb`), lint, `Scripts/docs-index.sh --check`.
- [ ] **Step 3:** Draw it: a `DenseTranscriptViewTests` snapshot-free check that the opened view of Task 1's first case lays out (no crash, line and rows present), and, if a Claude-capable coordinator is reachable, the Mac app with a background agent (the gate record says plainly what was and was not seen).
- [ ] **Step 4:** Commit `docs: the transcript draws open work (D-NNN)`.
