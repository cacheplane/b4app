## 2026-12-20: The Mac sidebar's tiles, cards, plain rows and hairline

Checked on 2026-12-20 and again on 2026-12-21 on a Mac running macOS 26.5, in the worktree for branch `blove/sidebar-callouts-design`. The gate below is the second run, at b375109b, the last code commit after the final review's fixes (27ce00b8, 68a19b91, 5bfe2963, da6609c7, c204e7e8 and b375109b on top of the eight sidebar commits ada0769d to 27267ea7, the capture test and `SidebarCard`'s internal `edge:` parameter); the commit that adds these records changes no code. The decision is D-341. The tests ran against the fixture runtimes and a local PostgreSQL under `.build/postgres`; no live provider, hub or iPhone was involved.

### The gate

| Command | Result |
| --- | --- |
| `./Scripts/generate-project.sh` | Created `B4App.xcodeproj`. |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'` | `BUILD SUCCEEDED`. The build before b375109b also warned that `RevealClip` read two main-actor statics from a nonisolated shape; b375109b removed both. The other warnings are the earlier run's, in no file this branch touched (the deprecated `+` on `Text`, AppIntents metadata extraction skipped). |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'` | `BUILD SUCCEEDED` at b375109b. At c204e7e8 it failed: `RevealClip` (68a19b91) named `ThreadRow.sidebarPadding`, which only the Mac defines; b375109b gives `Reveal` its own `sideReach` and pins it to the Mac's gutter in `SidebarCardTests.aCardPartWayOpenKeepsItsSides`. Two warnings, the deprecated `+` on `Text` in `PaletteView.swift` and `SlashCommands.swift`. |
| `swift format lint --strict --recursive Sources Tests Apps Package.swift` | Exit 1, with six findings, all in `Tests/macOSSmoke/Harness/SmokeScript.swift`, the untracked scratch aid used to drive the running app (below), which is not part of the branch. The same lint over the tracked Swift files (`git ls-files`) exits 0 with no output. |
| `swift test`, process 1: `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 swift test --skip-build --filter '^(WorkspaceStorageTests\|CoordinatorTests)\.' --skip "$discovery"` | 867 tests in 112 suites passed, 129.7 s. |
| `swift test`, process 2: `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=4 swift test --skip-build --filter "$discovery"` | 57 tests in 7 suites passed, 27.7 s. |
| `swift test`, process 3: `swift test --skip-build --skip "^(WorkspaceStorageTests\|CoordinatorTests)\.\|$discovery"` | 2721 tests in 277 suites passed, 56.6 s. |
| `./Scripts/test-ios-layout.sh` | 37 tests passed, 0 failed, 0 skipped, on this checkout's own Simulator ("B4App Layout 3801357315", iPhone 17 Pro, iOS 26.5). Nothing under `Tests/iOSLayout` changed on this branch; 5bfe2963 removed the Mac's tiny row from `ThreadRowContent`, which this run shows left the iPhone's rows as they were. |
| `Scripts/docs-index.sh --check` | First failed: main had taken D-340 (`D-340-mac-production-protocol-execution.md`). The decision was renamed D-341 with every reference on the branch; then passed (329 decisions and 268 verification records well formed). |
| The Mac smoke suite (`./Scripts/test-macos-smoke.sh`) | Not run: UI automation needs an administrator's authentication, the owner's to give. Its targets built (`xcodebuild build-for-testing`). CI's "macOS recovery smoke tests" job is its first run. |

`$discovery` is CI's pattern from the "Test" step of `.github/workflows/ci.yml`. The processes ran one after another in the foreground against one PostgreSQL cluster that `B4APP_TEST_POSTGRES_DIR` kept running (started first by `swift test --filter 'AccountRegistryTests/aLedgerIsCreatedOnlyWhenMissing'`, stopped afterwards). They ran with `--skip-build` after `swift build --build-tests`, as CI does. CI's fourth line (`B4APP_TIMING=1`, the parser and code-colouring timing checks) was not run.

### The captures

`ListSnapshotTests.theMacSidebarShowsItsShape` draws three 240 pt columns side by side, in light and dark: "Needs you first" with three cards (an approval, a reply, an unread failure), a dismissed card's row, a finished row, two working rows and four quiet rows; the same threads "By environment" with b4app collapsed; and the first again with the Working tile pressed. Each card takes a fixed `CalloutEdgeFrame` (the first at the hold, the others at rest), so the pictures never depend on the clock. The files are `docs/screenshots/sidebar-shape-light.png` and `-dark.png`, rendered again at b375109b (`B4APP_SNAPSHOT_DIR=<dir> swift test --filter theMacSidebarShowsItsShape`; the held card's edge is now one line). I looked at both. What I saw, in both appearances:

- The tiles read 4 Need you, 2 Working, 1 Finished (four, since the dismissed card's row still counts). The pressed Working tile is filled with ink, its mark and text in the surface colour; the list under it is the two working rows.
- The three cards each have the mark, a one-line title (one is cut, "Approve the migratio..."), the time in ink, a ×, the list's status phrase and an Open button. The first card's edge is visibly stronger than the others'; in dark the difference is faint. The light cards have the soft shadow; the dark cards have none.
- Under "By environment" each card names its project in small subtle text above its header. The collapsed b4app heading shows a time ("7m") and the approval mark of its most urgent thread that is not a card (the dismissed one); Marketing site and No folder show their rows.
- Rows are plain one-liners. Quiet rows have no mark and keep its slot, so titles share one left edge. The working marks are caught at one phase of their turn.
- Nothing looked wrong in the layout. The pictures cannot tell whether the hold's line is strong enough on screen.

### The running Mac app

Looked at on 2026-12-20, twice: once before the final review's fixes and once after them. What ran, both times, without any system permission:

- **The coordinator.** The built `WorkspaceSmokeHost` (from `.build/macOSSmoke/DerivedData`) run directly on a fresh scratch root under `/tmp/b4smk-*`, with the fake Codex (`Tests/CodexAdapterTests/Fixtures/fake-codex.py`), each connection its own fake process through a wrapper that gives it its own account (the coordinator returns the existing connection when one with the same executable and account is added). Threads were seeded over the coordinator's socket by a small script client speaking the same protocol as `WorkspaceClient`, every turn through the fake: an approval, a blocking question, an unread failure, an unread finished thread, a working one, quiet ones, and three kept for arrivals, in two automatic projects and "No folder". The arrangement was set over the socket (`viewSettings.set`).
- **The app.** `WorkspaceSmokeHarness.app`, the real `WorkspaceRootView` against that socket, at 1100 by 820, light, and dark through the harness's own `SMOKE_DARK` (no system setting changed). An untracked addition to the harness, never committed, read commands from a file: a shot or a burst draws the app's own window (`cacheDisplay`), and a click is a left mouse down and up handed to `window.sendEvent`.
- **What the captures are.** The macOS 26 split view draws the sidebar inside a glass view that `cacheDisplay` leaves empty, so the sidebar's hosting view was drawn separately on a flat fill: every sidebar seen is the real content without its glass, and the title-bar buttons over it are covered. Bursts are 0.05 to 0.27 s apart and run on the main thread. A capture of the view's model can show a change before the screen does; during the list's own animations, captures of the model and of the layer's presentation agreed. For the second look a build-time switch (never committed) slowed the list's animations ten times to read the order of events, and the after-fix frames were taken at normal speed.

What was seen, by the design's steps:

- (a) At rest, "Needs you first": tiles 3, 1, 1; three cards (Approve deploy, Pick a colour, Failed migration), each with mark, title, ink time, ×, phrase and Open; then the finished row, the working row with no time, and the quiet rows, with the section gaps between the bands.
- (b) By environment: the cards stay at the top, each naming its project; headings below. Clicking a heading collapses it to a roll-up with the working mark, and the groups below slide up over about 0.5 s.
- (c) Tiles: each turns ink when pressed and leaves only its threads (the three cards; Long refactor; Summarise the logs); a second tile switches, the lit one clears; the counts and the open thread never changed with the filter.
- (d) An arrival: the card slides in, a point of light (a short dark stroke in light, a bright one in dark) laps the edge twice following the corner radius and is gone about 3.5 s later; the line holds, the shadow comes up from about 3 s; from about 8 s every card breathes in phase, measurable (luminance 159 to 172 in light, 111 to 122 in dark) but too subtle to see in a single frame.
- (e) A second arrival within the first's lap slides in and draws no lap; the first's lap goes on.
- (f) Clicking a card opens the thread; an approval's card stays, with the header tint, and its edge eases to rest within about 1 s (in two steps in the captures, which could be the capture).
- (g) The × turns a card into a medium-weight row with its mark and ink time; a thread that asks again returns as a card, placed by state, with no lap (it went from finished to reply, both top-list, so it is not an arrival). The fake's reuse of a request id wedges a second question on one connection: a fixture limit.
- (h) A failed card clicked stays while selected, with the tint, and Need you keeps counting it; selecting another row turns it into a failed row and Need you drops by one.
- (i) Dark: cards on a raised fill with a light edge, white Open capsules; an arrival laps with a bright point and joins the breath.

What the look found, and how each was settled:

- **A6, a clicked row jumped.** At (h), the newly selected row moved the whole height of the leaving card at once, overlapping its neighbours, and then eased with them. Slowed ten times, the clicked row vanished and reappeared near its new place while every other row eased; selecting the same row without a click (setting the selection from the harness) moved everything together. A log of each row's transaction showed the cause: the selection was set inside the button's action, and that update reaches the clicked button's own content with no animation while the list's other items carry its easing, so the clicked row took the list's change (the held card turning back into a row) at once. The row and the card now select through `WorkspaceModel.openFromSidebar`, in a task after the click's update (`SidebarModelTests.openingFromTheSidebarSelectsAfterTheClick` pins the order); slowed, the clicked row then carried the list's animation, and at normal speed the row eased with its neighbours with no overlap. The card's click and Open take the same path; selecting while a tile is pressed was not filmed separately.
- **A7, some leaving rows vanished while their neighbours faded.** Real, not the capture. Slowed ten times, the first press of a tile after launch removed every leaving item at once, and a second press, after the items had come back, faded them all; collapsing a project showed the same. An item keeps the transition it appeared with, and the list gave its first load no transition (to keep the first load from fading in), so those items had none when they left. Every item now carries the real transition and the first load is kept still by disabling animations until the list animates; after the fix the first press faded every leaving row together, the first collapse eased its rows out, and launching still drew the list with nothing fading in. No unit test can see the transition; the frames are the evidence.
- After the fixes, also seen at normal speed: a card entering and being hidden kept its sides and shadow throughout; at the hold the edge is one line in light and dark; the first card's top glow and shadow are not cut in dark.

Not seen in the running app: Reduce Motion (no system setting was changed); the sidebar's glass; XCUITest's own screenshots (below); VoiceOver by ear; a second window; the app's cost at idle. The moving parts there are covered by the pure-function tests (`CalloutEdgeTests`, `SidebarViewsTests`, `SidebarCardTests`).

**The Mac smoke suite was not run here.** macOS asks for an administrator's authentication to turn on UI automation for XCUITest, which is the owner's to give, so `./Scripts/test-macos-smoke.sh` was not run; its targets were built (`xcodebuild build-for-testing`, which compiles the changed `B4RuntimeSmokeTests.select`, now matching a `thread-row` or a `thread-card`). CI's "macOS recovery smoke tests" job is its first run.

### What was not checked

- Reduce Motion in the running app, a second window with a different filter, and that a card hidden in one window is hidden in the other (the code shares one model, `dismissedCards`; no window was opened); the Mac smoke suite (above).
- That the Mac's list reads cleanly with a long project name or many cards; the captures hold three.
- The iPhone's list by eye. Its 37 layout tests pass and none was changed, which is what guards it.
- The timing checks (`B4APP_TIMING=1`) and CI itself (runner, merge queue).
- A card's real ask, the answer buttons and the popover: not built in this plan.
