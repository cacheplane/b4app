# Background Tasks Screens Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Show a thread's background tasks and let the owner stop them: tiles in a right panel on the Mac, a page of tiles on the iPhone, a marker on the thread row, and a task notification that opens onto the page.

**Architecture:** `WorkspaceModel` keeps the open thread's rows in `ThreadDetail.backgroundTasks` (from `thread.read`, patched by `background_task.changed` / `.removed`, re-read on every refetch) and sends `backgroundTask.stop` and `tasksSeenAt` through `WorkspaceClient`; the phone's transport relays underneath, so the views are the same on both platforms. Everything a tile says is computed by a pure `BackgroundTaskTileModel`; `BackgroundTaskTile` and `BackgroundTasksView` only draw it. The Mac hosts the view in `InspectorPanel` (one registered `InspectorPane`), the iPhone pushes it as a page from the thread.

**Tech Stack:** Swift 6, SwiftUI (macOS 26, iOS 26), Swift Testing (`swift test`), XCUITest through `./Scripts/test-ios-layout.sh`.

**Spec:** `docs/superpowers/specs/2026-12-14-background-tasks-design.md` (sections "What a thread knows about its tasks", "Notifications: Opening it", "Mac UI", "iPhone UI", "The thread row"; order of work steps 6 and 7). Mockups: `docs/superpowers/specs/2026-12-14-background-tasks/task-tiles.html` (style C) and `phone-entry.html` (option A); the text wins. Shared names: `docs/superpowers/plans/2026-12-14-background-tasks-interfaces.md`.

**Two phases, two pull requests.** Phase A (Tasks A1 to A9) is the Mac and everything shared; Phase B (Tasks B1 to B6) is the iPhone. Phase A merges first.

## Consumes (from the plans written beside this one; never renamed here)

From `2026-12-14-5-background-tasks-coordinator-and-adapters.md`:

- `BackgroundTask` (`Sources/WorkspaceProtocol/BackgroundTask.swift`): fields `id, threadId, turnId, displayItemId, parentTaskId, runtime, kind, nativeId, stopHandle, status, endReason, title, details: JSONValue, stopRequestedAt, startedAt, endedAt, updatedAt`; `enum State { running, stopping, completed, failed, stopped, lost }`; `state`, `isOpen`, `isFailure`, `url: String?`, `command: String?`, `exitCode: Int?`, `isMonitor: Bool`.
- `ThreadActivity.runningTasks: Int`, `ThreadActivity.failedTasks: Int`; `ConversationThread.tasksSeenAt: String?`; `ThreadRead.Result.backgroundTasks: [BackgroundTask]`.
- `Method.backgroundTaskStop = "backgroundTask.stop"`; `BackgroundTaskStop.Params { taskId: String?; threadId: String?; all: Bool? }`, `BackgroundTaskStop.Result { tasks: [BackgroundTask] }`; `ThreadUpdate.Params.tasksSeenAt: String?`.
- `EventKind.backgroundTaskChanged = "background_task.changed"` (payload `backgroundTask`), `EventKind.backgroundTaskRemoved = "background_task.removed"` (payload `id`, `threadId`).
- A launching step's `payload["backgroundTaskId"]`.

From `2026-12-14-4-background-tasks-sync-path.md`: the mirror serves `ThreadRead.Result.backgroundTasks`, the two activity counts and `tasksSeenAt` on the phone, applies `backgroundTasks` rows from `StoredChange`s, and `MirrorTransport` relays `backgroundTask.stop` (`RelayMethod.backgroundTaskStop`, 90 s at the relay). A `task:<id>` notification key.

From `2026-12-14-3-two-line-thread-row.md`: the two-line full-size row with its accessories slot; `struct ThreadAccessory: Identifiable, Equatable { id: String; priority: Int; symbol: String; text: String; tint: Tint; spokenLabel: String }`, `enum Tint { case running, danger, muted }` (`Sources/WorkspaceUI/ThreadAccessory.swift`); `WorkspaceModel.accessories(for:) -> [ThreadAccessory]` (returns `[]` until this plan); `LLA.Color.subtle` / `LLA.Palette.subtle`.

Also from plan 3, beyond the sheet: `ThreadRowSize.of(_ thread: ConversationThread, selection: ListLayout.Selection?) -> ThreadRowSize` (the one rule for which rows are full-size) and `WorkspaceModel.rowSize(for:)`; `LLA.Color.workingGlyph` (the `.running` tint: the darker lime in light mode); `ThreadRow.accessibilityLabel(model:thread:accessories:)`, which already speaks each accessory's `spokenLabel`; and the removal of `ThreadListView.RowPlace`. The sheet gives no `BackgroundTask` initializer, so this plan's tests build rows by decoding JSON.

## Global Constraints

- `Sources/WorkspaceUI` talks only to `WorkspaceClient`; it never imports `WorkspaceMirror`, `WorkspaceSync` or `WorkspaceStorage`. The UI never touches processes, sockets or files.
- No literal colour, radius or font name outside `Sources/WorkspaceUI/Theme`: new values are tokens on `LLA` / `LLAFont`.
- Glass is on bars and their buttons only (D-288's amendment of D-036): tiles are solid cards; this plan calls `.glassEffect` nowhere and lets the system draw toolbar glass.
- A Stop is a request: no view says "stopped" before the row's status says so. A terminal row never reopens in the model.
- The panel never opens by itself. The tabs' swipe and Back rules (D-288, `BackGestureGate`, `ThreadPager`) are not edited.
- `Attention.state(of:)`, the badge, `openWork`, the composer's Stop (D-274) and `ComposerView.controls` do not read tasks; no file of theirs changes.
- Exact copy: "Background", "Background · 2 running", "Stop all", "Stop 2 background tasks?", "Ended", "Nothing is running in the background.", "Completed", "Stopped", "Failed", "Lost", "Monitor", "Copy Command", "Copy URL", "Open URL", "Show in Transcript", "Stop", "Running in the background", "2 background tasks running", "a background task failed".
- Exact values: tile minimum side 128 pt, gap 8 pt, corner radius 20 (continuous), padding 12, one-pixel `rule` outline, fill `bg` on `surface`; Stop 24 pt circle on the Mac, 30 pt in a 44 pt hit area on the iPhone; time JetBrains Mono semibold 24 tabular, `m:ss` under an hour and `h:mm:ss` after; command mono 11 muted, one line, middle-truncated; URL `accent` 11; outcome semibold 17. Panel default width 300 pt, 260 to 420. Window minimum 900 by 600 with the panel closed; 480 pt of detail kept beside an open panel. iPhone page margins 16 pt, two columns.
- Before each commit: `swift build`, the task's `swift test --filter`, and `swift format lint --strict --recursive Sources Tests Apps Package.swift`. Before each pull request also `swift test`, `./Scripts/generate-project.sh`, both `xcodebuild build` schemes from AGENTS.md, and `Scripts/docs-index.sh --check`.
- Decision and verification files are numbered and dated when the pull request opens (`Scripts/docs-index.sh --next`); never edit `docs/decisions.md`, `docs/verification.md` or `docs/roadmaps/*.md`.

## Review Focus

1. **A read older than a Stop's reply** (the phone's mirror lags the relay): the tile must stay "stopping", not fall back to running. Pinned in A2 (`theReplysRowsStayOverAnOlderRead`).
2. **A late event or stale read for an ended row**: it must stay ended. Pinned in A1 (`aTerminalRowNeverReopens`).
3. **What a runtime puts in a row**: an empty title, a 4,000-character command, a `details.v` this build does not know, a `url` that is not http(s), a `startedAt` ahead of this device's clock. The tile draws the title only, never opens a non-web URL, and reads `0:00`. Pinned in A3.
4. **Back from the Background page on a tab that is not the first**, where `BackGestureGate` refuses Back: it must return to the thread. Pinned in B5 (`testBackReturnsToTheThreadFromTheSecondTab`).
5. **A task notification whose rows or thread are gone** (pruned after 24 hours, or deleted): the thread opens with the page's empty state, or the existing bounded "unavailable" failure with no page left pushed. Pinned in B1.

---

# Phase A: the Mac, and what both platforms share

## File structure (Phase A)

| File | Responsibility |
|---|---|
| `Sources/WorkspaceUI/BackgroundTasks/WorkspaceModel+BackgroundTasks.swift` (new) | Merge rule, event handling, stop, stop all, seen, the disabled flag, the "show Background" request |
| `Sources/WorkspaceUI/BackgroundTasks/BackgroundTaskTileModel.swift` (new) | Everything a tile says, pure |
| `Sources/WorkspaceUI/BackgroundTasks/BackgroundTaskTile.swift` (new) | The tile |
| `Sources/WorkspaceUI/BackgroundTasks/BackgroundTasksView.swift` (new) | Sections, grid, empty state, `StopAllButton`, the seen call |
| `Sources/WorkspaceUI/BackgroundTasks/TaskBadge.swift` (new) | Arc and count, red dot, or plain glyph: the rule and its label view |
| `Sources/WorkspaceUI/Inspector/InspectorPane.swift`, `InspectorPanel.swift`, `InspectorState.swift` (new) | The pane protocol and registry, the column, its stored state and width rules |
| `Sources/WorkspaceUI/Theme/BackgroundTaskMark.swift` (new), `Theme/LLATheme.swift`, `Theme/LLAFonts.swift` | The tile's state mark; tile and panel tokens |
| `Sources/WorkspaceUI/WorkspaceModel.swift`, `SendState.swift`, `WorkspaceRootView.swift`, `ListLayout.swift`, `ThreadListView.swift`, `DenseTranscript.swift`, `StepRowView.swift`, `TranscriptView.swift`, `Palette/CommandCatalog.swift`, `Apps/macOS/B4App/B4AppMac.swift` | Modified as each task says |

### Task A1: The open thread's task rows

**Files:**
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift` (`ThreadDetail` at 69-99, `loadDetail` at 1200, `refetch` at 1677, `apply(_:)` at 2006)
- Create: `Sources/WorkspaceUI/BackgroundTasks/WorkspaceModel+BackgroundTasks.swift`
- Test: `Tests/WorkspaceUITests/BackgroundTasksModelTests.swift` (new)

**Interfaces:**
- Consumes: `ThreadRead.Result.backgroundTasks`, `EventKind.backgroundTaskChanged`, `.backgroundTaskRemoved`, `BackgroundTask`.
- Produces:
  - `ThreadDetail.backgroundTasks: [BackgroundTask]` (`public var`, default `[]`, so every existing `ThreadDetail(thread:turns:items:requests:)` call still compiles), kept sorted by `(startedAt, id)`.
  - `enum BackgroundTaskMerge { static func merged(_ current: [BackgroundTask], with incoming: BackgroundTask) -> [BackgroundTask]; static func merged(read: [BackgroundTask], over overlay: [String: BackgroundTask]) -> [BackgroundTask] }`.
  - Test helper `BackgroundTaskFixture.task(_ id: String, thread: String = "t1", status: String = "running", endReason: String? = nil, title: String = "npm run dev", details: JSONValue = ["v": 1, "command": "npm run dev"], startedAt: String = PhoneFixture.at(0), endedAt: String? = nil, updatedAt: String = PhoneFixture.at(0)) -> BackgroundTask`, built by decoding a JSON object, and `BackgroundTaskFixture.event(_ kind: EventKind, _ task: BackgroundTask) -> AdapterEvent`.

Merge rule (the algorithm the signatures do not determine):

```
merged(current, with: incoming):
  existing = current row with incoming.id
  if existing is nil                      -> insert incoming
  else if !existing.isOpen && incoming.isOpen -> keep existing   (a terminal row never reopens)
  else if incoming.updatedAt < existing.updatedAt -> keep existing
  else                                    -> replace with incoming
  sort by (startedAt, id)

merged(read:, over: overlay):
  each read row r: overlay[r.id] wins while overlay[r.id].updatedAt > r.updatedAt, else r
  overlay rows absent from read are dropped (the row was pruned or its thread re-read without it)
```

- [ ] **Step 1: Write the failing tests** in `BackgroundTasksModelTests` (`@Suite(.serialized) @MainActor`), on `PhoneFixture.transport` / `PhoneFixture.model` with `transport.setRead(ThreadRead.Result(thread:turns:items:requests:backgroundTasks:))` and `model.refetchDelay = .zero`:

```swift
@Test func threadReadFillsTheDetailsTasks()          // read with [b (startedAt 10), a (startedAt 5)] -> detail.backgroundTasks.map(\.id) == ["a", "b"]
@Test func aChangedEventUpsertsTheRow()              // emit changed(running "a"), then changed("a" status stopping, updatedAt later) -> one row, state == .stopping
@Test func aRemovedEventDropsTheRow()                // emit removed {id: "a", threadId: "t1"} -> backgroundTasks.isEmpty
@Test func aTerminalRowNeverReopens()                // row "a" failed (endedAt set); emit changed("a" running, updatedAt later) -> state == .failed
@Test func anOlderRowDoesNotReplaceANewerOne()       // row updatedAt at(20); emit changed updatedAt at(10), title "old" -> title unchanged
@Test func aRefetchReplacesTheTasksFromTheRead()     // setRead with a new row, emit .threadUpdated -> detail.backgroundTasks holds it
@Test func anEventForAnotherThreadLeavesTheDetailAndRereadsItsRow()
  // emit changed for thread "t2" -> detail.backgroundTasks unchanged; transport.recorded(.threadRead) gains a read of "t2" with peek == true
```

Pure cases of the same rule go in `@Suite struct BackgroundTaskMergeTests` in the same file: `insertsSortedByStart`, `keepsATerminalRowAgainstAnOpenOne`, `anOverlayRowWinsUntilTheReadCatchesUp` (overlay `updatedAt` at(20) over read at(10) wins; over read at(20) or later the read wins), `anOverlayRowNotInTheReadIsDropped`.

- [ ] **Step 2: Run** `swift test --filter BackgroundTask` — expected: does not compile (`backgroundTasks` is not a member of `ThreadDetail`).

- [ ] **Step 3: Implement.**
  - `ThreadDetail.backgroundTasks`, and `BackgroundTaskMerge` in the new file.
  - `loadDetail` and `refetch` set the open detail's `backgroundTasks` to `BackgroundTaskMerge.merged(read: read.backgroundTasks, over: taskOverlay)` (`taskOverlay` is Task A2's; an empty dictionary here). `refetch` today copies only `turns`, `items` and `requests` into the open detail; the phone receives task rows by sync, never as events, so without this line its page never changes.
  - `apply(_:)` gains `case .backgroundTaskChanged, .backgroundTaskRemoved:` calling `applyBackgroundTask(_ event: AdapterEvent)` in the new file: the thread id is `event.threadId`, else the decoded row's `threadId`, else `payload["threadId"]`; when it is the open detail's, merge or remove the row; in every case `scheduleRefetch(threadId:)`, because `runningTasks` and `failedTasks` are computed on read.

- [ ] **Step 4: Run** `swift test --filter BackgroundTask` — expected: PASS. Then `swift test --filter WorkspaceModelTests` — expected: PASS (no existing call site broke).

- [ ] **Step 5: Commit** — `git commit -m "feat(ui): the open thread keeps its background task rows"`

### Task A2: Stop, Stop all, seen, and the offline flag

**Files:**
- Modify: `Sources/WorkspaceUI/BackgroundTasks/WorkspaceModel+BackgroundTasks.swift`, `Sources/WorkspaceUI/WorkspaceModel.swift` (stored properties; `forget(threadId:)` at 1618 and `forgetWorkspace()` at 2231 clear them), `Sources/WorkspaceUI/SendState.swift:211-216` (`relayTimeout`)
- Test: `Tests/WorkspaceUITests/BackgroundTasksModelTests.swift`

**Interfaces:**
- Consumes: Task A1; `BackgroundTaskStop`, `ThreadUpdate.Params.tasksSeenAt`, `controlsDisabledReason(for:)` (`HostNotice.swift:114`), `SendRules.reason(_:now:)`, `Self.mutation()`.
- Produces (all on `WorkspaceModel`):

```swift
public func stopBackgroundTask(id: String) async
public func stopAllBackgroundTasks(threadId: String) async
public func markTasksSeen(threadId: String) async
/// False while the thread's Mac is offline or has left the hub (the phone); always true on the Mac.
public func canStopBackgroundTasks(in thread: ConversationThread) -> Bool   // controlsDisabledReason(for:) == nil
/// One line under the view's header after a refused Stop, by thread; cleared by the next Stop there.
public internal(set) var backgroundTaskNotes: [String: String]
var taskOverlay: [String: BackgroundTask]            // by task id; rows a Stop's reply returned
@ObservationIgnored var tasksSeenSent: [String: String]   // threadId -> the tasksSeenAt last sent
```

Behaviour the signatures leave open:
- `stopBackgroundTask(id:)` does nothing unless the open detail holds the row, the row `isOpen`, its `state != .stopping`, and `canStopBackgroundTasks`. It sets the row's `status` to `"stopping"` in the detail before the request (the spec's "shows stopping at once"), sends `BackgroundTaskStop.Params(taskId: id)` with `RequestOptions(operationId:timeout:)`, timeout `relayTimeout(for: .backgroundTaskStop)` when `relaysThroughHub`, else 30 s. On a reply every returned row goes into `taskOverlay` and through `BackgroundTaskMerge.merged(_:with:)`. On an error the row gets its previous status back and `backgroundTaskNotes[threadId] = SendRules.reason(WorkspaceError.from(error), now: now())`. It does not use `perform`, so `busy` and `lastError` are untouched.
- `stopAllBackgroundTasks(threadId:)` is the same with `Params(threadId: threadId, all: true)`, marking every open row stopping; it does nothing when no row is open.
- `relayTimeout(for:)` returns 100 s for `.backgroundTaskStop`, beside `.turnInterrupt` and `.requestRespond`.
- `markTasksSeen(threadId:)` does nothing unless the listed thread's `activity?.failedTasks ?? 0 > 0`. It sends `ThreadUpdate.Params(threadId:, tasksSeenAt: Timestamp.string(from: now()))` once per failure set: it records the stamp in `tasksSeenSent` and does not send again until `failedTasks` has been 0 and risen again, or the send failed (then the entry is removed). On the reply it `store`s the returned thread.
- **When it is called:** only by `BackgroundTasksView` (Task A5) while its `isOnScreen` is true: at appearance and whenever the thread's `failedTasks` rises while it stays on screen. Opening the thread, the toolbar button's dot and the row's marker never call it.

- [ ] **Step 1: Write the failing tests** (same suite; `transport.script(.backgroundTaskStop, [...])`):

```swift
@Test func stopSendsTheTaskIdAndShowsStoppingAtOnce()
  // script [.hold]; Task { await model.stopBackgroundTask(id: "a") }; waitUntil state == .stopping
  // recorded(.backgroundTaskStop).first?.params["taskId"] == "a", operationId != nil; then release with {tasks: [a stopping]}
@Test func aRefusedStopPutsTheRowBackAndSaysWhy()
  // script [.failure(WorkspaceError(.deviceOffline, "offline"))] -> state == .running, backgroundTaskNotes["t1"] != nil
@Test func stopAllSendsTheThreadAndAll()
  // two running rows -> params["threadId"] == "t1", params["all"] == true, both rows .stopping while held
@Test func stopOfAnEndedOrStoppingRowSendsNothing()   // recorded(.backgroundTaskStop).isEmpty
@Test func stopDoesNothingWhileTheMacIsOffline()
  // phone model, PhoneFixture.presence offline past the 60 s grace -> canStopBackgroundTasks == false, nothing recorded
@Test func theMacCanAlwaysStop()                      // accountSource .coordinator -> canStopBackgroundTasks == true
@Test func theReplysRowsStayOverAnOlderRead()
  // reply returns a stopping (updatedAt at(20)); setRead with a running (updatedAt at(10)); emit .threadUpdated
  // -> state stays .stopping; setRead with a stopped (updatedAt at(30)), emit -> state == .stopped
@Test func aStopUsesTheRelaysLongTimeout()            // WorkspaceModel.relayTimeout(for: .backgroundTaskStop) == .seconds(100)
@Test func markTasksSeenSendsNowOnceWhileAFailureIsUnseen()
  // thread activity failedTasks 1; call twice -> one .threadUpdate recorded, params["tasksSeenAt"] == Timestamp.string(from: model.now())
@Test func markTasksSeenDoesNothingWithoutAFailure()  // failedTasks 0 -> recorded(.threadUpdate).isEmpty
@Test func aNewFailureAfterASeenOneIsSentAgain()      // failedTasks 1 -> seen -> 0 -> 1 -> two sends
```

- [ ] **Step 2: Run** `swift test --filter BackgroundTasksModelTests` — expected: FAIL to compile (`stopBackgroundTask` undefined).
- [ ] **Step 3: Implement** the members above.
- [ ] **Step 4: Run** `swift test --filter BackgroundTasksModelTests` and `swift test --filter SendStateTests` — expected: PASS.
- [ ] **Step 5: Commit** — `git commit -m "feat(ui): stop one or all of a thread's background tasks, and mark its failures seen"`

### Task A3: What a tile says (`BackgroundTaskTileModel`)

**Files:**
- Create: `Sources/WorkspaceUI/BackgroundTasks/BackgroundTaskTileModel.swift`
- Test: `Tests/WorkspaceUITests/BackgroundTaskTileModelTests.swift` (new)

**Interfaces:**
- Consumes: `BackgroundTask`; `ActivityTime.clock(_:)` (already `m:ss` / `h:mm:ss`), `ActivityTime.words(_:)`, `ActivityTime.seconds(since:now:)`; `LinkPolicy`.
- Produces:

```swift
struct BackgroundTaskTileModel: Equatable {
  enum Mark: Equatable { case running, stopping, danger, finished }
  enum StopControl: Equatable { case button, spinner, hidden }
  init(task: BackgroundTask)
  let mark: Mark                 // running; stopping; failed and lost -> danger; completed and stopped -> finished
  let stop: StopControl          // running -> button; stopping -> spinner; ended -> hidden
  let command: String            // details.command, else title, else "Background task"
  let caption: String?           // "Monitor" for a monitor, else nil
  let url: URL?                  // only http or https, only when details.v == 1
  let urlText: String?           // "localhost:5173", with the path when it is not "/"
  let outcome: String?           // nil while open; "Completed", "Stopped", "Failed", "Lost"
  let outcomeIsDanger: Bool      // Failed and Lost
  func time(now: Date) -> String?        // open rows: ActivityTime.clock(seconds since startedAt); nil once ended
  func endedLine(now: Date) -> String?   // "exit 1 · 3 min. ago", or "3 min. ago" without an exit code; nil while open
  func spokenLabel(now: Date) -> String
  static func relative(_ timestamp: String?, now: Date) -> String   // "just now" under 60 s, else RelativeDateTimeFormatter .short
}
```

Rules: a `details` whose `v` is not 1 gives the title as `command` and no `caption`, `url` or exit code (the spec's "draw the title only"). A `kind` other than `terminal` is drawn by the same rules. Spoken label, parts joined by ", ": the command; then "running for 12 minutes" (whole minutes through `ActivityTime.words` at a minute or more, seconds under it), "stopping", or the outcome lowercased with "exit code 1" and "ended 3 min. ago" when known; then the URL as host and port with a space ("localhost 5173") while the row is open. `relative` is the wording of `WorkspaceModel.reasonLine`'s private helper; move that helper's body here and have the model call this one, so there is one copy.

- [ ] **Step 1: Write the failing tests** (`@Suite struct BackgroundTaskTileModelTests`, `now` fixed, rows from `BackgroundTaskFixture`):

```swift
@Test(arguments: [(0, "0:00"), (59, "0:59"), (724, "12:04"), (3_599, "59:59"), (3_600, "1:00:00"), (90_061, "25:01:01")])
func theTimeIsMinutesThenHours(_ seconds: Int, _ text: String)   // startedAt = now - seconds -> time(now:) == text
@Test func aStartAheadOfThisClockReadsZero()            // startedAt = now + 30 s -> "0:00"
@Test func anEndedRowHasNoTime()                         // time(now:) == nil
@Test func marksAndStopFollowTheState()
  // running -> (.running, .button); stopping -> (.stopping, .spinner); failed, lost -> (.danger, .hidden); completed, stopped -> (.finished, .hidden)
@Test func anUnknownStatusIsRunningUntilItEnds()         // status "paused", endedAt nil -> .running/.button; with endedAt -> outcome "Stopped"
@Test func outcomesAndTheirColour()
  // completed "Completed" false; stopped "Stopped" false; failed "Failed" true; lost "Lost" true
@Test func theEndedLineCarriesTheExitCodeWhenKnown()
  // failed, exitCode 1, endedAt now - 180 s -> "exit 1 · 3 min. ago"; no exit code -> "3 min. ago"; ended 10 s ago -> "just now"
@Test func theCommandFallsBackToTheTitleThenAName()      // no details.command -> title; title "" -> "Background task"
@Test func aLongCommandIsKeptWhole()                     // 4,000 characters -> command.count == 4_000 (the view truncates)
@Test func anUnknownDetailsVersionDrawsTheTitleOnly()    // details {"v": 2, "command": "x", "url": "http://localhost:1", "monitor": true} -> command == title, url == nil, caption == nil
@Test func onlyAWebURLOpens()
  // "http://localhost:5173" -> url != nil, urlText "localhost:5173"; "http://localhost:5173/admin" -> "localhost:5173/admin"
  // "file:///etc/passwd", "javascript:alert(1)", "" , "not a url" -> url == nil, urlText == nil
@Test func aMonitorHasItsCaption()                       // details.monitor true -> caption == "Monitor"
@Test func theSpokenLabel()
  // running 12 min 4 s, url localhost:5173 -> "npm run dev, running for 12 minutes, localhost 5173"
  // running 40 s, no url -> "npm run dev, running for 40 seconds"
  // stopping -> "npm run dev, stopping"
  // failed exit 1 ended 3 min ago -> "npm run dev, failed, exit code 1, ended 3 min. ago"
```

- [ ] **Step 2: Run** `swift test --filter BackgroundTaskTileModelTests` — expected: FAIL to compile.
- [ ] **Step 3: Implement** `BackgroundTaskTileModel`; switch `WorkspaceModel.relative(_:)` to call `BackgroundTaskTileModel.relative`.
- [ ] **Step 4: Run** `swift test --filter BackgroundTaskTileModelTests` and `swift test --filter ReasonLineTimeTests` — expected: PASS.
- [ ] **Step 5: Commit** — `git commit -m "feat(ui): a background task tile's words, time and state as a pure model"`

### Task A4: `BackgroundTaskTile`

**Files:**
- Create: `Sources/WorkspaceUI/BackgroundTasks/BackgroundTaskTile.swift`, `Sources/WorkspaceUI/Theme/BackgroundTaskMark.swift`
- Modify: `Sources/WorkspaceUI/Theme/LLATheme.swift` (tokens), `Sources/WorkspaceUI/Theme/LLAFonts.swift` (fonts), `Sources/WorkspaceUI/TranscriptView.swift:724` (`Clipboard` loses nothing; it is reused as is)
- Test: `Tests/WorkspaceUITests/BackgroundTaskTileTests.swift` (new)

**Interfaces:**
- Consumes: `BackgroundTaskTileModel` (A3), `ThreadMark`, `Clipboard.copy(_:)`, `LinkPolicy.opens(_:)`.
- Produces:

```swift
struct BackgroundTaskTile: View {
  let task: BackgroundTask
  var canStop = true                        // false: the Stop control is drawn disabled (the phone, Mac offline)
  var now: @Sendable () -> Date = { Date() }
  var stop: () -> Void
  var showInTranscript: (() -> Void)? = nil // nil hides the menu item (no displayItemId)
}
struct BackgroundTaskMark: View { init(_ mark: BackgroundTaskTileModel.Mark, animated: Bool = true) }
```

- Tokens: `LLA.Radius.tile = 20`; `LLA.Metrics.tileMin = 128`, `.tileGap = 8`, `.tilePadding = 12`, `.tileStop` = 24 on macOS and 30 on iOS; `LLAFont.tileTime` = `mono(24, weight: .semibold, relativeTo: .title2)`, `.tileOutcome` = `sans(17, weight: .semibold, relativeTo: .headline)`, `.tileCommand` = `mono(11, relativeTo: .caption2)`, `.tileURL` = `mono(11, relativeTo: .caption2)`.
- SF Symbols: Stop `stop.fill`, copy `doc.on.doc`.

Decisions the signature leaves open:
- Layout: a square (`.aspectRatio(1, contentMode: .fit)`), `LLA.Color.bg` fill, 1-pixel `LLA.Color.rule` stroke, continuous radius `LLA.Radius.tile`, padding `LLA.Metrics.tilePadding`. Top row: `BackgroundTaskMark` leading, Stop trailing. Bottom, leading-aligned: time (or outcome, `danger` when `outcomeIsDanger`), optional "Monitor" caption in `LLAFont.caption` muted, the command (`lineLimit(1)`, `.truncationMode(.middle)`), then the URL row or `endedLine` in muted `tileCommand`.
- `BackgroundTaskMark`: `.running` is `ThreadMark(state: .working, animated:)`; `.stopping` the same ring without the arc; `.danger` an 8 pt `LLA.Color.danger` dot; `.finished` is `ThreadMark(state: .finished)`. `ThreadMark` already holds the arc still under Reduce Motion.
- The time is drawn by `TimelineView(.periodic(from: .now, by: 1))` only for an open row and only while the tile is visible: the tile tracks `onScrollVisibilityChange(threshold: 0.01)` and draws a plain `Text` of the time when not visible. Tiles live in a `LazyVGrid`, so an unbuilt tile runs no timeline. `.monospacedDigit()` on the time.
- Stop: a `LLA.Color.surfaceRaised` circle of `tileStop` with the rounded square; on iOS inside a 44 pt `contentShape`. `.spinner` draws `ProgressView().controlSize(.small)` in its place; `.hidden` draws nothing. `.disabled(!canStop)`.
- URL: on macOS the text is a `Button` that calls `openURL` (only when `LinkPolicy.opens`), on iOS plain `Text`; on both a copy control beside it calls `Clipboard.copy(url.absoluteString)`.
- Context menu, in order: Copy Command, Copy URL (with a URL), Open URL (macOS, with a URL), Show in Transcript (with `showInTranscript`), Stop (open rows, disabled when `!canStop`).
- Accessibility: `.accessibilityElement(children: .ignore)`, label `model.spokenLabel(now:)`, identifier `"background-task-tile"`, value the row's `state.rawValue`; named actions "Stop" (when the control is `.button` and `canStop`) and "Copy URL" (with a URL).
- At accessibility text sizes (`dynamicTypeSize.isAccessibilitySize`) the tile drops the square: `minHeight: LLA.Metrics.tileMin`, the command on up to 3 lines.

- [ ] **Step 1: Write the failing tests** (`@Suite(.serialized) @MainActor struct BackgroundTaskTileTests`, measured with `NSHostingController.sizeThatFits(in:)` as `DetailMinimumSizeTests` does):

```swift
@Test func aTileIsSquareAtItsWidth()            // proposed 146 x 0 -> size == 146 x 146 (within 0.5); proposed 128 -> 128 x 128
@Test func aLongCommandDoesNotWidenTheTile()    // 4,000-character command at 128 wide -> width <= 128.5
@Test func anEndedTileIsTheSameSize()           // failed row at 146 -> 146 x 146
@Test func theTokensAreTheSpecs()               // LLA.Radius.tile == 20, tileMin == 128, tileGap == 8, tilePadding == 12; tileStop == 24 (macOS)
@Test func theMarkOrbitsOnlyWhileRunning()      // ThreadMark.Motion.orbits(state: .working, reduceMotion: true) == false (the mark reuses it)
```

- [ ] **Step 2: Run** `swift test --filter BackgroundTaskTileTests` — expected: FAIL to compile.
- [ ] **Step 3: Implement** the tokens, `BackgroundTaskMark`, and `BackgroundTaskTile`.
- [ ] **Step 4: Run** `swift test --filter BackgroundTaskTileTests` and `swift test --filter ThemeTests` — expected: PASS.
- [ ] **Step 5: Commit** — `git commit -m "feat(ui): the background task tile"`

### Task A5: `BackgroundTasksView`

**Files:**
- Create: `Sources/WorkspaceUI/BackgroundTasks/BackgroundTasksView.swift`, `Sources/WorkspaceUI/BackgroundTasks/TaskBadge.swift`
- Test: `Tests/WorkspaceUITests/BackgroundTasksViewTests.swift` (new)

**Interfaces:**
- Consumes: A1, A2, A4.
- Produces:

```swift
enum BackgroundTasksContent {
  struct Sections: Equatable { var running: [BackgroundTask]; var ended: [BackgroundTask] }
  static func sections(_ tasks: [BackgroundTask]) -> Sections   // running: isOpen, by (startedAt, id); ended: the rest, newest endedAt first, ties by id
  static func detail(running: Int) -> String?                   // "2 running"; nil at 0
  static func header(running: Int) -> String                    // "Background · 2 running"; "Background" at 0
  static func subtitle(threadTitle: String, running: Int) -> String  // "Fix the login redirect · 2 running"; the title alone at 0; "Untitled" for ""
  static func stopAllTitle(count: Int) -> String                // "Stop 2 background tasks?"; "Stop 1 background task?"
  static let empty = "Nothing is running in the background."
}
enum TaskBadge: Equatable {
  case running(Int), failed, plain
  static func of(runningTasks: Int, failedTasks: Int) -> TaskBadge   // failed while failedTasks > 0, else running(n) while n > 0, else plain
}
struct TaskBadgeLabel: View { let badge: TaskBadge; let glyph: String }   // arc + mono count; glyph with a danger dot; glyph alone
struct StopAllButton: View { @Bindable var model: WorkspaceModel; let thread: ConversationThread }
struct BackgroundTasksView: View {
  @Bindable var model: WorkspaceModel
  let thread: ConversationThread?
  /// Whether the view is in front of the owner; the host decides (panel open and window active; page on screen and scene active).
  var isOnScreen: Bool
  var columns: Int? = nil          // nil: adaptive, minimum LLA.Metrics.tileMin; the iPhone passes 2
  var margin: CGFloat = LLA.Space.m
}
```

Decisions:
- `TaskBadge.of` puts a failure first on every surface (the row's spec says "instead of the count"; the toolbar button and the capsule follow the same rule). It is the single rule the Mac's button (A6), the row (A7) and the iPhone's capsule (B2) share.
- The view reads `model.detail?.backgroundTasks` only when `model.detail?.thread.id == thread?.id`, else an empty list. With `thread == nil` or no rows it draws `BackgroundTasksContent.empty` in `llaSmallMuted`, centred, identifier `"background-empty"`.
- Body: a `ScrollView` of a `LazyVGrid` (`GridItem(.adaptive(minimum: LLA.Metrics.tileMin), spacing: LLA.Metrics.tileGap)`, or `columns` flexible items), the running tiles, then a section head "Ended" (`LLAFont.smallStrong`, muted, identifier `"background-ended"`) and the ended tiles. `model.backgroundTaskNotes[thread.id]` is one `llaSmallMuted` line above the grid.
- A tile's `stop` calls `model.stopBackgroundTask(id:)`; `canStop` is `model.canStopBackgroundTasks(in: thread)`; `showInTranscript` is `model.revealInTranscript(task)` when the row has a `displayItemId` (Task A8; pass `nil` until then).
- `StopAllButton`: title "Stop all", shown only while a row is open, disabled while `!canStopBackgroundTasks`, identifier `"background-stop-all"`. It presents `.alert(BackgroundTasksContent.stopAllTitle(count:), ...)` with "Stop all" (`role: .destructive`, calls `stopAllBackgroundTasks(threadId:)`) and "Cancel". The count is the open rows at the moment the alert opens.
- Seen: `.task(id: SeenKey(threadId:, failed: thread.activity?.failedTasks ?? 0, onScreen: isOnScreen))` calls `model.markTasksSeen(threadId:)` when `isOnScreen` and `failed > 0`.

- [ ] **Step 1: Write the failing tests:**

```swift
@Test func runningComesFirstThenEndedNewestFirst()
  // [failed (ended at 30), running (start 10), stopping (start 5), completed (ended at 60)]
  // -> running ids == [stopping, running]; ended ids == [completed, failed]
@Test func theHeaderCountsOpenRows()      // header(running: 2) == "Background · 2 running"; header(running: 0) == "Background"; detail(running: 0) == nil
@Test func theStopAllQuestionAgrees()     // stopAllTitle(count: 2) == "Stop 2 background tasks?"; (count: 1) == "Stop 1 background task?"
@Test func theSubtitleNamesTheThread()    // ("Fix the login redirect", 2) -> "Fix the login redirect · 2 running"; ("", 0) -> "Untitled"
@Test func aFailureWinsTheBadge()         // of(2, 1) == .failed; of(2, 0) == .running(2); of(0, 0) == .plain
@Test @MainActor func theGridIsTwoColumnsAtTheDefaultPanelWidth()
  // NSHostingController(BackgroundTasksView with 3 running rows), width 300: content width 300 - 2*12 = 276 -> two 134 pt tiles;
  // sizeThatFits(in: 300 x 0).height >= 2 * 134 + 8 (two rows of tiles)
@Test @MainActor func theEmptyStateFitsTheNarrowestPanel()   // thread nil, width 260 -> height <= 600 - 52
@Test @MainActor func appearingOnScreenWithAFailureMarksItSeen()
  // hosted in an NSWindow as DenseTranscriptViewTests hosts views; failedTasks 1, isOnScreen true -> one .threadUpdate with tasksSeenAt
@Test @MainActor func offScreenMarksNothing()                 // isOnScreen false -> recorded(.threadUpdate).isEmpty
```

- [ ] **Step 2: Run** `swift test --filter BackgroundTasksViewTests` — expected: FAIL to compile.
- [ ] **Step 3: Implement** the types above.
- [ ] **Step 4: Run** `swift test --filter BackgroundTasksViewTests` — expected: PASS.
- [ ] **Step 5: Commit** — `git commit -m "feat(ui): the Background view: running tiles, Ended, Stop all"`

### Task A6: The Mac's right panel and its top-bar button

**Files:**
- Create: `Sources/WorkspaceUI/Inspector/InspectorPane.swift`, `InspectorPanel.swift`, `InspectorState.swift`
- Modify: `Sources/WorkspaceUI/WorkspaceRootView.swift` (`WorkspaceShell` detail closure at 105-123; `WorkspaceRootView.body`), `Sources/WorkspaceUI/Theme/LLATheme.swift` (panel tokens), `Sources/WorkspaceUI/Palette/CommandCatalog.swift`, `Sources/WorkspaceUI/BackgroundTasks/WorkspaceModel+BackgroundTasks.swift`, `Apps/macOS/B4App/B4AppMac.swift:34` (drop the fixed `.frame(minWidth:minHeight:)`)
- Test: `Tests/WorkspaceUITests/InspectorTests.swift` (new), `Tests/WorkspaceUITests/DetailMinimumSizeTests.swift`, `Tests/WorkspaceUITests/LocalPreferencesTests.swift` (unchanged, reference for the store)

**Interfaces:**
- Consumes: A5 (`BackgroundTasksView`, `StopAllButton`, `TaskBadge`, `TaskBadgeLabel`), `LocalPreferences`, `PalettePlace` (the pattern for a stored value).
- Produces:

```swift
@MainActor protocol InspectorPane {
  var id: String { get }
  var title: String { get }
  var systemImage: String { get }
  func isAvailable(model: WorkspaceModel, thread: ConversationThread?) -> Bool
  func detail(model: WorkspaceModel, thread: ConversationThread?) -> String?        // "2 running" beside the title
  func actions(model: WorkspaceModel, thread: ConversationThread?) -> AnyView       // trailing in the header
  func body(model: WorkspaceModel, thread: ConversationThread?, isOnScreen: Bool) -> AnyView
}
struct TasksPane: InspectorPane   // id "tasks", title "Background", systemImage "play.circle", always available
enum InspectorPanes { @MainActor static let all: [any InspectorPane] = [TasksPane()] }

struct InspectorState: Codable, Equatable {
  var isOpen = false
  var paneId = "tasks"
  var width: Double = 300
  static let key = "inspector"
  static let widthRange: ClosedRange<CGFloat> = 260...420
  static let detailFloor: CGFloat = 480
  static func load(from preferences: any LocalPreferences) -> InspectorState   // defaults when missing or unreadable; width clamped; unknown paneId -> "tasks"
  func save(to preferences: any LocalPreferences)
  static func clamp(_ width: CGFloat) -> CGFloat
  /// 900 closed; open, the sidebar (240) + detailFloor (480) + the panel's width + its 1 pt rule, never under 900.
  static func minimumWindowWidth(isOpen: Bool, width: CGFloat) -> CGFloat
}
struct InspectorPanel: View { @Bindable var model: WorkspaceModel; @Binding var state: InspectorState; var isOnScreen: Bool }
struct InspectorButton: View { @Bindable var model: WorkspaceModel; @Binding var state: InspectorState }
// WorkspaceModel
public struct BackgroundRequest: Equatable, Sendable { public var threadId: String; public var serial: Int }
public private(set) var backgroundRequest: BackgroundRequest?
public func showBackground(threadId: String)       // bumps the serial; the Mac's shell opens the panel on "tasks"
// CommandCatalog
public static let threadBackground = CommandID("thread.background")
```

Decisions:
- **Per window.** The Mac's `WindowGroup` shares one `sharedModel`, and `LocalPreferences` is one key-value store per device with no window identity. So the panel's state is `@State private var inspector: InspectorState` in `WorkspaceShell` (one per window), read from `model.preferences` when the shell appears and saved on every change; a new window opens as the last-changed window left it. Nothing is synced.
- **Layout.** In `WorkspaceShell`'s `detail:` on macOS, `ThreadsView` is wrapped: `HStack(spacing: 0) { ThreadsView.frame(minWidth: InspectorState.detailFloor); if inspector.isOpen { resize handle; InspectorPanel.frame(width: inspector.width) } }`, inside the existing `.modifier(WorkspaceWindowBackground())`. The handle is a 1 pt `LLA.Color.rule` line with an 8 pt-wide drag area (`DragGesture`, `width = clamp(width at drag start - translation.width)`, `.onHover` sets `NSCursor.resizeLeftRight`), identifier `"inspector-resize"`. The panel's ground is `LLA.Color.surface`.
- **Header.** With one registered pane no strip of icons is drawn; the header is one row: the pane's `title` in `LLAFont.smallStrong`, its `detail` after " · " (so the Tasks pane reads "Background · 2 running", the spec's header line; the view below draws no second header), and its `actions` trailing (`StopAllButton`). With more than one pane the strip of `systemImage` buttons sits above that row. Height `LLA.Metrics.control + LLA.Space.s`, a `Hairline` under it.
- **Follows the selected thread.** The panel passes `model.threads.first { $0.id == model.selectedThreadId }` to the pane; with none, the Tasks pane's body is the empty state. The pane's `isOnScreen` is `inspector.isOpen && appearsActive && inspector.paneId == pane.id`.
- **Button.** `ToolbarItem(placement: .primaryAction)` in the shell's detail toolbar, so it is present with no thread selected, with the sidebar hidden, and on the new-thread screen; glyph `sidebar.trailing`; label `TaskBadgeLabel(badge: TaskBadge.of(...selected thread's activity counts...), glyph: "sidebar.trailing")` on a `TopBarButton.side` (28 pt) square (the count widens it), `.buttonStyle(.borderless)`, muted tint, ink while open. It toggles `inspector.isOpen` and does nothing else. Identifier `"inspector-toggle"`; accessibility label "Background tasks", value "2 running" / "A task failed" / none; help "Show Background" / "Hide Background". No path sets `isOpen` except this button, the command below and the stored state at launch.
- **Window minimum.** `WorkspaceShell` publishes `InspectorState.minimumWindowWidth(...)` through a new `MinimumWindowWidthKey` preference (default 900); `WorkspaceRootView.body` applies `.frame(minWidth: thatWidth, minHeight: LLA.Metrics.minimumWindow.height)` on macOS, and `B4AppMac` drops its own frame. The `WindowGroup`'s content-minimum sizing then widens a window that is too narrow when the panel opens and leaves it alone when it closes.
- **Palette.** One command: `threadBackground`, title "Show Background Tasks", symbol `sidebar.trailing`, aliases `["background", "tasks", "dev server", "terminals", "inspector"]`, target `.thread`, available when the thread exists; it runs `showBackground(threadId:)` and returns `.completed("Background shown")`. The shell opens the panel on `tasks` on a change of `model.backgroundRequest`. No "Stop all" command: the palette would run it without the confirmation the spec requires.

- [ ] **Step 1: Write the failing tests** (`InspectorTests`):

```swift
@Test func theStateDefaultsClosedOnTasksAt300()   // load(from: InMemoryPreferences()) == InspectorState(isOpen: false, paneId: "tasks", width: 300)
@Test func theStateRoundTrips()                   // save {open, "tasks", 380} then load == the same
@Test func aStoredWidthOutsideTheRangeIsClamped() // stored 9_000 -> 420; stored 10 -> 260; clamp(.nan) == 300
@Test func anUnknownStoredPaneFallsBackToTasks()  // stored paneId "browser" -> "tasks"
@Test func unreadableStoredDataIsTheDefault()     // Data("x".utf8) under the key -> defaults
@Test func theWindowMinimumGrowsOnlyWhileOpen()
  // minimumWindowWidth(isOpen: false, width: 420) == 900; (true, 300) == 1_021; (true, 260) == 981; (true, 420) == 1_141
@Test @MainActor func oneRegisteredPaneNamedTasks() // InspectorPanes.all.map(\.id) == ["tasks"]; title "Background"
@Test @MainActor func theTasksPanesDetailIsTheRunningCount()  // activity runningTasks 2 -> "2 running"; 0 -> nil
@Test @MainActor func showBackgroundCountsEachRequest()       // two calls -> serial 1 then 2, same threadId
@Test @MainActor func thePaletteCommandAsksForThePanel()
  // await model.run(.threadBackground, target: .thread("t1")) -> backgroundRequest?.threadId == "t1"
  // availability(of: .threadBackground, target: .thread("gone")) is .unavailable
```

and in `DetailMinimumSizeTests`:

```swift
@Test(arguments: try variants())
func threadDetailFitsBesideTheOpenPanel(_ variant: Variant)
  // as threadDetailFitsTheMinimumWindow, measured at width InspectorState.detailFloor (480): height <= availableHeight
@Test func thePanelFitsTheMinimumWindowAtEveryWidth()
  // InspectorPanel with 8 running rows at 260, 300 and 420 wide: sizeThatFits(in: width x 0).height <= availableHeight (it scrolls)
```

- [ ] **Step 2: Run** `swift test --filter InspectorTests` — expected: FAIL to compile.
- [ ] **Step 3: Implement** the types, the shell's wrapping, the preference and the root frame, the button, the command and its `run` / `availability` / `title` cases.
- [ ] **Step 4: Run** `swift test --filter InspectorTests`, `swift test --filter DetailMinimumSizeTests`, `swift test --filter MacTopBarTests`, `swift test --filter Palette` — expected: PASS.
- [ ] **Step 5: See it.** `./Scripts/generate-project.sh`, build `B4App-macOS`, run it against a dev coordinator with `B4APP_RUNTIME_DIR` / `B4APP_DATA_DIR` set, start a Claude thread and ask for a background `sleep 600`. Check: the button is the trailing-most toolbar item and is present with no thread selected; opening the panel on a 900 pt window widens it to 1,021 pt; dragging stops at 260 and 420; quitting and relaunching restores open, width; a second window opens as the first was left; the panel never opens without the button or the command. Note the results for Task A9's verification record.
- [ ] **Step 6: Commit** — `git commit -m "feat(mac): a right panel with the Background view and its top-bar button"`

### Task A7: The thread row's accessories, the full-size rule, and never stowing

**Files:**
- Modify: `Sources/WorkspaceUI/ThreadAccessory.swift` (plan 3's `accessories(for:)`), `Sources/WorkspaceUI/Theme/ThreadRowMetrics.swift` (plan 3's `ThreadRowSize.of`), `Sources/WorkspaceUI/ListLayout.swift:44-83,116-137`, `Sources/WorkspaceUI/ThreadListView.swift` (the lower list's drawing in `macLower` and `FlatThreadRows`)
- Test: `Tests/WorkspaceUITests/ThreadRowTests.swift`, `Tests/WorkspaceUITests/ListLayoutTests.swift`

**Interfaces:**
- Consumes: plan 3's `ThreadAccessory`, `accessories(for:)`, its accessories slot, `ThreadRowSize.of(_:selection:)`, `LLA.Color.workingGlyph` and `ThreadRow.accessibilityLabel(model:thread:accessories:)`; `ThreadActivity.runningTasks`, `.failedTasks`; `TaskBadge` (A5).
- Produces:
  - `WorkspaceModel.accessories(for thread: ConversationThread) -> [ThreadAccessory]` returning, by `TaskBadge.of`: `.failed` → `ThreadAccessory(id: "tasks", priority: 100, symbol: "play.fill", text: "failed", tint: .danger, spokenLabel: "a background task failed")`; `.running(n)` → `ThreadAccessory(id: "tasks", priority: 100, symbol: "play.fill", text: "\(n)", tint: .running, spokenLabel: "\(n) background tasks running")` ("1 background task running" for one); `.plain` → `[]`. One id for both, so the row does not animate one out and another in.
  - `ThreadRowSize.of(_:selection:)` also returns `.full` when the thread's `activity?.runningTasks ?? 0 > 0` or `activity?.failedTasks ?? 0 > 0`, whatever its state.
  - `ListLayout.Lower.collapsed(count:working:threads:selected:kept:)` and `.hidden(working:selected:kept:)`: a new last value `kept: [ConversationThread] = []`, the threads below the top list that have a task, in the list's order, the selected one excluded. They are not in `count`, `working` or `threads`. `drawsNothing` and `drawsInList` count them. `Lower.kept: [ConversationThread]` reads them (empty for `.rows`).
- `ListLayout` does not reorder anything: under Shown a quiet thread with a task stays where `Attention.ordered` puts it, drawn full-size. The views draw `kept` rows after the selected row and above the stowed row; they are full-size by `ThreadRowSize.of`, with no place-based rule.

- [ ] **Step 1: Write the failing tests.**

```swift
// ThreadRowTests
@Test func runningTasksAreOneAccessoryWithTheCount()
  // activity runningTasks 2 -> [ThreadAccessory(id: "tasks", priority: 100, symbol: "play.fill", text: "2", tint: .running, spokenLabel: "2 background tasks running")]
@Test func oneRunningTaskIsSingular()                 // spokenLabel == "1 background task running"
@Test func aFailedTaskReplacesTheCount()              // runningTasks 2, failedTasks 1 -> text "failed", tint .danger, spokenLabel "a background task failed"; count == 1
@Test func noTasksNoAccessory()                       // both 0, or activity nil -> []
@Test func aQuietThreadWithATaskIsFullSize()
  // state .quiet: ThreadRowSize.of(thread, selection: nil) == .full with runningTasks 1, and with failedTasks 1; .quiet with both 0
@Test func theRowSpeaksItsTasks()
  // accessibilityLabel(model:thread:) contains "2 background tasks running" once; with a failure contains "a background task failed" and not "running"
// ListLayoutTests
@Test func aQuietThreadWithATaskIsNotStowedUnderCollapsed()
  // quiet a (runningTasks 1), quiet b, quiet c -> .collapsed(count: 2, working: 0, threads: [b, c], selected: nil, kept: [a])
@Test func aWorkingThreadWithATaskIsNotStowedUnderHidden()
  // working w (failedTasks 1), working x -> .hidden(working: [x], selected: nil, kept: [w])
@Test func theSelectedThreadWithATaskIsDrawnOnce()    // selected and has a task -> selected == it, kept == []
@Test func keptRowsCountAsDrawn()                     // .collapsed(count: 0, working: 0, threads: [], kept: [a]).drawsNothing == false; drawsInList == true; same for .hidden
@Test func tasksNeverMoveAThread()
  // under Shown, build with and without runningTasks on a quiet thread: the lower rows' ids are in the same order
```

- [ ] **Step 2: Run** `swift test --filter ThreadRowTests` and `swift test --filter ListLayoutTests` — expected: FAIL (empty accessories; no `kept`).
- [ ] **Step 3: Implement**, updating every pattern match on `.collapsed` and `.hidden` (`ListLayout.stowing`, `ThreadListView.macLower`, `FlatThreadRows`, `hiddenOpenedScrollTarget`, the existing tests' expectations).
- [ ] **Step 4: Run** `swift test --filter ThreadRowTests`, `ListLayoutTests`, `ThreadListTests`, `ThreadListHeightTests`, `AttentionModelTests` — expected: PASS. `AttentionModelTests` passing unchanged shows no band moved.
- [ ] **Step 5: Commit** — `git commit -m "feat(ui): the thread row marks running and failed background tasks"`

### Task A8: The transcript's side: the launching step's note and Show in Transcript

Skip the note half if the coordinator plan's pull request already drew it; keep the reveal.

**Files:**
- Modify: `Sources/WorkspaceUI/DenseTranscript.swift` (`StepRow`), `Sources/WorkspaceUI/StepRowView.swift`, `Sources/WorkspaceUI/TranscriptView.swift` (`TranscriptFolds`, the `ScrollViewReader` block at 122-206), `Sources/WorkspaceUI/BackgroundTasks/WorkspaceModel+BackgroundTasks.swift`
- Test: `Tests/WorkspaceUITests/DenseTranscriptTests.swift`, `Tests/WorkspaceUITests/StepRowTests.swift`, `Tests/WorkspaceUITests/BackgroundTasksModelTests.swift`

**Interfaces:**
- Consumes: `payload["backgroundTaskId"]`, `ThreadDetail.backgroundTasks`.
- Produces:
  - `DenseTranscript.backgroundNote(for item: DisplayItem, tasks: [BackgroundTask]) -> String?`: "Running in the background" while the row named by `payload["backgroundTaskId"]` is in `tasks` and `isOpen`, else nil. `TranscriptContent` passes the detail's tasks; the step draws as completed with the note after its title in muted `LLAFont.caption`.
  - `DenseTranscript.reveal(itemId: String, items: [DisplayItem], turns: [Turn]) -> Reveal?` with `struct Reveal: Equatable { var groups: Set<String>; var rowId: String }`: the activity-line groups that must be open for the step to be drawn, and the id of its row; nil when no item has that id.
  - `TranscriptFolds.reveal(_ reveal: DenseTranscript.Reveal, in entries: [DenseTranscript.Entry])`: opens the groups, grows `shown` by whole pages until the row is inside the window, and sets `holds`.
  - `WorkspaceModel.transcriptReveal: TranscriptReveal?` (`struct TranscriptReveal: Equatable { var threadId: String; var itemId: String; var serial: Int }`) and `func revealInTranscript(_ task: BackgroundTask)`: does nothing without a `displayItemId` or when the task's thread is not the open one. `TranscriptView` reacts to a change with `folds.reveal` then `proxy.scrollTo(rowId, anchor: .center)`.

- [ ] **Step 1: Write the failing tests.**

```swift
// DenseTranscriptTests
@Test func aLaunchingStepSaysItsTaskRunsInTheBackground()
  // item payload backgroundTaskId "a"; tasks [a running] -> "Running in the background"; [a stopping] -> the same
@Test func theNoteGoesWhenTheTaskEndsOrIsUnknown()     // [a failed] -> nil; [] -> nil; an item without the key -> nil
@Test func revealOpensTheLineThatHoldsTheStep()
  // a turn with a message, two command steps and an answer; reveal(itemId: second step) -> groups == [that turn's line group];
  // entries(items:turns:open: groups) contains an entry whose id == reveal.rowId
@Test func revealOfAnUnknownItemIsNil()
@Test func revealGrowsTheWindowToAnEarlyRow()
  // 400 turns, the step in the first: after folds.reveal, DenseTranscript.window(entries, shown: folds.shown).entries contains rowId; folds.holds == true
// BackgroundTasksModelTests
@Test func revealInTranscriptAsksForTheLaunchingStep() // task displayItemId "i1" -> transcriptReveal == (t1, "i1", serial 1); again -> serial 2
@Test func aTaskWithoutAStepRevealsNothing()           // displayItemId nil -> transcriptReveal == nil
```

- [ ] **Step 2: Run** `swift test --filter DenseTranscriptTests` — expected: FAIL to compile.
- [ ] **Step 3: Implement**; set `BackgroundTasksView`'s `showInTranscript` to `model.revealInTranscript(task)`.
- [ ] **Step 4: Run** `swift test --filter DenseTranscript`, `StepRowTests`, `TranscriptReadingTests`, `BackgroundTasksModelTests` — expected: PASS.
- [ ] **Step 5: Commit** — `git commit -m "feat(ui): a launching step notes its background task, and a tile shows it in the transcript"`

### Task A9: Records, gates and the Phase A pull request

**Files:**
- Create: `docs/decisions/D-NNN-the-mac-has-a-right-panel.md`, `docs/verification/YYYY-MM-DD-background-tasks-mac-panel.md`
- Modify: `AGENTS.md` (Layout), `docs/milestones.md`

- [ ] **Step 1: Take the number** with `Scripts/docs-index.sh --next` and write the decision as one bullet in the log's style (first line `## YYYY-MM-DD (the Mac's right panel)`): what `InspectorPanel` and `InspectorPane` are and that `tasks` is the only pane; open, pane and width are per window and stored on the device under `inspector`, with a new window taking the last-changed window's state (the shared model and the device-wide `LocalPreferences` allow nothing finer); 300 pt, 260 to 420, 480 pt of detail kept; the window minimum follows the panel; the button's three faces with a failure first (`TaskBadge.of`); the panel never opens by itself; one palette command and no Stop all there; `ListLayout`'s `kept` rows; the two accessories and the light-mode lime; the tests' names. It amends D-204 only through plan 3's decision, which it names.
- [ ] **Step 2: AGENTS.md, Layout.** One bullet: `Sources/WorkspaceUI/BackgroundTasks/` (`BackgroundTaskTileModel`, the pure words of a tile; `BackgroundTaskTile`; `BackgroundTasksView`; `TaskBadge`; `WorkspaceModel+BackgroundTasks.swift`, the only caller of `backgroundTask.stop` and the only writer of `tasksSeenAt` from the UI, and when it is written) and `Sources/WorkspaceUI/Inspector/` (`InspectorPanel`, `InspectorPane`, `InspectorState`; a new right-panel view is a new `InspectorPane` in `InspectorPanes.all`). In the thread-list bullet: `ListLayout.Lower`'s `kept` rows and `WorkspaceModel.accessories(for:)`.
- [ ] **Step 3: `docs/milestones.md`:** the Mac's Background panel and the row marker as implemented and fixture-tested; live-tested once Step 5 is done.
- [ ] **Step 4: Run the gates:** `swift build`; `swift test`; `swift format lint --strict --recursive Sources Tests Apps Package.swift`; `./Scripts/generate-project.sh`; `xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'`; the same with `-scheme B4App-iOS -destination 'generic/platform=iOS Simulator'`; `./Scripts/test-ios-layout.sh` (the phone's list draws the new rows); `Scripts/docs-index.sh --check`. Expected: every one exits 0.
- [ ] **Step 5: Write the verification record** from Task A6 Step 5's notes plus, on the built app: a tile's time ticking and stopping when the panel closes; Stop turning to a spinner and the tile moving to Ended; the URL opening in the default browser and Copy URL on the pasteboard; a failed task's red dot on the button and "failed" on the row, both cleared once the panel shows that thread; VoiceOver reading one element per tile with its two actions; Reduce Motion holding the arc still; light and dark.
- [ ] **Step 6: Commit and open the pull request** — `git commit -m "docs: the Mac's right panel (D-NNN) and its on-screen check"`; title "Background tasks on the Mac: the right panel, tiles and the row marker (D-NNN)".

---

# Phase B: the iPhone

## File structure (Phase B)

| File | Responsibility |
|---|---|
| `Sources/WorkspaceUI/BackgroundTasks/BackgroundPage.swift` (new) | The pushed page and the navigation bar's capsule |
| `Sources/WorkspaceUI/BackgroundTasks/WorkspaceModel+BackgroundTasks.swift` | `backgroundPage`, opening it, clearing it |
| `Sources/WorkspaceUI/ThreadsView.swift`, `WorkspaceRootView.swift`, `WorkspaceModel.swift` | The toolbar item, the destination, on-screen rule, the open request |
| `Sources/WorkspaceProtocol/ThreadLink.swift`, `Apps/iOS/B4App/AppDelegate.swift`, `Apps/iOS/B4App/MirrorHost.swift` | A `task:` notification opens the page |
| `Tests/iOSLayout/Harness/LayoutApp.swift`, `Tests/iOSLayout/UITests/BackgroundPageTests.swift` (new), `Tests/iOSLayout/README.md` | The fixture rows and the UI tests |

### Task B1: The page's place in the model, and opening onto it

**Files:**
- Modify: `Sources/WorkspaceUI/BackgroundTasks/WorkspaceModel+BackgroundTasks.swift`, `Sources/WorkspaceUI/WorkspaceModel.swift` (`requestOpenThread` at 707, `openRequestedThread(id:clock:)` at 736, `selectedThreadId`'s `didSet` at 268, `forgetWorkspace` at 2231), `Sources/WorkspaceUI/WorkspaceRootView.swift:89-98` (`detailOnScreen`), `Sources/WorkspaceProtocol/ThreadLink.swift`
- Test: `Tests/WorkspaceUITests/ThreadOpenRequestTests.swift`, `Tests/WorkspaceUITests/BackgroundTasksModelTests.swift`, `Tests/WorkspaceProtocolTests/ThreadLinkTests.swift` (or the file that holds `ThreadLink`'s tests)

**Interfaces:**
- Consumes: A1, A6 (`showBackground(threadId:)`).
- Produces:

```swift
// WorkspaceModel
/// The thread whose Background page is pushed over it (the iPhone); nil on the Mac and whenever it is not.
public internal(set) var backgroundPage: String?
public func openBackgroundPage(threadId: String)     // only when threadId == selectedThreadId
public func closeBackgroundPage()
public func requestOpenThread(_ id: String, background: Bool = false)
public func showsBackgroundCapsule(for thread: ConversationThread) -> Bool  // the open detail is this thread's and its backgroundTasks is not empty
// ThreadLink
/// Whether a notification's top-level `key` is a task's (`task:<id>`): its tap opens the thread's Background page.
public static func opensBackground(fromNotification userInfo: [AnyHashable: Any]) -> Bool
```

Decisions:
- `backgroundPage` is cleared whenever `selectedThreadId` changes to another value (a tab swipe, the strip, the list, a deleted thread) and by `forgetWorkspace()`.
- `requestOpenThread(_:background:)` remembers the flag with `pendingThreadOpen`; when `loadDetail` succeeds it sets `backgroundPage = id` after `openTab`. On the timeout or a cancel it sets nothing. A later request replaces the flag with its own. The page is pushed even when the thread has no rows left (the page draws the empty state).
- On iOS `showBackground(threadId:)` (the palette command) also calls `openBackgroundPage(threadId:)`.
- `WorkspaceShell.detailOnScreen` is false on iOS while `model.backgroundPage != nil`: the page covers the transcript, so a reply under it is not marked read, and a notification for that thread is not swallowed.
- The tap does not go through `ThreadLink.url`: `ThreadLink.threadId(from:scheme:)` refuses a query, a fragment and a second path segment by design, so the flag is passed to `MirrorHost` beside the thread id (Task B4).

- [ ] **Step 1: Write the failing tests.**

```swift
// ThreadOpenRequestTests
@Test func a_task_notification_opens_the_thread_with_its_background_page()
  // requestOpenThread("thread-1", background: true) -> waitUntil detail loaded; backgroundPage == "thread-1"
@Test func an_ordinary_open_pushes_no_page()                 // requestOpenThread("thread-1") -> backgroundPage == nil
@Test func a_task_open_of_a_thread_without_rows_still_pushes_the_page()   // read with backgroundTasks [] -> backgroundPage == "thread-1"
@Test func a_task_open_that_times_out_pushes_nothing()
  // as a_missing_notification_thread_has_a_bounded_honest_failure, with background: true -> backgroundPage == nil, lastError set
@Test func back_while_a_task_open_waits_pushes_nothing_later()   // cancelThreadOpen() then the read arrives -> backgroundPage == nil
@Test func a_later_plain_request_drops_the_background_flag()     // request(background: true) for A then request B -> B opens, backgroundPage == nil
// BackgroundTasksModelTests
@Test func thePageClosesWhenAnotherThreadIsSelected()  // openBackgroundPage("t1"); await openThread(id: "t2") -> backgroundPage == nil
@Test func thePageOpensOnlyForTheSelectedThread()      // openBackgroundPage("t2") while t1 is selected -> nil
@Test func theCapsuleShowsWhileTheOpenThreadHasRows()
  // running row -> true; only a row that ended an hour ago -> true; no rows -> false; another thread's detail -> false
@Test func signingOutClosesThePage()
// ThreadLinkTests
@Test func aTaskKeyOpensTheBackgroundPage()
  // ["key": "task:abc"] -> true; ["key": "turn:abc"], ["key": "request:abc"], ["key": "task:"], ["key": 7], [:] -> false
```

- [ ] **Step 2: Run** `swift test --filter ThreadOpenRequestTests` — expected: FAIL to compile.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test --filter ThreadOpenRequestTests`, `BackgroundTasksModelTests`, `ThreadLinkTests`, `ThreadTabsModelTests` — expected: PASS.
- [ ] **Step 5: Commit** — `git commit -m "feat(ui): the Background page's place in the model, and a task notification's open"`

### Task B2: The glass capsule in the thread's navigation bar

**Files:**
- Create: `Sources/WorkspaceUI/BackgroundTasks/BackgroundPage.swift` (the capsule lives here with the page)
- Modify: `Sources/WorkspaceUI/ThreadsView.swift:110-124` (the iOS `.toolbar` branch)

**Interfaces:**
- Consumes: `showsBackgroundCapsule(for:)`, `openBackgroundPage(threadId:)` (B1), `TaskBadge`, `TaskBadgeLabel` (A5).
- Produces: `struct BackgroundCapsule: View { @Bindable var model: WorkspaceModel; let thread: ConversationThread }` (iOS only).

Decisions:
- In `ThreadDetailView`'s iOS toolbar, before the ⋯ item: `if model.showsBackgroundCapsule(for: thread) { ToolbarItem { BackgroundCapsule(...) }; ToolbarSpacer(.fixed) }`, so the capsule is its own glass shape leading the ⋯ menu's. The glass is the system's toolbar glass; no `.glassEffect` call.
- The label is `TaskBadgeLabel(badge: TaskBadge.of(runningTasks:failedTasks:) from the listed thread's activity, glyph: "play.circle")`: the arc and the count while tasks run, the glyph with a red dot while a failure is unseen, the plain glyph otherwise (a row ended in the last 24 hours). The arc is still under Reduce Motion (`BackgroundTaskMark`).
- Identifier `"background-capsule"`; accessibility label "Background tasks", value "2 running" / "A task failed" / none. A tap calls `model.openBackgroundPage(threadId: thread.id)`.
- It is shown on the live thread only: a neighbour page in `ThreadPager` has no toolbar of its own, and `showsBackgroundCapsule` reads the open detail.

- [ ] **Step 1: The rule's tests are B1's** (`theCapsuleShowsWhileTheOpenThreadHasRows`) and A5's (`aFailureWinsTheBadge`); the view is pinned by B5's UI tests. Write `BackgroundCapsule` and the toolbar branch.
- [ ] **Step 2: Run** `swift build` and `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'` (after `./Scripts/generate-project.sh`) — expected: both succeed.
- [ ] **Step 3: Commit** — `git commit -m "feat(ios): a glass capsule for background tasks beside the thread's menu"`

### Task B3: The Background page

**Files:**
- Modify: `Sources/WorkspaceUI/BackgroundTasks/BackgroundPage.swift`, `Sources/WorkspaceUI/ThreadsView.swift` (`ThreadDetailView.body`: the destination)
- Test: `Tests/WorkspaceUITests/BackgroundTasksViewTests.swift`

**Interfaces:**
- Consumes: `BackgroundTasksView` (`columns: 2`, `margin: 16`), `StopAllButton`, `BackgroundTasksContent.subtitle`, `threadNotice(for:)`, `HostNotice`, `canStopBackgroundTasks(in:)`, `backgroundPage`.
- Produces: `struct BackgroundPage: View { @Bindable var model: WorkspaceModel; let thread: ConversationThread }` (iOS only); `BackgroundPageLayout.columns(for typeSize: DynamicTypeSize) -> Int` (2, and 1 at accessibility sizes), compiled on both platforms so `swift test` reaches it.

Decisions:
- Pushed in the thread's own stack: on iOS `ThreadDetailView` gains `.navigationDestination(isPresented:)` bound to `model.backgroundPage == thread.id` (setting false calls `closeBackgroundPage()`). Nothing in `Tabs/` changes: when the page covers the pager, `BackGestureGate.Controller.viewWillDisappear` already gives the system's Back delegates back, so Back and the swipe from any tab return to the thread, and the pager cannot page under the page.
- `.navigationTitle("Background")`, `.navigationBarTitleDisplayMode(.large)`, `.navigationSubtitle(BackgroundTasksContent.subtitle(threadTitle:running:))` with `running` from the thread's `activity.runningTasks`.
- Toolbar: `ToolbarItem(placement: .primaryAction) { StopAllButton }` (the system's glass; hidden when nothing is open).
- Body, top to bottom: `HostNotice(message:)` when `model.threadNotice(for: thread)` is not nil (the notice the thread already shows; with it offline or left-the-hub, every Stop and Stop all is disabled through `canStopBackgroundTasks`, and the tiles keep the last synced rows); then `BackgroundTasksView(model:thread:isOnScreen:columns:margin:)` with `columns: BackgroundPageLayout.columns(for: typeSize)`, `margin: LLA.Metrics.margin` (16 pt), `isOnScreen: scenePhase == .active`. Ground `LLA.Color.bg`; tiles are solid cards.
- Identifier `"background-page"` on the scroll view.
- Seen is `BackgroundTasksView`'s (A5): the page on screen with `failedTasks > 0` writes `tasksSeenAt`.

- [ ] **Step 1: Write the failing tests** (`BackgroundTasksViewTests`):

```swift
@Test func thePageIsTwoColumnsUntilAccessibilitySizes()
  // columns(for: .large) == 2; (.xxxLarge) == 2; (.accessibility1) == 1; (.accessibility5) == 1
@Test @MainActor func twoFixedColumnsInside16ptMargins()
  // BackgroundTasksView(columns: 2, margin: 16) with 2 running rows at 402 wide (an iPhone 17 Pro):
  // tile side == (402 - 32 - 8) / 2 == 181; sizeThatFits(in: 402 x 0).height >= 181
```

- [ ] **Step 2: Run** `swift test --filter BackgroundTasksViewTests` — expected: FAIL to compile.
- [ ] **Step 3: Implement** the page and the destination.
- [ ] **Step 4: Run** `swift test --filter BackgroundTasksViewTests`; then the iOS `xcodebuild build` — expected: PASS, build succeeds.
- [ ] **Step 5: Commit** — `git commit -m "feat(ios): the Background page of tiles, pushed from the thread"`

### Task B4: A `task:` notification opens the page

**Files:**
- Modify: `Apps/iOS/B4App/AppDelegate.swift:70-94`, `Apps/iOS/B4App/MirrorHost.swift:228,428-451`

**Interfaces:**
- Consumes: `ThreadLink.opensBackground(fromNotification:)`, `WorkspaceModel.requestOpenThread(_:background:)`, `backgroundPage` (B1).
- Produces: `MirrorHost.open(threadId: String, background: Bool = false)`; `MirrorHost.isOnScreen(threadId: String, background: Bool = false) -> Bool`.

Decisions:
- `didReceive`: when `ThreadLink.opensBackground(fromNotification:)` is true and the app is signed in, call `MirrorHost.shared.open(threadId:background: true)` directly; every other notification keeps today's `handle(url:)` path. Signed out, a task tap is taken and does nothing, as a thread link is.
- `MirrorHost.pendingOpen` carries the flag (a small struct or a second stored property), and `makeModel()` passes it on.
- `willPresent`: a task notification is not shown only while its thread's Background page is in front (`model.backgroundPage == threadId`, the scene active, the detail column showing); a turn or request notification keeps `isDetailOnScreen`, which B1 made false under the page.
- `MirrorHost` and `AppDelegate` have no unit-test target; the rule they call is B1's (`aTaskKeyOpensTheBackgroundPage`, `a_task_notification_opens_the_thread_with_its_background_page`), and the journey is B5's `testTaskNotificationOpensThePage` plus the device check in B6.

- [ ] **Step 1: Implement** the three edits.
- [ ] **Step 2: Run** `./Scripts/generate-project.sh` and the iOS `xcodebuild build` — expected: build succeeds.
- [ ] **Step 3: Commit** — `git commit -m "feat(ios): a failed task's notification opens the thread's Background page"`

### Task B5: iOS layout UI tests

**Files:**
- Modify: `Tests/iOSLayout/Harness/LayoutApp.swift`, `Tests/iOSLayout/README.md`
- Create: `Tests/iOSLayout/UITests/BackgroundPageTests.swift`

**Interfaces:**
- Consumes: the mirror applying `backgroundTasks` rows (plan 4); the harness's `LAYOUT_SCREEN`, `LAYOUT_NOTICE=host-offline`, `LAYOUT_REDUCE_MOTION`, the `tabs` fixture and `Waits.swift`.
- Produces: harness screens `LAYOUT_SCREEN=background` (the `tabs` fixture's three threads, with `thread-1` open and three `backgroundTasks` rows applied as `StoredChange`s for it: `task-dev` running "npm run dev" with `details.url` "http://localhost:5173" started 724 s ago, `task-tsc` running "npx tsc --watch --noEmit" started 700 s ago, `task-test` failed "npm test -- --watch" with `exitCode` 1 ended 180 s ago, `endReason` "exited") and `LAYOUT_SCREEN=background-notification` (the same rows, the app at the list, and a "fixture.open-task-notification" button that calls `model.requestOpenThread("thread-1", background: true)`, beside the existing "fixture.open-notification"). The fake relay answers a `backgroundTask.stop` command frame with the named rows as `stopping`.

- [ ] **Step 1: Write the failing UI tests** (`final class BackgroundPageTests: XCTestCase`, each launching with the screen above):

```swift
func testCapsuleLeadsTheMenuAndPushesThePage()
  // "background-capsule" exists, is hittable, its frame.maxX <= "thread-actions".frame.minX, value "A task failed";
  // tap -> navigation bar "Background" exists, "background-page" exists, the composer ("composer-plus") does not
func testNoCapsuleOnAThreadWithoutTasks()          // open thread-2 from the strip -> "background-capsule" does not exist
func testTilesAreTwoColumnsInsideTheMargins()
  // the two running tiles: first.frame.minX == 16, second.frame.maxX == screen width - 16, second.minX - first.maxX == 8 (each within 1),
  // equal widths, width == height; "background-ended" below both; the failed tile below "background-ended"
func testBackReturnsToTheThreadFromTheFirstTab()   // tap Back -> "transcript" exists, title is thread-1's, the strip is back
func testBackReturnsToTheThreadFromTheSecondTab()
  // open thread-1 from the strip so it is the second tab (as TabSwipeTests arranges), push the page, swipe right from the left edge
  // -> the thread (not the list, not the other tab); then push again and tap Back -> the thread
func testASwipeOnThePageDoesNotPageTabs()          // swipe left on "background-page" -> still "Background"; Back -> thread-1, not its neighbour
func testStopAllAsksFirst()
  // tap "background-stop-all" -> alert "Stop 2 background tasks?" with "Stop all" and "Cancel"; Cancel -> both tiles value "running";
  // again, "Stop all" -> both tiles value "stopping"
func testStopOnATileShowsStopping()                // the first tile's Stop (accessibility action or button) -> its value "stopping"
func testStopIsDisabledWhileTheMacIsOffline()
  // LAYOUT_NOTICE=host-offline -> "host-notice" exists on the page; "background-stop-all" is not enabled; the tiles still show (count 3)
func testOpeningThePageClearsTheFailureMarker()
  // capsule value "A task failed"; push, Back -> capsule value "2 running"
func testTaskNotificationOpensThePage()
  // background-notification: tap "fixture.open-task-notification" -> "Background" page; Back -> the thread; Back -> the list
func testPageAtTheLargestTextSize()
  // the largest accessibility size -> tiles in one column, each Stop hittable, "background-stop-all" hittable, the title drawn
func testPageUnderReduceMotion()                   // LAYOUT_REDUCE_MOTION=1 -> the page pushes and Back returns; the probe mark exists
```

- [ ] **Step 2: Run** `./Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/BackgroundPageTests` — expected: FAIL (the harness has no `background` screen).
- [ ] **Step 3: Implement** the harness screens and the fake relay's answer; add a "BackgroundPageTests" row to `Tests/iOSLayout/README.md`'s table.
- [ ] **Step 4: Run** `./Scripts/test-ios-layout.sh` (the whole suite: `TabSwipeTests` and `TabStripTests` passing unchanged shows D-288's rules held) — expected: PASS.
- [ ] **Step 5: Commit** — `git commit -m "test(ios): the Background page, its capsule, Stop and Back in the layout suite"`

### Task B6: Records, gates and the Phase B pull request

**Files:**
- Create: `docs/verification/YYYY-MM-DD-background-tasks-iphone.md`
- Modify: `AGENTS.md` (Layout), `docs/milestones.md`

- [ ] **Step 1: AGENTS.md.** In the `Sources/WorkspaceUI/Tabs/` bullet: the thread's Background page (`BackgroundTasks/BackgroundPage.swift`) is pushed in the thread's own navigation stack, `WorkspaceModel.backgroundPage` names its thread and is cleared when the selection changes, the tabs' swipe and Back rules do not know it, and the detail is not "on screen" under it. In the notifications bullet: a `task:` key's tap opens the thread with the page on top (`ThreadLink.opensBackground`, `MirrorHost.open(threadId:background:)`). In the layout-tests command: `BackgroundPageTests`. No new decision file: the page, the capsule and the notification's opening are the spec's and are recorded under the background-tasks decision the coordinator plan writes; if review finds a material choice here (the on-screen rule under the page), add it to that decision's amendments with a new file, numbered at pull-request time.
- [ ] **Step 2: `docs/milestones.md`:** the iPhone's Background page as implemented and fixture-tested.
- [ ] **Step 3: Run the gates** (the list in Task A9 Step 4). Expected: every one exits 0.
- [ ] **Step 4: Write the verification record** from the Simulator and, where the owner's phone is at hand, the device: the capsule's three faces; the page's large title collapsing on scroll with the subtitle; Stop relayed to a real Mac (stopping at once, Ended when the row syncs); the Mac taken offline (the notice, Stop disabled, rows unchanged); `./Scripts/sim-push.sh` delivering a `task:` notification from the spool and its tap opening the page cold and warm; the failure marker and the delivered notification gone after the page showed; dark and light; VoiceOver over the tiles.
- [ ] **Step 5: Commit and open the pull request** — `git commit -m "docs: the iPhone's Background page checked on screen"`; title "Background tasks on the iPhone: the capsule, the page and the notification's open".

---

## Self-Review

**Spec coverage.**

| Spec | Task |
|---|---|
| `thread.read`'s rows in the model; `background_task.changed` / `.removed` | A1 |
| Stop, Stop all, "a Stop is a request", stopping at once, the reply's rows overlaid until sync catches up | A2 |
| `tasksSeenAt` set when the Background view comes on screen with `failedTasks > 0`, on either device, and not by opening the thread | A2 (rule), A5 (caller), A6 and B3 (on-screen) |
| Tiles: surface, states, Stop sizes, time format and one-second timeline while visible, ended tiles, context menu, URL open and copy, monitor caption, unknown kind, accessibility, Reduce Motion, accessibility sizes | A3, A4 |
| The Tasks view: header and count, Stop all and its alert, running then Ended, empty state, adaptive grid 128 / 8 | A5, A6 (header row) |
| The right panel: pane protocol, one pane, hidden strip, per-window stored state, 300 / 260 to 420, the always-present button's three faces, never opens by itself, follows the selection, window minimum | A6 |
| The row: two accessories, failed instead of the count, full-size with tasks, never stowed, the spoken label | A7 |
| Lifecycle rule 7's drawing ("Running in the background"); the menu's Show in Transcript | A8 |
| The right-panel decision; AGENTS.md | A9, B6 |
| iPhone entry capsule and its presence rule | B1, B2 |
| The page: large title, subtitle, glass Stop all, two columns in 16 pt margins, Ended, solid tiles | B3 |
| Stop relayed; Mac offline: last synced rows, Stop disabled, the host notice | A2, B3, B5 |
| D-288's swipe and Back unchanged; Back returns to the thread | B3, B5 |
| "Opening it opens the thread with its Background page on top" | B1, B4, B5 |

Not in this plan, by the task split: the protocol types, events, command and coordinator (plan 5); the mirror, relay and the phone's notification backstop for `task:` keys (plan 4); the two-line row, `ThreadAccessory` and `LLA.Color.subtle` (plan 3).

**Step scan.** Each test step names its tests and the values they assert; each code step gives signatures and the choices they leave open. B2 and B4 have no unit test of their own because their rules are tested in B1 and A5 and their views in B5; both say so and end in a build that must succeed.

**Type consistency.** `backgroundTasks`, `stopBackgroundTask(id:)`, `stopAllBackgroundTasks(threadId:)`, `markTasksSeen(threadId:)`, `accessories(for:)`, `BackgroundTaskTile`, `BackgroundTasksView`, `InspectorPanel`, `InspectorPane` are the sheet's names. Names this plan adds and uses across tasks: `BackgroundTaskMerge`, `taskOverlay`, `canStopBackgroundTasks(in:)`, `backgroundTaskNotes`, `BackgroundTaskTileModel`, `BackgroundTaskMark`, `BackgroundTasksContent`, `TaskBadge` / `TaskBadgeLabel`, `StopAllButton`, `InspectorState`, `InspectorPanes`, `TasksPane`, `InspectorButton`, `BackgroundRequest` / `showBackground(threadId:)`, `CommandID.threadBackground`, `Lower.kept`, `TranscriptReveal` / `revealInTranscript(_:)`, `backgroundPage` / `openBackgroundPage(threadId:)` / `closeBackgroundPage()`, `requestOpenThread(_:background:)`, `showsBackgroundCapsule(for:)`, `ThreadLink.opensBackground(fromNotification:)`, `BackgroundCapsule`, `BackgroundPage`, `BackgroundPageLayout`.

**Review Focus.** Each of the five lines has its test in A1, A2, A3, B5 and B1.

**Where the spec, the sheet and the code disagree (decided above; listed for the owner).**

1. "Per window in `LocalPreferences`": the Mac's windows share one model and the store has no window identity. Decided: per-window `@State`, one device key, the last-changed window's state seeds a new window (A6).
2. "With one view the header shows the view's title" and the Tasks view's own header "Background · 2 running" would be two headers. Decided: one row, the pane's title, detail and actions (A6).
3. The toolbar button and the capsule list "arc and count" and "red dot" with no precedence when both hold; the row says failed replaces the count. Decided: a failure first everywhere (`TaskBadge.of`).
4. `refetch` copies only turns, items and requests into the open detail, and the phone gets task rows by sync, not events. Decided: every read replaces the rows (A1).
5. The window's minimum is a fixed frame in `Apps/macOS/B4App/B4AppMac.swift`. Decided: it moves into `WorkspaceRootView` and follows the panel (A6).
6. `ThreadLink.threadId(from:scheme:)` refuses anything but one path segment, and D-124 routes a tap through that link. Decided: the task flag goes beside the thread id, not through the URL (B1, B4).
7. `isDetailOnScreen` is true while the pushed page covers the transcript, which would mark a reply read unseen. Decided: false under the page (B1).
8. `phone-entry.html` shows the capsule only while a task runs or failed in the last hour; the text says while the list is not empty (24 hours, any ending). The text wins (B1).
9. The sheet names no `BackgroundTask` initializer; the tests decode JSON. Plan 3 says `ListLayout` "does not change" and leaves "never stowed" to this plan: A7 adds `kept` to `Lower.collapsed` and `.hidden`.
10. Lifecycle rule 7's transcript note is UI that neither the coordinator plan's scope nor "screens" clearly owns; it is A8 here and is skipped if already drawn.
