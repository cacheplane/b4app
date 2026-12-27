## 2026-12-27: Retired merge groups

[442](https://github.com/cacheplane/b4app/actions/runs/52040606421) and [443](https://github.com/cacheplane/b4app/actions/runs/52040603888) had replacement groups ([442](https://github.com/cacheplane/b4app/actions/runs/52053463146), [443](https://github.com/cacheplane/b4app/actions/runs/52053461237)) by 03:56 UTC. The old Macs started at 04:34:51 and 04:14:48. The first checkpoints ran at 04:35:25 and 04:15:37. Jobs ended at 04:42:21 and 04:42:19.

Replayed each run ID, attempt, ref and SHA against GitHub after retirement. The previous checkpoint allowed both builds and the new one stopped both. 33m38s elapsed between those checkpoints and the ends of the jobs combined. This bounds the opportunity for these two cases. Actual savings depend on when GitHub drops the ref and entry, query time and teardown. Each active run adds up to three read-only requests with a ten-second timeout each.

The regression tests cover retained and replaced commits, absent queue entries, mismatched PRs, incomplete data, API errors and the existing same-attempt Linux gate failures.
