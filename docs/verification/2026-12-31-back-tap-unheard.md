## 2026-12-31: A tap on Back that the iPhone app never hears is made again

`ThreadListLayoutTests.testLargestText` failed twice on a Mac on 2026-12-30, "Back returns to the list": once in a run of four classes and once in five repeats. It opens a thread and taps Back at once.

**The tap went to another window.** Opening the first thread after a launch brings its text field, and iOS makes `UITextEffectsWindow`, the keyboard's, over the whole screen. For a moment the system can give that window a touch meant for the app's own. In the Simulator's log of that evening, three taps on Back were lost before the measurements below, and three touches went to that window: the same three, both of the test's failures among them. The five lost in the table went there too. XCTest counts such a tap as sent. The slide that brings the thread is not the cause: a tap during it was heard, and one 0.1 s after it was lost.

**`isHittable` does not tell.** While that window is there XCTest can find no point on Back to press, or one at the edge of the round button (20, 66 in place of 38, 84), which it calls hittable.

**The fix is in the tests.** The harness counts the touches the app's window hears (`fixture.touches-heard`), and `tapBack` (`Waits.swift`) taps the middle of Back, and again only while that count has not moved since before the first tap, looked for over a second. Every test that taps the navigation bar's Back uses it.

One Mac, iPhone 17 Pro Simulator, iOS 26.5, with changes made by hand and taken out again:

| Tap on Back | Before | After |
|---|---|---|
| In the first moment after the thread opens (XCTest's wait for an idle app taken out) | 5 of 10 lost | 9 of 20 went to the keyboard's window; each was tapped again, and none was lost |
| Under a window that takes one touch | lost | goes back |

In every launch of the second column the app heard one tap on Back, never two.

The seven classes that tap Back ran on the final change: 100 of 103 passed, `testLargestText` among them. No failure was at Back: two are the tests below, and the third, `testAnAnswerPressedAsTheListChangesIsNotSent`, is the one `2026-12-31-hold-start-stamp.md` corrects, which this branch did not have yet. With that fix and `D-421`'s changes merged in, 102 of 103 passed, those three among them. `testSwipesPageBetweenTabs` failed at "A swipe while writing does not page", 20 s after its last Back; `2026-12-14-tab-gesture-tests-on-hosted-runners.md` and `2026-12-26-background-page-freeze.md` have the same failure, and it is in the table below.

### Three other tests that fail here, with and without this

Repeated on the same busy Mac. The first two ran ten times with this change and then ten without it (load 16 to 58). The third ran in turns, five at a time, 20 with and 20 without (load 23 to 125):

| Test | Passed with | Passed without |
|---|---|---|
| `TabStripTests.testATabsMenuKeepsATouchAsTheStripWouldRest`, "The menu took the choice" | 3 of 10 | 1 of 10 |
| `ThreadListLayoutTests.testAPromptLeavesWithItsThread`, "The list can be used again" | 10 of 10 | 6 of 10 |
| `TabSwipeTests.testSwipesPageBetweenTabs`, "A swipe while writing does not page" | 20 of 20 | 17 of 20 |

The first is the failure in `2026-12-24-composer-small-menus.md`: the touch on "Close tab", 0.75 s after the long press ended, is cancelled 0.06 s after it began. The second looks once, as soon as the alert is gone. The third had also been run before that, not in turns: 10 of 15 without the change at a load of about 110 to 170, and 8 of 15 with it, ten of those at a load near 300. None is changed here.

### Not looked at

- Whether a finger on a real iPhone can lose a tap the same way: the window is the system's, and here the loss came within about a second of opening the first thread after a launch.
- Other taps the tests make just after a thread opens, which still go once.
