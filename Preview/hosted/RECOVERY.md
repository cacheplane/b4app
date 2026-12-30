# Hosted recovery and account erasure drill

**Run once on a disposable, synthetic pilot.** This command deliberately
removes the project, restores it, then permanently erases its account,
source versions and both checkpoints. Use a separate pilot for manual Mac
enrollment or any other data. The [local procedure](../RECOVERY.md) remains
separate.

## Before the drill

1. Complete the two-session Mac acceptance run through generation 2.
   Keep only the two original synthetic Mac registrations. Do not issue
   additional enrollment codes on this instance.
2. Complete the [provider exercise](PROVIDER.md) on the same project.
   Record whether the transport was simulated or live. Confirm that the
   worker removed both primary deployments and the rollback and checked
   tracing inventory. The private cleanup receipt must match the grant and
   project. An uncertain or failed operation needs reconciliation first.
3. Run the Mac transfer test after cleanup. It must pause, release, claim,
   save generation 8 and stop at generation 9. Stop all writers and workers.
   Keep the companion, storage service and database running.
4. Within an hour of cleanup, use the pilot operator environment. Set
   `run_dir` to the original private run directory and run from the
   repository root.

```sh
python3 Preview/hosted/pilot.py "$run_dir" recover
```

The command takes no provider key, database URL or archive input. The
administrative container checks its private files under `/pilot`, the
disposable database and port marker on loopback port 54512, and its EC2
account, region and role through IMDSv2. Every S3 request targets the
expected owner in the isolated test account. The only eligible buckets are
`b4-preview-<12 lowercase hex digits>-data` and the corresponding `-vault`
in `us-east-2`. Both require versioning and all four public access blocks.

## What success means

- The operator takes the project writer and worker locks. It verifies the
  settled deployment receipts, reads all five saved revisions through the
  companion and checks the exact source inventory. Unexpected versions,
  delete markers or truncated listings stop the drill.
- The [checkpoint code](../recovery.mjs) saves all four project tables and
  distinct, digest-checked file contents. The drill verifies the pinned
  version, tests refusal to overwrite the project, deletes its metadata and
  source versions, then checks that a wrong archive digest is refused.
- The first restore is interrupted before the SQL commit. All project tables
  must remain empty. A retry must reuse the uploaded versions, reproduce
  the complete saved history and deployment evidence, and advance once to
  generation 10 with the writer released and previews disabled.
- Routine expiration must refuse a checkpoint younger than 30 days even
  with a verified successor. Explicit erasure of this synthetic account
  takes precedence over that retention window. Removing the two registrations
  must cascade through the project tables. Both sessions must receive HTTP
  401 and a valid archive must fail to restore the deleted account.
- The drill removes only the pinned versions, checks both project prefixes
  again and reports aggregate counts. Expect five saved revisions, three
  removed deployment receipts and zero remaining versions in those prefixes.
  A simulated provider run gives no evidence of live provider removal.

## Failure and teardown

A failed check can leave a checkpoint, unreferenced objects or an incomplete
cleanup. Stop further writes. Check the failure line, database state and both
version inventories. Never widen the prefix, bypass the cleanup receipt or
retry an uncertain provider mutation. Resolve provider inventory while the
original grant, ledger and credentials are still available. Track the host
shutdown deadline throughout.

After verification, close the tunnel and destroy the dedicated stack with
the pilot operator. Confirm stack deletion and remove local session material.
The drill alone leaves the host, staging artifact and stack in place.

This is a project recovery exercise on one disposable host. The source and
vault share a region, test account and administrative role. The checkpoint
receipts live only in the drill process. This exercise cannot demonstrate
recovery after host or region loss, independent backup access controls,
long-term retention, physical media erasure or a production account deletion
workflow. Do not rely on it to protect real customer data.

## Offline checks

```sh
node --test Preview/test/hosted-recovery.test.mjs Preview/test/recovery.test.mjs
```

These tests use synthetic metadata, object listings and database responses.
They cover scope checks, interrupted deployment receipts, rollback of failed
erasure, archive integrity and the 30-day retention boundary. They do not
connect to EC2, S3 or a provider.
