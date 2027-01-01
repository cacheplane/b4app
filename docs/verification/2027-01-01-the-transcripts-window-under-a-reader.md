## 2027-01-01: The transcript's window under a reader, built and tested on CI only

A reader who scrolled back keeps the rows they had, a line they opened stays, and "Show in Transcript" reports what became of it. Decision: [D-438](../decisions/D-438-the-transcripts-window-under-a-reader.md).

**Nothing was built or run locally.** Other work held the Mac, so no Swift was compiled, no test was run, and the iPhone app was not built. CI's runs on the pull request are the first. `swift format lint --strict`, `Scripts/docs-index.sh --check`, `Scripts/ci_scope.py` and the tests of `Scripts/test-swift.sh`'s batches were run. Neither script needs a change for the new file to be built and its tests to run: `Sources/WorkspaceUI/TranscriptWindow.swift` already selects the package tests, the app builds and the iOS layout tests, and no suite was added.

**The faults are traced, not reproduced.** No test was seen to fail before its change. The plan asked for the failing output of the new tests against the old code, above all of `readingBackOnATabKeepsTheRowBeingReadInPlace` and `anOpenedTurnKeepsItsLineOnATab`. That output does not exist. That rows slid away under a reader, and that "Show" could remove its own line, is known only by reading the code.

### CI

The first run, [53173393552](https://github.com/cacheplane/b4app/actions/runs/53173393552) on `ce2e322e`, was the first time this code was compiled. Both apps built. In the package tests every test passed but two, both in `TranscriptScrollTests`: `jumpToLatestAfterMoreThanTheLimitArrivedEndsAtTheEnd` and `aSendAfterMoreThanTheLimitArrivedEndsAtTheEnd` ended short of the end.

The second run, [53177508368](https://github.com/cacheplane/b4app/actions/runs/53177508368) on `2c89bddd`, has the fix below. Its Swift package tests passed, with `DenseTranscriptTests`, `StepRowTests`, `TurnLineTests`, `TranscriptScrollTests`, `ThreadCardViewTests`, `BackgroundTasksModelTests` and `TranscriptWorkTests` among them, and both apps built. Its iOS layout tests had not reported when this was written.

CI ran the tests only with the change in place, so it does not show that the others fail without it.

### The scroll to the end waits a turn

"Jump to latest" and a send ended the hold and asked for the scroll in one update. With rows waiting below, ending the hold changes the rows in that update, and the scroll read the layout from before it: the two tests above failed on the first run. Both now go through `returnToEnd`, which lets go of the hold at once and asks for the scroll again on the main actor's next turn. The two tests passed on the second run.

### Not measured

- How many rows a tab at rest draws (`rowsDrawn`). `theRowsATabDrawsAreCounted` expects twelve for each time the rows are drawn, from the code and not from a run.
- The time or memory that 300 rows take, on any device or in any build. No speed is claimed.

### Not checked by hand

None of these was done in the iPhone Simulator, whose scroll view the hosted tests on the Mac do not cover:

- scroll back to an ended turn in a tab while messages arrive, until the running turn ends: the text being read stays where it is;
- press "Show" on an ended turn of twelve or more steps: its line, with "Hide", stays, and after a scroll to the end it is still in the transcript above;
- press "Show earlier", then "Show" on a turn among those rows: the first row stays;
- "Show in Transcript" from the Background page, then leave the tab and come back: the transcript does not jump again;
- "Show in Transcript" for a step whose history is still on the Mac: nothing on screen moves or changes.

The spoken sentence of the last one was not heard either, and the Simulator has no VoiceOver. `BackgroundTasksModelTests.aStepThatCannotBeShownIsSaidForTheNewestRequestOnly` is what covers it. A physical iPhone was not tried, and neither was the running Mac app.

### Changed against the plan

The plan let the view remember which jump it had answered. The iPhone's pager drops a page that is no longer a neighbour and makes it again, and the new view would have run the old jump. The model now remembers the newest jump answered, and a page made again is given none that was. `BackgroundTasksModelTests` and `aPageMadeAgainDoesNotAnswerAnOldRequest` cover the model and a second view. No test goes through the pager itself, from one tab to another and back.

Three smaller changes: coming to the end of the drawn rows takes a new place only while the view is held, leaving a tab ends a jump that still waits, and in the card's form every run is drawn through one structure, with its line or without.
