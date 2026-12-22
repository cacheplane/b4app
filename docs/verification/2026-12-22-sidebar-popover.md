## 2026-12-22: The Mac sidebar's popover, and the cards' answer guards

Checked on 2026-12-21 on a Mac running macOS 26.5, in this branch's worktree, at b277190e, the commit that adds the capture test (the last product code commit is bae80474). The commit that adds these records changes no code. The decisions are D-344 (the popover: 9cd28966, b704b773, 77b3bea4, 8f16bbba, 08153330 and bae80474) and D-343 (the cards' answer guards: 1757874a, 156d4fab and 89223b4b). D-343's fix had only its focused run before this, `swift test --filter 'Sidebar|CardContent|SnapshotTests'`, 188 tests in 15 suites passed; this gate is its gate. The tests ran against the fixture runtimes and a local PostgreSQL under `.build/postgres`; no live provider, hub or iPhone was involved.

### The gate

| Command | Result |
| --- | --- |
| `./Scripts/generate-project.sh` | project written |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'` | BUILD SUCCEEDED |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'` | BUILD SUCCEEDED |
| `swift format lint --strict` over every tracked Swift file | nothing printed |
| process 1: `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 swift test --skip-build --filter '^(WorkspaceStorageTests\|CoordinatorTests)\.' --skip "$discovery"` | 882 tests in 114 suites passed |
| process 2: `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=4 swift test --skip-build --filter "$discovery"` | 57 tests in 7 suites passed |
| process 3: `swift test --skip-build --skip "^(WorkspaceStorageTests\|CoordinatorTests)\.\|$discovery"` | 2914 tests in 285 suites passed, on a fresh build; it crashed on the first one (below) |
| process 4: `B4APP_TIMING=1 swift test --skip-build --filter 'ParserTimingTests\|CodeColouringTimingTests'` | 13 tests in 2 suites passed |
| `./Scripts/test-ios-layout.sh` | 37 tests passed, none failed or skipped |
| `Scripts/docs-index.sh --check` | well formed |

**Process 3 crashed on the first build.** On the incremental build, processes 1, 2 and 4 passed and process 3 ended with signal 5 in `MirrorTransportTests.unservedCommandsSayDoneOnTheMac`, inside Foundation's JSON encoder, while the test encoded a command's parameters. Run alone once it crashed the same way, and so did process 3 run again. That test's object file was a day older than the `WorkspaceProtocol` module it was linked with, whose types had changed since, so it was taken for a stale build. This package's own build products were moved aside (the dependencies stayed), everything was built again from the same sources, and the test then passed alone and all four processes passed; those are the results in the table. No source was changed. CI has not run this commit.

`CodexSessionPreviewTests.noResume`, which has timed out before, passed in both runs (2.8 s and 2.4 s). The Mac smoke suite was not run: UI automation needs the owner's authentication on this Mac. Its harness app and host were built for the look below, with the look's own uncommitted driver in them.

`$discovery` is CI's pattern from the "Test" step of `.github/workflows/ci.yml`. The four processes are that step's four, one after another, after `swift build --build-tests`, against one PostgreSQL cluster that `B4APP_TEST_POSTGRES_DIR` kept running (started by one test, stopped afterwards).

### The captures

`ListSnapshotTests.theMacSidebarsPopoversShowTheirThreads` (in `Tests/WorkspaceUITests/SnapshotTests.swift`) draws five popovers in one column, each with its arrow where a row's centre puts it: `docs/screenshots/sidebar-popover-light.png` and `-dark.png` (`B4APP_SNAPSHOT_DIR=<dir> swift test --filter theMacSidebarsPopoversShowTheirThreads`). The briefs are stored as a read would store them, on a fixed clock, and `popoverContent` words them. Both files were looked at at full size:

- *Build the release* (its card hidden): "Waiting 4 min", "Wants to run a command.", the chip `npm run build`, "in /Users/dev/app", "b4app · Codex", Allow once and Deny.
- *Run the sidebar tests:* the working mark, "Working for 6 min", "swift test --filter Sidebar", no button.
- *Rebuild the mirror index:* "Failed 29 min ago", "The turn failed.", Archive.
- *Plan the schema migration and the order its steps run in:* the title on two lines, "Replied 15 min ago", an excerpt of four lines ending in "…", Archive.
- *Draft the release notes:* no mark, "Last active 1 hr ago" at the leading edge, "No messages yet", "Marketing site · Codex", Archive.

These two files are drawn with `ImageRenderer`, not with the window capture the other list pictures use: the first captures, made that way, had the popover's shadow above it. A small probe showed that `cacheDisplay` on a hosting view draws a SwiftUI shadow on the opposite side from the one its layer has. The shadow falls below the popover in these files and in the captures of the running app's window. The earlier plans' committed card captures (`docs/screenshots/sidebar-cards-light.png`, `sidebar-shape-light.png` and their dark ones) use that same `cacheDisplay` path, so their cards' shadows may be on the wrong side too; that was not checked and they were not changed. In dark the fill is the background's own, so the popover stands off it by its line alone, as the design's numbers give.

### The running Mac app

The built `WorkspaceSmokeHost` on a fresh scratch root (its data and runtime directories inside it, `B4APP_DATA_DIR` and `B4APP_RUNTIME_DIR` set there for the app too) with the fake Codex, one fake process per connection, and `WorkspaceSmokeHarness.app`, the real `WorkspaceRootView`, at 1100 by 852: light, dark, dark with Reduce Motion, and light again. **The pointer was synthesized inside the app:** moves were sent to the views' tracking areas and clicks through the window's `sendEvent`. No real mouse was used. The captures are the app drawing its own window (`cacheDisplay`), so the sidebar is drawn without its glass. When a popover opened and closed was read from the model's peek count, logged with the time. Everything was stopped and the root removed afterwards; no real Codex thread was made. Some of the burst frames behind the frame-by-frame observations below were lost when the harness was launched again; those observations rest on what was seen at the time and on the logs.

**The popover.** Seen in light and in dark unless said:

| Looked for | Seen |
| --- | --- |
| Resting opens it after half a second | Yes. 0.51 to 0.56 s from the pointer's move to the popover, with nothing else running. |
| A pass across the list without resting | Yes: every row crossed, about 0.12 s each, and none opened. |
| Row to row with one open | Yes: it moved within 0.03 s with the new row's words. Light, single captures during the move: it was between the two rows, whole, its arrow with it, and then beside the new row. |
| Crossing into the popover, then leaving both | Yes: open for a second with the pointer in it; closed 0.16 to 0.18 s after the pointer left. |
| A click on the row, a scroll, losing key | Yes, each closed it at once. Losing key was another window of the app taking key; in light also the app being deactivated. No other app was brought forward. |
| A window that is not key | Light: resting on a row opened none. |
| The selected thread's row | Yes: none opened, after a click and after leaving and coming back. |
| A working thread | Yes: "Working for 1 min" (5 min later on), "sleep 60", no button. |
| A finished thread | Yes: "Replied 1 min ago" and the excerpt on four lines. Light, frame by frame: it opened with lines 1, 2 and 4 and Archive, then grew and the excerpt faded in. Archive moves down by the excerpt's height when it arrives. |
| A failed thread already read, and a quiet one | Light: "Failed 7 min ago", "The turn failed."; and "Last active 7 min ago" with no mark. |
| Archive | Yes: the popover closed at once; the row stayed for about half a second, then faded while the rows under it eased up. |
| A dismissed card's row | Yes: ask, chip, directory, Allow once and Deny, dimmed for the first second. Light: a press on Allow once during that second did nothing (the request was still pending); a press after it was answered, and the fake replied "Command completed." The pressed button showed its spinner. |
| The answered row leaves and the popover closes | **No.** See finding 2. |
| Near the window's bottom edge | Light, at 652 pt high: a popover that would pass the edge moved up to stand 8 pt inside it, its arrow still at its row's centre. |
| With the right panel open | Light, at the narrowest window that allows (1029 pt): the popover ends well short of the panel, so nothing was seen over it. |
| Two windows, one closed with its popover open | Light: the peek count went to none as the window closed, and the other window's popover then opened and closed as usual (count one, then none). |
| A row that slides under a resting pointer in a scroll | Light: with no pointer event after the scroll, none opened in 1.5 s; a move of 1 pt then opened it after the usual rest. What a real mouse is sent after a scroll was not seen. |
| A right-click during the half-second rest | **The popover opens behind the menu.** See finding 1. |
| Reduce Motion | Dark only, by replacing the answer `NSWorkspace` gives inside the harness's process; no system setting was changed. The working mark was still. The popover was at the new row in the first capture after a move (about 0.05 s), its words were there at full strength, and an archived row went at once. |

**The answer guards (D-343).** Seen in light and in dark:

- A command with a word longer than 24 characters (`/Users/dev/app/node_modules/.bin/eslint --fix`): its card offers Review and Deny (light), and so does its row's popover (dark). The popover is wider, so there the whole command happens to fit its two lines and the button is still Review.
- An error banner appearing above the list moved the cards down 66 pt; Allow once, Deny and a question's choices were dimmed in the first capture after it and live again a second later. Open and Review stayed live. The banner was set in the model, not caused by a real failure; the dark run was the Reduce Motion one.

**What the look found.** Nothing was fixed at the time; findings 1 to 3 were fixed after the review ("After the review", below).

1. **A popover can open behind its row's context menu.** Rest the pointer on a plain row and open its menu within half a second. The menu opened 0.27 s after the pointer arrived, and the popover opened beside the row 0.29 s later, while the menu was up; it was still there when the menu went. Nothing in `PopoverHover` hears about the menu, and the window stays key under it. A popover already open when the menu opens stays open too. The menu was opened with a control-click: a right-button event made in the app carries button number 0 and is taken for a click, so a real right button was not seen. Light only.
2. **After an answer the popover stays, and Archive can take Allow once's place.** The plan expected the answered row to leave and the popover to close. The thread is still a plain row (a finished one), so the popover stays with it and changes to "Replied just now", "Command completed." and Archive; it closes at the pointer's next move, if that is outside it. In dark the row moved two places down the list, the popover followed it, and Archive stood on the spot where Allow once had been pressed. Archive is never held, so a second press there would archive the thread. That second press was not made. To see it: hide the cards of three threads that need the owner, answer the newest from its popover and leave the pointer where it is.
3. **A notice leaving the sidebar's footer moves the cards with their answers live.** With the list scrolled to its end and a two-line notice in the footer, taking the notice away moved every card down 42 pt at once, and Allow once was never dimmed. The notice arriving moved nothing: the list keeps its place and its last rows go under the footer. The hold does not watch the footer. Light only; this was there before this branch.
4. **Not settled: a half-moved popover in some captures.** Captures taken in the same pass as a move, or in a run of captures with no pause between them, showed the popover's surface at the new place with its words at the old one or over one another. Single captures from 0.05 s after the move were whole every time (five of five). It may be only how the capture meets a view that is being updated; whether the screen ever shows such a frame is not known.

**Not seen:** the feel of the open, move and close with a real mouse; the arrow and shadow over the real sidebar's glass; VoiceOver's speech, "Show details" and the row's actions (tests read the accessibility tree); a refused answer in a popover; Unarchive; signing out with a popover open; Reduce Motion in light.

### After the review: the fixes, 2026-12-21

The branch's review asked for fixes, made in 1f66507d (what a popover says), 1e0cf32c (when it closes, its minute and its refusal's hold) and 3c9feb33 (the footer's notices in the hold). The gate above was run before them; the focused runs here are at 3c9feb33 unless said, and the full gate was run again afterwards ("The gate again, at the branch's head", below):

| Command | Last result line |
| --- | --- |
| `swift test --filter 'Sidebar\|CardContent\|PopoverContent\|PopoverHover\|SnapshotTests\|DenseTranscript'` | 457 tests in 21 suites passed |
| `swift test --filter 'DetailMinimumSize\|HostPresence\|NewThreadDock\|ProfileMenu\|AccountNotice'` (before the commits, same code) | 16 tests in 4 suites passed |
| `xcodebuild build -quiet -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'` (before the commits, same code; the phone draws the same account notices) | exit 0 |
| `B4APP_SNAPSHOT_DIR=<dir> swift test --filter 'theMacSidebarsPopovers\|theMacSidebarsCards'` (before the commits, same code) | 2 tests in 1 suite passed; the four pictures are byte for byte the committed ones |
| `swift format lint --strict` over every tracked Swift file | nothing printed |
| `Scripts/docs-index.sh --check` | well formed |

The new tests of changed behaviour were seen failing first, for the missing behaviour. The new tests of wiring that already worked (a row's hover, click and "Show details", the sidebar's scroll) were seen failing with that wiring taken out.

**Looked at again in the running app,** the same harness built from the fixed code on a new scratch root with the fake Codex, in light and in dark, with the pointer synthesized as before:

- **Allow once in a popover.** The popover kept its place with Allow once showing its progress and Deny dimmed, for about a second, and was gone in the capture after the thread's row changed to finished; the peek ended in the same millisecond as that change was logged. Archive was in none of the captures. With the same spot pressed again and again through the change (100 presses in light, 60 in dark), the thread was answered once and not archived.
- **A context menu.** Opened 0.3 s into the rest, no popover opened in the 2.2 s the menu was up or after it. Opened with a popover already open, the popover went as the menu came and did not come back under the resting pointer. In light, leaving the row and coming back opened it again. The menu was opened with a control-click, as before.
- **The footer's notice** (dark only). With the list scrolled past its end and a two-line notice in the footer, taking the notice away moved the cards down; Allow once and Deny were dimmed in the first capture after it and live again in the one taken 2.5 s after it. Open stayed live.

**Not seen in this look:** a real right button or mouse; another request following on the same row while its popover is open, a refusal in a popover, and the status line's minute passing (tests only); a reply that fails the screen; the Mac smoke suite was not run again (the iPhone's layout tests and the four gate processes were, below). Everything was stopped and the root removed; the owner's own processes were the same before and after.

### The gate again, at the branch's head, 2026-12-21

Run at 696dbc2e, the commit after the fixes, on a build of every test target made for the run. The test database was a throwaway cluster, stopped afterwards.

| Command | Last result line |
| --- | --- |
| `swift build --build-tests` | exit 0 |
| CI's first process (`WorkspaceStorageTests`, `CoordinatorTests`, at most 8 at once) | Test run with 882 tests in 114 suites passed after 111.482 seconds. |
| CI's second process (session discovery and preview, at most 4 at once) | Test run with 57 tests in 7 suites passed after 18.417 seconds. |
| CI's third process (everything else) | Test run with 2930 tests in 285 suites passed after 69.980 seconds. |
| CI's fourth process (`B4APP_TIMING=1`, the parser's and the colouring's timing) | Test run with 13 tests in 2 suites passed after 12.749 seconds. |
| `swift format lint --strict` over every tracked Swift file | nothing printed |
| `Scripts/docs-index.sh --check` | exit 0 |
| `./Scripts/generate-project.sh`, then `xcodebuild build` of `B4App-macOS` | BUILD SUCCEEDED |
| `xcodebuild build` of `B4App-iOS` for the Simulator | BUILD SUCCEEDED |
| `./Scripts/test-ios-layout.sh` | 37 of 37 passed |

`MirrorTransportTests.unservedCommandsSayDoneOnTheMac`, which stopped the third process on the first gate's incremental build, passed in this run. The Mac smoke suite was not run, for the reason above.

### After the pull request's review: the title in the popover's hold, 2026-12-21

The pull request's review found that a thread renamed elsewhere while its popover is open, its title growing from one line to two, moved the answer buttons without holding them. The popover's hold, and the row's, now watch the title and the footer too.

| Command | Last result line |
| --- | --- |
| `swift test --filter aTitleGrowingToTwoLinesHoldsThePopoversAnswers`, with the title left out of the hold | failed with 3 issues: Allow once and Deny were live after the buttons moved, and the press answered |
| `swift test --filter 'Sidebar\|CardContent\|PopoverContent\|PopoverHover\|SnapshotTests\|DenseTranscript'`, with the fix | Test run with 458 tests in 21 suites passed |
| `swift format lint --strict` over every tracked Swift file | nothing printed |

The four pictures are unchanged. The full gate above was not run again for this change, and it was not looked at in the running app.

### CI's first full run: one layout test raced, 2026-12-22

CI's "Package build and tests" at a7e50f8b passed its first, second and fourth processes (882, 57 and 13 tests) and failed the third with one test, `SidebarPopoverTests.lineThreeIsAbsentUntilTheBriefArrives` (2,931 tests, 3 issues). The test read the popover's lines the moment line 3 appeared; the popover's new height had been laid out and lines 1 and 2 and the footer had not reached their places (the test hosts the popover centred, so growing moves them there; in the app its top stays put). The failure was not reproduced on this Mac in eight runs of the suite and three of the UI test target under CPU load, so the cause is read from the log and the code, not seen. The test now waits for the lines to reach their places and fails if they never do; the new title test waits for its buttons the same way. No product code changed.

| Command | Last result line |
| --- | --- |
| `swift test --filter SidebarPopoverTests` | Test run with 26 tests in 1 suite passed |
| CI's third process, on this Mac | Test run with 2931 tests in 285 suites passed after 69.059 seconds. |
| `swift format lint --strict` over every tracked Swift file | nothing printed |

### CI's second run of that test: not a race, 2026-12-22

The reading above was wrong. At 806e5199 the same test waited a minute on CI for lines 1 and 2 and the footer to reach their places and they never did: after the open popover grew, its new height and line 3 were reported and the other lines were reported where they had been. (Two attempts before it never got a macOS runner; the third ran.) It was not reproduced on this Mac, with Reduce Motion forced on in the hosted popover or without. The cause is not known. What is known: the popover is the only view here that changes under a zero-length animation and has its frames read in place; a test that reads the buttons after the title grows, with no animation, passed in the same CI runs; and in the running app on this Mac the footer and buttons were seen below line 3 when it arrived.

The test now compares two popovers at rest, one opened before the brief and one opened with it, and still checks that the open one grows by the line. What the open popover's lines report after it grows is printed when it differs from the popover opened with the brief, and is not asserted. Whether CI's report is only what accessibility says there or is also what is drawn is not known; it has to be read from CI's log of this run.

| Command | Last result line |
| --- | --- |
| `swift test --filter SidebarPopoverTests`, Reduce Motion forced on in the hosted popover, the earlier test | Test run with 26 tests in 1 suite passed |
| CI's third process, on this Mac, with the new test | Test run with 2931 tests in 285 suites passed after 68.678 seconds. |
| `swift format lint --strict` over every tracked Swift file | nothing printed |

### CI's third run of that test: the cause, 2026-12-22

At 014b0cb0 the test printed its numbers on CI: the popover opened with its brief had line 1 at 11.5 pt from its top where the one without had 12.0, line 2 at 28.5 for 29.0, and the footer at 46.5 from its bottom for 46.0. The open popover grown in place reported the same as the one opened with the brief, so nothing was left behind and both readings above were wrong. The cause is the test's host, not the popover: the test centred the popover in a 360 pt window, growing by 21 pt put its edges on a half point, and CI's display is one pixel a point, where a line's frame is rounded to the pixel and the popover's own is not. This Mac's display is two pixels a point, where a half point is a whole pixel. The same effect was seen here by standing the popover a quarter point down: its lines were then reported at 11.75, 28.75 and 46.25.

The test now hangs the popover from the window's top, as the app hangs it from its place, and reads the one open popover before and after its brief, as it did at first.

| Command | Last result line |
| --- | --- |
| `swift test --filter lineThreeIsAbsentUntilTheBriefArrives`, the popover a quarter point down | printed status 11.75, title 28.75, footer 46.25, before and after |
| `swift test --filter SidebarPopoverTests` | Test run with 26 tests in 1 suite passed |
| `swift format lint --strict` over every tracked Swift file | nothing printed |

In the same CI run "App builds", the iOS and macOS builds' gate, the hub, lint and the recovery smoke tests passed, and the test job's other three processes passed (882, 57 and 13 tests).

