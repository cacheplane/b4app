## 2026-12-30 (CI for iOS layout tests)

- **D-421 Reduce repeated work in the layout job.** Four main attempts hit the old 90-minute job limit in the test step. Keep the 120-minute limits from D-420 and D-387. Both routes still reserve time for the result bundle.
  - The layout build omits the IDE index. The tests use XCTest discovery, keep the full bundle on one Simulator and still retry a failing test once (D-297). No case deadline changes. The fixture waits for each tab request to clear instead of sleeping after each open. Only the navigation layout count test needs stack inspection, and the list and preview suites do not need the card motion display link. Keep the motion measurements for card tests, the screen log for slide tests and the stall trace.
  - [Measurements](../verification/2026-12-30-layout-job-budget.md).
