## 2026-12-15: The two-line thread row

- **What was run.** On the branch `blove/two-line-thread-row` (D-303), from the worktree root, with `B4APP_TEST_POSTGRES_DIR` naming a short scratch directory. No test failed and none was re-run.
  - `swift build`: Build complete.
  - `swift test`, in CI's two processes:
    - `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 swift test --filter "WorkspaceStorageTests|CoordinatorTests"`: 698 tests in 100 suites passed.
    - `swift test --skip "WorkspaceStorageTests|CoordinatorTests"`: 2173 tests in 232 suites passed.
    - The cluster was then stopped with `.build/postgres/bin/pg_ctl -D "$B4APP_TEST_POSTGRES_DIR/data" stop`.
  - `swift format lint --strict --recursive Sources Tests Apps Package.swift`: no output, exit 0.
  - `./Scripts/generate-project.sh`, then `xcodebuild build` for `B4App-macOS` (`platform=macOS`) and `B4App-iOS` (`generic/platform=iOS Simulator`): both BUILD SUCCEEDED.
  - `./Scripts/test-ios-layout.sh` (task 5): the whole iOS layout suite, 15 of 15 passed (the result of the run after task 5's one fix round), including the new `ThreadRowLayoutTests` (2 tests: a full row is 60 pt and the last quiet row 44 pt beside it; at the largest text size the rows grow and nothing is clipped). Its Simulator was then stopped with `--stop`.
  - `Scripts/docs-index.sh --check`: passes with the decision numbered D-303.
- **Renders looked at** (`SnapshotTests` with `B4APP_SNAPSHOT_DIR`, task 4): `twoLineRows-light` and `-dark` (six states with their statuses, a long title and a long status each truncated on one line, accessories, then tiny quiet rows; title and status share the left edge and the marks and accessories share the right); `twoLineRows-accessibility-light` (at 390 pt with the phone's metrics the title and status wrap and the accessories take a third line; macOS does not scale the fonts, so this approximates the iPhone); `macSidebar-shown-light`; `rowShowsEachStateMark-light`; `iosQuietThreads-collapsed-open-light`.
- **Simulator screenshots looked at** (task 5): `task-5-rows.png`, where "Fix the login bug" draws its title with the mark on the right and "Waiting for your input" in the grey status under it, then two one-line quiet rows; and `task-5-rows-largest-text.png`, where the titles wrap, the status stays on one line and nothing clips.
- **Not checked.**
  - The running Mac app. A Debug build with no `B4APP_DATA_DIR` adopts the owner's real data in `~/Library/Application Support/b4app`, which this work must not touch, so the app was not launched. The hover fill, the selected row, an arrival and light and dark on the Mac were seen only in the renders and in the hosted-height tests.
  - A physical iPhone.
  - VoiceOver by ear. The spoken label is pinned by `ThreadRowTests` and the Simulator tests read the row's label, but nothing was listened to.
  - The accessories on screen: the model returns none, so only the layout rule and the renders with made-up accessories cover them.
  - The third-line accessories' left indent at accessibility sizes was left as drawn, and the spoken label does not drop a repeated accessory id (none can repeat today).
