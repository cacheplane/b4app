## 2027-01-02: The reveal's pace and the settled documents, with nothing built or run locally

A streaming reply is revealed by elapsed time and only for a window that can be seen, and settled replies stay parsed across a thread switch. Decision: [D-453](../decisions/D-453-a-reveal-paced-by-time.md), which lists the limits.

**Nothing was built or run locally.** Other sessions held the Mac, and the owner said this step's test runs lean on CI. No Swift was compiled, no test was run and neither app was built, so CI's run is the first build of this change. **No test was seen to fail before its change,** and CI cannot show it, since it gets the tests and the code together. Which tests fail on the old code is known by reading only, and is listed below with the values.

**Nobody has seen the text move.** So nothing is claimed about whether the movement looks even, whether the text, which may now move slightly faster, reads well, or whether a really covered window stops and resumes the pace.

**The cache's bound, 2 MB of text, is an unmeasured guess.** No footprint was read on either platform, and the plan's rule, to stop and ask the owner if the footprint grows by over 20 MB, has not been applied.

`swift format lint --strict`, `Scripts/docs-index.sh --check`, `Scripts/check_target_dependencies.py`, `git diff --check` and `Scripts/ci_scope.py` were run. This change selects the package tests, the app builds and the iOS layout tests. Neither `ci_scope.py` nor `test-swift.sh` needs a change: no suite is new, and none that is changed here newly calls `SystemMotion.on()`. The hosted tests of a paced reveal turn Reduce Motion off for their own view, which lasts no longer than the view, and expect the store to be paced.

The branch was cut from `584e4a6b`, step 9 (D-449) on top of step 8 (D-448), and step 9's later head, `1bb35e55`, was merged in after the three tasks. Neither step was on main yet. This step's own change touches only `Sources/WorkspaceUI`, `Tests/WorkspaceUITests` and documents.

### CI

Run 53245778709 on `5a493bba` (this change on steps 8 and 9, before main's later commits were merged in) passed every check: the macOS and iOS app builds, the iOS layout tests, and the Swift package tests, 3897 tests in 359 suites in the main process and 1098 in 142 in the coordinator's. No work budget in `TranscriptBudget` was raised. The merge of main after that run (D-450 to D-452) passed lint and was not compiled with this change before it merged. No Release build has been made, and nobody has seen the text move.

### Which tests fail on the old code, by reading

**Proofs,** with what the old code gives

| Test | Expects | Old code |
|---|---|---|
| `MessageStreamTests.aLateTickCatchesUpInOneReveal` | 29 characters after one tick three beats late, in one reveal | 10 |
| `TranscriptSignpostsTests.aLateTickIsOneMark` | One mark, `[[29]]` | `[[10]]` |
| `TranscriptScrollTests.aCoveredWindowIsNotPaced` | The whole reply shown and no timer, one turn of the main queue after the window is covered | Nothing shown, and the timer runs |
| `MarkdownViewTests.aSettledDocumentIsParsedOnce` | 2 parses | 3 |
| `MessageStreamStoreTests.goingBackToAThreadParsesNothing` | 2 parses | 3 |

The first three also need the new test scaffolding to compile: `beats:` on `ManualTicker.fire`, and `cover(_:)` on the hosted window.

**Proofs of the new types only,** which do not compile before them:

- `MessageStreamTests`: `twoHalfBeatsAreOne`, `aDrainedStreamOwesNothing`, `timeThatDidNotPassCountsForNothing`, `aVeryLateTickShowsEverythingOnce`, `aDisplayTickerReportsTheTimeSinceTheLastTick` and `aDisplayTickerRestartedInsideATickMeasuresFromThere`.
- `MessageStreamStoreTests`, who sees the text: `aStoreIsPacedWhileAnyoneSeesIt`, `aViewerIsJudgedWhole`, `aTranscriptThatLeftStaysGone` and `onlyTheBackgroundIsUnseenOnAPhone`.
- `MessageStreamStoreTests`, the cache: `aChangedTextIsParsedAndReplacesItsOwn`, `aSecondStoreOnTheCacheDoesNotParse`, `aReplyThatStreamedIsKeptWithoutAParse`, `theThreadReadLongestAgoGoesFirstAndTheNewestStays`, `aForgottenThreadOrAccountLeavesNoText` and `aThreadMissingFromASnapshotLeavesNoText`.

**Guards,** whose rule is the old one too. Some need the new scaffolding or registration to compile.

- `MessageStreamTests.completionDrainsWithinNineBeatsHoweverGrouped`, and that suite's earlier tests, unchanged but for `onTick`'s argument.
- `MessageStreamStoreTests.theRevealFollowsReduceMotionAndTheScreen` and `aPageUsesTheLiveStoreThroughTheDocumentHandoff`.
- `TranscriptSignpostsTests.aRevealIsMarkedWithTheBytesItShowed`: an ordinary tick is marked as before.
- `MarkdownViewTests.aTokenDoesNotRerunTheGrouping` and `TranscriptWorkTests.aTokenReachesOneBlock`, which now expect the store to be paced. An immediate store would pass the same counts with no tick at all. The rest of `TranscriptWorkTests` changes only in its window and its Reduce Motion.
- `TranscriptScrollTests.aPinnedReaderStaysAtTheEndThroughAPacedReveal` and `aHeldReaderIsNotMovedByAPacedReveal`, and the iOS layout suite's `TabSwipeTests`.

### What changed against the plan

- **The plan was amended first,** for what had landed since (D-436 to D-449) and for Reduce Motion being on on GitHub's Macs. That a snapshot also forgets the threads it does not list was added there.
- **After review:** the store hears of a covered window from AppKit's notification directly and not only by a SwiftUI update; a deleted thread is refused by the cache for good; time below zero counts as none; and tests were added or made stricter for when the clock is read, a ticker restarted inside a tick, and a transcript that left.
- So `aCoveredWindowIsNotPaced` now fails on the old code at its expectation, where the plan had it time out after 60 s.
- The failing runs, the run of the suites and the Debug builds were left to CI. The live reply and the footprint are deferred, and are no condition for merging.

### Not shown

- No live reply was watched. It is real inference and needs the owner's yes, not yet given.
- No real window was covered, minimised or hidden, and no iPhone was sent to the background. The tests simulate occlusion. That macOS reports a really covered window in time needs a look by hand.
- The iPhone's two wirings are held by no test: that the scene's phase reaches the store, and that a page's store takes the model's cache. CI compiles them, in the iOS build.
- `StreamingTickTimingTests` is compiled by CI and not run. Its window now counts as visible, so its next numbers may not compare with earlier ones.
- `TranscriptWorkTests` also counts its window as visible now, so the card's moving edge is drawn there. Whether `TranscriptBudget` still holds is CI's to show. No budget was changed.
- No Release build has this change, neither app was opened with it, no recording was made in Instruments, and no speed is claimed.
