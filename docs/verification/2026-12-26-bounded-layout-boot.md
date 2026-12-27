## 2026-12-26: Bound Simulator readiness and poll visible controls

The original final bootstatus call had no local deadline. CI could spend the rest of the job on it. A simulated stalled boot followed by recovery now issues one shutdown and two readiness checks on a single canonical UUID. The subprocess timeout budget is 600 + 60 + 300 seconds in that case. A healthy boot still issues one readiness command. The local checkout took about nine minutes to reach the build during the baseline run. A second stall or an ordinary command failure remains fatal.

The two device journeys formerly made five calls to the fixed-delay existence APIs. They now use the shared adaptive wait for all five with the same 20, 20, 10, 5 and 5 second limits. Refresh still waits for enabled state. Preserve the existing 75-minute parallel and 90-minute queue budgets.
