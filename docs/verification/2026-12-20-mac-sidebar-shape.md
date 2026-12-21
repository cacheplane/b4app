## 2026-12-20: The Mac sidebar's tiles, cards, plain rows and hairline

Checked on 2026-12-20 on a Mac running macOS 26.5, in the worktree for branch `blove/sidebar-callouts-design`, at the commit that adds this record: the eight sidebar commits ada0769d to 27267ea7, the capture test, and `SidebarCard`'s internal `edge:` parameter. The decision is D-340. The tests ran against the fixture runtimes and a local PostgreSQL under `.build/postgres`; no live provider, hub or iPhone was involved.

### The gate

| Command | Result |
| --- | --- |
| `./Scripts/generate-project.sh` | Created `B4App.xcodeproj`. |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'` | `BUILD SUCCEEDED`. Four warnings, none in a file this branch touched (the deprecated `+` on `Text` in `InspectorPanel.swift`, `PaletteView.swift` and `SlashCommands.swift`, and AppIntents metadata extraction skipped). |
| `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'` | `BUILD SUCCEEDED`. Two of the same warnings (`PaletteView.swift`, `SlashCommands.swift`). |
| `swift format lint --strict --recursive Sources Tests Apps Package.swift` | Exit 0, no output. |
| `swift test`, process 1: `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 swift test --filter '^(WorkspaceStorageTests\|CoordinatorTests)\.' --skip "$discovery"` | 867 tests in 112 suites passed, 133.2 s. |
| `swift test`, process 2: `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=4 swift test --filter "$discovery"` | 57 tests in 7 suites passed, 27.3 s. |
| `swift test`, process 3: `swift test --skip "^(WorkspaceStorageTests\|CoordinatorTests)\.\|$discovery"` | 2711 tests in 277 suites passed, 104.5 s. |
| `./Scripts/test-ios-layout.sh` | 37 tests passed, 0 failed, 0 skipped, on this checkout's own Simulator ("B4App Layout 3801357315", iPhone 17 Pro, iOS 26.5). Nothing under `Tests/iOSLayout` changed on this branch. |
| `Scripts/docs-index.sh --check` | Passed (run after the records were written). |

`$discovery` is CI's pattern from the "Test" step of `.github/workflows/ci.yml`. The processes ran one after another in the foreground against one PostgreSQL cluster that `B4APP_TEST_POSTGRES_DIR` kept running (started first by `swift test --filter 'AccountRegistryTests/aLedgerIsCreatedOnlyWhenMissing'`, stopped afterwards). They ran without `--skip-build`. CI's fourth line (`B4APP_TIMING=1`, the parser and code-colouring timing checks) was not run.

### The captures

`ListSnapshotTests.theMacSidebarShowsItsShape` draws three 240 pt columns side by side, in light and dark: "Needs you first" with three cards (an approval, a reply, an unread failure), a dismissed card's row, a finished row, two working rows and four quiet rows; the same threads "By environment" with b4app collapsed; and the first again with the Working tile pressed. Each card takes a fixed `CalloutEdgeFrame` (the first at the hold, the others at rest), so the pictures never depend on the clock. The files are `docs/screenshots/sidebar-shape-light.png` and `-dark.png`. I looked at both in this session. What I saw, in both appearances:

- The tiles read 4 Need you, 2 Working, 1 Finished (four, since the dismissed card's row still counts). The pressed Working tile is filled with ink, its mark and text in the surface colour; the list under it is the two working rows.
- The three cards each have the mark, a one-line title (one is cut, "Approve the migratio..."), the time in ink, a ×, the list's status phrase and an Open button. The first card's edge is visibly stronger than the others'; in dark the difference is faint. The light cards have the soft shadow; the dark cards have none.
- Under "By environment" each card names its project in small subtle text above its header. The collapsed b4app heading shows a time ("7m") and the approval mark of its most urgent thread that is not a card (the dismissed one); Marketing site and No folder show their rows.
- Rows are plain one-liners. Quiet rows have no mark and keep its slot, so titles share one left edge. The working marks are caught at one phase of their turn.
- Nothing looked wrong in the layout. The pictures cannot tell whether the hold's line is strong enough on screen.

### The running Mac app

Not looked at yet at the time of writing. The design's gate asks for the Mac app, run against a scratch data folder with the fake runtimes, to be watched for: an arrival's lap, the hold and the breath; a second arrival sliding in without a lap; opening a card's thread (the edge easing to rest); dismissing; a failed card opened and left; each tile; collapsing a project and its roll-up; the easing on each of those; Reduce Motion; and both appearances. None of that has been seen, and a capture is not a substitute for it. The moving parts (the lap, the breath, the release, the eased height and fade, Reduce Motion's behaviour) are covered only by the pure-function tests (`CalloutEdgeTests`, `SidebarViewsTests`, `SidebarCardTests`) and were not seen in motion.

### What was not checked

- The running Mac app (above), the hairline and the list's easing in motion, Reduce Motion in a running app, a second window with a different filter, and that a card hidden in one window is hidden in the other (the code shares one model, `dismissedCards`; no window was opened).
- That the Mac's list reads cleanly with a long project name or many cards; the captures hold three.
- The iPhone's list by eye. Its 37 layout tests pass and none was changed, which is what guards it.
- The timing checks (`B4APP_TIMING=1`) and CI itself (runner, merge queue).
- A card's real ask, the answer buttons and the popover: not built in this plan.
