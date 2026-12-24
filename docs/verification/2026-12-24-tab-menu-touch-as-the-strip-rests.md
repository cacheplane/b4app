## 2026-12-24: A touch on a tab's menu as the strip would rest

`TabStripTests/testClosingATabToTheLeftKeepsThePage` failed with "The closed tab leaves" on both tries in run 51519705018 (pull request 406), and on `main` in run 50969573620 (2026-12-22). The message is new since the strip rests (D-336, 2026-12-19).

- **The failed run's trace** (`layout-trace.log`): the tap on "Close tab" reached the app both times and was cancelled after 0.07 and 0.06 s. It came 2.55 and 2.51 s after the strip's touch ended, as the strip rests. The run's two other taps on a tab's menu came 2.19 and 2.20 s after it, and were taken.
- **On a Simulator here** (iOS 26.5): of five taps aimed at that moment, the three that came 2.54, 2.61 and 2.64 s after the strip's touch were cancelled and the menu stayed; those at 2.42 and 3.23 s were taken. An earlier probe at eight other moments lost none.
- **The test**, `testATabsMenuKeepsATouchAsTheStripWouldRest`, holds the finger on the item across that moment. On the old code the touch was cancelled 3 times of 3; with D-354 it was taken 3 times of 3.
- **The strip still rests:** captures show it bright on arrival, dim 4 s later, bright under a menu open for 4 s, bright as the menu is dismissed, and dim 6 s after that.
- Not tried on a physical iPhone.
