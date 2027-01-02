## 2027-01-02: Three suspected costs on the Mac counted in one CI run, with nothing built or run locally

Whether three costs the code suggests are there: the thread wrapped again as the right panel slides (c1), the whole draft measured again (c2), and a waiting file change split again at each key (c3). Decision: [D-454](../decisions/D-454-three-suspected-costs-counted.md), which gives the verdicts and lists the limits. Nothing was fixed.

**Nothing was built or run locally.** Other sessions held the Mac. No Swift was compiled there, no test was run and neither app was built, so CI was the first compile. **No Swift test was seen to fail before its change.** Only the case in `test_swift_batches.py`, which lists the new suite, was.

**The numbers are one run on one GitHub-hosted Mac, in Debug.** They are first measurements. Nothing is claimed about a Release build, or about how many frames a real Mac draws. The five local runs the plan first asked for were not made, and the two CI runs it then put in their place are one so far.

### The measuring run

[Run 53259646464](https://github.com/cacheplane/b4app/actions/runs/53259646464), job ["Swift package tests"](https://github.com/cacheplane/b4app/actions/runs/53259646464/job/164935683506) (164935683506), on commit `7e757e14`: a `macos-26` runner, image `macos-26-arm64` 20261215.0569, Xcode 26.6. It ran on step 12's branch, which held this step's head, `bdf0c71b`, with main (D-450 to D-452) merged in, and step 12's own commits. Step 11's own run (53255814529) was still waiting for a runner. By reading, step 12 changes none of what is counted here: it adds a callback beside each reveal and times the opens and the sends, and touches neither the field, the file change nor the window's columns. The base is main at `4683af74` (D-448, D-449 and D-453 landed); the thresholds were set after the run, in `04007637`. D-453 landed after the run too, which had its code from this branch.

| | The spec allows | Counted | Verdict |
|---|---|---|---|
| c1, widths in one slide, 10 turns, 29 rows | 2 | 6, in 17 widths of the column | confirmed |
| c1, widths in one slide, 60 turns, 152 rows | 2 | 3, in 7 widths of the column | confirmed |
| c1, control at 1600 pt, 10 and 60 turns | 1 | 1 and 1, in 22 and 11 widths of the column | text that keeps its width counts as 1 while the column moves |
| c1, a held reader's row, as the column narrows | 0.5 pt | 24.0 pt | confirmed |
| c1, the same row, once the column is wide again | 0.5 pt | 0.0 pt | back where it was |
| c1, a reader at the end | still there | 0.0 pt below it, before and after | stayed |
| c2, measures of the draft a key, one paragraph | 1 | 10 at 1,024 and at 16,384 characters | confirmed |
| c2, the same, a line break every 80 characters | 1 | 5 at 1,024 and at 16,384 characters | confirmed |
| c2, measures while a reply grows, 51 reveals at each of 0, 1,024 and 16,384 characters | 0 | 0 | not confirmed |
| c3, splits a key of a waiting `Write` of 5,000 lines | 0 | 3, so 15,000 lines | confirmed |

Each of four keys gave the same number. Every measure was of the whole draft: the characters are the measures times the draft's length, 163,850 to 163,880 a key for the longer paragraph. c2's control for a growing reply saw the card's clock drawn twice with no measure. c3's keys made no projection, no card and no order. D-432's first count of c3 was 3 too.

**The 24 pt belongs to this workload** (seed 13, replies of 600 characters): it is the sum of the lines gained by every reply above the row, and here that is one line. Another seed or length has another number. Wrapping the same 59 replies with the app's font in a script outside the app agrees: all have 7 lines at both widths but turns 21 and 57, which go from 6 to 7, and only turn 21 is above the middle. That is a calculation and not a count of what the app drew.

**The tests that failed** there were `theTextIsWrappedOnceForASlide` at both sizes, `aHeldReadersRowStaysAsTheColumnNarrows` and `aKeyMeasuresTheDraftOnce` in all four cases, each at the spec's limit. These are the findings. The first failed also because the slide at 10 turns ended at 595.0 pt and not at 612. No other test of this step failed. One of step 12's did, by design on a temporary commit.

### The slide that ended 17 pt short

The log of that job lists the widths of both slides, from the last at full width:

| Turns | Widths of the text, in points |
|---|---|
| 10 | 672, 663.5, 629, 605, 595.5, 595 |
| 60 | 672, 662, 612 |

- 595 is 612 less 17, what a scroll bar that is always shown takes on this macOS (`BackgroundTasksViewTests` has the same number). The column was at its full 660 pt, so the slide had ended.
- The test had put the bar away, so it was probably back; the test does not look for it. That AppKit can change the style it prefers while the process runs is noted in `BackgroundTasksViewTests`. Nothing in `Sources` sets the style of the transcript's bar. That this is what happened was not seen. The 17 pt were missing in one of the four slides that end beside the panel.
- **The bar is not the finding.** 605 and 595.5 are under 612, the least the layout gives the text, so the 17 pt were gone by then. By the slide's curve, the last five widths with a bar are of frames drawn evenly, 21 to 23 ms apart up to the slide's end, and without one they are not, so they were probably gone for all five. Without a bar the same frames have 5 widths, or 6 if it came later. Either is over 2.
- **What was changed in the test.** It puts the bar away again before each press, takes the end width with up to 20 pt less for a bar, and does not judge a held reader's row beside one, since that is another width. The column must still end at 660 pt, so a panel that did not open still fails.

### How the thresholds were set

- **Findings, now held at today's cost.** `aKeyMeasuresTheDraftWithinItsBudget` (was `aKeyMeasuresTheDraftOnce`): 10, and 5 with line breaks. `aHeldReadersRowMovesWithinItsBudget` (was `aHeldReadersRowStaysAsTheColumnNarrows`): 24 pt as the column narrows, and still 0.5 pt once it is wide again. They were renamed because the old names said what is not so. The key test now waits until ten passes in a row measure nothing, before the first key and after each. The counts above were taken with a fixed wait of about 180 ms, so a later measure could have been counted for the next key, or not at all for the last.
- `aSlideWrapsTheTextWithinItsBudget` (was `theTextIsWrappedOnceForASlide`): 16 widths, a bound and not a measurement. The slide lasts 0.22 s by the clock, and by its curve the text is under its full width for the last 77 ms at most. The test takes at least 8 ms a pass, which makes about 11 widths, and the rest is room for a pass that draws twice. A tighter number would fail on a Mac that draws more frames.
- **Unchanged.** `aTickLeavesTheDraftUnmeasured` at 0, a guard from here on. `aKeySplitsAWaitingWriteWithinItsBudget` at D-432's 3.
- **Guards from the start:** `withRoomTheTextKeepsItsWidth`, `aReaderAtTheEndStaysThere`, and the checks that the letters land, the draft keeps its length and the card says 5,000 added. No test here proves a fix.
- **Against the plan.** It would have dropped the assertion on the widths and put the held row in `withKnownIssue`. A bound says more than no assertion, and a number in points also notices if the row moves further.

### What CI found first

The first run to compile this step, [53245783256](https://github.com/cacheplane/b4app/actions/runs/53245783256) on `011b653e`, stopped at a compile error in the c3 test: a local function used `RenderWork.Kind` as a dictionary's key outside the main actor, where its `Hashable` conformance is. `bdf0c71b` puts the function on the main actor. The measuring run is the first that compiled and ran these tests.

### CI

The measuring run above compiled this step and was red in the "Swift package tests" job, by the findings and by step 12's test. That job took 37 minutes of its 45. Its "App builds" job (164935683539) built the iPhone's app for the Simulator and the Mac's, both in Debug, and passed the macOS smoke tests. The iOS layout tests had not finished when this was written.

The branch's own run, 53255814529 on `bdf0c71b`, passed its "App builds" job (164923835339) too. Its Swift tests, at the thresholds from before the measuring run, then finished red by the same findings and printed a second set of counts, on another hosted Mac: every count held by a test is the same as in the measuring run (6 and 3 widths, 1 in both controls, 24.0 pt and 0.0 pt for the held row, 10 and 5 measures a key, 0 measures in 51 reveals, 3 splits a key). Only the number of columns a slide drew differs (8 for 7 at 60 turns, 31 for 22 and 12 for 11 in the controls), which is why the widths are held by a bound. Its iOS layout tests had not finished.

The green run, on this branch with the thresholds as they are now: run 53269632714 on `0d01830d` passed the Swift package tests, 3905 tests in 361 suites in the main process and 1103 in 142 in the coordinator's, the first compile and run of the changed tests. Its counts, a third set: 3 splits a key; 10 and 5 measures a key; 24.0 pt and 0.0 pt for the held row; 1 width in both controls; 3 widths at 60 turns; and 4 widths at 10 turns, ending at 612 pt, now that the test puts the scroll bar away before each press (6 before, ending at 595 pt). So the bar made two of the six, and the count without it is 4, still over the 2 the spec allows. Its app builds and iOS layout tests had not finished when this was written; the same code's app builds passed in the two runs before.

### Checked locally

`swift format lint --strict`, `Scripts/docs-index.sh --check`, `Scripts/check_target_dependencies.py`, the unit tests of `Scripts/tests` and `git diff --check`.

### Not checked

- **The changed tests.** They have not been compiled or run since the thresholds were set.
- **A Release build.** That the counters and the recorder compile out of one is known by reading.
- **The iPhone.** No local build was made, and its rotation and text size were not counted. CI built its app for the Simulator ("CI" above), and its layout tests had not finished when this was written.
- **The app.** It was not opened, so how the slide looks, and whether any of the three costs can be felt, is not known.
- A divider's drag, a window being resized and the sidebar's own slide.
- The draft's other layout for each key, on one line in a hidden `Text`, which is read from the code and not counted.
- Codex's waiting file change. By reading, the field does not split today's, since it passes no item. An older Codex's, which carries its files in the request, it would split.
