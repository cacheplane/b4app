## 2026-12-15: Background tasks on the Mac, the Phase A gate (D-306)

The gate for D-306 (Claude Code background tasks on the coordinator). Each section below is still `pending`. The gate run fills it in with what was seen, the commit it ran at, and how long it took.

### Gate commands

Status: pending.

```bash
swift build && swift test
swift format lint --strict --recursive Sources Tests Apps Package.swift
Scripts/docs-index.sh --check
env -i HOME="$HOME" PATH="$PATH" USER="$USER" B4APP_LIVE_CLAUDE=1 B4APP_TEST_POSTGRES_DIR=/tmp/b4pg5 swift test --filter ClaudeOpenWorkLiveTests
```

| Command | Commit | Result |
|---|---|---|
| `swift build && swift test` | pending | pending |
| `swift format lint --strict ...` | pending | pending |
| `Scripts/docs-index.sh --check` | pending | pending |
| `ClaudeOpenWorkLiveTests` (live, Claude Code 2.1.282) | pending | pending |

### Dev-coordinator check

Status: pending.

The coordinator is a dev coordinator, with `B4APP_RUNTIME_DIR` and `B4APP_DATA_DIR` under `$TMPDIR`. It joins the beta hub if the beta hub runs a release with `backgroundTasks` (hub migration `0025`, D-304). Otherwise it joins a local Compose hub built from this tree. The record names which hub it used and that hub's version.

| Step | Expected | Seen |
|---|---|---|
| A Claude thread starts `python3 -m http.server 8765` in the background | the launching step closes; one row `running` | pending |
| `agent-workspace thread show <id> --json` | one running row with `details.url` `http://localhost:8765` | pending |
| The thread's state | finished (the task is not open work) | pending |
| `agent-workspace task stop <task-id>` | the row ends `stopped`, `userStop` | pending |
| The hub's `backgroundTasks` row | follows the Mac's row (`running`, then `stopped`) | pending |

### Not run here

Pending.
