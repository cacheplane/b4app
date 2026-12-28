## 2026-12-27: A covered list is not drawn again by news that changes nothing

`PhoneListViewsTests.aCoveredListDoesNotFollowTheSelection` failed now and then on CI in its last
expectation: once for a card and once for a row, each covered by an open thread and drawn again while the
test watched. The app was wrong, not the test, so D-347's rule that a covered list redraws nothing did not
hold. No rule changes.

**The cause.** Cards and rows read `showDetail`, which was a closure in the environment. When the system
tells a window something (its screen, the power state, a locale or accessibility setting), SwiftUI hands
every view in it the environment again, with that closure made anew and never equal to the last. Each card
and row was drawn again, covered or not. `Self._printChanges()` named `_showDetail` alone every time. A
collapsed project's heading does not read it and was not drawn again. `showDetail` is now a value,
`ShowDetail`, that holds the split view's column.

**What was measured** on macOS 26.5, with a temporary probe sending the hosting view each piece of news
between the test's first count and its first move of the selection:

| News | Reads by a covered card, and by a row, before | After |
| --- | --- | --- |
| The window's screen, its backing, its appearance, its key state | 1 each | 0 |
| The power state, SwiftUI's global environment | 1 each | 0 |

Before the fix this failed the test for the card and the row, at the expectation CI names. The new
`aCoveredListIgnoresNewsThatChangesNothing` keeps the check: without the fix a covered card and row read the
time 3 times for 3 pieces of news and once more when the shell around them is drawn again; with it, never.

**Not the cause.** A main thread held for up to 3 s at a time, the accessibility flag turned off and on,
other windows opening and closing, and 330 s beside the rest of `WorkspaceUITests` (two tests at a time) all
gave no read. That news of this kind is what failed CI is inferred: it is the only thing found that gives
the same failure. Which news arrives there is not known, since none came on this Mac by itself.

**The test had a hole.** With `SidebarRow`'s covered rule broken on purpose, the row was drawn again on each
move and the test still passed, before the fix as after it, since its line is not read again with it. The
test now also asks, right after each move, whether the window owes a drawing. With the rule broken in the
card and in the row it fails for both.

The nine suites that draw or open a row, a card or a popover passed (332 tests), and `B4App-iOS` builds for
the Simulator. The iPhone layout tests were not run here.
