## 2026-12-16: Codex background tasks on the Mac, the Phase B gate (D-309)

The gate for D-309 (Codex background terminals as background tasks on the coordinator): what was seen, the commit it ran at, and how long it took.

### Gate commands

Status: TODO(controller). The suites run in CI's split (`WorkspaceStorageTests|CoordinatorTests` in one process capped at 8 tests at once, everything else in another), with `B4APP_TEST_POSTGRES_DIR` set; the live check runs with model `gpt-6.2-sol` passed explicitly and `~/.codex/config.toml` untouched.

```bash
swift build && swift test
swift format lint --strict --recursive Sources Tests Apps Package.swift
Scripts/docs-index.sh --check
env -i HOME="$HOME" PATH="$PATH" USER="$USER" B4APP_LIVE_CODEX=1 B4APP_TEST_POSTGRES_DIR=/tmp/b4pg5 swift test --filter CodexOpenWorkLiveTests
```

| Command | Commit | Result |
|---|---|---|
| `swift build && swift test` | TODO(controller) | TODO(controller) |
| `swift format lint --strict ...` | TODO(controller) | TODO(controller) |
| `Scripts/docs-index.sh --check` | TODO(controller) | TODO(controller) |
| `CodexOpenWorkLiveTests` (live, codex-cli 0.166.0) | TODO(controller) | TODO(controller) |

### Dev-coordinator check

Status: TODO(controller).

The coordinator is a dev coordinator, with `B4APP_RUNTIME_DIR` and `B4APP_DATA_DIR` under `$TMPDIR`, and a Codex thread on model `gpt-6.2-sol`. The record names the hub it joined and that hub's version: TODO(controller).

| Step | Expected | Seen |
|---|---|---|
| A Codex thread is asked to leave `python3 -m http.server 8766` running | the turn ends; one row `running` with its URL; the thread reads finished | TODO(controller) |
| `agent-workspace task stop <task-id>` with no turn active | the row ends `stopped`, `userStop` | TODO(controller) |
| A second server, then the coordinator quits | after restart the row reads `stopped`, `runtimeStopped` | TODO(controller) |
| The hub's `backgroundTasks` rows | follow the Mac's rows | TODO(controller) |

### Not run here

TODO(controller).
