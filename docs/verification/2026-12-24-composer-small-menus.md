## 2026-12-24: The composer's small menus

Checked on a Mac running macOS 26.5 with Xcode 26.6, in this branch's worktree, on 2026-12-24 at 5ff2e0ec, the last commit that changes code. The decision is D-356. origin/main had been merged in at 8af099ba. The tests ran against the fixture runtimes and a local PostgreSQL; the layout tests ran against the fixture app on this checkout's own Simulator (an iPhone 17 Pro on iOS 26.5). No live provider, hub or iPhone was involved, and neither app was launched.

**The Mac's menus have not been opened.** The macOS smoke suite did not run on this code. macOS asks the owner to approve UI automation; the one attempt, on 32e925e1, ended before any test began with "Authentication canceled. Canceled by user.", and it was not tried again. The suite was only built. So these are not shown by any test or picture:

- each of the Mac's menus opening, and changing its own setting and no other
- another provider, chosen in its menu, going back to "Default model" and "As configured"
- the cursor returning to the field after a menu, Escape or the "Start in" list
- the menus' logos, headings and checks on screen
- `/` and the palette by keyboard with the new row under the field (`PaletteSmokeTests`)

`ComposerMenusSmokeTests` covers the first three and attaches pictures of the fourth. It has never run, so it may need a fix itself. CI runs the whole suite. What the menus list and what choosing does to a draft are covered by unit tests, and the iPhone's menus were opened on the Simulator.

### The gate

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

The four `swift test` commands are those of CI's "Test" step, in its order, and `$discovery` is its pattern. They used one PostgreSQL cluster in `B4APP_TEST_POSTGRES_DIR`, stopped afterwards. The two app builds also had `-derivedDataPath .build/AppBuilds`. The smoke build was not of 5ff2e0ec alone: it also compiled three smoke files that are not committed, a changed `SmokeApp.swift` and the new `SmokeScript.swift` and `SidebarLookSmokeTests.swift`.

### Failures on the way

The first four are waits or time limits running out on a shared Mac, whose load average was between 40 and 280 on 10 cores. No limit was raised.

- `PaletteModelTests.filteringALargeWorkspaceIsFast` took 253.8 ms against its 250 ms limit in one run on 32e925e1. The suite alone then passed, 12 of 12.
- `ImportJourneyTests.recentsAndProjects` ran out of its 60 s wait ("timed out waiting for selection preview") in one run on b49ec07c. Alone it passed in 49.8 s, which is close to the limit. It does not use the composer.
- `TranscriptScrollTests.openingATurnLeavesItsLineWhereItWas` ("timed out waiting for the transcript to settle") and `ViewSettingsModelTests.theThreadsWaitForTheSettingsOnConnect` ("timed out waiting for the server list is out") failed in the gate's first run of the third part. With only their own suites running they passed, in 1.5 and 0.05 s, and the whole part then passed.

The last is not a time limit, and its cause is not known:

- `TabStripTests/testATabsMenuKeepsATouchAsTheStripWouldRest`, D-354's test, failed in the whole layout run: "The menu took the choice". It is about a thread's tab strip, not the composer. The fixture app's trace shows the touch on "Close tab" cancelled 0.06 s after it began. It came 0.81 s after the strip's own touch ended, so this was not the strip coming to rest after 2.5 s, which D-354 cured. In the 18 passing repeats the touch came 0.91 to 2.06 s after, so a touch that follows the long press very closely may be what is lost; that was not tested. Alone it passed 6 times of 6 and then 12 of 12, and it passed in the whole run on cf31b3e4. This branch does not change the strip. The same test was not repeated on main.

### The narrowest Mac line

With "customer-portal-billing-service", Claude Code, nothing chosen for the model and "Bypass permissions", in points:

| | with room to spare | at 432 |
| --- | --- | --- |
| folder | 213.5 | 121 |
| provider | 114 | 38.5 (its logo and arrow) |
| model | 102.5 | 102.5 |
| permission | 150 | 150 |

### What was looked at

The pictures are not in the repository.

- **The Mac's row, closed,** light and dark, drawn offscreen by the snapshot tests rather than by the running app: a thread, a thread with a permission, a new thread, a long folder at 420 pt, the narrowest line, "Starting…", a failed start, a blocked reason, and the pointer on the model. They match the approved mockup.
- **The iPhone's new-thread screen on the Simulator:** the keyboard up and down and "Starting…" in light and dark, the permission menu in light and dark, the model menu and the "Start in" sheet in light, long names at 375 pt with each provider, and the largest standard and largest accessibility text sizes at 375 pt. Also a thread's composer with its ＋ menu.
- **The `/` list on the iPhone's new-thread screen** at the largest standard text size, before and after it was moved above the field. Before, "/perm" covered the folder and the model.
- **The `/` list at the largest accessibility size,** 375 pt wide, the keyboard up, above the field and, with the code changed for the look, below it. With the fixture's three commands the list above has its heading behind the navigation bar and the top 19 pt of its first command under it; all three can be tapped. Below, all three can be tapped too, but the list covers the choices and its foot is behind the keyboard. A long list is under "Not checked, and known".
- **The iPad's row,** which this work does not change: the fixture app's new-thread screen on the iPhone Simulator, told that its width is regular, in light with nothing chosen. It is the old row, plain words with no arrows. No iPad was used.

### Not checked, and known

- **The Mac's menus,** as above.
- **A real iPhone.**
- **VoiceOver speaking the row,** on either platform. The tests read the accessibility tree.
- **Tab with the Mac's full keyboard access on.** A menu opened that way has no hover fill, since the fill follows the pointer only.
- **A 375 pt phone.** The fixture app was held to 375 pt on a 402 pt one (`LAYOUT_WIDTH`), so a difference in the safe areas would be missed.
- **Chosen names at the accessibility text sizes.** Only the default words were checked there, and a long permission may be cut.
- **On iOS, a failed start, a blocked reason and a B4 agent's row** were not pictured. The agent's row has a unit test, which draws the iPhone's style in a Mac window.
- **The keyboard on the iPhone's new-thread screen.** Nothing found on that screen puts it away: a tap on the empty area and a swipe down both left it up. The open tabs under the row show only while it is down, so they are hard to reach there. This is older than this work, and the tests hide the keyboard through the fixture app.
- **Known: a long `/` list does not fit on the iPhone's new-thread screen while the keyboard is up.** The list is up to eight rows tall whatever room it has, so its top goes under the navigation bar and off the screen, and scrolling cannot bring those rows back. With 15 commands (the app's three and twelve made up for the look), at 375 pt:
  - At the default size `/environment` and `/model` are out of reach, and at the largest standard size `/permissions` too. The list stands in the same place whether it is asked for above or below, since below it does not fit and falls back to above. So the move above the field did not cause this.
  - At the largest accessibility size six commands are out of reach either way: above, the app's three and the runtime's first three; below, the runtime's last six, behind the keyboard. Below would also cover the choices, so the list stays above.
  - Typing more of a name shortens the list and brings the command back, and the app's three commands are also the row's own choices. Limiting the list's height to the room over the field would fix it; that was not done here. A thread's `/` list was not looked at.
