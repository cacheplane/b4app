## 2026-12-30: Stop collecting diagnostics when a PR run is cancelled

The [CI audit](2026-12-29-ci-window.md) counted 533.42 runner minutes across
seven cancelled runs on one branch. The next run on the branch arrived 32 to
59 minutes after each start. In all seven jobs the layout test step was
cancelled, then the Mac collected a trace and uploaded the partial result.

| Layout job | Trace (s) | Upload (s) |
| --- | ---: | ---: |
| [162339985946](https://github.com/cacheplane/b4app/actions/runs/52476224797/job/162339985946) | 24 | 16 |
| [162358316203](https://github.com/cacheplane/b4app/actions/runs/52481588411/job/162358316203) | 30 | 26 |
| [162448901354](https://github.com/cacheplane/b4app/actions/runs/52508737977/job/162448901354) | 34 | 14 |
| [162467284255](https://github.com/cacheplane/b4app/actions/runs/52513896033/job/162467284255) | 42 | 30 |
| [162495165657](https://github.com/cacheplane/b4app/actions/runs/52522108696/job/162495165657) | 22 | 19 |
| [162513392814](https://github.com/cacheplane/b4app/actions/runs/52527508611/job/162513392814) | 28 | 15 |
| [162532975718](https://github.com/cacheplane/b4app/actions/runs/52533175649/job/162532975718) | 53 | 20 |
| **Total** | **233** | **140** |

Replaying the workflow conditions from 5a03147b and this change selected
**14 → 0 steps**. Weighting each selected step by its GitHub job timestamps
gives **373 → 0 seconds** of diagnostics, or 6.22 Mac minutes (1.2% of those
runs). This estimate excludes work before cancellation, runner teardown and
any change in queue time. There are no CPU or memory readings for these steps.

To reproduce, take the steps from `gh api repos/cacheplane/b4app/actions/jobs/<id>`.
Evaluate the trace and upload conditions with a cancelled PR, layout in scope,
a Simulator ID, cancelled layout outcome and no clean result. Sum completed
minus started time for the selected steps.

A separate check with `@actions/expressions` 0.3.62 compared the four conditions
across PR, main and merge group, four outcomes, three clean flags, both scope
values and presence or absence of a device ID. All 576 comparisons matched
the old result except where cancellation suppressed a PR diagnostic. Manual PR
cancellation also discards pending diagnostics. Failed tests still keep them.
