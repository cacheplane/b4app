## 2026-12-25: CI suite selection

At d9deba92, replaying the last 100 commits as separate changes gives these counts.
Each commit represents one hypothetical pull request. The real queue can combine
several changes and a push to main always runs everything.

| Job | Previous runs | Selected runs | Median successful job |
| --- | ---: | ---: | ---: |
| Swift package | 83 | 83 | 17m 27s |
| App builds and recovery | 83 | 78 | 10m 41s |
| iOS layout | 83 | 56 | 50m 23s |
| Hub worker | 100 | 31 | 6m 07s |
| Runtime integration | 100 | 35 | 1m 19s |

Use the jobs of the 25 runs through [51856921161](https://github.com/cacheplane/b4app/actions/runs/51856921161)
collected with `Scripts/ci_timings.py collect --limit 25`. Exclude reused jobs
and measure started to completed, rounded to seconds. This mixes clean and restored
builds. The Simulator figure covers 16 jobs. Ten Mac jobs were cancelled before
assignment. The data does not establish the reason for every cancellation.
A new Linux gate also runs for the hub on every change.

Replay with the new classifier from the repository root.

```sh
git log -100 --name-only --pretty=format:'---%h' --no-renames d9deba92 |
  PYTHONPATH=Scripts python3 -c '
import sys
from ci_scope import JOBS, scope
changes = [chunk.strip().splitlines()[1:] for chunk in sys.stdin.read().split("---") if chunk.strip()]
for job in sorted(JOBS):
    print(job, sum(job in scope(paths) for paths in changes))'
```

For hosted verification compare like-for-like changes. Check that a package-only
queue runs the package, reports skipped app and layout steps, and passes all
required gates. Check a UI edit executes the layout harness and a shared fixture
executes all workers. A workflow edit itself takes the full route.
