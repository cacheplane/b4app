## 2026-11-20: Claude Code runtime turns and open work (D-272)

The third part of the runtime turns design: the Claude adapter keeps background agents open past their turn, makes a runtime turn of each wake-up, folds a wake-up into a waiting send, refuses a send that would restart Claude Code under open agents, and stops open work; the coordinator counts open work in SQL and asks the adapter before it makes a send's row. Built on `blove/claude-runtime-turns`. Fixture-tested on the replayed recordings; not live-tested, and not seen in the app.

### Commands

- `swift build --build-tests`: `Build complete!`
- `swift test --filter ClaudeRuntimeTurnTests`, three runs: `Test run with 7 tests in 1 suite passed` each time (about 1 s a test).
- CI's split, with `B4APP_TEST_POSTGRES_DIR=/tmp/b4pg-vb`: `swift test --filter "WorkspaceStorageTests|CoordinatorTests"`: `Test run with 578 tests in 76 suites passed`, exit 0. `swift test --skip "WorkspaceStorageTests|CoordinatorTests"`: `Test run with 1800 tests in 193 suites passed`, exit 0. 2378 tests in all, none failed and none rerun.
- Earlier, the whole suite in one process (not CI's split) on a Mac with a load average near 60 on 10 cores: `Test run with 2378 tests in 269 suites`, three runs failing with 2, 1 and 13 issues, every one a timeout in a suite this change does not touch and different each run: `PairLinkTests/aSwitchKeepsTheNewSignInBeforeEndingTheOldSession` and `TurnEndGuardTests/aTurnEndingKeepsTheLiveTextOfAnotherRunningTurn` (run 1), `DenseTranscriptViewTests/openingATurnLeavesItsLineWhereItWas` (run 2), and the fake Codex's handshake reported `incompatible` in `CodexAppServerTests/inspectsThroughTheHandshakeAndAccountRead`, `SessionServiceTests/runsAWholeConversationOverTheSocket`, `aStartWithNoFolderMakesOneAndHasNoEnvironment` and `UsageTests/codexCheckStoresUsage` (run 3). Each suite passed when run again on its own.
- `swift format lint --strict --recursive Sources Tests Apps Package.swift`: no output, exit 0.
- `Scripts/docs-index.sh --check`: passes after main was merged and the decision renumbered to D-269 (D-265 to D-268 were taken on main meanwhile), then to D-272 when main took D-269 and open pull requests D-270 and D-271.

### Tests added in the change

- `Tests/ClaudeAdapterTests/ClaudeOpenAgentTests.swift` (14), `ClaudeTurnOwnerTests.swift` (11), `ClaudeOpenWorkAdapterTests.swift` (6): the tracker and the adapter on the recordings, through the fake's replay mode (`replay <fixture> [pause <n>…]`).
- `Tests/CoordinatorTests/RuntimeTurnTests.swift`: `admitSend` before the row, its refusal leaving nothing, and the race after it.
- `Tests/CoordinatorTests/ClaudeRuntimeTurnTests.swift` (7), a real `ClaudeAdapter` on the fake through the coordinator's store: the parallel recording makes three completed turns (the sent one and two `task-notification` turns), both agent rows and every child row in the first turn, and the first turn's `openWork` goes 1, 2, 1, 0; Stop on the stopped recording with no turn active ends the agent `stopped` and the count at 0; the shell wake makes one runtime turn and no open work; a send that meets a wake-up, and a task that ends during a send's turn, make no runtime row and never two unfinished turns; a plain send during open work is accepted; a send that would restart Claude Code during open work is refused with `open_work` and leaves no row, no user item and no new process. All seven passed on their first run except `aSendDuringOpenWorkWithNoTurnIsAccepted`, whose first version waited for the send's turn to finish: the recording never answers that send (it has no owner message after its first), so the turn stays running as the fold intends. The test now waits for the recording's last message and checks that the send's turn is still running, with two rows. No production code changed.

### Final-review fixes

A fix wave after the final review: a held close waits through the wake-up's start (`holdExtended`, 30 s at most once its `init` has come), Stop closes `stopped` every agent whose notification has not come 10 s after the interrupt, a missing agent that a later task list names again stays open, a missing agent closed at the result of a stopped turn closes `stopped`, and an overwritten acknowledgement waiter is resumed as timed out. The fake's replay takes a timed pause, `<n>@<seconds>`, which waits instead of reading.

- New tests, each failing first: `ClaudeOpenAgentTests/anInitWhileClosesAreHeldExtendsTheHold` (`holdExtended` false after the `init`), `anAgentListedAgainStaysOpen` (the agent closed at the list that named it again), `aMissingAgentClosedAfterAStopIsStopped` (closed `completed`), `ClaudeOpenWorkAdapterTests/aHeldCloseWaitsForASlowWakeUpsFirstFrame` (the close at event 14, the runtime acknowledgement at 16, with the first frame 3 s after the `init`), and `stopClosesAnAgentWhoseNotificationNeverComes` (no close within 5 s). `aLateNotificationForAClosedAgentEmitsNothing` passed first, as a guard. `aRestartClosesOpenAgents` is renamed `aRestartWithNothingOpenClosesNothing`.
- `swift build --build-tests`: `Build complete!`
- `swift test --filter "ClaudeAdapterTests|ClaudeRuntimeTurnTests"`, three runs: `Test run with 164 tests in 17 suites passed` each time (about 8.3 s).
- With `B4APP_TEST_POSTGRES_DIR=/tmp/b4pg-vb`: `swift test --filter "WorkspaceStorageTests|CoordinatorTests"`: `Test run with 578 tests in 76 suites passed`, exit 0. `swift test --skip "WorkspaceStorageTests|CoordinatorTests"`: `Test run with 1806 tests in 193 suites passed`, exit 0. 2384 tests in all, none failed and none rerun.
- `swift format lint --strict --recursive Sources Tests Apps Package.swift`: no output, exit 0.

### Live check (2026-12-10, Claude Code 2.1.282)

- `B4APP_LIVE_CLAUDE=1 swift test --filter ClaudeOpenWorkLiveTests`: 2 tests passed against the real CLI (Sonnet, bypass permissions in a scratch folder).
  - `aBackgroundAgentOutlivesItsTurnAndWakesClaudeCode` (28 s): the agent stayed open past the turn that launched it, the wake-up was acknowledged as a runtime turn before the agent closed `completed`, and the wake-up turn finished with origin `task-notification`.
  - `stopEndsARunningBackgroundAgent` (23 s): `stopOpenWork` closed a running agent `stopped`, and no turn was left unfinished.
- Not checked live: the coordinator path, since the store refuses commands until a passkey sign-in in the app; the recordings cover it (`ClaudeRuntimeTurnTests`). Also not checked: the app's screens and the phone.
