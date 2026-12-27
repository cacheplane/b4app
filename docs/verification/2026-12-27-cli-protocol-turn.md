## 2026-12-27: CLI completion on Agent Protocol turns

The isolated coordinator check against b4run 0.15.18 passed with a loopback provider fixture.
The completed and stopped turns produced 26 thread updates and no `turn.finished` event.

Replaying those events over a local socket kept the original `turn send --json` waiting until
its two-second deadline (exit 2). The updated CLI exited 0 for completion in JSON and text
modes, printed the reply once in text mode and exited 130 for cancellation. A silent stream
still timed out with exit 2, and `--no-wait` returned immediately with exit 0.

All 27 tests in `./Scripts/test-swift.sh --filter AgentWorkspaceCLITests` passed, including
the failed outcome and an early thread update from a harness. No live provider was used.
