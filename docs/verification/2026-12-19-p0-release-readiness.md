## 2026-12-19: P0 release checks for import and device management

[Plan](../superpowers/plans/2026-12-19-p0-release-readiness.md) · [baseline ff26de1a](https://github.com/cacheplane/b4app/commit/ff26de1aca2c72349a59ba3ca893c22784933b95) · [main CI](https://github.com/cacheplane/b4app/actions/runs/50514330450)

The ten CI jobs passed. The separate [Hub image workflow](https://github.com/cacheplane/b4app/actions/runs/50514330512) failed twice on a throttled PostgreSQL pull before the Compose stack ran. Neither attempt deployed to test. The observations below are specific to this source and the environments inspected on December 19.

### Mac beta — accepted

Built 0.1.0 for the test hub with Xcode 26.6. The beta app and coordinator profiles passed their entitlement checks. The packaging script ran through the distribution check without registering the finished copy with Launch Services. Apple accepted the submission. Stapling and ticket validation passed. A fresh extraction of the final ZIP passed deep strict signature verification, staple validation and `syspolicy_check distribution`. Gatekeeper reported `accepted` and `source=Notarized Developer ID`. The app, CLI and coordinator executables matched the signed package byte for byte.

| Final artifact | Value |
| --- | --- |
| Name | `Agent-Workspace-Beta-0.1.0.zip` |
| Bytes | 58,865,738 |
| SHA-256 | `c6a5bd9d43ea7bcc745eae634d0566d109677ee87ec40508ecf42140eff3a100` |

The extracted coordinator passed `python3 Scripts/test-import-sync.py --app` against a disposable loopback hub, PostgreSQL and iPhone Simulator. A synthetic history grew from 1,202 to 1,204 ordered items. Re-pairing and replacement after revocation restored all 1,204 IDs in order. The phone recovered its offline draft and pin, kept the Mac title, observed the final clear and removed only the selected same-name registration. The history check also covered activity, badge, archive and deletion. The hub and database stopped and the scratch directory was removed.

The ZIP stayed local. This qualifies that exact beta. Rebuilding it or switching to the production flavour requires a new check. The existing installation, account and physical phone were left alone.

### Hub image and migration rehearsal

The main multi-architecture image was `ghcr.io/cacheplane/b4hub@sha256:fb567c1f717837663dea4ba9f1672a69ac0fbf658e5071d55cede83daf0debcd`. Its arm64 image carried the expected source revision. ECR Public and Google's mirror both supplied the official PostgreSQL 17 image at `sha256:1b1eb5b6a5814539681da4115da7c68dba070af277f94e0a771b05d3b2ff4b3a`.

A local pull also encountered HTTP 429. The smoke check now uses the mirror in its throwaway Compose overlay only when GitHub Actions sees the rate limit on the expected database image. The hub digest and operator profile are unchanged. A shell fixture checked throttling, successful pulls, authentication errors, unexpected database images and local use. ShellCheck, strict Swift formatting, documentation layout and whitespace checks passed. The local Docker VM ran out of space creating the database, so the local repeat used a 256 MiB tmpfs for PostgreSQL. Both the default image and the mirror after an injected pull error passed the real migration, readiness, loopback binding and secret-isolation checks. The disposable stacks were torn down. This local pass does not clear a failed hosted workflow.

The new [database test](../../Hub/crates/b4hub-db/tests/migrate.rs) starts at 0025 with two same-name registrations, live credentials and an outstanding enrollment code. Both sessions survived migration. A 0025-style credential replacement through the application role changed only its own revision, invalidated the old credential and prevented removal with stale confirmation. The earlier enrollment code still worked. Disabling the revision trigger in a disposable database made the test fail as expected. Restoring the trigger passed. The full local suite passed 644 tests, with Rust formatting and strict workspace Clippy clean.

The old migrator returned `VersionMissing(26)` after the upgrade. ECS automatic rollback can return traffic to the old serving revision. Dispatching that previous image through the deploy workflow will run its old migrator again. Follow [runbook 5](../../Infra/README.md#5-deploy-a-given-digest-or-roll-back) and keep the clients gated until every running task handles receipts and revisions.

### Hosted services — production release held

Read-only checks found both endpoints healthy with relay and instances ready. The minimum client protocol remained 1 in production and 2 in test. Both supported 2. No protocol or operator-task changes were made. Both services had completed deployments, zero pending tasks, healthy targets and automatic rollback enabled.

| Environment | Running tasks | Observed image digest | Last migration log |
| --- | --- | --- | --- |
| Test | 1 of 1 | `sha256:d61813557bd3a4f732eb07483b91691804b05c82608bf830fd8e37c3f38782eb` | 26 applied, 0 pending |
| Production | 2 of 2 | `sha256:5e9df78aee9bf747d7b77c0293d43b06fb50b904f7b7f09b73c9086ae6cc850f` | 25 applied, 0 pending |

The production digest matches the [hub-v0.7.0 release](https://github.com/cacheplane/b4app/actions/runs/49701961775), which contains migrations through 0025. Its readiness result covers that binary. The production ledger was not queried. Treat 0026 as outstanding until it is directly confirmed and both instances serve the upgraded release.

### Recovery — production release held

Both databases reported zero automated backup retention, no pending retention change and no latest restorable time. Each region of origin had one backup plan with zero assignments. The newest available encrypted RDS snapshots were made on December 14 at 06:18 UTC in production and 06:24 UTC in test. The latest completed recovery points in test, production and the production copy vault were created December 14 at 06:00 UTC and are scheduled to expire January 18 at 06:00 UTC. This is a snapshot inventory, without a live restore drill.

Terraform 1.17.1 passed recursive formatting, all 55 mocked module tests and validation of both roots with backends disabled. The roots supply the aliased copy provider. Standalone module validation without that provider is insufficient. Six extra local mock cases exercised the paused, daily-only and full recovery configurations for both environments. All six passed. No cloud resources were changed.

Before release, review the [backup pause](../decisions/D-326-hosted-hub-backup-pause.md) and the [environment settings](../../Infra/README.md#environment-roots). Re-enabling retention from zero [causes an RDS outage](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_WorkingWithAutomatedBackups.BackupRetention.html). Schedule test and production separately. Confirm fresh snapshots, point-in-time recovery and the production copy, then verify restores before authorizing the hub release. The [restore drill](../../Infra/README.md#8-restore-drill-monthly) changes shared test resources and needs its own window.
