## 2026-12-10: Codex runtime turns and open work (D-271)

The fourth part of the runtime turns design: the Codex adapter draws a sub-agent as one agent row on its parent thread, keeps it open past the turn that spawned it, marks a turn Codex started itself as a runtime turn, and stops open work. Live run against Codex on this Mac, signed in with ChatGPT.

### Tests added in the change

- `Tests/CodexAdapterTests/CodexAgentTrackerTests.swift` (the tracker on the recordings and on built messages), `CodexOpenWorkAdapterTests.swift` (the adapter through the fake's `replay`, `subagent` and `unsent` behaviours, and `stopOpenWork`).
- `Tests/CoordinatorTests/CodexRuntimeTurnTests.swift`: the not-awaited and awaited recordings through the coordinator's store (opened < finish < closed for the first, opened < closed < finish for the second, open-work series `[1, 0]` after the turn's own 0), and a stop with an agent open and no turn.
- `Tests/WorkspaceUITests/DenseTranscriptTests.swift`: a Codex agent row is titled from its payload; a `wait` call is a step, not an agent.
- `Tests/CodexAdapterTests/CodexOpenWorkLiveTests.swift`, opt-in (`B4APP_LIVE_CODEX=1`), below.

### Live check

`B4APP_LIVE_CODEX=1 swift test --filter CodexOpenWorkLive`, one run: 2 tests passed in 63 s. A fresh scratch folder and a new session each, the owner's Codex configuration and default model, asked in plain words to spawn one sub-agent that runs `sleep N` and replies BLUE, and not to wait.

- `aSubAgentNotWaitedForOutlivesItsTurn` (50 s, `sleep 15`): Codex spawned one agent; its `tool.started` (`agent: true`, `inProgress`) came before the parent's `turn.finished` (`completed`); the agent was still open when the turn finished; its `tool.completed` came after, status `completed` with a non-empty `output`.
- `stopEndsARunningSubAgent` (14 s, `sleep 300`): `stopOpenWork` closed the running agent `stopped` within the 60 s allowed (the close came in seconds).

What these show that no recording has:

- Asserted: the parent's `turn.finished` before the agent's `tool.completed`, the `completed` and `stopped` statuses, and a non-empty `output` on the completed agent.
- A stop: `turn/interrupt` on the child's turn ends a running agent `stopped`, and the agent's close is not lost.

Observed in the log, not asserted by either test:

- The agent's steps arrived after the parent's finish, under the parent thread and root turn.
- No parent turn started at the child's end: in the 10 s after the close, the events held no second `turn.acknowledged` and no `origin: runtime`. A Codex agent's end does not wake the parent as Claude Code's does, so a runtime-origin turn here would come only from a turn Codex starts for another reason (not seen live).

Not checked live: the coordinator path (the store refuses commands until a passkey sign-in in the app; the recordings cover it), a child's approval request, the app's screens and the phone.

### Commands

- `swift build --build-tests` and `swift test --filter CodexAdapterTests`, `CodexRuntimeTurnTests|DenseTranscript`: at this head: `Test run with 90 tests in 11 suites passed` and `Test run with 114 tests in 4 suites passed`.
- `swift format lint --strict --recursive Sources Tests Apps Package.swift`: no output.
- `Scripts/docs-index.sh --check`: passes.
- CI's split, with `B4APP_TEST_POSTGRES_DIR=/tmp/b4pg-vb`: `swift test --filter "WorkspaceStorageTests|CoordinatorTests"`: `Test run with 621 tests in 90 suites passed`. `swift test --skip "WorkspaceStorageTests|CoordinatorTests"`: `Test run with 1937 tests in 203 suites passed`.
