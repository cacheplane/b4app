# Monitor the existing beta and verify recovery

## Check the existing Hub

Run from the app repository root using Python 3.11+ with boto3, a signed-in
`b4hub-test` profile and no `AWS_*` environment overrides. The operator
checks the test account in Ohio before inspecting the service. Neither
command provisions resources or stores credentials.

```bash
python3 -B Preview/hosted/beta_ops.py hub
python3 -B Preview/hosted/beta_ops.py hub --watch
```

The first command prints a JSON report and exits 1 for any alert. The
second repeats every 15 minutes, rings the terminal bell on trouble and
runs until interrupted. Both check the existing `b4hub-test-hub` ECS
service, HTTPS readiness and the [Hub recovery gate](../../Infra/scripts/hub_recovery.py).
Use an attended terminal or have an existing scheduler alert on a failed
or missing check. A sleeping or disconnected Mac cannot send alerts.
These commands leave the existing CloudWatch and SNS configuration alone.

When supervising a specific private preview window, pass its absolute,
owner-only directory outside the checkout. This switches the interval to
one minute and checks cleanup deadlines even if AWS access is interrupted.

```bash
python3 -B Preview/hosted/beta_ops.py hub --window "$window" --watch
```

Keep the original `grant.json`. Refresh the worker's private `receipts.json`
export in that directory when a reservation changes. Each lease can end
before the overall grant. This monitor can only see the exported leases.
On `cleanup`, pause new work and drain the worker. Verify the provider
inventory independently. Save the actual successful drain summary as
`drained` alongside the final matching receipt export. The monitor requires
zero outstanding and unconfirmed operations, every recorded preview
removed and no pending key removal. Never synthesize a successful receipt
or remove the existing Hub for cleanup.

| Alert | Response |
| --- | --- |
| `inventory` | Check profile, account, region and read permissions. Missing evidence leaves the check unresolved. |
| `service` or `readiness` | Hold invitations. Check running tasks, deployment status, migrations and maintenance using [runbook 9](../../Infra/README.md#9-incident-basics). |
| `hubBackup` | Check the scheduled day in the report using `python3 -B Infra/scripts/hub_recovery.py test "$day"` with the verified test profile. Review the scheduled job, retained point and RDS restore window. Follow [runbook 8](../../Infra/README.md#8-restore-drill-monthly). |

The daily job is scheduled for 06:00 UTC. At 18:00 UTC the previous day’s
scheduled point reaches the 36-hour gate, so today's point becomes required.
The gate verifies the exact scheduled job, encrypted snapshot, source
database identity, 35-day vault retention, seven-day automated retention
and a restore window current within 15 minutes. An on-demand snapshot
cannot clear a missed scheduled job. Keep the monthly restore exercise
separate. A green check proves metadata and readiness only. The test Hub
has no cross-region copy. The project storage plan requires its own
backup, retention and deletion review before enabling real project data.

## Disposable single-organization recovery drill

Use this procedure for the single-organization **self-service-v1** drill.
The two hosted launchers refuse to start while the test Hub or another
preview is present. Never remove an existing beta to run this drill.
Use synthetic data and a trusted single-user Mac. The dump includes Hub
account and device records. The temporary server trusts loopback connections
from any local user. Keep the Mac under operator control until cleanup ends.

### Prepare

Use the app repository root and the private absolute `run` path from the
beta setup. Keep the SSH pin, operator records and original CA file intact.
Use Python 3.11 or newer with boto3, the dedicated test profile, and the
same authenticated setup as `beta.py`. Clear AWS environment overrides.

Set `B4_BETA_PG_BIN` to the **absolute** bin directory containing PostgreSQL
17 `psql`, `pg_dump` and `pg_restore`. The packaged app’s server has no
client tools. A Mac with Homebrew libpq@17 already installed can run

```sh
export B4_BETA_PG_BIN="$(brew --prefix libpq@17)/bin"
"$B4_BETA_PG_BIN/pg_dump" --version
./Scripts/fetch-postgres.sh
python3 -B -m unittest discover -s Preview/hosted -p 'test_beta_*.py' -v
```

The offline suite uses simulated S3 and disposable local databases. Check
that the database tests ran. They skip when the client directory is unset.

### Watch the trial

In a separate terminal, choose the approved maximum backup age in minutes,
shorter than the 120-minute working window. This example checks a 30-minute
interval once a minute.

```sh
python3 -B Preview/hosted/beta_ops.py trial "$run" --max-age-minutes 30 --watch
```

The first deadline runs from stack creation. Each later deadline runs from
the start of the latest snapshot. On `backupDue`, take another backup while
the window allows. On `vault`, check the exact private version, encryption
and length. On `restoreDue`, verify the latest pin and confirm there was
source to recover. Refresh the operator's `receipts` after each provider
transition. The monitor reads those local receipts and the grant expiry.
It cannot observe a lease missing from an old receipt. On `cleanup`, follow
[drain and destroy](BETA.md#drain-and-destroy) and verify empty inventory.
On `teardown`, stop the trial. Keep all evidence until the independent audit
passes. The monitor never submits work, renews a lease or deletes anything.

### Back up, then restore locally

Run after a project save, within the trial time limit and before destroying
the stack. Keep the original operator terminal available for cleanup.

```sh
umask 077
python3 -B Preview/hosted/beta.py "$run" backup
python3 -B Preview/hosted/beta_backup.py "$run" restore
```

1. **Backup** opens a tunnel to the beta database with hostname and CA
   verification. One exported snapshot covers both the SQL dump and
   the row inventory for `public` and `b4projects`. A second organization
   stops the operation. The table owner reads under the single organization’s
   row policies. Each revision’s tree hash is checked before fetching the
   source objects its manifest references. Repeated references share one
   copy per project and digest.
2. The operator writes one encrypted, versioned archive to the separate
   vault and reads it back by its version ID. Retain `$run/backup.json`
   privately, separately from the vault. It pins the stack name, key,
   version, byte length, capture time and digest. A new backup retains its
   own private pin under `$run/receipts/` and atomically updates the latest
   receipt. These files are separate from the provider's `receipts.json`.
   The beta limit is 8,192 distinct source objects and 128 MiB per archive.
3. **Restore** checks the active stack and reads only the pinned vault
   version. It verifies the digest before invoking PostgreSQL. It starts
   a new local cluster under a private temporary directory, restores a
   fresh database without replaying roles or privileges and compares every
   table’s row count and digest. It also rechecks the trees and writes
   each source object under its validated digest key, then reads it back.
   It never contacts the source bucket, attaches a Hub or starts a worker.
4. Require **Verified restore and removed the local copies** with table and
   object counts. For a trial with source, confirm both counts are positive.
   The command stops the cluster and removes the temporary data on success
   and ordinary failures. The live service and its project contents stay
   unchanged. Only after cleanup does the command write `recovery.json`
   with the matching archive digest, finish time, counts, source and elapsed
   milliseconds. An older report cannot verify a newer archive.

### Rehearse loss of access to the region

Use this optional drill only with approval to retain an encrypted copy
of the synthetic data outside the stack. Choose the retention period,
custodian and deletion procedure before export. Keep the private receipt
and decryption capability separate from the ciphertext. Never redirect
the archive to a file or terminal. The export command requires a pipe,
reads the pinned version and verifies the digest before streaming bytes.

For example, with an approved local installation of `age`, a trusted
recipient public key in `recipient`, and a new absolute file path on
independent private storage in `archive`, run in Bash while the stack
is available. Keep shell tracing off.

```bash
set -o pipefail -o noclobber
umask 077
python3 -B Preview/hosted/beta_backup.py "$run" export |
  age -r "$recipient" > "$archive"
```

On a trusted offline Mac with the same PostgreSQL tools and the local
test server already prepared, place the original `backup.json` alone
in a private directory named by `pins`. Use the approved identity file
path in `identity`. The offline command reads from stdin and never opens a
cloud session or consults the source database. A truncated, extended or
modified archive fails digest or length verification.

```bash
set -o pipefail
umask 077
age -d -i "$identity" "$archive" |
  python3 -B Preview/hosted/beta_backup.py "$pins" offline
```

Require a successful pipeline, positive counts and `source` equal to
`offline` in the new report. Record the elapsed time and the disposition
of the encrypted copy under the approved policy. The program never
deletes external archives or private pins. This is a local loss-of-access
rehearsal. A regional failover and service cutover still need a live drill.

## Failure and scope

Do not edit a receipt, skip a verification or select the latest object
instead. Check the run, client version, stack identity, vault access and
available time. Restore can be repeated with the original receipt. After
a forced termination, check for a leftover private `/private/tmp/b4verify-*`
directory from **this run**. Identify the exact directory and its recorded
port before running `TMPDIR="$verified_directory" ./Hub/scripts/test-db.sh --stop`.
Confirm the server stopped before removing that directory. Complete the
usual provider and stack cleanup even if a verification fails.

This verifies a logical recovery on an independent Mac. The vault remains
in the test account and region, separate from the application and worker
roles. The stack teardown removes its buckets and versions. This drill
does not measure regional failover, service cutover or long-term retention.
