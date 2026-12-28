## 2026-12-28: Recheck queue membership before compiling and running Swift tests

Check the merge group and required Linux jobs after the Swift build and again before starting the long Swift test batch. Keep the full-run override, the existing read-only checks and the database teardown even if the second check stops the job. Uncertain responses still run the work.

| [Retired queue job](https://github.com/cacheplane/b4app/actions/runs/52180178239/job/161355560296) | Recorded | New schedule replay |
| --- | ---: | ---: |
| Queue checkpoints | 3 | 5 |
| Next check after retirement at 22:20:15 UTC | 22:38:10 | 22:21:45 |
| Time to next check | 1,075 s | 90 s |

The Swift build ended at 22:21:45. Test compilation and the batch then used 219 and 765 elapsed seconds, with 999.57 CPU seconds combined. A read-only check against the retired ref now returned the expected stop in 0.468 s, using 0.11 CPU seconds. If both retirement signals were already visible after the build, up to 16.4 Mac minutes could have been avoided. This is a replay estimate. Historical ref visibility is unknown.

Low risk. Active groups make up to four additional API requests across the two checkpoints. The workflow test failed at three checks before the change. All 23 scope and checkpoint tests, actionlint, Swift formatting and docs validation passed afterward.
