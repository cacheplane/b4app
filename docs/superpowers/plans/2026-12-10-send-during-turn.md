# Sending during a turn: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The owner can send while a turn runs: the message joins the running turn as a user item, and if the runtime starts a turn of its own for it instead, that turn gets its row and the item moves to it.

**Architecture:** A new adapter method, `steer`, beside `sendTurn`. The coordinator's `turnSend` stores the message on the active turn and steers instead of refusing with `turn_active`. Each adapter reports what the runtime did with the message through events it already has: an echo of the user item (linked by its client id), or a sent turn's `turn.acknowledged` naming the item (`userItemId`), from which the session service makes the row and moves the item. The phone's pending send settles by the message, not the turn.

**Tech Stack:** Swift 6, Swift Testing, PostgreSQL (coordinator tests), Python fakes.

**Spec:** `docs/superpowers/specs/2026-11-19-runtime-turns-and-open-work-design.md`, "Sending during a turn" (revised 2026-12-10), and the gate record `docs/verification/2026-12-10-mid-turn-send-recordings.md` with its six fixtures.

**Base:** this branch, `blove/send-during-turn`, which holds PRs 249 (Claude), 252 (Codex) and 254 (transcript and composer) merged locally. Before the PR opens, main is merged in once those three are on it.

## Global Constraints

- "A send while a turn is `running` or `waiting_for_user` makes no turn row. The message is stored as a user item of the active turn and handed to the adapter's new `steer(ref, turn, text, itemId)`."
- "A send while a turn is `submitting`, `stopping` or `reconciling` is still refused." So is any send to an adapter that cannot steer (B4): `turn_active`, as today, with nothing stored.
- Codex: `turn/steer` with `expectedTurnId` and `clientUserMessageId` = the app's item id. On `-32600` "no active turn to steer", fall back to `turn/start`. On `-32600` "expected active turn id … but found …", never fall back: it is a refused send.
- Claude: write the user frame with the item id as its uuid. A replay of a steered uuid while a turn runs is a user item of that turn; one after the turn's `result` opens a sent turn acknowledged under that uuid. Decide only from what comes back.
- The session service is the only writer of turns and items, and only the event stream makes a new turn row for a steered message, never `steer`'s return value. Never two unfinished turns on a thread.
- A Codex reply abandoned by a steer (started, never completed) is completed by the adapter at the turn's end, so no message is left streaming.
- "A turn's later messages are drawn below its first, above the line, in the order sent. The answer is the turn's last message with text, as today."
- Idempotency: a retried send with the same `operationId` makes nothing new, whether it made a turn or a steered item.
- No migration: the steered item keeps its `operationId` in its payload.
- Secrets never in arguments, results, logs or UI state. Fixtures are not edited. Live tests opt-in only.
- `swift format lint --strict --recursive Sources Tests Apps Package.swift` clean; `Scripts/docs-index.sh --check` passes; one decision file (number from `Scripts/docs-index.sh --next` at PR time), a gate record, a milestones line, and an AGENTS.md sentence.

## Review Focus

1. A Claude steer cancelled by Stop (`cancel_queued: true`) is never replayed: the item stays on its turn, drawn as sent, and its uuid must not linger to capture a later replay. — Task 3 test `aStopClearsSteeredUuids`.
2. A steer the adapter refuses after the item is stored: the item reads "Not sent." (D-270's rule, per item) and the Mac restores the draft. — Task 2 test.
3. The phone's pending bubble and its settle step when the first message is already on the turn: the steered send must not read "Not sent" or vanish early. — Task 6 tests.
4. A steer into a runtime wake-up turn (origin set) behaves like one into a sent turn. — Task 2 test.
5. The steered message's echo arriving before `steer` returns (Codex answers in milliseconds) links to the stored item, never a second row. — Task 4 test.

---

### Task 1: The adapter seam and the send result

**Files:** `Sources/WorkspaceProtocol/Adapter.swift` (after `stopOpenWork`, ~:211, defaults ~:214-228), `Sources/WorkspaceProtocol/Commands.swift:466-480` (`TurnSend.Result`), `Tests/WorkspaceProtocolTests/` (decode test).

**Interfaces — Produces:**
- `var canSteer: Bool { get }` on `AgentAdapter`, default `false`.
- `func steer(_ ref: NativeSessionRef, turn: ActiveTurnRef, text: String, itemId: String) async throws`, default throws `WorkspaceError(.unsupportedCapability, …)` worded like `stopOpenWork`'s.
- `TurnSend.Result.itemId: String?` (nil for a send that made a turn), decoded leniently.

- [ ] Test: a `TurnSend.Result` JSON without `itemId` decodes with nil; with it, round-trips.
- [ ] Implement; `swift build --build-tests` (every double compiles through the defaults).
- [ ] Commit `feat(protocol): an adapter can steer a running turn`.

### Task 2: The coordinator steers instead of refusing

**Files:** `Sources/Coordinator/SessionService.swift` (`turnSend` :895-921, `assertNoActiveTurn` :980, `turnAcknowledged` handling ~:1462, `environmentItem` ~:1752), `Sources/Coordinator/HubSync/RelayExecutor.swift` (`turnLookup` ~:207), `Sources/WorkspaceStorage/WorkspaceDatabase.swift` (a user item by `payload->>'operationId'`), tests in `Tests/CoordinatorTests/` (new `SteerTests.swift`, using a steer-recording double built like `SessionTests`' `InjectingAdapter`).

**Interfaces — Consumes:** Task 1. **Produces** (for Tasks 3–4, their events): `turn.acknowledged` with `payload.userItemId` and no origin makes a sent turn row and moves that item; a `messageCompleted` user item whose `clientId` names a stored item links to it.

Rules:
- In `turnSend`, before the active-turn refusal: active turn `running` or `waitingForUser`, its `nativeTurnId` known, and `adapter.canSteer` → store a user item on it (payload `text`, `operationId`), publish it, call `steer`, return `Result(turn: active, itemId:)`. Otherwise refuse as today.
- If `steer` throws: keep the item, mark it unsent (payload `"notSent": true`, drawn "Not sent." by the transcript in Task 6), publish, rethrow so the Mac restores the draft (D-190).
- Idempotency: at both `db.turn(operationId:)` checks, also look up a user item by `operationId`; if found, return its turn and id.
- Echo: a user `messageCompleted` whose `clientId` names an item of the thread sets that item's `nativeItemId` (and moves it to the echo's turn if it differs) and stores nothing new; this runs before the `unlinkedUserItem` fallback.
- `turn.acknowledged` with `userItemId`, no origin, a native turn id the store doesn't know, and no unfinished turn: insert a turn (`operationId` = the item's, `status: running`, `submission: acknowledged`), move the item to it, publish the item then the turn. With an unfinished turn present: log and make no row (the existing guard).
- `RelayExecutor.turnLookup`: a send whose `operationId` is a steered item's answers `found` with the item's current turn.

- [ ] Tests (fail first): `aSendDuringARunningTurnStoresOneItemAndNoTurn` (one user item on the active turn, `steer` called with its id, no new turn); `aSendWhileWaitingForYouSteersToo`; `submittingStoppingAndReconcilingStillRefuse` (`turn_active`, nothing stored); `anAdapterThatCannotSteerStillRefuses`; `aRetriedSteerMakesNothingNew`; `aRefusedSteerLeavesTheItemNotSent`; `anEchoWithTheClientIdLinksTheItem`; `anAcknowledgementNamingTheItemMakesItsTurnAndMovesIt` (after the first turn's finish: two turns, the item on the second, never two unfinished); `aSteerIntoARuntimeTurnStaysOnIt`; relay `turnLookup` finds a steered send.
- [ ] Implement; `swift test --filter "SteerTests|SessionTests|RuntimeTurnTests|RelayExecutor"` with `B4APP_TEST_POSTGRES_DIR`.
- [ ] Commit `feat(coordinator): a send during a running turn steers it`.

### Task 3: Claude steers

**Files:** `Sources/ClaudeAdapter/ClaudeAdapter.swift` (beside `sendTurn` :415-472; interrupt :531), `Sources/ClaudeAdapter/ClaudeEvents.swift` (`ClaudeTurnTracker`: `.user` replay handling ~:421-429, `finish` :662-684), `Sources/ClaudeAdapter/ClaudeStream.swift` (`ResultFrame` :193, :273), `Tests/ClaudeAdapterTests/`, `Tests/ClaudeAdapterTests/Fixtures/fake-claude.py`.

**Interfaces — Produces:** `ClaudeTurnTracker.noteSteer(uuid:)`; `ResultFrame.userMessageUuids: [String]`.

Rules:
- `canSteer` true. `steer` writes `ClaudeStream.userMessage(text:uuid: itemId)` to the live session only (no restart; a session that isn't running throws), calls `noteSteer`, and waits for no acknowledgement. It never touches `pendingSendUuid`, `sendAcknowledged` or the ack waiters.
- A replay (`isReplay`) whose uuid is steered: with a turn running, emit a user `messageCompleted` with `itemId` and `clientId` = the uuid, under the active turn, and forget the uuid. With no turn running, begin a sent turn under that uuid (as `beginTurn` does, not runtime), emit `turnAcknowledged` with `userItemId`, release the held `init`, then the user echo.
- `finish` drops from the steered set any uuid the result lists in `user_message_uuids`. Stop's interrupt (`cancel_queued`) clears the set.
- `fake-claude.py`: `replay <recording> steer <line>` writes nothing new itself; the test writes the second frame when the fake reaches the line (follow the existing `pause` mechanism).

- [ ] Tests (fail first), tracker replays: `steerMidTurn` (`steer-mid-turn.jsonl`: one `turnFinished`, a user echo for the steered uuid under the first turn, no runtime acknowledgement); `steerTurnEndsFirst` (`steer-turn-ends-first.jsonl`: first finish, then `turnAcknowledged` under the steered uuid with `userItemId` and no origin, the init released, finish at the last result); `aStopClearsSteeredUuids`; `aResultListingTheUuidForgetsIt`; adapter test through the fake: `steer` writes the frame with the item id. The seven earlier Claude recordings' tests still pass.
- [ ] Implement; `swift test --filter ClaudeAdapterTests`.
- [ ] Commit `feat(claude): a message sent during a turn joins it or opens its own`.

### Task 4: Codex steers

**Files:** `Sources/CodexAdapter/CodexAdapter.swift` (beside `sendTurn` :368-407), `Sources/CodexAdapter/CodexAgents.swift` (`noteSend` :40, `sendFailed` :42, `turn/started` handling), `Sources/CodexAdapter/CodexEvents.swift` (user items carry `clientId`; abandoned messages), `Tests/CodexAdapterTests/`, `Tests/CodexAdapterTests/Fixtures/fake-codex.py`.

**Interfaces — Produces:** `CodexAgentTracker.noteSend(threadId:itemId:)` (pending sends a FIFO of optional item ids per thread); `turn/started` for a queued item carries `payload.userItemId`.

Rules:
- `canSteer` true. `steer` sends `turn/steer` `{threadId, input: [{type: text, text}], expectedTurnId, clientUserMessageId: itemId}`. A steer is never counted as a pending send.
- `-32600` whose message is "no active turn to steer": `noteSend(threadId, itemId)` and the `turn/start` body (as `sendTurn`). `-32600` "expected active turn id …": throw a refusal (the coordinator marks the item not sent). Match on the message text, as `openElsewhere` does (D-264).
- A `userMessage` item's `clientId`, when present, goes on the event as `clientId`.
- The translator remembers each turn's agent messages started and not completed; at `turn/completed` it emits `messageCompleted` for each (streamed text, `"abandoned": true`) before `turnFinished`.
- `fake-codex.py`: a `steer` mode answering `turn/steer` as recorded (join, the two errors), driven from the recordings.

- [ ] Tests (fail first): replays of `steer-mid-turn` (the echo carries `clientId`; one `turnFinished`), `steer-near-end` (two final messages, the last is the answer), `steer-first-delta` (the abandoned message completed before `turnFinished`), `steer-after-turn` (fallback `turn/start`, its `turn/started` carrying `userItemId` and no runtime origin; the wrong-turn error refused, no `turn/start`); `CodexAgentTrackerTests.aSteerIsNotAPendingSend`. The earlier Codex tests still pass.
- [ ] Implement; `swift test --filter CodexAdapterTests`.
- [ ] Commit `feat(codex): a message sent during a turn steers it`.

### Task 5: Through the store, from the recordings

**Files:** `Tests/CoordinatorTests/ClaudeRuntimeTurnTests.swift`, `Tests/CoordinatorTests/CodexRuntimeTurnTests.swift`.

- [ ] Tests: each mid-turn recording (Claude and Codex) through the real adapter and a session service with a store, the second message sent through `turnSend` at the recorded point: one turn row, two user items on it in order, no runtime row, the turn ends once. Claude's ends-first and Codex's after-turn recordings: two sent turns, no runtime row, the second message's item on the second turn, never two unfinished turns. Codex's first-delta: no item left streaming after the finish.
- [ ] Run with `B4APP_TEST_POSTGRES_DIR`; fix what they find in Tasks 2–4's code.
- [ ] Commit `test(coordinator): sends during a turn, replayed from the recordings`.

### Task 6: Send during a turn, on the Mac and the phone

**Files:** `Sources/WorkspaceUI/ComposerView.swift` (`canSend`, `controls`, `turnNote`), `Sources/WorkspaceUI/SendState.swift` (`transcriptShows` ~:238-242, ~:312-315; `resolvePendingSends` ~:510-516), `Sources/WorkspaceUI/TranscriptView.swift` (the "Not sent." note for an item with `notSent`), tests in `Tests/WorkspaceUITests/`.

**Interfaces — Consumes:** PR 254's `ComposerView.controls(activeTurn:openWork:)`; Task 1's `Result.itemId`.

Rules:
- `controls`: an active turn that is `running` or `waitingForUser`, on a connection that can steer (not B4), gives `.sendAndStop`; `submitting`, `stopping`, `reconciling` keep `.stop`. `canSend` follows. Return sends.
- `turnNote` no longer says the draft waits while the turn can take a message; it keeps its words for the statuses that still refuse.
- Phone: a pending send settles when an item carrying its `operationId` is in the mirror (whatever its turn), or a turn with it; the pending bubble hides only then.
- A user item with `notSent` draws "Not sent." under it, as D-270's turn note.

- [ ] Tests (fail first): `controls` for each status and for B4; `turnNote`; the phone's pending steer stays pending while only the first message is on the turn and settles when its item arrives; `DenseTranscript` draws two user items, then the line, then the answer; a `notSent` item's note.
- [ ] Implement; `swift test --filter WorkspaceUITests`; build `B4App-macOS` and `B4App-iOS`.
- [ ] Commit `feat(ui): send while a turn runs`.

### Task 7: Docs, full suite, live check

**Files:** `docs/decisions/D-NNN-send-during-turn.md`, `docs/verification/2026-12-10-send-during-turn.md`, `docs/milestones.md`, `AGENTS.md` (SessionService: a send during a running turn steers it; the adapters' `steer`).

- [ ] Decision (amends D-263 and D-274; sixth part of the design): the rules above, what was recorded, and what was not (approvals, background agents, Stop after a steer).
- [ ] Full suite in CI's halves, lint, docs check, both app builds.
- [ ] Live, opt-in: `B4APP_LIVE_CLAUDE=1` and `B4APP_LIVE_CODEX=1` tests (`ClaudeSteerLiveTests`, `CodexSteerLiveTests`): a send through the adapter mid-turn joins the turn; the gate record says what was and was not seen.
- [ ] Commit `docs: a send during a running turn steers it (D-NNN)`.
