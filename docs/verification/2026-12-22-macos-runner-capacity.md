## 2026-12-22: macOS runner capacity and retry policy

[Main at a695f5ed](https://github.com/cacheplane/b4app/actions/runs/50987283753) passed.
Collected 30 CI runs created between Dec 21 07:08 and Dec 22 10:59 UTC with
`Scripts/ci_timings.py collect --limit 30`. The sample includes 48 attempts.
Excluding reused jobs and skips, 109 Mac jobs started. Median wait was 383 seconds
and the 90th percentile was 943 seconds. Of 36 that never started, 29 had GitHub's
runner acquisition failure annotation. The remaining seven were excluded from
the capacity count.

| Job | Confirmed runner losses | Median execution on success |
| --- | ---: | ---: |
| App builds | 13 | 262 s |
| macOS recovery smoke tests | 2 | 398 s |
| Package build and tests | 6 | 926 s |
| iOS layout tests | 8 | 1,709 s |

Summing the original build and smoke durations, including both setups, left at
least 659 seconds before the longest job in each of the 11 complete successful
Mac samples when measured from equal start times. This comparison excludes
queue waits. Three requests instead of four saves one assignment per full run.
Actual elapsed time depends on runner availability.

The script suite exercises the required gate with failed, missing, skipped,
cancelled and abandoned outcomes. The retry tests cover repeated and shrinking
loss sets, real failures, missing evidence, delayed events and the retry cap.
Workflow and Swift formatting checks passed locally.

Replayed the collected jobs and annotations with each sampled commit treated as
its branch head. Four runs qualified for the new second retry. Read-only API
checks confirmed the decisions for [50956168936](https://github.com/cacheplane/b4app/actions/runs/50956168936/attempts/2)
and [51040262069](https://github.com/cacheplane/b4app/actions/runs/51040262069/attempts/2).
The latter's third attempt hit the cap. In [51015122159](https://github.com/cacheplane/b4app/actions/runs/51015122159/attempts/3)
the classifier distinguished a real package failure from an unassigned app job.
No historical runs were restarted. The retry workflow runs from the default
branch, so replay does not demonstrate a live automatic second retry.

### Queue follow-up

The [first hosted combined job](https://github.com/cacheplane/b4app/actions/runs/51106293763/job/157831092560)
passed both builds, the smoke suite and artifact upload in 406 seconds. On that
PR revision, the first attempt lost all three Macs. After the automatic retry
lost the package and layout jobs, running the new script locally with
`--expected-attempt 2 --apply` retried only those failures and their gate.
The package job needed one further manual retry after another unassigned runner.

A [subsequent queue run](https://github.com/cacheplane/b4app/actions/runs/51133327044/job/157912308796)
on the updated base hit a sidebar test failure. The model sets the answer to
waiting before the transport records it. Delaying the scripted transport by
500 ms reproduced the zero count in the accessibility test. Waiting for its
call log notification passed with the same delay. The temporary delay was
removed. Both sidebar checks that count the answer now wait for the call and
still require exactly one.
