## 2026-12-26: The iPhone's freeze on opening a thread's Background page

Checked on a Mac running macOS 26.5, in this branch's checkout, on 2026-12-26. The change is D-377, which amends D-310. Everything ran against the fixture app on an iPhone 17 Pro Simulator (iOS 26.5). No iPhone, iPad, live provider or hub was involved, and the app itself was not launched. The Mac was shared, at a load average between about 20 and 250.

| Command | Result |
| --- | --- |
| `BackgroundPageTests/testPushingThePageSettles`, the page before the change | 4 of 4 failed: the navigation stack asked for 59, 72, 91 and 153 layouts while the main queue waited (the limit is 20) |
| The same test, with the fix | 6 of 6 passed: 3 each time |
| `BackgroundPageTests`, `TabSwipeTests` and `GlassComposerTests`, with the fix | 35 of 35 passed, none skipped |
| `swift format lint --strict --recursive Sources Tests Apps Package.swift` | clean |

### How the cause was found

Temporary traces and switches, none of them committed, one launch into the page at a time. "Layouts" are the window's root view's, in the first 6 to 10 s.

| Screen and destination | Layouts | Launches |
| --- | --- | --- |
| The app, launched into the thread without its page | 42 to 45 | 3 |
| A split view and a stack with none of the app's views, a destination that is a plain struct | 13 to 15 | 4 |
| The same, a destination with two `@Environment` values | 791 to 6,137 | 4 |
| The same, a destination that is an `if` | 12, and 1,110 to 6,666 | 1, and 3 |
| The app's shell cut down, a conditional destination | 296 to 7,056 | 6 |
| The same shell, a plain struct | 34 to 39 | 4 |

In the app itself the page's own animation hides that number, so the times its destination was made again were counted: 24 to 70 before (4 launches), and 2 with a destination that holds the model and the thread's id (4 launches). Leaving the environment out but keeping the whole thread was not enough: 4 to 181 (4 launches).

- **What asks for each layout** was read from the debugger's stacks and from a hook inside the app: `UpdateViewDestinationRequest.enqueue()` in the root view's layout, then `NavigationAuthority.flushRequestQueue()`, then the root view's `setNeedsLayout`.
- **Ruled out**, each by taking it out and still seeing the loop: the composer's focus and line height, the pager, the bar above the keyboard, the thread's toolbar, the sheets, the shell's environment values, the list, the status banner, the navigation bar's fonts, and the binding.
- **It does not need the page pushed early.** With the push put off until 3 s after the thread opened, 1 launch in 4 looped.
- **UIKit's "Observation tracking feedback loop detected" is no measure.** Runs with about a thousand turns logged none, so earlier results read from it (that the loop needs the pager, or an early push) do not hold.

### What else was seen

- **The test's first version failed once in 4 with the fix.** It counted every layout while the main queue waited, and one run at a load average over 110 reached 68. Three launches before the fix and one after it, traced, showed why that count will not do: before, the navigation stack asked for 63 to 110 layouts in the wait; after, it asked for none and the layouts were 16 ms apart, an animation's frames. The failed run itself was not traced. The test now counts only what the navigation stack asks for.
- **Two tests failed once in the run before the last,** at a load average over 110: `testSwipesPageBetweenTabs` ("A swipe while writing does not page") and `testTheThreadIsInFrontAsTheWindowChangesWidthAfterALaunchIntoItsPage` (a UI query timed out). Both passed in the full run after it and in 3 more runs of the two alone. The first was seen once before this change too (`2026-12-14-tab-gesture-tests-on-hosted-runners.md`).

Not checked: a real iPhone or iPad, a real notification, other iOS versions, and the Swift package's own tests, which do not build this page's iOS code. SwiftUI's source is not public: that it compares the destination with its last value is read from which destinations loop.
