## 2026-12-20: Status marks and step glyphs

[D-339](../decisions/D-339-status-marks-and-step-glyphs.md) records the family and the glyphs. This gate ran on the branch `blove/b4app-sidenav-design-da0b50` at commit `1baadf0e` plus the capture change in `Tests/WorkspaceUITests/SnapshotTests.swift`.

### Commands

- `./Scripts/generate-project.sh` created `B4App.xcodeproj`.
- `xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'` succeeded.
- `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'` succeeded. This build compiles the widget extension, which shares `ThreadMark`.
- `swift test` in one process, with `B4APP_POSTGRES_BIN` pointing at another checkout's fetched server, ran 3,549 tests and 21 failed (38 issues). None is in the mark code: 4 `PostgresServerTests` expect the server under this checkout's `.build/postgres`, and 17 session discovery, session preview and `BackgroundTaskServiceTests` tests missed their deadlines at about 50 s under one-process load.
- The same suite in CI's three processes passed in full: 867 + 57 + 2,625 = 3,549 tests. The pinned PostgreSQL 17.11.0 tree was copied into this checkout's `.build/postgres` first (no download). The first process ran `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 swift test --skip-build --filter '^(WorkspaceStorageTests|CoordinatorTests)\.' --skip "$discovery"`, the second `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=4 swift test --skip-build --filter "$discovery"`, and the third `swift test --skip-build --skip "^(WorkspaceStorageTests|CoordinatorTests)\.|$discovery"`, with `$discovery` as in `.github/workflows/ci.yml`.
- `swift format lint --strict --recursive Sources Tests Apps Package.swift` exited 0 with no output.
- `./Scripts/test-ios-layout.sh` passed 37 of 37 on this checkout's own Simulator (iPhone 17 Pro).
- `B4APP_SNAPSHOT_DIR="$TMPDIR/b4app-marks" swift test --filter SnapshotTests` passed 25 tests in 2 suites.

### What the captures showed

I looked at `rowShowsEachStateMark` in light and dark (kept as `docs/screenshots/status-marks-light.png` and `status-marks-dark.png`), enlarged three times without smoothing, and at `dense-thread-open-light`, `transcript-activity-failed-open-mac-light`, `inspectorPanel-tiles-light` and `settings-connections-light`. These are Mac renders, so the disc is 9 pt.

- The three ink discs (pause, "?", "!") differ at a glance.
- Each figure is a hole: the surface behind shows through it, in light and in dark. The capture's selected row holds the finished mark, so a disc on a selected row was not seen in a capture; the pixel test `ThreadMarkTests.theFigureInADiscIsAHole` covers it.
- The finished ring and the working ring have the discs' diameter.
- The tiny (8 pt) figures are open and readable.
- All eight step glyphs are legible at 12 pt, and the lines are no heavier than the text beside them.
- In a transcript, a failed step has an ink "!" and an ink title, and a thought row has no mark but keeps the mark's slot, so its glyph lines up with the others.
- On background task tiles, failed and lost draw the ink "!" disc, completed the ring with a check, stopped the bar, and stopping a plain ring at the working ring's size.
- A connected connection draws the ring with a check in the 16 pt icon.
- The approval pulse was seen at one phase: a ring outside the disc, behind it.

The captures also showed four things that were not changed here:

- `LLAStatusIcon`'s idle ring filled the 16 pt box, while the family's marks in that box are 12 pt across on the Mac (14 on the iPhone), so idle read as a larger circle in the same column. The whole-branch review found it, and it is fixed.
- The words "1 failed" on an activity line and "Failed" and "Lost" on a tile are still in the danger colour.
- `LLAStatusIcon` has no `animated` parameter, so the busy icon in a capture is drawn at whatever phase its arc has, and that one icon can differ between runs.
- The row of marks rendered at `.accessibility2` is the same size as the default row, since a still render does not apply the scaled metric. It was so before this work.

### What the running iPhone harness showed

The layout harness (`com.cacheplane.b4app.layout-harness`) ran on this checkout's own Simulator (iPhone 17 Pro, iOS 26.5) with `LAYOUT_SCREEN=rows` and `tab-alert`, in light and dark. The thread list's approval mark is the ink disc with the pause cut out, about 10.5 pt across, with the pulse ring fading outside it, and it draws correctly in both appearances. The harness's fixtures show only the approval state in the list, and its tab strip had no marked tab on screen. No line weight and no tiny figure needed changing, so `MarkMetrics` is as designed.

### Not checked

- The Mac app was not run: a local build opens the owner's real data, so the Mac look rests on the captures.
- The Home Screen widget was built but not looked at on a Home Screen.
- Reduce Motion and Bold Text were not switched on in a running app. Reduce Motion is covered only by tests: `ThreadMarkTests`' rules that nothing moves under it, and the still working mark's resting arc.
- The pulse was seen in still frames and not watched moving.
- The reply, failed, finished and working marks were not seen on the iPhone in a running app, only in Mac renders and through the shared drawing code.
- No real iPhone was used.
- No live runtime was used, so no Codex thread was created and none needed archiving.
- The `B4APP_TIMING=1` parser timing tests, the live Codex and Claude tests and the hub's `cargo` tests were not run; no hub code changed.
- The single-process `swift test` run had 21 failures, described above, and was not made to pass; the same tests passed in CI's three processes.

A whole-branch review found two faults after this record was first written: the sub-agents glyph had a small notch where each of its three dots met its line (the dots wound the opposite way from the stroked lines and cancelled where they overlapped), and the idle connection ring was drawn at the 16 pt box instead of the family's diameter. Both are fixed: a dot is now a stroked outline, a pixel test checks each of the three junctions is solid (it failed before the fix with alpha 0.0 at all three), and the idle ring is drawn at the family's diameter and line scaled to the icon's box. The two captures were re-taken from `SnapshotTests`. After the fixes, `swift test --filter WorkspaceUITests` ran 1266 tests in 119 suites and all passed, `SnapshotTests` ran 25 tests in 2 suites and all passed, and `swift format lint --strict` exited 0.

The whole gate was then run again at `1dc7b5a6`, the commit with those fixes. `swift test` in CI's three processes ran 867, 57 and 2,626 tests, 3,550 in all, and every one passed (one more than before: the fixes added two tests and removed one that could not fail). `swift format lint --strict --recursive Sources Tests Apps Package.swift` exited 0. `./Scripts/generate-project.sh` and both `xcodebuild build` commands succeeded, the iOS build again compiling the widget. `./Scripts/test-ios-layout.sh` passed 37 of 37. The re-taken captures were looked at enlarged: the sub-agents glyph's dots join their lines, and the idle ring is the size of the marks beside it. The running iPhone harness was not looked at again after the fixes, and everything in the list of what was not checked above still stands.
