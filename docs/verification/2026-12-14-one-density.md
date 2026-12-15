## 2026-12-14: One density

- **What was run.** On the branch after the density setting was removed (D-NNN), from the worktree root. No test failed and none was re-run.
  - `swift format lint --strict --recursive Sources Tests Apps Package.swift`: no output, exit 0.
  - `swift build`: Build complete.
  - `swift test`, in CI's two processes with `B4APP_TEST_POSTGRES_DIR` naming a short scratch directory:
    - `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 swift test --filter "WorkspaceStorageTests|CoordinatorTests"`: 682 tests in 98 suites passed.
    - `swift test --skip "WorkspaceStorageTests|CoordinatorTests"`: 2135 tests in 230 suites passed.
    - The cluster was then stopped with `.build/postgres/bin/pg_ctl -D "$B4APP_TEST_POSTGRES_DIR/data" stop`.
  - `./Scripts/generate-project.sh`: project created.
  - `xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'`: BUILD SUCCEEDED.
  - `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'`: BUILD SUCCEEDED. This is the first compile of the `#else` branches of `ComposerView` and `NewThreadView`, which `swift test` never builds.
  - `Scripts/docs-index.sh --check`: it refuses the decision's file name while it is `D-NNN-one-density.md`; the check stops at its first error, which is that file name, so a second was not looked for until the number was set to a temporary D-999 (the decision's `D-NNN` bullet is refused the same way), when it passed (284 decisions and 205 verification records well formed); it passes once the number is taken and the file renamed when the pull request opens.
- **Not checked.**
  - The running Mac app's sidebar and composer on screen: the tight rows and the summary line were seen only through the tests and the snapshot renders (`SnapshotTests` skip without `B4APP_SNAPSHOT_DIR`, which was not set, so the `composer-line-*` renders were not made in this run).
  - The iPad's picker row and the phone's rows, beyond the iOS build compiling them.
  - A second, older Mac on the same account: that it keeps writing `density` and that this build ignores it, is read from the code and the fixtures, not run.
