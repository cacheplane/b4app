## 2027-01-02: The stall meter, the spans and `/slow`, with nothing built or run locally

The app times how long its main thread is held and where an opening and a turn spend their time, keeps the last minute when the owner says `/slow`, and shows it in Diagnostics. Decision: [D-455](../decisions/D-455-stall-meter-and-slow.md), which lists the limits.

**Nothing was built or run locally.** Other sessions held the Mac. No Swift was compiled there, no test was run and neither app was built, so CI was the first compile. **No test was seen to fail before its change,** since CI gets the tests and the code together.

**No number of the meter is evidence yet.** The control in Release was not run and the meter's cost was not measured (below). The owner decided on 2027-01-02 to merge on CI alone with the meter on in every flavour.

**The last changes were compiled and run by CI only.** The fix wave after the final review, and the one fix after that, were written after the runs named first here and checked then by reading and the linter; run 53284215420, under "### CI", is the first and only run that compiled and ran them.

### CI before those changes

All Debug, on GitHub-hosted Macs.

| Run | Commit | What it showed |
|---|---|---|
| [53255827996](https://github.com/cacheplane/b4app/actions/runs/53255827996) | `a51b5e18` | The first compile. It failed on one error, `InUseRecorder.swift:29: type 'any Clock<Duration>' cannot conform to 'Clock'`: the clock's observer passed the stored property to a generic helper. `67b665de` reads the clock through a local. The run on that commit, 53258531611, was cancelled |
| [53259646464](https://github.com/cacheplane/b4app/actions/runs/53259646464) | `7e757e14` | It compiled. "App builds" passed: both apps in Debug and the macOS smoke tests. In "Swift package tests" the main process ran 3974 tests in 364 suites. The only failures were step 11's tests at their placeholder thresholds (since set, D-454) and `onlyTheAppsStartTheMeter`, which fails by design while the temporary commits of the input control are on the branch. "iOS layout tests" failed to compile the control's temporary harness (shared mutable state of another module), mended in `4b7130b1` |
| [53269652854](https://github.com/cacheplane/b4app/actions/runs/53269652854) | `afd16078` | With main and step 11's thresholds, the temporary commits still on it. "App builds" and "iOS layout tests" passed. The main process ran 3974 tests in 364 suites with one failure, `onlyTheAppsStartTheMeter`, by design |

Both runs that compiled printed `A full report is 445024 bytes`; the test's limit is 1,000,000. The worst case, moments made of turns alone, is about 774 KB by an estimate that was not run.

### The input control in CI (Step 7a)

Whether a key press on the Mac and a tap on the iPhone fall inside a span of the meter. A temporary commit, `9f0b2b0b`, and its mend, `4b7130b1`, blocked the main thread for 100 ms in each of five presses, beside five that were not held. The jobs printed:

- Mac, run 53259646464, "App builds", macOS recovery smoke tests:
  `7a Mac key press: inside a span: yes. Five presses held for 100 ms: 5 spans over 100 ms, 515 ms more wall than CPU time. Five not held: 0 spans over 100 ms, 15 ms more wall than CPU time.`
- Mac again, run 53269652854:
  `7a Mac key press: inside a span: yes. Five presses held for 100 ms: 5 spans over 100 ms, 516 ms more wall than CPU time. Five not held: 0 spans over 100 ms, 7 ms more wall than CPU time.`
- iPhone Simulator, run 53269652854, "iOS layout tests":
  `7a iPhone tap: inside a span: yes. Five taps held for 100 ms: 30 spans over 100 ms, 1997 ms more wall than CPU time. Five not held: 29 spans over 100 ms, 1478 ms more wall than CPU time.`

How to read them:

- **The Mac's holds by both measures, twice.** Five presses held gave five spans over 100 ms, and five not held gave none. The held ones waited 500 ms and 509 ms more, for 500 ms of holding.
- **The iPhone's holds by the waiting alone, once.** The number of spans does not tell the halves apart, 30 against 29: opening a thread in Debug on a hosted Simulator already makes spans that long. The held taps show 519 ms more wall than CPU time than the others, for 500 ms of holding. The printed "yes" looked at the held half only, so it is sound by that difference and not by its span count.
- **This is no Release control.** It is Debug, in a test harness, on hosted runners. It says that the meter sees input there, and it makes no number evidence.

Both commits are reverted. `git grep -nE 'StallControl|STALL_CONTROL|say_control' -- Sources Apps Tests Scripts` prints nothing, and `Scripts`, the sidebar and both harnesses are the same as main's.

### What the final review changed

The whole change was reviewed from three sides. One finding had to be fixed before merging:

- **On the Mac the meter ran while nobody could see the app.** It asked `NSApplication.occlusionState`, which AppKit's header says stays on while the menu bar shows an item of the app's, and the app keeps one while signed in. `AppVisibility` now asks the app's titled windows. Tests: `AppVisibilityTests`, with stand-in windows.

The fix wave also made these changes:

- A kept moment gives each time in whole seconds (`aMomentKeepsNoTypingRhythm`).
- A message that joined a turn keeps only its accepted time (`sendsOfOneTurnAllEnd`).
- A turn's stages come from its own events and not from an earlier turn's agents (`anotherTurnsWorkIsNotThisOnes`, `anEarlierTurnsWorkBeforeTheAcceptanceIsNotTheNewOnes`).
- The span in which the recorder writes is not counted (`theRecordersOwnWriteIsNoStall`).
- A thread that a snapshot no longer lists forgets its running turn (`aThreadMissingFromASnapshotIsForgotten`).
- What a stall is filed under, and sign-out, have tests (`aStallIsFiledUnderWhatTheOpenThreadDoes`, `anAccountThatLeftTakesItsTurnsAlong`), and `anotherTurnComesWhenAsked` gives a loaded main thread ten tries.

A second look at the fix wave found one case left. On the iPhone a message whose answer was lost is settled by a lookup, which names no item. If the message that made the turn had already ended, both kept the turn's end, and their difference was the time between the two sends. The lookup's turn carries the id of the send that made it, which now decides (`aRelayedSendFoundInAnothersTurnHasJoinedIt`).

**None of this had been compiled or run when this was written.**

### What the tests prove, by reading

**Proofs of changed behaviour,** which fail on the old code by value: the two pinned `/` lists in `PaletteTests`, the counts and positions in `PaletteSmokeTests`, and the two counts in `GlassComposerTests`.

**Proofs of the new types only,** which do not compile before them: `StallRuleTests`, `AppVisibilityTests`, the two controls and `anotherTurnComesWhenAsked` in `MainThreadStallTests`, the new tests of `InUseSpanTests`, `InUseRecorderTests`, `InUseReportTests`, `InUseSectionTests` and `PaletteTests`, but for the guards below.

**Guards,** which an empty implementation would pass or whose rule already held: `aReportFromBeforeTheMeterKeepsItsCounts`, `aFullReportIsSmall`, `everyStringIsAnEnumOrTheBinary`, `aStoppedMeterSaysNothing`, `aRefreshIsNoOpen`, `aSendThatDidNotReachIsNoTurn`, `aRelayedSendRefusedIsNotTimed`, `clearForgetsWhatRuns`, `nothingIsMeasuredWhileTheAppCannotBeSeen`, `onlyTheAppsStartTheMeter`, `recordingAddsNoProjection`, and that `/slow` has no shortcut. Two of them, `aStoppedMeterSaysNothing` and `recordingAddsNoProjection`, also fail if the meter never ran.

**Held by no test:** how the two apps tell the recorder that they are seen, asleep or in the background. CI only compiles it. Nor is the entry that a change of epoch makes in a moment.

`MainThreadStallTests` blocks and busies the thread from a timer, in Debug. It does not show that input is seen; only the controls do.

### Owed

Each needs a free Mac and the owner's yes.

- **The control in Release (Step 7b),** on the Mac and in the Simulator. If a press or a tap is missing, the numbers are not used, and the meter is mended or turned off.
- **The meter's own cost (Task 8, Step 1),** on and off, 10 runs each, in Release, beside the noise floor; and the cost of a write with a full report already stored.

### Not checked by hand

- **The Mac's windows,** signed in so that the menu bar item is there, by what Copy gives before and after. Spans are added from launch, also when the app opens behind others; none while the window is closed, minimised, on another Space, wholly covered, or the app hidden; they are added again after each, in full screen, and with Settings alone. No window of the status item, a menu or a popover is titled.
- **VoiceOver** hearing "Kept the last minute on this device." after the button and after `/slow`.
- **A real iPhone,** by TestFlight: a tap is seen, a push that launches the app in the background starts no meter, and App Store Connect takes the build with the privacy manifest as it is.
- **An older build over a newer one:** the counts stay and the new lists go, as read from the decoders.
- The section, its buttons at the larger text sizes, the slow moments and `/slow` have not been seen on screen. Neither app was opened, and no Release build was made.

### Checked locally

`swift format lint --strict`, `Scripts/docs-index.sh --check`, `Scripts/check_target_dependencies.py`, the unit tests of `Scripts/tests` and `git diff --check`. `Scripts/ci_scope.py` needs no change: this selects the package tests, the app builds and the iOS layout tests.

### CI

The green run, on the branch without the temporary commits and with every change above: run 53284215420 on `1afc3d03`. Swift package tests passed: 3987 tests in 365 suites with no issue (1103 tests in 142 suites in the coordinator's process), among them `onlyTheAppsStartTheMeter`, `AppVisibilityTests` and `aRelayedSendFoundInAnothersTurnHasJoinedIt`; it printed `A full report is 445024 bytes`. App builds passed (the macOS and iOS Debug builds and the macOS smoke tests). Workflow and shell lint, Change scope and the hub's job passed. The iOS layout tests were still running on that head when this was written and were not waited for; they last passed on `afd16078` (run 53269652854), before the final review's fixes. The commit that writes this paragraph changes records only and was only linted.
