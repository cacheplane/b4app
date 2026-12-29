## 2026-12-29: A deleted thread goes to the iPhone's list, and what makes Back square

One iPhone 17 Pro Simulator, iOS 26.5, on a shared Mac under heavy load. The layout harness with its fixture hub; no real account, phone or iPad.

### A thread deleted on another device

The harness records the titles of the screens in the window after every turn of the main thread (`Tests/iOSLayout/Harness/DrawnScreens.swift`), so nothing here depends on catching a frame.

| How the thread was in front | Before | After |
|---|---|---|
| Under its Background page | The page went blank and stayed; the list did not come | Page, then list, in one slide |
| After Back from that page | Stuck on the new-thread screen | Thread, then list |
| Never under a page | The column turned into the new-thread screen and slid away as that | Thread, then list |
| After Back from that page, "Close tab" on the only tab | The list did not come | The list |

The look of 2026-12-26 saw the first of these end on the list after about a second of the new-thread screen. Here it never reached the list in at least 20 seconds, in every run on main's code. Why the two differ is not known.

Two causes. With the first put right alone, the second still kept the list away after Back:

- The page's `navigationDestination` was on the thread's view. The thread's view left in the update that closed the page, so nothing popped the page, and SwiftUI ignores a change of the preferred column while a page is pushed. With the destination on a container that stays, the page and the column leave together.
- On the owner's Back from the page, by tap or swipe, the split view itself sets the preferred column to the list, with the thread still in front. Asking for the list later is then no change. A page closed by the model does not do this. The shell now pops the column in that state.

| Check | Result |
|---|---|
| The two new layout tests on main's sources | Both failed: "The list does not come back, under its page" and "Closing the only tab shows the list" |
| `BackgroundPageTests`, all, with the change (Reduce Motion, the width change, `testPushingThePageSettles`) | 22 of 22 passed |
| `TabSwipeTests`, `TabStripTests`, `ThreadListLayoutTests`, `BannerLayoutTests` | 36 of 36 passed |
| `WorkspaceUITests`: the model, delete, open-request, tabs and background-task suites | 75 passed |

### The square Back button

In dark the Back button is square when the list's profile button hides the glass the system puts behind a bar item (`.sharedBackgroundVisibility(.hidden)` in `SidebarView`). Counted on main's sources, each launch by XCUITest at the largest text size, the conditions taken in turn, the shape read from the picture by a script:

| Screen | Square |
|---|---|
| The app's new thread, as it is | 19 of 36 (8, 7 and 4 of 12 in three runs) |
| The same, the profile button's glass shown | 0 of 12 |
| The same, no profile button | 0 of 12 |
| A bare `NavigationStack`, and a bare split view | 0 of 12 each |
| The bare split view with the app's title font, with glass, with a focused field, or with glass and a focused field | 0 of 12 each |
| The bare split view with a leading bar item, its glass shown, hidden, or hidden and pushed at once | 0 of 12 each |

The two 0 of 12 rows for the app were counted in the run where it was square 4 times in 12. The modifier is needed for the fault but not enough alone: the bare view with it stayed round, so something else in the app has a part, which was not found. Launched by `simctl` instead, the app was round 48 times of 48, half of them in the Simulator's own dark, so a count taken that way says nothing.

Nothing was changed. The modifier is the system's own way to draw a picture in a bar without glass, and taking it off puts a glass circle behind the profile button, which is a choice of look for the owner.

### Not looked at

A real iPhone, an iPad (the harness changes its window's width on an iPhone instead), the square button in a thread or in light, and either part in a TestFlight build.
