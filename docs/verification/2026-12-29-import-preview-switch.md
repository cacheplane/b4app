## 2026-12-29: A preview after moving on from another session

Mac only, with the fake Codex and Claude. Claude's account answers in 2.2 s in these tests, and is asked twice for one preview.

| Check | Before | After |
|---|---|---|
| Codex session chosen while Claude's is being read, through the coordinator (`movingOnStopsThePreviewBeingRead`, `preview`) | "Another read is still finishing" | Its preview |
| Claude's sessions listed again in that time (`list`) | "Session discovery is already running" | The list |
| Codex session chosen in that time in the import sheet (`aSessionChosenWhileAnotherIsReadHasItsPreview`) | "Preview unavailable" after 0.6 s, and still 8 s later | Its preview |
| The same with a Claude that answers at once | Its preview | Its preview |
| Every suite with import, discovery or preview in its name | | 106 of 106 |

Two tests that had failed now and then make the same move, from a Claude session to a Codex one: `ImportSmokeTests.testRecentSession` in GitHub's run 52465385684 and `ImportJourneyTests.recentsAndProjects` here under load. Neither recorded that the coordinator was busy, so that this was their cause is likely and not proven.

Not checked: the packaged app with real sessions.
