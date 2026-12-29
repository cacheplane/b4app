# Recover a private project after storage loss

Use this procedure for the disposable local stack. The operator controls a
source bucket, a separate recovery bucket, an independent copy of each
receipt and a PostgreSQL role with access to the project tables. Neither
the worker nor the companion needs vault access. The local emulator checks
configuration and data flow. It cannot establish real IAM isolation, physical
redundancy or protection against loss of the emulator itself.

## Prepare a checkpoint

Follow [local setup](README.md#start-the-local-services) first. Keep both
buckets private. Keep the recovery database credentials out of every other
service, shell argument and source tree. Use a dedicated database on
127.0.0.1 with a name starting with `b4`. Set `B4_RECOVERY_DB`,
`B4_RECOVERY_PORT`, `B4_RECOVERY_USER` and, if needed,
`B4_RECOVERY_PASSWORD` in the recovery process only. The role needs to read
the four project tables in the requested organization. Recovery additionally
requires insert privileges, access to the matching Hub device row and the
ability to take a key-share lock on it.

Set `org`, `owner` and `project_id` to the three exact lowercase UUIDs
from the project grant. Use a new receipt path outside all synced folders.
The receipt pins a specific private vault version and its SHA-256. Protect
it independently of both buckets. Only trust receipts from this operator.

```sh
umask 077
node Preview/local-services.mjs audit
( set -C
  node Preview/local-services.mjs snapshot "$org" "$owner" "$project_id" > "$receipt"
)
node Preview/local-services.mjs verify "$org" "$owner" "$project_id" < "$receipt"
```

The snapshot reads the binding, revisions, receipts and jobs in one
repeatable-read transaction. It copies each distinct file with its source
version and checks its bytes. The backup contains source and deployment
metadata. Treat it as confidential. One checkpoint can hold 10,000 rows
per table, under 16 MiB of metadata, up to 32 MiB of distinct source and
a 64 MiB encoded archive. Split operational scope by project. An oversized
project needs a different backup procedure before relying on recovery.

## Recover an absent project

1. Stop the companion and every worker for the project. Reconcile provider
   inventory, remove outstanding previews and retire old grants. A snapshot
   cannot account for money spent or resources created after its timestamp.
2. Recover the Hub identities and database schema first. Check the owner's
   identity and bound device. Never undo an account deletion. This utility
   refuses an existing project or a missing account/device binding.
3. Verify the checkpoint and run the command below. It writes only absent
   objects, checks existing contents and publishes all project rows together.
   A failure before the database commit can leave unreferenced file objects.
   Inspect the result before any retry.

```sh
node Preview/local-services.mjs recover "$org" "$owner" "$project_id" < "$receipt"
```

4. Restart the companion only. Compare the history, oldest and latest saved
   files, receipt IDs, rollback attempts and reservations against the trusted
   record. Recovery advances the head once, releases the writer, disables
   previews and prevents queued builds from restarting. Reconcile uncertain
   operations with the original receipts before re-enabling work.
5. [Claim the project](README.md#move-a-project-to-another-mac) from a verified
   copy. Review server inventory and remaining spend before granting any
   new preview permission.

## Retention and monitoring

Keep independent recovery copies for at least 30 days. Use one retention
operator per project and stop concurrent vault maintenance. After verifying a
newer checkpoint, supply a protected JSON object with `old` and `keep`
receipt objects on stdin to the command below. It requires the same project,
a newer snapshot with the prior revisions and deployment evidence, and the
minimum age. It deletes only the specified vault version. Source history and
the retained recovery version stay in place.

```sh
node Preview/local-services.mjs expire "$org" "$owner" "$project_id" < "$retention_pair"
```

Do not configure a blanket age rule for live content-addressed files.
Investigate rising storage `refused` or `busy` counts and failed audits.
Run the [rehearsal](README.md#rehearse-without-a-provider) after changing
the schema, storage settings or worker ledger. Hosted activation requires
separate approval, independent failure domains, isolation checks, an account
deletion policy for retained data, monitoring and an offline restore drill.
