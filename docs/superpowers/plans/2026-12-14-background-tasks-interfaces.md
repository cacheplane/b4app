# Background tasks: shared interfaces

The names the background tasks plans share. Spec:
`docs/superpowers/specs/2026-12-14-background-tasks-design.md`. A plan that needs a name not listed
here defines it in its own Interfaces block; a plan never renames one of these.

## Protocol (`Sources/WorkspaceProtocol/BackgroundTask.swift`, new)

```swift
public struct BackgroundTask: Codable, Sendable, Equatable, Identifiable {
  public var id: String
  public var threadId: String
  public var turnId: String?
  public var displayItemId: String?
  public var parentTaskId: String?
  public var runtime: String            // "claude", "codex"
  public var kind: String               // "terminal"
  public var nativeId: String
  public var stopHandle: String?
  public var status: String             // raw; use `state`
  public var endReason: String?
  public var title: String
  public var details: JSONValue         // {"v": 1, ...}
  public var stopRequestedAt: String?
  public var startedAt: String
  public var endedAt: String?
  public var updatedAt: String

  public enum State: String, Sendable { case running, stopping, completed, failed, stopped, lost }
  /// Unknown status: `.running` when `endedAt == nil`, else `.stopped`.
  public var state: State { get }
  public var isOpen: Bool { get }       // running or stopping
  /// failed, or lost with endReason "vanished" or "runtimeExited".
  public var isFailure: Bool { get }
  public var url: String? { get }       // details["url"]
  public var command: String? { get }   // details["command"]
  public var exitCode: Int? { get }     // details["exitCode"]
  public var isMonitor: Bool { get }    // details["monitor"]
}
```

Every field decodes leniently (missing strings as `""`, missing `details` as `.object([:])`).

Known `endReason` values: `exited`, `userStop`, `modelStop`, `threadDeleted`, `runtimeStopped`,
`runtimeExited`, `coordinatorRestarted`, `vanished`, `evicted`, `unknown`.

`ThreadActivity` gains `runningTasks: Int` and `failedTasks: Int` (lenient, default 0).
`ConversationThread` gains `tasksSeenAt: String?`.
`ThreadRead.Result` gains `backgroundTasks: [BackgroundTask]` (lenient, default `[]`): the thread's
open rows and rows whose `endedAt` is within 24 hours.

## Commands (`Sources/WorkspaceProtocol/Commands.swift`)

```swift
// Method.backgroundTaskStop = "backgroundTask.stop"  (isMutation, Router.needsAccount)
public enum BackgroundTaskStop: WorkspaceCommand {
  public struct Params: Codable, Sendable { public var taskId: String?; public var threadId: String?; public var all: Bool? }
  public struct Result: Codable, Sendable { public var tasks: [BackgroundTask] }
}
```

`tasksSeenAt` is set through the existing thread-update command (`ThreadUpdate.Params.tasksSeenAt:
String?`).

## Events (`Sources/WorkspaceProtocol/Events.swift`, appended last, in this order)

- `backgroundTaskReported = "background_task.reported"` (adapter → coordinator). Payload keys:
  `nativeId`, `kind`, `phase` (`started` | `updated` | `ended`), and when known `nativeItemId`,
  `nativeTurnId`, `title`, `details`, `stopHandle`, `outputPath`, `outcome`
  (`completed` | `failed` | `stopped` | `lost`), `endReason`, `outputDelta`.
- `backgroundTaskSnapshot = "background_task.snapshot"` (adapter → coordinator). Payload:
  `nativeIds: [String]`, `reported: Bool`.
- `backgroundTaskChanged = "background_task.changed"` (coordinator → clients). Payload:
  `backgroundTask`.
- `backgroundTaskRemoved = "background_task.removed"` (coordinator → clients). Payload: `id`,
  `threadId`.

## Adapter (`Sources/WorkspaceProtocol/Adapter.swift`)

```swift
// on AgentAdapter, default implementation throws WorkspaceError(.unsupportedCapability)
func stopBackgroundTask(_ ref: NativeSessionRef, nativeId: String, stopHandle: String?) async throws
```

## Coordinator

- Table `backgroundTasks` (migration `0018_background_tasks.sql`, or the next free number), columns
  exactly the `BackgroundTask` fields; `threads.tasksSeenAt`.
- `WorkspaceDatabase` (extension in `Sources/WorkspaceStorage/BackgroundTaskStore.swift`, new):
  `upsertBackgroundTask(_:)`, `backgroundTask(id:)`, `backgroundTask(threadId:nativeId:)`,
  `backgroundTasks(threadId:endedSince:)`, `openBackgroundTasks()`,
  `openBackgroundTasks(threadId:)`, `deleteBackgroundTasks(endedBefore:) -> [BackgroundTask]`.
- `actor BackgroundTaskService` (`Sources/Coordinator/BackgroundTasks/BackgroundTaskService.swift`):
  `handle(_ event: AdapterEvent, thread: ConversationThread, turnId: String?, displayItemId: String?)`,
  `stop(taskId:) -> [BackgroundTask]`, `stopAll(threadId:reason:) -> [BackgroundTask]`,
  `runtimeEnded(threadId:deliberate:)`, `closeAllAtStart()`, `prune(now:)`.
- `TerminalURLScanner` (`Sources/Coordinator/BackgroundTasks/TerminalURLScanner.swift`):
  `mutating func feed(_ text: String) -> String?`, 64 KiB cap, first match only.

## Hub

- Migration `0025_background_tasks.sql` (or next free). `SYNCED_TABLES` entry `"backgroundTasks"`,
  parent `("threadId", "threads")`.
- `RelayMethod::BackgroundTaskStop`, serde name `"backgroundTask.stop"`.
- Notification kind `Kind::Task`, key prefix `task:`; reasons `TaskFailed` and `TaskLost`.

## Mirror

- `MirrorSchema` version 13 (or next free): table `backgroundTasks`, `threads.tasksSeenAt`.
- `MirrorStore.backgroundTasks(threadId:endedSince:) -> [BackgroundTask]`.
- `RelayMethod.backgroundTaskStop = "backgroundTask.stop"` (Swift, `RelayWire.swift`).

## UI (`Sources/WorkspaceUI`)

- `LLA.Color.subtle` / `LLA.Palette.subtle`.
- `struct ThreadAccessory: Identifiable, Equatable { id: String; priority: Int; symbol: String;
  text: String; tint: Tint; spokenLabel: String }` with `enum Tint { case running, danger, muted }`
  (`Sources/WorkspaceUI/ThreadAccessory.swift`); `WorkspaceModel.accessories(for:) ->
  [ThreadAccessory]`.
- `WorkspaceModel.stopBackgroundTask(id:)`, `stopAllBackgroundTasks(threadId:)`,
  `markTasksSeen(threadId:)`; `ThreadDetail.backgroundTasks: [BackgroundTask]`.
- `BackgroundTaskTile`, `BackgroundTasksView` (`Sources/WorkspaceUI/BackgroundTasks/`);
  `InspectorPanel`, `InspectorPane` (`Sources/WorkspaceUI/Inspector/`).
