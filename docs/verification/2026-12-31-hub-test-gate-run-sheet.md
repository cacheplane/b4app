## 2026-12-31: Test hub gates for entitlements, the recent window, operator commands and project limits, not yet run

**Not run.** Nothing below has passed or failed. This is one ordered run for the four pieces of hub work that reached `main` on 2026-12-31: entitlements and metering ([D-424](../decisions/D-424-hub-entitlements-and-metering.md)), the recent window ([D-426](../decisions/D-426-hub-recent-window.md)), the operator commands ([D-429](../decisions/D-429-hub-operator-cli.md)) and project limits ([D-433](../decisions/D-433-project-entitlements.md)). All four are covered by fixture tests only.

It is for the **test hub**. Production follows only when the owner approves, as a second run of the same steps. Set no default and no history entitlement on production until then.

The steps for the recent window and the operator commands already exist in their own records. This sheet puts the four in the order that shares one deploy, one account and one sitting, and adds the steps the other two never had written down.

### Who does what

- **The owner** holds the AWS profiles, the devices and the Apple ID, and runs every command.
- Every `b4hub` command runs in the admin task: `Infra/scripts/admin-shell.sh test hub`, then `export B4HUB_OPERATOR=<your name>`.
- SQL runs in `Infra/scripts/admin-shell.sh test psql`.
- Record each result in the tables here, with the date, the hub digest and the app builds.

### Blockers found while writing this

1. **The test hub could not take a new image; fixed.** The hub image run for `ea64f132` (2027-01-01 02:07 UTC) failed its `Image contract` job, so its deploy to test was skipped. The licence file's directory had been created with mode `0444`, which the hub's user could not enter. `80fb94b1` creates the directory first and makes `Hub/scripts/check-image.sh` name the assertion that fails. Confirm in part 0.1 that the deploys for `80fb94b1` and `92e32243` reached the test hub.
2. **The recount must skip organisations recounted recently** before a default is set or accounts grow ([runbook 14](../../Infra/README.md#14-entitlements-usage-the-storage-ceiling-and-the-recent-window)). It is not built. It does not block this run, which sets no default.

### What the test hub runs now

Read on 2026-12-31 from GitHub and from `GET /readyz`, not from AWS:

- The last successful deploy to test was the hub image run for `3dd6359d`, which holds migrations 0027, 0028 and 0029. `/readyz` answered `migrations: current`, protocol floor 2.
- The project keys (`projects.count`, `projects.retainedBytes`) were not deployed there at that time. They merged as `92e32243` afterwards.
- No project server ran in either hub account on 2026-12-30 ([inventory](2026-12-30-hosted-hub-inventory.md)). That was not checked again.

### Part 0: before anything else

| # | Do | Expect | Result |
| --- | --- | --- | --- |
| 0.1 | Read the running image ([runbook 5](../../Infra/README.md#5-deploy-a-given-digest-or-roll-back)) and note its digest | Every serving task runs one digest, built from `92e32243` or later | Not run |
| 0.2 | In psql: `SELECT version, execution_time / 1e9 FROM _sqlx_migrations WHERE version IN (27, 28, 29);` | Three rows. Note the seconds for each: this is how long each migration held its locks at most | Not run |
| 0.3 | `b4hub window recompute` | Exits 0 with no `failed` line. Note how long it took | Not run |
| 0.4 | `b4hub usage top`, then `b4hub entitlements defaults show` | Usage is listed. Every key's source is `fallback` | Not run |
| 0.5 | From the hub log, note `elapsed_ms` on several `POST /v1/changes` lines during a streaming reply | A baseline for steps 1.5 and 2.6 | Not run |

The `elapsed_ms` from before migration 0027 can no longer be taken on the test hub, which already runs it. Take that comparison on production, before its deploy.

### Part 1: entitlements and metering

Use the owner's own test account, with an updated Mac and iPhone signed in.

| # | Do | Expect | Result |
| --- | --- | --- | --- |
| 1.1 | `b4hub usage show --org <slug> --user <username>`, then `b4hub usage recount --org <slug>` | The recount prints `0 corrected`. Note how long it took | Not run |
| 1.2 | `b4hub entitlements assign` a `storage.retainedBytes` below the account's stored bytes, with a note. Then write on the Mac | The Mac says the hub is not accepting more history and keeps its unsent changes. The hub logs `refused a push at the storage ceiling` once | Not run |
| 1.3 | With the ceiling still set, use the iPhone | The phone still reads and sends | Not run |
| 1.4 | Build a backlog of several megabytes on the Mac while refused. Watch `HTTPCode_ELB_5XX_Count` on the load balancer | The count stays flat. The refusal goes through the load balancer without a 5xx | Not run |
| 1.5 | `b4hub entitlements remove` the assignment | The Mac's queue drains by itself, up to an hour after its last refusal. `elapsed_ms` is not measurably worse than 0.5 | Not run |

### Part 2: the recent window

Run the six steps in [the recent window's record](2026-12-30-hub-recent-window.md), on the same account, and fill in that record's table. Its setup steps 1 and 2 are parts 0.5 and 0.3 here. Take its measurements too.

### Part 3: the operator commands

Run the seven steps in [the operator commands' record](2026-12-31-hub-operator-cli.md) and fill in its table.

- **Use a throwaway account, not the one from parts 1 and 2.** Step 6 deletes it. Make it by signing up with an Apple ID in the app; an account made with `b4hub seed` cannot be deleted.
- Step 2 is also where to note what the Mac and the iPhone show for a suspended account. Neither has a screen for it.
- Step 6 is the first time `accounts delete` meets Apple's real revocation service.

### Part 4: project limits

This part needs the hub image with the project keys, built from `92e32243` or later.

| # | Do | Expect | Result |
| --- | --- | --- | --- |
| 4.1 | `b4hub entitlements defaults show` | Five keys. `projects.count` is 32 and `projects.retainedBytes` is 134217728, both `fallback` | Not run |
| 4.2 | `b4hub accounts show --org <slug> --user <username>` | A projects line. With no project server on the test hub it reads `projects not installed` | Not run |
| 4.3 | `b4hub entitlements assign --key projects.count --value 1` for the test user, then `entitlements show`, then `remove` it | The value shows with source `user`, then falls back to 32. `operator log` has both changes | Not run |

**The project server itself cannot be exercised on the test hub,** because none runs there. Two ways to cover it, neither chosen:

- **On the owner's Mac.** Recreate the local project database ([the companion's README](../../Preview/hub/README.md)), then with the Mac app: save projects up to a `projects.count` of 2 and see the third refused with the quota notice, lower the limit below the count and see a re-save still accepted, set `unlimited` and see the library line print no limit, and run the recount as written in *Stored totals and the recount*. This costs nothing and covers the documented `psql` commands, which have never been run.
- **On a hosted beta stack** (`Preview/hosted/`). This creates paid resources, and no procedure exists for replacing an install there. It needs the owner's decision first.

The five dump-and-restore tests in `Preview/` have not run on any machine with `pg_dump`. CI does not say whether it ran them. Run them once where `pg_dump` 17 is installed, to learn whether the totals survive a restore.

### Afterwards

- Remove every assignment this run made: `b4hub entitlements show` for the test account reads `no assignments`.
- `b4hub entitlements defaults show` still reads `fallback` for every key.
- Archive the threads the run created (`Scripts/archive-test-threads.py`).
- Fill in the date, digest and builds here and in the two linked records.

### Not covered by this run

- Anything on production.
- Choosing the defaults. The numbers in the designs are placeholders; choose from `usage top` and the measurements above.
- How long `accounts find` takes on a hub with many organisations.
- The triggers on a hosted project database under its real owner role.
