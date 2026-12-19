## 2026-12-19 (scheduled database snapshots in test)

- **D-333 Resume the test database's daily AWS Backup assignment.** Amends D-326 for test only. Assign the test RDS instance to the existing 06:00 UTC plan with 35-day retention. Keep RDS automatic retention at zero on both hubs. Production's database assignment and cross-region copies stay paused.
  - Verify the restored data in a private, temporary test instance with a non-serving comparison task. Leave the shared service, its database URLs and its registrations alone. Compare changes under each tenant's context up to the restored high-water mark, and delete the scratch resources after the check.
  - An on-demand point can demonstrate a restore before the next daily run. Record its origin separately. Verify the scheduled job against the plan and rule IDs before reporting scheduled execution.
