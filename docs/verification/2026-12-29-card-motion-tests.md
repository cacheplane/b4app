## 2026-12-29: The card's motion tests have motion on GitHub's Macs

`anApprovalOpensAGapUnderItsStep` and `aChangeOnTheWayTurnsRoundWithoutAJump` failed now and then in CI, on `main` and on pull requests, and passed on a repeat. The card went from one place to the other (432 to 474 points) in one step.

**Cause.** GitHub's image for its Macs turns Reduce Motion on (`images/macos/scripts/build/configure-system.sh` in `actions/runner-images`: `defaults write com.apple.universalaccess reduceMotion -bool true`). The app then moves nothing, as it should. The tests judge motion only from frames less than 80 ms apart, so they passed there while the machine was too slow to judge and failed when it kept up. A longer wait, a retry or a quieter neighbour could not mend that.

**Fix, in the tests alone.** `ThreadCardViewTests` answers "off" for the system's setting inside its own process (`SystemMotion`); the Mac's setting is not touched. `aRowOpensThroughHeightsBetween` checks first that rows do move in this process, so slowly (5 s) that a busy machine sees it, and says so if they do not. `withReduceMotionPlacesChangeAtOnce` still turns Reduce Motion on for its own view.

**The 26-point jump is not in the app.** The record of pull request 490 has the card growing from 158 to 184 points when a plan advances as its turn ends. That needs the system's setting on and the view's own environment (`\._accessibilityReduceMotion`) off, which only a test can do: SwiftUI then takes the movement out of the transition that opens the new command row, while the old row still closes by its height. The app takes both from the one setting.

| Check, on this Mac | Result |
|---|---|
| Setting off, the test's window visible or hidden | the three motion tests pass; the card stays 158 points through a plan's advance, a turn's end, and both at once |
| The same with the main thread held 0.15 s and 0.4 s at a time | the same |
| The system's setting answered "on", nothing else changed | the three motion tests fail as in CI, 432 to 474 points in one step; the card stays 158 points through a plan's advance |
| "On" for the system, off in the view | 158 to 184 points and back over the movement, as in the record of 490 |
| The new tests, with the setting answered "on" | the three fail, and the new check says why |
| The new tests in four processes at once, three times over | 12 of 12 runs pass |
| The bounded batch of `Scripts/test-swift.sh`, four at once | 140 tests pass |
