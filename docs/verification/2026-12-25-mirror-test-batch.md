## 2026-12-25: Mirror relay suite scheduling

Two CI attempts timed out on the relink test at different waits
([first](https://github.com/cacheplane/b4app/actions/runs/51876507319/job/160385661815),
[second](https://github.com/cacheplane/b4app/actions/runs/51882684764/job/160416268994)).
The same test passed in six sampled queue runs in 2.01 to 11.44 seconds.
Those observations suggest contention but cannot exclude a delivery bug.

The driver test first placed the suite in the unbounded batch and failed.
It now checks both modes for a single selection in the existing bounded
batch. The test still uses the real mirror transport over the fixture relay
and keeps its intermediate text checks and deadlines. No new test process
or retry. The four-wide cap applies to CI and the local default remains two.
