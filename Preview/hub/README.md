# Project sync companion

An opt-in Rust service for the local Hub. It authenticates existing Hub Mac
registrations and commits immutable project revisions to an isolated schema.
The service has no LangSmith credentials or AWS credentials. The Swift client
uses the [authenticated project routes](API.md). The preview worker consumes the
transactional queue through a separate database role.

## Run against a dedicated development Hub

Use a local database with the Hub migrations through 0026 or later. Apply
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

**Upgrading a previous local pilot.** If this database already has the
original project schema without `projects.writer_generation`, stop every
companion instance and worker, back up the database, then run the one-time
[writer upgrade](upgrade-writer.sql) as its owner instead of installing
`schema.sql`. A fresh install includes these changes.

```sh
psql -X -v ON_ERROR_STOP=1 -f Preview/hub/upgrade-writer.sql
```

Run only the updated companion after upgrading. Existing projects keep
their writers, revisions, receipts and pending work. Older Macs can keep
saving until the first [writer handoff](API.md#move-the-writer). After a
claim, every save and pause must carry the new writer generation. Downgrading
to the old companion could bypass that check.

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

The companion refuses to start if the schema or storage settings are missing.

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

## Limits

Project revision metadata and receipts live outside the ordinary Hub change
feed. Revoking a lost Mac preserves backups for the owner's other Macs.
Deleting the bound device row, including through account deletion,
removes that project's metadata and prevents further downloads. Versioned
objects and external LangSmith resources remain. A release keeps the old
binding for deletion until a claim moves it. Recover the project before
deleting a revoked Mac's row. Before discarding a pilot,
stop writers and workers, reconcile and remove outstanding preview servers
and tracing resources, and clear all versions of that project's objects
under the chosen retention policy.
Production rollout still needs scoped object retention and deletion,
quota enforcement across requests and hosted restore and handoff drills.
