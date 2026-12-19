# Session import and device lifecycle P0 release readiness implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal** Qualify a specific Mac beta ZIP, establish the hosted schema and recovery posture, and leave a safe path to production without enabling Agent Protocol there.

**Architecture** Work from the isolated checkout at `ff26de1a`. Separate the notarized test-hub client, the container checks and the production rollout. D-323 requires the hub upgrade before client rollout. D-326 paused backups. D-330 keeps production execution disabled.

**Tech stack** Xcode, Developer ID, notarytool, Swift, PostgreSQL, Rust, GitHub Actions, ECS, RDS, AWS Backup and Terraform.

[Verification record](../../verification/2026-12-19-p0-release-readiness.md). The plan review added direct ledger proof, a populated migration rehearsal, an upgrade-compatible rollback path and separation of the shared restore drill.

## 1. Establish the baseline

- [x] Fetch and fast-forward the isolated release checkout with `git pull --ff-only origin main`. Compare `git rev-parse HEAD origin/main`, review `git worktree list` and coordinate with the b4run session. Leave the installed beta, live providers, admin task template, protocol versions and other worktrees alone.
- [x] Check `gh run view 50514330450` and `gh run view 50514330512`. Separate application CI from the image workflow. Check the failing step before retrying anything.
- [x] Check `Hub/deploy/compose/test.sh` and `.github/workflows/hub-image.yml`. A failed-job retry on the main push deploys to test on success. Coordinate a quiet window first, verify the head still matches and avoid rolling back a newer deployment. If concurrent work prevents this, prove the image independently with a build-only workflow or local Compose. Capture the digest and outcomes. Never bypass a failed required check. The retry reproduced throttling. Verify the fallback in `Hub/deploy/compose/test.sh` with a simulated throttle and real services. Gate production on hosted success.

## 2. Qualify one signed beta without installing it

- [x] Run the beta profile check from `Scripts/package.sh` with the local Developer ID and verify the b4app notary profile via `xcrun notarytool history --keychain-profile b4app` with output suppressed.
- [x] Preserve earlier dist outputs. Run the beta path of `Scripts/package.sh` using a temporary copy that omits only final Launch Services registration and its reporting helper. Keep all signature, entitlement and distribution checks. Submit only the signed beta to Apple for notarization. No publishing or installation.
- [x] Require acceptance and record the submission reference, source, version, final ZIP SHA-256 and size. Extract with `ditto -x -k` to an empty temporary folder. Check `codesign --verify --deep --strict`, `xcrun stapler validate`, `spctl -a -vv --type exec` and `syspolicy_check distribution` against the extracted app. Require Notarized Developer ID, beta identifier and matching binaries.
- [x] Run `python3 Scripts/test-import-sync.py --app "$extracted"` with its isolated hub, PostgreSQL and Simulator. Require ordered recovery of 1,204 items, draft reconciliation, isolated revocation and teardown. Keep the ZIP separate from other builds. A change to the packaged client requires a fresh qualification.

## 3. Verify the production gap without a deployment

- [x] Read both URLs at `/readyz`, ECS service deployments, running task image digests and target health with the B4 profiles. Map each live image to its release and migration directory. Use migration logs only for counts. Require a separately authorized non-serving SQL path to run `BEGIN READ ONLY; SELECT success FROM public._sqlx_migrations WHERE version = 26; ROLLBACK;` before marking the schema verified. A healthy old binary cannot establish 0026. Never use the serving admin template for inspection.
- [x] Run the hub migration and device tests on disposable PostgreSQL with `cd Hub && source <(./scripts/test-db.sh) && cargo test --workspace --locked`, installing an EXIT trap to stop the test cluster. Add a populated 0025 upgrade case to `Hub/crates/b4hub-db/tests/migrate.rs`, run `cargo test --locked -p b4hub-db --test migrate device_lifecycle` and check independent revisions, renewal on legacy credential issuance and the behavior of a pre-0026 migrator. Verify old and new behavior without accessing hosted user data.
- [x] Prepare the operator steps from `Infra/README.md` runbooks 4 and 5. Require a tested, attested and approved digest with 0026, current backup evidence, prior known-good digest and a reviewed deployment window. Preserve the production protocol minimum of 1 and existing execution restrictions. Hold all production updates.
- [ ] At a separately authorized rollout, verify the migration task exit and successful 0026 in the migration ledger, both running tasks on the approved digest, target health and protocol minimum, then exercise receipt, re-pairing and revocation on a designated account before releasing clients. On migration failure stop before service update. On rollout failure verify ECS circuit breaker recovery of the previous service revision. Do not dispatch runbook 5 with a pre-0026 migrator after the schema advances. Require a tested rollback digest carrying 0026 or fix forward, and hold client rollout.

## 4. Recoverability and handoff

- [x] Read live RDS retention, pending settings, AWS Backup plan selections, latest completed recovery points and cross-region copy. Compare with `Infra/envs/{test,prod}/main.tf` and `Infra/modules/hub/backup.tf`.
- [ ] Follow the owner's selected scope. For a prepared recovery change use the existing switches for scheduled backups and, when selected, 7/14 days of retention. Check `terraform fmt -check -recursive Infra`, module tests with mocked providers, and read-only plans where available. Keep any pending outage change isolated from work that can auto-apply on merge.
- [ ] Before applying, schedule downtime, verify current snapshots and coordinate with live work. Stage test before production, verify retention and latest restorable time, one fresh completed recovery point per vault and the production copy in us-west-2. Use only isolated restores with approved non-serving access and remove temporary restores. Runbook 8A changes shared test secrets and redeploys the service, so defer it to a separately authorized window. Runbook 8B also needs safe operator access. Do not claim recovery from configuration alone. If a change fails, hold rollout and preserve snapshots.
- [x] Record evidence and open checks in `docs/verification/2026-12-19-p0-release-readiness.md`. Update compatibility and milestones for verified results. Run `Scripts/docs-index.sh --check`, strict Swift formatting and `git diff --check`. Keep secret values, user data, AWS account identifiers and temporary credentials out of all artifacts.
