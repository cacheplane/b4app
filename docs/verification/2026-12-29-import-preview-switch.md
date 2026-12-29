## 2026-12-29: A preview after moving on from another session

Mac only, with the fake Codex and Claude. Claude's account answers in 2.2 s in the first three rows, and is asked twice for one preview.

| Check | Before | After |
|---|---|---|
| Codex session chosen while Claude's is being read, through the coordinator (`movingOnStopsThePreviewBeingRead`, `preview`) | Refused as busy, and Claude's read ran on | Refused as busy once; Claude's read is stopped, and asked again Codex's preview comes |
| Claude's sessions listed again in that time (`list`) | Refused as busy, and the read ran on | The same: the read is stopped, and asked again the list comes |
| Codex session chosen in that time in the import sheet (`aSessionChosenWhileAnotherIsReadHasItsPreview`) | "Preview unavailable" after 0.6 s, and still 8 s later | Its preview |
| A coordinator that is busy three times, for a list and for a preview (`aBusyCoordinatorIsAskedUntilItAnswers`) | Not tested; with the asking cut to one retry, the list never comes | Both come at the fourth asking |
| A coordinator that stays busy (`aCoordinatorThatStaysBusyIsLeft`) | Not tested | "Unavailable" at the preview's limit; no more asking once another session is chosen |
| A request with an old profile revision, while a preview is read | Not tested | Refused, and the preview is not stopped |
| Every suite with import, discovery or preview in its name | | 108 of 108 |
| `WorkspaceUITests` and `CoordinatorTests` | | 2,918 of 2,918 |

Two tests that had failed now and then make the same move, from a Claude session to a Codex one: `ImportSmokeTests.testRecentSession` in GitHub's run 52465385684 and `ImportJourneyTests.recentsAndProjects` here under load. Neither recorded that the coordinator was busy, so that this was their cause is likely and not proven.

Not checked: the packaged app with real sessions, and a log-out during the switch.
