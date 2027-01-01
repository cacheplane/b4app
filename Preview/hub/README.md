# Project sync companion

An opt-in Rust service for the local Hub. It authenticates existing Hub Mac
registrations and commits immutable project revisions to an isolated schema.
The service has no LangSmith credentials or AWS credentials. The Swift client
uses the [authenticated project routes](API.md). The preview worker consumes the
transactional queue through a separate database role.

## Run against a dedicated development Hub

Use a local PostgreSQL 15 or newer database with Hub migration 0029 or later. Apply
[schema.sql](schema.sql) **once** as that database's owner after Hub migration.
It creates `b4projects` with forced tenant row security and separate grants.
The SQL is independent of the hosted Hub migration ledger. A repeated
installation fails and leaves the existing schema intact. No route or new
code ships in the hosted Hub image.

From the b4app root use the dedicated database's psql connection variables
(`PGHOST`, `PGPORT`, `PGDATABASE`, `PGUSER` and a protected password file)
so the owner password stays out of process arguments.

```sh
psql -X -v ON_ERROR_STOP=1 -f Preview/hub/schema.sql
```

To add the invitation policy, apply [beta-offer.sql](beta-offer.sql) next, in
a single transaction. Installing the policy creates no offer.

```sh
psql -X -v ON_ERROR_STOP=1 -1 -f Preview/hub/beta-offer.sql
```

**An older pilot must be recreated.** The companion refuses to start on a
database without `b4projects.objects`, `b4projects.usage` and the triggers
that keep them, and only `schema.sql` creates them. The earlier [writer](upgrade-writer.sql) and
[usage and cleanup](upgrade-usage.sql) upgrades do not add them, so a pilot
upgraded with those scripts no longer starts. There is no upgrade to this
version. The only existing install is the owner's local one, and the steps
below recreate its local database. They do not apply to a shared hosted Hub
database. Nothing reviewed
[retires the schemas there](../hosted/INTEGRATION.md#replacing-an-install).

1. Stop the companion and workers. Reconcile and remove outstanding preview
   servers and tracing resources as described in
   [Limits and cleanup](#limits-and-cleanup). Keep the old database, grant
   files and receipts until that is confirmed.
2. Create a new dedicated database, migrate the Hub in it and apply
   `schema.sql` as above. Projects, revisions, receipts and offers do not
   carry over. Neither do the Hub's own accounts, devices and sessions, so
   every Mac has to enroll again.

In invited mode, startup verifies the current offer and binding columns,
tenant isolation, one-project uniqueness, consent permissions and cleanup
triggers before opening the listener. A v1-only installation fails even if
the usage view exists. Ordinary local backup mode needs no offer schema.

**Retiring the starter role.** Keep the original grant, worker access,
private seed and deployment receipts available until cleanup is independently
verified. For an approved transition from v1, close the original offer with
its own `close.sql`. Run the original worker's explicit drain, confirm zero
outstanding or ambiguous provider attempts, and verify removal of servers
and trace companions in the dedicated workspace. Stop on any uncertainty.
After cleanup, stop the worker, disable its login, confirm all sessions
ended, revoke only its dedicated grants and retire the old
`b4preview_worker` role through the approved database-owner procedure.
Keep the closed offer row. Never drop shared Hub roles or schemas.

The first approved v2 `open.sql` requires the worker role name to be free.
Later v2 offers can reuse only the role whose database identifier matches
the original v2 worker for that organization, owner and workspace. Closing,
expiry, pause and handoff cannot renew an offer. Never edit or delete a grant
to rearm a project. A new preview requires a fresh project UUID, independent
source and budget review, a new grant and explicit writer consent.

Older Macs can keep saving until the first
[writer handoff](API.md#move-the-writer). After a claim, every save and pause
must carry the new writer generation. Never run an older companion on this
database. It could bypass that check.

Run the [storage service](../storage.mjs) with a dedicated versioned bucket.
Configure the companion's process environment separately.

- `DATABASE_URL` must identify the unprivileged `b4hub_app` on the same
  database. The service rejects a superuser or a role that bypasses RLS.
- `B4HUB_PROJECT_STORAGE_URL` is the storage service's origin, for example
  `http://127.0.0.1:8082`. Use HTTPS outside literal loopback addresses.
- `B4HUB_PROJECT_STORAGE_TOKEN` is a dedicated storage bearer secret with
  32–4096 printable non-space ASCII characters. Inject it into the service
  environment, outside project files.
- Set `B4HUB_PROJECT_RESTORE_TOKEN` on the companion and storage service to
  enable downloads. Use a separate bearer secret with the same length and
  character limits as the upload token. Downloads require a literal loopback
  storage address. Leave this variable unset on both services to keep
  downloads disabled. Saves, previews and history still work.
- `B4HUB_PROJECT_PORT` defaults to 8081. The service binds IPv4 loopback only.

```sh
cargo +1.93.1 run --manifest-path Preview/hub/Cargo.toml --locked
```

The companion refuses to start if the schema, including the two usage tables
and their triggers, or the storage settings are missing. When it cannot read a
limit it answers 500 and writes the entitlement's key and the kind of failure
to standard error.

The preview worker needs a dedicated, unprivileged login on this development
database. Grant `USAGE` on the schema and the specific table and column grants
in [the fixture](examples/fixture.rs). Set the worker grant to one organization,
owner and project. The worker must recheck `authorized_jobs` when claiming
work and before requesting deployment. Database row security relies on the
trusted service setting the organization inside each transaction. Never issue
an application or worker database credential to project code or a client.

## One local origin for the Mac

The example [Caddyfile](Caddyfile) listens only at
`http://127.0.0.1:8083`. Run the development Hub and the companion on the
same Mac with the same dedicated local Hub database. Keep the storage
service on port 8082 private to the companion and worker.

1. With the companion running on port 8081, start the ordinary Hub in
   a separate terminal with its own local environment. From the repo root run

   ```sh
   B4HUB_PUBLIC_URL=http://127.0.0.1:8083 cargo +1.93.1 run --locked \
     --manifest-path Hub/Cargo.toml -p b4hub -- serve --bind 127.0.0.1:8080
   ```

2. Run Caddy 2 in another terminal. These commands use the local example
   and leave any existing Caddy configuration files alone.

   ```sh
   caddy validate --config Preview/hub/Caddyfile --adapter caddyfile
   caddy run --config Preview/hub/Caddyfile --adapter caddyfile
   ```

3. Use a signed-out development Mac profile with synthetic history.
   Joining a Hub starts syncing that profile's history. Check Hub readiness,
   then enter the local Hub's one-time enrollment code at the hidden prompt.

   ```sh
   curl --noproxy '*' -fsS http://127.0.0.1:8083/readyz
   .build/debug/agent-workspace hub join http://127.0.0.1:8083
   .build/debug/agent-workspace hub status
   ```

Use the bare origin without a path. The Mac lists backups at
`/v1/projects/backups` and uses `/v1/projects/{id}/` for each project's
[operations](API.md). Caddy forwards both paths, authorization and
`B4-Protocol` to port 8081 without redirects or prefix stripping. It caps
project requests at 15 MiB. The companion also enforces 2 MiB for plan,
pause, release and claim. Other paths go to the Hub on port 8080, including enrollment,
readiness and the WebSocket upgrade at
`ws://127.0.0.1:8083/v1/devices/self/link`. The proxy has no route to
storage. Keep access and body logging disabled.

## Local tests

Use synthetic data only. PostgreSQL created by the test helper trusts loopback
connections. Share one cluster only within the same checkout, avoid concurrent
runs of the same test suite, and stop the cluster when finished.

```sh
./Scripts/fetch-postgres.sh
export CARGO_TARGET_DIR="$PWD/Hub/target"
source <(./Hub/scripts/test-db.sh)
cargo +1.93.1 fmt --manifest-path Preview/hub/Cargo.toml -- --check
cargo +1.93.1 clippy --manifest-path Preview/hub/Cargo.toml --all-targets --locked -- -D warnings
cargo +1.93.1 test --manifest-path Preview/hub/Cargo.toml --locked
./Hub/scripts/test-db.sh --stop
```

### Disposable end-to-end fixture

This helper uses a fresh database in the local test cluster, migrates the
Hub, applies the project schema and creates a worker role. It enrolls two
synthetic Macs for one owner so the second Mac can read the first Mac's
history, download a copy and separately claim a released project. It serves
only the project routes.
It expects the separately started storage service on IPv4 loopback.
Set the storage URL to http://127.0.0.1 with that service's port, set
the storage token and the optional restore token, and use a fresh private
directory for each run.

```sh
export CARGO_TARGET_DIR="$PWD/Hub/target"
cargo +1.93.1 build --manifest-path Preview/hub/Cargo.toml --locked --example fixture
source <(./Hub/scripts/test-db.sh)
export TEST_DIRECTORY="$(mktemp -d)"
export B4HUB_PROJECT_PORT=0
"$CARGO_TARGET_DIR/debug/examples/fixture"
```

The fixture writes `$TEST_DIRECTORY/fixture.json` with mode 0600 once ready.
Fields are `org`, `owner`, `device`, `token`, `readerDevice`, `readerToken`,
`workerUrl` and `hubUrl`.
Keep these values private. The file contains short-lived **test setup**
information, including active Mac credentials for the lifetime of the
fixture. Interrupt the helper with Ctrl-C or send SIGTERM and wait for exit.
It removes the file and drops its database and role. After all tests,
run `./Hub/scripts/test-db.sh --stop`.

## Limits and cleanup

Suspending the user or organization blocks project reads and commits,
phone status and new deployments. After resumption a valid session
works again. Closing an offer and draining known provider targets remain
possible during suspension. Deleting the account invalidates the session.

Hub migration 0027 meters the synchronized Hub tables in `user_usage`.
The `storage.retainedBytes` entitlement governs Mac pushes to those tables.
Migration 0028 limits transcript history served from Hub. Neither meter
counts project object storage or applies to the project revision API.
Project usage and provider reservations have independent limits.

Two Hub entitlements limit each owner. `projects.count` is the number of
project heads and falls back to 32. `projects.retainedBytes` is the unique
retained source and falls back to 134217728 bytes (128 MiB). An operator sets
either for a user, an organization or the whole Hub with the
[`b4hub entitlements` commands](../../Infra/README.md#14-entitlements-usage-the-storage-ceiling-and-the-recent-window),
and the companion reads them on each request.
[Account usage](API.md#read-account-usage) explains the counts and error
response. Raising `projects.retainedBytes` does not raise the separate
128 MiB archive limit in [the beta backup](../hosted/BACKUP.md).

A project lock serializes changes to one writer. A second
transaction-scoped lock covers the owner's final quota check across all
projects. The limits apply to accepted backups. Interrupted transfers can
leave unreferenced objects and versioned storage requires separate monitoring.

The [beta consent flow](API.md#accept-a-private-project-preview) binds each
approved project to a specific writer, reviewed tree and window. Operator
instructions are in [the integration guide](../hosted/INTEGRATION.md).
The application role can read the job summary without reading provider
receipts. For operational checks, use the scoped database owner session with
the correct `b4hub.org_id` and filter to the reviewed owner.

```sql
SELECT state, count(*) AS jobs, count(*) FILTER (WHERE pending) AS outstanding
FROM b4projects.job_status
WHERE owner_id=:'owner'::uuid
GROUP BY state;
```

### Stored totals and the recount

`b4projects.objects` holds one row for each distinct object in a project, and
`b4projects.usage` holds each owner's project count and retained bytes.
Triggers keep both when a project or revision is added, or a project is
deleted, including by an operator's own SQL and by a cascade from a deleted
device or account. An owner left with no project and no bytes loses the row, so
none outlives its account. A total that drifted low stops at zero instead of
making a deletion fail. The application role can only read the two tables.
`b4hub accounts show` prints the totals.

The triggers do not see a revision edited or deleted by hand, or a statement
run with triggers disabled. After one of those, or whenever a total looks
wrong, recount. **Nothing schedules a recount**, and the Hub's daily recount
does not cover projects. Run it as the schema owner, one organization at a
time. `b4hub accounts show` prints the organization's ID.

```sh
psql -X -v ON_ERROR_STOP=1 -v org="$org" <<'SQL'
BEGIN;
SELECT set_config('b4hub.org_id', :'org', true);
SELECT b4projects.recount_usage();
COMMIT;
SQL
```

It rebuilds that organization's rows from its projects and revisions and
returns how many owners' totals changed. Without an organization set it
fails. It is safe while the companion runs, but it locks each owner in turn
and holds every lock until the transaction ends, so that organization's
saves, pauses and handoffs wait meanwhile. Commit promptly and choose a quiet
moment. The time on a large organization has not been measured. If it
deadlocks with another operator statement or a user's account deletion,
PostgreSQL ends one of the two. If that was the recount, nothing changed, so
run it again. These `psql` commands have not been run as written. The tests
call the same function from Rust.

### Deletion and retention

Project revision metadata and receipts live outside the ordinary Hub change
feed. Revoking a lost Mac preserves backups for the owner's other Macs.
Deleting the bound device row, including through account deletion,
removes that project's source metadata and prevents further downloads.
The job ledger keeps detached provider attempts that may need cleanup,
including rollback attempts. The beta keeps retired targets too, so the
operator can finish trace cleanup. Detached jobs have a null
`source_generation`, cannot authorize a build and reserve the project UUID.
Keep their grant files and receipts until explicit drain and independent
inventory checks confirm cleanup. An operator must handle final purging
under the retention policy. A release keeps the old
binding for deletion until a claim moves it. Recover the project before
deleting a revoked Mac's row. Before discarding a pilot,
stop writers and workers, reconcile and remove outstanding preview servers
and tracing resources, and clear all versions of that project's objects
under the chosen retention policy.
Production rollout still needs scoped object retention and deletion,
a physical storage and version budget, and hosted restore and handoff drills.
