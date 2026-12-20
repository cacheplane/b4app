## 2026-12-20: Scheduled test recovery and production preparation

[Recovery runbook](../../Infra/README.md#production-recovery-before-a-hub-release) · [D-337](../decisions/D-337-production-hub-recovery.md)

### Test

The [test apply](https://github.com/cacheplane/b4app/actions/runs/50578741673/job/156066911908) made zero resource changes after the [point-in-time drill](2026-12-19-test-point-in-time-recovery.md). [Main CI](https://github.com/cacheplane/b4app/actions/runs/50578741688) passed. The following checks are independent of the [December 19 on-demand point](2026-12-19-test-backup-restore.md).

- AWS Backup assigned the test database on December 19 at 20:16 UTC. Confirmed a single database assignment with the expected backup role, daily rule, 35-day expiry and no copy.
- Matched the December 20 06:00 UTC job to both plan and rule IDs. Observed it created during the 60-minute start window. RDS took the snapshot at 06:26:58 UTC. The job completed at 06:32:03 UTC. The available encrypted snapshot matched the source resource ID and key. The recovery point expires January 24 at 06:00 UTC.
- Before execution the read-only checker held. After completion, `python3 Infra/scripts/hub_recovery.py test 2026-12-20` passed. The live seven-day RDS policy had an active restore window from 03:30:07 to 06:30:28 UTC at 06:34 UTC.

### Restore of the scheduled point

The second drill used the exact AWS Backup recovery point verified above. AWS accepted the restore at 06:33:42 UTC and completed it at 06:42:14 UTC (8 minutes 32 seconds). The PostgreSQL 17.9 instance had a new resource ID and endpoint, private access and the expected encryption key. The test service kept its original database and credentials.

The [read-only comparison](../../Infra/scripts/compare-recovery.sh) ran unchanged in both drills. The scheduled restore and source agreed on 26 successful migrations, checksums for 0025 and 0026, revision and pairing columns, token trigger and minimum protocol 2. No changes were visible without tenant context. All **1,386 changes across nine tenants** matched by tenant set, count, maximum sequence and ordered content through each restored maximum. This point was later than the point-in-time drill and included subsequent test traffic. The temporary PostgreSQL-only task stopped with exit code zero by 06:43:16 UTC and its definition was retired. By 06:45:46 UTC the restored instance, scratch snapshots, retained backups and temporary client were gone. The original point remained complete, the source was available, and the service had one of one tasks running.

### Production remains gated

Read-only checks found the production operator definition still at revision 4 with the Hub command set to serve. No operator task was active. The production checker held on zero database assignments. RDS retention was zero, with no pending changes and deletion protection enabled. The latest available source and regional recovery points were dated December 14 at 06:00 UTC. Checking their linkage helped verify the metadata fields. They are too old for release.

The shell fallback accepted a serving task in the regression fixture before the fix. It now refuses before starting the task. The pinned service path still renders an idle definition when the old revision is serving. The comparison fixtures reject a wrong protocol floor, a missing tenant and different content with matching counts.

Both Terraform roots validated with the backend disabled. All 58 mocked module tests, 72 infrastructure shell tests and 62 Python tests passed. ShellCheck, Python lint, Terraform formatting, Swift format lint, documentation and diff checks passed.

Production still requires the operator update, an approved maintenance window and apply, both new recovery points and isolated data comparison. The production migration ledger was not queried. No production approval, restore, service deploy, minimum protocol change or migration was performed.
