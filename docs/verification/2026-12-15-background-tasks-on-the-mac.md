## 2026-12-15: Background tasks on the Mac, the Phase A gate (D-306)

The gate for D-306 (Claude Code background tasks on the coordinator): what was seen, the commit it ran at, and how long it took.

### Gate commands

Status: passed. The suites ran in CI's split (`WorkspaceStorageTests|CoordinatorTests` in one process capped at 8 tests at once, everything else in another), with `B4APP_TEST_POSTGRES_DIR` set; the live checks ran with Claude Code's environment scrubbed (`env -i` with `HOME`, `PATH` and `USER`).

```bash
swift build && swift test
swift format lint --strict --recursive Sources Tests Apps Package.swift
Scripts/docs-index.sh --check
env -i HOME="$HOME" PATH="$PATH" USER="$USER" B4APP_LIVE_CLAUDE=1 B4APP_TEST_POSTGRES_DIR=/tmp/b4pg5 swift test --filter ClaudeOpenWorkLiveTests
```

| Command | Commit | Result |
|---|---|---|
| `swift build && swift test` | 7a1d34d5 | Passed: 823 tests (storage and coordinator) and 2283 (the rest). At 6fd44680 an earlier run had 8 issues, none in this branch's code: `AccountCommandTests.logoutStopsAServerStartInFlight` ran out its 10 s under load and passed alone, and `PostgresServerTests` lacked this worktree's `.build/postgres`, then passed. |
| `swift format lint --strict ...` | 7a1d34d5 | Clean. |
| `Scripts/docs-index.sh --check` | 7a1d34d5 | Passed. |
| `ClaudeOpenWorkLiveTests` (live, Claude Code 2.1.282) | 7a1d34d5 | 4 of 4 passed in 87 s. |
| `ClaudeBackgroundTaskLiveTests` (live, checks 1 to 6) | 6fd44680 | 6 of 6 passed in 820 s; check 5 held a shell for about 12 minutes. `ClaudeOpenWorkLiveTests` also passed 4 of 4 in that run. |
| `BackgroundTaskServiceTests` and `BackgroundTaskStopTests`, uncapped, three runs | 7a1d34d5 | 48 of 48 each time, 4 to 5 s, with the grace and stop fallback fired by test hooks (one real-timer test per timer is kept). |

### Dev-coordinator check

Status: run 2026-12-15 at d9c85952, Claude Code 2.1.282, about 2 minutes of live work. Four of five rows passed. The URL row failed for the command as written: the cause is the server's output, not the coordinator (below). A second server, run with unbuffered output on `127.0.0.1`, got its URL.

The coordinator is a dev coordinator, with `B4APP_RUNTIME_DIR` and `B4APP_DATA_DIR` under `$TMPDIR`. It joins the beta hub if the beta hub runs a release with `backgroundTasks` (hub migration `0025`, D-304). Otherwise it joins a local Compose hub built from this tree. The record names which hub it used and that hub's version.

**The hub used: a local hub, not a deployed one.** The prod hub has no `backgroundTasks` table. Joining the test hub needs an enrollment code minted by an operator, or the owner's passkey. So the coordinator joined a hub run from this worktree's `Hub/`. That code is the same as main's 287af138 (D-304): `git diff 287af138 HEAD -- Hub` is empty. The plan was to use Compose (`docker compose -p b4gate5`). The image build stalled for over an hour on loading the base images' metadata from Docker Hub and was killed, so the hub ran without Docker instead:

- `cargo build --locked -p b4hub`.
- Its database was the hub's throwaway PostgreSQL (`Hub/scripts/test-db.sh`), in a database `b4gate5`.
- `b4hub migrate` (25 applied), `b4hub seed --org gate5 --user gate5`, and `b4hub enroll`.
- `b4hub serve --bind 127.0.0.1:8080`. It ran with `B4HUB_SIGNUP=open`, `B4HUB_WEBAUTHN_RP_ID=local.b4.run`, `B4HUB_PUSH_SENDER=spool` into a temporary folder, and generated passwords and secret key. `/readyz` answered `"migrations":"current"`, `"supportedClientProtocol":2`.

**The coordinator** was `.build/debug/b4app-coordinator` (local flavour), started under `env -i HOME PATH USER` plus `B4APP_RUNTIME_DIR` and `B4APP_DATA_DIR`. `agent-workspace hub join http://localhost:8080` took the code on stdin. `hub status` then read `account gate5@gate5`, `relay connected`. The steps were:

1. `connection add --kind claude`.
2. `thread new --cwd <tmp>/g5work`.
3. `turn send` with: "Use the Bash tool with run_in_background set to true to run exactly this command: python3 -m http.server 8765 …"

| Step | Expected | Seen |
|---|---|---|
| A Claude thread starts `python3 -m http.server 8765` in the background | the launching step closes; one row `running` | Passed. The Bash step closed `completed`, with `backgroundTaskId` in its payload. One row was `running`, and `python3` was listening on `*:8765`. |
| `agent-workspace thread show <id> --json` | one running row with `details.url` `http://localhost:8765` | Failed: the row had no `url`. The cause is not in the coordinator. Python block-buffers stdout when it goes to a file, so the task's output file stayed empty (0 bytes, 50 s after the start) and held no banner. If the banner had been flushed, Python 3.12 names the dual-stack wildcard (`Serving HTTP on :: port 8765 (http://[::]:8765/)`). `[::]` is not one of the scanner's hosts (`localhost`, `127.0.0.1`, `0.0.0.0`, `[::1]`; D-306 "Details"), so it would not match either. A second run with `python3 -u -m http.server 8765 --bind 127.0.0.1` got `details.url` `http://127.0.0.1:8765/`, on the Mac and on the hub (below). The address is not rewritten, because only `0.0.0.0` is. |
| The thread's state | finished (the task is not open work) | Passed. `activity` read `latestTurnStatus` `terminal`, `latestTurnOutcome` `completed`, `openWork` 0 and `runningTasks` 1, with no `readTurnId`. `Attention.state(of:)` reads that as `finished`. The CLI prints no state word, so this is read from the fields. |
| `agent-workspace task stop <task-id>` | the row ends `stopped`, `userStop` | Passed. The command answered the row as `stopping`, with `stopRequestedAt` 03:52:22.193Z. The row ended `stopped`/`userStop` at 03:52:22.203Z, and `runningTasks` went to 0. Afterwards `lsof -iTCP:8765 -sTCP:LISTEN` found nothing, the server's pid was gone, and no wake-up turn followed. |
| The hub's `backgroundTasks` row | follows the Mac's row (`running`, then `stopped`) | Passed. Before the stop the row was `running` with no `endReason`. After it the row was `stopped`, `userStop`, with the Mac's `stopRequestedAt` and `endedAt`. The hub's `changes` log holds `status` `"stopping"` and then `"stopped"` in one push. |

The task row before the stop (`thread show --json`, `result.backgroundTasks`):

```json
{
  "details": { "backgroundedBy": "model", "command": "python3 -m http.server 8765", "cwd": null, "monitor": false, "v": 1 },
  "displayItemId": "967ef37d-a98b-40cb-a9ce-fec21ae4be47",
  "id": "b9936811-d1b7-4828-a3f2-bef0906dfb14",
  "kind": "terminal",
  "nativeId": "bnrbdel02",
  "runtime": "claude",
  "startedAt": "2026-12-16T03:51:30.680Z",
  "status": "running",
  "threadId": "9a8c3cd6-a683-4f25-ba9c-f3f6e511f793",
  "title": "python3 -m http.server 8765",
  "turnId": "af1b68c0-aef9-4238-9421-b2e1f6ba6bc3",
  "updatedAt": "2026-12-16T03:51:30.680Z"
}
```

The thread's `activity` while it ran:

```json
{"failedTasks": 0, "latestTurnOutcome": "completed", "latestTurnStatus": "terminal", "openWork": 0, "pendingApprovals": 0, "pendingRequests": 0, "runningTasks": 1}
```

After `agent-workspace task stop b9936811-d1b7-4828-a3f2-bef0906dfb14`, the row read `"status": "stopped"`, `"endReason": "userStop"`, `"stopRequestedAt": "2026-12-16T03:52:22.193Z"` and `"endedAt": "2026-12-16T03:52:22.203Z"`.

The hub's rows, from a read-only `SELECT` on the hub's `"backgroundTasks"`. Before the stop:

```
id | nativeId | status | endReason | stopRequestedAt | endedAt | details
b9936811-… | bnrbdel02 | running | NULL | NULL | NULL | {"v": 1, "cwd": null, "command": "python3 -m http.server 8765", "monitor": false, "backgroundedBy": "model"}
```

After both stops (the second row is the unbuffered run):

```
nativeId | status | endReason | stopRequestedAt | endedAt | url
bnrbdel02 | stopped | userStop | 2026-12-16T03:52:22.193Z | 2026-12-16T03:52:22.203Z | NULL
bs4rdk1s2 | stopped | userStop | 2026-12-16T03:52:51.386Z | 2026-12-16T03:52:51.393Z | http://127.0.0.1:8765/
```

The second run was a second turn in the same thread. It started `python3 -u -m http.server 8765 --bind 127.0.0.1` in the background and then stopped it with `task stop`. The row read `running` with `details.url` `http://127.0.0.1:8765/` and `runningTasks` 1. It ended `stopped`/`userStop`, and nothing was listening on 8765 afterwards. The hub's `changes` log holds the `details` update with the URL (03:52:41) before the stop.

Afterwards the Mac left the hub (`hub leave`). The coordinator, the hub and its PostgreSQL were stopped, and the temporary folders and `Hub/.env` were deleted. Docker created no container, volume or image under `b4gate5`.

### Not run here

- A deployed hub. Prod was on hub-v0.6.0, without the table, when the check ran; joining the test hub needs an operator's enrollment code or the owner's passkey. The hub ran from this tree's `Hub/` with `cargo`, on its own throwaway PostgreSQL, and its code is unchanged since 287af138 (#320). The Docker image build stalled for over an hour on the base image's metadata and was stopped.
- The phone, the Mac's panel, and Codex: the mirror plan, the screens plan, and Phase B.
