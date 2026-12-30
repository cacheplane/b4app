## 2026-12-30: Where the iOS layout job reached its deadline

GitHub reported the 90-minute job limit during UI testing on four recent main
attempts. These are assigned runner minutes through teardown. The test step
includes the warm-up launch. Queue time is excluded.

| Job | Build step (min) | Test step (min) | Job (min) |
| --- | ---: | ---: | ---: |
| [52706213960 attempt 1](https://github.com/cacheplane/b4app/actions/runs/52706213960/job/163152297292) | 6.78 | 81.98 | 92.57 |
| [52775516387 attempt 1](https://github.com/cacheplane/b4app/actions/runs/52775516387/job/163351048342) | 6.30 | 83.12 | 91.52 |
| [52775516387 attempt 2](https://github.com/cacheplane/b4app/actions/runs/52775516387/job/163408809465) | 7.32 | 81.83 | 92.22 |
| [52803466627 attempt 1](https://github.com/cacheplane/b4app/actions/runs/52803466627/job/163466957654) | 9.05 | 80.37 | 93.67 |
| [52803466627 successful retry](https://github.com/cacheplane/b4app/actions/runs/52803466627/job/163523133420) | 4.93 | 73.65 | 80.47 |

The last interrupted job logged 150 Xcode launch diagnostics (“no debugger
version”) and the successful retry logged 156. The latter matches the 156
Open activities in the result bundle. This is a progress indicator, not a
count of passing tests.

The retry passed all 135 tests. Its XCTest activities included 1,657 existence
checks and 2,114 Find activities. The largest-text list journey took 102 s.
It looked up the same cards separately for every gap. One snapshot per
scroll position now supplies the frames for all the gaps in that screenshot.
Scroll loops stop querying when the target is reached. The harness no longer
adds 300 ms per tab after the request has completed.

Compare the new PR with [#518](https://github.com/cacheplane/b4app/actions/runs/52788741455/job/163396318884),
the previous full PR on this layout code. Its job took 80 min 10 s. Use
the job timestamps and the two CI resources lines, then compare test IDs
and activity counts with `xcresulttool get test-results tests` and
`xcresulttool get test-results activities`. The PR records the hosted results.
