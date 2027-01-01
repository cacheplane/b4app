## 2026-12-31: A late answer no longer restarts a turn that ended

Found from one failure of `MirrorModelTests.theNewestPageIsReadAgainWhenATurnEnds` on GitHub (pull request 541), where a phone asked for the newest history page twice. Decision: [D-436](../decisions/D-436-a-late-answer-does-not-restart-an-ended-turn.md). One Mac.

### The cause

- Keeping back one `thread.read` taken while the turn ran, until the turn's end had been heard, gave the second page read every time.
- With reads applied after random delays of 0 to 120 ms, 62 of 304 runs failed that test, each after an old read had landed. About 200 runs under heavy load without the delays never did.
- That the failure on GitHub had this cause is a conclusion; its log does not show the order.

### The tests

Each was run without its part of the fix, and failed.

| Test | What it holds |
|---|---|
| `aLateReadDoesNotUndoATurnsEnd` (4 cases) | A refresh or an opening lands late, with the turn running or unknown: the turn, `activeTurns` and the list's row stay ended |
| `anOlderReadDoesNotUndoWhatANewerOneSaid` | Two reads answered in the wrong order |
| `aLateEventDoesNotUndoATurnsEnd` | An event from while the turn ran comes after the read that says it ended |
| `aLateReadOfTheThreadDoesNotAskForThePageAgain` | On the phone, the newest page is read once |

`aReadNewerThanWhatWasHeardWins` and `anOlderReadSaysNothingToANewerOne` hold the other side: what is newer is always shown. They guard the fix and did not fail before it.

215 tests in the eight suites nearest the change passed on the finished code. The full set was left to CI: the Mac was busy with other work, and a run of every `WorkspaceUITests` and `WorkspaceMirrorTests` test was stopped part-way.

### Not checked

- Neither app was run by hand, on a Mac or an iPhone.
- The two gaps that D-436 names as not covered were found by reading and were not reproduced.

### The iPhone's swipe test on GitHub

Run 53110852229 failed `BackgroundPageTests.testASwipeFromMidScreenReturnsToTheThreadFromTheSecondTab` on both of its tries: the swipe did not leave the Background page. The same commit passed it 10 times of 10 on a local Simulator, and the test sets off nothing this change touches.

The swipe began on the "Failed" tile. Held 0.7 s there before it moved, the finger opened the tile's menu, the menu took the swipe, and the test failed with the same words; held 0.05 s or 0.3 s, it went back. A slow runner can hold a touch that long. That this is what happened in the run is inferred: its trace was not read. The swipe now begins under the tiles, where 5 of 5 passed, and 5 of 5 held 0.7 s first.
