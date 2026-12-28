## 2026-12-27: CLI completion on Agent Protocol turns

The isolated coordinator check against b4run 0.15.18 passed with a loopback provider fixture.
The completed and stopped turns produced 26 thread updates and no `turn.finished` event.

Replaying those events over a local socket kept the original `turn send --json` waiting until
its two-second deadline (exit 2). The updated CLI exited 0 for completion in JSON and text
modes, printed the reply once in text mode and exited 130 for cancellation. A silent stream
still timed out with exit 2, and `--no-wait` returned immediately with exit 0.

All 27 tests in `./Scripts/test-swift.sh --filter AgentWorkspaceCLITests` passed, including
the failed outcome and an early thread update from a harness. No live provider was used.

After the transcript reconciliation change, all 29 CLI tests passed and socket replay
gave the same exit codes. The event fixtures close after their last event so a missing
match fails immediately even with a generous scheduling deadline.

Two CI runs passed the CLI suite but timed out in the sidebar press and covered-list tests.
The sidebar action suite passed alone. Moving it to the existing bounded batch separates
it from the phone list tests. All 55 tests in that batch's four UI suites passed locally
with four concurrent tests. All six test driver checks passed.
