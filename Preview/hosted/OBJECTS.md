# Rehearse project object recovery on the existing beta

Run from the repository root with Python 3.11 or later. The commands use
a fixed synthetic project, two in-memory buckets and a fresh private
temporary directory. They accept no operator data or credentials and
make no network calls.

```sh
python3 -B Preview/hosted/infra/recovery.py
python3 -B -m unittest discover -s Preview/hosted/infra -p 'test_recovery*.py' -v
```

Require exit code zero, `mode` equal to `offline-simulation`, two revisions,
five restored objects, twelve removed object versions, six removed
delete markers and zero remaining versions. Three objects occur in both
revisions. The extra versions and markers are deliberate test fixtures.

1. The [rehearsal](infra/recovery.py) checks both
   [project tree digests](../hub/API.md#inventory-and-limits). It derives
   each key from the organization, owner, project and content digest.
   It checks every distinct object's size and SHA-256 before appending a
   ZIP to the simulated vault. It pins the key, version, length and SHA-256
   separately in memory and reads back that version.
2. With both buckets hidden behind delete markers, restore receives only
   the reviewed inventory, vault and pin. It checks the exact archive,
   manifest, member names, lengths and content. It creates files exclusively
   by digest, reads them back, verifies them and removes the directory
   before reporting success. No project code runs.
3. A separate simulated cleanup checks both complete inventories, restores
   the pinned copy and rechecks the plan before removing any version.
   Unknown keys, missing version IDs, incomplete uploads, inventory changes
   or a failed restore block removal. The program discards all simulated
   state on exit. It issues no cloud deletion commands.

## Review before an approved live trial

**Live recovery and deletion remain unverified.** Agree on the recovery
owner, backup interval, maximum loss, retention deadline, deletion authority
and evidence custodian before saving data. Include all copies in that
decision. A closed preview window alone does not authorize erasure.

- Verify the existing [Hub recovery gate](BACKUP.md#check-the-existing-hub)
  separately. Never run a single-tenant dump or a throwaway stack teardown
  against the shared Hub. An RDS restore needs matching project objects.
  Keep any database recovery isolated, with sessions, writers, grants and
  deployments disabled.
- Record the exact test account, Ohio region, storage stack ID, two bucket
  names and synthetic organization, owner and project IDs. Verify stack
  ownership, TLS, bucket owner on each request, versioning, encryption and
  all four public access blocks. Refuse any other environment or tenant.
- Obtain an independently reviewed manifest of every saved generation and
  its tree digest for that project at a known recovery point. Freeze writes
  while reconciling the inventory. Keep the manifest and each archive pin
  private, apart from the vault. The rehearsal supplies its own manifest.
  A live manifest reader, pin custody and live restore still need review.
- The [storage template](infra/storage.py) leaves both operator policies
  unattached. Review effective permissions and restrict each session to
  its project. `BackupPolicy` can read known current data keys with
  `s3:GetObject`, append `beta/<org>/<owner>/<project>/<digest>.zip` with
  `AES256` and `If-None-Match: *`, and verify the returned version.
  `RestorePolicy` reads only vault metadata and pinned archives with
  `s3:GetObjectVersion`. Neither grants listing or deletion. Keep web and
  worker identities out of the vault. Require an independent restore from
  the pin with data-bucket access denied. The two buckets share an account
  and region. Regional loss and physical media erasure are outside this test.

## Permanent removal review

Both buckets and both bucket policies have `Retain` on stack deletion and
replacement. There is no automatic expiry. Treat this as a plan for a
separately authorized custodian. Preserve the shared Hub, database,
backups, listener and unrelated resources throughout.

1. Follow [closure and drain](INTEGRATION.md#activation-gates-for-a-later-approved-window).
   Reconcile provider receipts, stop writers and backup jobs and confirm
   no live grant or worker remains. Record the independent restore result,
   retention decision and explicit erasure approval.
2. Review temporary access to `s3:ListBucketVersions` and
   `s3:ListBucketMultipartUploads` on exactly the two trial buckets.
   Inventory **every page** of versions, delete markers and incomplete
   uploads. Require complete continuation markers. Compare all keys with
   the project manifest and approved vault pins. Stop on an unknown key,
   missing version, truncated inventory, hold or unresolved upload. Review
   any `s3:AbortMultipartUpload` separately and inventory again.
3. Review `s3:DeleteObjectVersion` only for the approved object keys and
   exact version IDs. Recheck both inventories against the reviewed plan
   immediately before removal. Remove historical content before markers.
   An unversioned delete can merely hide the bytes. Stop on any error,
   including individual errors in a successful batch response. Preserve
   the outstanding inventory for reconciliation.
4. Independently repeat both full listings. Require zero versions, markers
   and pending uploads in each bucket. Record counts and time, revoke
   temporary access and account for any operator copies. Keep retained
   buckets protected until their disposition is approved. Removing empty
   buckets and their policies requires its own ownership and permissions
   review. Track any metadata that remains in the shared Hub and its
   backups under the agreed retention policy.
