## 2026-12-19: Test Hub point-in-time recovery

[D-335](../decisions/D-335-test-point-in-time-recovery.md) covers the test database. Times below are UTC on December 20. The isolated drill left the shared service on its original database. Production stayed gated.

### Maintenance

- Before the change the database was available, private and encrypted. It had zero retention, no pending changes and an available encrypted AWS Backup snapshot taken at 19:02:36 UTC on December 19. The service had one running task. The concurrent beta walkthrough paused for the restart.
- During the agreed window, set only the test database's automated backup retention to seven days with immediate application. The Terraform root now retains that value with normal deferred application. RDS recorded automated backups enabled at 03:29:03, shutdown at 03:29:14 and restart at 03:29:33. A readiness request timed out during the interruption. Subsequent requests passed with relay and instances healthy and minimum protocol 2. The walkthrough window was released.
- The initial automatic snapshot started at 03:30:04. Initially both ends of the restore window were identical. Waited for a later restorable time before testing recovery.

### Isolated restore

- At selection the active restore range was 03:30:07 through 03:34:24. The latest time trailed the clock by 146 seconds. Requested an explicit restore to **03:33:54**, after the first snapshot and 30 seconds before the then-latest time. No use of the latest-time shortcut.
- Restored to a new tagged PostgreSQL 17.9 instance in the test subnet group and database security group. Verified a different resource ID and endpoint, source encryption key, private access and single-AZ configuration. The new instance reported available at 03:46:37, **587 seconds** after the request.
- Ran a temporary Fargate PostgreSQL client without a Hub container or task role. ECS supplied the existing secret by reference. The client used read-only transactions as the owner with an explicit tenant context for each comparison. Both databases had 26 successful migrations, the expected checksums for 0025 and 0026, device revision and pairing columns, revision trigger and minimum protocol 2.
- Both had the same eight tenants and no visible changes without a tenant context. Counts, maximum sequences and ordered content digests matched for all **1,129 restored changes** through each tenant's restored maximum. Writes after the restore point can advance the live feed. This proves the restored prefix, without measuring application failover or guaranteeing a recovery objective.
- The client stopped with exit code zero by 03:47:30. Its temporary definition was deregistered and deletion requested.
- Deleted the scratch instance after rechecking its resource ID and tag. Its automatic snapshot briefly outlived the database listing. At 03:53:33 the instance, snapshot, retained backups, running client and active temporary definition were all absent. The source remained available with an advancing recovery window, one healthy task and successful readiness checks.

### Independent checks

The scheduled assignment selects only the test database, using its backup role and daily 06:00 UTC rule with a 35-day lifetime and no copy. The 03:30 RDS snapshot and the December 19 on-demand AWS Backup job are separate from that scheduled execution. The first scheduled job still needs its own verification.

Terraform validated both roots without connecting to a backend. All 57 mocked Hub module tests passed. Swift format lint, documentation layout and whitespace checks passed.
