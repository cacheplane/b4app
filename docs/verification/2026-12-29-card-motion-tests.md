## 2026-12-29: The card's motion tests have motion on GitHub's Macs, and a command closes under its own step again

`anApprovalOpensAGapUnderItsStep` and `aChangeOnTheWayTurnsRoundWithoutAJump` failed now and then in CI, on `main` and on pull requests, and passed on a repeat. The card went from one place to the other (432 to 474 points) in one step.

**Cause.** GitHub's image for its Macs turns Reduce Motion on (`images/macos/scripts/build/configure-system.sh` in `actions/runner-images`: `defaults write com.apple.universalaccess reduceMotion -bool true`). The app then moves nothing, as it should. The tests judge motion only from frames less than 80 ms apart, so they passed there while the machine was too slow to judge and failed when it kept up. A longer wait, a retry or a quieter neighbour could not mend that.

**Fix, in the tests alone.** `ThreadCardViewTests` answers "off" for the system's setting inside its own process (`SystemMotion`); the Mac's setting is not touched. SwiftUI keeps what the first view that asked was told, so the suite also posts the notice of changed display options, and SwiftUI asks again. `aRowOpensThroughHeightsBetween` checks first that rows do move in this process, so slowly (5 s) that a busy machine sees it, and says so if they do not. `withReduceMotionPlacesChangeAtOnce` still turns Reduce Motion on for its own view.

**The 26-point jump is not in the app.** `2026-12-29-approval-snapshots-and-connections.md` has the card growing from 158 to 184 points when a plan advances as its turn ends. That needs the system's setting on and the view's own environment (`\._accessibilityReduceMotion`) off, which only a test can do: SwiftUI then takes the movement out of the transition that opens the new command row, while the old row still closes by its height. The app takes both from the one setting.

**The change made for it is undone.** It gave a plan one command row that moves from step to step. In the app the next step's name then went up over the old command, one printed on the other, each time a plan moved on. The old command closes under its step again while the next one opens under its own (D-397), and `aCommandClosesUnderItsStepAsTheNextOpens` and `aPlanMovesOnInACardThatStandsStill` hold it to that. The reads from one accessibility tree, the wait for a sampler that keeps up and the rest of that pull request stay.

| Check, on this Mac | Result |
|---|---|
| Setting off, the test's window visible or hidden | the three motion tests pass; the card stays 158 points through a plan's advance, a turn's end, and both at once |
| The same with the main thread held 0.15 s and 0.4 s at a time | the same |
| The system's setting answered "on", nothing else changed | the three motion tests fail as in CI, 432 to 474 points in one step; the card stays 158 points through a plan's advance |
| "On" for the system, off in the view | 158 to 184 points and back over the movement, as in that record |
| Pictures of a plan moving on, one moving row | the step's name and the old command overlap on the way |
| Pictures of a plan moving on, two rows | nothing overlaps, and the card stays 158 points |
| The new tests, with the setting answered "on" | the three fail, and the new check says why |
| The new tests in four processes at once, three times over | 12 of 12 runs pass |
| The bounded batch of `Scripts/test-swift.sh`, four at once | 140 tests pass |
| "On" for the system and read by a view of another suite first, then answered "off" without the notice | the motion tests fail, as in this pull request's first full run on GitHub (52570166136), where the new check named the reason |
| The same with the notice | pass |
