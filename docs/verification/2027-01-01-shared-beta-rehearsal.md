## 2027-01-01: Prepare a general project on the shared beta

[Decision D-435](../decisions/D-435-shared-beta-rehearsal.md) ·
[Runbook](../../Preview/hosted/INTEGRATION.md) ·
[Mac rehearsal](../../Preview/hosted/MAC.md#rehearse-project-approval-offline)

### Local images

Built the ARM64 projects web task, worker runtime and offline builder
locally with the locked Release Team dependencies. The web image launched
Caddy as UID 10001. Its beta marker returned the expected text and a
request for the core Hub readiness route returned 404. The runtime loaded
the supervisor and refused missing configuration. These probes used
Docker with networking disabled and no provider access.

The isolated builder compiled a private synthetic copy with a renamed
nested route and then compiled an edit to that route. Both sealed packs
had three graphs and the same recipe. Source and stage digests changed.
Prepared a separate unchanged Review Team folder and pack v2 report.
The policy recognized the three entries including the nested
`ops/review_queue` agent. No image was pushed and no pack was submitted.

### Access and recovery

- Four disabled templates passed CloudFormation lint for Ohio against
  synthetic inventory. Local change-set comparisons rejected wrong
  identities, an existing stack, partial results, altered parameters,
  removals and replacements.
- The PostgreSQL rehearsal used a private Unix socket, 29 Hub migrations,
  both project migrations, server 17.11 and psql 17.12. A temporary SCRAM
  login was limited to one project. The tests rejected extra public
  privileges, a busy ledger, pending receipts and a surviving session.
  The client exercised its password prompts. The fixture simulated the
  host, TCP port and TLS checks.
- With simulated versioned storage, two snapshots restored five unique
  objects. Cleanup removed 12 simulated versions and six delete markers.
  A failed restore or changed inventory blocked cleanup.
- The credential tests used synthetic files and simulated catalog responses.
  Local selection reads a single protected file. Staging is a separate
  operation requiring a matching workspace and empty inventories.
- The Python suite passed 98 tests with the local database enabled.
  The default Node 24 suite passed 117 tests with six opt-in skips.
- The disposable PostgreSQL run passed 55 Rust tests and 15 supervisor
  tests. Its only skip was the separate Mac test exercised below.
  This included independent project recovery, rollback, expiry, spend
  accounting and cleanup. The local test cluster was stopped.

### Mac, Hub and worker

Built the Apple silicon hosted app and helper in Release-Local. Their
ad hoc signatures verified. The app used `com.cacheplane.b4app.hosted`
and the fixed `https://hub.test.b4.run` origin. The starter archive
passed its integrity check. No installation or Apple submission ran.

Both loopback runs passed. The fixture builder took 72 seconds. The
network-disabled Docker run took 190 seconds and compiled the independent
operator report and both worker revisions. It exercised the Swift watcher,
Rust project service, PostgreSQL and supervisor on one Mac. Two registrations
used synthetic identities. The HTTPS marker, owner confirmations, object
store and provider were simulated.

The first backup already differed from the starter. A declined offer sent
zero consent requests. Accepting sent one. Generation 2 became ready, an
edit to the Hello entry produced generation 3 and the second registration
restored generation 1. The phone status client saw the ready revision and
the pause at generation 4. Drain removed two simulated servers and six
trace projects. The legacy test refused the shared address before enrollment.

The initial run spent its startup allowance planning Swift packages.
The final test uses Xcode's SwiftPM testing helper with the prebuilt test
bundle. A missing prerequisite now fails an explicitly requested run.

### Still to verify

Recheck billing and the exact US workspace before activation. Confirm
the actual IAM permissions, original template, change set, Fargate
forwarding, TLS and private object recovery. Verify installation, real
Mac authentication, replacement, retirement and billing during the
attended window. The selected local credential passed the offline syntax
check. No credential was staged, transferred or tested with a provider.
No live resources or production changes were made.
