## 2026-12-30 (continuous integration)

- **D-420 The iPhone layout job may run for 120 minutes.** It had 90. On 2026-12-30 its test step took 75 to 78 minutes on main in the three finished runs read, with about 10 more to build and start the Simulator, and two runs were cancelled at the limit: one of main, and one of [cacheplane/b4app#519](https://github.com/cacheplane/b4app/pull/519), which adds no iPhone test. A cancelled run says nothing about the change and costs the whole 90 minutes again. The Queue Mac already has 120 (D-387).
  - **Not chosen.** Two Macs sharing the tests would halve the wait, and would take another runner from the few that pull requests wait for (D-348). It is the next step if the tests keep growing: this limit leaves about 30 minutes.
  - **Nothing is dropped.** Every test still runs, and a failed one still runs once more (D-297).
