## 2026-12-29: Isolated hosted project drill

[Operator procedure](../../Preview/hosted/README.md) ·
[Decision D-408](../decisions/D-408-isolated-hosted-beta.md)

The operator estimated less than $1 for a four-hour window before
provisioning. The test account hosted one Ohio Linux instance in a new
network. No inbound group rule, shared Hub deployment, DNS change,
shared database migration or production provider target was required.

| Boundary | Evidence |
| --- | --- |
| Provisioning | CloudFormation created the dedicated VPC, HTTPS egress, test role, instance profile, encrypted root disk, private versioned source, vault and staging buckets, and an instance alarm. EC2 reported metadata tokens required. |
| Startup | The new PostgreSQL cluster ran Hub migrations and the project schema. The authenticated tunnel reached the proxy and the active protocol 2 Hub. Readiness reported migrations current, healthy instances and relay. Anonymous project status returned 401. |
| Local app | Both Mac targets built. The app and nested CLI passed strict ad hoc signature verification. The CLI retained the hosted identity despite a production override. The packaged helper verified the real SSH listener and Hub marker. |
| Worker | The instance role verified the Ohio source bucket. The approved CLI built 18 staged files in a network-disabled child container. |
| Sync | The worker started before the Mac edit. The Mac backed up the original tree and queued generation 2 after changing one Release Notes prompt. A second synthetic Mac restored generation 1 to another folder without starting a watcher or replacing the head. |
| Private delivery | The worker detected the edit and used the confirmed private US b4run workspace. An interrupted read after publication recovered the original receipt. Generation 3 was superseded. Generation 4 replaced the first server. Rollback served the verified generation 2 package while source stayed at 4. Each attempt checked three graphs through owner, peer and unauthenticated assistant discovery. |
| Spending and pause | The worker recorded three 10-cent reservations, refused the next submission and paused at generation 5. No OpenAI key, model invocation or demo environment was used. |
| Handoff | Release, second writer claim, stale writer rejection, restart, backup and pause reached generation 9 with previews disabled. |
| Recovery | An interrupted restore was retried against real S3. Fourteen objects and five saved revisions were recovered with the writer released. Early expiry was refused. Both synthetic identities lost access after erasure. Independent S3 listings found zero versions and zero delete markers in both the data and vault buckets. |

### Cleanup and iteration

Provider deletion removed all three servers. The first inventory read
temporarily exceeded nine tracing projects. A later check found nine
matching companions, with UTC reported as `Z` in the list and `+00:00` in
detail. Both checks stopped before deleting anything ambiguous. A new
test reproduced the issue. The fix waits for provider-managed traces to
disappear and normalizes the two UTC suffixes without losing fractional
precision. The original worker received only the checked cleanup module.
A cleanup-only pass reconciled the three existing receipts, removed all
nine companions and confirmed an empty inventory twice. A separate read
verified zero deployments and traces. No second deployment trial ran.
The worker's temporary key file was absent before teardown.

CloudFormation reported DELETE_COMPLETE for all 18 resources. A separate
audit found the instance terminated, no attached volumes, the three
bucket names absent, and the instance role and alarm gone. An additional
lookup by the recorded root volume ID confirmed its deletion. Stack
creation through teardown took about 34 minutes. The host existed for
about 31 minutes, approximately $0.02 for the instance, disk and IP before
storage requests, transfer, monitoring and provider usage. This estimate
does not measure an invoice.

### Offline checks

The targeted Swift run passed 213 tests in 22 suites. Both opt-in hosted
Mac tests also passed against the actual tunnel. The final Preview run
passed 90 tests and skipped its two separate opt-in local integration
checks. That suite includes the shell fixtures and 16 mocked infrastructure
checks. Swift formatting, ShellCheck, Ruff and documentation checks passed.

### Scope

The Mac and CLI use local ad hoc signatures. The rehearsal cannot certify
Developer ID distribution, notarization, GUI onboarding, two physical
Macs, mobile pairing or acceptance by live testers. This temporary host
shares administrative access to the source and vault. Neither complete
host loss nor cross-region recovery is covered.
