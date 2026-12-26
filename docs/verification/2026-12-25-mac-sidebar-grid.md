## 2026-12-25: The Mac sidebar's grid

The gate for D-365: one margin per column, New thread and view options over the tiles, rows and cards without times, and a card's Hide. **The pictures, the suites and the app builds are done. The owner tried the harness window by hand on 2026-12-25, on the build with the review's fixes and on fixture data, and reported that it works; the smoke journeys that click it have not run.** He was asked to click New thread and view options near their top edges, which lie inside the title bar's area, and a card's Hide; what else he looked at is not known. The same day's earlier hand check was of a build before this work.

### Commands

The Mac carried other work throughout, with load averages from 30 to 380. The package tests ran in CI's split, on one cluster of this checkout's own.

| Check | Result |
|---|---|
| `B4APP_SNAPSHOT_DIR=<dir> swift test --filter ListSnapshotTests` | 25 tests passed |
| `swift test`, `WorkspaceStorageTests` and `CoordinatorTests` (8 at a time) | 896 tests in 115 suites passed |
| `swift test`, the session discovery and import suites (4 at a time) | 58 in 7 passed |
| `swift test`, everything else, first run | 3,154 in 299, one failing: `aDragJustPastTheDeadZoneCommits`, a test new in this gate that compared a `CGFloat` with a `Double`. The test was corrected |
| The same, second run | 3,154 in 299 passed |
| `B4APP_TIMING=1`, the parser and code colouring | 13 in 2 passed |
| `swift format lint --strict --recursive Sources Tests Apps Package.swift` | Clean |
| `B4App-iOS` (Simulator) and `B4App-macOS` builds | Both built, unsigned; neither was opened |
| `./Scripts/test-ios-layout.sh` | 80 passed, none skipped, on this checkout's Simulator (iPhone 17 Pro, iOS 26.5) |
| `xcodebuild build-for-testing` of the smoke project, `SDK_STAT_CACHE_ENABLE=NO` | Built. **No journey ran:** the suite needs the owner's password on this Mac |
| `Scripts/docs-index.sh --check` | Passed |

After the review's fixes (`83df6e0a`, which changed four files the phone shares), the table's rows were not all run again. Run again on that code: the focused suites for the changed files (272 tests in 12 suites, and the 25 list pictures), `swift build`, the lint, the `B4App-iOS` Simulator build (built), and `./Scripts/test-ios-layout.sh`: 79 of 80 passed under a load average near 96, with `GlassComposerTests.testNewThreadComposerIsAGlassCluster` failing to find a hit point on `composer-plus`; `GlassComposerTests` then passed alone, 4 of 4. The full package tests and the `B4App-macOS` build were not run again.

Earlier full runs of `WorkspaceUITests` during this work each had a few failures, nearly all time-outs, in suites it does not touch (`SessionBrowserTests`, `ImportJourneyTests`, sign-in, transcript scrolling), and each passed alone. In the runs above `SessionBrowserTests` and `ImportJourneyTests` ran in a process of their own (the third row), so these runs do not show them passing beside the other UI tests.

### Pictures

Every Mac window and sidebar picture was looked at, light and dark, most of them at a reduced size (the margins themselves are held by `SidebarGridTests`, which reads drawn pixels): the window at 740, 900, 960, 1200 and 1800 pt with each pair of sides that fits, the sidebar in both arrangements and under each tile, the cards with their asks, the rows with task markers, and the right panel's toggle. `docs/screenshots/mac-window-light.png` and `-dark.png` are the new 1200 pt ones.

- New thread, view options, the tiles, the cards' boxes, the rows' titles and marks, the headings and the footer share one margin on each side. The selected row's fill reaches past both.
- No row and no card has a time, and no marker has a word. A failed task is a red glyph, two running tasks a lime one with "2".
- Cards start at their own padding, with Hide at the right end of the buttons, in both appearances.
- A failed card says "The turn failed.", with or without a brief. The first pictures had "Failed 20 min. ago" because the snapshot harness drew its cards with no content; it now gives them the model's own, and draws New thread and view options over the tiles. A Mac card given nothing to say, which in the app is only one already leaving, now draws its state with no time.
- The search's edges are the transcript's and the composer's wherever no hidden side's button needs the room, at 1800 pt too. With a side hidden it is narrower and still centred.
- Both toggles' glyphs end on the margin.
- The phone's list and cards, drawn on the Mac, keep their marks at the left and their times.

Seen and left as they are:

- The error banner over the list stands about 4 pt from the first card, where a notice stands 8 from what follows it. Also older.

### The smoke journeys

- `WindowChromeSmokeTests.testTheTopRowAnswersARealHand` now also clicks New thread and a card's Hide, on a failed thread the fixture seeds. A card is one element to accessibility, so its button cannot be found by `card-hide`: the journey clicks by position, at the right end of the card's last line.
- `BackgroundPanelSmokeTests` expected New thread in the thread's row while the sidebar is hidden. It now expects it gone, and back with the sidebar. `PaletteSmokeTests` clicks it with the sidebar showing, and is unchanged.

### Not done

- `NoticeBox.page` and the phone's own notice numbers say the same thing in two places; `SidebarMetricsTests` now pins the phone's.
- `PhoneListViewsTests.aPhoneCardHasNoHideButton` checks the card's actions and its title line, not that nothing is drawn beside its buttons.

### For the owner

1. Click New thread and view options, and look at each as it is pressed and at view options while its menu is open (both dim since the fixes below).
2. Hide a card with its button, then with the "Hide card" accessibility action.
3. Hide the sidebar: there is no New thread button then. Say if you want a small one in the thread's row.
4. Look at the grid with the system set to always show scroll bars, and in full screen with the sidebar hidden.
5. Run `./Scripts/test-macos-smoke.sh SDK_STAT_CACHE_ENABLE=NO` and give the password it asks for, or let CI's run be its first.

### Fixed on 2026-12-26

These were listed above as seen and left, or as not done. **When this was written they had been checked by tests and pictures drawn offscreen only.** The app builds, the full package tests and the iOS layout tests came later: the table at the end of this record has them. Nobody has seen these changes on a real screen.

- New thread, view options and the tiles now answer alike: a small darker step under the pointer, and the tiles' own dimming while pressed, which view options keeps while its menu is open. Before, New thread stayed `#0D0D0D` when pressed beside a tile's `#464646`, and none of the three changed under the pointer. A disabled New thread dims its words and keeps its fill. With `B4APP_REAL_MENU=1` a test opens the real menu as a click does, by an accessibility press and by the accessibility action that shows a menu, reads the face while it is open, and closes it; for the last of these AppKit does not highlight the button, so the look now follows the menu's own opening and closing. The ordinary suites and CI only send the menu's two notifications. No menu was opened by hand or with the keyboard. New thread's test still sets the button's highlight itself.
- The three tiles' labels are whole at 220, 230, 240 and 400 pt. Under 240 all three step down together, to 10 and then 9.5 pt. At 220 the longest has about 0.7 pt to spare.
- A failure's dot on the right panel's toggle ends on the margin. It was 3.5 pt past it, not the 2 recorded above first; the toggle's picture now stands that much further in while the dot shows.
- The thread's title and its line below sit on the transcript's edges at 480, 720, 724, 760 and 1000 pt, and a title too long for its line leaves the thread's actions inside them. The rule under them still crosses the column.
- The Mac's rows and cards draw by no clock. VoiceOver still says how long ago a thread replied or failed, and that was found to go stale: with only the clock moved, the words never changed. Now the words alone are read again, once each minute, and only for those threads. The first version of this read them far more often than once a tick (100 readings in 7 ticks in the test, whose tick is shortened), since each reading started its clock anew; the review found it, and a test now counts the readings.
- `LLA.Metrics.sideMargin` is the one 12 pt margin the Mac's two sides use, New thread has its own numbers in `SidebarMetrics`, and the two test helpers are one, in `SidebarScreen.swift`. The existing layout tests pass unchanged.
- The search's prompt is "Search" where the whole one does not fit (740 pt with either side open, 900 and 960 with the right one), and is no longer cut. The palette that opens over it is wider and keeps the whole prompt.
- The right panel's heading is "Background · 3" where "Background · 3 running" does not fit, as at 260 pt beside Stop all. VoiceOver says the whole of it at any width.
- These hold on a display with one pixel to a point too, as CI's is, within one of its pixels: there the panel's toggle, with a failure's dot or without, ends a full point past the margin. The tiles' labels are whole there at 220 pt, and stay so to 217.
- A test now starts a thread with the sidebar hidden, by what the File menu's ⌘N runs and by the palette's item. The real menu and key were not pressed.

| Check | Result |
|---|---|
| `B4APP_SNAPSHOT_DIR=<dir> swift test --filter "macWindowAtEachWidth\|ListSnapshotTests"` | 25 tests passed |
| The sidebar, panel, top row, thread header, palette and phone list suites | 496 in 46 suites passed, before the merge below |
| The window, sidebar, panel, palette and requests suites, after merging the CI display work and main | 456 in 41 suites passed, at this Mac's scale and with CI's 1x, 1024 pt wide screen simulated (one of them skipped: the real menu's) |
| `WorkspaceUI` type-checked with `swiftc` for the iOS Simulator | No errors. Not a build of the app |
| `swift format lint --strict --recursive Sources Tests Apps Package.swift` | Clean |

The window's pictures at 740, 900, 960 and 1200 pt were looked at again, light and dark, most of them small, and three at 1800, with a new case for the new-thread screen, whose composer has all four small menus (D-356):

- The composer's row stays on one line at every width. With 480 to 500 pt in the middle (740 pt with either side open, 960 with both) a long folder is cut in the middle and the provider is its logo alone; the model and "Bypass permissions" are whole.
- The field's edges are the transcript's, and the row's words start and end 16 pt inside them, under the field's own text. Nothing reaches the divider or the right panel.
- In a thread the row has no folder and sits at the right.
- The top rows were looked at again at all five widths after the prompt and the heading changed.
- The phone's list pictures, drawn on the Mac, differ from the earlier ones only at the turning marks.

### 2026-12-26: CI ran the smoke journeys

CI ran all 15 smoke journeys on 2026-12-26 (pull request 432, head `65b18d11`, a 1x 1024 by 768 virtual Mac) and they passed. The journeys click New thread in the sidebar and a failed thread's Hide by real events, and the second click does not open the thread. What CI's runs found and what changed is in `docs/verification/2026-12-25-mac-window-columns.md` under the same date. The lines above that say no journey has run are about this Mac, which cannot run them without the owner's authentication.

### 2026-12-26: the polish branch's checks (D-366)

Run on `367a4a1e`, which holds D-364, D-365 and the polish together:

| Check | Result |
|---|---|
| `./Scripts/test-swift.sh` | Passed: 895 storage and coordinator tests, 74 discovery and preview, 3,212 others |
| The focused window and sidebar suites under simulated CI conditions (1x, a 1024 pt screen) | Passed, 456 tests in 41 suites, twice |
| `swift format lint --strict` and `Scripts/docs-index.sh --check` | Clean |
| `xcodebuild build`, `B4App-macOS` and `B4App-iOS` | Both built |
| `./Scripts/test-ios-layout.sh` | Passed, 90 tests, none skipped |

Not run on this code: the smoke journeys (CI runs them on the pull request) and the timing suite. Nobody has looked at this build on a real screen.

After the rebase onto main at `c0a19875`, the package tests were run again: 897 storage and coordinator tests, 74 discovery and preview, and 3,213 others passed. The first discovery run failed one test, `knownWriterSurvivesPreviewShutdownTimeout`, on a Mac with a load average near 250; it passed alone and again with its batch. The app builds and the iOS layout tests were not repeated after the rebase.
