## 2026-12-27: Select a thread after the historical card loads

The [first failing app build](https://github.com/cacheplane/b4app/actions/runs/51985895109/job/160755515222) and [queue failure](https://github.com/cacheplane/b4app/actions/runs/52005434572/job/160795277533) both ended with the historical card selected. The test was waiting for the current thread's title. In both test bundles the synthesized mouse event targeted the current row at (132, 354). The final tree placed that row at y=398–428 and the historical card at y=229–376. The row's center had moved 59 points.

After launch and relaunch, require the historical card's label to include its seeded command before finding the target. This is the point at which the brief has supplied the extra content. Keep the real click, title and composer checks. A failed click is never retried.

In a predicate replay on both captured labels, the old current row matched before the brief. Removing the brief suffix from each historical label for the initial state held the new wait in both cases. Both captured full labels released it. This is a replay. The desktop test compiled locally, but the runner timed out enabling UI automation before executing a case. Use the PR's hosted macOS smoke job for the full journey.
