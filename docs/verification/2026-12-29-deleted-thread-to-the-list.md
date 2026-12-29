## 2026-12-29: A deleted thread goes to the iPhone's list, and what makes Back square

One iPhone 17 Pro Simulator, iOS 26.5, on a shared Mac under heavy load. The layout harness with its fixture hub; no real account, phone or iPad.

### A thread deleted on another device

The harness records the titles of the screens in the window after every turn of the main thread (`Tests/iOSLayout/Harness/DrawnScreens.swift`), so nothing here depends on catching a frame.

| How the thread was in front | On main | After |
|---|---|---|
| Under its Background page | The page went blank and stayed; the list did not come | Page, then list, in one slide |
| Under its page, with other tabs open | Its neighbour | Its neighbour |
| After Back from that page | Stuck on the new-thread screen | Thread, then list |
| Never under a page | The column turned into the new-thread screen and slid away as that | Thread, then list |
| After Back from that page, "Close tab" on the only tab | The list did not come | The list |
| While its page slid away by Back, tapped or swiped | Stuck on the new-thread screen | The list |
| In a swipe on its page let go of early | Stuck on an empty screen | The list |
| After Back from its page, in a swipe to the list let go of early | Stuck on the new-thread screen | The list |
| In the same swipe, opened from the list | The list | The list |

The look of 2026-12-26 saw the first of these end on the list after about a second of the new-thread screen. Here it never reached the list in at least 20 seconds, in every run on main's code. Why the two differ is not known.

### What opens after Back from the Background page

Each was tried after a tapped and after a swiped Back, on main's code and on this.

| Opened then | On main | After |
|---|---|---|
| A thread, from a notification | Pushed twice: two Backs to the list | One Back |
| The same, then deleted | Its neighbour, still there twice | Its neighbour, one Back |
| A new thread | Pushed twice: two Backs | One Back |
| The same, and the thread before it deleted | Still there twice | One Back |
| A thread chosen in the list, after a second Back | One Back | One Back |
| The same, then deleted | Its neighbour | Its neighbour |

### Causes

- The page's `navigationDestination` was on the thread's view. The thread's view left in the update that closed the page, so nothing popped the page, and SwiftUI ignores a change of the preferred column while a page is pushed. With the destination on a container that stays, the page and the column leave together.
- On the owner's Back from the page, by tap or swipe, the split view itself sets the preferred column to the list, with the thread still in front. Asking for the list later is then no change, and asking for the detail pushes the column again. A page closed by the model does not do this. The shell now asks the navigation controller which column is in front.
- During a slide the column has already left the navigation controller's stack, and a swipe let go of early puts it back. The shell now waits for the slide to end. The first version of this fix did not, and left the column blank after a swipe to the list let go of early.

### Runs

| Check | Result |
|---|---|
| The four layout tests of the second round on main's sources | Three failed, each on a list that did not come back; the neighbour's, which main does right, passed |
| The two of the first round on main's sources | Both failed the same way |
| Those two with only the empty column taken out | `testAThreadDeletedInFrontGoesToTheList` failed on "A new thread was drawn"; `testAThreadDeletedUnderItsPageGoesToTheList` passed, since the column under the page leaves with it unseen |
| `BackgroundPageTests`, `TabSwipeTests`, `TabStripTests`, all, on the branch with main merged in | 40 of 40 passed |
| `ThreadListLayoutTests`, `BannerLayoutTests` (with the two tab suites, 36 in all) | Passed on the first version of the change, not run again |
| `WorkspaceUITests`: the model, delete, open-request, tabs and background-task suites, with main merged in | 75 passed |
| Every row of the first two tables but "Close tab" and "Never under a page" walked once more on the final code | All as the "After" columns say |
| The model's test of the empty column, without the opening case | Failed on it, as it should |

### The square Back button

In dark the Back button can be square. The list's profile button, which hides the glass the system puts behind a bar item (`.sharedBackgroundVisibility(.hidden)` in `SidebarView`), has a part in it. Counted on main's sources (b3e7792f), each launch by XCUITest at the largest text size, the conditions of a batch taken in turn, the shape read from the picture by a script. Compare only the counts of one batch: the app's own rate moved between them.

| Batch | The app's new thread as it is | Beside it in the same batch |
|---|---|---|
| 1 | 8 of 12 square | a bare `NavigationStack` 0 of 12, a bare split view 0 of 12 |
| 2 | 7 of 12 | the bare split view with the app's title font, with glass, with a focused field, and with glass and a focused field: 0 of 12 each |
| 3 | 4 of 12 | the profile button's glass set to visible 0 of 12, no profile button 0 of 12; the bare split view with a leading bar item, its glass shown, hidden, or hidden and pushed at once: 0 of 12 each |
| 4 | 5 of 20 | the modifier removed 0 of 20 |
| 5 | 6 of 20 | the modifier removed 0 of 20 |

Batches 4 and 5 are the test of the modifier itself: 11 of 40 with it, 0 of 40 without (Fisher's exact test, two-sided, p under 0.001). Batch 3 alone, 4 of 12 against 0 of 12, would not have carried that (p about 0.09).

The square button was not seen in the bare views that hide a bar item's glass, 0 of 24 together, which still leaves room for a rate of about one in ten. So whether the modifier is enough by itself is not known, nor what else in the app may matter. Launched by `simctl` instead, the app was round 48 times of 48, half of them in the Simulator's own dark, so a count taken that way says nothing.

Nothing was changed. The modifier is the system's own way to draw a picture in a bar without glass, and taking it off puts a glass capsule behind the profile button, which is a choice of look for the owner.

### Not looked at

A real iPhone, a real notification, an iPad, a deletion under the page at a regular width (the harness changes its window's width on an iPhone instead), the square button in a thread or in light, and either part in a TestFlight build.
