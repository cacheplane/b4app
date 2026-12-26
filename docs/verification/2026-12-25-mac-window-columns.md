## 2026-12-25: The Mac window's three columns

The gate for D-364: the Mac's window as three full-height columns of our own (`Sources/WorkspaceUI/Chrome/`). **The pictures and the suites are done. The owner tried the harness window by hand on 2026-12-25 (the build before the tab and divider fixes) and reported that it works; the smoke journeys still have not run.**

### Commands

| Check | Result |
|---|---|
| `B4APP_SNAPSHOT_DIR=<dir> swift test --filter macWindowAtEachWidth` | Passed: 5 widths, 36 pictures |
| `swift test`, `WorkspaceStorageTests` and `CoordinatorTests` | 896 tests in 115 suites passed (before the full-screen fix below, which they do not touch) |
| `swift test`, the session discovery and import suites | 58 in 7 passed (before the fix) |
| `swift test`, everything else | 3,115 in 297 passed before the fix. After it, 3,116 with one failure, `aQuietSocketOutlivesTheRequestTimeout` (a network timeout, with the Mac's load average over 600 from other work); run alone it passed |
| `B4APP_TIMING=1`, the parser and code colouring | 13 in 2 passed |
| `B4APP_TIMING=1 swift test --filter StreamingTickTimingTests` | Passed before the fix and twice after it. One more run after it failed (worst tick 478 ms against the 250 ms limit) with the load average over 480 |
| `swift format lint --strict --recursive Sources Tests Apps Package.swift` | Clean |
| `./Scripts/test-ios-layout.sh` | 80 passed, none skipped, on this checkout's Simulator (started before the fix, which is Mac-only code) |
| `B4App-macOS` and `B4App-iOS` builds | Both built, unsigned; neither was opened |
| `./Scripts/test-macos-smoke.sh` | **Built; no journey ran.** "Timed out while enabling automation mode": this Mac asks for the owner's password first, and nobody was there to give it. `WindowChromeSmokeTests` and the changed `BackgroundPanelSmokeTests` and `PaletteSmokeTests` have never run |
| `Scripts/docs-index.sh --check` | Passed |

### Pictures

`macWindowAtEachWidth` draws the window at 740, 900, 960, 1200 and 1800 pt by 760, with both sides, either and neither, light and dark (both sides only where they fit). They are drawn without a window, so they have no traffic lights. In all 36 each column's background reaches the top edge, the search is centred over the middle column, and it is clear of the buttons beside it. `docs/screenshots/mac-window-light.png` and `-dark.png` are the 1200 pt ones.

- At 740 and 900 with the right panel, and at 960 with both, the search's prompt is cut short ("Searc…" at 740).
- At 960 with both sides the sidebar is 220 pt and the first count tile reads "Need…".

### On the screen, by events posted inside the app

The smoke harness (the real `WorkspaceRootView` over the fixture host) was opened on macOS 26 and driven by a scratch script, not committed, that posted mouse and key events to the app's own queue. That exercises our views' hit testing and actions in a real window. It does not show that the window server hands a real click to them.

| Question | Seen |
|---|---|
| Top-row buttons and the search take clicks, in a window and in full screen | Yes, by posted events. The window server also names our window as the one in front at the points asked, a toggle and the search, in both. **Not by a real mouse** |
| Lights centred in the 52 pt row | Yes, 26 pt down, in line with the buttons |
| Lights back in place after full screen | **No at first: 16 pt.** Fixed (below); 26 pt after each of two round trips |
| The empty top row drags the window | **Not shown.** Posted events did not move it; `performDrag(with:)` needs a real press, so this says nothing either way |
| A double click there zooms once | Yes: 1200 by 800 to 1800 by 1073, and back on the next |
| A side slides open and closed | It passes through positions between, so it animates. **How it looks was not seen** |
| A side that returns in a zoom or in full screen slides | No: macOS reports both as live resizing, which turns the motion off |
| The divider drags | Yes, with a 203-row thread open: 100 pt to the right gave 340, and a double click 240 again. **Its smoothness and its cursor were not seen** |
| ••• is level with the title | Yes, both centred at 85 pt |
| ••• opens, and Rename and Delete raise their alerts | Yes; the items were chosen in code from the open menu |
| The View menu | "Hide Sidebar" ⌃⌘S and "Show Background" ⌃⌘I, one sidebar item, and the system's tab and full-screen items (seen before tabs were disallowed, below; the menu has not been looked at since). This is the harness's copy of `ViewMenuCommands`; **the shipped app's own was not opened** |
| Sides give way and return | Yes: at 900 with both wanted the panel gave way, came in when the sidebar was hidden, was there in full screen and gone after it. Opening it at 1200 left the window's size alone |

### Found

- **Fixed: the traffic lights came back 16 pt down after full screen, instead of 26.** AppKit left the returned toolbar hidden, which the design's throwaway app had not shown. `WindowChromeHost` now shows it once the window has left full screen; `WindowChromeTests.theToolbarIsShownAgainAfterFullScreen` fails without the line.
- **Fixed after the branch's review, by tests only; nobody has looked at them on the screen.** The system's tab bar would have covered the content, so the window takes no tabs (`WindowChromeTests.theWindowTakesNoTabs`). A click on a divider with a point of travel changed the side's chosen width, and on a double click undid the reset: up to 5 pt sideways is now a click (`ColumnDividerTests`). The View menu was given new actions at every step of a resize, and now only when a side comes or goes (`MacShellTests.aResizeAloneGivesTheMenuNothingNew`).
- Not fixed, small: the cut tile label and search prompt above.

### For the owner

1. Click every top-row button and the search, in a window and in full screen. **If a button does not answer, stop: the design goes back to be decided again.**
2. Drag the window by the empty top row, and double-click it, in full screen too.
3. Drag both dividers with a long thread open, looking at the cursor. At about 1,000 pt with both sides open, narrow the left and widen it again: it may stay at 220.
4. Toggle both sides and watch the slide, then with Reduce Motion on.
5. Run `./Scripts/test-macos-smoke.sh SDK_STAT_CACHE_ENABLE=NO` and give the password it asks for; or CI's run is its first. Without that setting the first build here hung on `clang-stat-cache`; it built only with it.

Not looked at by anyone: the first click while another app is in front, VoiceOver, Increase Contrast, a second window, a second display, and other macOS versions.

### 2026-12-26: the transcript in a short window

CI's recording of a smoke journey showed a read-only thread with two pending requests in a 1000 by 600 window: under this window's taller thread header, the transcript was left about 48 pt, too little for its first line. The requests' list, and Codex's question card, which had the same squeeze, now give up height one point for one so the transcript keeps 120 pt, down to 120 pt each; past that the transcript takes what is left (`RequestsHeight`, measured from the laid-out column by `RequestsRoom`). With the continuity banner, 1000 by 600 leaves 227 pt for both: the requests have 120 and the transcript 107, where before the list was drawn over the transcript's last 23 pt. At 1000 by 900 the requests still reach 240. Checked by `RequestsHeightTests` in hosted windows (its height tests failed on the code before), with this Mac's screen and with a simulated 1x, 1024 pt wide one, and by `DetailMinimumSizeTests`. The journey has not been run again and nobody has looked at it on the screen; the iPhone and iPad keep their heights, but no iOS build was made here.

### 2026-12-26: CI ran the smoke journeys

The lines above that say no journey has run were true on this Mac, which asks for the owner's authentication before UI automation. CI needs none. On pull request 432 its Mac (a virtual machine with one 1x display of 1024 by 768) ran the suite for the first time, and after four rounds of fixes all 15 journeys passed at head `65b18d11`. What the rounds found:

- **A double click on the top row zoomed nothing.** `ChromeDragStrip` began the window's drag at the press; a drag begun there outlived a quick click and took the second press. The drag now begins at the first movement (`WindowChromeTests.aPressAloneStartsNoDrag`), and the journey's double click zooms.
- **The transcript was about 48 pt tall** in the 1000 by 600 window on a thread with two pending requests: the thread's header is in the column now, where main had the title in the toolbar. The requests give up height so the transcript keeps 120 pt, and keep at least 120 themselves (`RequestsHeight`, `Sources/WorkspaceUI/RequestsRoom.swift`).
- **Journey faults, not the window's:** an alert's Cancel also matched its Touch Bar copy; the thread's title is found by its value; full screen's key is fn F on this macOS, and leaving it goes by key because full screen hides the menu bar.
- **Twenty hosted measurements were off by half a point to a point at 1x.** The tests were wrong in each case: the hosted window now renders at an explicit scale on a screen of its own, the margins are held at 1x and 2x, and the tolerance is one device pixel. At 1x the toggles' glyphs end one pixel past the margin.

Real clicks on New thread, a card's Hide, both toggles, the search, the dividers and the thread's menu passed there. Nobody has yet looked at the pull request's last build on a real screen; the owner's hand check was of the build before these fixes.

**The merge queue then failed one journey.** Its first run of pull request 432 passed 14 of 15: `HistoricalCacheSmokeTests` pressed the transcript's activity line right after a scroll and the line stayed closed. The cause was not proven; the journey now presses again when nothing opened, and looks further down for the opened step. The pull request merged on 2026-12-26 with that change.
