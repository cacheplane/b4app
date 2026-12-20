## 2026-12-19: Clean shutdown and late runtime disconnects

### Failure and reproduction

The [package job on the #374 merge group](https://github.com/cacheplane/b4app/actions/runs/50555095474/job/155993294238) found a persisted task with `lost/runtimeExited` after a clean coordinator shutdown. The original `aCleanShutdownStopsTasks` passed in isolation on `9f6b0a45`. The hosted log shows the final state but does not record event ordering.

A local Swift experiment cancelled a reader while it was handling one event. The stream accepted a disconnect and returned it to the cancelled reader on the next iteration. The coordinator cancelled its event readers before disposing the adapters, but it still processed a value returned after cancellation. The disconnect could end a task before shutdown classified the runtime's exit. The first terminal write wins.

The regression test holds a stream read until disposal starts, then returns a disconnect and lets the real coordinator reader finish before disposal returns. Before the fix both the connection-wide and thread-specific variants reproduced `lost/runtimeExited`. The connection-wide variant also changed the stored connection from ready to offline.

### Verification

- The reader checks cancellation after receiving an event and before forwarding it. Shutdown still distinguishes clean disposal from forced termination under [D-306](../decisions/D-306-background-tasks-are-a-synced-table-and-never-open-work.md) and [D-309](../decisions/D-309-a-codex-background-terminal-is-a-background-task.md).
- Both variants preserved the ready connection and ended the task as `stopped/runtimeStopped`. The gates control the order. A timeout only releases the test on failure.
- All 84 focused tests passed, including unexpected runtime exits, forced termination, overlapping shutdown and a row added during disposal. Five additional rounds passed the original test, both controlled variants and the clean, forced and unexpected exit controls.
- Local testing used isolated PostgreSQL 17.11 and fixture adapters. Runtime grace periods and CI deadlines are unchanged.
