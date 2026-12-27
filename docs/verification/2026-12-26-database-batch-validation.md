## 2026-12-26: Compare complete storage and coordinator batches

Run `python3 Scripts/ci_database_batch.py --before old1.log old2.log --after new1.log new2.log` on plain logs downloaded with `gh api repos/cacheplane/b4app/actions/jobs/JOB_ID/logs`. Use one kind of worker per comparison. Match the full storage/coordinator process, at width eight for these jobs. It ran 895 tests in 114 suites before and 897 in 115 suites including the new isolation checks afterwards. The single PostgreSQL warm-up test, preview batch and unrelated tests are excluded.

| Job type | Before #428, seconds | With #428, seconds | Median before → after |
| --- | --- | --- | --- |
| Main | 325.465, 222.497, 286.171 | 265.491, 309.945 | 286.171 → 287.718 |
| Merge queue | 311.409, 323.280 | 326.871, 245.499, 339.719 | 317.345 → 326.871 |

Main job IDs in order are 160554418865, 160572894382, 160592837036, 160609502233 and 160628120532. Queue IDs are 160535506771, 160567510462, 160591666449, 160592334950 and 160609380499. The first after job in each row is #428. All ten processes passed. These are workloads under normal CI contention with two extra tests after, changes in surrounding code and different hosts. The 472 → 402 ms warm setup median in [the fixture benchmark](2026-12-25-temporary-workspace-template.md) did not produce a demonstrated full-batch win. Use a matched, interleaved same-commit experiment before expanding template use.
