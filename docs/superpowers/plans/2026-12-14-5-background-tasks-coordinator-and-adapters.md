# Background Tasks: Coordinator and Adapters Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Mac keeps one synced `backgroundTasks` row per piece of detached work Claude Code and Codex report, owned by a new `BackgroundTaskService`, visible through `thread.read` and the CLI and stoppable through `backgroundTask.stop`, and a background shell no longer counts as open work.

**Architecture:** Each adapter turns its runtime's signals into two adapter-only events, `background_task.reported` and `background_task.snapshot`. `SessionService`'s projection maps native ids to app ids, hands the event to `BackgroundTaskService` (the only writer of the table), and closes the launching transcript step. The service owns reconciliation, timers, URL detection, Stop and retention, as `LocalServerService` owns managed servers; rows travel by the ordinary change log. Phase A is the table, the service and Claude Code; Phase B is Codex. Each phase is one pull request.

**Tech Stack:** Swift 6 (Swift Testing), PostgreSQL through `WorkspaceStorage`, the fake runtimes `Tests/ClaudeAdapterTests/Fixtures/fake-claude.py` and `Tests/CodexAdapterTests/Fixtures/fake-codex.py`, Claude Code 2.1.282 stream-json, Codex 0.166.0 app-server.

**Spec:** `docs/superpowers/specs/2026-12-14-background-tasks-design.md` (sections "The model", "Lifecycle and reconciliation", "Claude Code", "Codex", "Adapter interface", "URL detection", "Coordinator store", "Commands, sync wire and relay", "Live checks"). Shared names: `docs/superpowers/plans/2026-12-14-background-tasks-interfaces.md` (never rename one). Wire facts: `research_notes/Background tasks model for b4app/claude_code.md` and `codex.md`, `reports/Codex background terminals.md`.

## Global Constraints

- **Base.** Written against `main` as it will be after PR cacheplane/b4app#302 (D-295) has merged and after `docs/superpowers/specs/2026-12-14-no-restarts-for-settings-design.md` and `2026-12-14-remove-density-setting-design.md` have landed. Line numbers below were read at `819e203f` plus the #302 diff and will have moved; every reference also names its function. Rebase and re-read each named function before editing it.
- **Order.** Both phases merge only after the hub part (`docs/superpowers/plans/2026-12-14-4-background-tasks-sync-path.md`) is released and deployed to both hubs: a hub that does not know `backgroundTasks` cannot apply the Mac's changes. Phase B merges after Phase A.
- **Names.** Every name in the interfaces sheet is used as written. If the sync-path plan already added one (`BackgroundTask`, `Method.backgroundTaskStop`, `RelayMethod.backgroundTaskStop`, the `EventKind` cases), keep it and add only what is missing.
- **Writers.** `SessionService` stays the only writer of turns, display items and runtime requests. `BackgroundTaskService` is the only writer of `backgroundTasks`. The UI never reads a file or a process.
- **Migrations.** Never edit an applied migration. The new file takes the next free number when the pull request opens (`0018` today).
- **Exact values from the spec.** Snapshot grace 5 s. Stop fallback 30 s. Retention 24 h after `endedAt`. Codex poll every 10 s. URL scan: first 64 KiB of output, first match, `0.0.0.0` rewritten to `localhost`. Statuses `running`, `stopping`, `completed`, `failed`, `stopped`, `lost`. End reasons `exited`, `userStop`, `modelStop`, `threadDeleted`, `runtimeStopped`, `runtimeExited`, `coordinatorRestarted`, `vanished`, `evicted`, `unknown`. `details` is `{"v": 1, "command", "cwd", "url", "exitCode", "monitor", "backgroundedBy"}`.
- **A background task never changes** `openWork`, `Attention.state(of:)`, the badge or a reply notification. `RelayLimits.forwardedEventKinds` is unchanged.
- **b4app never declares `perTaskStopAffordance`** in Claude Code's `initialize`.
- **Tests.** `swift build`, `swift test`, and `swift format lint --strict --recursive Sources Tests Apps Package.swift` before each commit. Set `B4APP_TEST_POSTGRES_DIR` to a short directory so the test cluster is reused. Ordinary tests use fixtures and the fake runtimes. Live tests are opt-in (`B4APP_LIVE_CLAUDE=1`, `B4APP_LIVE_CODEX=1`), never in CI; live Codex passes model `gpt-6.2-sol` explicitly and never edits `~/.codex/config.toml`.
- **Events.** New `EventKind` cases are appended last, in the sheet's order. A new router method goes in `Router.needsAccount`.
- **Decisions.** Numbers are taken when each pull request opens (`Scripts/docs-index.sh --next`); `Scripts/docs-index.sh --check` must pass. Phase A's decision file says "amends D-295" and "amends D-274".
- **Commits** end with `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.

## Review Focus

1. **A server prints its URL before its task is reported** (Codex prints inside the yield window; Claude's file has lines before the tail starts). Expected: the URL is still found. Pinned in Task A7 (`aTailStartsAtTheBeginningOfTheFile`) and Task A8 (`outputPrintedBeforeDiscoveryIsScanned`).
2. **Two signals end one task** (`task_updated` then `task_notification`; a Stop racing a natural exit; an end followed by a grace timer). Expected: one terminal write and one `background_task.changed` for the end. Pinned in Task A6 (`theFirstTerminalWriteWins`, `anEndCancelsTheGrace`).
3. **Stop pressed twice, or from the Mac and the phone at once.** Expected: one adapter call, the same rows back. Pinned in Task A7 (`aSecondStopWhileStoppingCallsNothing`).
4. **The thread is deleted or the account signs out while a stop, a grace or a tail is pending.** Expected: timers are cancelled, nothing is written after `shutdown()`, no `adapter.error` for a deleted thread. Pinned in Task A7 (`shutdownCancelsEveryTimer`) and Task A8 (`deletingAThreadStopsItsTasks`).
5. **The output file is missing, unreadable, or never holds a URL.** Expected: no error, no row change, the tail ends at 64 KiB or at the task's end. Pinned in Task A7 (`aMissingOutputFileChangesNothing`, `aTailStopsAtTheCap`).

---

## File Structure

| File | Responsibility |
|---|---|
| `Sources/WorkspaceProtocol/BackgroundTask.swift` (new) | `BackgroundTask`, `BackgroundTaskReport`, the two adapter event factories |
| `Sources/WorkspaceProtocol/{Attention,Domain,Commands,Events,Adapter,HybridClock}.swift` | the counts, `tasksSeenAt`, the command, the kinds, the adapter method, `SyncColumns` |
| `Sources/WorkspaceStorage/SQL/0018_background_tasks.sql` (new) | table, trigger, `threads."tasksSeenAt"`, trigger function |
| `Sources/WorkspaceStorage/BackgroundTaskStore.swift` (new) | the store methods |
| `Sources/WorkspaceStorage/{ChangeLog,ArchiveCodec,WorkspaceDatabase}.swift` | `syncedTables`, archive inventory, `threadWithActivity` |
| `Sources/Coordinator/BackgroundTasks/BackgroundTaskService.swift` (new) | lifecycle, Stop, retention |
| `Sources/Coordinator/BackgroundTasks/BackgroundTaskOutput.swift` (new) | tailing a file and feeding deltas to the scanner |
| `Sources/Coordinator/BackgroundTasks/TerminalURLScanner.swift` (new) | the URL scan |
| `Sources/Coordinator/SessionService+BackgroundTasks.swift` (new) | projection of the two kinds, the launching step, the stopper |
| `Sources/Coordinator/{SessionService,ThreadDeleteService,Router}.swift`, `Accounts/AccountScope.swift`, `HubSync/RelayExecutor.swift`, `Coordinator.swift` | wiring |
| `Sources/ClaudeAdapter/ClaudeBackgroundTasks.swift` (new) | the tracker's shell-task record and its reports (an extension of `ClaudeTurnTracker`) |
| `Sources/ClaudeAdapter/{ClaudeEvents,ClaudeAdapter}.swift` | dispatch, `stopBackgroundTask`, undoing D-295 |
| `Sources/CodexAdapter/CodexTerminals.swift` (new, Phase B) | `CodexTerminalTracker`: open commands, handed-over terminals, the mapping of a late completion |
| `Sources/CodexAdapter/{CodexAdapter,CodexAgents,CodexAppServer}.swift` (Phase B) | discovery, polling, terminate, clean exit |
| `Sources/WorkspaceUI/{DenseTranscript,StepRowView,TranscriptView,WorkspaceModel}.swift` | the "Running in the background" note |
| `Sources/AgentWorkspaceCLI/ConversationCommands.swift`, `Main.swift` | `agent-workspace task stop` |

---

# Phase A: the table, the service, Claude Code (one pull request)

### Task A1: Claude Code live checks 1 to 6

Nothing else in Phase A starts until this task's records exist. The checks drive the real CLI through `ClaudeSession` (not the adapter), because they read raw frame fields the adapter drops.

**Files:**
- Create: `Tests/ClaudeAdapterTests/ClaudeBackgroundTaskLiveTests.swift`
- Create: `docs/verification/<run date>-claude-background-task-live-checks.md` (first line `## <run date>: Claude Code background task live checks`)
- Create (scrubbed recordings, used as fixtures from Task A10): `Tests/ClaudeAdapterTests/Fixtures/background-shell-timeout.jsonl`, `background-monitor.jsonl`, `background-shell-stopped.jsonl`

**Interfaces:**
- Consumes: `ClaudeSession(options:)`, `session.inbound` (`.frame(ClaudeStream.Frame)`), `session.control(_:_:timeout:)`, `session.send(_:)` (`Sources/ClaudeAdapter/ClaudeSession.swift`).
- Produces: the recordings above and a table of answers in the verification record. Later tasks read these answers: `outputPathField` (check 1), `monitorSignal` (check 3), `timeoutBackgroundFrame` (check 4), `stopWakesModel` (check 6).

- [ ] **Step 1: Write the suite and its rig.** `@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_LIVE_CLAUDE"] == "1")) struct ClaudeBackgroundTaskLiveTests`. The rig starts `ClaudeSession` in a fresh temporary directory with model `sonnet` and permission `bypassPermissions`, keeps every decoded frame with its arrival time, and has `send(_ text: String) async throws`, `frames(_ subtype: String) -> [JSONValue]`, `waitFor(timeout:_:)`, `running(_ token: String) -> Bool` (`/usr/bin/pgrep -f`, as `ClaudeOpenWorkLiveTests.running`), and `dump(to name: String)` which writes the frames as JSONL under `NSTemporaryDirectory()` and prints the path.

- [ ] **Step 2: Write the six tests.** Each prints its observation as one line beginning `live check N:` and asserts only what the design needs.

| Test | Prompt and action | Assertion | If it fails: stop and report |
|---|---|---|---|
| `check1TheLaunchResultNamesAReadableOutputFile` | Bash `run_in_background` of `for i in 1 2 3; do echo tick-$i; sleep 5; done # <token>` | The launch `user` frame names a path, in `tool_use_result` or in the `tool_result` text (`Output is being written to: <path>`); the file exists and holds `tick-1` while `running(token)` is true. Record which field in `outputPathField`. | No path, or the file is unreadable while the task runs: the spec's "Output for the URL" changes. Report; Task A7's tail and Task A10's `outputPath` are dropped for Claude and `details.url` stays null. |
| `check2InterruptEndsAgentsAndSparesShells` | Launch a background Agent (`sleep 120`) and a background Bash (`sleep 300 # <token>`), then `control("interrupt", ["cancel_queued": true])` | Within 30 s a `task_notification` with `status: "stopped"` arrives for the agent's task; 10 s later `running(token)` is still true and no `task_notification` names the shell. `initialize` was sent without `perTaskStopAffordance`. | The shell dies, or the agent survives: "The turn's Stop" changes. Report before Task A11. |
| `check3AMonitorWatchIsALocalBashTask` | Ask for the Monitor tool on `tail -f <file>` | A `task_started` with `task_type: "local_bash"` whose `tool_use_id` is a `tool_use` named `Monitor`; record whether the frame carries `kind`, `ambient`, `skip_transcript`. Record the signal in `monitorSignal`. | No `task_*` frame, or it is `ambient`: monitors are not rows. Report; Task A10 drops `details.monitor`. |
| `check4AShellBackgroundedLaterArrivesAsAPatch` | Bash `sleep 400 # <token>` with `timeout: 5000` and no `run_in_background` | A `task_started` with `is_backgrounded` false or absent, then a `task_updated` whose `patch.is_backgrounded` is true, and a result with `timedOutAfterMs` and `backgroundTaskId`. Record the order in `timeoutBackgroundFrame`. | No patch and no `backgroundTaskId`: such shells cannot be discovered. Report; the "Discover" list loses the patch. |
| `check5TheWaitCeilingDoesNotEndShellsInOpenStdinSessions` | Background `sleep 900 # <token>`, let the turn end, wait 11 minutes with stdin open | `running(token)` is still true and no `task_notification` came. Print the default of `CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS` if a stderr line names it. | The shell is ended: report; the adapter must launch with `CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0` (a one-line change in `ClaudeSession.Options` environment, added to Task A11). |
| `check6WhetherStopTaskWakesTheModel` | Background `sleep 300 # <token>`, turn ends, `control("stop_task", ["task_id": id])` | `task_notification` `stopped` within 30 s and `running(token)` false. Record in `stopWakesModel` whether a top-level `stream_event` or `assistant` frame follows within 30 s. | No notification, or the process lives: rule 4 changes. Report. A wake-up turn is accepted either way (spec, "Wake-ups"). |

- [ ] **Step 3: Run.** `B4APP_LIVE_CLAUDE=1 swift test --filter ClaudeBackgroundTaskLiveTests`. Expected: six passes, or a named failure handled by the table above. Check 5 takes 11 minutes.

- [ ] **Step 4: Scrub and save the recordings** of checks 3, 4 and 6 as the three fixture files (session id `session-1`, paths under `/work`, no account text, as `background-shell-wake.jsonl` was scrubbed).

- [ ] **Step 5: Write the verification record:** Claude Code version, the command, one row per check with the observation, and the four named answers.

- [ ] **Step 6: Commit.** `git add Tests/ClaudeAdapterTests docs/verification && git commit -m "test(claude): live checks for background tasks"`

### Task A2: Protocol types, events and the adapter method

**Files:**
- Create: `Sources/WorkspaceProtocol/BackgroundTask.swift`, `Tests/WorkspaceProtocolTests/BackgroundTaskTests.swift`
- Modify: `Sources/WorkspaceProtocol/Attention.swift` (`ThreadActivity`, lines 38-87), `Domain.swift` (`ConversationThread`, 260-324), `Commands.swift` (`ThreadRead.Result` 449-462, `ThreadUpdate.Params` 469-487), `Events.swift` (`EventKind`, after `toolOutputDelta`), `Adapter.swift` (`AgentAdapter` and its extension, 190-246)

**Interfaces:**
- Produces (beyond the sheet):

```swift
public struct BackgroundTaskReport: Codable, Sendable, Equatable {
  public enum Phase: String, Codable, Sendable { case started, updated, ended }
  public var nativeId: String
  public var kind: String                 // "terminal"
  public var phase: Phase
  public var nativeItemId: String?
  public var nativeTurnId: String?
  public var title: String?
  public var details: JSONValue?
  public var stopHandle: String?
  public var outputPath: String?
  public var outcome: String?             // completed | failed | stopped | lost
  public var endReason: String?
  public var outputDelta: String?
}
extension AdapterEvent {
  public static func backgroundTaskReported(
    connectionId: String, nativeThreadId: String, adapterGeneration: Int, _ report: BackgroundTaskReport
  ) -> AdapterEvent                        // payload is the encoded report; nativeIds ["threadId"]
  public static func backgroundTaskSnapshot(
    connectionId: String, nativeThreadId: String, adapterGeneration: Int, nativeIds: [String], reported: Bool
  ) -> AdapterEvent
  public var backgroundTaskReport: BackgroundTaskReport? { get }   // nil unless kind == .backgroundTaskReported
  public static func backgroundTaskChanged(_ task: BackgroundTask, connectionId: String) throws -> AdapterEvent
  public static func backgroundTaskRemoved(id: String, threadId: String, connectionId: String) -> AdapterEvent
}
```

`Method.backgroundTaskStop` and `BackgroundTaskStop` are added in Task A9, with the router, because `Router.needsAccount` and `Method.isMutation` are exhaustive.

- [ ] **Step 1: Write the failing tests** (`BackgroundTaskTests`):

```swift
@Test func everyFieldDecodesLeniently() throws           // "{}" decodes: id == "", status == "", details == .object([:]), startedAt == ""
@Test func anUnknownStatusIsRunningUntilItHasAnEnd()     // status "paused", endedAt nil -> .running, isOpen; endedAt set -> .stopped, !isOpen
@Test func onlyFailedAndTwoKindsOfLostAreFailures()      // failed -> true; lost+vanished, lost+runtimeExited -> true;
                                                         // lost+coordinatorRestarted, lost+runtimeStopped, stopped, completed -> false
@Test func detailsAccessorsReadVersionOne()              // url, command, exitCode (3), isMonitor from {"v":1,...}; all nil/false for {"v":2}
@Test func threadActivityCountsDefaultToZero()           // activity JSON without runningTasks/failedTasks decodes 0 and 0
@Test func threadReadResultDecodesWithoutBackgroundTasks()   // a pre-change result JSON decodes with backgroundTasks == []
@Test func aReportRoundTripsThroughItsEvent()            // backgroundTaskReported(...).backgroundTaskReport == report; kind == .backgroundTaskReported
@Test func theNewKindsAreLastInTheSheetsOrder()          // EventKind.allCases.suffix(4).map(\.rawValue) ==
                                                         // ["background_task.reported","background_task.snapshot","background_task.changed","background_task.removed"]
@Test func anAdapterWithoutTaskStopSaysUnsupported()     // default stopBackgroundTask throws code .unsupportedCapability
```

- [ ] **Step 2: Run** `swift test --filter BackgroundTaskTests`. Expected: FAIL, `BackgroundTask` not found.

- [ ] **Step 3: Implement.** `BackgroundTask` exactly as the interfaces sheet, with a hand-written `init(from:)` (`decodeIfPresent ?? ""` for strings, `?? .object([:])` for `details`) and a memberwise `init` whose optional fields default to nil. `details` accessors answer only when `details["v"]` is 1. `ThreadActivity` gains `runningTasks` and `failedTasks` (`decodeIfPresent ?? 0`, init defaults 0). `ConversationThread` gains `tasksSeenAt: String?` (init default nil). `ThreadRead.Result` gains `backgroundTasks` with a hand-written `init(from:)` and an init default of `[]`. `ThreadUpdate.Params` gains `tasksSeenAt: String?` (init default nil). The default `stopBackgroundTask` throws `WorkspaceError(.unsupportedCapability, "Stopping a background task arrives with the background tasks work for this runtime.")`.

- [ ] **Step 4: Run** `swift build && swift test --filter WorkspaceProtocolTests`. Expected: PASS. Fix any switch over `EventKind` the compiler names by ignoring the two adapter-only kinds.

- [ ] **Step 5: Commit.** `git commit -m "feat(protocol): BackgroundTask, its reports and events"`

### Task A3: The coordinator migration and the synced-table lists

**Files:**
- Create: `Sources/WorkspaceStorage/SQL/0018_background_tasks.sql`, `Tests/WorkspaceStorageTests/BackgroundTaskSchemaTests.swift`
- Modify: `Sources/WorkspaceStorage/ChangeLog.swift:21-26` (`syncedTables`), `ArchiveCodec.swift` (`dataTables` 10-19, `migrations` 24-29, `currentColumns`, `tableSince`, `columnSince`), `Sources/WorkspaceProtocol/HybridClock.swift:129-135` (`SyncColumns.phoneWritable`), `docs/schema.md` (section 1, "Tables")
- Modify tests that pin the inventory: `Tests/WorkspaceStorageTests/OrganisationSchemaTests.swift:158-163` and `:378`, `AgentProtocolMainSchemaAdmissionIntegrationTests.swift:140,400,438`, `AgentProtocolArchiveSchemaIntegrationTests.swift:105,173,235`, `AgentProtocolFoundationFixture.swift:18,306`, `AgentProtocolAppFolderArchiveIntegrationTests.swift:70`, `Tests/WorkspaceStorageTests/RemoteApplyTests.swift`, `Tests/CoordinatorTests/HubSyncTests.swift`

**Interfaces:**
- Produces: table `backgroundTasks`; `threads."tasksSeenAt"`; `SyncColumns.phoneWritable["threads"]` and `.clocked["threads"]` containing `tasksSeenAt`; `WorkspaceDatabase.syncedTables` with `("backgroundTasks", "id")` directly after `("displayItems", "id")`.

- [ ] **Step 1: Write the failing tests.**

```swift
// BackgroundTaskSchemaTests
@Test func theTableLogsItsChangesWholeRowThenPerColumn() throws
  // raw INSERT of a running terminal row, then UPDATE "status" -> db.changes(after: 0) for table "backgroundTasks":
  // [insert (value["details"]["command"] == "npm run dev"), update column "status" value "completed"]
@Test func deletingARowLogsATombstone() throws            // op "delete", rowId the task id
@Test func deletingAThreadRemovesItsTasks() throws        // DELETE FROM "threads" -> the row is gone
@Test func nativeIdIsUniquePerThread() throws             // a second row with the same (threadId, nativeId) throws; the same nativeId on another thread inserts
@Test func noTaskColumnIsClocked() throws                 // no "columnClocks" row has table "backgroundTasks" after insert and update
@Test func tasksSeenAtIsClocked() throws                  // UPDATE threads SET "tasksSeenAt" writes a columnClocks row for that column
// OrganisationSchemaTests (existing tests, new expectations)
//   syncedTables == [..., "turns", "displayItems", "backgroundTasks", "runtimeRequests", "drafts", "connectionUsage", "viewSettings"]
//   theTriggerClockedListEqualsSyncColumns passes with tasksSeenAt in both lists
// RemoteApplyTests
@Test func aPhonesTasksSeenAtMergesByClock() throws       // a remote threads update of tasksSeenAt applies; an older clock loses
@Test func aRemoteBackgroundTaskChangeIsSkipped() throws  // table "backgroundTasks" from another device: result.skipped == 1, no row
// HubSyncTests
@Test func aBackgroundTaskChangeIsSentWholeToTheHub() throws
  // SyncFilter.outbound(record for a backgroundTasks insert)?.value == record.value (not truncated, not filtered)
```

- [ ] **Step 2: Run** `swift test --filter BackgroundTaskSchemaTests`. Expected: FAIL, relation "backgroundTasks" does not exist.

- [ ] **Step 3: Write `0018_background_tasks.sql`.** Columns: `"id" text PRIMARY KEY`, `"threadId" text NOT NULL REFERENCES "threads" ("id") ON DELETE CASCADE`, `"turnId" text`, `"displayItemId" text`, `"parentTaskId" text`, `"runtime" text NOT NULL`, `"kind" text NOT NULL`, `"nativeId" text NOT NULL`, `"stopHandle" text`, `"status" text NOT NULL`, `"endReason" text`, `"title" text NOT NULL DEFAULT ''`, `"details" jsonb NOT NULL DEFAULT '{}'`, `"stopRequestedAt" text`, `"startedAt" text NOT NULL`, `"endedAt" text`, `"updatedAt" text NOT NULL`, `UNIQUE ("threadId", "nativeId")`. No foreign key on `turnId` or `displayItemId`: a history reload rewrites a thread's items. Then `CREATE INDEX "backgroundTasksByThread" ON "backgroundTasks" ("threadId")`, `CREATE TRIGGER "backgroundTasksChanges" AFTER INSERT OR UPDATE OR DELETE ON "backgroundTasks" FOR EACH ROW EXECUTE FUNCTION b4app_record_change('id')`, `ALTER TABLE "threads" ADD COLUMN "tasksSeenAt" text`, and the whole `b4app_record_change()` of `0015_density.sql` again with `'tasksSeenAt'` appended to the `threads` list and nothing else changed. Header comment: only the owning Mac writes the table, so none of its columns is clocked.

- [ ] **Step 4: Extend the lists.** `syncedTables`; `SyncColumns.phoneWritable["threads"]` gains `tasksSeenAt` (so `clocked` follows); `ArchiveCodec`: `"0018_background_tasks"` in `migrations`, `"backgroundTasks"` after `"displayItems"` in `dataTables`, its column string in `currentColumns` (the 17 columns in table order), `tableSince` 18, `columnSince["threads"]["tasksSeenAt"] = 18`, `tasksSeenAt` appended to the `threads` column string, and the "bundled0001–0017" comment. `RemoteApply.merge` needs no code: it reads `SyncColumns`. `SyncFilter` needs no code: the table is not in `payloadTables`.

- [ ] **Step 5: Update the pinned inventories** in the test files listed above (each list of migration names gains `0018_background_tasks`; each `count == 17` branch that means "current schema" becomes 18; follow the pattern each file used when `0017` was added).

- [ ] **Step 6: Document** the table and the column in `docs/schema.md` section 1 (columns, the unique key, cascade, "not clocked", retention 24 h, `tasksSeenAt` clocked and phone-writable).

- [ ] **Step 7: Run** `swift test --filter WorkspaceStorageTests && swift test --filter HubSyncTests`. Expected: PASS.

- [ ] **Step 8: Commit.** `git commit -m "feat(storage): the backgroundTasks table and threads.tasksSeenAt (migration 0018)"`

### Task A4: Store methods and the thread's two counts

**Files:**
- Create: `Sources/WorkspaceStorage/BackgroundTaskStore.swift`, `Tests/WorkspaceStorageTests/BackgroundTaskStoreTests.swift`
- Modify: `Sources/WorkspaceStorage/WorkspaceDatabase.swift:427-453` (`threadWithActivity`), `Tests/WorkspaceStorageTests/ActivityQueryTests.swift`

**Interfaces:**
- Produces, as an extension of `WorkspaceDatabase`:

```swift
@discardableResult public func upsertBackgroundTask(_ task: BackgroundTask) throws -> BackgroundTask
public func backgroundTask(id: String) throws -> BackgroundTask?
public func backgroundTask(threadId: String, nativeId: String) throws -> BackgroundTask?
public func backgroundTasks(threadId: String, endedSince: String) throws -> [BackgroundTask]   // open rows and rows with endedAt >= endedSince, by startedAt
public func openBackgroundTasks() throws -> [BackgroundTask]
public func openBackgroundTasks(threadId: String) throws -> [BackgroundTask]
public func deleteBackgroundTasks(endedBefore: String) throws -> [BackgroundTask]
/// Not in the sheet. nil when the row is missing or already terminal.
public func updateOpenBackgroundTask(id: String, _ mutate: @Sendable (inout BackgroundTask) -> Void) throws -> BackgroundTask?
/// Not in the sheet. One statement guarded by status IN ('running','stopping'); nil when it wrote nothing.
public func endBackgroundTask(id: String, status: String, endReason: String, endedAt: String, exitCode: Int?) throws -> BackgroundTask?
```

- [ ] **Step 1: Write the failing tests** (`BackgroundTaskStoreTests`):

```swift
@Test func upsertInsertsThenFillsOnlyMissingFields() throws
  // first: title "", stopHandle nil, details {"v":1,"command":"npm run dev"}; second, same (threadId, nativeId), new id,
  // title "npm run dev", stopHandle "p-1", details {"v":1,"command":"other","cwd":"/w"}, status "completed":
  // one row, the first id, title "npm run dev", stopHandle "p-1", command "npm run dev", cwd "/w", status "running"
@Test func upsertNeverRewritesTheTurnOrTheItem() throws        // turnId "t1" stays when the second names "t2"
@Test func endWritesOnceAndTheSecondEndIsRefused() throws      // end(failed, exited, exitCode 1) returns the row; end(completed, ...) returns nil; row is failed, exitCode 1
@Test func updateOpenRefusesATerminalRow() throws              // after end, updateOpenBackgroundTask returns nil and changes nothing
@Test func tasksOfAThreadAreItsOpenRowsAndThoseEndedSince() throws   // open, ended 1 h ago, ended 25 h ago -> the first two
@Test func openRowsAreRunningAndStopping() throws
@Test func deleteEndedBeforeReturnsWhatItDeleted() throws      // only the 25 h row; an open row with a null endedAt is kept
```

and in `ActivityQueryTests`:

```swift
@Test func runningTasksCountsRunningAndStopping() throws      // running, stopping, completed -> activity.runningTasks == 2
@Test func failedTasksCountsFailuresEndedAfterTasksSeenAt() throws
  // failed (ended 10:00), lost/vanished (11:00), lost/coordinatorRestarted (11:00), stopped (11:00):
  // tasksSeenAt nil -> 2; tasksSeenAt 10:30 -> 1; tasksSeenAt 11:00 -> 0
@Test func tasksNeverMoveTheThreadsState() throws             // a read thread with a running task: Attention.state(of:) == .quiet, openWork == 0
```

- [ ] **Step 2: Run** `swift test --filter BackgroundTaskStoreTests`. Expected: FAIL, no member `upsertBackgroundTask`.

- [ ] **Step 3: Implement the store.** `upsertBackgroundTask` is `INSERT … ON CONFLICT ("threadId", "nativeId") DO UPDATE` that sets `turnId`, `displayItemId`, `stopHandle` with `COALESCE(existing, EXCLUDED)`, `title` to the new one only when the stored one is empty, `details = EXCLUDED."details" || "backgroundTasks"."details"` (stored keys win), and `updatedAt` only when something changed; it never touches `id`, `status`, `endReason`, `startedAt` or `endedAt`. `endBackgroundTask` also sets `details.exitCode` when given, and `updatedAt`.

- [ ] **Step 4: Extend `threadWithActivity`** with one `CROSS JOIN LATERAL` over `"backgroundTasks"`: `'runningTasks'` = `count(*) FILTER (WHERE "status" IN ('running','stopping'))`, `'failedTasks'` = `count(*) FILTER (WHERE ("status" = 'failed' OR ("status" = 'lost' AND "endReason" IN ('vanished','runtimeExited'))) AND (t."tasksSeenAt" IS NULL OR "endedAt" COLLATE "C" > t."tasksSeenAt" COLLATE "C"))`.

- [ ] **Step 5: Run** `swift test --filter BackgroundTaskStoreTests && swift test --filter ActivityQueryTests`. Expected: PASS.

- [ ] **Step 6: Commit.** `git commit -m "feat(storage): background task store methods and the thread's task counts"`

### Task A5: `TerminalURLScanner`

**Files:**
- Create: `Sources/Coordinator/BackgroundTasks/TerminalURLScanner.swift`, `Tests/CoordinatorTests/TerminalURLScannerTests.swift`

**Interfaces:**
- Produces:

```swift
struct TerminalURLScanner: Sendable {
  static let limit = 64 * 1024            // UTF-8 bytes fed
  private(set) var isDone: Bool           // a match was returned, or the cap was reached
  mutating func feed(_ text: String) -> String?
  mutating func finish() -> String?       // the output ended: a match at the very end counts
}
```

- [ ] **Step 1: Write the failing tests.**

```swift
@Test func findsTheFirstLocalAddress()            // "  ➜  Local:   http://localhost:5173/\n  ➜  Network: http://127.0.0.1:5173/\n" -> "http://localhost:5173/"
@Test func takesEachLocalHost()                   // 127.0.0.1:3000, [::1]:8080/app, https://localhost -> each returned as written
@Test func rewritesAllZerosToLocalhost()          // "Listening on http://0.0.0.0:8000 \n" -> "http://localhost:8000"
@Test func ignoresOtherHosts()                    // "https://example.com/ http://192.168.1.4:3000/\n" -> nil, !isDone
@Test func stripsAnsiEscapesFirst()               // "\u{1B}[32mhttp://local\u{1B}[1mhost\u{1B}[0m:5173/\u{1B}[0m\n" -> "http://localhost:5173/"
@Test func dropsTrailingPunctuation()             // "ready at http://localhost:4000.\n" -> "http://localhost:4000"
@Test func aUrlCutByAChunkIsNotTakenShort()       // feed("http://localhost:51") == nil; feed("73/\n") == "http://localhost:5173/"
@Test func anEscapeCutByAChunkIsStillStripped()   // feed("http://localhost\u{1B}[") == nil; feed("0m:3000\n") == "http://localhost:3000"
@Test func finishTakesAMatchAtTheEnd()            // feed("http://localhost:9000") == nil; finish() == "http://localhost:9000"
@Test func stopsAfterTheFirstMatch()              // after a match isDone, and feed("http://localhost:1/\n") == nil
@Test func stopsAtTheCap()                        // 64 KiB of "x\n" then "http://localhost:1/\n" -> nil, isDone
```

- [ ] **Step 2: Run** `swift test --filter TerminalURLScannerTests`. Expected: FAIL.

- [ ] **Step 3: Implement.** The scanner keeps the text after the last newline as a carry and scans carry plus new text. Escapes removed first: CSI `\u{1B}\[[0-9;?]*[ -/]*[@-~]` and OSC `\u{1B}\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\)`; an escape with no end yet stays in the carry. The pattern: `https?://(localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\])(:[0-9]{1,5})?(/[^\s"'<>)\]]*)?`. In `feed` a match counts only when a character follows it; trailing `.`, `,`, `;`, `:` are dropped.

- [ ] **Step 4: Run.** Expected: PASS.

- [ ] **Step 5: Commit.** `git commit -m "feat(coordinator): TerminalURLScanner"`

### Task A6: `BackgroundTaskService`, the lifecycle rules

**Files:**
- Create: `Sources/Coordinator/BackgroundTasks/BackgroundTaskService.swift`, `Tests/CoordinatorTests/BackgroundTaskServiceTests.swift`
- Modify: `Sources/Coordinator/SessionService.swift` (the file-private `publishVisibleEnvelope` at the end of the file becomes internal)

**Interfaces:**
- Consumes: Task A4's store methods; `EventLog.publish`; `publishVisibleEnvelope(_:database:eventLog:)`.
- Produces:

```swift
public actor BackgroundTaskService {
  public struct Timing: Sendable, Equatable {
    public var snapshotGrace: Duration = .seconds(5)
    public var stopFallback: Duration = .seconds(30)
    public var retention: TimeInterval = 86_400
    public var sweepEvery: Duration = .seconds(3600)
    public var tailEvery: Duration = .milliseconds(500)
    public init()
  }
  public typealias Stopper = @Sendable (_ task: BackgroundTask, _ thread: ConversationThread) async throws -> Void
  public init(database: WorkspaceDatabase, eventLog: EventLog, timing: Timing = Timing())
  public func setStopper(_ stopper: Stopper?)
  public func start() async                       // closeAllAtStart(), prune(now: Date()), then the sweep loop
  public func shutdown()                          // cancels every timer and tail, drops the stopper; later calls write nothing
  @discardableResult
  public func handle(_ event: AdapterEvent, thread: ConversationThread, turnId: String?, displayItemId: String?) async -> BackgroundTask?
  public func runtimeEnded(threadId: String, deliberate: Bool) async
  public func closeAllAtStart() async
  public func prune(now: Date) async
}
```

`handle` returns the row as it is after the event, nil for a snapshot or a dropped event. Every row change publishes `background_task.changed` through `publishVisibleEnvelope` (so a deleted thread's rows publish nothing); a prune publishes `background_task.removed`.

- [ ] **Step 1: Write the failing tests.** The rig makes `WorkspaceDatabase.temporary()`, one Claude connection and thread inserted through the store, `EventLog()`, and a service with `snapshotGrace: .milliseconds(150)`. Helpers: `started(_ nativeId: String, title: String = "npm run dev")`, `ended(_ nativeId:, outcome:, reason:)`, `snapshot(_ ids: [String], reported: Bool = true)`, `changes()` (the published `background_task.changed` rows).

```swift
// Rule 1
@Test func aStartMakesARunningRow()          // runtime "claude", kind "terminal", status "running", turnId and displayItemId as passed, startedAt set, id a lowercase UUID
@Test func aSecondStartChangesOnlyMissingFields()   // title stays; a stopHandle arriving later is filled; one row; no event when nothing changed
@Test func anUpdateFillsTheOutputPathOnly()         // phase updated for an unknown nativeId makes no row
@Test func theFirstTerminalWriteWins()              // ended(completed) then ended(failed): row completed/exited; exactly one changed event carries a terminal status
@Test func anEndForAnUnknownTaskIsDropped()
@Test func aStoppedEndIsTheModelsUnlessAStopWasPending()   // ended(stopped, modelStop) -> stopped/modelStop; with stopRequestedAt set -> stopped/userStop
// Rule 2
@Test func aRowAbsentFromAReportedSnapshotIsLostAfterTheGrace()   // snapshot([]) -> still running at 50 ms; lost/vanished after 300 ms, endedAt set
@Test func anEndCancelsTheGrace()                   // snapshot([]) then ended(completed) inside the grace -> completed/exited, and still completed after the grace
@Test func aSnapshotThatListsItAgainCancelsTheGrace()   // snapshot([]) then snapshot(["b1"]) -> running after the grace
@Test func anUnreportedSnapshotClosesNothing()      // snapshot([], reported: false) -> running after the grace
@Test func aSnapshotOfOneThreadLeavesAnothersRows()
@Test func aRowStoppingWhenItVanishesIsStopped()    // stopRequestedAt set, status stopping, snapshot([]) -> stopped/userStop, never lost
// Rule 3
@Test func aDeliberateRuntimeEndStopsOpenRows()     // runtimeEnded(deliberate: true) -> stopped/runtimeStopped
@Test func aRuntimeDeathLosesOpenRows()             // runtimeEnded(deliberate: false) -> lost/runtimeExited; a terminal row is untouched
@Test func coordinatorStartLosesEveryOpenRow()      // closeAllAtStart() -> lost/coordinatorRestarted, across two threads
// Rule 6
@Test func pruneDeletesRowsEndedMoreThanADayAgo()   // ended 25 h ago deleted and a background_task.removed {id, threadId} published; 23 h ago and open rows kept
@Test func aPrunedRowLeavesATombstone()             // db.changes has op "delete" for the row
// Deleted threads
@Test func aDeletedThreadsRowsStillEndButPublishNothing()
```

- [ ] **Step 2: Run** `swift test --filter BackgroundTaskServiceTests`. Expected: FAIL, type not found.

- [ ] **Step 3: Implement.** `handle` switches on the event kind. A `started` report builds a `BackgroundTask` (`runtime` from the thread's connection kind, `details` the report's with `"v": 1` ensured) and calls `upsertBackgroundTask`; a `started` for a row that is already terminal changes nothing. An `ended` report calls `endBackgroundTask` with the report's `outcome` and `endReason` (default `exited`; `details.exitCode` when present), except that a row with `stopRequestedAt` ends `stopped` with the pending reason whatever the outcome says. A snapshot arms one grace timer per absent open row of that thread (keyed by row id, cancelled by an end, by a later snapshot naming the row, and by `shutdown`); when it fires the row is read again and ended `lost`/`vanished`, or `stopped` with its pending reason when it is `stopping`. Pending stop reasons are kept in memory by row id, default `userStop`. Timestamps are `Timestamp.now()`.

- [ ] **Step 4: Run.** Expected: PASS.

- [ ] **Step 5: Commit.** `git commit -m "feat(coordinator): BackgroundTaskService lifecycle rules"`

### Task A7: Stop as a request, and output for the URL

**Files:**
- Create: `Sources/Coordinator/BackgroundTasks/BackgroundTaskOutput.swift`
- Modify: `Sources/Coordinator/BackgroundTasks/BackgroundTaskService.swift`, `Tests/CoordinatorTests/BackgroundTaskServiceTests.swift`

**Interfaces:**
- Consumes: `TerminalURLScanner` (Task A5), `BackgroundTaskStop.Params` and `.Result` are added in Task A9; here the service takes plain arguments.
- Produces, on `BackgroundTaskService`:

```swift
public func stop(taskId: String) async throws -> [BackgroundTask]                 // [the row after the request]
public func stopAll(threadId: String, reason: String) async -> [BackgroundTask]   // reason "userStop" or "threadDeleted"; the thread's rows after the requests
public func feedOutput(taskId: String, text: String) async                       // output the transcript already holds
```

Output handling lives in `BackgroundTaskOutput.swift` as an extension: one `TerminalURLScanner` per open row with no `details.url`; a report's `outputDelta` and `feedOutput` feed it; a report's `outputPath` starts one tail task per row that reads the file from offset 0 every `timing.tailEvery`.

- [ ] **Step 1: Write the failing tests.** The rig's stopper records its calls and can be told to throw or to hang.

```swift
// Rule 4
@Test func stopMarksTheRowStoppingAndCallsTheAdapter()   // returns [row] with status stopping and stopRequestedAt set; one stopper call with nativeId "b1"
@Test func theRuntimesEndAfterAStopIsAUserStop()         // ended(failed, exited, exitCode -1) -> stopped/userStop
@Test func stoppingATerminalRowChangesNothing()          // returns [row], no stopper call, no event
@Test func stoppingAnUnknownTaskIsNotFound()             // throws code .notFound
@Test func stoppingATaskOfADeletedThreadIsNotFound()
@Test func aSecondStopWhileStoppingCallsNothing()        // two stops (one awaited inside the other's adapter call): one stopper call, both return the stopping row
@Test func aStopTheAdapterRefusesGoesBackToRunningAtOnce()   // stopper throws cancellationUnconfirmed: stop rethrows it; row running, stopRequestedAt nil
@Test func aStopStillListedAfterTheFallbackGoesBackToRunning()
  // stopFallback 200 ms, no end: row running, stopRequestedAt nil, and one adapter.error for the thread with
  // errorCode "cancellation_unconfirmed", payload["backgroundTaskId"] == row.id, message "npm run dev did not stop."
@Test func theFallbackDoesNothingOnceTheRowEnded()
@Test func stopAllStopsEachOpenRowWithItsReason()        // two open, one ended; reason "threadDeleted": two stopper calls; their ends are stopped/threadDeleted
@Test func stopAllKeepsGoingWhenOneStopFails()           // first stopper call throws: second row still stopping; no throw
@Test func shutdownCancelsEveryTimer()                   // stop, snapshot([]) and a tail pending; shutdown(); after 400 ms the row is unchanged and the stopper is gone
// URL detection
@Test func anOutputDeltaWithAnAddressSetsTheUrlOnce()    // updated(outputDelta: "Local: http://0.0.0.0:5173/\n") -> details.url "http://localhost:5173/"; a later delta with another address changes nothing
@Test func aTailStartsAtTheBeginningOfTheFile()          // the file already holds the address when the report with outputPath arrives -> url set
@Test func aTailFollowsAFileThatGrows()                  // address appended 200 ms later -> url set
@Test func aMissingOutputFileChangesNothing()            // no error event, row unchanged, the tail ends when the task ends
@Test func aTailStopsAtTheCap()                          // 70 KiB without an address, then an address: url stays nil
@Test func outputAfterTheEndIsIgnored()
@Test func feedOutputScansWhatTheTranscriptHolds()
```

- [ ] **Step 2: Run.** Expected: FAIL, no member `stop`.

- [ ] **Step 3: Implement.** `stop` reads the row (`notFound` when missing or its thread has `userDeletedAt`), returns it unchanged when terminal or already `stopping`, else writes `stopping` and `stopRequestedAt` with `updateOpenBackgroundTask`, publishes, arms the fallback timer, and calls the stopper. A throwing stopper reverts the row (`running`, `stopRequestedAt` nil), cancels the timer and rethrows. The fallback reverts the same way and publishes the `adapter.error` named in the test through `publishVisibleEnvelope`. `stopAll` does the same per open row with its `reason` as the pending reason, catching each error into an `adapter.error`. The tail reads with `FileHandle(forReadingAtPath:)`, never throws out of its task, and ends at a match, at `isDone`, or when the row is no longer open (then `finish()` is called once).

- [ ] **Step 4: Run** `swift test --filter BackgroundTaskServiceTests`. Expected: PASS.

- [ ] **Step 5: Commit.** `git commit -m "feat(coordinator): background task Stop and URL detection"`

### Task A8: Wiring into the session service, the scope and thread deletion

**Files:**
- Create: `Sources/Coordinator/SessionService+BackgroundTasks.swift`, `Tests/CoordinatorTests/BackgroundTaskProjectionTests.swift`
- Modify: `Sources/Coordinator/SessionService.swift` (`Context` 14-52, `start()` 114-164, `shutdown()` 170-187, `readResult` 527-532, `threadUpdate` 634-657, `environment(_:)` switch at 1476, `environmentItem` 1863-1911, `environmentConnectionChanged` 1913-1980), `ThreadDeleteService.swift` (`stopTurn` 38, beside `stopOpenWork(of:connection:)` 77-92), `Accounts/AccountScope.swift` (`Context`, `open` 201-251, `close` 265-286), `Coordinator.swift` (`CoordinatorOptions`), `Tests/CoordinatorTests/SessionTests.swift` (`Harness.start`)

**Interfaces:**
- Consumes: Tasks A2, A4, A6, A7.
- Produces:
  - `SessionService.Context.backgroundTasks: BackgroundTaskService?` (init default nil).
  - `AccountScope.backgroundTasks: BackgroundTaskService`; `AccountScope.Context.backgroundTaskTiming` and `CoordinatorOptions.backgroundTaskTiming: BackgroundTaskService.Timing` (default `Timing()`); `Harness.start(…, backgroundTaskTiming:)`.
  - `extension SessionService { func projectBackgroundTask(_ raw: AdapterEvent, thread: ConversationThread) async throws; func stopBackgroundTask(_ task: BackgroundTask, thread: ConversationThread) async throws }`.
  - A display item that launched a task carries `payload["backgroundTaskId"]` (the row's id), status `completed`, `endedAt`, and no `background` key.

- [ ] **Step 1: Write the failing tests** (`BackgroundTaskProjectionTests`, on `injecting()` from `RuntimeTurnTests.swift`, with a Claude or Codex fake connection and `backgroundTaskTiming` in milliseconds):

```swift
@Test func aReportedTaskMakesARowOfItsThreadTurnAndStep()
  // tool.started for item "call-1" in turn T, then reported(started, nativeId "b1", nativeItemId "call-1"):
  // thread.read.backgroundTasks == [row]; row.turnId == T's id; row.displayItemId == the item's id
@Test func theLaunchingStepClosesWithTheTasksId()
  // the item: status "completed", endedAt set, backgroundTaskId == row.id, no "background" key; one tool.completed published for it
@Test func aLaterWriteOfTheStepKeepsTheTasksId()        // a tool.completed for "call-1" with a new payload: backgroundTaskId still there
@Test func aReconcileKeepsTheTasksId()                  // thread.reconcile on the fake runtime: the live row still carries backgroundTaskId
@Test func theTurnIsNeverTheOneActiveLater()            // the end arrives during turn T2: row.turnId is still T
@Test func neitherAdapterKindReachesAClient()           // no published event has kind background_task.reported or .snapshot; background_task.changed has
@Test func aRunningTaskIsNotOpenWork()                  // turn.openWork == 0, thread.activity.runningTasks == 1, state finished
@Test func outputPrintedBeforeDiscoveryIsScanned()      // tool.output_delta "http://localhost:5173/\n" for "call-1", then the report: row.url == "http://localhost:5173/"
@Test func aThreadsRuntimeExitLosesItsTasks()           // connection.changed disconnected with the native thread id: lost/runtimeExited
@Test func aConnectionThatDropsLosesEveryThreadsTasks() // connection-wide disconnect, two threads
@Test func startUpLosesTasksLeftRunning()               // stop the harness with an open row; start again on the same paths: lost/coordinatorRestarted
@Test func aCleanShutdownStopsTasks()                   // h.stop() with an open row; reopen the database: stopped/runtimeStopped
@Test func deletingAThreadStopsItsTasks()               // thread delete: the adapter's stopBackgroundTask is called once; the end is stopped/threadDeleted; no adapter.error published
@Test func archivingAThreadLeavesItsTasks()
@Test func threadReadGivesOpenRowsAndThoseEndedInADay() // an end 25 h old (written through the store) is left out
@Test func tasksSeenAtIsSetAndNeverMovesBack()          // thread.update tasksSeenAt 11:00 then 10:00: stored 11:00; activity.failedTasks follows
```

- [ ] **Step 2: Run** `swift test --filter BackgroundTaskProjectionTests`. Expected: FAIL.

- [ ] **Step 3: Build the scope.** In `AccountScope.open`: make the service before `SessionService`, pass it in `SessionService.Context`, then `await backgroundTasks.setStopper { [sessions] task, thread in try await sessions.stopBackgroundTask(task, thread: thread) }` and `await backgroundTasks.start()` before `sessions.start()`. In `close`: `await backgroundTasks.shutdown()` after `sessions.shutdown()`.

- [ ] **Step 4: Project the two kinds.** In `environment(_:)` add `case .backgroundTaskReported, .backgroundTaskSnapshot:` which calls `projectBackgroundTask` and returns, so neither kind is published. `projectBackgroundTask` finds the display item by the report's `nativeItemId` (`db.displayItem(threadId:nativeItemId:)`), takes the row's turn from that item, else from `db.turn(threadId:nativeTurnId:)` of the report's `nativeTurnId`, never from the active turn, and calls `handle`. For a `started` report that returned a row with that item: flush the item's live output (`flushLiveOutput`), stamp the item with `updateDisplayItem` (set `backgroundTaskId`, remove `background`, and when its status is `inProgress` set `completed` and `endedAt`), publish it as `tool.completed`, and call `feedOutput(taskId:text:)` with the item's `aggregatedOutput` when it has one.

- [ ] **Step 5: Keep the id.** In `environmentItem`, before the upsert of a tool item: when the stored item of that native id has `backgroundTaskId` and the new payload has none, carry it into the new payload.

- [ ] **Step 6: Runtime exits.** In `environmentConnectionChanged`: the per-thread branch calls `runtimeEnded(threadId:deliberate: false)` beside `closeOpenWorkLoggingFailure`; the connection-wide branch does so for every thread of that connection in `db.openBackgroundTasks()`. In `shutdown()`: after the adapters are disposed, `runtimeEnded(threadId:deliberate: true)` for every thread in `db.openBackgroundTasks()`.

- [ ] **Step 7: Read, update, delete.** `readResult` adds `backgroundTasks: db.backgroundTasks(threadId:endedSince:)` with `endedSince` 24 hours before now. `threadUpdate` writes `tasksSeenAt` only when it is greater (bytewise) than the stored value. `stopTurn(of:connection:)` calls `await context.backgroundTasks?.stopAll(threadId: thread.id, reason: "threadDeleted")` before `stopOpenWork(of:connection:)`. `stopBackgroundTask(_:thread:)` resolves the connection and adapter as `threadContext` does but without refusing a deleted thread, and calls `adapter.stopBackgroundTask(ref, nativeId: task.nativeId, stopHandle: task.stopHandle)`.

- [ ] **Step 8: Run** `swift test --filter BackgroundTaskProjectionTests && swift test --filter CoordinatorTests`. Expected: PASS.

- [ ] **Step 9: Commit.** `git commit -m "feat(coordinator): tasks projected, read, and ended with their runtime and thread"`

### Task A9: `backgroundTask.stop`: command, router, relay, CLI

**Files:**
- Modify: `Sources/WorkspaceProtocol/Commands.swift` (`Method` 5-84, `isMutation` 85-108, the command beside `TurnInterrupt` 528), `Sources/Coordinator/Router.swift` (`needsAccount` 85-104, the dispatch beside `.turnInterrupt` 305), `Sources/Coordinator/HubSync/RelayExecutor.swift` (`init` 47-56, `run` 171-199), `Sources/Coordinator/Accounts/AccountScope.swift` (the `RelayExecutor` construction), `Sources/WorkspaceSync/RelayWire.swift:5-14` (only if the case is not there yet), `Sources/Coordinator/BackgroundTasks/BackgroundTaskService.swift`, `Sources/AgentWorkspaceCLI/ConversationCommands.swift`, `Sources/AgentWorkspaceCLI/Main.swift`
- Test: `Tests/WorkspaceProtocolTests/ConversationCommandTests.swift`, `Tests/CoordinatorTests/BackgroundTaskProjectionTests.swift`, `Tests/CoordinatorTests/RelayExecutorTests.swift`

**Interfaces:**
- Produces: `Method.backgroundTaskStop = "backgroundTask.stop"`, `BackgroundTaskStop` (sheet); `BackgroundTaskService.stop(_ params: BackgroundTaskStop.Params) async throws -> BackgroundTaskStop.Result`; `RelayExecutor.init(sessions:environments:backgroundTasks:database:diagnostics:gate:)`; CLI `agent-workspace task stop <task-id>` and `agent-workspace task stop --thread <thread-id> --all`.

- [ ] **Step 1: Write the failing tests.**

```swift
// ConversationCommandTests
@Test func backgroundTaskStopIsAMutationNamedAsTheSheetSays()   // Method.backgroundTaskStop.rawValue == "backgroundTask.stop", isMutation, Router.needsAccount
@Test func backgroundTaskStopParamsDecodeEitherForm()           // {"taskId":"x"} and {"threadId":"t","all":true}
// BackgroundTaskProjectionTests
@Test func stopOverTheSocketReturnsTheStoppingRow()             // result.tasks == [row], status stopping; the fake adapter saw one stop
@Test func stopAllOverTheSocketReturnsTheThreadsRows()
@Test func stopWithNeitherFormIsRefused()                       // {} and {"threadId":"t"} throw protocol_invalid
@Test func stopWhileSignedOutIsSignedOut()
// RelayExecutorTests
@Test func aRelayedTaskStopRunsTheSameStop()                    // execute(method: .backgroundTaskStop, params {"taskId"}) replies with tasks; row stopping
@Test func aRelayedStopOfAnUnknownTaskKeepsItsCode()            // reply error code not_found
```

- [ ] **Step 2: Run.** Expected: FAIL to compile.

- [ ] **Step 3: Implement.** `stop(_ params:)`: `taskId` → `stop(taskId:)`; else `threadId` with `all == true` → `stopAll(threadId:reason: "userStop")` (thread missing or deleted: `notFound`); else `WorkspaceError(.protocolInvalid, "backgroundTask.stop needs taskId, or threadId with all: true.")`. The router and `RelayExecutor.run` both call it. `RelayExecutor.run` is exhaustive over `RelayMethod`: the sync-path plan left the case throwing `unsupportedCapability` ("Stopping a background task from another device arrives with background tasks on the Mac."); replace that body and its test `RelayExecutorTests` expectation. The CLI command prints one line per row (`<id> <status> <title>`) or the JSON result with `--json`, following `TurnCommand.Interrupt`.

- [ ] **Step 4: Run** `swift build && swift test --filter ConversationCommandTests && swift test --filter RelayExecutorTests && swift test --filter BackgroundTaskProjectionTests`. Expected: PASS.

- [ ] **Step 5: Commit.** `git commit -m "feat: backgroundTask.stop over the socket, the relay and the CLI"`

### Task A10: The Claude tracker reports tasks, and the launching step closes

This is where D-295's open step is undone and its tracking is kept.

**Files:**
- Create: `Sources/ClaudeAdapter/ClaudeBackgroundTasks.swift`, `Tests/ClaudeAdapterTests/ClaudeBackgroundTaskTests.swift`, `Tests/ClaudeAdapterTests/Fixtures/background-shell-under-agent.jsonl` and `background-shell-ambient.jsonl` (hand-made from `background-shell-wake.jsonl`: the first with the Bash call under an Agent call and `owned_by_subagent: true`, the second with `ambient: true` and `skip_transcript: true` on `task_started`)
- Modify: `Sources/ClaudeAdapter/ClaudeEvents.swift` (after #302: `backgroundTaskTypes`, `isBackgroundShell`, `openShellTasks`, `taskStarted`, `taskNotification`, `backgroundTasksChanged`, the `task_*` dispatch in `translate` around 436-442, `toolItem` 365-381, the launch-note branch of `toolResults` around 647-656), `Tests/ClaudeAdapterTests/ClaudeOpenAgentTests.swift`, `ClaudeTurnOwnerTests.swift`

**Interfaces:**
- Consumes: `AdapterEvent.backgroundTaskReported`, `.backgroundTaskSnapshot`, `BackgroundTaskReport` (Task A2); Task A1's `outputPathField` and `monitorSignal`.
- Produces, on `ClaudeTurnTracker`:

```swift
/// The session's own background shells reported and not ended, by task id, in report order.
public var openShellTaskIds: [String] { get }
/// The process is being stopped on purpose: an `ended` report (outcome "stopped", endReason "runtimeStopped") for each open shell.
public mutating func endShellTasks(endReason: String) -> [AdapterEvent]
```

`openShellTasks` (from #302) is removed; `task(ofCall:)` stays. A report's `nativeId` is the `task_id`, `nativeItemId` the `tool_use_id`, `nativeTurnId` `toolTurns[call]`, `title` the Bash call's `command` (else the task's `description`), `details` `{"v": 1, "command", "cwd": nil, "monitor", "backgroundedBy"}`.

- [ ] **Step 1: Write the failing tests** (`ClaudeBackgroundTaskTests`, using `replayed(_:through:)` and `run.byLine` from `ClaudeOpenAgentTests.swift`):

```swift
@Test func aBackgroundShellIsReportedAtItsTaskStart()
  // background-shell-wake line 9: one report, phase started, nativeId "bc5319n5a", nativeItemId "toolu_01JgSNVtZKkDfzPyKJSA6v6V",
  // title "sleep 8; echo done", details.command the same, details.monitor false, details.backgroundedBy "model", nativeTurnId the sent turn
@Test func theLaunchNoteClosesTheStepAndNamesTheOutputFile()
  // line 10: a tool.completed for the call with status "completed" and no "background" key,
  // and a report phase updated with outputPath "/work/tasks/tasks/bc5319n5a.output"
@Test func theStepIsNoLongerOpenWork()                // through line 18: openAgentIds == [] and openShellTaskIds == ["bc5319n5a"]
@Test func eachTaskListIsASnapshot()                  // line 8: snapshot nativeIds ["bc5319n5a"], reported true; line 19: nativeIds [], reported true
@Test func theTaskEndsOnceAtItsFirstEndFrame()        // line 20 (task_updated completed): report ended, outcome "completed", endReason "exited"; line 21 adds no report; openShellTaskIds == []
@Test func aNotificationMapsEachStatus()              // completed -> completed/exited; failed -> failed/exited; stopped -> stopped/modelStop;
                                                      // stopped with reason "worker_restart" -> lost/runtimeExited; patch.status "killed" -> stopped/modelStop
@Test func theEndIsNotHeldForTheWakeUp()              // the ended report is emitted with no turn running (line 20), unlike an agent's close
@Test func theWakeUpIsStillARuntimeTurn()             // line 24: turn.acknowledged with origin "runtime"
@Test func aShellBackgroundedLaterIsReportedAtItsPatch()   // background-shell-timeout: no report at task_started; one started report at the task_updated patch;
                                                           // the result with timedOutAfterMs sets details.backgroundedBy "timeout" on an updated report
@Test func aLaunchNoteAloneDiscoversTheTask()         // background-shell-wake with line 9 removed: the started report comes at line 10
@Test func aMonitorWatchIsATerminalFlaggedMonitor()   // background-monitor: details.monitor == true
@Test func anAmbientTaskIsIgnored()                   // background-shell-ambient: no report; its id is not in openShellTaskIds
@Test func aShellOwnedByASubAgentIsNotARow()          // background-shell-under-agent: no report; the agent's row behaves as before
@Test func anAgentsTaskFramesStillOnlyDriveItsRow()   // subagent-background-parallel: no background_task.reported at all
@Test func aStoppedProcessEndsItsOpenShells()         // endShellTasks(endReason: "runtimeStopped"): one ended report, outcome "stopped"; a second call returns []
@Test func aBackgroundShellThatFailsToStartReportsNothing()   // line 10 with is_error true and no task_started: tool.completed "failed", no report
```

Rewrite #302's tests in `ClaudeOpenAgentTests` (`aBackgroundShellIsOpenWorkUntilItsNotification`, `aBackgroundShellThatFailsToStartClosesAtOnce`) and the shell assertions in `ClaudeTurnOwnerTests` to the new behaviour: the shell's `tool.completed` comes at its launch note with status `completed`, and no close of it follows in the wake-up.

- [ ] **Step 2: Run** `swift test --filter ClaudeBackgroundTaskTests`. Expected: FAIL.

- [ ] **Step 3: Implement.** In `ClaudeBackgroundTasks.swift` the tracker keeps `shellTasks: [String: ShellTask]` by task id (`call`, `description`, `command`, `monitor`, `reported`, `ended`, `ignored`) and an order list. Rules, each from the spec's "Claude Code" section:
  - `task_started` with `task_type == "local_bash"` records the task. It is `ignored` when `ambient` or `skip_transcript` is true, when `owned_by_subagent` is true, or when its call has a parent (`toolParents[call] != nil`). `monitor` is read by Task A1's `monitorSignal` (default: the call's tool name is `Monitor`). `is_backgrounded == true` reports it.
  - `task_updated` with `patch.is_backgrounded == true` reports a recorded, unreported task; `patch.status` of `completed`, `failed` or `killed` ends a reported one.
  - A Bash result whose `tool_use_result.backgroundTaskId` names the task reports it when unreported, then emits an `updated` report with `outputPath` (read by Task A1's `outputPathField`; default: the path after `Output is being written to: ` in the result's text, without its final full stop) and `backgroundedBy` (`timeout` when `timedOutAfterMs` is present, `owner` when `backgroundedByUser` is true, else `model`).
  - `task_notification` ends by `task_id`. An `ended` report is emitted at once, never held.
  - `background_tasks_changed` emits a snapshot of the `local_bash` ids it lists, always, beside what it already does for agents.
  - Undo of D-295: `backgroundTaskTypes` goes back to agents only for `openAgents`, `agentTasks` and `missingAgents`; `isBackgroundShell`, the `body["background"] = true` line in `toolItem`, and the shell half of the launch-note branch in `toolResults` are deleted, so a shell's launch note completes its row as any result does.

- [ ] **Step 4: Run** `swift test --filter ClaudeAdapterTests`. Expected: PASS (the adapter tests of #302's `stop_task` loop fail until Task A11; if so, run `--filter ClaudeBackgroundTaskTests`, `ClaudeOpenAgentTests` and `ClaudeTurnOwnerTests` here).

- [ ] **Step 5: Commit.** `git commit -m "feat(claude): background shells are reported as tasks and their step closes"`

### Task A11: The Claude adapter stops one task, and the turn's Stop spares shells

**Files:**
- Modify: `Sources/ClaudeAdapter/ClaudeAdapter.swift` (`stopOpenWork` 541-563 plus #302's loop, `restart` 340-360, the refusal that the no-restarts work left in `admitSend` 530), `Tests/ClaudeAdapterTests/Fixtures/fake-claude.py` (`answer_control` 201-217, the docstring), `Tests/ClaudeAdapterTests/ClaudeOpenWorkAdapterTests.swift`, `Tests/ClaudeAdapterTests/ClaudeOpenWorkLiveTests.swift`
- Create: `Tests/ClaudeAdapterTests/ClaudeBackgroundTaskAdapterTests.swift`

**Interfaces:**
- Consumes: `openShellTaskIds`, `endShellTasks(endReason:)` (Task A10).
- Produces: `ClaudeAdapter.stopBackgroundTask(_ ref: NativeSessionRef, nativeId: String, stopHandle: String?) async throws`. `fake-claude.py`: a `stop_task` control for a task id that a replayed recording started and has not ended answers success and then sends `{"type":"system","subtype":"task_notification","task_id":<id>,"tool_use_id":<its call>,"status":"stopped","output_file":"/work/tasks/tasks/<id>.output","summary":"stopped"}`; with `FAKE_CLAUDE_STOP_TASK_SILENT=1` it answers success and sends nothing; an unknown id answers success and sends nothing.

- [ ] **Step 1: Write the failing tests** (`ClaudeBackgroundTaskAdapterTests`, on the `Rig` of `ClaudeOpenWorkAdapterTests`; each replays `background-shell-wake` lines 0 to 18):

```swift
@Test func stopTaskSendsOneStopTaskAndTheNotificationEndsIt()
  // stopBackgroundTask(ref, nativeId: "bc5319n5a", stopHandle: nil): rig.controls("stop_task") has one entry with task_id "bc5319n5a";
  // a report phase ended, outcome "stopped" follows
@Test func aSuccessReplyAloneEndsNothing()                 // FAKE_CLAUDE_STOP_TASK_SILENT=1: no ended report within 500 ms, no throw
@Test func aRefusedStopTaskIsUnconfirmed()                 // FAKE_CLAUDE_REJECT_CONTROL=stop_task: throws code .cancellationUnconfirmed
@Test func stoppingWithNoProcessIsUnconfirmed()            // a ref with no live session: .cancellationUnconfirmed
@Test func theTurnsStopSendsNoStopTask()                   // stopOpenWork(ref) with only a shell open: rig.controls("interrupt") and rig.controls("stop_task") are both empty
@Test func theTurnsStopWithAnAgentAndAShellInterruptsOnly()   // one interrupt, no stop_task; the shell stays in openShellTaskIds
@Test func initializeNeverDeclaresThePerTaskStopAffordance()  // rig.controls("initialize").first?["request"]?["perTaskStopAffordance"] == nil
@Test func aRestartEndsTheShellsItKills()                  // the consented restart path (allowRestart): one ended report, outcome "stopped", endReason "runtimeStopped", before the new process starts
```

Delete #302's `stopEndsABackgroundShellWithStopTask` and `aRefusedShellStopLeavesTheShellOpen`. In `ClaudeOpenWorkLiveTests` replace `aBackgroundShellOutlivesItsTurnAndWakesClaudeCode` and `stopEndsARunningBackgroundShell` with `aBackgroundShellIsReportedOutlivesItsTurnAndEndsCompleted` (a started report in the turn, the step's `tool.completed` before `turn.finished`, an ended report `completed`, then a runtime turn) and `stopBackgroundTaskEndsARunningShell` (after `interrupt` the process still runs; after `stopBackgroundTask` an ended report `stopped` arrives and `pgrep` finds nothing).

- [ ] **Step 2: Run** `swift test --filter ClaudeBackgroundTaskAdapterTests`. Expected: FAIL.

- [ ] **Step 3: Implement.** `stopBackgroundTask`: no running session → `WorkspaceError(.cancellationUnconfirmed, "No Claude process is running for this thread.")`; else `session.control("stop_task", ["task_id": .string(nativeId)], timeout: .seconds(15))`, any error rethrown as `.cancellationUnconfirmed` ("Claude Code did not confirm the stop of a background command: …"). Nothing is closed here. `stopOpenWork` returns to its body before #302 (interrupt, then `scheduleStopWait` for the agents). `restart` emits `tracker.endShellTasks(endReason: "runtimeStopped")` beside `closeOpenAgents(status: "stopped")`. The no-restarts work's `restartRequired` read `tracker.openShellTasks.count` for `commands` and subtracted it from `openAgentIds.count` for `agents`: `commands` becomes `openShellTaskIds.count`, `agents` is `openAgentIds.count` with nothing subtracted (shells are no longer among the agents), `openWork` stays their sum, and `restartMessage` keeps its copy. Add `aRestartRefusalCountsAgentsAndShellsApart` (one agent and one shell open: `details["agents"] == 1`, `details["commands"] == 1`, `details["openWork"] == 2`). If Task A1's check 5 failed, add `CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0` to the session's environment here; `fake-claude.py` then writes that variable's value in its `FAKE_CLAUDE_LOG` start line, and a test reads `"0"` there.

- [ ] **Step 4: Run** `swift test --filter ClaudeAdapterTests`. Expected: PASS.

- [ ] **Step 5: Commit.** `git commit -m "feat(claude): stop one background task; the turn's Stop spares shells"`

### Task A12: Undo D-295's counting in the coordinator and the store

**Files:**
- Modify: `Sources/WorkspaceProtocol/Domain.swift` (`DisplayItem.isBackgroundWork`, the last extension, from #302), `Sources/WorkspaceStorage/WorkspaceDatabase.swift` (`openAgentCount` 619, `openAgentItemIds` 633), `Sources/Coordinator/SessionService.swift` (the recount trigger at 1584, `closeOpenWork` 1766), `Tests/CoordinatorTests/ClaudeRuntimeTurnTests.swift:177-193`, `Tests/CoordinatorTests/RuntimeTurnTests.swift`
- Create: `Tests/CoordinatorTests/ClaudeBackgroundTaskCoordinatorTests.swift`

**Interfaces:**
- Consumes: everything above.
- Produces: `DisplayItem.isBackgroundWork(_:)` is true only for `payload["agent"] == true`. No SQL reads `payload->>'background'`.

- [ ] **Step 1: Write the failing tests.**

```swift
// RuntimeTurnTests
@Test func aStepMarkedBackgroundIsNotOpenWork() async throws
  // tool.started with payload {"background": true, "status": "inProgress"} on a finished turn: turn.openWork stays 0;
  // closeOpenWork(threadId:reason:) leaves the item in progress
// ClaudeBackgroundTaskCoordinatorTests (fake Claude, "replay background-shell-wake")
@Test func aBackgroundShellNeverCountsAsOpenWork() async throws
  // every published turn event for the first turn has openWork 0; the thread reads finished while the row is running
@Test func theShellIsARowThatEndsCompleted() async throws
  // thread.read.backgroundTasks: one row, runtime "claude", kind "terminal", title "sleep 8; echo done", status "completed", endReason "exited";
  // its displayItemId names the Bash step, whose payload has backgroundTaskId and status "completed"
@Test func stopOnAThreadWithOnlyATaskIsRefusedAsBefore() async throws   // turn.interrupt with no turn and no open work: not_found "No turn is active on this thread."
@Test func stoppingTheTaskThroughTheCommandEndsItAsAUserStop() async throws
  // replay lines 0...18; backgroundTask.stop {taskId}: stopping, then stopped/userStop from the fake's notification
```

Rewrite `ClaudeRuntimeTurnTests` lines 177-193 (from #302): the first turn's `openWork` series is all zeros again, and the shell assertion reads the task row, not `payload.background`.

- [ ] **Step 2: Run.** Expected: `aStepMarkedBackgroundIsNotOpenWork` FAILS (openWork is 1).

- [ ] **Step 3: Implement.** `isBackgroundWork` returns `payload["agent"]?.boolValue == true` with a doc comment naming the new decision. Both SQL statements return to `"payload"->>'agent' = 'true'`.

- [ ] **Step 4: Run** `swift test --filter CoordinatorTests`. Expected: PASS.

- [ ] **Step 5: Commit.** `git commit -m "fix: a background shell is a task, not open work (amends D-295)"`

### Task A13: The dense transcript's "Running in the background" note

**Files:**
- Modify: `Sources/WorkspaceUI/DenseTranscript.swift` (`entries(items:turns:open:)` 199, `isOpenWork` from #302 around 319, `settled` 510-545, `Rows` 693-722, `StepRow` 552-603, `stepRow` 725-780), `Sources/WorkspaceUI/StepRowView.swift`, `Sources/WorkspaceUI/TranscriptView.swift:252`, `Sources/WorkspaceUI/WorkspaceModel.swift` (`ThreadDetail` 69-97, the `thread.read` load, `apply(_:)` near 2165), `Tests/WorkspaceUITests/DenseTranscriptTests.swift`, `Tests/WorkspaceUITests/` (the model test file that covers `apply`)

**Interfaces:**
- Consumes: `ThreadRead.Result.backgroundTasks`, `background_task.changed`, `background_task.removed`.
- Produces, with the names the screens plan (`2026-12-14-6-background-tasks-screens.md`, Tasks A1 and A8) uses, so that plan skips what is already here: `ThreadDetail.backgroundTasks: [BackgroundTask]` (`public var`, default `[]`, kept sorted by `(startedAt, id)`); `DenseTranscript.backgroundNote(for item: DisplayItem, tasks: [BackgroundTask]) -> String?` ("Running in the background" while the row named by `payload["backgroundTaskId"]` is in `tasks` and `isOpen`, else nil); `DenseTranscript.entries(items:turns:open:tasks: [BackgroundTask] = [])`; `StepRow.note: String?`. The panel, the merge overlay (`BackgroundTaskMerge`) and Show in Transcript stay in the screens plan.

- [ ] **Step 1: Write the failing tests.**

```swift
// DenseTranscriptTests
@Test func aLaunchingStepSaysItsTaskRunsInTheBackground()
  // item payload backgroundTaskId "a"; tasks [a running] -> "Running in the background"; [a stopping] -> the same
@Test func theNoteGoesWhenTheTaskEndsOrIsUnknown()            // [a failed] -> nil; [] -> nil; an item without the key -> nil
@Test func theStepRowCarriesTheNoteAndReadsCompleted() throws
  // entries(items:turns:open:tasks: [a running]) for a completed command with backgroundTaskId "a": mark .done,
  // note == "Running in the background", spoken == "Completed, npm run dev, Running in the background"
@Test func aStepMarkedBackgroundIsNoLongerRunning() throws    // replaces #302's anOpenBackgroundShellRuns: payload.background true, inProgress,
                                                              // turn terminal with openWork 1 (an agent elsewhere): mark .unfinished
// model tests
@Test func threadDetailTakesItsTasksFromTheRead()
@Test func aChangedTaskIsUpsertedAndARemovedOneDropped()      // background_task.changed for the open thread upserts by id; .removed drops it; another thread's event is ignored
```

- [ ] **Step 2: Run** `swift test --filter DenseTranscriptTests`. Expected: FAIL.

- [ ] **Step 3: Implement.** `isOpenWork` is renamed back to `isOpenAgent` and reads `agent` only (both uses, in `settled` and `Rows.entries`). `Rows` carries `tasks`; `stepRow` sets `note` from `backgroundNote(for:tasks:)`. `StepRowView` draws the note after the title in muted `LLAFont.caption`. `TranscriptView` passes `detail.backgroundTasks`. `WorkspaceModel` fills `ThreadDetail.backgroundTasks` from the read and from the two events; nothing else in the UI reads it here.

- [ ] **Step 4: Run** `swift test --filter WorkspaceUITests`. Expected: PASS.

- [ ] **Step 5: Commit.** `git commit -m "feat(ui): a step whose task still runs says so"`

### Task A14: `restart_required` names the running tasks

**Files:**
- Modify: `Sources/Coordinator/SessionService.swift` (`turnSend`, the `adapter.admitSend` call at 842), `Tests/CoordinatorTests/ClaudeBackgroundTaskCoordinatorTests.swift`

**Interfaces:**
- Consumes: the `restart_required` refusal and `allowRestart` of the no-restarts work (read its landed details shape first and keep every key it has); `db.openBackgroundTasks(threadId:)`.
- Produces: the refusal's `details["backgroundTasks"]`, a JSON array of the thread's open rows' titles in `startedAt` order (empty array when none), beside the keys that work set (`reason`, `restartCause`, `openWork`, `agents`, `commands`). A title is a command line and may hold a path; that work's rule that no folder path goes in `details` is amended for this key by the spec ("naming … the running background tasks' titles"), and the decision file says so.

- [ ] **Step 1: Write the failing tests.**

```swift
@Test func aRestartRefusalNamesTheRunningTasks() async throws
  // an adapter whose admitSend throws details {"reason": "restart_required"}; one open row "npm run dev":
  // the send's error has details.reason "restart_required" and details.backgroundTasks == ["npm run dev"]; no turn was made
@Test func aRestartRefusalWithNoTasksCarriesAnEmptyList() async throws
@Test func anotherRefusalIsLeftAsItIs() async throws           // details.reason "something_else": no backgroundTasks key
@Test func aConsentedRestartEndsTheRowsStopped() async throws   // fake Claude, allowRestart true on a send that needs the restart: the row ends stopped/runtimeStopped
```

- [ ] **Step 2: Run.** Expected: FAIL, key missing.

- [ ] **Step 3: Implement** a `do/catch` around `admitSend` that rethrows a `WorkspaceError` whose `details["reason"]` is `restart_required` with `backgroundTasks` merged into its details.

- [ ] **Step 4: Run** `swift test --filter ClaudeBackgroundTaskCoordinatorTests`. Expected: PASS.

- [ ] **Step 5: Commit.** `git commit -m "feat(coordinator): a restart refusal names the running background tasks"`

### Task A15: Documents and the Phase A gate

**Files:**
- Create: `docs/decisions/D-NNN-background-tasks-are-a-synced-table-and-never-open-work.md`, `docs/verification/<date>-background-tasks-on-the-mac.md`
- Modify: `docs/compatibility.md`, `docs/milestones.md` (the Steering line at 66 and a new item), `AGENTS.md` (Layout)

- [ ] **Step 1: Take the number** with `Scripts/docs-index.sh --next` when the pull request is opened, and write the decision: first line `## <date> (background tasks)`, one bullet `- **D-NNN Background tasks are rows of a synced table and never open work (amends D-295 and D-274).** …` with nested lines for: the table and its only writer; what amends D-295 (the counting and the open step are undone, the tracking kept, `isBackgroundWork` is agents only); what amends D-274 (the turn's Stop is `interrupt` alone and spares tasks; each task has its own Stop); the seven lifecycle rules with their values; a row that vanishes while `stopping` ends `stopped`, not `lost`; Claude's exit code is not read (no frame carries one); what the live checks found; what is not covered (Codex until Phase B, the phone, the panel).

- [ ] **Step 2: Update the documents.** `docs/compatibility.md`: the Claude Code 2.1.282 behaviours relied on (the five `system` task frames, `stop_task` answering success for any id, `interrupt` sparing `local_bash`, the output file, the wake-up after an end, and the answers of checks 1 to 6). `docs/milestones.md`: the new item as `implemented`, `fixture-tested`, and `live-tested` for Claude; remove "a background Bash task … is not open work" from the Steering line. `AGENTS.md` Layout: a bullet for `Sources/Coordinator/BackgroundTasks/` (the only writer of `backgroundTasks`; adapters emit `background_task.reported` and `.snapshot`; `SessionService` closes the launching step with `backgroundTaskId`), the Claude tracker's part, and "the relayed methods" as a count that is true.

- [ ] **Step 3: Run the gate.**

```bash
swift build && swift test
swift format lint --strict --recursive Sources Tests Apps Package.swift
Scripts/docs-index.sh --check
B4APP_LIVE_CLAUDE=1 swift test --filter ClaudeOpenWorkLiveTests
```

Expected: all pass. Then, with a dev coordinator (`B4APP_RUNTIME_DIR` and `B4APP_DATA_DIR` under `$TMPDIR`) joined to the beta hub: start `python3 -m http.server 8765` in the background from a Claude thread; `agent-workspace thread show <id> --json` lists one running row with `url` `http://localhost:8765`; the thread reads finished; `agent-workspace task stop <task-id>` ends it `stopped`/`userStop`; the hub's `backgroundTasks` row follows. Write what was seen in the gate record.

- [ ] **Step 4: Commit and open the pull request.** `git commit -m "docs: background tasks on the Mac (D-NNN)"`. The description ends with `🤖 Generated with [Claude Code](https://claude.com/claude-code)`.

---

# Phase B: Codex (a second pull request, after Phase A is on main)

### Task B1: Codex live checks 7 to 9

**Files:**
- Create: `Tests/CodexAdapterTests/CodexBackgroundTaskLiveTests.swift`, `docs/verification/<run date>-codex-background-terminal-live-checks.md`

**Interfaces:**
- Consumes: `CodexAppServer(options:)`, `server.request(_:_:timeout:)`, `server.inbound`, `CodexProtocol` request builders, with `model: "gpt-6.2-sol"` in `thread/start` and `turn/start`.
- Produces: the record's named answers: `childTerminalThread` (check 7), `idleUnload` (check 8), `minusOneCauses` (check 9).

- [ ] **Step 1: Write the suite** (`.enabled(if: … ["B4APP_LIVE_CODEX"] == "1")`) on a raw `CodexAppServer` rig that keeps every message with its arrival time and has `list(_ threadId:)`, `terminate(_:processId:)`, `clean(_:)` and `running(_ token:)`.

| Test | Action | Assertion | If it fails: stop and report |
|---|---|---|---|
| `check7WhereASubAgentsTerminalIsListed` | Ask for a sub-agent that starts `sleep 300 # <token>` and returns without waiting | `list` of the parent and of the child thread; exactly one of them names the terminal. Record which in `childTerminalThread`, and whether it survives the child's `completed` activity. | Listed under the parent with the parent's turn: Task B2's "owned by the main thread" filter must also exclude by item ownership. Report before Task B2. |
| `check8WhetherAnIdleThreadWithATerminalIsUnloaded` | Background `sleep 900 # <token>`, turn completes, send nothing for 150 s (past the 60 s idle unload) while the connection stays open | `running(token)` is true, `list` still names it, no `thread/closed` arrived. Record in `idleUnload`. | The thread unloads: report. The adapter then needs a keep-loaded step (the 10 s poll is the candidate; record whether a `list` every 10 s prevents it by repeating the check with the poll). |
| `check9WhichEndingsGiveMinusOne` | Five runs: `terminate`; the model ending its own terminal (ask it to stop the session it started); `clean`; closing app-server's stdin; `kill -TERM` of the process found by `pgrep` | For each: the late `item/completed`'s `status` and `exitCode`, and whether it reached the wire. Record the table in `minusOneCauses`. | Something other than a Codex-side termination gives -1 (a signal kill reads -1): report. The mapping "exit -1 with no Stop pending → `stopped`, `unknown`" in Task B3 changes for that cause. |

- [ ] **Step 2: Run** `B4APP_LIVE_CODEX=1 swift test --filter CodexBackgroundTaskLiveTests`. Expected: three passes, or a named failure handled by the table.

- [ ] **Step 3: Write the record** (Codex version, model, one row per check, the three answers).

- [ ] **Step 4: Commit.** `git commit -m "test(codex): live checks for background terminals"`

### Task B2: Discovery at `turn/completed`, confirmed by the list

**Files:**
- Create: `Sources/CodexAdapter/CodexTerminals.swift`, `Tests/CodexAdapterTests/CodexBackgroundTaskTests.swift`
- Modify: `Sources/CodexAdapter/CodexAdapter.swift` (`commandItems` 38, `handle` 107-168, `noteCommands` 583-595), `Sources/CodexAdapter/CodexAgents.swift`, `Tests/CodexAdapterTests/Fixtures/fake-codex.py` (`start_command` 161-168, the "leave" branch at 418, the docstring)

**Interfaces:**
- Produces:

```swift
struct CodexTerminalTracker: Sendable {
  struct Command: Sendable, Equatable { var threadId, turnId, command: String; var cwd, processId: String? }
  /// item/started and item/completed of a commandExecution on a main thread.
  mutating func note(_ message: RpcMessage, isAgentThread: (String) -> Bool)
  /// The commands turn `turnId` started that have not completed.
  func unfinished(turnId: String) -> [String: Command]
  /// Hand `itemId` to the table: later frames for it are the task's.
  mutating func handOver(itemId: String, processId: String)
  func isTask(_ itemId: String) -> Bool
  func tasks(threadId: String) -> [String: String]          // itemId -> processId
  mutating func ended(itemId: String)
  mutating func reset()
}
extension CodexAgentTracker { public func isAgentThread(_ threadId: String) -> Bool }   // a child, closed or open, or a foreign thread
```

`fake-codex.py`: the `leave` path keeps the terminal listed; new text keys: `leave quick` (the command completes 300 ms after `turn/completed` with `status completed`, `exitCode 0`, after one `outputDelta` `"  Local: http://localhost:5173/\n"`), `leave fail` (the same with `status failed`, `exitCode 3`), `leave gone` (the item is not in the list at `turn/completed`); `FAKE_CODEX_LIST_FAIL=1` answers `list` with `-32600 thread not found: <id>`. `terminate` of a listed process now also sends the late `item/completed` (`status failed`, `exitCode -1`, the starting turn's id). A started `commandExecution` item carries `processId`.

- [ ] **Step 1: Write the failing tests** (`makeAdapter` and `recorded(_:in:)` as in `CodexOpenWorkAdapterTests`):

```swift
@Test func aCommandStillRunningAtTurnEndIsReportedBeforeTheTurnFinishes()
  // "leave": events in order: background_task.reported(started), background_task.snapshot, turn.finished.
  // report: nativeId == nativeItemId == "exec-<turn>", stopHandle "p-<turn>", nativeTurnId the turn, title "npm run dev",
  // details {"v":1,"command":"npm run dev","cwd":"/tmp","monitor":false,"backgroundedBy":"model"}
@Test func theListIsAskedOnceAtTurnEnd()                  // one thread/backgroundTerminals/list recorded, with the thread's id
@Test func anItemTheListDoesNotConfirmIsNotReported()     // "leave gone": no report; turn.finished still arrives
@Test func aFailedListReportsNothingAndAnUnreportedSnapshot()   // FAKE_CODEX_LIST_FAIL=1: no report; a snapshot with reported false; turn.finished arrives
@Test func aCommandThatFinishedInItsTurnIsNotATask()      // an ordinary command turn: no list request, no report
@Test func anInterruptedTurnsCommandsAreNotHandedOver()   // "background" then interrupt: no report; terminate is sent for the turn's command, as D-267
@Test func aSubAgentsTerminalIsLeftAlone()                // a command item on a child thread, still running at the parent's turn end: no report
```

- [ ] **Step 2: Run** `swift test --filter CodexBackgroundTaskTests`. Expected: FAIL.

- [ ] **Step 3: Implement.** `noteCommands` feeds `CodexTerminalTracker.note` (it keeps `commandItems` for `interrupt`). In `handle`, when the message is `turn/completed` of a main thread whose `turn.status` is not `interrupted` and `unfinished(turnId:)` is not empty: await `thread/backgroundTerminals/list` (timeout 5 s) before yielding the turn's events; for each unfinished item the list names, `handOver` and yield a `started` report whose `title` and `details.command` are the list entry's unwrapped `command`; then yield the snapshot (`reported: true` with the listed item ids, or `reported: false` when the request failed); then the events of `agents.process`. Responses do not travel on `server.inbound`, so awaiting here only holds later events back.

- [ ] **Step 4: Run** `swift test --filter CodexAdapterTests`. Expected: PASS.

- [ ] **Step 5: Commit.** `git commit -m "feat(codex): a command that outlives its turn is reported as a task"`

### Task B3: The late completion and late output

**Files:**
- Modify: `Sources/CodexAdapter/CodexTerminals.swift`, `Sources/CodexAdapter/CodexAdapter.swift` (`handle`), `Tests/CodexAdapterTests/CodexBackgroundTaskTests.swift`

**Interfaces:**
- Produces: `static func CodexTerminalTracker.outcome(status: String?, exitCode: Int?) -> (outcome: String, endReason: String, exitCode: Int?)`.

- [ ] **Step 1: Write the failing tests.**

```swift
@Test func theOutcomeOfALateCompletion()
  // ("completed", 0) -> ("completed", "exited", 0); ("failed", 3) -> ("failed", "exited", 3); ("completed", 255) -> ("failed", "exited", 255);
  // ("failed", -1) -> ("stopped", "unknown", nil); ("failed", nil) -> ("stopped", "unknown", nil); ("completed", nil) -> ("completed", "exited", nil)
@Test func aLateCompletionEndsTheTaskAndIsNotAToolEvent()
  // "leave quick": an ended report (completed, exited, details.exitCode 0) and no tool.completed for the item after turn.finished
@Test func aFailedLateCompletionCarriesItsExitCode()      // "leave fail": failed/exited, details.exitCode 3
@Test func lateOutputFeedsTheTaskAndIsNotStored()         // "leave quick": an updated report with outputDelta "  Local: http://localhost:5173/\n"; no tool.output_delta for the item after turn.finished
@Test func outputDuringTheTurnIsStillAToolOutputDelta()   // before turn/completed the delta is tool.output_delta, as today
```

and in `Tests/CoordinatorTests/` a new `CodexBackgroundTaskCoordinatorTests.swift`:

```swift
@Test func aCodexTerminalIsARowWithItsUrl() async throws
  // fake Codex "leave quick": thread.read.backgroundTasks has one row, runtime "codex", stopHandle "p-<turn>", url "http://localhost:5173/",
  // status "completed", exitCode 0; its step: status "completed", backgroundTaskId set, never drawn "Unfinished"; the thread reads finished; openWork 0
@Test func exitMinusOneWithNoStopPendingIsStoppedAndNotAFailure() async throws   // activity.failedTasks == 0
```

- [ ] **Step 2: Run.** Expected: FAIL.

- [ ] **Step 3: Implement.** In `handle`, before `agents.process`: an `item/completed` or an `item/commandExecution/outputDelta` whose item `isTask` is turned into an `ended` report (`outcome` from the mapping, `details: {"exitCode": n}` when there is one) or an `updated` report with `outputDelta`, and is not passed to `agents.process`. Adjust the mapping if Task B1's `minusOneCauses` named another cause.

- [ ] **Step 4: Run** `swift test --filter CodexBackgroundTask`. Expected: PASS.

- [ ] **Step 5: Commit.** `git commit -m "feat(codex): a task ends at its late completion; late output feeds its URL"`

### Task B4: Membership by polling

**Files:**
- Modify: `Sources/CodexAdapter/CodexAdapter.swift` (`ensureLoaded` 315-350, `handle`'s `.exited` branch 153-167, `dispose` 674-678), `Tests/CodexAdapterTests/CodexBackgroundTaskTests.swift`, `Tests/CodexAdapterTests/Fixtures/fake-codex.py`

**Interfaces:**
- Produces: `CodexAdapter.terminalPoll: Duration` (default `.seconds(10)`), `func setTerminalPoll(_:)` for tests (as `ClaudeAdapter.setStopWait`), and `private func pollTerminals(threadId: String) async`. `fake-codex.py`: `FAKE_CODEX_TERMINAL_DIES=<seconds>` drops a left terminal from the list after that long without sending `item/completed`.

- [ ] **Step 1: Write the failing tests.**

```swift
@Test func theListIsPolledWhileATaskIsOpen()              // poll 100 ms, "leave": at least three snapshots with nativeIds ["exec-<turn>"], reported true, within 500 ms
@Test func pollingStopsWhenTheLastTaskEnds()              // "leave quick": no list request after the ended report (count unchanged over 400 ms)
@Test func aTerminalThatVanishesIsReportedAbsent()        // FAKE_CODEX_TERMINAL_DIES=0.2: a snapshot with nativeIds [] and reported true; no ended report
@Test func aPollThatFailsIsAnUnreportedSnapshot()         // list answers -32600 thread not found: snapshot reported false
@Test func aResumeListsOnce()                             // a fresh adapter loading an existing thread (loadSession): one list request and one snapshot after thread/resume
@Test func anAppServerExitStopsThePoll()
```

and in `CodexBackgroundTaskCoordinatorTests`:

```swift
@Test func aVanishedTerminalEndsLostAfterTheGrace() async throws   // FAKE_CODEX_TERMINAL_DIES, grace 150 ms: lost/vanished; activity.failedTasks == 1
@Test func anAppServerDeathLosesTheRows() async throws             // kill the fake by its pidfile: lost/runtimeExited
```

- [ ] **Step 2: Run.** Expected: FAIL.

- [ ] **Step 3: Implement.** One poll task per thread, started at the first `handOver` for that thread and after a `thread/resume` that `ensureLoaded` performed; it lists every `terminalPoll`, yields the snapshot, and ends when the thread has no task left, at `.exited`, and at `dispose`. A request error yields `reported: false`. An item the list names that is neither a task nor an unfinished command is ignored.

- [ ] **Step 4: Run** `swift test --filter CodexBackgroundTask`. Expected: PASS.

- [ ] **Step 5: Commit.** `git commit -m "feat(codex): a task's membership is polled from the list"`

### Task B5: Stop, with or without an active turn

**Files:**
- Modify: `Sources/CodexAdapter/CodexAdapter.swift` (beside `stopOpenWork` 558 and `endCommands` 601-615), `Tests/CodexAdapterTests/CodexBackgroundTaskTests.swift`, `Tests/CoordinatorTests/CodexBackgroundTaskCoordinatorTests.swift`

**Interfaces:**
- Produces: `CodexAdapter.stopBackgroundTask(_ ref: NativeSessionRef, nativeId: String, stopHandle: String?) async throws`. `fake-codex.py`: `FAKE_CODEX_TERMINATE_FALSE=1` answers `{"terminated": false}`, drops the terminal from the list and sends no completion.

- [ ] **Step 1: Write the failing tests.**

```swift
@Test func stopListsThenTerminatesByProcessId()           // requests in order: list, terminate {threadId, processId "p-<turn>"}; then an ended report (stopped, unknown) from the late completion
@Test func stopOfATerminalAlreadyGoneSendsNoTerminate()   // FAKE_CODEX_TERMINAL_DIES=0: list, a snapshot without it, no terminate, no throw
@Test func terminatedFalseReportsASnapshotAtOnce()        // FAKE_CODEX_TERMINATE_FALSE=1: a snapshot with nativeIds [] directly after the terminate
@Test func stopWithoutAHandleIsUnconfirmed()              // stopHandle nil: .cancellationUnconfirmed, no request
@Test func aRefusedTerminateIsUnconfirmed()               // an error answer: .cancellationUnconfirmed
@Test func interruptingALaterTurnLeavesAHandedOverTerminal()   // "leave", then a "hang" turn interrupted: no terminate names the first turn's process
```

```swift
// CodexBackgroundTaskCoordinatorTests
@Test func stopWorksWithNoActiveTurn() async throws
  // "leave"; the turn is terminal; backgroundTask.stop {taskId}: stopping, then stopped/userStop (the completion says failed, -1); turn.interrupt on the same thread is still refused not_found
@Test func stopAllEndsEveryTerminalOfTheThread() async throws
@Test func deletingACodexThreadTerminatesItsTerminals() async throws   // stopped/threadDeleted
```

- [ ] **Step 2: Run.** Expected: FAIL, default `stopBackgroundTask` throws unsupported.

- [ ] **Step 3: Implement.** `ensureStarted`, `ensureLoaded`, then the list (its snapshot is yielded); when the list does not name `nativeId`, return; else `thread/backgroundTerminals/terminate`; `terminated == false` → list again and yield that snapshot. Every request error is rethrown as `.cancellationUnconfirmed` ("Codex did not confirm the stop of a background command: …").

- [ ] **Step 4: Run** `swift test --filter CodexBackgroundTask`. Expected: PASS.

- [ ] **Step 5: Commit.** `git commit -m "feat(codex): stop one background terminal, with or without a turn"`

### Task B6: A clean exit, and the Phase B gate

**Files:**
- Modify: `Sources/CodexAdapter/CodexAppServer.swift` (`close()` 177-198), `Sources/CodexAdapter/CodexAdapter.swift` (`dispose` 674-678), `Sources/Coordinator/SessionService.swift` (`shutdown()`), `Tests/CodexAdapterTests/CodexAppServerTests.swift`, `Tests/CoordinatorTests/CodexBackgroundTaskCoordinatorTests.swift`, `Tests/CodexAdapterTests/Fixtures/fake-codex.py`
- Create: `docs/decisions/D-NNN-a-codex-background-terminal-is-a-background-task.md`, `docs/verification/<date>-codex-background-tasks-on-the-mac.md`
- Modify: `docs/compatibility.md`, `docs/milestones.md`, `AGENTS.md`

**Interfaces:**
- Produces: `CodexAppServer.close(grace: Duration = .seconds(2)) async -> Bool` (true when the process exited by itself after its stdin closed; `@discardableResult`); `CodexAdapter.forcedExitWithTasks: Bool` (true once `dispose` had to terminate app-server while a task was open); `CodexAdapter.shutdownGrace = Duration.seconds(10)`. `fake-codex.py`: `FAKE_CODEX_IGNORE_EOF=1` keeps running after its stdin closes.

- [ ] **Step 1: Write the failing tests.**

```swift
// CodexAppServerTests
@Test func closeSaysWhetherTheProcessLeftByItself()       // the fake: true; FAKE_CODEX_IGNORE_EOF=1 with grace 300 ms: false, and the process is gone afterwards
// CodexBackgroundTaskCoordinatorTests
@Test func aCleanShutdownStopsCodexTasks() async throws   // open row, h.stop(): stopped/runtimeStopped
@Test func aForcedShutdownLosesCodexTasks() async throws  // FAKE_CODEX_IGNORE_EOF=1 and a short grace: lost/runtimeExited
@Test func disposeWaitsLongerOnlyWhileATaskIsOpen()       // with no task the grace is 2 s (the close returns within it against a fake that exits at once)
```

- [ ] **Step 2: Run.** Expected: FAIL.

- [ ] **Step 3: Implement.** `dispose` closes with `shutdownGrace` when a task is open, else the default, and sets `forcedExitWithTasks` when `close` returned false with a task open. `SessionService.shutdown()` (after disposing, from Task A8): threads of a connection whose adapter is a `CodexAdapter` with `forcedExitWithTasks` get `runtimeEnded(threadId:deliberate: false)`; every other thread `deliberate: true`. If Task B1's check 8 found that an idle thread unloads, the keep-loaded step it named goes here with its own test.

- [ ] **Step 4: Run** `swift test --filter CodexAdapterTests && swift test --filter CoordinatorTests`. Expected: PASS.

- [ ] **Step 5: Documents.** The decision (number from `Scripts/docs-index.sh --next`): discovery by ordering confirmed by the list; a late completion's mapping, exit -1 included; the 10 s poll and when else the list is asked; terminate by `processId`; D-267's `endCommands` stands and never touches a handed-over terminal; sub-agents' terminals are left to their agent (D-273) with what check 7 found; the clean exit; what is not known (a server detached from its shell, an orphan after SIGKILL). `docs/compatibility.md`: the Codex 0.166.0 behaviours relied on and the answers of checks 7 to 9. `docs/milestones.md` and `AGENTS.md` (`CodexTerminalTracker` in the `CodexAdapter` paragraph).

- [ ] **Step 6: Run the gate.**

```bash
swift build && swift test
swift format lint --strict --recursive Sources Tests Apps Package.swift
Scripts/docs-index.sh --check
B4APP_LIVE_CODEX=1 swift test --filter CodexOpenWorkLiveTests
```

Then live, on a dev coordinator with a Codex thread on model `gpt-6.2-sol`: ask for `python3 -m http.server 8766` left running; the row appears `running` with its URL when the turn ends and the thread reads finished; `agent-workspace task stop <task-id>` ends it `stopped`/`userStop` with no turn active; a second server is ended by quitting the coordinator and reads `stopped`/`runtimeStopped` after restart. Write the gate record.

- [ ] **Step 7: Commit and open the pull request.** `git commit -m "feat(codex): a clean exit ends background tasks; docs (D-NNN)"`

---

## Self-Review

**Spec coverage (this plan's part).**

| Spec requirement | Task |
|---|---|
| Protocol type, lenient decoding, unknown status rule | A2 |
| `EventKind` additions, reported and snapshot payloads, `stopBackgroundTask` | A2 |
| Migration, trigger, `tasksSeenAt`, clocked list, the lists to extend, `docs/schema.md` | A3 |
| Store methods, `runningTasks` and `failedTasks`, tasks never move a band | A4 |
| URL detection (regex, `0.0.0.0`, ANSI, 64 KiB, first match, written once) | A5, A7 |
| Rule 1 upsert, first terminal write wins | A4, A6 |
| Rule 2 snapshot grace only when reported | A6 |
| Rule 3 runtime death, coordinator start, deliberate stop | A6, A8, B6 |
| Rule 4 Stop as a request, 30 s fallback, terminal stop is a no-op, stop-all | A7, A9 |
| Rule 5 thread deletion; archiving does nothing | A8 |
| Rule 6 retention and tombstone | A6 |
| Rule 7 the launching step closes with `backgroundTaskId` | A8, A10, A13 |
| `ThreadRead.Result.backgroundTasks`, `tasksSeenAt` through `thread.update` | A2, A8 |
| `backgroundTask.stop`, router, relay executor | A9 |
| Claude: discover, end, membership, stop, the turn's Stop, ambient and sub-agent shells, monitor, output file, exit | A10, A11 |
| Undo D-295's counting, SQL, open step, `stop_task` loop, `DenseTranscript` | A10, A11, A12, A13 |
| "Sending while tasks run": `restart_required` names tasks; rows end `stopped`, `runtimeStopped` | A11, A14 |
| Never idle out a session with an open task | No coordinator or adapter code unloads a session today (checked); Codex's own unload is live check 8 (B1, B6) |
| Codex: discover, end and exit -1, polling, terminate, no active turn, shutdown, late output, sub-agent terminals | B2 to B6 |
| Live checks 1 to 9 with records and stop-and-report rules | A1, B1 |
| Decisions and documents | A15, B6 |

Left to other plans, on purpose: the hub, the fixtures and `RelayMethod` in Rust (plan 4); the mirror and the phone's Stop; the panel, tiles, row accessories and `markTasksSeen`; notifications.

**Not built, with the reason.** A re-sent `initialize` as a snapshot after "a reconnect of the adapter to a live process": the Claude adapter owns each process for its whole life and has no reconnect path, so there is nothing to call it from.

**Type consistency.** `handle(_:thread:turnId:displayItemId:)` returns `BackgroundTask?` in A6 and is used so in A8. `stop(taskId:)` and `stopAll(threadId:reason:)` (A7) are wrapped by `stop(_ params:)` (A9). `openShellTaskIds` and `endShellTasks(endReason:)` (A10) are used in A11. `CodexTerminalTracker` (B2) is used in B3 to B5. `Timing` fields used in tests are those declared in A6.

**Points where this plan decided beyond the spec** (each is also in the decision file):
1. A row that vanishes from a snapshot while `stopping` ends `stopped` with the stop's reason, not `lost`/`vanished`: a stop the owner asked for must not notify as a failure.
2. A Stop the adapter refuses outright goes back to `running` at once and the command fails; the 30 s fallback covers only an accepted stop that never ends.
3. `tasksSeenAt` never moves back through `thread.update`.
4. Output the transcript already holds for the launching step is scanned at discovery, so a URL printed before the task was reported is found.
5. A Codex turn that ends `interrupted` hands nothing over: its commands belong to D-267's `endCommands`.
6. `turnId` and `displayItemId` have no foreign key, because a history reload rewrites a thread's items.
