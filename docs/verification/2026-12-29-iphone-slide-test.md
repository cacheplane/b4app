## 2026-12-29: A thread chosen as the list slides in is tested at any speed

`testAThreadOpenedAsTheListSlidesInStaysOpen` arrived with [#494](https://github.com/cacheplane/b4app/pull/494) and failed in three of the four iPhone layout runs that finished with it by that evening. The first, in #494 itself, was another fault, mended there: the row was pressed before the thread's column was drawn empty (`2026-12-29-deleted-thread-to-the-list.md`). The last two, `main`'s own (52574858324) and [#503](https://github.com/cacheplane/b4app/pull/503)'s (52585359426), said "Never chosen during the slide", five tries out of five.

**Cause of those two, in the test.** Back slides the thread away in about 0.4 s. In that time the harness deleted the thread, waited for the app to draw its empty column, and pressed another row. On GitHub's Macs the slide was over before the empty column was drawn, so the press came after it, where there is nothing to test. The app did what it should each time: the thread chosen stayed open. More tries do not help on a Mac that is too slow each time.

**Fix, in the harness.** The slide is not over until the row has been pressed and the press drawn: `DrawnScreens.holdNextSlide` keeps back UIKit's `completeTransition` until `letGo`. For UIKit, and for the app's `DetailStack`, the slide is then still under way. The five tries are gone, and the test now fails if the press is not during the slide. Only this test holds a slide.

| Check, on this Mac (iOS 26.5 Simulator) | Result |
|---|---|
| Before, the deletion made to arrive 0.7 s late | fails, five tries out of five, with the screens in the order GitHub had |
| After, the deletion on time, 0.7 s and 4 s late | passes, one launch each, the row pressed during the slide |
| After, with the app no longer dropping the move to the list when a thread is chosen (`stack?.forget()` taken out), on time and 0.7 s late | fails: "The thread chosen is not in front" |
| `BackgroundPageTests` on the final code | 27 passed, 0 skipped |

Neither the speed of the window's layers, nor `UIAnimationDragCoefficient`, nor the transition's `transitionDuration` made the slide any longer.

No hosted Mac has run this version yet, and the delay here was put in by hand: this Mac was not slow. The rest of the iPhone layout suite, apart from `BackgroundPageTests`, was not run here.
