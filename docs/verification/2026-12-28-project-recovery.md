## 2026-12-28: Recover an older B4 project on a second Mac session

The [operator guide](../../Preview/README.md#recover-a-saved-project) describes
the user flow. [D-398](../decisions/D-398-project-recovery.md) defines the
separation between source recovery, writer authority and deployment.

### Disposable service rehearsal

Ran [rehearse.py](../../Preview/test/rehearse.py) with two synthetic Mac
registrations for the same owner, separate local journals, a loopback
PostgreSQL test cluster, the project companion, a versioned Moto S3 bucket,
Node 24.20 and the approved Docker image for Release Team.

1. The first session backed up the 11-file example with previews disabled.
   Editing Release Notes and approving previews queued generation 2.
2. Stopped the original watcher and removed the temporary source copy.
   The second session had no local entry, cache or original folder. It
   found the project through the account list and paged through history.
3. Approved a new folder using the test approval hook. Recovery verified
   all 11 file contents and matched generation 1's source tree
   `b48f73e0e181bcc2ec4961b79753b50c2ca4a7d25b40cd7a16068f5fe23e74b4`.
   Generation 2 remained the head and its single preview stayed queued.
   No watcher was created for the copy.
4. The local worker then rebuilt the edit and a replacement in isolated
   containers. A simulated provider exercised lost observation, receipt
   recovery, replacement and removal. The restore itself invoked no worker.

### Additional checks

- Rust 1.93.1 formatting and Clippy passed. Three unit tests and 16
  integration tests covered account boundaries, pagination, revoked writers,
  revoked readers, paused saves, missing objects and invalid digests.
- The Node suite passed 42 default checks. Its two opt-in paths ran
  separately through the Docker suite and the rehearsal. Credential tests
  used synthetic keys and provider responses. A rotation while persisting
  intent stopped create, publish and delete before dispatch.
- Strict formatting passed. The focused Swift run passed 383 tests across
  38 suites with five opt-in checks skipped. The separate rehearsal ran
  the restore acceptance test. Coverage includes the command and transport paths, restore consent,
  account changes, lost access during staging, path collisions, file
  replacement and verification. A loopback HTTP peer confirmed a redirect
  never received the authenticated download. Network volume flags were
  simulated.

This was a local test on one Mac with two device sessions. Signed approval
prompts, physical device handoff, remote storage, hosted rollout, live key
rotation and real provider billing were outside this rehearsal.
