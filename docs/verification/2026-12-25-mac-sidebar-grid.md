## 2026-12-25: The Mac sidebar's grid

The gate for D-363: one margin per column, New thread and view options over the tiles, rows and cards without times, and a card's Hide. **The pictures, the suites and the app builds are done. The owner tried the harness window by hand on 2026-12-25, on the build with the review's fixes and on fixture data, and reported that it works; the smoke journeys that click it have not run.** He was asked to click New thread and view options near their top edges, which lie inside the title bar's area, and a card's Hide; what else he looked at is not known. The same day's earlier hand check was of a build before this work.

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
- Both toggles' glyphs end on the margin. A failure's dot reaches about 2 pt past it.
- The phone's list and cards, drawn on the Mac, keep their marks at the left and their times.

Seen and left as they are:

- At 960 pt with both sides the first tile still reads "Need…", and at 740 with the right panel the search's prompt is cut ("Search threads…").
- On a middle wider than its words, the thread's title stays 24 pt from the column's edge while the search and the transcript are centred. This is older than this work, and shows more now that those two line up.
- The error banner over the list stands about 4 pt from the first card, where a notice stands 8 from what follows it. Also older.

### The smoke journeys

- `WindowChromeSmokeTests.testTheTopRowAnswersARealHand` now also clicks New thread and a card's Hide, on a failed thread the fixture seeds. A card is one element to accessibility, so its button cannot be found by `card-hide`: the journey clicks by position, at the right end of the card's last line.
- `BackgroundPanelSmokeTests` expected New thread in the thread's row while the sidebar is hidden. It now expects it gone, and back with the sidebar. `PaletteSmokeTests` clicks it with the sidebar showing, and is unchanged.

### Not done

- The Mac's rows and cards are still read again once a minute, for a time only the phone draws.
- `NoticeBox.page` and the phone's own notice numbers say the same thing in two places; `SidebarMetricsTests` now pins the phone's.
- `SidebarActions` borrows the rows' and tiles' numbers for its gaps and text.
- `PhoneListViewsTests.aPhoneCardHasNoHideButton` checks the card's actions and its title line, not that nothing is drawn beside its buttons.
- Two test helpers are written out twice, in `SidebarGridTests` and `SidebarActionsTests`.

### For the owner

1. Click New thread and view options, and look at view options as it is pressed: it shows no pressed state of its own.
2. Hide a card with its button, then with the "Hide card" accessibility action.
3. Hide the sidebar: there is no New thread button then. Say if you want a small one in the thread's row.
4. Look at the grid with the system set to always show scroll bars, and in full screen with the sidebar hidden.
5. Run `./Scripts/test-macos-smoke.sh SDK_STAT_CACHE_ENABLE=NO` and give the password it asks for, or let CI's run be its first.
