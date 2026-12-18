## 2026-12-13: Hub backup and test compute pause

Removed the database assignment from each daily AWS Backup plan in
`us-east-2`. Both plans reported zero assignments and both source vaults
still contained 35 recovery points. Production copies to `us-west-2` depend
on the daily jobs. Existing points keep their 35-day lifecycle. The owner
also requested disabling RDS automated backups and point-in-time recovery
in both accounts. Previous retention was 14 days in production and 7 in test.

Test briefly scaled to zero before the owner's preference arrived. ECS then
reported one desired and running task in test and two in production.
Both databases reported `available`, zero backup retention and no pending
modifications. Both public `/readyz` endpoints returned HTTP 200 afterward.
See the environment settings in `Infra/README.md` for restoring two test
tasks and resuming backups.
