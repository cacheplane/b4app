## 2026-12-26 (Report per-command resources and assigned minutes)

- **D-369 Report process cost in build and test steps and runner time after CI completes.** Collect child resource counters with wait4 on macOS and Linux and preserve the command status. Peak RSS is an OS high-water mark, not a concurrent machine total. Separately read the completed attempt's assigned job durations with Actions read permission, no checkout and no branch-supplied code. Exclude earlier attempts' reused jobs and unassigned waits. Keep failed work and label elapsed minutes separately from billing.
