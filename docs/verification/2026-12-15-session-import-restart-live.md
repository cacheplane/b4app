## 2026-12-15: Live session continuity after import and restart

[D-300](../decisions/D-300-session-import-and-recovery.md) follow-up to [PR #310](https://github.com/cacheplane/b4app/pull/310). Both signed-in runtimes used a new disposable project and a throwaway local workspace. Each case made two real inference calls.

| Runtime | Original test on `efb90325` | Expanded test on the merged code |
| --- | --- | --- |
| Codex CLI 0.166.0 | Passed in 17.436 s | Passed in 18.483 s |
| Claude Code 2.1.282 | Passed in 8.478 s | Passed in 9.080 s |

Run both gates with `B4APP_LIVE_CODEX=1 B4APP_LIVE_CLAUDE=1 swift test --disable-automatic-resolution --filter ThreadImportLiveTests`. Both gates default to off.

1. The external CLI received a random word and replied with “ready”. The coordinator imported the returned native ID in its original folder. The initial history contained the two messages and no local turn.
2. After closing and restarting the coordinator on the same database, the test reopened the stored thread. Its next prompt asked for the word without supplying it. The reply matched the word exactly. Two reconciliations retained the original native ID, exactly one completed local turn, all four messages in order and stable display item IDs.
3. Reconciliation preserves live rows, so cached replies alone cannot prove native persistence. The expanded test restarted the coordinator again, cleared only this test thread’s display cache and verified it was empty. A plain read rebuilt the four messages as snapshot rows and retained the native ID, project folder, local turn ID and available continuity.

The second run used the application code from commit `062816f7`. The test does not cover a held external writer, subagent or tool history, very long sessions, paired-device delivery or native deletion.
