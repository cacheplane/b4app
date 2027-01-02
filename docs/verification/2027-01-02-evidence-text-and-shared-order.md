## 2027-01-02: Evidence text and the shared order, with nothing built or run locally

A closed step row builds no evidence text, the transcript and the Mac's card read one order of a thread's items, and the Mac builds that order once a change. Decision: [D-449](../decisions/D-449-one-order-for-the-transcript-and-the-card.md), which lists the limits.

**Nothing was built or run locally.** Other sessions held the Mac, and the owner said this step's test runs lean on CI. No Swift was compiled, no test was run and neither app was built, so CI's run is the first build of this change. **No test was seen to fail before its change,** and CI cannot show it, since it gets the tests and the code together. Which tests fail on the old code is known by reading only, and is listed below with the values.

**No Release build has this change, and neither app was opened.** CI builds the apps' code only in Debug. By reading, nothing in `Sources` or `Apps` names `RenderWork.counts`, which exists only in Debug, outside `RenderWork.swift`. The Release build and the look by hand wait for a free Mac and are no condition for merging.

`swift format lint --strict`, `Scripts/docs-index.sh --check`, `Scripts/check_target_dependencies.py`, `git diff --check` and `Scripts/ci_scope.py` were run. This change selects the package tests, the app builds and the iOS layout tests. Neither `ci_scope.py` nor `test-swift.sh` needs a change: `ThreadOrderTests` and `ToolEvidenceTests` host no window and wait on nothing, and fall in CI's last ordinary batch. The new hosted test is in `ThreadCardViewTests`, which already runs in the batch that takes one test at a time.

The change was built on `f2621e3f`, step 8 (D-448), which was not yet on main. It touches only `Sources/WorkspaceUI`, `Tests/WorkspaceUITests` and documents.

### CI

Run 53245761346 on `3cbb4bd5` (this change with main merged in, step 8 included) passed every check: the macOS and iOS app builds, the iOS layout tests, and the Swift package tests, 3876 tests in 359 suites in the main process and 1098 in 142 in the coordinator's. No Release build has been made.

### Which tests fail on the old code, by reading

**Proofs,** with what the old code gives

| Test | Expects | Old code |
|---|---|---|
| `DenseTranscriptTests.onlyAnOpenedAgentBuildsEvidence` | 0 evidence reads for three closed rows, 1 with the agent open | 3, then 7 |
| `RenderWorkTests.theCardsLastCommandReadsNoEvidence` | No evidence read | 1 |
| `RenderWorkTests.aProjectionCountsItsTurnsAndReadsNoEvidence` and `aCardCountsItselfAndReadsNoEvidence` | No evidence read | 3 and 3, and 2 |
| `WorkCardTests.theCardReadsTheTranscriptsOrder` | "✓ 1 step" in the card, and a jump to the command goes there | No such row, and the jump is a row of the transcript |
| `DenseTranscriptTests.revealReadsTheOrderThatIsDrawn` | The command's jump opens `t1`; the unsent message's opens nothing | Both name `t2` as what to open, which is not drawn |
| `ThreadCardViewTests.oneNewItemIsPutInOrderOnce` | 1 order | 2 without the memo, or 3 if the card's first hold ends in between |
| `TranscriptWorkTests`, the `orders` budgets of a tool's start and live output | At most 1 | 2 without the memo |

The last two rows need the count of orders, so they are traced through the shared order without its memo.

**Proofs of the new types only,** which do not compile before them: `ThreadOrderTests.onlyAnEarlierSendThatNeverLeftGoes`, `theMemoBuildsForNewItemsAndForASupersededSendAlone`, `anotherThreadOfTheSameShapeHasItsOwnOrder` (fails on a memo that does not go by the address) and `aJumpMakesNoOrderOfWhatIsDrawn` (1 order; 7 by reading if nothing passes the memo on), and `orders` in the two dictionaries of `RenderWorkTests`.

**Guards,** which hold on the old rule too, or would probably pass without what they guard. Those on `ThreadOrder` and its memo need the new types to compile.

- `ToolEvidenceTests.hasDetailIsWhatTheDetailShows`, `ToolEvidenceTests.aDirectoryAloneOpensNothingAndANullInputHidesTheArguments` and the check in `TranscriptCorpusTests`: a row opens exactly when it did. The old rule is kept in the test to compare with.
- `DenseTranscriptTests.aMessageOfOnlySpaceIsNoAnswer`.
- `ThreadOrderTests.itemsWithOneSequenceKeepTheirPlace`: Swift's sort keeps the order in practice.
- `ThreadOrderTests.anArrayThatHasGoneIsNeverTakenForAnother`: a memo that did not keep its array fails it only if an address is used again.
- `TranscriptCorpusTests`, every scenario with a kept order and with one built each time, in both forms; and no order for a token in `TranscriptWorkTests`.
- The existing suites hold that nothing else changed, among them `TranscriptWorkTests.anEditInTheMiddleStillShows`, `DenseTranscriptViewTests.aJumpToAStepWithNoRowSaysSoAndMovesNothing`, `TranscriptSignpostsTests`, `StepRowTests`, `TurnLineTests`, `CardProblemTests` and `TranscriptGrowthTimingTests`.

### Growth, from CI only

These are ratios of `TranscriptGrowthTimingTests` from CI's `swift-timing` artifacts, n against 16n, and the test fails at 64. Nothing was timed on this Mac. The runs come from different hosted Macs, so the numbers inform and do not gate (D-432), and they say nothing of speed.

"Before" is three runs whose projection, card and growth test are the same code as this change's base. The artifacts expire on 2027-01-09.

| Run | Commit | Text: line | Text: card | Text: workCard | Items: line | Items: card | Items: workCard |
|---|---|---|---|---|---|---|---|
| 53206344352 | `244bb532` | 1.74 | 1.57 | 1.75 | 19.09 | 15.39 | 16.98 |
| 53218083329 | `d727690d` | 1.67 | 1.63 | 1.58 | 14.98 | 15.39 | 14.51 |
| 53223319733 | `c0a64a4c` | 1.52 | 1.67 | 1.57 | 18.34 | 16.68 | 17.29 |
| Range | | 1.52 to 1.74 | 1.57 to 1.67 | 1.57 to 1.75 | 14.98 to 19.09 | 15.39 to 16.68 | 14.51 to 17.29 |

"After" is one run of this change with main merged in.

| Run | Commit | Text: line | Text: card | Text: workCard | Items: line | Items: card | Items: workCard |
|---|---|---|---|---|---|---|---|
| 53245761346 | `3cbb4bd5` | 0.71 | 1.02 | 1.01 | 14.07 | 17.73 | 18.08 |

With sixteen times the text, the three text ratios were 1.52 to 1.75 before and are 0.71 to 1.02 in this run: a longer tool output no longer costs a closed row more. It is one run on one hosted Mac, so it informs and does not gate. The items' ratios are within or near the range before, as expected: this change does not make the order cheaper to build, it builds it once.

### What changed against the plan

- **The plan was amended first,** for what had landed since (D-436 to D-448). A jump to an item nothing draws stays `notDrawn`, as D-438 has it, and not `missing`. The memo's test changes one part of its key at a time.
- **After review,** tests were added or made stricter, with no change in `Sources`: the two `ThreadOrderTests` on another thread and on a jump, a third item in the memo's test, and the card's own jump in `theCardReadsTheTranscriptsOrder`.
- The failing runs were left out, and the run of the suites, the timing runs and the Debug builds were left to CI. The Release build is deferred.

### Not shown

- The card's missing command was traced and never seen, before or after. By hand, on the Mac: an opened step, and "Show in Transcript" for a command between two sends that never left, while an agent still works. Neither was done.
- That the transcript and the card are given one items array in one update is read from the code. The `orders` budgets and `oneNewItemIsPutInOrderOnce` are what would show it.
- `TranscriptWorkTests` cannot see the evidence a card's last command used to read, since its threads always have a command running. `theCardsLastCommandReadsNoEvidence` holds that.
- No iPhone or iPad was used, no recording was made in Instruments, and no speed is claimed.
