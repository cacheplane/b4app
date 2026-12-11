# Claude Code runtime turns and open work Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Claude Code adapter reports background agents as open work until they really end, reports the turns Claude Code starts itself as runtime turns, folds a wake-up turn into an owner's pending send, stops open work, and refuses a send that would restart Claude Code under running agents.

**Architecture:** Change 3 of 6. `ClaudeTurnTracker` (a pure struct, fed frames) gains the agent bookkeeping and the turn-ownership rules; `ClaudeAdapter` wires them to the process (the send acknowledgement, a 2 s release timer, `stopOpenWork`, the send refusal, request clean-up). The coordinator gets two small changes first: the open-work recount becomes one SQL count, and `turnSend` asks the adapter before it makes the turn row. The coordinator side of runtime turns (D-263) is already merged; nothing here changes the hub, the mirror or the UI.

**Tech Stack:** Swift 6 (SwiftPM, Swift Testing), PostgreSQL through `WorkspaceStorage`, the Python fake `Tests/ClaudeAdapterTests/Fixtures/fake-claude.py`.

**Spec:** `docs/superpowers/specs/2026-11-19-runtime-turns-and-open-work-design.md` (sections "An agent's life", "Claude Code", "Tests the plan must hold", "When the phone is told"). Read with `docs/decisions/D-263-runtime-turns-in-the-coordinator.md` (the coordinator's side and the gaps it hands to this change) and `docs/verification/2026-11-19-live-sub-agent-recordings.md` (what each fixture shows).

## Global Constraints

- An agent's item payload carries `"agent": true` and a `"title"` on its start **and** on every later write (the store replaces the payload; D-263).
- Agent item statuses are the strings `inProgress`, `completed`, `failed`, `stopped`.
- A runtime turn's acknowledgement is `turn.acknowledged` with payload `"origin": "runtime"` and `nativeIds.turnId` a new lowercase UUID; its `turn.finished` payload carries `"origin"`: the result's `origin.kind` (`task-notification` in the recordings), else `"runtime"`.
- The refusal of a send is `WorkspaceError(.protocolInvalid, …, details: ["reason": "open_work", "openWork": <count>])`, thrown before any turn row exists.
- The completed-agent hold is 2 seconds at most.
- `stopOpenWork` is safe with nothing open and right after `interrupt` (D-263).
- Recordings are Claude Code 2.1.282; the fixtures are never edited (they are shared with `ClaudeSubAgentRecordingTests`).
- Repository rules (AGENTS.md): `swift format lint --strict --recursive Sources Tests Apps Package.swift` clean; `Scripts/docs-index.sh --check` passes; never edit an applied migration; live tests never in CI; new decision file numbered with `Scripts/docs-index.sh --next` when the pull request is opened.

## Review Focus

- **The owner sends just as Claude Code starts a wake-up turn**, after the tracker has begun it as a runtime turn but before the coordinator has seen its acknowledgement. Expected: one turn row (the owner's), the wake-up's text in it, finishing only at the result that names the send. Test: Task 4, `aSendAdoptsARuntimeTurnAlreadyBegun`.
- **Stop while a send waits behind a wake-up turn.** Claude Code is asked with `cancel_queued: true`, so the queued message may never run. Expected: the owner's turn ends `cancelled` at the next result, never left running. Test: Task 4, `aStopWhileASendWaitsEndsTheTurnAtTheNextResult`.
- **An agent's frames after the session's next turn began** (the parallel recording's line 48 is a child's tool result inside the first wake-up turn). Expected: the row stays under its agent and in the turn that started the agent. Test: Task 2, `lateChildFramesKeepTheirAgentsTurn`.
- **A settings change that restarts Claude Code while agents run.** Expected: the send is refused with `open_work`, no turn row and no user item are made, and the agents keep running; with no agents the restart happens as today. Tests: Task 1 `aRefusedSendMakesNoTurn`, Task 5 `aRestartingSendIsRefusedWhileAgentsRun`.
- **A background agent's permission request when the agent ends or is stopped.** Expected: the request is resolved, not left pending until the session exits. Test: Task 5, `anAgentsEndResolvesItsPendingRequest`.

---

### Task 1: Coordinator: a bounded recount and a send the adapter may refuse

D-263 parked two things for this change: the recount reads every display item of the thread on each tool event while a turn has open work (an agent's own steps carry that turn's id, so a long run reads the thread once per step), and `turnSend` has no place to refuse before the row exists.

**Files:**
- Create: `Sources/WorkspaceStorage/SQL/0017_display_items_by_turn.sql`
- Modify: `Sources/WorkspaceStorage/WorkspaceDatabase.swift` (beside `turnsWithOpenWork`, ~line 551)
- Modify: `Sources/Coordinator/SessionService.swift` (`recountOpenWork` ~1553, `openAgentItems` ~1563, `turnSend` ~860)
- Modify: `Sources/WorkspaceProtocol/Adapter.swift` (`AgentAdapter` and its extension, ~192–220)
- Test: `Tests/WorkspaceStorageTests/` (the file that tests `turnsWithOpenWork`), `Tests/CoordinatorTests/RuntimeTurnTests.swift`

**Interfaces:**
- Produces: `WorkspaceDatabase.openAgentCount(turnId: String) throws -> Int`; `WorkspaceDatabase.openAgentItemIds(threadId: String?) throws -> [String: [String]]` (thread id → item ids, items whose turn has `openWork > 0`); `AgentAdapter.admitSend(_ ref: NativeSessionRef, input: TurnInput) async throws` (default: returns).

- [ ] **Step 1: Write the failing storage test** `openAgentCountCountsOnlyOpenAgentsOfTheTurn`: in one thread, turn A has items `{agent: true, status: inProgress}` ×2, `{agent: true, status: completed}`, `{status: inProgress}` (no flag); turn B has one open agent. Assert `openAgentCount(turnId: A) == 2`, `openAgentCount(turnId: B) == 1`, and after setting A's `openWork` to 2 and B's to 0, `openAgentItemIds(threadId: nil)` is `[thread: <A's two ids>]`.
- [ ] **Step 2: Run it; expect a compile failure** (`swift test --filter openAgentCount`).
- [ ] **Step 3: Add migration `0017`** — a comment line naming why, then `CREATE INDEX "displayItemsByTurn" ON "displayItems" ("turnId");`. Implement both queries in SQL: the count is `SELECT COUNT(*) … WHERE "turnId" = $1 AND "payload"->>'agent' = 'true' AND "payload"->>'status' = 'inProgress'`; the ids join `turns` on `"openWork" > 0` (and the thread when given), ordered by `"sequence"`.
- [ ] **Step 4: Run the storage test; expect PASS.**
- [ ] **Step 5: Switch `recountOpenWork` and `openAgentItems` to the two queries.** Behaviour is unchanged: the recount still runs on the same triggers, writes only on change and publishes after the item's event. The existing `OpenWorkTests`, `OpenWorkEndsTests` and `StopOpenWorkTests` must pass unchanged.
- [ ] **Step 6: Write the failing coordinator test** `aRefusedSendMakesNoTurn` in `RuntimeTurnTests.swift`: a wrapper adapter (like `HeldSendAdapter`) whose `admitSend` throws `WorkspaceError(.protocolInvalid, "no", details: ["reason": "open_work", "openWork": 1])`. `h.send(thread, "x")` throws an error whose `details.reason` is `open_work`; the thread has the same turn rows and display items as before the send; no `turn.state_changed` or `message.completed` event was published for it; `sendTurn` was never called (count it in the wrapper). A second test, `anAdmittedSendCallsTheAdapterWithTheSameInput`: `admitSend` records its `TurnInput`, and it equals the one `sendTurn` receives.
- [ ] **Step 7: Run; expect failure** (`admitSend` does not exist).
- [ ] **Step 8: Add `admitSend` to `AgentAdapter`** with a doc comment ("Throws a refusal when this send cannot be taken now. Called before the turn row is made; a refusal leaves no trace.") and the no-op default. In `turnSend`, build the `TurnInput` once, right after the active-turn check, call `try await adapter.admitSend(ref, input:)`, and only then insert the turn and the user item; `sendTurn` gets the same input value. The refusal propagates unchanged.
- [ ] **Step 9: Run the coordinator tests; expect PASS.** `swift test --filter "RuntimeTurnTests|OpenWork|StopOpenWork"`.
- [ ] **Step 10: Commit** — `feat(coordinator): count open work in SQL and let the adapter refuse a send first`.

### Task 2: Tracker: agent rows that outlive the turn

**Files:**
- Modify: `Sources/ClaudeAdapter/ClaudeEvents.swift`, `Sources/ClaudeAdapter/ClaudeStream.swift` (`ResultFrame`)
- Create: `Tests/ClaudeAdapterTests/ClaudeOpenAgentTests.swift`

**Interfaces:**
- Consumes: the fixtures `subagent-background-parallel.jsonl`, `subagent-background-stopped.jsonl`, `subagent-foreground-text.jsonl`, `subagent-nested.jsonl` (decode each line with `ClaudeStream.decodeFrame`).
- Produces: `ClaudeTurnTracker.openAgentIds: [String]` (tool use ids of background agents launched and not ended, in launch order); `ClaudeTurnTracker.agent(of toolUseId: String) -> String?` (the outermost Agent/Task call a tool use runs under, nil for a top-level use); `ClaudeStream.ResultFrame.originKind: String?` (`origin.kind`). A test helper in the new file, `replay(_ fixture: String, sends: [Int: Int] = [0: 0]) -> [AdapterEvent]`, which feeds every frame to one tracker and, before the frame at each key line, calls `beginTurn(uuid:)` with the uuid of the fixture's n-th replayed owner message (the n-th `user` frame with `isReplay` true and no `origin`). Later tasks reuse it.

- [ ] **Step 1: Write the failing tests** in `ClaudeOpenAgentTests.swift`:
  - `backgroundAgentsStayInProgressPastTheirTurn` (parallel): every `tool.started`/`tool.completed` for the two Agent ids (`toolu_015sKCn4PL39cMsFcm6hHKj7`, `toolu_01FE3VwFN3RiarcpMYMjBrLh`) has `item.agent == true` and a non-empty `item.title` (`Count lines then sleep`, `Read file then sleep` from `input.description`); neither id has a `tool.completed` whose status is not `inProgress` before the first `turn.finished`; right after the first result, `openAgentIds` equals both ids in launch order.
  - `lateChildFramesKeepTheirAgentsTurn` (parallel): every event whose `item.parentNativeItemId` is one of the two agent ids carries `nativeIds.turnId` equal to the first sent uuid (`6e7d5ed1…`, read from the fixture), including the child tool result at line 48 and the child text at line 57.
  - `stoppedAgentsLateFramesKeepParentAndTurn` (stopped): the child tool use `toolu_01FYfBZoYinuRXpBDPf1GXj6`'s completion (line 51, after the notification) has `parentNativeItemId` `toolu_01JTjyVjAARdFodXgKQmjMux` and the first turn's uuid.
  - `aForegroundAgentClosesAtItsResult` (foreground): the Agent row is `agent: true`, completed at its tool result, and `openAgentIds` is empty at the end.
  - `aNestedAgentsUsesNameTheOuterAgent`: `agent(of:)` for a tool use under the inner call returns the outer call's id (build the frames inline if the nested fixture does not carry one; it sends no inner steps).
- [ ] **Step 2: Run; expect failures** (`swift test --filter ClaudeOpenAgentTests`).
- [ ] **Step 3: Implement in `ClaudeTurnTracker`:**
  - Agent and Task tool items (names `Agent`, `Task`) carry `agent: true` and `title` (`input.description`, else the first line of `input.prompt`, else `Agent`) on every write, from `toolItem`.
  - At each tool use, record its turn: `toolTurns[id] = toolParents[id].flatMap { toolTurns[$0] } ?? activeTurnUuid`. Every event about a tool use, a child frame (`parent_tool_use_id` set) or a child's block uses that turn, through an optional `turn:` argument on `event(…)` that overrides `activeTurnUuid`. Requests for a child's tool use (`control_request` with `tool_use_id`) use the same turn.
  - A tool result frame whose `tool_use_result.isAsync` is true does not close the row: the call joins the open agents (`openAgents[id] = (turn, taskId: nil, lastText: nil)`), and `toolUses[id]` is kept.
  - `toolParents`, `toolTurns` and `toolUses` of open agents live for the session: `finish` no longer clears `toolParents`.
  - An assistant `text` block whose frame's parent is an open agent records `lastText` for that agent.
  - Decode `origin.kind` into `ResultFrame.originKind`.
- [ ] **Step 4: Run; expect PASS. Also run** `swift test --filter "ClaudeEventsTests|ClaudeSubAgent"` — existing assertions that relied on `toolParents` being cleared at the turn's end are updated only if the new behaviour is the spec's (say so in the report).
- [ ] **Step 5: Commit** — `feat(claude): background agents stay open past their turn and keep it`.

### Task 3: Tracker: how an agent ends

**Files:**
- Modify: `Sources/ClaudeAdapter/ClaudeEvents.swift`
- Test: `Tests/ClaudeAdapterTests/ClaudeOpenAgentTests.swift`

**Interfaces:**
- Consumes: `replay(_:sends:)`, `openAgentIds` (Task 2).
- Produces: `ClaudeTurnTracker.hasHeldCloses: Bool`; `mutating func releaseHeldCloses() -> [AdapterEvent]`; `mutating func closeOpenAgents(status: String) -> [AdapterEvent]` (releases held closes first, then closes every open agent with that status; `openAgentIds` is then empty). `processExited` calls `closeOpenAgents(status: "stopped")` before its own events.

- [ ] **Step 1: Write the failing tests:**
  - `notificationsCloseAgentsWithTheirReport` (parallel, with `releaseHeldCloses()` called wherever `hasHeldCloses` is true after a frame, to stand in for the timer): agent `toolu_01FE3V…` closes `completed` with `output` equal to its last child text (line 41's text), agent `toolu_015sKC…` closes `completed` with `output` equal to line 57's text; each close has `agent: true` and the first turn's id; `openAgentIds` goes 2 → 1 → 0.
  - `aStoppedNotificationClosesAsStopped` (stopped): one close, status `stopped`, `output` the child text at line 40 (the agent's last text before the notification).
  - `aForegroundAgentLeftByAStoppedTurnIsClosed`: inline frames: a foreground Agent call (no `isAsync` result), then an interrupt requested and an error result: the agent row closes `stopped` before the `turn.finished`; with an unrequested error result it closes `failed`. A background agent open at that moment is not closed.
  - `shellNotificationsProduceNothing` (shell-wake): no event has `agent: true`; the `task_notification` line produces no event.
  - `aMissedNotificationClosesAtTheNextLiveTaskFrame`: the parallel frames with line 44 removed: agent `toolu_01FE3V…` is closed `completed` when line 58 (the next `background_tasks_changed`) is translated, `output` its last text.
  - `aCompletedCloseIsHeldUntilTheNextTurnBegins`: parallel, no manual release: the close of `toolu_01FE3V…` is not emitted at line 44 (`hasHeldCloses` true after it), and is emitted when line 49 (the next top-level `stream_event`) is translated, after that frame's first event. Task 4 puts the runtime acknowledgement first. A `stopped` close is never held.
  - `aCloseDuringARunningTurnIsNotHeld`: a completed notification for an open agent translated while a turn is active is emitted at once.
  - `exitClosesOpenAgentsAsStopped`: parallel to line 30, then `processExited(status: "1")`: both agents close `stopped` before the `connection.changed` event.
- [ ] **Step 2: Run; expect failures.**
- [ ] **Step 3: Implement:**
  - `task_started` with `task_type == "local_agent"` and a `tool_use_id` that is an open agent records its `task_id`.
  - `task_notification` naming an open agent closes it: status `completed` → `completed`, `stopped` → `stopped`, anything else → `failed`; `output` is the agent's `lastText` if any, else `summary`. With no turn active and status `completed` the close is held, not returned. A notification for any other id produces nothing.
  - `background_tasks_changed`: the open agents whose `task_id` is known and absent from the frame's `local_agent` tasks are marked missing; at the next `background_tasks_changed` or `result`, a missing agent not yet closed closes `completed` (output as above). A task absent with an unknown `task_id` is never marked.
  - Held closes are released, in order, by: the next top-level `stream_event` or `assistant` frame (after its first event; Task 4 makes that the new turn's acknowledgement), a `result`, `closeOpenAgents`, or `releaseHeldCloses()`.
  - At a `turn.finished` with outcome `cancelled` or `failed`, a foreground agent of that turn still `inProgress` (an Agent/Task use with no result and no `isAsync` launch) closes `stopped` (cancelled) or `failed`, before the finish.
- [ ] **Step 4: Run; expect PASS** (`swift test --filter ClaudeOpenAgentTests`).
- [ ] **Step 5: Commit** — `feat(claude): agents end at their notification, a missed one at the next task list`.

### Task 4: Tracker: whose turn it is

**Files:**
- Modify: `Sources/ClaudeAdapter/ClaudeEvents.swift`
- Create: `Tests/ClaudeAdapterTests/ClaudeTurnOwnerTests.swift`

**Interfaces:**
- Consumes: `replay(_:sends:)` (Task 2), held closes (Task 3).
- Produces: `ClaudeTurnTracker.pendingSendUuid: String?` (a send written whose replayed frame has not been seen); `ClaudeTurnTracker.sendAcknowledged: Bool` (the pending send's turn has begun); `beginTurn(uuid:)` keeps its signature with the new meaning below; `ClaudeTurnTracker.makeTurnId: @Sendable () -> String` (default `UUID().uuidString.lowercased()`, settable in tests for stable ids).

- [ ] **Step 1: Write the failing tests** in `ClaudeTurnOwnerTests.swift` (each counts `turn.acknowledged` and `turn.finished` events and reads their ids and payloads):
  - `theParallelRecordingHasOneSentAndTwoRuntimeTurns`: one send at line 0. Two `turn.acknowledged` events with `origin: runtime` (at lines 49 and 63), each followed at once by the held `turn.state_changed` from its `init`; three `turn.finished`, the first naming the sent uuid with no `origin`, the other two naming the runtime ids with `origin: task-notification`. With held closes (Task 3): agent `toolu_01FE3V…`'s close comes right after the first runtime acknowledgement.
  - `theShellWakeRecordingHasOneRuntimeTurn`: one runtime acknowledgement, two finishes; no `agent: true` event.
  - `aSendThatMeetsAWakeUpIsOneTurn` (send-meets-wake, sends at lines 0 and 22): no `origin: runtime` acknowledgement at all; exactly two `turn.finished`, naming the first and the second sent uuids; every event from line 22 to line 46 carries the second uuid; the result at line 36 produces no `turn.finished`; `sendAcknowledged` becomes true at line 24 (the wake-up's first top-level frame); `pendingSendUuid` is nil after line 39.
  - `aTaskThatEndsDuringATurnStartsNoTurn` (task-ends-during-turn, sends at 0 and 19): two finishes, no runtime acknowledgement, line 34 produces nothing.
  - `aResultWithNoTurnBegunProducesNothing`: after a finished turn, a lone `result` frame (any subtype) produces no event.
  - `aSendAdoptsARuntimeTurnAlreadyBegun`: parallel to line 50 (the first runtime turn has begun), then `beginTurn(uuid: "owner")`, then the rest to line 56: events from line 53 carry `owner`; line 56 (a result naming no uuid, `origin.kind` set) produces no `turn.finished`; a later result naming `owner` finishes it. Build that last result inline.
  - `aStopWhileASendWaitsEndsTheTurnAtTheNextResult`: `beginTurn(uuid: "owner")`, `markInterruptRequested()`, then a runtime-shaped turn's frames and a result naming no uuid: one `turn.finished` naming `owner` with outcome `cancelled`.
  - `aParentedFrameNeverAcknowledgesASend`: with a send pending, a child `assistant` frame (parent set) leaves `sendAcknowledged` false; the following top-level `stream_event` sets it.
- [ ] **Step 2: Run; expect failures** (`swift test --filter ClaudeTurnOwnerTests`).
- [ ] **Step 3: Implement:**
  - `beginTurn(uuid:)`: sets `pendingSendUuid` and `activeTurnUuid` to `uuid`, `sendAcknowledged` false, resets the per-turn state as today. If a runtime turn is active it is adopted: its remaining frames become the owner's turn's (the coordinator refuses that runtime row, D-263).
  - `init` with no turn active and no send pending: its `turn.state_changed` is held until the turn's owner is decided; with a send pending, emitted at once under the send's uuid.
  - The first top-level `stream_event` or `assistant` frame (no `parent_tool_use_id`) with no turn active and no send pending begins a runtime turn: a new id from `makeTurnId`, `turn.acknowledged` with `origin: runtime`, the held `init` event, the held closes, then the frame's own events. A replayed user frame never begins one.
  - With a send pending and not acknowledged: the replayed frame naming the uuid, any top-level `stream_event`, `assistant` or `init`, or a result naming the uuid acknowledges it. The replayed frame naming the uuid clears `pendingSendUuid`.
  - `result`: with no turn active, nothing (and the held state is reset). With a send pending, a result naming another uuid or none does not finish the turn unless an interrupt was requested (then it finishes `cancelled`); per-message state (`blocks`, `unfinished`, failed uses) is reset either way. A runtime turn's finish payload carries `origin` (`originKind ?? "runtime"`).
  - `markInterruptRequested` is reset by `beginTurn` and by a runtime turn beginning.
- [ ] **Step 4: Run; expect PASS. Then run** `swift test --filter "ClaudeEventsTests|ClaudeAdapterTests|ClaudeSubAgent|ClaudeOpenAgent"`; update only tests that pinned the old "every result finishes the active turn" behaviour, and list them in the report.
- [ ] **Step 5: Commit** — `feat(claude): wake-up turns are runtime turns, folded into a pending send`.

### Task 5: Adapter: acknowledgement, release timer, stop, refusal, requests

**Files:**
- Modify: `Sources/ClaudeAdapter/ClaudeAdapter.swift`, `Tests/ClaudeAdapterTests/Fixtures/fake-claude.py`
- Test: `Tests/ClaudeAdapterTests/ClaudeAdapterTests.swift` (or a new `ClaudeOpenWorkAdapterTests.swift`)

**Interfaces:**
- Consumes: everything the tracker produces in Tasks 2–4; `admitSend` (Task 1).
- Produces: `ClaudeAdapter.stopOpenWork(_:)`, `ClaudeAdapter.admitSend(_:input:)`; the fake's replay mode, used again in Task 6: a user message whose text is `replay <fixture>`, optionally followed by ` pause <n>[,<n>…]`, emits (with no pause, the whole fixture; otherwise) the fixture's lines from 0 up to the first pause; each later stdin line (a user message, or a control request, which it answers with success as today) emits up to the next pause, then to the end; afterwards it keeps answering stdin until EOF. The k-th user message's uuid replaces, in every emitted line, the uuid of the fixture's k-th replayed owner message. The fake writes no transcript in this mode.

- [ ] **Step 1: Write the failing tests** (fake in replay mode; read the adapter's `events()`):
  - `aSendIsFoldedIntoTheWakeUpThroughTheAdapter`: replay of `subagent-background-parallel` paused at 30 (the first turn has ended; child frames and the wake-up follow), then a second `sendTurn`: it returns a receipt naming its own uuid; no `turn.acknowledged` with `origin: runtime` is emitted for the first wake-up (lines 45–56); the first event carrying the new uuid and no `parentNativeItemId` comes from line 49 or later.
  - `heldClosesAreReleasedWithinTwoSeconds`: a fixture cut (inline frames written to a temporary file the fake can read) that ends with a completed `task_notification` and no wake-up turn: the agent's close arrives between 1.5 s and 3 s after the notification.
  - `stopOpenWorkInterruptsOnlyWithAgentsOpen`: with no open agent, `stopOpenWork` sends no control request (check `FAKE_CLAUDE_LOG`); after replaying `subagent-background-stopped` paused at 43, it sends one `interrupt`, the fake then emits the rest, and the agent closes `stopped`; a turn finished later is not marked cancelled by it.
  - `aRestartingSendIsRefusedWhileAgentsRun`: with one open agent, `admitSend` with a changed `additionalDirectories` throws reason `open_work` and `openWork: 1`; with the same settings it returns; `sendTurn` with the changed settings throws the same refusal and writes nothing to the fake (no restart: the process id is unchanged).
  - `anAgentsEndResolvesItsPendingRequest`: inline frames: an open agent, a `control_request` `can_use_tool` whose `tool_use_id` is a child of that agent, then the agent's `task_notification` with status `stopped`: a `runtime.request_resolved` event names that request with `source: agent_ended`, and `respond` to it then throws `staleRuntimeRequest`.
  - `aRestartClosesOpenAgents`: open agents cannot reach a restart through `sendTurn` (refused), so call the restart path through a send that changes the model with no agents open, and assert no `agent` close is emitted; then cover the close itself in the tracker test `exitClosesOpenAgentsAsStopped` (already Task 3). Name this split in the report.
- [ ] **Step 2: Run; expect failures.**
- [ ] **Step 3: Implement in `ClaudeAdapter`:**
  - `handle`: resume the ack waiter when the tracker's `sendAcknowledged` flips to true (replacing the frame-kind switch); after each frame, if `hasHeldCloses` and no release is scheduled for the session, schedule one that sleeps 2 s and yields `releaseHeldCloses()` (dropped if the session's tracker is gone or changed generation).
  - For each emitted agent close (`tool.completed`, `agent: true`, status not `inProgress`), drop the pending requests whose `toolUseId` has `tracker.agent(of:)` equal to that agent and emit `runtime.request_resolved` with `source: agent_ended` for each.
  - Factor the restart decision out of `sendTurn` into `needsRestart(id:wanted:) async -> Bool`. `admitSend` and `sendTurn` throw the `open_work` refusal when it is true and the tracker has open agents.
  - `stopOpenWork(ref)`: returns when there is no live session or no open agent; marks an interrupt requested only when a turn is active; sends the `interrupt` control (`cancel_queued: true`, 15 s) and maps a failure to `cancellationUnconfirmed`.
  - `restart(…)`: yields the old tracker's `closeOpenAgents(status: "stopped")` before dropping it.
- [ ] **Step 4: Implement the fake's replay mode**, then run the tests; expect PASS (`swift test --filter "ClaudeAdapterTests|ClaudeOpenWork"`).
- [ ] **Step 5: Commit** — `feat(claude): stop open work, refuse a restart under it, resolve an ended agent's requests`.

### Task 6: The recordings through the coordinator, and the records

**Files:**
- Create: `Tests/CoordinatorTests/ClaudeRuntimeTurnTests.swift`
- Create: `docs/decisions/D-NNN-claude-runtime-turns.md` (number from `Scripts/docs-index.sh --next` at the pull request), `docs/verification/2026-11-20-claude-runtime-turns.md`
- Modify: `docs/milestones.md`, `AGENTS.md` (the `ClaudeAdapter` line: the tracker owns open agents and turn ownership), `docs/decisions/` nothing else

**Interfaces:**
- Consumes: the fake's replay mode (Task 5), `Harness` and `fakeClaudePath` (`Tests/CoordinatorTests/SessionTests.swift`), the Claude connection setup other coordinator tests use.

- [ ] **Step 1: Write the tests** (a real `ClaudeAdapter` on the fake, a store, the event collector):
  - `theParallelRecordingMakesThreeTurnsAndCountsItsAgents`: send `replay subagent-background-parallel.jsonl`, wait for the third `turn.finished`. The thread has three turn rows: the sent one (`origin` nil) and two with `origin` `task-notification`, all `completed`; both agent rows are in the first turn, `completed`, every child row under its agent and in the first turn; the first turn's published `openWork` values, in order, are 1, 2, 1, 0; no turn is left unfinished.
  - `theStoppedRecordingEndsStoppedWithNoTurnActive`: send `replay subagent-background-stopped.jsonl pause 43`, wait for the first `turn.finished`, then call the coordinator's `turn.interrupt` for the thread: the agent row is `stopped`, the turn's `openWork` is 0, no turn is active.
  - `theShellWakeRecordingMakesOneRuntimeTurn`: two turn rows, one with `origin` `task-notification`; `openWork` never above 0.
  - `aSendThatMeetsAWakeUpMakesNoRuntimeRow`: send `replay send-meets-wake.jsonl pause 22`, wait for the first `turn.finished`, send a second message: two turn rows, no runtime row; the wake-up's text and the answer are both items of the second turn; the second turn is `running` until the last result, then `completed`; at no point are two turns unfinished (check after every event).
  - `aTaskThatEndsDuringATurnMakesNoRuntimeRow`: pauses at 19 for the second send; two rows; no display item for line 34.
  - `aSendDuringOpenWorkWithNoTurnIsAccepted`: parallel paused at 30 (first turn ended, agents open), a plain second send is accepted and makes a turn row.
  - `aRestartingSendDuringOpenWorkIsRefused`: parallel paused at 30, change the thread's extra directories (through the command the existing coordinator tests use for a Claude restart) and send: refused with `open_work`, no new turn row, no user item, and the fake's process id unchanged.
- [ ] **Step 2: Run; fix only what the tests show** (each fix goes in the file it belongs to, and the report names it).
- [ ] **Step 3: Write the decision** (one bullet in the log's style, `amends D-263`): what the tracker does (open agents, late frames, ends and the missed end, the 2 s hold for "at rest", runtime turns, the fold and the adoption, empty results, the acknowledgement), the `open_work` refusal through `admitSend`, `stopOpenWork` by interrupt, the SQL count and index, request clean-up, and what is still not known (the spec's "Not known" items this change touches). **The gate record** lists the commands run and their counts. **Milestones**: the Claude adapter's open work is fixture-tested.
- [ ] **Step 4: Full verification:** `swift build --build-tests`, `swift test` (whole suite), `swift format lint --strict --recursive Sources Tests Apps Package.swift`, `Scripts/docs-index.sh --check`.
- [ ] **Step 5: Commit** — `test(coordinator): the Claude recordings through the store; docs: D-NNN`.
