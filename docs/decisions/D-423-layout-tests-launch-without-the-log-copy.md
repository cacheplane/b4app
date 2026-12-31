## 2026-12-30 (continuous integration)

- **D-423 The iPhone layout tests launch their app without Xcode's copy of its log.** Xcode starts an app it tests with `OS_ACTIVITY_DT_MODE=YES`, and the app then writes every log line to stderr as well, on the thread that logs it. XCTest logs as it walks the accessibility tree to answer a look, on the app's main thread, so every look paid for the copy: 597 MB of it in main's run of 7662455c, in which answering looks took 31.5 of the tests' 76.7 minutes. `launchQuietly()` (`Tests/iOSLayout/UITests/Waits.swift`) sets the variable to `NO` for the app it launches, every test uses it, and `Scripts/tests/test_ios_layout_simulator.py` fails on a plain `launch()`.
  - **What is lost** is the app's output in the result bundle, which was nearly all XCTest's own lines. The `LAYOUT-TRACE` lines still reach the Simulator's log, which is where the job reads them.
  - **Nothing else changes:** the same tests, waits, screenshots, recordings and one retry (D-297), and the limit of D-420.
  - **Not chosen now.** Two Macs sharing the tests stays the next step if this is not enough (D-420).
  - [Measurements](../verification/2026-12-30-layout-log-copy.md).
