## 2026-12-19: Test database recovery and isolated restore

[D-333](../decisions/D-333-test-scheduled-backups.md) covers the test assignment. The on-demand recovery point and the scheduled plan have distinct checks.

### Recovery point

- Before the change, the test backup plan had no assignments. The database was available, encrypted and private. Its RDS automatic retention was zero days.
- With shared test qualification finished, requested one on-demand AWS Backup job in the test vault using the test plan's role and 35-day lifetime. The job was created at 19:02:32 UTC, RDS recorded the snapshot at 19:02:36 UTC and AWS Backup completed at 19:10:34 UTC.
- Matched the job's exact point to the test database, source encryption key and vault. AWS Backup reported completed and encrypted. RDS reported the snapshot available. The job had no schedule attribution.

### Isolated drill

- Used [runbook 8](../../Infra/README.md#8-restore-drill-monthly) to restore that point with a unique, unused identifier in the test database subnet group and security group. No changes to the shared service, URLs, credential values or DNS.
- AWS Backup created the restore job at 19:11:08 UTC and finished at 19:15:28 UTC (4m 20s). Matched its resource to the new, private, encrypted PostgreSQL 17.9 instance and verified the endpoint differed from the live database.
- Ran one test Fargate client with only PostgreSQL tools, the existing credential reference, no Hub container and no task role. The comparison used read-only transactions as `b4hub_owner`. Both databases had all 26 successful migrations, the expected 0026 checksum, device and pairing columns, token trigger and minimum client protocol 2.
- Both returned zero unscoped changes and the same set of tenant IDs. For each tenant, set the transaction-local tenant ID and compared the restored change count, highest sequence and ordered content digest to the live feed through that sequence. All **787 changes across 7 tenants** matched. A local negative fixture with equal counts and different content failed as expected.
- The task exited successfully at 19:16 UTC. Deregistered the temporary task definition and requested its deletion.
- At 19:20 UTC, confirmed the scratch instance was gone with no scratch snapshots or retained automated backups, no running comparison client and no active temporary task definition. The source was available, the recovery point was still complete, the test service ran 1/1 tasks and `/readyz` returned HTTP 200.

### Scheduled backup gate

The [initial plan](https://github.com/cacheplane/b4app/actions/runs/50527172359) added only the test selection. All eight local data tests passed, including the case with zero RDS retention and no regional copy. [Baseline CI](https://github.com/cacheplane/b4app/actions/runs/50525731373) and the [Hub image workflow](https://github.com/cacheplane/b4app/actions/runs/50525731334) passed on main.

After [#373](https://github.com/cacheplane/b4app/pull/373) applies in test, verify exactly one selection with the test database and backup role on the 06:00 UTC daily rule, 35-day expiry and no copy. To close the first scheduled execution check, match the completed job's plan and rule IDs to that schedule and verify its encrypted recovery point. The on-demand drill above predates the assignment.

This drill did not exercise an application cutover, RDS point-in-time recovery or production recovery. Production changes and approvals remain gated.
