## 2026-12-15: Discover, import and continue a live session after restart

[D-305](../decisions/D-305-session-discovery.md) follow-up on [PR #321](https://github.com/cacheplane/b4app/pull/321). Both installed CLIs used their signed-in profiles, fresh disposable sessions and throwaway workspaces. Only the session created by each test was selected. No manual ID fallback was allowed.

| Runtime | Original gate | Discovery before first resume |
| --- | ---: | ---: |
| Claude Code 2.1.282 | Passed in 10.859 s | Passed in 11.304 s |
| Codex CLI 0.166.0 | Passed in 23.267 s | Passed in 26.782 s |

Run `B4APP_LIVE_DISCOVERY=1 B4APP_LIVE_CODEX=1 B4APP_LIVE_CLAUDE=1 swift test --disable-automatic-resolution --filter ThreadImportLiveTests` on a Mac with authenticated test profiles. Each run reads recent local session metadata and makes two inference calls per provider. CI leaves the flags unset.

1. The external CLI stored a random word and replied with “ready”. The original test resumed the session to check writer contention before listing it. The strengthened test requires the fresh native ID and canonical working folder to appear before any resume. All discovery calls leave the workspace change sequence unchanged.
2. A second process opened the same session. Claude Code discovery reported the live registration as busy. An isolated Codex server may see a candidate or a busy session. Both imports had to return `native_session_busy` and leave no thread. After release, the same guarded request and operation ID succeeded. The initial history held the two messages and no local turn.
3. A restarted coordinator rediscovered the session as owned by the same workspace thread. The native ID and folder were unchanged. A follow-up without the word elicited an exact match. Two reconciliations kept one completed local turn, four messages in order and stable item IDs.
4. After another coordinator restart, the test cleared only its disposable thread's display cache. Reading from an empty cache recovered the four messages as native snapshot items with the same workspace thread, native session, folder and local turn.

This checks newly saved sessions on the versions above. A missing index entry, a shared provider home or a writer opening after discovery still requires the safeguards in D-305. This gate did not exercise the import UI.
