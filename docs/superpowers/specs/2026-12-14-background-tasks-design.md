# Background tasks: design

Date: 2026-12-14. Follows runtime turns and open work (D-263, D-272, D-273, D-274) and amends D-295
(PR #302, "a background shell is open work"). Research: `reports/Background tasks model for b4app.md`
and `research_notes/Background tasks model for b4app/` (kept outside the repository, in the worktree
that wrote this design), which build on `reports/Codex background terminals.md` and
`reports/Background agent work in chat clients.md`.

The mockups the owner chose from are beside this file in `2026-12-14-background-tasks/`:
`task-tiles.html` (style C was chosen), `phone-entry.html` (A), `thread-rows-polished.html` (the
row's grid and anatomy) and `thread-rows-status-grey.html` (B). Where a mockup and this text
disagree, the text wins.

Lines marked **(owner)** were decided by the owner in the brainstorm. Everything else is the
designer's call and is open to correction in review.

## Why

A runtime can keep work running after the turn that started it: a dev server, a watcher, a long
build. Today b4app has no place for that work.

- Claude Code: PR #302 (D-295) keeps a `run_in_background` Bash step open and counts it as the turn's
  open work. A dev server then holds its thread "working" for hours and holds back the reply
  notification, which is wrong for work nobody is waiting on.
- Codex: a command still running when its turn ends is drawn as an "Unfinished" step, and Stop is
  refused because no turn is active.
- Neither device can see what is still running across threads, and the phone cannot stop any of it.

The owner expects more kinds of such work than terminals, on both devices, each with its own state.

## What the owner decided

- **A dedicated synced table** of background tasks, not state derived from transcript rows and not a
  relay-only live list. General from the start: kind, status, kind-specific details, timestamps, the
  owning thread, and the turn and transcript item the task came from. **(owner)**
- **Detached work only.** A background task is work that should never keep its thread working.
  Sub-agents are not rows in this table: they keep their transcript rows and `openWork`, unchanged.
  **(owner)**
- **A background task never counts toward `openWork`**, never makes a thread read as working, and
  never holds back a reply notification. D-295's counting is undone. **(owner)**
- **Both devices list a thread's tasks and stop any one of them.** The phone's Stop is relayed.
  **(owner)**
- **The turn's Stop spares tasks.** The composer's Stop ends the turn and its sub-agents; each task
  has its own Stop. Deleting a thread stops its tasks; archiving leaves them running. **(owner)**
- **A tile shows the command, how long it has been running, and its URL.** The phone shows the URL
  and copies it; the Mac also opens it. No remote preview through the hub. **(owner)**
- **Only failures notify.** A task that ends by itself with an error notifies; a clean finish and a
  stop the owner asked for do not. **(owner)**
- **Mac: a right-pinned panel** that will later also hold a browser, a simulator, a file tree and a
  terminal, each view free to be tabbed or fully custom. Background tasks are one of its views, drawn
  as tiles. **(owner)**
- **iPhone: a page of tiles** per thread, reached from a glass button in the thread's navigation bar
  beside the ⋯ menu. **(owner)**
- **Tiles are square, widget-like** (mockup style C): the running time large, the command and URL
  small, Stop in the corner. iOS 26 native feel, in b4app's visual system. **(owner)**
- **Thread rows grow to two lines** for full-size rows, with line two saying where the thread stands
  (mockup option A) and a trailing accessories slot that carries the running-task marker. The design
  must be polished, grid aligned, and open to more details later. Quiet rows stay one line. The
  status line is a step lighter than today's muted grey (option B of the grey mockup). **(owner)**
- **The density setting is removed**; Dense is the only layout. That is its own short design,
  `2026-12-14-remove-density-setting-design.md`, and lands first. **(owner)**
- **Claude Code is no longer restarted for a settings change**, so a send does not kill a thread's
  tasks. That is its own design, `2026-12-14-no-restarts-for-settings-design.md`, and also lands
  first. **(owner)**
- **Approach A** below, and the order of work at the end. **(owner)**

## Goals

1. Every piece of detached work a runtime reports has one row, with a status that is true on both
   devices within one sync.
2. A thread with a running dev server reads exactly as it would without it: finished, replied or
   quiet, and its reply notification is sent on time.
3. From either device the owner can see a thread's running tasks, see which threads have any, and
   stop one or all of a thread's tasks.
4. A row never lies for long: a task that died without saying so ends up `lost`, not running.
5. A new kind of task (a monitor, an MCP task, a managed server) is a new `kind` value and a details
   shape, with no schema change in any store.
6. The Mac's right panel and the thread row's accessories slot are extension points other work can
   use without reworking them.

## Non-goals

- Sub-agents, workflows and anything else the runtime itself treats as working. They stay with
  `openWork` (D-263).
- Kinds other than `terminal`. The table is ready for them; no adapter emits them here. Claude's
  Monitor watches arrive as terminals flagged `monitor` because they are `local_bash` tasks.
- A task's output on the phone, a live log view on either device, and remote preview of a task's URL
  through the hub.
- The other views of the Mac's right panel (browser, simulator, file tree, terminal).
- A list of tasks across all threads. The thread list's marker is the cross-thread view.
- B4. Its Agent Protocol has no notion of work beside a run that this research found.
- Scheduled wake-ups and cron jobs. They only start turns.

## Anti-goals

- A dev server that keeps a thread "working" or delays "Replied".
- A tile that says running for a process that is gone, or a Stop that reports success while the
  process lives. A Stop is a request until the runtime confirms.
- A terminal status that reopens.
- A failed-task notification every time the Mac restarts or the app quits.
- A second source of truth for sub-agents.

## Prior art

From the research (sources in the report):

- **Claude Code 2.1.282** has a typed task registry. `system` frames `task_started`, `task_updated`,
  `task_progress` and `task_notification` carry a `task_id`; `background_tasks_changed` carries the
  full set of live background tasks and replaces the previous one. `stop_task {task_id}` stops one
  task but answers success for an unknown or finished id. `interrupt` never kills a `local_bash`
  task. A task that ends wakes the model with a new turn. No frame carries an exit code. On a normal
  exit the CLI kills its shells; after `--resume`, shells with no completion record are reported
  `stopped`.
- **Codex 0.166.0** has no task entity and no notification. A background terminal is a
  `commandExecution` item still `inProgress` when `turn/completed` arrives; its `item/completed`
  comes later with the old turn's id. `thread/backgroundTerminals/list` returns
  `{itemId, processId, command, cwd, osPid, cpuPercent, rssKb}` (the last three null on macOS),
  `terminate {threadId, processId}` returns `{terminated}`, `clean` ends all. A terminated command
  completes `failed` with exit code -1. After an app-server restart the list is empty; after a
  SIGKILL the process is orphaned and nothing in the protocol can stop it.
- **ACP's v2 background-work draft**, MCP Tasks, A2A and Claude Managed Agents agree on four rules
  this design adopts: a list that was not reported is not an empty list; a terminal status never
  reopens; cancelling a turn spares background work; an accepted cancel is not yet a stop.
- **Clients**: no client syncs running shells to a phone, and none detects a port from a running
  process. Claude Code's own UIs do not count a background shell as working. The common failures are
  counts that go stale and stops that kill only a wrapper shell.

## Approaches considered

- **A. The adapters report tasks, and a new coordinator service owns them (chosen by the owner).**
  Each adapter turns its runtime's signals into task events and a "these are live" snapshot. A new
  `BackgroundTaskService` is the only writer of the `backgroundTasks` table and owns reconciliation,
  URL detection, Stop, closing rows on runtime exit, and pruning. Rows sync like every synced table.
  It mirrors how `LocalServerService` owns managed servers, and keeps timers and polling out of
  `SessionService`.
- **B. `SessionService` writes the table while projecting adapter events.** Fewer new parts, but a
  task's life needs polling, tailing output and grace periods, which are not event projection, and
  `SessionService` is already the coordinator's largest file.
- **C. The coordinator watches processes through the operating system.** Runtime-independent, and it
  would give real port detection and a way to kill orphans. Codex reports no pid on macOS and Claude
  reports none, so finding the process would be guesswork. It could later add port detection on top
  of A; it is not a foundation.

## The model

### A background task

One row per piece of detached work. Protocol type `BackgroundTask` (`Sources/WorkspaceProtocol`,
Codable, every field decoded leniently), table `backgroundTasks` in all three stores.

| Column | Type | Meaning |
|---|---|---|
| `id` | text, key | The app's id (a UUID the coordinator makes). |
| `threadId` | text | The owning thread. Parent for sync; rows go with their thread. |
| `turnId` | text, null | The turn that started the task. Never rewritten. |
| `displayItemId` | text, null | The transcript step that launched it. |
| `parentTaskId` | text, null | Reserved for a task another task owns. Always null here. |
| `runtime` | text | The connection kind that runs it: `claude`, `codex`. |
| `kind` | text | `terminal` here. Unknown kinds are kept and drawn generically. |
| `nativeId` | text | The runtime's id: Claude's `task_id`, Codex's `itemId`. Unique per thread. |
| `stopHandle` | text, null | What a stop needs when it is not `nativeId`: Codex's `processId`. Never an OS pid. |
| `status` | text | See below. |
| `endReason` | text, null | Why it ended. See below. |
| `title` | text | One line for the tile: the command as the owner would type it. |
| `details` | jsonb | Kind-specific, versioned: `{"v": 1, …}`. |
| `stopRequestedAt` | text, null | When a Stop was asked for. |
| `startedAt`, `endedAt`, `updatedAt` | text | Timestamps in the stores' usual format. |

`details` for a terminal, version 1: `command` (full text), `cwd`, `url` (null until detected),
`exitCode` (null when the runtime gives none), `monitor` (bool), `backgroundedBy` (`model`, `owner`
or `timeout`, when known). Readers ignore unknown keys and treat an unknown `v` as "draw the title
only".

Not columns, on purpose: the running time (each device computes it from `startedAt`), the last time
the task was confirmed live (kept in the service's memory; a column would write a sync change on
every poll), and output.

### Status

`running`, `stopping`, then one of `completed`, `failed`, `stopped`, `lost`.

- `running`: the runtime reported it and has not reported its end.
- `stopping`: a Stop was requested and the runtime has not confirmed the end.
- `completed`: it ended by itself with success.
- `failed`: it ended by itself with an error (non-zero exit, or the runtime's `failed`).
- `stopped`: it ended because something asked: the owner, the model, the thread's deletion, or
  b4app stopping the runtime.
- `lost`: the Mac can no longer say. The runtime stopped listing it without an end event, or the
  runtime or the coordinator died under it.

The last four are terminal. **A terminal status never changes**: the first terminal write wins, and
a later frame for the same task is dropped. A reader treats an unknown status as `running` if
`endedAt` is null and as ended otherwise, so a later `paused` or `starting` does not break an old
build.

`endReason` is a string with known values, read leniently: `exited`, `userStop`, `modelStop`,
`threadDeleted`, `runtimeStopped` (b4app ended the runtime on purpose: quit, restart, sign-out),
`runtimeExited` (the runtime died), `coordinatorRestarted`, `vanished` (dropped from the runtime's
list without an end), `evicted`, `unknown`.

### What a thread knows about its tasks

`ThreadActivity` (computed on read, never stored) gains two lenient counts, computed by the
coordinator's `threadWithActivity` SQL and the mirror's twin:

- `runningTasks`: rows of the thread with status `running` or `stopping`.
- `failedTasks`: rows with status `failed` or `lost` that count as a failure (see Notifications) and
  ended after the thread's `tasksSeenAt`.

`threads` gains `tasksSeenAt` (text, null): the last time the owner looked at the thread's tasks. It
is phone-writable and clocked, like `readTurnId`, in the Mac's trigger function (`clocked` list),
`SyncColumns`, the hub's `writable.rs`, and the mirror. Either device sets it to now when the
thread's Background view comes on screen with `failedTasks > 0`: the Mac's Tasks view visible for
that thread, or the iPhone's Background page. Opening the thread alone does not set it, so the
failure marker is still there to lead the owner to the tile.

`Attention.state(of:)`, the hub's `BANDS`, the badge and `openWork` do not read any of this.

## Lifecycle and reconciliation

`BackgroundTaskService` (new, `Sources/Coordinator/BackgroundTasks/`) is the only writer of
`backgroundTasks` and lives inside the account scope, like the session service. It receives adapter
events from `SessionService`'s projection (which maps native ids to app ids, as it does for items)
and writes through new `WorkspaceDatabase` methods. Rules:

1. **Upsert by `(threadId, nativeId)`.** A start for a row that exists changes nothing but missing
   fields. The first terminal write wins.
2. **A snapshot governs membership only when it was reported.** A row that is open but absent from a
   reported snapshot gets a grace period of 5 seconds for its end event. If none arrives it ends
   `lost`, reason `vanished`. A snapshot that could not be fetched (an error, a thread that is not
   loaded) closes nothing.
3. **Runtime death closes what it owned.** When a runtime process ends, every open row it owned
   ends: `stopped`, `runtimeStopped` when b4app ended the process on purpose; `lost`, `runtimeExited`
   when it died. At coordinator start every open row ends `lost`, `coordinatorRestarted`, because no
   runtime survives the coordinator (this joins `startOpenWorkClose`).
4. **Stop is a request.** `stop(taskId)` sets `stopping` and `stopRequestedAt`, calls the adapter,
   and returns the row. The row ends on the runtime's end event (`stopped`, `userStop`, even if the
   runtime calls that end `failed`, as Codex does with exit -1), or by rule 2. If the task is still
   listed 30 seconds later, the row goes back to `running` and the stop's failure is published as an
   `adapter.error` for the thread; nothing pretends it stopped. Stopping a row that is already
   terminal succeeds and changes nothing. Stop-all is the same per row.
5. **Thread deletion** stops every open task of the thread before the thread goes
   (`ThreadDeleteService`, beside `stopOpenWork`), reason `threadDeleted`. Archiving does nothing.
6. **Retention.** A terminal row is deleted 24 hours after `endedAt` (a periodic sweep, and at
   start). The delete syncs as a tombstone. A thread's rows go with the thread.
7. **The launching step closes.** The transcript step that started a task ends when the task is
   reported, with `payload["backgroundTaskId"]` set to the row's id and no `background: true`. The
   dense transcript draws such a step as completed with the note "Running in the background" while
   the row is open, and nothing extra afterwards. This undoes D-295's open step; `isBackgroundWork`
   goes back to agents only, and no refusal of a send names commands.

### Sending while tasks run

A send never restarts Claude Code for a settings change once
`2026-12-14-no-restarts-for-settings-design.md` has landed, so an ordinary send cannot end a task.
The one restart that design leaves is consented: `turn.send` answers `restart_required`, naming the
thread's running tasks beside its open agents, and the owner chooses "Restart and send". On that
restart the rows end `stopped`, `runtimeStopped`. **(owner: remove the restarts)**

The coordinator must never idle out or unload a runtime session whose thread has an open task.

## Claude Code

In `ClaudeTurnTracker` (`ClaudeEvents.swift`) and the adapter:

- **Discover.** A task is a background task when `task_type` is `local_bash` and it is backgrounded:
  a `task_started` with `is_backgrounded: true`, a `task_updated` patch that sets it, or a Bash
  result whose `tool_use_result.backgroundTaskId` names it. `tool_use_id` links it to the launching
  step; `description` and the Bash call's `command` give the title and details. A Monitor watch is a
  `local_bash` task with `kind: "monitor"` and sets `details.monitor`. Tasks marked `ambient` or
  `skip_transcript` are ignored. A shell owned by a sub-agent (`owned_by_subagent`, or a parent tool
  use) is not a row: it lives and dies with its agent, as today.
- **End.** `task_notification` ends the row: `completed` → `completed`, `failed` → `failed`,
  `stopped` → `stopped` with `modelStop` unless a Stop was pending (`userStop`), and
  `reason: "worker_restart"` → `lost`. `task_updated.patch.status` of `completed`, `failed` or
  `killed` does the same if it arrives first.
- **Membership.** `background_tasks_changed` is the snapshot (rule 2), filtered to `local_bash`. The
  set is empty at process start; a re-sent `initialize` returns a fresh snapshot and is used after a
  reconnect of the adapter to a live process.
- **Stop.** `stop_task {task_id}`. Its success reply means nothing; the row waits for
  `task_notification`.
- **The turn's Stop.** `stopOpenWork` goes back to `interrupt` alone. b4app does **not** declare
  `perTaskStopAffordance`: without it `interrupt` ends the turn, agents and workflows and spares
  shells, which is exactly the owner's rule. PR #302's `stop_task` loop in `stopOpenWork` is removed.
- **Wake-ups.** Claude starts a runtime turn when a task ends. That turn is an ordinary runtime turn
  (D-263) and its reply notifies as usual. If live check 6 shows that an owner's `stop_task` also
  wakes the model, that turn and its reply are accepted in this design (the thread works briefly and
  replies); making such a turn silent is a follow-up, not part of this work.
- **Output for the URL.** The Bash launch result names the task's output file. The adapter passes the
  path in the start event; the service tails it (see URL detection).
- **Exit.** The CLI kills its shells on a normal exit, so rule 3 is true to the processes.

## Codex

In `CodexAdapter` and `CodexAgentTracker`:

- **Discover.** At `turn/completed`, every `commandExecution` item of that turn still `inProgress`
  and owned by the main thread becomes a task: `nativeId` = `itemId`, `stopHandle` = `processId`,
  title and details from the item (the command unwrapped from its shell wrapper, as the list returns
  it). The adapter then calls `thread/backgroundTerminals/list` and keeps only items the list
  confirms. A terminal started under a sub-agent's thread is left to that agent (D-273) until the
  open question below is answered.
- **End.** The late `item/completed` ends the row: exit 0 → `completed`; a non-zero exit code a
  process can return (1 to 255) → `failed` with `details.exitCode`; while a Stop is pending →
  `stopped`, `userStop`; exit -1 with no Stop pending → `stopped`, reason `unknown`, which does not
  notify. Codex reports -1 for every command it terminated itself (the model ending its own
  terminal, `clean`, a graceful exit), and a real process cannot exit -1. Live check 9 confirms what
  else, if anything, produces -1.
- **Membership.** There is no push. The adapter polls `list` every 10 seconds while the thread has an
  open task, and also after `thread/resume` and before every Stop, and reports each result as a
  snapshot. An error such as `-32600 thread not found` is an unreported snapshot.
- **Stop.** `thread/backgroundTerminals/terminate {threadId, processId}`. `{terminated: false}` means
  the process was already gone: the adapter reports a snapshot at once.
- **The turn's interrupt.** `endCommands` already terminates only the commands the interrupted turn
  started and still runs; it stays. A command already handed to the table is not touched by
  `turn/interrupt`.
- **Stop with no active turn** now works for a task, because it does not go through the turn.
- **Shutdown.** b4app ends app-server by closing its stdin and waiting, never by SIGKILL while a task
  is open, so terminals are not orphaned. If it must kill, the rows end `lost`, `runtimeExited`.
- **Late output.** `item/commandExecution/outputDelta` for a task's item feeds URL detection and is
  not stored after the step closed.

## Adapter interface

- `EventKind` gains, appended last: `background_task.reported` and `background_task.snapshot` (from
  adapters), and `background_task.changed` and `background_task.removed` (published by the
  coordinator, payload `backgroundTask`).
- A reported event's payload: `nativeId`, `kind`, `phase` (`started`, `updated`, `ended`), and when
  known `nativeItemId`, `nativeTurnId`, `title`, `details`, `stopHandle`, `outputPath`, `outcome`,
  `endReason`.
- A snapshot's payload: `nativeIds` and `reported: true`.
- `AgentAdapter` gains `stopBackgroundTask(_ ref:, nativeId:, stopHandle:)`, with a default that
  throws `unsupportedCapability`.

## URL detection

The service scans a running terminal's output for its first local address: `http://` or `https://`
followed by `localhost`, `127.0.0.1`, `0.0.0.0`, `[::1]` or `[::]`, an optional port and path.
`0.0.0.0` and `[::]` (which Python's `http.server` prints by default) are rewritten to `localhost`.
It scans at most the first 64 KiB of output and stops at the first match or when the task ends; ANSI
escapes are stripped first. Claude: by tailing the output file. Codex: from the item's output
deltas. The match is written once to `details.url`. Nothing else from the output is stored or
synced.

## Coordinator store

Migration `0018_background_tasks.sql` (the next free number when the pull request opens):

- `CREATE TABLE "backgroundTasks"` with the columns above, `threadId` referencing `threads` with
  `ON DELETE CASCADE`, `UNIQUE ("threadId", "nativeId")`, an index by thread, and the change trigger
  `b4app_record_change('id')`. Only the Mac writes it, so no column is clocked.
- `ALTER TABLE "threads" ADD COLUMN "tasksSeenAt" text`, and the trigger function redefined with
  `tasksSeenAt` in the threads `clocked` list.

Lists to extend: `WorkspaceDatabase.syncedTables` (after `displayItems`), `ArchiveCodec`
(`migrations`, `currentColumns`, `tableSince`, `columnSince`, `dataTables`), `SyncColumns`
(`tasksSeenAt` phone-writable and clocked), `RemoteApply` (the new thread column), the organisation
schema test, and `docs/schema.md`. `details` is small; the table does not join `payloadTables`.

## Hub

Migration `0025_background_tasks.sql` (next free number), modelled on `0010_connection_usage.sql`:
the table with every column nullable but the key, the tenant columns, `deleted_at`, the primary key
`(org_id, "id")`, the by-user index and row-level security; and `"tasksSeenAt"` on `threads`.

- `b4hub-core/src/change.rs`: `SYNCED_TABLES` and `TABLES` gain `backgroundTasks` with parent
  `("threadId", "threads")`; the arrays grow to 11.
- `writable.rs`: `tasksSeenAt` in `PHONE_WRITABLE` and `CLOCKED` for threads. The new table is not
  phone-writable or phone-insertable.
- `accounts.rs` `ORG_TABLES` grows by one; `changes.rs` thread-child matches include the table.
- `BANDS`, `needs_you_count` and the turn notification rule are untouched.
- `Hub/API.md` documents the table, the column, the relay method and the notification.

## Phone mirror

`MirrorSchema` version 13 (next free): the `backgroundTasks` table (`details` in `jsonColumns`), and
`tasksSeenAt` on `threads`. `syncedTables`, `parentColumns` (`"backgroundTasks": "threadId"`), the
touched-set switch, `MirrorStore.decodes`, and `threadWithActivity`'s two counts follow. Rows apply
one by one, newest write per row, never by replacing a thread's set. `MirrorGlance` and the widget do
not read tasks.

## Commands, sync wire and relay

- `ThreadRead.Result` gains `backgroundTasks: [BackgroundTask]` (lenient, default empty): the
  thread's open rows and the rows that ended in the last 24 hours. Served by the coordinator and, on
  the phone, by the mirror.
- New command `backgroundTask.stop` with params `{taskId}` or `{threadId, all: true}`, result
  `{tasks: [BackgroundTask]}` (the rows as they are after the request). It is a mutation and needs
  an account (`Router.needsAccount`).
- Threads take `tasksSeenAt` through the existing thread-update command.
- **Relay.** `RelayMethod` gains `backgroundTaskStop = "backgroundTask.stop"` in Swift
  (`RelayWire.swift`) and Rust (`b4hub-core/src/relay.rs`). The hub routes it to the owner of the
  task's thread (`route.rs` `find_target`, by `taskId` through the hub's own `backgroundTasks` row,
  or by `threadId`), treats it as holdable like `turn.interrupt`, and refuses it during maintenance
  like the other mutations. `RelayExecutor.run` calls the service; `MirrorRelay.wait(for:)` gives it
  90 seconds; `MirrorTransport.relayed` maps it. On the reply the phone overlays the returned rows
  until the synced rows catch up. AGENTS.md's "the five relayed methods" becomes a count that is
  true.
- Task rows reach the phone by sync, not by the relay's event stream; `forwardedEventKinds` is
  unchanged.
- **Fixtures.**
  - `Tests/Fixtures/sync/changes.json`: two changes appended, a `backgroundTasks` insert (a running
    terminal with a `details` object) and an update of its `status`; the Rust length assertion and
    every Swift reader follow.
  - `Tests/Fixtures/sync/relay.json`: one `command` frame for `backgroundTask.stop`.
  - `Tests/Fixtures/sync/push.json`: one task-failure notification case and one withdrawal by a
    `task:` key.
  - `Tests/Fixtures/sync/attention.json`: one thread whose latest turn is read and which has a
    running task, expected band `quiet`, to pin that tasks never move a band.

## Notifications

- **What notifies.** A `backgroundTasks` change that makes a row a failure: status `failed`, or
  status `lost` with reason `vanished` or `runtimeExited`. Not `completed`, not `stopped`, and not
  `lost` with `coordinatorRestarted` or `runtimeStopped` (the Mac restarting or the app quitting is
  not news).
- **Shape.** Key `task:<id>` (a third `Kind` beside request and turn in `b4hub-core/src/push.rs`),
  recorded in `notifications_sent`. Title: the thread's title. Body: "`<title>` failed" with the
  exit code when known, or "`<title>` stopped unexpectedly" for `lost`. It carries the thread id and
  the current badge; it does not change the badge.
- **Withdrawal.** When the thread's `tasksSeenAt` reaches the row's `endedAt` (the owner opened the
  thread's Background view on either device), when the row is
  deleted, or when the thread is deleted. The phone's backstop (`MirrorNotifications
  .stillOutstanding`) judges a `task:` key the same way from the mirror.
- **Opening it** opens the thread with its Background page on top.
- With Claude Code the owner may get this and then the model's reply about it. That is accepted.

## Mac UI

### The right panel

A right-pinned inspector column in the thread window, `InspectorPanel`
(`Sources/WorkspaceUI/Inspector/`): a header strip of the available views' icons and a body that is
entirely the selected view's. A view is a small protocol (id, icon, title, whether it is available
for the selected thread, its body); `tasks` is the only one registered. With one view the strip is
hidden and the header shows the view's title.

- Open or closed, the selected view and the width are per window in `LocalPreferences`, never
  synced. Default width 300 pt, resizable between 260 and 420.
- A toolbar button at the top bar's trailing edge toggles it and is always present: the working arc
  and the count while tasks run, a red dot when `failedTasks > 0`, a plain panel glyph otherwise. The panel never opens
  by itself.
- The panel follows the selected thread. With no thread selected it shows its empty state.
- The window's minimum size stays 900 by 600 with the panel closed; opening it on a window too
  narrow for sidebar, 480 pt of detail and the panel widens the window (builder's call how).

### The Tasks view

Header line "Background · 2 running" with "Stop all" at its trailing edge (confirmed in an alert:
"Stop 2 background tasks?"). Then the running tiles, then "Ended" and the ended tiles. Empty state:
"Nothing is running in the background."

### Tiles

A grid of square tiles, two columns at the panel's default width (adaptive, minimum tile side 128
pt, gap 8 pt). `BackgroundTaskTile` in `Sources/WorkspaceUI/BackgroundTasks/`, shared by both
platforms.

- Surface `bg` on the panel's `surface`, one-pixel `rule` outline, continuous corner radius 20,
  padding 12.
- Top leading: the state. Running: `ThreadMark`'s working ring and lime arc. Stopping: the ring
  without the arc. Failed or lost: a `danger` dot. Completed or stopped: the small finished dot.
- Top trailing: Stop, a 24 pt `surfaceRaised` circle with a rounded square (30 pt on the iPhone
  inside a 44 pt hit area). Hidden once ended; a spinner replaces it while stopping.
- Bottom, three lines: the running time in JetBrains Mono semibold 24 with tabular figures
  (`m:ss` under an hour, `h:mm:ss` after), drawn by a one-second `TimelineView` only while the tile
  is on screen; the command in mono 11 muted, one line, middle-truncated; the URL in `accent` 11
  with a copy control, or nothing.
- An ended tile replaces the time with its outcome in semibold 17 ("Completed", "Stopped",
  "Failed", "Lost"; `danger` for the last two), then the command, then "exit 1 · 3 min. ago" or the
  time alone.
- A tile's context menu: Copy Command, Copy URL, Open URL (Mac), Show in Transcript (scrolls to
  `displayItemId`), Stop.
- On the Mac a click on the URL opens it in the default browser; on the iPhone the URL is text and
  the copy control copies it.
- A monitor tile shows a small "Monitor" caption above the command. A row of an unknown kind draws
  the same tile with its title.
- Accessibility: one element per tile, "npm run dev, running for 12 minutes, localhost 5173", with
  Stop and Copy URL as actions. Under Reduce Motion the arc is still.

## iPhone UI

- **Entry.** In the thread's navigation bar, leading the ⋯ menu: a glass capsule, present
  while the open thread's `backgroundTasks` list (from `thread.read`) is not empty, that is, while a
  task runs or one ended in the last 24 hours. It shows the working arc and the count while
  `runningTasks > 0`, a red dot when `failedTasks > 0`, and a plain glyph otherwise. It pushes the
  Background page.
- **The page.** Large title "Background", subtitle the thread's title and "2 running". A glass
  "Stop all" in the bar, with the same confirmation. The same tiles in a two-column grid inside the
  16 pt margins, then "Ended".
- Glass is on the bar and its buttons only; tiles are solid cards, as iOS 26 uses glass for the
  controls layer. This stays inside D-288's amendment of D-036.
- Stop is relayed. The tile shows stopping at once and settles when the row syncs. With the Mac
  offline the tiles show the last synced state, Stop is disabled with the host notice the thread
  already shows, and nothing is inferred.
- The page lives in the thread's navigation stack, so the tabs' swipe and Back rules (D-288) are
  unchanged: Back returns to the thread.

## The thread row

This replaces D-204's single-line row for full-size rows.

**Which rows.** A row is full-size, on two lines, when the thread's state is `approve`, `reply`,
`failed`, `finished` or `working`, or when `runningTasks > 0` or `failedTasks > 0`. Every other row
is quiet and stays one line: the Mac's 20 pt tiny row, the iPhone's 44 pt row. A quiet thread with a
task is drawn full-size in the place the list's order already gives it; `ListLayout` does not move
it, but under the sidebar's Collapsed and Hidden settings it is never stowed.

**The grid.** One 2×2 grid per row: title and mark on line one, status and accessories on line two.
Both lines share the leading edge and the trailing edge; the mark keeps one column down the whole
list, tiny rows included.

- Mac: 44 pt = 6 + 16 (title, Hanken 13) + 2 + 14 (status, Hanken 11) + 6. Content spans x 16 to 224
  of the 240 pt sidebar, as today; 8 pt between the columns.
- iPhone: 60 pt at the default text size = 9 + 22 (title at the phone's row size, 17 today) + 2 + 18 (status 13) + 9, inside the
  16 pt margins, 10 pt between the columns. Dynamic Type grows it; at accessibility sizes the
  accessories wrap under the status.
- The fill, the hover, the arrival trace, the shimmer and the title's weight rules are unchanged.

**Status.** One phrase, `model.reasonLine(for:)`, the line the row speaks today: "Waiting for your
approval", "Replied 12 min. ago", "Working", "Read". It truncates before anything else does. Colour:
a new token `LLA.Color.subtle`, a step lighter than `muted`: about `#6F6F73` light and `#86868A`
dark, the light value nudged as dark as needed to clear 4.5:1 on `surface`. On the selected row's
`surfaceRaised` fill it falls slightly short of 4.5:1; the palette test records that pair as an
accepted exception. The accessories and the tiny rows keep `muted`.

**Accessories.** A trailing, right-aligned run of small items, each a 9 pt glyph and a JetBrains
Mono 10.5 pt tabular figure or word (10 pt glyph and 12 pt on the iPhone), 8 pt apart. Only the
glyph is coloured. Items never truncate; each has a fixed priority, and when they do not fit beside
a status of at least 40% of the line, the lowest priority drops. An accessory is a value type
(`ThreadAccessory`: id, priority, glyph, text, tint, spoken label) that the model produces per
thread, so adding one later touches no layout code. This design ships two, mutually exclusive:

- running tasks: a play glyph in the working lime (a darker lime in light mode, for contrast) and
  the count;
- a failed task: the same glyph in `danger` and "failed", shown instead of the count while
  `failedTasks > 0`.

The row's accessibility label adds "2 background tasks running" or "a background task failed".

## Decisions and documents to write

Numbers are taken when each pull request opens (`Scripts/docs-index.sh --next`).

- Background tasks are a synced table and never open work: amends D-295 (the counting and the open
  step) and D-274 (the turn's Stop spares tasks).
- The thread row has two lines and an accessories slot: amends D-204.
- The Mac has a right panel.
- `docs/schema.md`, `Hub/API.md`, `docs/milestones.md`, `docs/compatibility.md` (Claude Code
  2.1.282 and Codex 0.166.0 behaviours relied on), AGENTS.md's layout section, and a verification
  record for each live check below.

## Order of work

After `2026-12-14-remove-density-setting-design.md` and
`2026-12-14-no-restarts-for-settings-design.md` land, and after PR #302 is on main:

1. The two-line thread row with an empty accessories slot, and `LLA.Color.subtle`.
2. The hub: the table, the thread column, the table spec, the relay method, the notification rule,
   and the fixtures with both suites. Released and deployed to both hubs before step 3 merges: the
   hub treats a change for a table it does not know as one it cannot apply, and the owner's Mac
   syncs with the production hub.
3. The table in the coordinator (synced from the start), the protocol type,
   `BackgroundTaskService`, the Claude adapter, and undoing D-295's counting. Visible through
   `thread.read` and the CLI.
4. The Codex adapter.
5. The mirror and `backgroundTask.stop` from the phone.
6. The Mac's right panel and tiles; the row's accessories.
7. The iPhone's button and page, and opening a task notification.

The plan may merge or split these; each step must leave main working and syncing.

## What is left to the builder

- Names of types, files and event payload keys beyond those fixed here.
- The poll and grace timings, if a live check shows better values.
- How the window grows when the panel opens, and the panel's resize handle.
- The exact glyphs (SF Symbols) for the toolbar button, Stop, copy and the row accessory.
- The tile's layout at accessibility text sizes.

## Live checks before or during the plan

Each is opt-in (`B4APP_LIVE_CLAUDE=1`, `B4APP_LIVE_CODEX=1`, model passed explicitly for Codex) and
gets a verification record. A check that fails changes the section it belongs to.

Claude Code:

1. The Bash launch result's field that names the output file, and that the file is readable while
   the task runs.
2. `interrupt` without `perTaskStopAffordance` ends agents and spares `local_bash` tasks (PR #302
   saw the second half on 2.1.282).
3. A Monitor watch emits `task_*` frames as a `local_bash` task and is not `ambient`.
4. A shell moved to the background by the model or by timeout after it started arrives as a
   `task_updated` patch.
5. Whether `CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS` ends background shells in b4app's open-stdin
   sessions, and its default.
6. Whether `stop_task` on a shell wakes the model with a runtime turn.

Codex:

7. Whether a terminal a sub-agent started is listed under the child's thread or the parent's.
8. Whether app-server unloads an idle thread that has a running terminal, and how to prevent it.
9. Which endings give exit -1: `terminate`, the model ending its own terminal, `clean`, a clean
   app-server exit (and whether that last one reaches the wire), and a process killed by a signal.

## Not known

- Whether a stop through either runtime kills a server that detached from its shell. If not, the row
  ends and the port stays taken; the tile cannot know. Approach C's process inspection is the later
  answer.
- Whether a SIGKILLed Claude CLI leaves shells running.
- What b4run would need to report tasks. Nothing here depends on it.
