## 2026-12-26: The iPhone's thread in front after a launch into its Background page

Checked on a Mac running macOS 26.5, in this branch's checkout, on 2026-12-26. The change is D-376, which amends D-353. The layout tests ran against the fixture app on an iPhone 17 Pro Simulator (iOS 26.5). No iPhone, iPad, live provider or hub was involved, and the app itself was not launched. The Mac was shared, at a load average between about 30 and 660.

| Command | Result |
| --- | --- |
| `./Scripts/test-ios-layout.sh --without-building` with the two launch tests, main's code | 2 of 2 failed: the swipe test on "The thread does not count as in front", the Back test timed out before its check |
| The same, main's code with temporary traces in the shell | 2 of 2 failed: "The thread does not count as in front", after Back and after a swipe back |
| The same two tests, with the fix | 2 of 2 passed |
| `testTheThreadIsInFrontAsTheWindowChangesWidthAfterALaunchIntoItsPage`, with the fix | passed |
| `BackgroundPageTests`, `TabSwipeTests`, five `CardAnswerLayoutTests` of the covered list, `testOpeningACardAndComingBack`, `testNotificationOpenJourneys`, with the fix | 29 of 29 passed, none skipped |
| `swift format lint --strict --recursive Sources Tests Apps Package.swift` | clean |

- **Failing first.** On the first run on main's code the swipe test failed on the fault, but the Back test timed out reading the screen before it reached the check (the freeze below). On the second run, with temporary traces in the shell, both failed on the fault. The trace showed Back from the page setting the preferred column to the list while the list still counted as visible, from an `onAppear` at launch with no `onDisappear` after it.
- **The width test's first version failed,** with the fix, because it expected the thread after the first narrowing. Back from the page leaves the list as the preferred column, so a window that narrows then shows the list; the thread is rightly not in front there. The test now says so. The first check after Back was added after the review: with the shell's old `onAppear` and `onDisappear` switched back in by a temporary flag the test fails there ("The thread does not count as in front, after Back from its page"), and with the fix the same build passes.
- **The wide window** is the harness's stand-in on the iPhone Simulator (`regular-width`), not an iPad.

- **A sheet over the list on a phone on its side** does not make the thread count as in front. With Settings, then Search, open over the list, upright and on its side (750 by 382 pt), after a plain open and after a launch into the page, the answer stayed "no" and the list never left its window; the old shell gave the same. Temporary code turned the scene and traced the answer.

### Found and left alone

- **Opening a failed task's notification can freeze the iPhone app.** With the page pushed as its thread opens, UIKit logs "Observation tracking feedback loop detected" and the main thread is held on "Loading thread…". It is older than this change. Every launch into the page that was counted on main's code looped (5 of 5), and held the main thread from 18 s to 111 s at a load average over 400. In builds with temporary switches and traces, one warm open looped too (19 s, load 142), and launches with the load near 100 were held for about 2 s to 6 s. It did not happen on a plain launch into the thread (2 of 2), when the page was opened 6 s later, or without the thread's pager (read from UIKit's message, which D-377 found is not a sure sign). The composer's capsule (`GlassComposer`) is redrawn on every turn of the loop. Its cause was found and fixed afterwards (D-377). On a slow runner it can also fail the tests that open the page this way.
- **The profile button is missing** from the list after the window goes wide, narrows over a thread, and Back returns to the list. It is there when the window narrows straight to the list. Seen in the harness only.

The joined branch's last runs are in `2026-12-26-background-page-freeze.md`.

Not checked: a real iPhone or iPad, a real notification, that a reply is then marked read or its banner held back on screen (both read `isDetailOnScreen`, which is what the tests check), and the Swift package's own tests, which do not build this shell's iOS code.
