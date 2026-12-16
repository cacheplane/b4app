## 2026-12-15: Claude Code background task live checks

Claude Code 2.1.282, model `sonnet` (the CLI reports `claude-sonnet-5`), permission `bypassPermissions`, driven through `ClaudeSession` (not the adapter) by `Tests/ClaudeAdapterTests/ClaudeBackgroundTaskLiveTests.swift` so that raw frame fields are visible. The run used a scrubbed environment: `env -i HOME="$HOME" PATH="$PATH" USER="$USER" B4APP_LIVE_CLAUDE=1 B4APP_TEST_POSTGRES_DIR=/tmp/b4pg5 swift test --filter ClaudeBackgroundTaskLiveTests`. Without `B4APP_LIVE_CLAUDE` the suite is skipped (checked). `initialize` was sent without `perTaskStopAffordance`. Check 4 was re-run alone after its prompt changed (see its row); the other five ran in the full run (932 s).

| # | Check | Observation | Result |
|---|---|---|---|
| 1 | Launch result names a readable output file | The `tool_result` text says `Command running in background with ID: <id>. Output is being written to: <path>.output. ...`. The frame's `tool_use_result` holds only `backgroundTaskId`, `interrupted`, `isImage`, `noOutputExpected`, `stderr`, `stdout`: no path. While the task ran the file held `tick-1`. | pass |
| 2 | `interrupt` ends agents, spares shells | `interrupt` with `cancel_queued: true` answered `{cancelled: [], still_queued: []}`. The background Agent's task got `task_notification` `stopped` within 30 s. Ten seconds later the shell's `sleep` was still running and no `task_notification` named it. | pass: the turn's Stop kills agents and spares shells |
| 3 | Monitor is a `local_bash` task | `task_started` has `task_type: "local_bash"`, `is_backgrounded: true`, and a `tool_use_id` that is a `tool_use` named `Monitor`. It has no `kind`, `ambient` or `skip_transcript`. `background_tasks_changed` lists it as `local_bash`. The Monitor `tool_result` text reads `Monitor started (task <id>, expires in 30m ...)` and `tool_use_result` carries `taskId` and `persistent`. Each watched line wakes Claude Code into a runtime turn (`result.origin.kind` is `task-notification`) with no `task_*` frame for the event. | pass |
| 4 | Shell backgrounded later arrives as a patch | Order: `task_started` (`is_backgrounded: false`), `background_tasks_changed` (the task), `task_updated` (`patch: {is_backgrounded: true}`), then the Bash `tool_result` whose `tool_use_result` has `backgroundTaskId`, `timedOutAfterMs: 5000`, `interrupted: false`. The first attempt (a bare `sleep 400`) was refused by Claude Code ("Blocked: standalone sleep"), so the prompt uses `echo begin; sleep 400 # <token>`. | pass |
| 5 | Wait ceiling spares shells with stdin open | After 11 minutes with stdin open the `sleep 900` was still running, the CLI had not exited, there was no stderr, and no `task_notification` and no frame of any kind arrived. No stderr line named `CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS`, so its default was not observed. | pass: no launch change needed |
| 6 | Does `stop_task` wake the model | `stop_task` answered `{}`. Frame order: `background_tasks_changed` (empty), `task_updated` (`patch: {status: "killed", end_time}`), `task_notification` (`stopped`). The `sleep` was gone 2 s later. No `stream_event` or `assistant` frame followed within 30 s. | pass |

### Answers later tasks read

| Name | Answer |
|---|---|
| `outputPathField` | The `tool_result` text of the launch `user` frame (`Output is being written to: <path>`). `tool_use_result` does not carry it. The same path is `output_file` on the later `task_notification`. |
| `monitorSignal` | A Monitor is told only by its spawning `tool_use`: the `task_started`'s `tool_use_id` names a `tool_use` called `Monitor`. The frame has `task_type: "local_bash"` and no `kind`, `ambient` or `skip_transcript`. |
| `timeoutBackgroundFrame` | `task_started` with `is_backgrounded: false`, then `background_tasks_changed` including the task, then `task_updated` with `patch.is_backgrounded: true`, then the Bash result with `backgroundTaskId` and `timedOutAfterMs`. |
| `stopWakesModel` | false. `stop_task` produced no top-level `stream_event` or `assistant` frame in the 30 s after `task_notification` `stopped`. (A wake-up turn stays accepted either way.) |

Also: the `task_notification` for a stopped shell is preceded by `task_updated` with internal status `killed`, and `background_tasks_changed` with the task removed comes first.

### Recordings

Scrubbed (session id `session-1`, paths under `/work`, hook output and account text removed, thinking signatures replaced, usage costs dropped) and kept as fixtures for Task A10: `Tests/ClaudeAdapterTests/Fixtures/background-shell-timeout.jsonl` (check 4), `background-monitor.jsonl` (check 3), `background-shell-stopped.jsonl` (check 6). The rig re-encodes decoded frames, so `init` and `result` frames hold the fields `ClaudeStream` keeps (not the CLI's full line), and `control_*`, `keep_alive` and `rate_limit_event` frames are not recorded.
