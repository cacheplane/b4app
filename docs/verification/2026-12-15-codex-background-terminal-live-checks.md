## 2026-12-15: Codex background terminal live checks

These are checks 7 to 9 of `docs/superpowers/specs/2026-12-14-background-tasks-design.md`. The run used codex-cli 0.166.0 with model `gpt-6.2-sol`, passed explicitly on `thread/start` and `turn/start` (`~/.codex/config.toml` untouched). Each thread was started with `approvalPolicy: never` and `sandbox: danger-full-access`. The suite is `Tests/CodexAdapterTests/CodexBackgroundTaskLiveTests.swift`. It drives a raw `CodexAppServer` (initialize with `experimentalApi: true`) rather than the adapter, so every notification is kept with its arrival time.

The run used a scrubbed environment: `env -i HOME="$HOME" PATH="$PATH" USER="$USER" B4APP_LIVE_CODEX=1 B4APP_TEST_POSTGRES_DIR=/tmp/b4pg5 swift test --skip-build --filter CodexBackgroundTaskLiveTests`. All three tests passed (333 s). Without `B4APP_LIVE_CODEX` the suite is skipped (checked).

Check 9 was run four times in all. The first full run was followed by three runs of checks 7 and 9 after the review asked the suite to assert what it records. Two endings gave different exit codes from run to run, so the table gives every value seen, and the suite asserts that set. A fifth run, with those assertions, is noted at the end.

The commands differ from the plan's `sleep N # <token>`. zsh execs the last simple command of a `-c` script, so Codex's `/bin/zsh -lc 'sleep 300 # t'` would run as a plain `sleep 300`, with no token on any process. The suite runs `sleep N.<8-digit token> # <token>` instead, so the `sleep` itself carries the token. Cleanup signals only processes whose `ps` command line holds the run's token. None was left after the run.

| # | Check | Observation | Result |
|---|---|---|---|
| 7 | Where a sub-agent's terminal is listed | The child's `commandExecution` arrived with the child's `threadId` and the child's own turn id. Once the child's turn completed, `list(parent)` was `[]` and `list(child)` named the terminal. The same was true 5 s after the parent's `subAgentActivity` `completed` item. The process kept running and no `item/completed` arrived for it. | pass: listed under the child only |
| 8 | Whether an idle thread with a terminal is unloaded | `sleep 900` was left running after the turn completed. Over 150 s of idle with the connection open, no message of any kind arrived (no `thread/closed`). Afterwards `thread/loaded/list` still held the thread, `list` named the terminal, and the process ran. | pass: no unload, so the poll variant was not needed |
| 9 | Which endings give exit -1 | See the table below. Every late `item/completed` has `status: failed` and the launching turn's `turnId`. `clean` always gave -1, and `terminate` gave -1 in three of four runs and 137 in one. A clean app-server exit puts nothing on the wire, and the process is gone afterwards. | pass: no non-Codex cause gives -1 |

Check 9, four runs per ending (a fresh app-server and thread each, `sleep 600`). Exit codes are listed in run order:

| Ending | Reached the wire | `status` | `exitCode` | Delay | Process afterwards |
|---|---|---|---|---|---|
| `thread/backgroundTerminals/terminate` (answer `{terminated: true}`) | yes | `failed` | 137, -1, -1, -1 | 0.0 to 0.1 s | gone |
| The model ending its own terminal (each time it wrote `\u0003` to the session's stdin; one `terminalInteraction`) | yes | `failed` | 130, 1, 130, 1 | 2.9 to 4.7 s | gone |
| `thread/backgroundTerminals/clean` (answer `{}`) | yes | `failed` | -1, -1, -1, -1 | 0.0 s | gone |
| Closing app-server's stdin (it exited 0 within 0.4 s) | no | - | - | - | gone (app-server killed it) |
| `kill -TERM` of the `sleep` found by `pgrep` | yes | `failed` | 143, 143, 143, 143 | 0.1 to 0.2 s | gone |

The model wrapped the command in `zsh -lc` or `zsh -c`. -1 (`terminate`) and 1 (Ctrl-C) were each seen under both wrappers, and 137 and 130 only under `zsh -lc`. The wrapper alone does not decide the code.

`thread/backgroundTerminals/list` gave no `osPid` for any terminal on this Mac (the field was null).

### Answers later tasks read

| Name | Answer |
|---|---|
| `childTerminalThread` | `child`. A terminal a sub-agent starts is listed only under the child's thread, on the child's turn. It survives both the child's `turn/completed` and the parent's `subAgentActivity` `completed`. The parent's `list` never names it, so Task B2's "owned by the main thread" filter needs no item-ownership exclusion. These terminals stay unreported (left to the agent, D-273) as the spec says. |
| `idleUnload` | `false`. No unload and no `thread/closed` after 150 s idle with a running terminal and the connection open. No keep-loaded step is needed, and the 10 s poll is not required for it. |
| `minusOneCauses` | `clean` (always) and `terminate` (usually: -1 in three runs, 137 in one). The model's Ctrl-C gives 130 or 1, and an outside SIGTERM gives 143. A clean app-server exit (stdin closed) sends no `item/completed` and kills the terminal. Every one reads `status: failed`. |

### What this changes for later tasks

- The spec's premise that Codex reports -1 for every command it terminated itself is only partly true on 0.166.0. `clean` gives -1, and `terminate` gives -1 or 137. In Task B3 a user Stop still maps to `stopped`, `userStop` through the pending Stop, whichever code it reads.
- The model stopping its own terminal (Ctrl-C through the session) reads 130 or 1, never -1. The spec's mapping would make that `failed`, with `exitCode` and a notification, not `stopped`.
- An outside kill reads 128 plus the signal (143), not -1, so `-1 → stopped, unknown` stays sound.
- A clean app-server exit reports nothing, so rows open at the exit must be ended by the adapter (`lost`, `runtimeExited`), not by a late item.

### Re-run with the asserted values

After the review the suite asserts what this record says. Check 7 asserts that the completed activity is required and on the parent, that the command is on the child's own turn, and that the child still lists it afterwards. Check 9 asserts each ending's late item, `failed` status and exit-code set, and that the process is gone. Checks 7 and 9 were run again: `env -i HOME="$HOME" PATH="$PATH" USER="$USER" B4APP_LIVE_CODEX=1 B4APP_TEST_POSTGRES_DIR=/tmp/b4pg5 swift test --skip-build --filter 'CodexBackgroundTaskLiveTests/(check7|check9)'`. Both passed (139 s). Check 7 read `child` and `survivesCompletedActivity` true. Check 9 read: `terminate` -1, model Ctrl-C 1, `clean` -1, stdin close not on the wire (app-server exited 0), `kill -TERM` 143. No token-carrying process was left.
