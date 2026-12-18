## 2026-12-13 (Hosted hub operating costs)

- **D-326 Pause hosted hub backups and run one test task during development (amends D-186).** At the owner's request, both hubs use zero RDS backup retention and have no database assigned to the daily AWS Backup plans. This stops point-in-time recovery, new scheduled snapshots and the production cross-region copy. Existing recovery points expire on their 35-day schedule.
  - **Availability.** Test runs one task and production runs two. Both keep rolling deployments. Terraform ignores the live ECS desired count, so operators also set it on the service.
  - **Recovery.** Pause the recurring drills that require fresh snapshots. To resume, follow the [environment settings](../../Infra/README.md#environment-roots), allow for the RDS outage and verify new recovery points in each vault before running the drills.
