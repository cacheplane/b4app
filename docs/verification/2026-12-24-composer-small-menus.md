## 2026-12-24: The composer's small menus

Checked on a Mac running macOS 26.5 with Xcode 26.6, in this branch's worktree, on 2026-12-24, first at 5ff2e0ec and then, after the branch's review, at d3475cc5, the last change to the code before main was merged; "The gate" says which check ran on which, and "After merging main" has the merged code's. The decision is D-356. origin/main had been merged in at 8af099ba. The tests ran against the fixture runtimes and a local PostgreSQL; the layout tests ran against the fixture app on this checkout's own Simulator (an iPhone 17 Pro on iOS 26.5). No live provider, hub or iPhone was involved, and neither app was launched.

**The Mac's menus have not been opened.** The macOS smoke suite did not run on this code. macOS asks the owner to approve UI automation; the one attempt, on 32e925e1, ended before any test began with "Authentication canceled. Canceled by user.", and it was not tried again. The suite was only built. So these are not shown by any test or picture:

- each of the Mac's menus opening, and changing its own setting and no other
- another provider, chosen in its menu, going back to "Default model" and "As configured"
- the cursor being in the field after a choice, and staying there after Escape or the "Start in" list
- the menus' logos, headings and checks on screen
- `/` and the palette by keyboard with the new row under the field (`PaletteSmokeTests`)

`ComposerMenusSmokeTests` covers the first three and attaches pictures of the fourth. It has never run, so it may need a fix itself; the review found places where it could have failed for the wrong reason, and they were changed at a98bf589. CI runs the whole suite. What the menus list, what choosing does to a draft, that every choice is reported to the composer and that a thread's field then takes the cursor are covered by unit tests, which draw the items outside a menu, and the iPhone's menus were opened on the Simulator.

### The gate

At 5ff2e0ec:

| Command | Result |
| --- | --- |
| `./Scripts/docs-index.sh --check` | passed |
| `swift format lint --strict` over every tracked Swift file of Sources, Tests and Apps, and Package.swift | nothing printed |
| `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 swift test --skip-build --filter '^(WorkspaceStorageTests\|CoordinatorTests)\.' --skip "$discovery"` | 885 tests in 114 suites passed |
| `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=4 swift test --skip-build --filter "$discovery"` | 57 tests in 7 suites passed |
| `swift test --skip-build --skip "^(WorkspaceStorageTests\|CoordinatorTests)\.\|$discovery"` | first run: 2 of 3058 tests **failed** on their waits (below); second run, on the same build: 3058 tests in 292 suites passed |
| `B4APP_TIMING=1 swift test --skip-build --filter 'ParserTimingTests\|CodeColouringTimingTests'` | 13 tests in 2 suites passed |
| `./Scripts/test-ios-layout.sh`, the whole suite | 84 passed, 1 **failed** (below), none skipped; the failed one alone then passed 18 times of 18 |
| `./Scripts/generate-project.sh` | project written |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'` | BUILD SUCCEEDED |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'` | BUILD SUCCEEDED |
| `xcodebuild build-for-testing` of the macOS smoke suite | TEST BUILD SUCCEEDED; **not run** |
| `grep -rn "ComposerSummaryLine\|composer-summary" Sources Tests AGENTS.md` | nothing found |

At d3475cc5, after the review's fixes:

| Command | Result |
| --- | --- |
| `./Scripts/docs-index.sh --check`, with these records | passed |
| `swift format lint --strict` over the tracked Swift files the fixes changed | nothing printed |
| `swift build` and `swift build --build-tests` | built |
| `swift test --skip-build --skip "^(WorkspaceStorageTests\|CoordinatorTests)\.\|$discovery"` | 3068 tests in 293 suites passed, first run |
| `./Scripts/test-ios-layout.sh`, the whole suite | 86 passed, none failed or skipped |
| `./Scripts/generate-project.sh` | project written |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'` | BUILD SUCCEEDED |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'` | BUILD SUCCEEDED |
| `xcodebuild build-for-testing` of the macOS smoke suite | TEST BUILD SUCCEEDED; **not run** |

The review's fixes change `WorkspaceUI`, its tests and the two UI suites, so CI's other three parts of `swift test` were not run again.

The first table's four `swift test` commands are those of CI's "Test" step, in its order, and `$discovery` is its pattern. They used one PostgreSQL cluster in `B4APP_TEST_POSTGRES_DIR`, stopped afterwards. The app builds also had `-derivedDataPath .build/AppBuilds`. Neither smoke build was of its commit alone: each also compiled three smoke files that are not committed, a changed `SmokeApp.swift` and the new `SmokeScript.swift` and `SidebarLookSmokeTests.swift`.

### After merging main (c26c49e6)

Main's clean-up (#413) was merged on 2026-12-25 as 8b098ab6, and everything below ran on that commit unless the table says otherwise. Main had made `ComposerPickerRow` the iPad's alone, which is kept, and had deleted the Mac's place palette as unused. This branch's folder control opens the palette, so the palette and its tests stay.

| Command | Result |
| --- | --- |
| `./Scripts/docs-index.sh --check` | passed |
| `swift format lint --strict` over the tracked Swift files of Sources, Tests and Apps, and Package.swift | nothing printed |
| `swift build` and `swift build --build-tests` | built |
| `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 swift test --skip-build --filter '^(WorkspaceStorageTests\|CoordinatorTests)\.' --skip "$discovery"` | 896 tests in 115 suites passed |
| `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=4 swift test --skip-build --filter "$discovery"` | 58 tests in 7 suites passed |
| `swift test --skip-build --skip "^(WorkspaceStorageTests\|CoordinatorTests)\.\|$discovery"` | 3078 tests in 293 suites passed |
| `B4APP_TIMING=1 swift test --skip-build --filter 'ParserTimingTests\|CodeColouringTimingTests'` | 13 tests in 2 suites passed |
| `./Scripts/test-ios-layout.sh`, the whole suite | on 8b098ab6: 85 passed, 1 **failed** (below). On 96d48c4e, which changes only that test file: 86 passed, none failed or skipped |
| `xcodebuild build`, `B4App-macOS` and `B4App-iOS`, as above | BUILD SUCCEEDED, both |
| `xcodebuild build-for-testing` of the macOS smoke suite | TEST BUILD SUCCEEDED; **not run** |

The layout failure was the tests' own. `GlassComposerTests.testModelPickerSwitchesBetweenMirroredRuntimes` failed with "Failed to determine hittability of "picker-runtime" Button". That suite run alone once then failed the same way in another test, `testALongSlashListScrollsInTheRoomOverTheField`, and passed its other eight. The load average was between 78 and 190. The first run's recording shows the screen drawn correctly and the keyboard still rising with the choices on it: a new thread takes the cursor as it opens, and XCTest fails a test that asks whether a moving element can be hit. The tests now wait for the keyboard and for the row to be at rest (96d48c4e). With that, the suite passed three times over, 27 of 27, at a load average that began at 155 and fell to 27. No limit was raised.

The merge's review then found the same single look in `BannerLayoutTests`' `testHealthyComposerJourney`, which had not failed. It waits in the same way since dccfdf54, and the whole layout suite on that commit passed: 86 passed, none failed or skipped, at a load average of up to 103.

The lint left out the changed `SmokeApp.swift` that is not committed, and the smoke build again compiled it and the two other uncommitted smoke files. Main's changes to the hub, its chart, `Infra` and `Scripts/package.sh` (with `package-signing.bats`) were not tested here: this branch touches none of them. The Mac's menus are still unopened.

### Failures on the way

The first four are waits or time limits running out on a shared Mac, whose load average was between 40 and 280 on 10 cores. No limit was raised.

- `PaletteModelTests.filteringALargeWorkspaceIsFast` took 253.8 ms against its 250 ms limit in one run on 32e925e1. The suite alone then passed, 12 of 12.
- `ImportJourneyTests.recentsAndProjects` ran out of its 60 s wait ("timed out waiting for selection preview") in one run on b49ec07c. Alone it passed in 49.8 s, which is close to the limit. It does not use the composer.
- `TranscriptScrollTests.openingATurnLeavesItsLineWhereItWas` ("timed out waiting for the transcript to settle") and `ViewSettingsModelTests.theThreadsWaitForTheSettingsOnConnect` ("timed out waiting for the server list is out") failed in the gate's first run of the third part. With only their own suites running they passed, in 1.5 and 0.05 s, and the whole part then passed.

The last is not a time limit, and its cause is not known:

- `TabStripTests/testATabsMenuKeepsATouchAsTheStripWouldRest`, D-354's test, failed in the whole layout run: "The menu took the choice". It is about a thread's tab strip, not the composer. The fixture app's trace shows the touch on "Close tab" cancelled 0.06 s after it began. It came 0.81 s after the strip's own touch ended, so this was not the strip coming to rest after 2.5 s, which D-354 cured. In the 18 passing repeats the touch came 0.91 to 2.06 s after, so a touch that follows the long press very closely may be what is lost; that was not tested. Alone it passed 6 times of 6 and then 12 of 12, and it passed in the whole run on cf31b3e4. This branch does not change the strip. The same test was not repeated on main.

During the review's fixes:

- The first shorter `/` list still failed its layout test, "Under the navigation bar": where the scroll view touched the bar's edge, iOS let it reach on under the bar. One point is now kept between them.
- One whole layout run did not run at all: `xcodebuild` refused a result path that already existed, and the script printed the summary of the older run it found there. It is not counted. The run in the table wrote to a new path.

### The `/` list

A runtime with many commands makes a long list. It was up to eight rows tall whatever room it had, and an earlier version of this record called its lost rows an older fault. That was wrong: main had not been compared. The row this branch adds under the iPhone's field lifts the field, by 48 pt for one line of choices, 92 for two and 136 for three, and the list with it. The list is now never taller than the room between the field and the navigation bar, and scrolls there. It is one rule for every screen that shows the list (`SlashFit`).

With the fixture app at 375 pt, the keyboard up and twelve made-up runtime commands beside the app's own; the bar ends at y 116, and the list's top and foot are in points:

| Screen and text size | Before | After |
| --- | --- | --- |
| New thread, default | -106 to 387 | 116 to 387 |
| New thread, largest standard | -121 to 372 | 116 to 372 |
| New thread, largest accessibility | -215 to 283 | 116 to 283 |
| A thread, default | -14 to 479 | 116 to 479 |
| A thread, largest accessibility | -48 to 450 | 116 to 450 |

- Before, on the new-thread screen at the default size, `/environment`, `/model`, `/permissions` and the runtime's first command could not be brought below the bar by scrolling. In a thread, which this branch does not change, `/model` and `/permissions` stood behind it.
- `GlassComposerTests.testALongSlashListScrollsInTheRoomOverTheField` failed on the old list with those four commands. It now scrolls every command wholly into view and taps the first, on the new-thread screen at the default and the largest accessibility size and in a thread at the default size. A thread at the largest accessibility size was only pictured.
- On the Mac the same list went 178 pt past the top of a new-thread window 480 pt tall, drawn offscreen, and it stays inside now (`SlashListTests`). The row picked with the arrow keys is always in view, also when the list gets shorter.
- In a room smaller than one heading and one row (129 pt with the footer on the iPhone, 117 on the Mac) the list keeps that height. It goes past the edge by its heading at most, and stands over the field for the rest. A phone on its side with the keyboard up is such a room, looked at once on the Simulator: one row shows below the bar's title, takes a touch and scrolls. **The card covers the field on the new-thread screen there, and most of it in a thread,** so the words typed after `/` are hidden while the list is up. At a98bf589 the card kept clear of the field instead, and on the new-thread screen the bar took the touches of its rows.
- At the accessibility sizes the list's rows and headings keep their standard heights, so their words crowd each other and the footer is wider than the card. This is older, and was left.

### The narrowest Mac line

With "customer-portal-billing-service", Claude Code, nothing chosen for the model and "Bypass permissions", in points:

| | with room to spare | at 432 |
| --- | --- | --- |
| folder | 213.5 | 121 |
| provider | 114 | 38.5 (its logo and arrow) |
| model | 102.5 | 102.5 |
| permission | 150 | 150 |

Beside a hidden question's button (182 pt), in a thread's narrowest column, 480 pt, with "Bypass permissions": the button and the permission (150) are whole, and nothing is pushed out. The provider is its logo, and "Default model" is cut to 43 of its 102.5 pt, since the model is the last to give way. A thread's row draws no folder, so a long one changes nothing there.

### A 375 pt phone

The iPhone's row takes two lines there even with nothing chosen: the folder at y 443, the other two at 487. Its room is 327 pt. "Default" with its logo is 98 pt, "Permissions" 129.3, and the folder at its least 110, which is 10 pt too much. Nothing is cut. At 402 pt it is one line.

### What was looked at

The pictures are not in the repository.

- **The Mac's row, closed,** light and dark, drawn offscreen by the snapshot tests rather than by the running app: a thread, a thread with a permission, a new thread, a long folder at 420 pt, the narrowest line, "Starting…", a failed start, a blocked reason, and the pointer on the model. They match the approved mockup.
- **The iPhone's new-thread screen on the Simulator:** the keyboard up and down and "Starting…" in light and dark, the permission menu in light and dark, the model menu and the "Start in" sheet in light, long names at 375 pt with each provider, and the largest standard and largest accessibility text sizes at 375 pt. Also a thread's composer with its ＋ menu.
- **The `/` list on the iPhone's new-thread screen** at the largest standard text size, before and after it was moved above the field. Before, "/perm" covered the folder and the model.
- **A long `/` list,** before and after its height was limited, on the five screens of the table above, and what the first command opens on three of them. Also the list on a phone on its side, after only.
- **The iPad's row,** which this work does not change: the fixture app's new-thread screen on the iPhone Simulator, told that its width is regular, in light with nothing chosen. It is the old row, plain words with no arrows. No iPad was used.

### Not checked, and known

- **The Mac's menus,** as above. That a choice made in an open menu puts the cursor in the field has been seen by nobody and no test.
- **A real iPhone.**
- **VoiceOver speaking the row,** on either platform. The tests read the accessibility tree.
- **Tab with the Mac's full keyboard access on.** A menu opened that way has no hover fill, since the fill follows the pointer only.
- **A 375 pt phone.** The fixture app was held to 375 pt on a 402 pt one (`LAYOUT_WIDTH`), so a difference in the safe areas would be missed.
- **Chosen names at the accessibility text sizes.** Only the default words were checked there, and a long permission may be cut.
- **On iOS, a failed start, a blocked reason and a B4 agent's row** were not pictured. The agent's row has a unit test, which draws the iPhone's style in a Mac window.
- **The keyboard on the iPhone's new-thread screen.** Nothing found on that screen puts it away: a tap on the empty area and a swipe down both left it up. The open tabs under the row show only while it is down, so they are hard to reach there. This is older than this work, and the tests hide the keyboard through the fixture app.
- **Known: two connections of one runtime look alike in the iPhone's row,** since only the runtime's logo is drawn there. The field's placeholder names the connection ("Message Claude Code (work)"), and so does VoiceOver on the model's control.
