## 2026-12-26: Start the queue's Simulator before the app builds

**A pull request cannot exercise this change.** `queue-mac` runs only for a merge group, so its first
real run is in the queue. The numbers below are from before the change; the saving is an estimate.

Read from GitHub's job timestamps and logs of the last 80 merge group runs (2026-12-26, runner time only).
Of 35 Queue Mac jobs that got a runner, 26 reached the layout tests: 24 passed, one failed in them and one
([51991780549](https://github.com/cacheplane/b4app/actions/runs/51991780549)) was cancelled at the
90-minute limit there, with no test reported as failed.

| Minutes | Median | Max |
| --- | ---: | ---: |
| The 25 that ran the layout tests to their end | 67.9 | 86.1 |
| The 15 of those since main had 86 or more layout tests | 77.2 | 86.1 |

Time in the layout step before its first test:

| Minutes | Parallel job, 51 runs | Queue Mac, 25 jobs |
| --- | ---: | ---: |
| Waiting for the boot | 0 in all | median 1.8, max 3.5 |
| Boot done to the harness launched | median 0.5, max 0.9 | median 2.5, max 8.5 |
| All before the first test | median 1.1, max 2.0 | median 5.2, max 12.5 |

- **What the move gives.** From the end of "Generate project" to the start of the boot step took a median of
  6.8 minutes in the 26 jobs (4.3 to 9.9). The boot gains about that much time beside other work.
- **What it should save.** The wait for the boot, about 2 minutes at the median. If the harness's first launch is
  slow because the Simulator is still settling, about 4 at the median and up to 10.5. That cause is not proven.
- **Local checks.** The order test failed on the old workflow and passes on the new one. It also failed on six other
  orders tried by hand (the boot in three other places, and the smoke, its upload and the macOS build moved).
  With `.build/iOSLayout` absent, the trace step's shell exited 0 without calling `xcrun`.
- **Not checked.** No hosted run. The macOS smoke tests beside a booting or booted Simulator, and any slowing of the app builds.

Judge it on about the next ten merge groups: the time from the layout step's start to the harness's launch line,
and the smoke step's failures and duration.
