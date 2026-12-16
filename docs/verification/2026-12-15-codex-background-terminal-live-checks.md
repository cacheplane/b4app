## 2026-12-15: Codex background terminal live checks

These are checks 7 to 9 of `docs/superpowers/specs/2026-12-14-background-tasks-design.md`. The run used codex-cli 0.166.0 with model `gpt-6.2-sol`, passed explicitly on `thread/start` and `turn/start` (`~/.codex/config.toml` untouched). Each thread was started with `approvalPolicy: never` and `sandbox: danger-full-access`. The suite is `Tests/CodexAdapterTests/CodexBackgroundTaskLiveTests.swift`. It drives a raw `CodexAppServer` (initialize with `experimentalApi: true`) rather than the adapter, so every notification is kept with its arrival time.

The run used a scrubbed environment: `env -i HOME="$HOME" PATH="$PATH" USER="$USER" B4APP_LIVE_CODEX=1 B4APP_TEST_POSTGRES_DIR=/tmp/b4pg5 swift test --skip-build --filter CodexBackgroundTaskLiveTests`. All three tests passed (333 s). Without `B4APP_LIVE_CODEX` the suite is skipped (checked).

The commands differ from the plan's `sleep N # <token>`. zsh execs the last simple command of a `-c` script, so Codex's `/bin/zsh -lc 'sleep 300 # t'` would run as a plain `sleep 300`, with no token on any process. The suite runs `sleep N.<8-digit token> # <token>` instead, so the `sleep` itself carries the token. Cleanup signals only processes whose `ps` command line holds the run's token. None was left after the run.

| # | Check | Observation | Result |
|---|---|---|---|
| 7 | Where a sub-agent's terminal is listed | The child's `commandExecution` arrived with the child's `threadId` and the child's own turn id. Once the child's turn completed, `list(parent)` was `[]` and `list(child)` named the terminal. The same was true 5 s after the parent's `subAgentActivity` `completed` item. The process kept running and no `item/completed` arrived for it. | pass: listed under the child only |
| 8 | Whether an idle thread with a terminal is unloaded | `sleep 900` was left running after the turn completed. Over 150 s of idle with the connection open, no message of any kind arrived (no `thread/closed`). Afterwards `thread/loaded/list` still held the thread, `list` named the terminal, and the process ran. | pass: no unload, so the poll variant was not needed |
| 9 | Which endings give exit -1 | See the table below. Every late `item/completed` has `status: failed` and the launching turn's `turnId`. Only `clean` gave -1. A clean app-server exit puts nothing on the wire, and the process is gone afterwards. | pass: no non-Codex cause gives -1 |

Check 9, one run per ending (a fresh app-server and thread each, `sleep 600`):

| Ending | Reached the wire | `status` | `exitCode` | Delay | Process afterwards |
|---|---|---|---|---|---|
| `thread/backgroundTerminals/terminate` (answer `{terminated: true}`) | yes | `failed` | 137 | 0.0 s | gone |
| The model ending its own terminal (it wrote `\u0003` to the session's stdin; one `terminalInteraction`) | yes | `failed` | 130 | 3.6 s | gone |
| `thread/backgroundTerminals/clean` (answer `{}`) | yes | `failed` | -1 | 0.0 s | gone |
| Closing app-server's stdin (it exited 0 within 0.1 s) | no | - | - | - | gone (app-server killed it) |
| `kill -TERM` of the `sleep` found by `pgrep` | yes | `failed` | 143 | 0.1 s | gone |

`thread/backgroundTerminals/list` gave no `osPid` for any terminal on this Mac (the field was null).

### Answers later tasks read

| Name | Answer |
|---|---|
| `childTerminalThread` | `child`. A terminal a sub-agent starts is listed only under the child's thread, on the child's turn. It survives both the child's `turn/completed` and the parent's `subAgentActivity` `completed`. The parent's `list` never names it, so Task B2's "owned by the main thread" filter needs no item-ownership exclusion. These terminals stay unreported (left to the agent, D-273) as the spec says. |
| `idleUnload` | `false`. No unload and no `thread/closed` after 150 s idle with a running terminal and the connection open. No keep-loaded step is needed, and the 10 s poll is not required for it. |
| `minusOneCauses` | Only `clean` gives -1. `terminate` gives 137 (SIGKILL), the model's Ctrl-C gives 130, and an outside SIGTERM gives 143. A clean app-server exit (stdin closed) sends no `item/completed` and kills the terminal. Every one reads `status: failed`. |

### What this changes for later tasks

- The spec's premise that Codex reports -1 for every command it terminated itself is wrong on 0.166.0. In Task B3, a user Stop (`terminate`) still maps to `stopped`, `userStop` through the pending Stop. But the model stopping its own terminal reads 130, which the spec's mapping would make `failed` with `exitCode` 130 and a notification, not `stopped`.
- An outside kill reads 128 plus the signal (143), not -1, so `-1 → stopped, unknown` stays sound for `clean`.
- A clean app-server exit reports nothing, so rows open at the exit must be ended by the adapter (`lost`, `runtimeExited`), not by a late item.
