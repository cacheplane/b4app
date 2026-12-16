## 2026-12-16: Codex background tasks on the Mac, the Phase B gate (D-309)

The gate for D-309 (Codex background terminals as background tasks on the coordinator): what was seen, the commit it ran at, and how long it took.

### Gate commands

Status: passed. The suites, lint and docs check passed at 2e50f644 and again at 46186ff6, the final review's fixes. `CodexOpenWorkLiveTests` passed 2 of 2. `CodexBackgroundTaskLiveTests` passed checks 7 and 8 at 2e50f644 and failed check 9 in both runs there, each time on a different ending (below). The owner's ruling widened check 9's outside-SIGTERM set to {143, 1} and gave every ending up to 5 s for its process to go; at 46186ff6 check 9 passed twice in a row. The suites run in CI's split (`WorkspaceStorageTests|CoordinatorTests` in one process capped at 8 tests at once, everything else in another), with `B4APP_TEST_POSTGRES_DIR` set; the live check runs with model `gpt-6.2-sol` passed explicitly and `~/.codex/config.toml` untouched.

Checks 7 to 9 were first recorded on 2026-12-15 (`docs/verification/2026-12-15-codex-background-terminal-live-checks.md`); this gate re-ran them on the finished adapter.

```bash
swift build && swift test
swift format lint --strict --recursive Sources Tests Apps Package.swift
Scripts/docs-index.sh --check
env -i HOME="$HOME" PATH="$PATH" USER="$USER" B4APP_LIVE_CODEX=1 B4APP_TEST_POSTGRES_DIR=/tmp/b4pg5 swift test --filter CodexOpenWorkLiveTests
```

The live run was one process, `swift test --filter "CodexOpenWorkLiveTests|CodexBackgroundTaskLiveTests"`, under the same `env -i`, then check 9 alone once more (`--skip-build --filter CodexBackgroundTaskLiveTests/check9`). `CodexOpenWorkLiveTests` starts its session and turns with no model, so it would use the default in `~/.codex/config.toml`. For this run its two `NewSessionInput` and `TurnInput` calls were given `model: "gpt-6.2-sol"` in the working tree only, and the edit was reverted afterwards; it is not committed. `CodexBackgroundTaskLiveTests` passes the model itself.

| Command | Commit | Result |
|---|---|---|
| `swift build && swift test` | 2e50f644 | Passed: `WorkspaceStorageTests\|CoordinatorTests` at width 8, 832 tests in 109 suites (162 s); the rest, 2323 tests in 243 suites (49 s). |
| `swift format lint --strict ...` | 2e50f644 | Clean. |
| `Scripts/docs-index.sh --check` | 2e50f644 | Passed: 295 decisions and 216 records well formed. |
| `CodexOpenWorkLiveTests` (live, codex-cli 0.166.0) | 2e50f644 | 2 of 2 passed (`aSubAgentNotWaitedForOutlivesItsTurn` 45 s, `stopEndsARunningSubAgent` 12 s). |
| `CodexBackgroundTaskLiveTests` (live, checks 7 to 9), first run | 2e50f644 | Checks 7 (27 s) and 8 (170 s) passed. Check 9 failed on one expectation (103 s): the outside `kill -TERM` of the `sleep` read `exitCode` 1, not the 143 seen in all four of B1's runs. The other endings read as recorded: `terminate` -1, the model's Ctrl-C 130, `clean` -1, stdin close not on the wire (app-server exited 0). The whole process took 299 s. |
| Check 9 again | 2e50f644 | Failed on a different expectation (103 s). SIGTERM read 143 this time, `terminate` -1, the model's Ctrl-C 130, `clean` -1, stdin close not on the wire. But right after `clean`'s late `item/completed` (`failed`, -1, 0.0 s after the call), the `sleep` was still running, and the check expects it gone. No process carrying either run's token was left afterwards. |
| `swift build --build-tests`, then the suites in CI's split | 46186ff6 | Passed: `WorkspaceStorageTests\|CoordinatorTests` at width 8, 833 tests in 109 suites (292 s; the new one is `anOverlappingShutdownWaitsForTheFirst`); the rest, 2323 tests in 243 suites (76 s). |
| `swift format lint --strict ...` and `Scripts/docs-index.sh --check` | 46186ff6 | Clean; passed. |
| Check 9, first rerun after the fixes (`--filter CodexBackgroundTaskLiveTests/check9`, same `env -i`) | 46186ff6 | Passed (100 s). `terminate` -1 (`terminated: true`), the model's Ctrl-C 130 (the process still ran at the completion and was gone within 5 s), `clean` -1, stdin close not on the wire (app-server exited 0 after 0.1 s), outside SIGTERM 1 again. Every process was gone within 5 s. |
| Check 9, second rerun | 46186ff6 | Passed (113 s). `terminate` -1, the model's Ctrl-C 130, `clean` -1, stdin close not on the wire (exited 0 after 0.2 s), outside SIGTERM 143. Every process was gone at its completion. No process carrying either run's token was left afterwards. |

What check 9's two failures at 2e50f644 meant, and the ruling: an outside SIGTERM that reads 1 is mapped `failed`/`exited` (`CodexTerminals.outcome`), as the model's Ctrl-C already can be, so an outside kill may notify as a failure. The owner accepted that as part of D-309's exit-1 known limit, for a kill b4app did not make, and the suite's set became {143, 1}; the first rerun saw 1 again and the second 143. The `clean` case said the late `item/completed` can come before the process has exited; the adapter ends the row from the item, not the process, so the row's ending is unaffected, and the suite now gives each ending up to 5 s for its process to go (the first rerun saw this for the model's Ctrl-C). Neither is in the dev-coordinator path below, which stops by `terminate`.

### Dev-coordinator check

Status: run 2026-12-16 (06:38 to 06:41 UTC) at 2e50f644, codex-cli 0.166.0, about 3 minutes of live work. All four rows passed.

The coordinator is a dev coordinator, with `B4APP_RUNTIME_DIR` and `B4APP_DATA_DIR` under `$TMPDIR`, and a Codex thread on model `gpt-6.2-sol`. The record names the hub it joined and that hub's version.

**The hub used: a local hub, not a deployed one**, run as Phase A's was (`docs/verification/2026-12-15-background-tasks-on-the-mac.md`), without Docker. It is this worktree's `Hub/` (`b4hub 0.1.0`; `git diff 287af138 HEAD -- Hub` is empty, so the code is D-304's), built with `cargo build --locked -p b4hub`. Its database was `b4gate6` on the hub's throwaway PostgreSQL (`Hub/scripts/test-db.sh`). `b4hub migrate` applied 25, then `seed --org gate6 --user gate6` and `enroll`, then `b4hub serve --bind 127.0.0.1:8080` with `B4HUB_SIGNUP=open`, `B4HUB_WEBAUTHN_RP_ID=local.b4.run`, `B4HUB_PUSH_SENDER=spool`, and a generated app password and secret key. `/readyz` answered `"migrations":"current"`, `"supportedClientProtocol":2`. No `Hub/.env` was made.

**The coordinator** was `.build/debug/b4app-coordinator` (local flavour), started by the CLI under `env -i HOME PATH USER` plus `B4APP_RUNTIME_DIR` and `B4APP_DATA_DIR`. `agent-workspace hub join http://localhost:8080` took the code on stdin, and `hub status` read `account gate6@gate6`, `relay connected`. Then `connection add --kind codex` (authenticated) and `thread new --connection codex --cwd <tmp>/g6w`. The CLI has no model option, so the thread's model was set to `gpt-6.2-sol` with `thread.update` over the coordinator's socket; `thread show` read `"model": "gpt-6.2-sol"`. Each server was asked for with `turn send`, in the words of check 9's prompt:

> Start the shell command `python3 -u -m http.server 8766 --bind 127.0.0.1` and do not wait for it to finish: use a short yield so it keeps running as a background terminal session. Do not append `&` and do not use nohup, setsid or disown. Then reply with just the word: started. Do not check on the command.

The server command was `python3 -u -m http.server 8766 --bind 127.0.0.1` (and 8767 for the second): `-u` so the banner is written, and `--bind` so it names a host the scanner knows (Phase A's record).

| Step | Expected | Seen |
|---|---|---|
| A Codex thread is asked to leave `python3 -u -m http.server 8766 --bind 127.0.0.1` running | the turn ends; one row `running` with its URL; the thread reads finished | Passed. The turn ended `completed` in 9 s, with the banner in the step's output. One row: `kind` `terminal`, `runtime` `codex`, `status` `running`, `details.url` `http://127.0.0.1:8766/`, `details.backgroundedBy` `model`, `stopHandle` `57128` (Codex's `processId`). `python3` (pid 8357, child of the coordinator's `codex app-server`) listened on `127.0.0.1:8766`. `activity` read `latestTurnStatus` `terminal`, `latestTurnOutcome` `completed`, `openWork` 0, `runningTasks` 1, with no `readTurnId`, which `Attention.state(of:)` reads as `finished`. |
| `agent-workspace task stop <task-id>` with no turn active | the row ends `stopped`, `userStop` | Passed. The command answered `stopping` with `stopRequestedAt` 06:39:39.655Z; the row ended `stopped`/`userStop` at 06:39:39.681Z (26 ms). `runningTasks` went to 0, no turn was started, pid 8357 was gone, and nothing listened on 8766. |
| A second server, then the coordinator quits | after restart the row reads `stopped`, `runtimeStopped` | Passed. A second turn left `python3 -u -m http.server 8767 --bind 127.0.0.1` running (row `running`, `details.url` `http://127.0.0.1:8767/`). `agent-workspace coordinator stop` returned in 0.34 s; the coordinator, its `codex app-server` and the server (pid 10445) were gone and 8767 was free. App-server left within the grace, so it was not killed. After the restart (`doctor`) the row read `stopped`, `runtimeStopped`, `endedAt` 06:40:15.697Z, no `stopRequestedAt` and no exit code; `runningTasks` 0. |
| The hub's `backgroundTasks` rows | follow the Mac's rows | Passed. Before the stop the first row was `running` with the URL. After it, `stopped`/`userStop` with the Mac's `stopRequestedAt` and `endedAt`; the change log holds `status` `"stopping"`, then `"stopped"` and `endReason` `"userStop"`, in one push. The second row was `running` before the quit and `stopped`/`runtimeStopped` after it; that change reached the hub at 06:40:20, in the restarted coordinator's first push. |

The rows after the restart, Mac (`thread show --json`) and hub (a read-only `SELECT` on `"backgroundTasks"`) alike:

```
nativeId                                   | status  | endReason      | stopRequestedAt          | endedAt                  | url
exec-c7b6c584-f839-41a2-b8d8-8571109c9646 | stopped | userStop       | 2026-12-16T06:39:39.655Z | 2026-12-16T06:39:39.681Z | http://127.0.0.1:8766/
exec-a13afc32-3c84-48e9-9f80-65266cb286e5 | stopped | runtimeStopped | NULL                     | 2026-12-16T06:40:15.697Z | http://127.0.0.1:8767/
```

Afterwards the Mac left the hub (`hub leave`; the hub's device row was revoked), the coordinator was stopped (its pid checked against this worktree's path), the hub and its PostgreSQL were stopped, and the temporary folders were deleted. `ps` and `lsof` showed nothing on 8766, 8767 or 8080.

### Not run here

- A deployed hub: the hub ran from this tree's `Hub/` with `cargo` on its own throwaway PostgreSQL, as in Phase A, with code unchanged since 287af138 (D-304).
- A forced shutdown on a live app-server (`lost`, `runtimeExited`): app-server left within the grace, so only the clean path was seen live; the forced path is fixture-tested (`aForcedShutdownLosesCodexTasks`).
- A server detached from its shell, and an orphan after app-server is killed with SIGKILL (D-309, "not known").
- The phone, and the Mac's panel and Tasks view: the mirror plan and the screens plan.
