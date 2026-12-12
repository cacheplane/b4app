## 2026-12-11: iOS layout stalls: the first launch and the tests' looks (D-283)

The "iOS layout tests" job failed about 3 times in 130 runs, each on one XCTest call stalling 23 to 30 s: run 48906163214 (`testHealthyComposerJourney`, a `sync.banner` query timed out), run 48736575510 (`testNotificationOpenJourneys`, `app.screenshot()` timed out) and run 48732913050 (the same test, a 23 s "Check for interrupting elements", then the title wait failed). Timings below are from each result bundle's activities (`xcrun xcresulttool get test-results activities`); a launch is the "Launch" activity to the first activity after its idle wait.

### Before

- 24 passing runs on main and pull requests (artifacts of runs 48852396700 to 48913856003): the tests' first launch took a median of 28 s (p90 69 s, max 83 s); all launches a median of 7 s. In each run the first launch reached "Setting up automation session" after 8 to 79 s; later launches after about 1 s. Snapshot requests were cheap (median 0.19 s, max 1.3 s). The longest single stall per run had a median of 31 s, max 79 s, nearly always a launch or its idle wait.
- The three failures: the composer run's first launch took 39 s and the next query timed out after 30 s; the two notification failures fell in the second test, at a screenshot (45 s) and a tap's interruption check (23 s).
- A passing run's timeline (48882617038): boot began 21:58:04, `bootstatus` returned at 22:03:25 after 35 s of its own, `xcodebuild` took 1:28 to start, and the first test's launch at 22:06:29 still took 83 s.

### What the runner was doing

Experiment runs of this branch's job, four each, with a sampler logging host, Simulator and harness CPU every 5 s and sampling the harness when it was busy (temporary workflow, branches `blove/layout-stalls-experiment*`, not merged).

- **The first launch waits on something other than CPU.** In run 48926709925's base 1, for the first 45 s of the first launch the harness was not running at all, the host used 129 to 259% of its 300%, and the host's `diskimagesiod` was among its busiest processes; then the app started. Later launches took seconds. Reading the runtime's disk image cold fits, though it was not proven.
- **The app's main thread serves XCTest.** In a 2 s sample of the harness on a hosted runner (round 1, fix 1), its main thread spent 102 of 107 samples inside `XCTPerformOnMainRunLoop` → `XCTElementQuery matchingSnapshotsInSnapshotTree`, evaluating a query's predicate element by element and fetching each element's accessibility attributes. The waits looked every 0.1 s (`appears`) or 0.25 s (`waitForVisible`) whatever a look cost.
- **The Simulator never went quiet.** A fresh Simulator on this 10-core Mac used 2 to 5 cores for about 20 s after `bootstatus`, then little, then bursts at 4 to 6 minutes (poster and widget rendering, `MTLCompilerService`, health, `BackgroundShortcutRunner`). On a hosted runner a step that waited for its processes to stay under 50% of one core for 20 s saw 43 to 185% throughout and gave up after 240 s (round 1, fix 1). Dropped.
- **The screen recording costs nothing measurable.** Run 48923779428, two runs each: with automatic capture off (`systemAttachmentLifetime = keepNever`), the Simulator used 133 and 134% and the host 225 and 227% during the tests, against 145 and 143%, 227 and 225% with it; the first launches were 64 and 36 s against 17 and 23 s. Locally, the `screenshots` format cost `testmanagerd` 15 s more CPU than the recording. Kept.

### After

Four runs each, on the same day's runners.

| | base (main's tests) | looks back off, tree on failure | the same, and one launch first |
| --- | --- | --- | --- |
| Run | 48926709925 | 48926709925 | 48929036547 |
| First launch in the tests, median (max) | 50.9 s (61.4) | 24.9 s (46.4) | 21.6 s (51.4) |
| Longest single stall per run, median (max) | 43.9 s (51.2) | 20.0 s (38.8) | 17.0 s (45.4) |
| `testHealthyComposerJourney`, median | 89 s | 73 s | 43 s |
| `testNotificationOpenJourneys`, median | 32 s | 31 s | 28 s |
| `testWorkspaceNavigationJourney`, median | 79 s | 73 s | 48 s |
| Test step, median | 316 s | 355 s | 275 s |

- The warm launch itself took 25, 30, 41 and 108 s; the step stayed shorter because the tests' own launches were.
- All twelve passed. Twelve runs cannot show a 2% failure rate moving; what moved is the stall that the failures were made of. One run with the warm launch (warm 1) still had a 51 s first launch in its tests after a 41 s warm launch, so a slow first launch is less likely, not gone.
- Local, this branch: the layout suite passed (`./Scripts/test-ios-layout.sh`); a deliberate `XCTFail` carried the `accessibility-at-failure` attachment.

### `PairLinkTests.aSwitchKeepsTheNewSignInBeforeEndingTheOldSession`

On CI every `PairLinkTests` test takes about 30 s in the package run (run 48913858296; 41 to 56 s in others), against 0.2 s alone: the run's main-actor tests share one thread. The test polled for the hub's `endSession` with a 10 s wall-clock deadline while the switch needed main-actor turns to get there. Reproduced with eight extra main-actor tests each holding the main actor 0.3 s at a time: "timed out waiting for the old session is being ended", then the three expectations after it failed (48 s). The test now waits for the call itself, a gate the fake hub opens as `endSession` starts (or the switch opens on ending without it, which fails the next expectation); under the same load it passed twice (57 s), and `PairLinkTests` passes alone (37 tests).
