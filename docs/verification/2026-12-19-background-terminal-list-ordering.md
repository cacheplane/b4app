## 2026-12-19: Background terminal discovery under a delayed list

### Reproduction

The [package job on main](https://github.com/cacheplane/b4app/actions/runs/50534640565/job/155932228953) timed out waiting for the task to end in `aCodexTerminalIsARowWithItsUrl`. The wait also covers the case where a task row never appears.

[D-309](../decisions/D-309-a-codex-background-terminal-is-a-background-task.md) requires a successful terminal list naming the item before the adapter reports a task. The fake server used a 300 ms timer from turn completion to emit late output, remove the item and send completion. Its disappearance scenario also used a timer. A slow first list could therefore observe no item. Waiting longer for an ended row cannot recover a missed handoff.

- With the original fixture and `FAKE_CODEX_LIST_DELAY=0.5`, a local protocol trace showed late output and completion before an empty first list for the success, failure and clean-exit scenarios. The disappearance case was also empty on its first list. All four adapter regression cases failed their first membership check.
- The unchanged coordinator test with the same delay reproduced `never: the task ends` after 62.39 seconds on an isolated PostgreSQL 17.11 cluster. The hosted failure did not capture the wire order, so the ordering evidence comes from the controlled reproduction.

### Verification

The fixture now sends the first successful list containing the item before processing its scripted exit once. A disappearing terminal is present on that list and absent on the next, without a completion. The already-gone control stays absent throughout. Polling coverage waits for a poll before stopping the task.

- Under the same 500 ms delay, the adapter confirmed the task, routed its late output and completion to the same ID and observed disappearance on a subsequent list. The original coordinator test passed in 1.44 seconds.
- Repeated URL and exit-code recovery, clean stop and disappearance through the coordinator at 350, 500, 750, 1000 and 1500 ms. All 15 runs passed.
- All four local Swift batches passed using the CI filters and parallelism limits (866, 57, 2,575 and 13 tests reported). The [hosted package job](https://github.com/cacheplane/b4app/actions/runs/50542126101/job/155953011785) passed on its first attempt, including the original coordinator case and the four delayed-list cases.
- These are fixture tests. No live provider, deployed service, product code, timeout or CI retry policy changed.
