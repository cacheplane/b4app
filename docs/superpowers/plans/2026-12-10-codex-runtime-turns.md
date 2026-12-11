# Codex runtime turns and open work: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Change 4 of the runtime turns design. A Codex sub-agent becomes one agent row on the parent thread, with its steps under that row. The row stays open past the parent's turn and keeps the turn's `openWork` up until the agent ends. Stop ends it. A `turn/started` that nobody sent is marked as a runtime turn.

**Architecture:** A new pure state machine, `CodexAgentTracker` (`Sources/CodexAdapter/CodexAgents.swift`), sits between `CodexEventTranslator` and the event stream, in the same place `ClaudeTurnTracker` sits for Claude.
- It turns `subAgentActivity` items into one agent item.
- It re-addresses the child thread's items and requests to the parent thread and its root turn.
- It drops the child's turn events and deltas.
- It marks unsent turns as runtime.

`CodexAdapter` feeds it, tells it about sends, and implements `stopOpenWork` from its list of open child turns. The coordinator needs no change, because change 2 (D-263) already counts open work and makes runtime turn rows. The transcript learns to title an agent from `payload.title` and to draw the wait call as an ordinary step.

**Tech stack:** Swift 6, swift-testing, and the Python fake `Tests/CodexAdapterTests/Fixtures/fake-codex.py`.

**Spec:** `docs/superpowers/specs/2026-11-19-runtime-turns-and-open-work-design.md`: sections "Codex", "An agent's life", "Runtime turns", "Origin" and "Tests the plan must hold". The evidence is in `docs/verification/2026-11-19-live-sub-agent-recordings.md`.

**Base:** `origin/main`. This change does not depend on change 3 (PR 249, Claude). Both touch only their own adapter, plus `AGENTS.md` and `docs/milestones.md`, which merge by line.

## Global Constraints

- The agent item's native id is `agent:<agentThreadId>`. Its `type` is `subAgent`. Its payload has `agent: true`, `title` (the last `/` part of `agentPath`), `status` (`inProgress`, then `completed`, `failed` or `stopped`), `agentThreadId`, `agentPath`, and `output` (the agent's last `agentMessage` text) at the close.
- An agent item is sent as a `tool.started` event and closed with a `tool.completed` event. Only these two kinds recount open work. The first close wins, and any later close of the same agent is dropped.
- A child item is re-addressed:
  - `nativeIds.threadId` is the parent thread;
  - `nativeIds.turnId` is the root turn (`rootTurnId` from the child's `turn/started`, otherwise the turn the `started` activity arrived on);
  - its `item` payload gains `parentNativeItemId: "agent:<agentThreadId>"`.
  Native item ids are kept as they are.
- The child's `turn/started`, `turn/completed`, `thread/status/changed` and `item/agentMessage/delta` produce no event.
- `collabAgentToolCall` with `tool` `wait` stays an ordinary step, titled "Wait for agents".
- A `turn/started` on a parent thread with no send of the adapter's own outstanding on that thread carries `origin: "runtime"` in its `turn.acknowledged` payload. The sends that count as outstanding are `turn/start`, `review/start` and `thread/compact/start`.
- `stopOpenWork` sends `turn/interrupt` for each open child's current turn. It is safe to call when nothing is open.
- If a child sends anything before its `started` activity, that message is dropped and logged.
- Never edit the recordings (`*.jsonl`). Never edit an applied migration. This change adds none.
- Secrets never appear in logs. Log thread ids and kinds only, never text.
- `swift format lint --strict --recursive Sources Tests Apps Package.swift` must be clean, and `Scripts/docs-index.sh --check` must pass.
- Live tests are opt-in (`B4APP_LIVE_CODEX=1`) and never run in CI.

## Review Focus

1. A child's approval request must reach the owner. It is re-addressed to the parent thread, so it can be answered. If it is still pending when the agent ends, a `runtime.request_resolved` event (`source: "agent_ended"`) clears it.
2. A child turn ends `interrupted`, and later a `completed` activity arrives. The agent closes once, as `stopped`.
3. The Codex process exits while an agent is open. The tracker forgets its children. The coordinator's existing exit path closes the open work. No later event names a child.
4. Pending sends are counted correctly:
   - A `turn/start` that fails or times out without a turn does not leave a pending send behind, so the next real runtime turn is still marked runtime.
   - A `/compact` (whose answer has no turn id) uses up its pending send at its own `turn/started`.
5. Something arrives for a child thread before its `started` activity: an item, a request or a turn event. It produces no event: nothing is drawn on an unknown thread, and no turn changes.

---

### Task 1: `CodexAgentTracker`

**Files:**
- Create `Sources/CodexAdapter/CodexAgents.swift`.
- Create `Tests/CodexAdapterTests/CodexAgentTrackerTests.swift`.

**Interfaces (produced):**

```swift
public struct CodexAgentTracker: Sendable {
  public init()
  /// Translate one app-server message (through `CodexEventTranslator`) and apply the agent and origin rules.
  public mutating func process(_ message: RpcMessage, connectionId: String, generation: Int) -> [AdapterEvent]
  /// A request that starts a turn is about to be written on `threadId`.
  public mutating func noteSend(threadId: String)
  /// That request failed or timed out with no turn: forget one pending send on `threadId`.
  public mutating func sendFailed(threadId: String)
  /// Open children of `parentThreadId` whose current turn is known: (child thread id, child turn id).
  public func openChildTurns(parentThreadId: String) -> [(threadId: String, turnId: String)]
  /// Native request ids re-addressed from `agentThreadId`'s thread that are still pending.
  public func pendingRequests(ofAgent agentThreadId: String) -> [String]
  /// Agents closed by the last `process` call (agent thread ids); the adapter resolves their requests.
  public private(set) var closedByLastMessage: [String]
  /// Forget every child and pending send (process exit).
  public mutating func reset()
}
```

- [ ] **Step 1: Write the failing tests.** Each test feeds fixture lines through `process` (each line decodes as an `RpcMessage`, as `CodexEventsTests` already does).
  - `notAwaitedAgentOutlivesItsTurn` (`subagent-not-awaited.jsonl`):
    - Line 6 gives one `tool.started` with item id `agent:<child>`, type `subAgent`, `agent: true`, `title` `read_swift`, status `inProgress`, on the root thread and turn. Line 7 gives nothing.
    - Lines 8–10, 21 and 22 give no events.
    - The `turn.finished` from line 14 comes before the child items.
    - The child items from lines 15–20 carry the root thread, the root turn and `parentNativeItemId` `agent:<child>`.
    - Line 24 gives one `tool.completed` on `agent:<child>` with status `completed` and `output` equal to line 20's `agentMessage` text. Line 23 gives nothing.
  - `awaitedAgentClosesBeforeTheTurnEnds` (`subagent-run.jsonl`):
    - The agent's `tool.completed` comes at line 25, before the `turn.finished` at line 30.
    - The `collabAgentToolCall` `wait` items at lines 13 and 26 pass through unchanged, as ordinary tool events with no `agent` key.
  - `aChildInterruptedClosesTheAgentStoppedOnce`: a synthetic child `turn/completed` with status `interrupted` gives a `tool.completed` with status `stopped`. A later `completed` activity gives nothing. A child `failed` gives `failed`.
  - `aChildWithNoStartedActivityIsDropped`: an item, a `turn/started` and a server request on an unknown thread id, each passed through `process`, all give no event.
  - `aChildRequestIsReaddressed`: an `item/commandExecution/requestApproval` request on the child thread is re-addressed:
    - it gives `runtime.request_opened` with the parent thread id and the root turn id;
    - `pendingRequests(ofAgent:)` lists it;
    - a `serverRequest/resolved` naming it removes it.
  - `unsentTurnStartedIsRuntime`: `turn/started` with no `noteSend` carries `origin: "runtime"`. After `noteSend(threadId:)` the next one carries no origin, and the one after that does again. `sendFailed` cancels one `noteSend`. A child's `turn/started` is never marked, because it gives no event at all.
  - `openChildTurnsListsOnlyOpenAgents`: after line 10 of the not-awaited recording, it lists `(child, the child's turn id)`; after line 24, it lists nothing.
  - `resetForgetsChildren`: after `reset()`, a child item gives no event.
- [ ] **Step 2:** Run `swift test --filter CodexAgentTrackerTests`. Expected: the build fails, because `CodexAgentTracker` is not defined.
- [ ] **Step 3: Implement the tracker.**
  - Keep, per child thread: the parent thread, the root turn, the current child turn, the last `agentMessage` text, its pending request ids, and whether it is closed. Keep closed children so that late lines are recognised and dropped.
  - Keep a pending-send count per thread.
  - The `started` activity is handled at its `item/started`. Ignore its `item/completed`, unless no `item/started` was seen, in which case it starts the agent then.
  - The `completed` activity closes the agent at its `item/completed`.
  - A child's `item/agentMessage/delta` is dropped. Its `item/completed` `agentMessage` text is kept as the output.
  - Log through `CodexLog.logger("codex.agents")`, with ids only.
- [ ] **Step 4:** Run `swift test --filter CodexAgentTrackerTests` and `swift test --filter CodexEventsTests`. Expected: both pass.
- [ ] **Step 5:** Commit: `feat(codex): a sub-agent is one agent row on its parent, its steps under it`.

### Task 2: The adapter, Stop and the fake

**Files:**
- Modify `Sources/CodexAdapter/CodexAdapter.swift` (`handle`, `sendTurn`, a new `stopOpenWork`).
- Modify `Sources/CodexAdapter/CodexEvents.swift` (`snapshotItems`).
- Modify `Tests/CodexAdapterTests/Fixtures/fake-codex.py`.
- Create `Tests/CodexAdapterTests/CodexOpenWorkAdapterTests.swift`.

**Interfaces:**
- Consumes `CodexAgentTracker` (Task 1).
- Produces `CodexAdapter.stopOpenWork(_:)`, which replaces the protocol's default that throws `unsupportedCapability`.
- Produces three fake behaviours, each started by the turn's text:
  - `replay <name>` replays `Fixtures/<name>.jsonl`. It answers `turn/start` with the recording's first root turn id. It rewrites the recording's root thread id to the request's `threadId`. It skips the `thread/started` line. It sends the lines in order, about 20 ms apart.
  - `subagent` sends a `started` activity and a child `turn/started` (with `rootTurnId`), one child `commandExecution` `item/started`, and the parent's `turn/completed`. It then waits for a `turn/interrupt` naming the child turn. It answers with the child's `turn/completed` `interrupted`, then a `completed` activity on the parent. With `approve` as well, the child also sends a command approval request before the parent's turn completes.
  - `unsent` completes the sent turn, then sends a second `turn/started` and `turn/completed` on the same thread.

- [ ] **Step 1: Write the failing tests**, using the fake as `CodexAdapterTests` does.
  - `stopOpenWorkWithNothingOpenSendsNothing`: no error, and the `FAKE_CODEX_PARAMS` log has no `turn/interrupt`.
  - `stopEndsARunningSubAgent` (`subagent`): after the parent's `turn.finished`, the agent is still open. `stopOpenWork` sends `turn/interrupt` with the child thread and child turn. One `tool.completed` with status `stopped` follows, and nothing more for that agent.
  - `aPendingChildRequestResolvesWhenTheAgentEnds` (`subagent approve`): the child asks for approval, the stop ends the agent, and a `runtime.request_resolved` with `source` `agent_ended` names the request.
  - `aTurnNobodySentIsRuntime` (`unsent`): the first acknowledgement has no origin, and the second has `origin` `runtime`.
  - `aFailedSendLeavesNoPendingAck`: the fake refuses one `turn/start` (a new `FAKE_CODEX_TURN_FAIL_ONCE=1`); the next send's text is `unsent`. Its unsent turn is marked `runtime`.
  - `historyDrawsOneAgentRow`: `snapshotItems` over a `thread/turns/list` page holding both activity items and the `wait` call. The result is one agent item, `agent:<child>`, with status `completed`, plus the `wait` as it is. With only the `started` activity, the status is `inProgress`.
- [ ] **Step 2:** Run `swift test --filter CodexOpenWorkAdapterTests`. Expected: these fail. `stopOpenWork` throws `unsupported_capability`, and there is no origin.
- [ ] **Step 3: Implement.**
  - `handle` runs notifications and server requests through the tracker, keeping the existing pending-request bookkeeping and auto-decline. After each message it resolves the `closedByLastMessage` agents' still-pending requests: it removes them from `pendingRequests`, answers each one with its decline body, and yields `runtime.request_resolved` with payload `["source": "agent_ended"]`. `.exited` calls `reset()`.
  - `sendTurn` calls `noteSend` before writing `turn/start`, `review/start` or `thread/compact/start`. It calls `sendFailed` when that request throws, timeouts included.
  - `stopOpenWork` interrupts each of `openChildTurns(parentThreadId:)` and logs any failures. It never throws for "nothing open".
  - `snapshotItems` folds the activity pair into one agent item.
- [ ] **Step 4:** Run `swift test --filter CodexAdapterTests`, the whole target. Expected: everything passes.
- [ ] **Step 5:** Commit: `feat(codex): stop open sub-agents, mark unsent turns runtime, resolve an ended agent's requests`.

### Task 3: The coordinator replay and the transcript

**Files:**
- Create `Tests/CoordinatorTests/CodexRuntimeTurnTests.swift`, modelled on `RuntimeTurnTests` and the `Harness`, with a Codex connection on the fake.
- Modify `Sources/WorkspaceUI/DenseTranscript.swift`:
  - `startsAgent` is true for `payload.agent == true`, and for `collabAgentToolCall` except `tool == "wait"`;
  - `agentTitle` reads `payload.title` first;
  - `title(of:)` gives "Wait for agents" for the wait call;
  - `toolTypes` gains `subAgent`.
- Test file: the existing transcript test file that holds the `agentTitle` and `isAgent` tests.

**Interfaces:**
- Consumes the fake's `replay` and `subagent` behaviours (Task 2).

- [ ] **Step 1: Write the failing tests.**
  - `notAwaitedRecordingThroughTheStore` (`replay subagent-not-awaited`):
    - one turn row, origin nil, finished `completed`;
    - one agent item, `agent:<child>`, title `read_swift`, `completed` at the end, in that turn;
    - three child items (`agentMessage`, `commandExecution`, `agentMessage`) under it, in that turn;
    - the open-work series for the turn is `[1, 0]`, and the turn's `finished` event comes while it is 1;
    - `Attention.state` is `working` between the turn's finish and the agent's close;
    - no runtime turn row.
  - `awaitedRecordingThroughTheStore` (`replay subagent-run`): open work `[1, 0]`, back to 0 before the turn finishes; the `wait` item is a step with no `agent` key.
  - `stopWithAgentOpenAndNoTurn` (`subagent`): after the turn finishes, `turn.interrupt` on the thread succeeds. The agent row ends `stopped`, open work is 0, and no turn is active.
  - Transcript tests:
    - `codexAgentRowIsTitledFromPayload`: the agent row reads "Agent: read_swift".
    - `waitCallIsAStepNotAnAgent`: a `collabAgentToolCall` `wait` with no children is no agent, and its title is "Wait for agents".
- [ ] **Step 2:** Run `swift test --filter "CodexRuntimeTurnTests|DenseTranscript"`. Expected: the transcript tests fail. The coordinator tests may already pass after Task 2, which is fine, since they are the change's end-to-end evidence.
- [ ] **Step 3:** Make the `DenseTranscript` edits.
- [ ] **Step 4:** Run the same filter. Expected: everything passes.
- [ ] **Step 5:** Commit: `test(coordinator): the Codex recordings through the store; feat(ui): a Codex agent row and the wait step`.

### Task 4: Live check and docs

**Files:**
- Create `Tests/CodexAdapterTests/CodexOpenWorkLiveTests.swift`, enabled by `B4APP_LIVE_CODEX`.
- Create `docs/decisions/D-NNN-codex-runtime-turns.md`. Take the number from `Scripts/docs-index.sh --next` when the PR is opened.
- Create `docs/verification/2026-12-10-codex-runtime-turns.md`.
- Modify `docs/milestones.md` and `AGENTS.md` (the `CodexAdapter` sentence names `CodexAgentTracker`).

- [ ] **Step 1: Write the live tests.**
  - `aSubAgentNotWaitedForOutlivesItsTurn`: ask Codex to spawn one sub-agent that runs `sleep 15` and reports, without waiting for it. The parent's `turn.finished` comes before the agent's `tool.completed`, which has status `completed` and a non-empty `output`.
  - `stopEndsARunningSubAgent`: the same with `sleep 300`. `stopOpenWork` leads to a `stopped` close within 60 s.
  - The gate record notes what these show that no recording has: a stop, and whether a parent turn starts at the child's end.
- [ ] **Step 2:** Run `B4APP_LIVE_CODEX=1 swift test --filter CodexOpenWorkLive` if Codex is signed in. Record the result, or why it did not run, in the gate record.
- [ ] **Step 3: Write the docs.**
  - The decision (amends D-263 for Codex) records:
    - the tracker;
    - the `subAgent` type;
    - kept native ids;
    - re-addressed child requests;
    - the pending-send rule for runtime origin;
    - the rulings made while building.
  - The gate record lists the tests and the live result.
  - Milestones say fixture-tested, or live-tested.
- [ ] **Step 4:** Run `swift format lint --strict --recursive Sources Tests Apps Package.swift`, `Scripts/docs-index.sh --check`, and the full suite in CI's two halves (`B4APP_TEST_POSTGRES_DIR` set). Expected: all clean and passing.
- [ ] **Step 5:** Commit: `test(codex): live sub-agent outlives its turn and stops on Stop; docs: D-NNN`.
