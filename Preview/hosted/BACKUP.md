# Verify a private beta backup on the operator’s Mac

Use this procedure for the single-organization **self-service-v1** drill.
Use synthetic data and a trusted single-user Mac. The dump includes Hub
account and device records. The temporary server trusts loopback connections
from any local user. Keep the Mac under operator control until cleanup ends.

## Prepare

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
python3 -B -m unittest discover -s Preview/hosted -p test_beta_backup.py -v
```

The offline suite uses simulated S3 and disposable local databases. Check
that the database tests ran. They skip when the client directory is unset.

## Back up, then restore locally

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
   version, byte length and digest. Another backup replaces the local
   receipt. Preserve a private copy first if you need the earlier version.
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
   unchanged.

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
